import "package:flutter/foundation.dart";
import "package:flutter_svg/flutter_svg.dart";
import "package:material_ui/material_ui.dart";

import "../app/theme.dart";
import "../features/session/domain/session.dart";

/// A network badge: the real app icon in Beeper's rounded-square style
/// (locked 12-02 18:52 to 18:57; icons from the design lab set, NAS
/// loom/icons). Only unrecognized protocols use the generic bridge mark.
class Mark extends StatelessWidget {
  const new(this.net, {this.size = 20, this.element = false, super.key});
  final Network net;
  final double size;
  final bool element;
  @override
  Widget build(BuildContext c) {
    final badge = c.dark ? net.darkBadge ?? net.badge : net.badge;
    return Semantics(
      label: element ? "Element" : net.label,
      image: true,
      child: element
          ? SvgPicture.asset("assets/element.svg", width: size, height: size)
          : badge.endsWith(".png")
          ? Image.asset("assets/badges/$badge", width: size, height: size)
          : SvgPicture.asset("assets/badges/$badge", width: size, height: size),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(EnumProperty<Network>("net", net))
      ..add(DoubleProperty("size", size))
      ..add(DiagnosticsProperty<bool>("element", element));
  }
}
