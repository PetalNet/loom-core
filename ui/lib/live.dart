// The generated FRB binding lives in the sibling spike; use it without copying it.
// ignore_for_file: implementation_imports
import "package:flutter/foundation.dart";
import "package:loom_spike/src/rust/api/loom.dart" as rust;
import "package:loom_spike/src/rust/frb_generated.dart";
import "package:path_provider/path_provider.dart";

import "loom.dart";

class LiveSession implements LoomSession {
  new(this.handle);
  final rust.LoomSession handle;

  /// Native: the app-private support directory. Web: the prefix of the
  /// localStorage session record and the IndexedDB store names.
  static Future<String> get _dir async =>
      kIsWeb ? "loom" : "${(await getApplicationSupportDirectory()).path}/loom";

  static Future<LiveSession?> restore() async {
    await RustLib.init();
    final session = await rust.restoreSession(dataDir: await _dir);
    return session == null ? null : LiveSession(session);
  }

  static Future<String> requestCode(String email) =>
      rust.beeperRequestCode(email: email);
  static Future<LiveSession> login(String request, String code) async =>
      LiveSession(
        await rust.beeperLogin(
          dataDir: await _dir,
          request: request,
          code: code,
        ),
      );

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
      deviceName: kIsWeb ? "Loom (web)" : "Loom",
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
  Future<void> sendText({required String roomId, required String body}) =>
      handle.sendText(roomId: roomId, body: body);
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
}
