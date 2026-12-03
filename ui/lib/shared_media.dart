import 'mock.dart';
import 'style.dart';

class SharedMediaPage extends StatelessWidget {
  final Contact person;
  final LoomSession session;
  const SharedMediaPage(this.person, this.session, {super.key});

  @override
  Widget build(BuildContext c) {
    final photos = session is MockLoom
        ? (session as MockLoom).sharedPhotos(person.id)
        : null;
    return Scaffold(
      appBar: AppBar(title: const Text('Shared media')),
      body: SafeArea(
        top: false,
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: Section(
                person.name,
                detail: photos == null ? null : '${photos.length} photos',
              ),
            ),
            if (photos == null || photos.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Text(
                    photos == null
                        ? 'Live media history is not available yet.'
                        : 'No shared photos.',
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
                  final id = photos[i],
                      label = MockLoom.photos[id]!,
                      path = 'assets/media/$id.jpg';
                  return Semantics(
                    button: true,
                    label: label,
                    child: InkWell(
                      onTap: () => go(
                        c,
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
}
