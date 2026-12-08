import "package:flutter/services.dart";

const _channel = MethodChannel("loom/conversations");

/// Publishes the room as an Android conversation shortcut, so its
/// notifications land in the Conversations section and the launcher lists
/// it. [icon] is a cached photo file; without one the app icon stands in.
/// A [group] has no single person behind it.
Future<void> publishConversation(
  String roomId, {
  required String name,
  required bool group,
  String? icon,
}) => _channel.invokeMethod("publish", {
  "roomId": roomId,
  "name": name,
  "icon": icon,
  "group": group,
});

/// Lets the room's showing notification [id] open as a bubble (Android 11+),
/// without alerting again. Call after showing it with the room's shortcut.
Future<void> allowBubble(int id, String roomId) =>
    _channel.invokeMethod("bubble", {"id": id, "roomId": roomId});
