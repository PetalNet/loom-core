import "package:flutter/services.dart";
import "package:flutter_test/flutter_test.dart";
import "package:loom_ui_shell/src/app/cursors.dart";

/// Records what reaches the platform.
class _Sink extends BinaryMessenger {
  final sent = <MethodCall>[];
  @override
  Future<ByteData?>? send(String channel, ByteData? message) {
    sent.add(const StandardMethodCodec().decodeMethodCall(message));
    return null;
  }

  @override
  void setMessageHandler(String channel, MessageHandler? handler) {}

  @override
  Future<void> handlePlatformMessage(
    String channel,
    ByteData? data,
    PlatformMessageResponseCallback? callback,
  ) async {}
}

void main() {
  test(
    "native desktop shows the arrow over controls and the hand on links",
    () {
      final sink = _Sink();
      final messenger = NativeCursors(sink);
      void hover(Map<String, Object> args) => messenger.send(
        SystemChannels.mouseCursor.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall("activateSystemCursor", args),
        ),
      );
      hover({"device": 1, "kind": "click"});
      hover({"device": 1, "kind": "click", "link": true});
      hover({"device": 1, "kind": "text"});
      expect(sink.sent.map((c) => (c.arguments as Map)["kind"]), [
        "basic",
        "click",
        "text",
      ]);
    },
  );
}
