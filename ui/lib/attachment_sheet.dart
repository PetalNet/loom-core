import "dart:async";
import "dart:math" as math;

import "package:photo_manager/photo_manager.dart";
import "package:photo_manager_image_provider/photo_manager_image_provider.dart";

import "style.dart";

typedef AttachmentChoice = ({String action, String? path});

class AttachmentSheet extends StatefulWidget {
  const new({super.key});
  @override
  State<AttachmentSheet> createState() => _AttachmentSheetState();
}

class _AttachmentSheetState extends State<AttachmentSheet> {
  bool more = false;
  bool loading = true;
  bool access = false;
  List<AssetEntity> photos = [];
  String? error;
  static const permissions = PermissionRequestOption(
    androidPermission: AndroidPermission(
      type: RequestType.image,
      mediaLocation: false,
    ),
  );
  @override
  void initState() {
    super.initState();
    unawaited(load(false));
  }

  Future<void> load(bool request) async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final perm = request
          ? await PhotoManager.requestPermissionExtend(
              requestOption: permissions,
            )
          : await PhotoManager.getPermissionState(requestOption: permissions);
      final result = perm.hasAccess
          ? await PhotoManager.getAssetListRange(
              start: 0,
              end: 90,
              type: RequestType.image,
            )
          : <AssetEntity>[];
      if (mounted) {
        setState(() {
          photos = result;
          access = perm.hasAccess;
          if (request && !access) {
            error = "Access is off. Use Browse photos to choose without sharing your library.";
          }
        });
      }
    } on Object {
      if (mounted) setState(() => error = "Could not read recent photos.");
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  void choose(String action, [String? path]) =>
      Navigator.pop<AttachmentChoice>(context, (action: action, path: path));
  Future<void> selectPhoto(AssetEntity entity) async {
    try {
      final file = await entity.file;
      if (!mounted) return;
      if (file != null) {
        choose("Photo", file.path);
        return;
      }
    } on Object {
      if (!mounted) return;
    }
    setState(() => error = "This photo is not available on this device.");
  }

  @override
  Widget build(BuildContext c) {
    Widget tile(String label, IconData icon, {bool camera = false}) => Material(
      color: camera ? Theme.of(c).colorScheme.secondaryContainer : plate(c),
      borderRadius: BorderRadius.circular(camera ? 0 : 16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => choose(label),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 28),
            const SizedBox(height: 8),
            Text(label, style: type(15, FontWeight.w500)),
          ],
        ),
      ),
    );
    return SizedBox(
      height: math.min(470, MediaQuery.sizeOf(c).height * .76),
      child: SafeArea(
        top: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
              child: Row(
                children: [
                  for (final name in ["Gallery", "More"])
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        showCheckmark: false,
                        side: BorderSide.none,
                        shape: const StadiumBorder(),
                        label: Text(name),
                        selected: more == (name == "More"),
                        onSelected: (_) =>
                            setState(() => more = name == "More"),
                      ),
                    ),
                  const Spacer(),
                  if (!more)
                    IconButton(
                      tooltip: "Browse photos",
                      onPressed: () => choose("Browse"),
                      icon: const Icon(Symbols.photo_library_rounded),
                    )
                  else
                    const SizedBox.square(dimension: 48),
                ],
              ),
            ),
            if (!more && error != null) Text(error!),
            Expanded(
              child: more
                  ? GridView.count(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                      crossAxisCount: 2,
                      mainAxisSpacing: 10,
                      crossAxisSpacing: 10,
                      mainAxisExtent: math.max(
                        100,
                        44 + 2 * MediaQuery.textScalerOf(c).scale(19),
                      ),
                      children: [
                        for (final (name, icon) in const [
                          ("File", Symbols.description_rounded),
                          ("Location", Symbols.location_on_rounded),
                          ("Contact", Symbols.person_rounded),
                          ("Schedule", Symbols.schedule_send_rounded),
                          ("Poll", Symbols.ballot_rounded),
                          ("Voice", Symbols.mic_rounded),
                        ])
                          tile(name, icon),
                      ],
                    )
                  : CustomScrollView(
                      slivers: [
                        SliverGrid.builder(
                          gridDelegate:
                              const SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: 3,
                                crossAxisSpacing: 2,
                                mainAxisSpacing: 2,
                              ),
                          itemCount: 1 + photos.length,
                          itemBuilder: (c, i) {
                            if (i == 0) {
                              return tile(
                                "Camera",
                                Symbols.photo_camera_rounded,
                                camera: true,
                              );
                            }
                            final p = photos[i - 1];
                            return Semantics(
                              label: "Recent photo $i",
                              button: true,
                              child: InkWell(
                                onTap: () => selectPhoto(p),
                                child: AssetEntityImage(
                                  p,
                                  isOriginal: false,
                                  thumbnailSize: const ThumbnailSize.square(
                                    384,
                                  ),
                                  fit: BoxFit.cover,
                                ),
                              ),
                            );
                          },
                        ),
                        if (photos.isEmpty)
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.all(16),
                              child: Center(
                                child: loading
                                    ? const CircularProgressIndicator()
                                    : access
                                    ? const Text(
                                        "No recent photos on this device.",
                                      )
                                    : TextButton(
                                        onPressed: () => load(true),
                                        child: const Text(
                                          "Allow access to recent photos",
                                        ),
                                      ),
                              ),
                            ),
                          ),
                      ],
                    ),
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
      ..add(DiagnosticsProperty<bool>("more", more))
      ..add(DiagnosticsProperty<bool>("loading", loading))
      ..add(DiagnosticsProperty<bool>("access", access))
      ..add(IterableProperty<AssetEntity>("photos", photos))
      ..add(StringProperty("error", error));
  }
}
