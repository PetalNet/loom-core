import "package:flutter_svg/flutter_svg.dart";
import "package:flutter_test/flutter_test.dart";
import "package:loom_ui_shell/style.dart";

void main() {
  Future<String?> badge(WidgetTester t, {required bool night}) async {
    await t.pumpWidget(
      MaterialApp(
        theme: theme(night: night),
        home: const Mark(Network.matrix),
      ),
    );
    // MaterialApp animates between themes.
    await t.pumpAndSettle();
    final loader = t.widget<SvgPicture>(find.byType(SvgPicture)).bytesLoader;
    return (loader as SvgAssetLoader).assetName;
  }

  testWidgets("the Matrix badge follows the theme", (t) async {
    expect(await badge(t, night: false), "assets/badges/matrix.svg");
    expect(await badge(t, night: true), "assets/badges/matrix-dark.svg");
  });
}
