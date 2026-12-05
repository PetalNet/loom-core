import "mock.dart";
import "style.dart";
import "zoom.dart";

class SharedMediaPage extends StatelessWidget {
  const new(this.person, this.session, {super.key});
  final Contact person;
  final LoomSession session;

  @override
  Widget build(BuildContext c) {
    final photos = session is MockLoom
        ? (session as MockLoom).sharedPhotos(person.id)
        : null;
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
                  final id = photos[i];
                  final label = MockLoom.photos[id]!;
                  final path = "assets/media/$id.jpg";
                  return Semantics(
                    button: true,
                    label: label,
                    child: InkWell(
                      onTap: () => go<void>(
                        c,
                        Scaffold(
                          appBar: AppBar(title: Text(label)),
                          body: Center(
                            child: ownPinch(
                              InteractiveViewer(
                                child: Image.asset(path, semanticLabel: label),
                              ),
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
