import "package:fast_immutable_collections/fast_immutable_collections.dart";
import "package:riverpod_annotation/riverpod_annotation.dart";

import "../../../../loom.dart";

part "members.g.dart";

/// A room's members, for mentions, the header and reader names (#34). A
/// failed fetch is no one, as before: names fall back to what messages say.
@riverpod
Future<IList<Typer>> roomMembers(
  Ref ref,
  LoomSession session,
  String roomId,
) => session
    .mentionCandidates(roomId: roomId)
    .then(IList.new, onError: (Object _) => const IListConst(<Typer>[]));
