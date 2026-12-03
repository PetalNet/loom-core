// Android push through UnifiedPush (Android-only; the web build skips it).
// The distributor (ntfy) hands out an endpoint URL; the homeserver pushes
// `event_id_only` notifications to the distributor's Matrix gateway, and the
// Rust core fetches and decrypts the event for the notification text.
import "dart:async";
import "dart:convert";

import "package:flutter/foundation.dart";
import "package:flutter_local_notifications/flutter_local_notifications.dart";
// The FRB types live under the bridge package src; live.dart does the same.
// ignore: implementation_imports
import "package:loom_spike/src/rust/api/loom.dart" as rust;
import "package:shared_preferences/shared_preferences.dart";
import "package:unifiedpush/unifiedpush.dart";

import "debug.dart";
import "live.dart";

bool get pushSupported =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

final _notes = FlutterLocalNotificationsPlugin();
const _channel = AndroidNotificationDetails(
  "messages",
  "Messages",
  importance: Importance.high,
  priority: Priority.high,
  category: AndroidNotificationCategory.message,
);

/// Called from `main` in both the app and UnifiedPush's background start.
Future<void> initPush() async {
  if (!pushSupported) return;
  await _notes.initialize(
    settings: const InitializationSettings(
      android: AndroidInitializationSettings("@drawable/loom_icon"),
    ),
  );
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
/// (ntfy: `/_matrix/push/v1/notify`).
Future<void> _register(String endpoint) async {
  final session = await LiveSession.restore();
  if (session == null) return;
  final gateway = Uri.parse(
    endpoint,
  ).replace(path: "/_matrix/push/v1/notify", query: "").toString();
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
  final session = await LiveSession.restore();
  if (session == null) return;
  final preview = await session
      .resolveNotification(roomId: roomId, eventId: eventId)
      .catchError((Object _) => const rust.PushPreview.notFound());
  final (title, text) = switch (preview) {
    rust.PushPreview_Message(
      :final room,
      :final sender,
      :final body,
      :final isDirect,
    ) =>
      (
        isDirect ? sender : room,
        isDirect
            ? (body ?? "New message")
            : "$sender: ${body ?? "New message"}",
      ),
    // Unknown or undecryptable: still tell the user something arrived.
    rust.PushPreview_NotFound() => ("Loom", "New message"),
    _ => (null, null),
  };
  if (title == null) return;
  await _notes.show(
    id: roomId.hashCode & 0x7fffffff,
    title: title,
    body: text,
    notificationDetails: const NotificationDetails(android: _channel),
    payload: roomId,
  );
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
