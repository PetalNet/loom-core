import "package:material_ui/material_ui.dart";

import "../../../app/theme.dart";
import "../../../components/knot/knot.dart";

class Brand extends StatelessWidget {
  const new({super.key});
  @override
  Widget build(BuildContext c) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      const Knot(size: 28),
      const SizedBox(width: 10),
      Text("Loom", style: type(22, FontWeight.w600)),
    ],
  );
}
