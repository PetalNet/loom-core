import "dart:async";

import "package:checks/checks.dart";
import "package:flutter_test/flutter_test.dart" hide expect;
import "package:loom_spike/src/rust/api/loom.dart" as rust;
import "package:loom_ui_shell/live.dart";

void main() {
  // #322: a failed attachment showed only "Attachment not sent."; the
  // console now says why, and the caller still sees the failure.
  test("a failed attachment logs its error and still fails", () async {
    final printed = <String>[];
    Object? thrown;
    await runZoned(
      () async {
        try {
          await LiveSession(_Refusing()).sendMedia(
            roomId: "!room:example",
            bytes: [1, 2, 3],
            filename: "cat.png",
            mimetype: "image/png",
          );
        } on Object catch (e) {
          thrown = e;
        }
      },
      zoneSpecification: ZoneSpecification(
        print: (_, _, _, line) => printed.add(line),
      ),
    );
    check(thrown).isA<StateError>();
    check(printed.join("\n"))
      ..contains("cat.png (image/png, 3 bytes)")
      ..contains("M_TOO_LARGE")
      ..contains("_Refusing.sendMedia");
  });
}

class _Refusing implements rust.LoomSession {
  @override
  String userId() => "@me:example";

  @override
  Future<void> sendMedia({
    required String roomId,
    required List<int> bytes,
    required String filename,
    required String mimetype,
    String? caption,
    int? width,
    int? height,
    BigInt? durationMs,
  }) => Future.error(
    StateError("M_TOO_LARGE: upload refused"),
    StackTrace.current,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
