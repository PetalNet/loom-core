import "package:checks/checks.dart";
import "package:flutter/gestures.dart";
import "package:flutter_test/flutter_test.dart";
import "package:loom_ui_shell/message_parts.dart";
import "package:material_ui/material_ui.dart";

void main() {
  for (final own in [false, true]) {
    testWidgets("own=$own: only a reply-direction pull claims the gesture", (
      t,
    ) async {
      var replies = 0;
      var parentDrags = 0;
      const body = ValueKey("body");
      await t.pumpWidget(
        MaterialApp(
          home: Center(
            child: GestureDetector(
              onHorizontalDragStart: (_) => parentDrags++,
              child: SwipeToReply(
                own: own,
                onReply: () => replies++,
                child: const SizedBox(
                  key: body,
                  width: 160,
                  height: 80,
                  child: ColoredBox(color: Colors.blue),
                ),
              ),
            ),
          ),
        ),
      );
      final bubble = find.byKey(body);
      final rest = t.getRect(bubble);
      final sign = own ? -1.0 : 1.0;
      await t.drag(bubble, Offset(-sign * 90, 10));
      await t.pumpAndSettle();
      check(parentDrags).equals(1);
      check(replies).equals(0);
      final drag = await t.startGesture(rest.center);
      await drag.moveBy(Offset(sign * 25, 0));
      await drag.moveBy(Offset(sign * 18, 0));
      await t.pump();
      final arrow = t.getRect(find.byIcon(Icons.reply_rounded));
      final moving = t.getRect(bubble);
      check(arrow.left).isGreaterOrEqual(own ? moving.right : rest.left);
      check(arrow.right).isLessOrEqual(own ? rest.right : moving.left);
      await drag.moveBy(Offset(sign * 50, 0));
      await drag.up();
      await t.pumpAndSettle();
      check(replies).equals(1);
      check(parentDrags).equals(1);
      check(t.getRect(bubble)).equals(rest);
    });

    testWidgets("own=$own: a sideways scroll replies, a mouse drag never", (
      t,
    ) async {
      var replies = 0;
      const body = ValueKey("body");
      await t.pumpWidget(
        MaterialApp(
          home: Center(
            child: SwipeToReply(
              own: own,
              onReply: () => replies++,
              child: const SizedBox(
                key: body,
                width: 160,
                height: 80,
                child: ColoredBox(color: Colors.blue),
              ),
            ),
          ),
        ),
      );
      final at = t.getCenter(find.byKey(body));
      final sign = own ? -1.0 : 1.0;
      await t.dragFrom(
        at,
        Offset(sign * 120, 0),
        kind: PointerDeviceKind.mouse,
      );
      await t.pumpAndSettle();
      check(replies).equals(0);

      Future<void> scroll(Offset delta) async {
        for (var i = 0; i < 4; i++) {
          await t.sendEventToBinding(
            PointerScrollEvent(position: at, scrollDelta: delta),
          );
          await t.pump(const Duration(milliseconds: 16));
        }
        await t.pump(const Duration(milliseconds: 200));
        await t.pumpAndSettle();
      }

      // Mostly vertical: the list's scroll, never a reply.
      await scroll(Offset(-sign * 20, 50));
      check(replies).equals(0);
      // Away from the reply side does nothing either.
      await scroll(Offset(sign * 20, 0));
      check(replies).equals(0);
      // Fingers toward the reply side: the content follows them.
      await scroll(Offset(-sign * 20, 1));
      check(replies).equals(1);
    });
  }
}
