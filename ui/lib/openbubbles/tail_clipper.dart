// OpenBubbles / BlueBubbles contributors, Apache-2.0. See third_party/openbubbles/NOTICE.
// Adapted from widgets/message/misc/tail_clipper.dart, iOS text path only.
import 'package:flutter/widgets.dart';

class TailClipper extends CustomClipper<Path> {
  final bool isFromMe, showTail;
  const TailClipper(this.isFromMe, this.showTail);

  @override
  Path getClip(Size size) {
    final path = Path();
    final double start = isFromMe ? 0 : 10;
    final double end = isFromMe ? size.width - 10 : size.width;
    path.moveTo(start, 20);
    if (!isFromMe && showTail) {
      path.lineTo(start, size.height - 10);
      path.arcToPoint(
        Offset(0, size.height),
        radius: const Radius.circular(10),
      );
      path.arcToPoint(
        Offset(start + 6.547, size.height - 5.201),
        radius: const Radius.circular(20),
        clockwise: false,
      );
      path.arcToPoint(
        Offset(start + 20, size.height),
        radius: const Radius.circular(20),
        clockwise: false,
      );
    } else {
      path.lineTo(start, size.height - 20);
      path.arcToPoint(
        Offset(start + 20, size.height),
        radius: const Radius.circular(20),
        clockwise: false,
      );
    }
    if (isFromMe && showTail) {
      path.lineTo(end - 20, size.height);
      path.arcToPoint(
        Offset(end - 6.547, size.height - 5.201),
        radius: const Radius.circular(20),
        clockwise: false,
      );
      path.arcToPoint(
        Offset(size.width, size.height),
        radius: const Radius.circular(20),
        clockwise: false,
      );
      path.arcToPoint(
        Offset(end, size.height - 10),
        radius: const Radius.circular(10),
      );
    } else {
      path.lineTo(end - 20, size.height);
      path.arcToPoint(
        Offset(end, size.height - 20),
        radius: const Radius.circular(20),
        clockwise: false,
      );
    }
    path.lineTo(end, 20);
    path.arcToPoint(
      Offset(end - 20, 0),
      radius: const Radius.circular(20),
      clockwise: false,
    );
    path.lineTo(start + 20, 0);
    path.arcToPoint(
      Offset(start, 20),
      radius: const Radius.circular(20),
      clockwise: false,
    );
    path.close();
    return path;
  }

  @override
  bool shouldReclip(TailClipper old) =>
      old.isFromMe != isFromMe || old.showTail != showTail;
}
