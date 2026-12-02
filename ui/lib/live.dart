// The generated FRB binding lives in the sibling spike; use it without copying it.
// ignore_for_file: implementation_imports
import 'package:loom_spike/src/rust/api/loom.dart' as rust;
import 'package:loom_spike/src/rust/frb_generated.dart';
import 'package:path_provider/path_provider.dart';

import 'loom.dart';

class LiveSession implements LoomSession {
  final rust.LoomSession handle;
  LiveSession(this.handle);
  static Future<String> get _dir async =>
      '${(await getApplicationSupportDirectory()).path}/loom';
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
  Future<void> recover({required String recoveryKey}) =>
      handle.recover(recoveryKey: recoveryKey);
  @override
  Future<E2eeStatus> e2EeStatus() => handle.e2EeStatus();
}
