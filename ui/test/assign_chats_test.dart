import "package:checks/checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:loom_ui_shell/src/components/settings_rows.dart";
import "package:loom_ui_shell/src/features/preview/application/preview.dart";
import "package:loom_ui_shell/src/features/preview/data/mock_session.dart";
import "package:loom_ui_shell/src/features/session/application/account.dart";
import "package:loom_ui_shell/src/features/session/domain/session.dart";
import "package:loom_ui_shell/src/features/settings/application/control.dart";
import "package:loom_ui_shell/src/features/settings/presentation/chat_accounts.dart";
import "package:material_ui/material_ui.dart";

/// A fixture account with a dozen Discord chats, the first [claimed] of which
/// their bridge places under a login.
class _Harbour extends MockLoom {
  new({this.claimed = 0});
  final int claimed;

  @override
  Stream<List<RoomSummary>> rooms() => Stream.value([
    for (var i = 1; i <= 12; i++)
      RoomSummary(
        id: "!harbour$i:example.test",
        name: "Harbour chat $i",
        lastMessage: "Tide table",
        unread: BigInt.zero,
        faces: const [],
        reactions: true,
        previewSettled: true,
        lastRead: false,
        encrypted: true,
        network: "discord",
        bridgeAccount: i <= claimed ? '["discord","emre.park"]' : null,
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
      ),
  ]);
}

Future<void> _open(WidgetTester t, _Harbour session) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = const Size(400, 560);
  addTearDown(t.view.reset);
  await t.pumpWidget(
    ProviderScope(
      overrides: previewOverrides(session),
      child: const MaterialApp(home: AssignChats(Network.discord)),
    ),
  );
  await t.pumpAndSettle();
}

Control _control(WidgetTester t) {
  final ProviderContainer container = ProviderScope.containerOf(
    t.element(find.byType(AssignChats)),
  );
  return container.read(
    controlProvider(container.read(currentSessionProvider)),
  );
}

void main() {
  testWidgets("the chats a search finds go to a new account together", (
    t,
  ) async {
    await _open(t, _Harbour());
    final Control control = _control(t);
    await t.enterText(find.byType(SearchBar), "chat 1");
    await t.pumpAndSettle();
    // The group's own checkbox takes chats 1, 10, 11 and 12, not the hidden.
    await t.tap(find.text("No account"));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip("Clear search"));
    await t.pumpAndSettle();
    check(find.text("4 chats selected").evaluate()).isNotEmpty();
    await t.tap(find.text("Choose account"));
    await t.pumpAndSettle();
    // #56: a missing name is said on its field, which takes the cursor.
    await t.tap(find.text("Assign"));
    await t.pumpAndSettle();
    final Finder error = find.text("Enter an account name first.");
    check(error.hitTestable().evaluate()).isNotEmpty();
    final Finder field = find.widgetWithText(TextField, "Account name");
    check(t.widget<TextField>(field).focusNode!.hasFocus).isTrue();
    await t.enterText(field, "Second line");
    await t.pump();
    check(error.evaluate()).isEmpty();
    await t.tap(find.text("Assign"));
    await t.pumpAndSettle();
    check(find.text("No chats selected").evaluate()).isNotEmpty();
    final String? account = control.account("!harbour1:example.test");
    check(control.value("name", "", scope: account)).equals("Second line");
    check([
      for (var i = 1; i <= 12; i++)
        if (control.account("!harbour$i:example.test") == account) i,
    ]).deepEquals([1, 10, 11, 12]);
  });

  testWidgets("a chat whose bridge now reports another login can follow it", (
    t,
  ) async {
    await _open(t, _Harbour(claimed: 1));
    final Control control = _control(t);
    const chat = "!harbour1:example.test";
    // Placed by its bridge, so there is nothing to choose.
    check(find.text("Harbour chat 1").evaluate()).isEmpty();
    await control.set(
      "assignment",
      "account:discord:manual-1",
      scope: roomScope(chat),
    );
    await t.pumpAndSettle();
    check(find.text("Harbour chat 1").evaluate()).isNotEmpty();
    check(control.account(chat)).isNull();
    await t.tap(find.text("Use new login"));
    await t.pumpAndSettle();
    check(control.account(chat)).equals(control.detected(chat));
    check(find.text("Harbour chat 1").evaluate()).isEmpty();
  });

  testWidgets("a chat to assign is a settings tile that is ticked", (t) async {
    await _open(t, _Harbour());
    SettingsSurface tile(String name) => t.widget<SettingsSurface>(
      find.ancestor(
        of: find.widgetWithText(CheckboxListTile, name),
        matching: find.byType(SettingsSurface),
      ),
    );
    double top(String name) => t.getTopLeft(find.byWidget(tile(name))).dy;
    double bottom(String name) => t.getBottomLeft(find.byWidget(tile(name))).dy;
    check(tile("Harbour chat 2").selected).isFalse();
    check((tile("Harbour chat 2").above, tile("Harbour chat 2").below))
        .equals((1, 1));
    check(top("Harbour chat 3") - bottom("Harbour chat 2"))
        .equals(SettingsSurface.gap);
    await t.tap(find.text("Harbour chat 2"));
    await t.pumpAndSettle();
    check(tile("Harbour chat 2").selected).isTrue();
    check((tile("Harbour chat 2").above, tile("Harbour chat 2").below))
        .equals((0, 0));
    check(tile("Harbour chat 3").selected).isFalse();
    check(find.text("1 chat selected").evaluate()).isNotEmpty();
  });
}
