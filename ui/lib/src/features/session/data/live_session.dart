// The generated FRB binding lives in the sibling spike; use it without copying it.
// ignore_for_file: implementation_imports
import "dart:async";

import "package:flutter/foundation.dart";
import "package:http/http.dart" as http;

import "package:loom_spike/loom_bridge.dart";
import "package:loom_spike/src/rust/api/loom.dart" as rust;
import "package:path_provider/path_provider.dart";

import "../../../shared/console.dart";
import "../../media/data/link_preview_service.dart";
import "../domain/session.dart";
import "saved_identity.dart"
    if (dart.library.js_interop) "saved_identity_web.dart";

class LiveSession implements LoomSession, DeviceVerification {
  new(rust.LoomSession session)
    : resolved = session,
      ready = Future.syncValue(session),
      _user = session.userId();
  new _restoring(this._user) {
    _paint = Completer<void>();
    // Load the core alongside Flutter's first frame; only the restore,
    // which reads the store on the main thread, waits for the paint (#13).
    _init.ignore();
    ready = _paint!.future.then((_) => _restoreHandle()).then((session) {
      if (session == null || session.userId() != _user) {
        throw StateError("Saved account changed during restore");
      }
      return resolved = session;
    });
  }
  rust.LoomSession? resolved;
  Completer<void>? _paint;
  @override
  void resumeAfterPaint() {
    _paint?.complete();
    _paint = null;
  }

  late final Future<rust.LoomSession> ready;
  final String _user;

  /// Native: the app-private support directory. Web: the prefix of the
  /// localStorage session record and the IndexedDB store names.
  static Future<String> get _dir async =>
      kIsWeb ? "loom" : "${(await getApplicationSupportDirectory()).path}/loom";

  // The app and UnifiedPush callbacks restore concurrently; FRB may only
  // initialise once. A failed fetch must not poison every subsequent login.
  static Future<void>? _initializing;
  static Future<void> get _init => _initializing ??= initLoomBridge()
      .catchError((Object e, StackTrace stack) {
        _initializing = null;
        Error.throwWithStackTrace(e, stack);
      });

  static Future<rust.LoomSession?> _restoreHandle() async {
    await _init;
    return await rust.restoreSession(dataDir: await _dir);
  }

  static Future<LiveSession?> restore() async {
    if (savedUserId() case final user?) return LiveSession._restoring(user);
    final session = await _restoreHandle();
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
  String userId() => _user;
  @override
  Stream<String> startSync() async* {
    yield* (await ready).startSync();
  }

  @override
  Stream<List<RoomSummary>> rooms() async* {
    yield* (await ready).rooms();
  }

  @override
  Stream<List<TimelineEntry>> timeline({required String roomId}) async* {
    yield* (await ready).timeline(roomId: roomId);
  }

  @override
  Future<bool> paginateBack({required String roomId, required int count}) =>
      ready.then((h) => h.paginateBack(roomId: roomId, count: count));
  @override
  Future<void> fillPreviews() => ready.then((h) => h.fillPreviews());
  @override
  Future<void> sendText({required String roomId, required String body}) =>
      ready.then((h) => h.sendText(roomId: roomId, body: body));
  @override
  Future<void> sendLocation({
    required String roomId,
    required String body,
    required String geoUri,
  }) => ready.then(
    (h) => h.sendLocation(roomId: roomId, body: body, geoUri: geoUri),
  );
  @override
  Future<void> react({
    required String roomId,
    required String itemId,
    required String key,
  }) async {
    await (await ready).timelineAction(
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
    await (await ready).timelineAction(
      roomId: roomId,
      itemId: itemId,
      action: rust.TimelineAction.edit(body: body),
    );
  }

  @override
  Future<void> recover({required String recoveryKey}) =>
      ready.then((h) => h.recover(recoveryKey: recoveryKey));
  @override
  Future<E2eeStatus> e2EeStatus() => ready.then((h) => h.e2EeStatus());

  @override
  DeviceVerification get verification => this;

  @override
  List<int>? historyProgress() => resolved?.historyProgress();

  @override
  Future<String?> incomingVerification() =>
      resolved?.incomingVerification() ?? Future.value();

  @override
  Future<String> requestSelfVerification() =>
      ready.then((h) => h.requestSelfVerification());

  @override
  Future<VerificationSnapshot> verificationState({required String flowId}) =>
      ready.then((h) => h.verificationState(flowId: flowId));

  @override
  Future<void> verificationAction({
    required String flowId,
    required VerificationAction action,
  }) => ready.then((h) => h.verificationAction(flowId: flowId, action: action));
  @override
  Future<String?> ownAvatar() => ready.then((h) => h.ownAvatar());

  Future<void> _act(
    String roomId,
    String itemId,
    rust.TimelineAction a,
  ) async => await (await ready).timelineAction(
    roomId: roomId,
    itemId: itemId,
    action: a,
  );

  @override
  Future<void> markRead({required String roomId, bool private = false}) =>
      ready.then((h) => h.markRead(roomId: roomId, private: private));
  @override
  Future<void> sendTyping({required String roomId, required bool typing}) =>
      ready.then((h) => h.sendTyping(roomId: roomId, typing: typing));
  @override
  Future<void> setFavourite({required String roomId, required bool on}) =>
      ready.then((h) => h.setFavourite(roomId: roomId, on_: on));
  @override
  Future<void> setLowPriority({required String roomId, required bool on}) =>
      ready.then((h) => h.setLowPriority(roomId: roomId, on_: on));
  @override
  Future<void> setArchived({required String roomId, required bool on}) =>
      ready.then((h) => h.setArchived(roomId: roomId, on_: on));
  @override
  Stream<List<Typer>> typing({required String roomId}) async* {
    yield* (await ready).typing(roomId: roomId);
  }

  @override
  Future<List<Typer>> mentionCandidates({required String roomId}) =>
      ready.then((h) => h.mentionCandidates(roomId: roomId));

  @override
  Future<void> setMuted({required String roomId, required bool on}) =>
      ready.then((h) => h.setMuted(roomId: roomId, on_: on));
  @override
  Future<void> markUnread({required String roomId}) =>
      ready.then((h) => h.markUnread(roomId: roomId));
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
  Future<String> peopleLinks() => ready.then((h) => h.peopleLinks());
  @override
  Future<void> setPeopleLinks(String json) =>
      ready.then((h) => h.setPeopleLinks(json: json));
  @override
  Future<void> hideForMe({required String roomId, required String itemId}) =>
      ready.then((h) => h.hideForMe(roomId: roomId, itemId: itemId));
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
  }) async {
    try {
      await (await ready).sendMedia(
        roomId: roomId,
        bytes: Uint8List.fromList(bytes),
        filename: filename,
        mimetype: mimetype,
        caption: caption,
        width: width,
        height: height,
        durationMs: durationMs == null ? null : BigInt.from(durationMs),
      );
    } on Object catch (e, stack) {
      // The composer shows only "Attachment not sent." (#322).
      consoleError(
        "Attachment not sent: $filename ($mimetype, ${bytes.length} bytes)\n"
        "$e\n$stack",
      );
      rethrow;
    }
  }

  @override
  Future<LinkPreview?> linkPreview({
    required http.Client client,
    required String url,
    String? shown,
  }) async {
    final base = previewService;
    if (base == null) return null;
    return await fetchLinkPreview(client, base, url, shown: shown);
  }

  @override
  Future<List<int>> mediaBytes({
    required String source,
    int? width,
    int? height,
    Completer<void>? cancellation,
  }) async {
    final session = await ready;
    if (cancellation?.isCompleted ?? false) {
      throw StateError("media load cancelled");
    }
    final signal = rust.MediaCancellation.create();
    unawaited(cancellation?.future.then((_) => signal.cancel()));
    return await session.mediaBytes(
      source: source,
      width: width,
      height: height,
      cancellation: signal,
    );
  }

  /// Registers this device's UnifiedPush endpoint as a Matrix HTTP pusher;
  /// a null gateway removes it.
  Future<void> setPusher({required String pushkey, String? gateway}) async =>
      await (await ready).setPusher(
        appId: "dev.petalnet.loom",
        pushkey: pushkey,
        gateway: gateway,
        deviceName: kIsWeb ? "Loom (web)" : "Loom",
      );

  /// Messages to notify about while the app is open (#95). The core
  /// subscribes once per session; every listener shares it.
  @override
  late final Stream<rust.InAppNotice> notices = (() async* {
    yield* (await ready).notifications();
  })().asBroadcastStream();

  Future<rust.PushPreview> resolveNotification({
    required String roomId,
    required String eventId,
  }) => ready.then(
    (h) => h.resolveNotification(roomId: roomId, eventId: eventId),
  );
}
