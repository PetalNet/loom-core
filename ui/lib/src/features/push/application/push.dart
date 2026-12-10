// Android push through UnifiedPush (Android-only; the web build skips it).
// The distributor (ntfy) hands out an endpoint URL; the homeserver pushes
// `event_id_only` notifications to the distributor's Matrix gateway, and the
// Rust core fetches and decrypts the event for the notification text.
import "dart:async";
import "dart:convert";
import "dart:io";
import "dart:ui";

import "package:flutter/foundation.dart";
import "package:flutter_local_notifications/flutter_local_notifications.dart";
import "package:loom_conversations/loom_conversations.dart";
// The FRB types live under the bridge package src; live.dart does the same.
// ignore: implementation_imports
import "package:loom_spike/src/rust/api/loom.dart" as rust;
import "package:path_provider/path_provider.dart";
import "package:shared_preferences/shared_preferences.dart";
import "package:unifiedpush/unifiedpush.dart";

import "../../../../debug.dart";
import "../../../../live.dart";

bool get pushSupported =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

final _notes = FlutterLocalNotificationsPlugin();

/// Reply inline, Mark as read and Mute (#123). They run without opening the
/// app; the system may add smart replies to the inline reply.
const _actions = [
  AndroidNotificationAction(
    "reply",
    "Reply",
    inputs: [AndroidNotificationActionInput(label: "Message")],
    allowGeneratedReplies: true,
    semanticAction: SemanticAction.reply,
  ),
  AndroidNotificationAction(
    "read",
    "Mark as read",
    semanticAction: SemanticAction.markAsRead,
  ),
  AndroidNotificationAction(
    "mute",
    "Mute",
    semanticAction: SemanticAction.mute,
  ),
];

/// Called from `main` in both the app and UnifiedPush's background start.
/// [onAction] runs a notification action; see [notificationAction].
Future<void> initPush(
  void Function(NotificationResponse) onAction,
) async {
  if (!pushSupported) return;
  _ready =
      (await _notes.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings("@drawable/loom_icon"),
        ),
        onDidReceiveNotificationResponse: onAction,
        onDidReceiveBackgroundNotificationResponse: onAction,
      )) ??
      false;
  await UnifiedPush.initialize(
    onNewEndpoint: (endpoint, _) => unawaited(_register(endpoint.url)),
    onRegistrationFailed: (reason, _) =>
        trace("UnifiedPush registration failed: $reason"),
    onUnregistered: (_) => unawaited(_unregister()),
    onMessage: (message, _) => unawaited(_onMessage(message.content)),
  );
}

/// After sign-in: asks for notification permission and registers with the
/// user's distributor. Returns false when no distributor (ntfy) is installed.
Future<bool> startPush() async {
  if (!pushSupported) return false;
  await _notes
      .resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin
      >()
      ?.requestNotificationsPermission();
  if (!await UnifiedPush.tryUseCurrentOrDefaultDistributor()) {
    final all = await UnifiedPush.getDistributors();
    if (all.isEmpty) return false;
    await UnifiedPush.saveDistributor(all.first);
  }
  await UnifiedPush.register();
  return true;
}

const _endpointKey = "push.endpoint";

/// The distributor serves the Matrix push gateway on its own host
/// (ntfy: `/_matrix/push/v1/notify`). A new endpoint replaces the old one's
/// pusher: left on the homeserver, it pushed every message a second time.
Future<void> _register(String endpoint) async {
  final session = await LiveSession.restore();
  if (session == null) return;
  if (await _recall() case final old? when old != endpoint) {
    try {
      await session.setPusher(pushkey: old);
    } on Object catch (e) {
      trace("remove old pusher: $e");
    }
  }
  final gateway = Uri.parse(endpoint)
      .replace(path: "/_matrix/push/v1/notify", query: "")
      .toString();
  await session.setPusher(
    pushkey: endpoint,
    gateway: gateway.endsWith("?")
        ? gateway.substring(0, gateway.length - 1)
        : gateway,
  );
  await _remember(endpoint);
}

Future<void> _unregister() async {
  final session = await LiveSession.restore();
  final endpoint = await _recall();
  if (session == null || endpoint == null) return;
  await session.setPusher(pushkey: endpoint);
}

Future<void> _onMessage(Uint8List content) async {
  final Map<String, Object?> body;
  try {
    body = jsonDecode(utf8.decode(content)) as Map<String, Object?>;
  } on Object {
    return;
  }
  final n = body["notification"] as Map<String, Object?>? ?? body;
  final roomId = n["room_id"] as String?;
  final eventId = n["event_id"] as String?;
  if (roomId == null || eventId == null) return;
  final prefs = await SharedPreferences.getInstance();
  // The app and the background start each keep their own copy.
  await prefs.reload();
  final seen = notified(prefs.getStringList(_seenKey) ?? [], eventId);
  if (seen == null) return;
  await prefs.setStringList(_seenKey, seen);
  final session = await LiveSession.restore();
  if (session == null) return;
  // A push can beat the event to this device; one retry covers that.
  rust.PushPreview preview = const rust.PushPreview.notFound();
  for (final wait in const [Duration.zero, Duration(seconds: 3)]) {
    await Future<void>.delayed(wait);
    preview = await session
        .resolveNotification(roomId: roomId, eventId: eventId)
        .catchError((Object e) {
          trace("push $eventId: $e");
          return const rust.PushPreview.notFound();
        });
    if (preview is! rust.PushPreview_NotFound) break;
  }
  switch (preview) {
    // An undecryptable message is still a Message, titled by its room.
    case rust.PushPreview_Message():
      await _showMessage(session, roomId, preview);
    // A bare "Loom: New message" named no room and replaced the room's
    // own notification, so an event that can't be fetched shows nothing.
    case rust.PushPreview_NotFound():
      trace("push $eventId: not found, not shown");
    case rust.PushPreview_Filtered() || rust.PushPreview_Redacted():
  }
}

const _seenKey = "push.seen";

/// The event IDs notified so far with [eventId] added, or null when it was
/// already among them: a pusher left behind by an old endpoint, or a
/// redelivery, pushes the same event again. Keeps the newest 50.
List<String>? notified(List<String> seen, String eventId) =>
    seen.contains(eventId)
    ? null
    : [...seen.skip(seen.length >= 50 ? seen.length - 49 : 0), eventId];

/// A notification's title and text, on Android and the web: a DM is titled
/// by its sender, a group by the room with the sender before the message.
/// A notification's title and body. [room] and [direct] are the inbox's
/// name and DM flag for the room when the app has them (roomNameProvider);
/// the core's own guesses are only a fallback for headless pushes.
(String, String) noticeText(
  rust.PushPreview_Message m, {
  String? room,
  bool? direct,
}) {
  final body = m.body ?? "New message";
  if (direct ?? m.isDirect) return (room ?? m.sender, body);
  return (room ?? m.room, "${m.sender}: $body");
}

int _id(String roomId) => roomId.hashCode & 0x7fffffff;

AndroidNotificationDetails _details({
  StyleInformation? style,
  AndroidBitmap<Object>? largeIcon,
  List<AndroidNotificationAction>? actions,
  String? shortcutId,
}) => AndroidNotificationDetails(
  "messages",
  "Messages",
  importance: Importance.high,
  priority: Priority.high,
  category: AndroidNotificationCategory.message,
  styleInformation: style,
  largeIcon: largeIcon,
  actions: actions,
  shortcutId: shortcutId,
);

/// One message as the room's notification shows it.
typedef Stacked = ({
  String sender,
  String senderId,
  String? avatar,
  String text,
  int ts,
  String? image,
});

/// The room's notification lists its newest [stackLimit] unread messages,
/// like Beeper's; later pushes add to it instead of replacing it.
const stackLimit = 6;

List<Stacked> stack(List<Stacked> before, Stacked next) =>
    [
          ...before.where(
            (m) => m.ts != next.ts || m.senderId != next.senderId,
          ),
          next,
        ]
        .skip(
          before.length + 1 > stackLimit ? before.length + 1 - stackLimit : 0,
        )
        .toList();

String _stackKey(String roomId) => "push.stack.$roomId";

Future<List<Stacked>> _recallStack(String roomId) async {
  final raw = (await SharedPreferences.getInstance()).getString(
    _stackKey(roomId),
  );
  if (raw == null) return [];
  return [
    for (final m in jsonDecode(raw) as List<Object?>)
      if (m case {
        "sender": final String sender,
        "senderId": final String senderId,
        "text": final String text,
        "ts": final int ts,
      })
        (
          sender: sender,
          senderId: senderId,
          avatar: (m as Map)["avatar"] as String?,
          text: text,
          ts: ts,
          image: m["image"] as String?,
        ),
  ];
}

Future<void> _saveStack(String roomId, List<Stacked> messages) async {
  final prefs = await SharedPreferences.getInstance();
  if (messages.isEmpty) {
    await prefs.remove(_stackKey(roomId));
    return;
  }
  await prefs.setString(
    _stackKey(roomId),
    jsonEncode([
      for (final m in messages)
        {
          "sender": m.sender,
          "senderId": m.senderId,
          "avatar": m.avatar,
          "text": m.text,
          "ts": m.ts,
          "image": m.image,
        },
    ]),
  );
}

/// Media for the shade goes in the app cache's `notify/` folder, which the
/// FileProvider in AndroidManifest.xml serves to the system UI.
Future<String?> _cache(LiveSession session, String? source, {int? size}) async {
  if (source == null) return null;
  try {
    final dir = Directory("${(await getTemporaryDirectory()).path}/notify");
    await dir.create(recursive: true);
    final name =
        "${source.hashCode & 0x7fffffff}${size == null ? "" : "_$size"}";
    final file = File("${dir.path}/$name");
    if (!file.existsSync()) {
      final bytes = await session.mediaBytes(
        source: source,
        width: size,
        height: size,
      );
      await file.writeAsBytes(bytes, flush: true);
    }
    return file.path;
  } on Object catch (e) {
    trace("notification media: $e");
    return null;
  }
}

String _contentUri(String path) =>
    "content://dev.petalnet.loom_ui_shell.notify/notify/${path.split("/").last}";

/// A conversation notification (MessagingStyle): a Person with an avatar per
/// sender, the room as the title of a group, and a photo's preview with its
/// caption as the text (#123).
Future<void> _showMessage(
  LiveSession session,
  String roomId,
  rust.PushPreview_Message m,
) async {
  // Stack onto the room's notification only while it is still showing: one
  // dismissed or opened is read.
  final showing = (await _notes.getActiveNotifications()).any(
    (n) => n.id == _id(roomId),
  );
  final messages = stack(showing ? await _recallStack(roomId) : [], (
    sender: m.sender,
    senderId: m.senderId,
    avatar: await _cache(session, m.senderAvatar, size: 96),
    text: m.body ?? "New message",
    ts: m.ts.toInt(),
    image: await _cache(session, m.image),
  ));
  await _saveStack(roomId, messages);
  final roomAvatar = m.isDirect
      ? null
      : await _cache(session, m.roomAvatar, size: 96);
  // A conversation shortcut puts the room in the Conversations section and
  // lets it bubble; the notification still shows without one.
  var conversation = true;
  try {
    await publishConversation(
      roomId,
      name: noticeText(m).$1,
      icon: m.isDirect ? messages.last.avatar : roomAvatar,
      group: !m.isDirect,
    );
  } on Object catch (e) {
    trace("conversation shortcut: $e");
    conversation = false;
  }
  await _notes.show(
    id: _id(roomId),
    title: noticeText(m).$1,
    body: noticeText(m).$2,
    notificationDetails: NotificationDetails(
      android: _details(
        style: MessagingStyleInformation(
          const Person(name: "You", key: "me"),
          conversationTitle: m.isDirect ? null : m.room,
          groupConversation: !m.isDirect,
          messages: [
            for (final s in messages)
              Message(
                s.text,
                DateTime.fromMillisecondsSinceEpoch(s.ts),
                Person(
                  key: s.senderId,
                  name: s.sender,
                  icon: s.avatar == null
                      ? null
                      : BitmapFilePathAndroidIcon(s.avatar!),
                ),
                dataMimeType: s.image == null ? null : "image/jpeg",
                dataUri: s.image == null ? null : _contentUri(s.image!),
              ),
          ],
        ),
        largeIcon: roomAvatar == null
            ? null
            : FilePathAndroidBitmap(roomAvatar),
        actions: _actions,
        shortcutId: conversation ? roomId : null,
      ),
    ),
    payload: roomId,
  );
  if (!conversation) return;
  try {
    await allowBubble(_id(roomId), roomId);
  } on Object catch (e) {
    trace("conversation bubble: $e");
  }
}

/// The room of the notification the user last tapped, for the app to open.
final tappedRoom = ValueNotifier<String?>(null);

/// Notifications are set up ([initPush] ran); tests never set them up.
var _ready = false;

/// Sets [tappedRoom] when a notification tap started the app.
Future<void> openLaunchNotification() async {
  if (!_ready) return;
  final launch = await _notes.getNotificationAppLaunchDetails();
  final r = launch?.notificationResponse;
  if (launch?.didNotificationLaunchApp ?? false) {
    if (r != null && r.actionId == null) tappedRoom.value = r.payload;
  }
}

/// A tap opens the notification's room. Reply, Mark as read or Mute run in
/// a background isolate when the app is closed, from an entry point in
/// main.dart.
Future<void> notificationAction(NotificationResponse r) async {
  final roomId = r.payload;
  if (roomId == null) return;
  if (r.actionId == null) {
    tappedRoom.value = roomId;
    return;
  }
  DartPluginRegistrant.ensureInitialized();
  final session = await LiveSession.restore();
  if (session == null) return;
  try {
    switch (r.actionId) {
      case "reply":
        final text = r.input?.trim() ?? "";
        if (text.isEmpty) return;
        await session.sendText(roomId: roomId, body: text);
        await session.markRead(roomId: roomId);
      case "read":
        await session.markRead(roomId: roomId);
      case "mute":
        await session.setMuted(roomId: roomId, on: true);
      default:
        return;
    }
  } on Object catch (e) {
    trace("notification action ${r.actionId}: $e");
    return;
  }
  await _saveStack(roomId, []);
  await _notes.cancel(id: _id(roomId));
}

/// The endpoint is needed to remove the pusher later.
Future<void> _remember(String endpoint) async {
  await (await SharedPreferences.getInstance()).setString(
    _endpointKey,
    endpoint,
  );
}

Future<String?> _recall() async =>
    (await SharedPreferences.getInstance()).getString(_endpointKey);
