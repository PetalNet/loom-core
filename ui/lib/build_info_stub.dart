// Outside the web there is no deployed site to compare with.

/// Never reports a newer deploy.
Stream<bool> deployedChanged(String running) => const Stream.empty();

/// Nothing to reload.
void reload() {}
