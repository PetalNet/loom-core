import "package:flutter_hooks/flutter_hooks.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";

import "../../../../providers.dart";
import "../../../../style.dart";
import "../../settings/presentation/open_settings.dart";
import "../application/people.dart";

class DirectoryPage extends HookConsumerWidget {
  const new({
    required this.title,
    required this.session,
    required this.onOpen,
    super.key,
    this.settings,
    this.where,
  });
  final Widget? settings;
  final String title;
  final LoomSession session;
  final ValueChanged<Contact> onOpen;

  /// Narrows the list, as for the Combine picker.
  final bool Function(Contact)? where;

  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final query = useState("");
    final matches =
        ref
            .watch(contactsProvider(session))
            .where(
              (p) =>
                  p.kind == Kind.chats &&
                  (where?.call(p) ?? true) &&
                  [p.name, ...p.routes.map((r) => r.handle)].any(
                    (s) => s.toLowerCase().contains(query.value.toLowerCase()),
                  ),
            )
            .toList()
          ..sort((a, b) => a.name.compareTo(b.name));
    return Scaffold(
      appBar: AppBar(
        actions: [
          if (settings != null)
            IconButton(
              tooltip: "Settings",
              icon: const Icon(Symbols.tune_rounded),
              onPressed: () => c.openSettings(settings!),
            ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
              child: Text(title, style: type(38, FontWeight.w500)),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: TextField(
                onChanged: (v) => query.value = v,
                decoration: const InputDecoration(
                  prefixIcon: Icon(Symbols.search_rounded, size: 19),
                  hintText: "Name or handle",
                ),
              ),
            ),
            Section("Contacts", detail: "${matches.length}"),
            for (final p in matches)
              ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 6,
                ),
                leading: Avatar(p, size: 44),
                title: Text(p.name, style: type(17, FontWeight.w500)),
                subtitle: Text(
                  p.routes.map((r) => r.network.label).join("  ·  "),
                  style: type(13, FontWeight.w400, c.muted),
                ),
                trailing: const Icon(Symbols.chevron_right_rounded, size: 20),
                onTap: () {
                  FocusScope.of(c).unfocus();
                  onOpen(p);
                },
              ),
            if (matches.isEmpty)
              const Padding(
                padding: EdgeInsets.all(20),
                child: Text("No matching contacts."),
              ),
          ],
        ),
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(StringProperty("title", title))
      ..add(DiagnosticsProperty<LoomSession>("session", session))
      ..add(ObjectFlagProperty<ValueChanged<Contact>>.has("onOpen", onOpen))
      ..add(ObjectFlagProperty<bool Function(Contact)?>.has("where", where));
  }
}
