import "dart:math";
import "dart:typed_data";

import "../../media/data/media_drafts.dart";

/// Unlike Matrix text drafts in shared preferences, keep Apple text and
/// reply references in the device's encrypted draft store. The room is an
/// opaque ID including the Apple login, sending handle and recipient.
const appleTextDrafts = "local:imessage:text";

final _random = Random();

typedef AppleDraft = ({String text, String? reply});

AppleDraft readAppleDraft(List<DraftItem> saved) {
  final DraftItem? item = saved.firstOrNull;
  return (
    text: item?.caption ?? "",
    reply: item == null || item.name.isEmpty ? null : item.name,
  );
}

/// Every draft written has an ID of its own, so that the same words typed
/// again are not taken for those that were there before.
List<DraftItem> writeAppleDraft(String text, String? reply) => [
  if (text.isNotEmpty || reply != null)
    (
      id: "${DateTime.now().microsecondsSinceEpoch}-${_random.nextInt(0x7fffffff)}",
      name: reply ?? "",
      mime: "text/plain",
      bytes: Uint8List(0),
      caption: text,
      voiceMs: null,
      voiceBars: null,
    ),
];

Future<AppleDraft> loadAppleDraft(String room) async =>
    readAppleDraft(await MediaDrafts.load(appleTextDrafts, room));

Future<void> saveAppleDraft(String room, String text, String? reply) =>
    MediaDrafts.save(appleTextDrafts, room, writeAppleDraft(text, reply));
