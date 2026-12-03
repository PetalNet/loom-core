// The generated FRB binding lives in the sibling spike; use it without copying it.
// ignore_for_file: implementation_imports
import "dart:async";

import "package:flutter/foundation.dart";

import "package:loom_spike/loom_bridge.dart";
import "package:loom_spike/src/rust/api/loom.dart" as rust;
import "package:path_provider/path_provider.dart";

import "loom.dart";

class LiveSession implements LoomSession {
  new(this.handle);
  final rust.LoomSession handle;

  /// Native: the app-private support directory. Web: the prefix of the
  /// localStorage session record and the IndexedDB store names.
  static Future<String> get _dir async =>
      kIsWeb ? "loom" : "${(await getApplicationSupportDirectory()).path}/loom";

  // The app and UnifiedPush callbacks restore concurrently; FRB may only
  // initialise once. A failed fetch must not poison every subsequent login.
  static Future<void>? _initializing;
  static Future<void> get _init =>
      _initializing ??= initLoomBridge().catchError(
        (Object e, StackTrace stack) {
          _initializing = null;
          Error.throwWithStackTrace(e, stack);
        },
      );

  static Future<LiveSession?> restore() async {
    await _init;
    final session = await rust.restoreSession(dataDir: await _dir);
    return session == null ? null : LiveSession(session);
  }

  static Future<String> requestCode(String email) async {
    await _init;
    return await rust.beeperRequestCode(email: email);
  }

  static Future<LiveSession> login(String request, String code) async =>
      LiveSession(
        await rust.beeperLogin(
          dataDir: await _dir,
          request: request,
          code: code,
          deviceName: _device,
        ),
      );

  static String get _device => kIsWeb ? "Loom (web)" : "Loom";

  /// The homeserver and login flows for [user] (a full Matrix ID wins) or
  /// else [homeserver], found through `.well-known`.
  static Future<rust.LoginServer> discover({
    required String user,
    String homeserver = "",
  }) async {
    await _init;
    return await rust.discoverLogin(user: user, homeserver: homeserver);
  }

  /// `m.login.password` on any homeserver; the user may be a localpart or a
  /// full Matrix ID.
  static Future<LiveSession> password({
    required String homeserver,
    required String user,
    required String password,
  }) async => LiveSession(
    await rust.passwordLogin(
      dataDir: await _dir,
      homeserver: homeserver,
      user: user,
      password: password,
      deviceName: _device,
    ),
  );

  @override
  String userId() => handle.userId();
  @override
  Stream<String> startSync() => handle.startSync();
  @override
  Stream<List<RoomSummary>> rooms() => handle.rooms();
  @override
  Stream<List<TimelineEntry>> timeline({required String roomId}) =>
      handle.timeline(roomId: roomId);
  @override
  Future<bool> paginateBack({required String roomId, required int count}) =>
      handle.paginateBack(roomId: roomId, count: count);
  @override
  Future<void> fillPreview({required String roomId}) =>
      handle.fillPreview(roomId: roomId);
  @override
  Future<void> sendText({required String roomId, required String body}) =>
      handle.sendText(roomId: roomId, body: body);
  @override
  Future<void> sendLocation({
    required String roomId,
    required String body,
    required String geoUri,
  }) => handle.sendLocation(roomId: roomId, body: body, geoUri: geoUri);
  @override
  Future<void> react({
    required String roomId,
    required String itemId,
    required String key,
  }) async {
    await handle.timelineAction(
      roomId: roomId,
      itemId: itemId,
      action: rust.TimelineAction.reaction(key: key),
    );
  }

  @override
  Future<void> edit({
    required String roomId,
    required String itemId,
    required String body,
  }) async {
    await handle.timelineAction(
      roomId: roomId,
      itemId: itemId,
      action: rust.TimelineAction.edit(body: body),
    );
  }

  @override
  Future<void> recover({required String recoveryKey}) =>
      handle.recover(recoveryKey: recoveryKey);
  @override
  Future<E2eeStatus> e2EeStatus() => handle.e2EeStatus();
  @override
  Future<String?> ownAvatar() => handle.ownAvatar();

  Future<void> _act(String roomId, String itemId, rust.TimelineAction a) =>
      handle.timelineAction(roomId: roomId, itemId: itemId, action: a);

  @override
  Future<void> markRead({required String roomId}) =>
      handle.markRead(roomId: roomId);
  @override
  Future<void> setFavourite({required String roomId, required bool on}) =>
      handle.setFavourite(roomId: roomId, on_: on);
  @override
  Future<void> setLowPriority({required String roomId, required bool on}) =>
      handle.setLowPriority(roomId: roomId, on_: on);
  @override
  Future<void> setArchived({required String roomId, required bool on}) =>
      handle.setArchived(roomId: roomId, on_: on);
  @override
  Stream<List<Typer>> typing({required String roomId}) =>
      handle.typing(roomId: roomId);
  @override
  Future<void> setMuted({required String roomId, required bool on}) =>
      handle.setMuted(roomId: roomId, on_: on);
  @override
  Future<void> markUnread({required String roomId}) =>
      handle.markUnread(roomId: roomId);
  @override
  Future<void> reply({
    required String roomId,
    required String itemId,
    required String body,
  }) => _act(roomId, itemId, rust.TimelineAction.reply(body: body));
  @override
  Future<void> redact({required String roomId, required String itemId}) =>
      _act(roomId, itemId, const rust.TimelineAction.redact());
  @override
  Future<void> hideForMe({required String roomId, required String itemId}) =>
      handle.hideForMe(roomId: roomId, itemId: itemId);
  @override
  Future<void> retry({required String roomId, required String itemId}) =>
      _act(roomId, itemId, const rust.TimelineAction.retry());
  @override
  Future<void> retryReaction({
    required String roomId,
    required String itemId,
    required String key,
  }) => _act(roomId, itemId, rust.TimelineAction.retryReaction(key: key));
  @override
  Future<void> cancel({required String roomId, required String itemId}) =>
      _act(roomId, itemId, const rust.TimelineAction.cancel());
  @override
  Future<void> sendMedia({
    required String roomId,
    required List<int> bytes,
    required String filename,
    required String mimetype,
    String? caption,
    int? width,
    int? height,
    int? durationMs,
  }) => handle.sendMedia(
    roomId: roomId,
    bytes: Uint8List.fromList(bytes),
    filename: filename,
    mimetype: mimetype,
    caption: caption,
    width: width,
    height: height,
    durationMs: durationMs == null ? null : BigInt.from(durationMs),
  );

  /// Cached per source for the life of the process, so scrolling back over a
  /// photo does not download it again.
  static final _media = <String, Future<Uint8List>>{};
  @override
  Future<List<int>> mediaBytes({
    required String source,
    int? width,
    int? height,
  }) async {
    final key = "$source@${width}x$height";
    try {
      return await (_media[key] ??= handle.mediaBytes(
        source: source,
        width: width,
        height: height,
      ));
    } on Object {
      unawaited(_media.remove(key));
      rethrow;
    }
  }

  /// Registers this device's UnifiedPush endpoint as a Matrix HTTP pusher;
  /// a null gateway removes it.
  Future<void> setPusher({
    required String pushkey,
    String? gateway,
  }) => handle.setPusher(
    appId: "dev.petalnet.loom",
    pushkey: pushkey,
    gateway: gateway,
    deviceName: kIsWeb ? "Loom (web)" : "Loom",
  );

  Future<rust.PushPreview> resolveNotification({
    required String roomId,
    required String eventId,
  }) => handle.resolveNotification(roomId: roomId, eventId: eventId);
}
