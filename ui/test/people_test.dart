import "package:checks/checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:loom_ui_shell/loom.dart";
import "package:loom_ui_shell/mock.dart";
import "package:loom_ui_shell/preview.dart";
import "package:loom_ui_shell/providers.dart";

// #111: combining and splitting people by hand, stored in account data.
void main() {
  // Each container is one launch of the app; the session's account data
  // outlives it, as the server's does.
  Future<(ProviderContainer, List<Set<String>>)> launch(_Rooms s) async {
    final c =
        ProviderContainer.test(
            overrides: [...previewOverrides(s)],
          )
          ..listen(roomListProvider(s), (_, _) {})
          ..listen(manualPeopleProvider(s), (_, _) {});
    await c.read(roomListProvider(s).future);
    await c.read(manualPeopleProvider(s).future);
    return (c, _people(c, s));
  }

  test("combined people stay one person after a reload", () async {
    final s = _Rooms();
    final (c, before) = await launch(s);
    check(before).deepEquals([
      {"!eli-sms", "!eli-gv"},
      {"!parker-signal"},
      {"!parker-discord"},
      {"!group"},
    ]);
    final all = c.read(contactsProvider(s));
    await c
        .read(manualPeopleProvider(s).notifier)
        .combine(
          all.firstWhere((p) => p.id == "!parker-discord"),
          all.firstWhere((p) => p.id == "!parker-signal"),
        );
    final combined = [
      {"!eli-sms", "!eli-gv"},
      {"!parker-signal", "!parker-discord"},
      {"!group"},
    ];
    check(_people(c, s)).deepEquals(combined);
    c.dispose();

    final (_, reloaded) = await launch(s);
    check(reloaded).deepEquals(combined);
  });

  test("combining onto a combined person keeps everyone in it", () async {
    final s = _Rooms();
    final (c, _) = await launch(s);
    final notifier = c.read(manualPeopleProvider(s).notifier);
    Contact who(String room) => c
        .read(contactsProvider(s))
        .firstWhere((p) => p.routes.any((r) => r.roomId == room));
    await notifier.combine(who("!parker-signal"), who("!parker-discord"));
    await notifier.combine(who("!eli-sms"), who("!parker-discord"));
    check(_people(c, s)).deepEquals([
      {"!eli-sms", "!eli-gv", "!parker-signal", "!parker-discord"},
      {"!group"},
    ]);
  });

  // Splitting undoes the automatic phone-number merge too, and keeps it
  // undone after a reload.
  test("a split person stays apart after a reload", () async {
    final s = _Rooms();
    final (c, _) = await launch(s);
    final eli = c
        .read(contactsProvider(s))
        .firstWhere((p) => p.routes.length == 2);
    await c.read(manualPeopleProvider(s).notifier).split(eli);
    final apart = [
      {"!eli-sms"},
      {"!parker-signal"},
      {"!parker-discord"},
      {"!eli-gv"},
      {"!group"},
    ];
    check(_people(c, s)).deepEquals(apart);
    c.dispose();

    final (c2, reloaded) = await launch(s);
    check(reloaded).deepEquals(apart);

    // Combining them again brings them back together.
    Contact who(String room) => c2
        .read(contactsProvider(s))
        .firstWhere((p) => p.routes.any((r) => r.roomId == room));
    await c2
        .read(manualPeopleProvider(s).notifier)
        .combine(who("!eli-gv"), who("!eli-sms"));
    check(_people(c2, s)).deepEquals([
      {"!eli-sms", "!eli-gv"},
      {"!parker-signal"},
      {"!parker-discord"},
      {"!group"},
    ]);
  });
}

List<Set<String>> _people(ProviderContainer c, _Rooms s) => [
  for (final p in c.read(contactsProvider(s)))
    {for (final r in p.routes) r.roomId},
];

class _Rooms extends MockLoom {
  @override
  PeopleBook get book => PeopleBook([], {}, {}, fromRooms: true);

  RoomSummary room(String id, {String? tel, bool direct = true}) => RoomSummary(
    faces: const [],
    reactions: true,
    id: id,
    name: id,
    unread: BigInt.zero,
    previewSettled: true,
    lastRead: false,
    encrypted: true,
    network: "matrix",
    dmIdentifiers: [?tel],
    isDirect: direct,
    markedUnread: false,
    invite: false,
    isSpace: false,
    isChannel: false,
    isBridgeBot: false,
    favourite: false,
    lowPriority: false,
    muted: false,
    archived: false,
  );

  @override
  Stream<List<RoomSummary>> rooms() => Stream.value([
    room("!eli-sms", tel: "tel:+15550100"),
    room("!parker-signal"),
    room("!parker-discord"),
    room("!eli-gv", tel: "tel:+1 555 0100"),
    room("!group", direct: false),
  ]);
}
