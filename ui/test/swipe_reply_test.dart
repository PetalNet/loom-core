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
      expect(parentDrags, 1);
      expect(replies, 0);
      final drag = await t.startGesture(rest.center);
      await drag.moveBy(Offset(sign * 25, 0));
      await drag.moveBy(Offset(sign * 18, 0));
      await t.pump();
      final arrow = t.getRect(find.byIcon(Icons.reply_rounded));
      final moving = t.getRect(bubble);
      expect(arrow.left, greaterThanOrEqualTo(own ? moving.right : rest.left));
      expect(arrow.right, lessThanOrEqualTo(own ? rest.right : moving.left));
      await drag.moveBy(Offset(sign * 50, 0));
      await drag.up();
      await t.pumpAndSettle();
      expect(replies, 1);
      expect(parentDrags, 1);
      expect(t.getRect(bubble), rest);
    });
  }
}
