import "package:flutter/foundation.dart";
import "package:hooks_riverpod/misc.dart" show Override;

import "../../../../providers.dart";
import "../data/mock_session.dart";

/// The offline preview's session once someone starts it. The app starts
/// again in a provider scope with [previewOverrides] for it, so nothing
/// outside this file and the fixtures knows the preview exists.
final preview = ValueNotifier<MockLoom?>(null);

/// What the offline preview swaps in, the same way tests inject a
/// `MockClient`: the fixture session, its address book and shared photos,
/// and no device cache, so fixture rooms never land in a real account's.
List<Override> previewOverrides(MockLoom session) => [
  accountProvider.overrideWithBuild((_, _) => session),
  cacheStorageProvider.overrideWithValue(null),
  offlinePreviewProvider.overrideWithValue(true),
  peopleSourceProvider.overrideWith((_) => session.book),
  sharedPhotosProvider.overrideWith(
    (_, personId) => {
      for (final id in session.sharedPhotos(personId)) id: MockLoom.photos[id]!,
    },
  ),
];
