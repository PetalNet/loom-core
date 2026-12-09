import "package:flutter/foundation.dart";
import "package:flutter/services.dart";
import "package:flutter/widgets.dart";

/// The hand for real links: URLs in message text and link cards.
///
/// Native desktop shows the arrow over buttons, rows and chips, so
/// [CursorBinding] turns every other hand into the arrow; this one stays.
/// The web keeps Flutter's hand everywhere.
const MouseCursor linkCursor = kIsWeb ? SystemMouseCursors.click : _Link();

/// Whether this build is a native desktop app (macOS, Windows or Linux).
bool get nativeDesktop =>
    !kIsWeb &&
    const {
      TargetPlatform.macOS,
      TargetPlatform.windows,
      TargetPlatform.linux,
    }.contains(defaultTargetPlatform);

/// Native desktop's binding: Flutter's controls ask for the hand on hover,
/// and native apps show the arrow, so the hand becomes the arrow unless it
/// is [linkCursor]. Flutter has no theme setting that reaches plain InkWells,
/// so this swaps the cursor where it reaches the platform.
class CursorBinding extends WidgetsFlutterBinding {
  @override
  BinaryMessenger createBinaryMessenger() =>
      NativeCursors(super.createBinaryMessenger());
}

/// Rewrites the platform's "click" cursor to "basic" unless a link asked for
/// it; passes every other message through.
@visibleForTesting
class NativeCursors extends BinaryMessenger {
  const new(this.inner);
  final BinaryMessenger inner;

  static const _codec = StandardMethodCodec();

  @override
  Future<ByteData?>? send(String channel, ByteData? message) {
    if (channel != SystemChannels.mouseCursor.name || message == null) {
      return inner.send(channel, message);
    }
    final call = _codec.decodeMethodCall(message);
    final args = call.arguments;
    if (call.method != "activateSystemCursor" || args is! Map) {
      return inner.send(channel, message);
    }
    // A link keeps the hand; any other hand becomes the arrow. The marker
    // is Loom's own, so it stops here.
    final link = args["link"] == true;
    final kind = args["kind"] == "click" && !link ? "basic" : args["kind"];
    return inner.send(
      channel,
      _codec.encodeMethodCall(
        MethodCall(call.method, {
          for (final e in args.entries)
            if (e.key != "link") e.key: e.value,
          "kind": kind,
        }),
      ),
    );
  }

  @override
  void setMessageHandler(String channel, MessageHandler? handler) =>
      inner.setMessageHandler(channel, handler);

  @override
  Future<void> handlePlatformMessage(
    String channel,
    ByteData? data,
    PlatformMessageResponseCallback? callback,
  ) =>
      // BinaryMessenger still declares it; forward to the real messenger.
      // ignore: deprecated_member_use
      inner.handlePlatformMessage(channel, data, callback);
}

class _Link extends MouseCursor {
  const new();

  @override
  MouseCursorSession createSession(int device) => _LinkSession(this, device);

  @override
  String get debugDescription => "linkCursor";
}

class _LinkSession extends MouseCursorSession {
  new(super.cursor, super.device);

  @override
  Future<void> activate() => SystemChannels.mouseCursor.invokeMethod<void>(
    "activateSystemCursor",
    {"device": device, "kind": "click", "link": true},
  );

  @override
  void dispose() {}
}
