import "package:flutter_test/flutter_test.dart";
import "package:loom_ui_shell/inbox.dart";

void main() {
  // Beeper's pins row (Parker, 12-06): people by first name, rooms whole.
  test("a DM's pin shows the person's first name", () {
    expect(pinLabel("Jeff Hasenkamp", direct: true), "Jeff");
    expect(pinLabel("Elisha Petal", direct: true), "Elisha");
    // A computed DM name that lists a bridge user after its person.
    expect(pinLabel("Jeff Hasenkamp, Relay", direct: true), "Jeff");
    expect(pinLabel("Weather", direct: true), "Weather");
  });

  test("a group or a named room keeps its whole name", () {
    expect(pinLabel("Notes to self", direct: false), "Notes to self");
    expect(pinLabel("Homelab crew", direct: false), "Homelab crew");
    expect(pinLabel("Eli, Parker", direct: false), "Eli, Parker");
  });
}
