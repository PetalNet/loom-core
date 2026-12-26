import "dart:convert";

import "package:checks/checks.dart";
import "package:flutter_checks/flutter_checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:loom_ui_shell/src/features/preview/application/preview.dart";
import "package:loom_ui_shell/src/features/preview/data/mock_session.dart";
import "package:loom_ui_shell/src/features/push/application/notice_policy.dart";
import "package:loom_ui_shell/src/features/push/presentation/notification_settings.dart";
import "package:loom_ui_shell/src/features/session/domain/session.dart";
import "package:loom_ui_shell/src/features/settings/application/control.dart";
import "package:loom_ui_shell/src/features/settings/presentation/inherited.dart";
import "package:loom_ui_shell/src/shared/storage.dart";
import "package:material_ui/material_ui.dart";
import "package:shared_preferences/shared_preferences.dart";

const _me = "@a:test";
const _garden = 'account:discord:["bridge","garden"]';
const _books = 'account:discord:["bridge","books"]';
const _unnamed = 'account:bridge:["bridge","garden"]';
const _loose = "!loose:server";

RoomSummary _room(
  String id,
  String? login, {
  String network = "discord",
  String? host,
}) => RoomSummary(
  id: id,
  name: "Garden club",
  unread: BigInt.zero,
  faces: const [],
  reactions: true,
  previewSettled: true,
  lastRead: false,
  encrypted: true,
  network: network,
  bridgeAccount: login == null ? null : '["bridge","$login"]',
  bridgeHost: host,
  dmIdentifiers: const [],
  isDirect: true,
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

final List<RoomSummary> _rooms = [
  _room("!garden:server", "garden"),
  _room("!books:server", "books"),
  _room(_loose, null),
  _room("!signal:server", "signal", network: "signal"),
];

/// The settings on disk: the old value of the whole network, the app's, and
/// those of the garden account and its chat.
Future<SharedPreferences> _disk({
  bool? old,
  bool? app,
  bool? account,
  bool? chat,
}) async {
  // Where a value of [scope] is kept.
  final Control plain = await () async {
    SharedPreferences.setMockInitialValues({});
    return Control(_me, await SharedPreferences.getInstance());
  }();
  final SharedPreferences store = plain.store!;
  for (final (String? scope, bool? value) in [
    (null, app),
    (_garden, account),
    (roomScope("!garden:server"), chat),
  ]) {
    if (value != null) await plain.set("notifications", value, scope: scope);
  }
  plain.dispose();
  if (old != null) {
    await store.setBool("network.$_me.discord.notifications", old);
  }
  return store;
}

bool _on(Control p, String scope) =>
    p.value("notifications", true, scope: scope);

class _Login extends MockLoom {
  new([this.list]);
  final List<RoomSummary>? list;
  @override
  String userId() => _me;
  @override
  Stream<List<RoomSummary>> rooms() => Stream.value(list ?? _rooms);
}

/// A login whose room list never comes, as on a cold start.
class _Cold extends _Login {
  @override
  Stream<List<RoomSummary>> rooms() => const Stream.empty();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test("no mix of old and new values turns an alert on or off", () async {
    const List<bool?> any = [null, true, false];
    final String chatScope = roomScope("!garden:server");
    for (final old in any) {
      for (final app in any) {
        for (final account in any) {
          for (final chat in any) {
            final mix = "old $old, app $app, account $account, chat $chat";
            // What Loom did with them before accounts had their own.
            final bool rest = app ?? old ?? true;
            final Map<String, bool> before = {
              _garden: account ?? rest,
              chatScope: chat ?? account ?? rest,
              _books: rest,
              roomScope("!books:server"): rest,
              roomScope(_loose): rest,
              // Another network never had this value.
              'account:signal:["bridge","signal"]': app ?? true,
              roomScope("!signal:server"): app ?? true,
            };
            final SharedPreferences store = await _disk(
              old: old,
              app: app,
              account: account,
              chat: chat,
            );
            void same(Control p, String when) => check(because: "$mix, $when", {
              for (final scope in before.keys) scope: _on(p, scope),
            }).deepEquals(before);

            final p = Control(_me, store)..updateRooms(_rooms);
            same(p, "with the chats here");
            p.updateRooms(_rooms);
            await pumpEventQueue();
            same(p, "with the chats here again");
            // What was chosen is still what is saved, and nothing else is
            // said to be chosen.
            check(because: mix, p.local("notifications", null)).equals(app);
            check(
              because: mix,
              p.local("notifications", chatScope),
            ).equals(chat);
            if (account != null) {
              check(
                because: mix,
                p.local("notifications", _garden),
              ).equals(account);
            }
            check(
              because: mix,
              p.savedAccounts,
            ).deepEquals([if (account != null) _garden]);
            // No page says it follows the app when it does not.
            for (final MapEntry(:key, :value) in before.entries) {
              if (inherited(p, "notifications", key).label ==
                  "Follows Settings › Notifications") {
                check(because: "$mix, $key", value).equals(app ?? true);
              }
            }
            p.dispose();
            final again = Control(_me, store);
            addTearDown(again.dispose);
            same(again, "opened again, before the chats are here");
            again.updateRooms(_rooms);
            same(again, "opened again");
          }
        }
      }
    }
  });

  test(
    "before its chats are here an account names the older setting",
    () async {
      final p = Control(_me, await _disk(old: false));
      addTearDown(p.dispose);
      check(_on(p, _garden)).isFalse();
      check(inherited(p, "notifications", _garden).label)
          .equals("Follows an older Discord setting");
      // Turned on and given up again, it follows the app from then on.
      await p.set("notifications", true, scope: _garden);
      check(inherited(p, "notifications", _garden).reset)
          .equals("Use the app setting");
      await p.set("notifications", null, scope: _garden);
      check(_on(p, _garden)).isTrue();
      check(inherited(p, "notifications", _garden).label)
          .equals("Follows Settings › Notifications");
      check(_on(p, _books)).isFalse();
    },
  );

  test("the app setting chosen for one account leaves the others", () async {
    final SharedPreferences store = await _disk(old: false);
    final p = Control(_me, store)..updateRooms(_rooms);
    for (final String account in [_garden, _books]) {
      check(inherited(p, "notifications", account)).equals((
        label: "Only this account",
        own: true,
        reset: "Use the app setting",
      ));
    }
    await p.set("notifications", null, scope: _garden);
    void after(Control p) {
      check(_on(p, _garden)).isTrue();
      check(_on(p, roomScope("!garden:server"))).isTrue();
      check(inherited(p, "notifications", _garden).label)
          .equals("Follows Settings › Notifications");
      check(_on(p, _books)).isFalse();
      check(_on(p, roomScope("!books:server"))).isFalse();
      // A chat with no account has only the older value to go by.
      check(_on(p, roomScope(_loose))).isFalse();
      check(inherited(p, "notifications", roomScope(_loose)).label)
          .equals("Follows an older Discord setting");
    }

    after(p);
    p.updateRooms(_rooms);
    after(p);
    p.dispose();
    final again = Control(_me, store)..updateRooms(_rooms);
    addTearDown(again.dispose);
    after(again);

    // A choice for the whole app then reaches the one that follows it, and
    // turns on nothing that was off.
    await again.set("notifications", false);
    check(_on(again, _garden)).isFalse();
    await again.set("notifications", true);
    check(_on(again, _garden)).isTrue();
    check(_on(again, _books)).isFalse();
    check(_on(again, roomScope(_loose))).isFalse();
  });

  test("settings that can't be read are left as they are", () async {
    final SharedPreferences store = await _disk(old: false);
    final p = Control(_me, store);
    await p.set("typing", false);
    p.dispose();
    final String key = store.getKeys().firstWhere((k) => k.endsWith("global"));
    await store.setString(key, "{");
    final Set<String> kept = store.getKeys();
    final broken = Control(_me, store)..updateRooms(_rooms);
    addTearDown(broken.dispose);
    await pumpEventQueue();
    check(broken.valid).isFalse();
    check(_on(broken, _garden)).isFalse();
    check(store.getString(key)).equals("{");
    check(store.getKeys().where((k) => k.contains("account:")))
        .deepEquals(kept.where((k) => k.contains("account:")));
  });

  test("a chat not known yet is as loud as it was", () async {
    final SharedPreferences store = await _disk(old: false);
    final p = Control(_me, store)..updateRooms(_rooms);
    await pumpEventQueue();
    // Nobody turned off an account that this chat might belong to.
    check((await NoticePolicy.load(_Cold(), "!new:server")).enabled).isTrue();
    await p.set("notifications", true, scope: _garden);
    check((await NoticePolicy.load(_Cold(), "!new:server")).enabled).isTrue();
    await p.set("notifications", false, scope: _garden);
    check((await NoticePolicy.load(_Cold(), "!new:server")).enabled).isFalse();
    p.dispose();
  });

  testWidgets("an account whose alerts were turned off for its network says "
      "so, and can follow the app", (t) async {
    final SharedPreferences store = await _disk(old: false);
    final session = _Login();
    final container = ProviderContainer.test(
      overrides: [
        deviceSettingsProvider.overrideWithValue(store),
        ...previewOverrides(session),
      ],
    );
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: NotificationSettings(scope: _garden)),
      ),
    );
    await t.pumpAndSettle();
    final Control prefs = container.read(controlProvider(session))
      ..updateRooms(_rooms);
    await t.pumpAndSettle();
    check(find.text("Only this account")).findsOne();
    check(t.widget<Switch>(find.byType(Switch).first).value).isFalse();
    await t.tap(find.text("Use the app setting"));
    await t.pumpAndSettle();
    check(t.widget<Switch>(find.byType(Switch).first).value).isTrue();
    check(_on(prefs, _books)).isFalse();
    check(
      jsonDecode(
        store.getString(store.getKeys().firstWhere((k) => k.endsWith(_books)))!,
      ) as Map,
    )["notifications"].equals(false);
  });

  test(
    "a choice outlives one carried over when an account is renamed",
    () async {
      const id = "!garden:server";
      for (final on in [true, false]) {
        for (final String holder in [_unnamed, _garden]) {
          for (final claimed in [true, false]) {
            final why = "$on under $holder, claimed first $claimed";
            final SharedPreferences store = await _disk(old: false);
            await store.setBool("network.$_me.bridge.notifications", false);
            final p = Control(_me, store)
              ..updateRooms([
                _room(id, "garden", network: "pager", host: "self"),
              ]);
            check(because: why, p.account(id)).equals(_unnamed);
            Future<void> choose() => p.set("notifications", on, scope: holder);
            if (holder == _unnamed) await choose();
            // The chat says Discord before its own bridge does.
            if (claimed) p.updateRooms([_room(id, "garden")]);
            if (holder == _garden) await choose();
            p.updateRooms([_room(id, "garden", host: "self")]);
            await pumpEventQueue();
            final again = Control(_me, store);
            for (final now in [p, again]) {
              check(
                because: why,
                now.local("notifications", _garden),
              ).equals(on);
              check(because: why, _on(now, roomScope(id))).equals(on);
              check(because: why, now.turnedOff(_garden)).equals(!on);
              check(because: why, now.savedAccounts).deepEquals([_garden]);
            }
            check(
              because: why,
              (await NoticePolicy.load(_Cold(), "!new:server")).enabled,
            ).equals(on);
            p.dispose();
            again.dispose();
          }
        }
      }
      // With nobody's choice under either name it is still carried over.
      final SharedPreferences store = await _disk(old: false);
      await store.setBool("network.$_me.bridge.notifications", false);
      final p = Control(_me, store)
        ..updateRooms([_room(id, "garden", network: "pager", host: "self")])
        ..updateRooms([_room(id, "garden")])
        ..updateRooms([_room(id, "garden", host: "self")]);
      addTearDown(p.dispose);
      check(_on(p, _garden)).isFalse();
      check(p.turnedOff(_garden)).isFalse();
    },
  );

  test("a chat with no account stays quiet until its account says "
      "otherwise", () async {
    final SharedPreferences store = await _disk(old: false);
    final p = Control(_me, store)..updateRooms(_rooms);
    addTearDown(p.dispose);
    final String chat = roomScope(_loose);
    const shed = 'account:discord:["bridge","shed"]';
    void says(bool on, String label, {bool own = false}) {
      check(because: label, _on(p, chat)).equals(on);
      final Inherited from = inherited(p, "notifications", chat);
      check(from.label).equals(label);
      check(from.own).equals(own);
    }

    const older = "Follows an older Discord setting";
    await p.set("notifications", true);
    says(false, older);
    // Its login is known at last. Nothing comes on by itself.
    p.updateRooms([..._rooms, _room(_loose, "shed")]);
    check(p.account(_loose)).equals(shed);
    says(false, older);
    await p.set("notifications", true, scope: shed);
    says(true, "Follows the Discord account");
    await p.set("notifications", false, scope: shed);
    says(false, "Follows the Discord account");
    // The chat's own choice is above them all, and can be given up.
    await p.set("notifications", true, scope: chat);
    says(true, "Only this chat", own: true);
    await p.set("notifications", null, scope: chat);
    says(false, "Follows the Discord account");
  });

  test("an account that follows the app takes its quiet chat along", () async {
    final SharedPreferences store = await _disk(old: false);
    final p = Control(_me, store)..updateRooms(_rooms);
    addTearDown(p.dispose);
    await p.set("notifications", true);
    // Told to follow the app before its chat was known to be its own.
    await p.set("notifications", null, scope: _garden);
    p.updateRooms([..._rooms, _room(_loose, "garden")]);
    check(_on(p, roomScope(_loose))).isTrue();
    check(inherited(p, "notifications", roomScope(_loose)).label)
        .equals("Follows Settings › Notifications");
  });

  testWidgets("an account shows the chats an older setting keeps quiet, and "
      "turns each on again", (t) async {
    const shed = 'account:discord:["bridge","shed"]';
    const others = ["!tools:server", "!seeds:server"];
    final SharedPreferences store = await _disk(old: false);
    final before = Control(_me, store)
      ..updateRooms([..._rooms, for (final id in others) _room(id, null)]);
    await before.set("notifications", true);
    before.dispose();
    // Their login is known at last, and has said nothing about alerts.
    final session = _Login([
      ..._rooms.where((r) => r.id != _loose),
      for (final id in [_loose, ...others]) _room(id, "shed"),
    ]);
    final container = ProviderContainer.test(
      overrides: [
        deviceSettingsProvider.overrideWithValue(store),
        ...previewOverrides(session),
      ],
    );
    final Control prefs = container.read(controlProvider(session))
      ..updateRooms(session.list!);
    // One of them has a choice of its own, which is no older setting.
    await prefs.set("notifications", false, scope: roomScope(others.last));
    check(_on(prefs, shed)).isTrue();
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: NotificationSettings(scope: shed)),
      ),
    );
    await t.pumpAndSettle();
    List<bool> switches() => [
      for (final s in t.widgetList<Switch>(find.byType(Switch))) s.value,
    ];
    check(find.text("Chats an older setting turned off")).findsOne();
    check(find.text("Follows an older Discord setting")).findsExactly(2);
    // Looking changes nothing.
    check(switches()).deepEquals([true, false, false]);
    for (final String id in [_loose, ...others]) {
      check(because: id, _on(prefs, roomScope(id))).isFalse();
    }

    await t.tap(find.byType(Switch).at(1));
    await t.pumpAndSettle();
    // The row stays, and only its chat has changed.
    check(switches()).deepEquals([true, true, false]);
    check(find.text("Follows an older Discord setting")).findsOne();
    check([
      for (final id in [_loose, others.first])
        if (_on(prefs, roomScope(id))) id,
    ]).length.equals(1);
    check(_on(prefs, roomScope(others.last))).isFalse();
    // It is the account's again, and can be turned off here as anywhere.
    await prefs.set("notifications", false, scope: shed);
    await t.pumpAndSettle();
    check(switches()).deepEquals([false, false, false]);
    await t.tap(find.byType(Switch).at(1));
    await t.pumpAndSettle();
    check(switches()).deepEquals([false, true, false]);
    await t.tap(find.byType(Switch).at(1));
    await t.pumpAndSettle();
    check(switches()).deepEquals([false, false, false]);
  });

  testWidgets("an account with nothing quiet from before says nothing of it", (
    t,
  ) async {
    final session = _Login();
    final container = ProviderContainer.test(
      overrides: [
        deviceSettingsProvider.overrideWithValue(await _disk()),
        ...previewOverrides(session),
      ],
    );
    final Control prefs = container.read(controlProvider(session))
      ..updateRooms(_rooms);
    await prefs.set("notifications", false, scope: roomScope("!garden:server"));
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: NotificationSettings(scope: _garden)),
      ),
    );
    await t.pumpAndSettle();
    check(find.byType(Switch)).findsOne();
    check(find.textContaining("older")).findsNothing();
  });

  test(
    "chats missing from a list that came in part are not turned on",
    () async {
      final SharedPreferences store = await _disk();
      Control(_me, store)
        ..updateRooms(_rooms)
        ..dispose();
      await pumpEventQueue();
      await store.setBool("network.$_me.discord.notifications", false);
      final p = Control(_me, store)..updateRooms([_rooms.first]);
      addTearDown(p.dispose);
      await p.set("notifications", true);
      for (final String scope in [_garden, _books, roomScope(_loose)]) {
        check(because: scope, _on(p, scope)).isFalse();
      }
    },
  );
}
