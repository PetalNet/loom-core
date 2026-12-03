# Loom UI

This Flutter package consumes the sibling `app/` Rust binding. Run `flutter pub get --enforce-lockfile` from this directory. The lockfile uses main's native-assets builder rather than the old Cargokit plugin.

## Bundled assets

- Schibsted Grotesk and IBM Plex Mono ship with their OFL notices in `assets/`.
- `third_party/openbubbles/` contains the Apache-2.0 license, source revision, attribution and six tapback glyphs from OpenBubbles.
- The Discord and Google Chat marks come from the Loom design lab; the Matrix and Element marks come from Simple Icons. They identify services.
- Preview avatars and media are fictional fixtures, not chat history or device photos. The sources include [scikit-image's sample photos](https://github.com/scikit-image/scikit-image/blob/v0.25.2/skimage/data/_fetchers.py): Chelsea (Stefan van der Walt, CC0), camera (Lav Varshney, CC0), coffee (Rachel Michetti, CC0), DSCOVR launch (SpaceX, public domain), NASA's astronaut and Hubble field, and the CC0 brick and grass samples.
