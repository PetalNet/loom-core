import "package:checks/checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:loom_ui_shell/src/features/inbox/presentation/inbox_page.dart";

void main() {
  // Beeper's pins row (Parker, 12-06): people by first name, rooms whole.
  test("a DM's pin shows the person's first name", () {
    check(pinLabel("Theo Ellis", direct: true)).equals("Theo");
    check(pinLabel("Elisha Petal", direct: true)).equals("Elisha");
    // A computed DM name that lists a bridge user after its person.
    check(pinLabel("Theo Ellis, Relay", direct: true)).equals("Theo");
    check(pinLabel("Weather", direct: true)).equals("Weather");
  });

  test("a group or a named room keeps its whole name", () {
    check(pinLabel("Notes to self", direct: false)).equals("Notes to self");
    check(pinLabel("Homelab crew", direct: false)).equals("Homelab crew");
    check(pinLabel("Emre, Petra", direct: false)).equals("Emre, Petra");
  });
}
