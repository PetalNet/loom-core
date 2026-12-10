import "package:hooks_riverpod/hooks_riverpod.dart";

import "../../../../providers.dart";
import "../../../../style.dart";

class SharedMediaPage extends ConsumerWidget {
  const new(this.person, this.session, {super.key});
  final Contact person;
  final LoomSession session;

  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final photos = ref.watch(sharedPhotosProvider(person.id))?.entries.toList();
    return Scaffold(
      appBar: AppBar(title: const Text("Shared media")),
      body: SafeArea(
        top: false,
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: Section(
                person.name,
                detail: photos == null ? null : "${photos.length} photos",
              ),
            ),
            if (photos == null || photos.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Text(
                    photos == null
                        ? "Live media history is not available yet."
                        : "No shared photos.",
                  ),
                ),
              )
            else
              SliverGrid.builder(
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 3,
                  crossAxisSpacing: 2,
                  mainAxisSpacing: 2,
                ),
                itemCount: photos.length,
                itemBuilder: (c, i) {
                  final MapEntry(key: id, value: label) = photos[i];
                  final path = "assets/media/$id.jpg";
                  return Semantics(
                    button: true,
                    label: label,
                    child: InkWell(
                      onTap: () => c.openPage<void>(
                        Scaffold(
                          appBar: AppBar(title: Text(label)),
                          body: Center(
                            child: InteractiveViewer(
                              child: Image.asset(path, semanticLabel: label),
                            ),
                          ),
                        ),
                      ),
                      child: Image.asset(
                        path,
                        fit: BoxFit.cover,
                        excludeFromSemantics: true,
                      ),
                    ),
                  );
                },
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
      ..add(DiagnosticsProperty<Contact>("person", person))
      ..add(DiagnosticsProperty<LoomSession>("session", session));
  }
}
