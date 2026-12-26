import "dart:async";
import "dart:typed_data";

import "package:fast_immutable_collections/fast_immutable_collections.dart";
import "package:flutter/widgets.dart";
import "package:hooks_riverpod/experimental/mutation.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";

import "../composer/application/room_drafts.dart";
import "../session/domain/session.dart";
import "../settings/application/control.dart";

typedef ChatDraft = ({String text, Event? reply});
typedef ChatAttachment = ({
  /// The staged file's.
  String id,
  Uint8List bytes,
  String name,
  String mime,
  String caption,
  int? width,
  int? height,
  int? durationMs,
  bool voice,

  /// What the recorder drew for a voice note, from 0 to 1; null otherwise.
  List<double>? waveform,
});

/// Replies can switch pages before an encrypted draft has been restored.
final Provider<Map<String, Event>> pendingRepliesProvider = Provider(
  (ref) => {},
);

/// A network's connection. It is [reconnecting] only while a try to get it
/// back is under way, and [offline] while waiting for the next one.
enum Link { connected, offline, reconnecting }

/// A thread's own timeline and receipts, beside what every chat can do.
abstract interface class ThreadAdapter implements ChatAdapter {
  Stream<IList<Event>> timeline(String room);

  /// Marks the thread read, its receipt [private] or not. The chat's own
  /// receipt stays where it is.
  Future<void> markRead(String room, {required bool private});
}

/// All actions resolve against the event's room or the selected composer
/// destination. Unsupported operations must never fall through to a second
/// transport.
abstract class ChatAdapter {
  const new();
  bool get readOnly;
  bool get members;
  bool get linkPreviews;
  bool get canRetry;
  bool nativeVoice(Network service);
  bool showBadge(Network service);
  String removalNotice(Network service);
  String get draftOwner;
  Widget? visibility(String room);
  VoidCallback listenConnection(Ref ref, ValueChanged<Link> report);
  Future<bool> older(String room);
  FutureOr<ChatDraft> load(RoomDrafts cache, String room);
  Future<void> save(RoomDrafts cache, String room, ChatDraft draft);

  /// Takes a draft kept beyond this device where that is newer than what
  /// [load] gave. It may take as long as the network does, so the chat opens
  /// on [load]'s answer, and [cache] tells the open composer of a newer one.
  Future<void> newerDraft(RoomDrafts cache, String room) async {}

  /// Sends a saved draft on to wherever this network keeps drafts beyond
  /// this device. Called once typing has paused and on leaving the chat.
  Future<void> syncDraft(RoomDrafts cache, String room);
  bool canReply(Event event);
  bool canChange(Event event, {required bool unsend});
  bool canReact(Event event);

  /// A thread can be started or answered under [event] (#236): the transport
  /// has threads, and so does the network of its [room]. An existing thread
  /// can be read either way.
  bool canThread(Event event, RoomSummary? room) => false;

  /// This network within the thread under the message [root], or null where it
  /// has no threads. Everything the result sends goes to the thread, and it
  /// acts only on events of the thread's own timeline.
  ThreadAdapter? inThread(String root) => null;

  /// The root of the thread a message is in, or null for one in the chat.
  Future<String?> threadOf(String room, String event) async => null;

  /// The sender is a Matrix account that can go on this account's ignore
  /// list (#252). A bridged person cannot: the list is Matrix's own.
  bool canIgnore(Event event, Network service) => false;

  /// Puts the event's sender on the ignore list; only where [canIgnore].
  Future<void> ignore(Event event) =>
      throw UnsupportedError("This network has no ignore list");

  /// Pins the message for everyone in its room, or unpins it (#247); only
  /// where the room's pins say this account may.
  Future<void> pin(Event event, {required bool on}) =>
      throw UnsupportedError("This network has no pinned messages");
  List<String>? reactions(Network service);
  bool multipleReactions(Network service);
  Future<void> react(Event event, String emoji);

  /// Votes in the event's poll for these answers, replacing an earlier
  /// vote; none takes it back (#237). Only where the event has a poll.
  Future<void> vote(Event event, List<String> answers) =>
      throw UnsupportedError("This network has no polls");

  /// A poll can be started in [room] (#237): the transport has them, and so
  /// does the room's network. Not known to is no.
  bool canPoll(RoomSummary? room) => false;

  /// Starts a poll; only where [canPoll].
  Future<void> poll(String room, PollDraft poll) =>
      throw UnsupportedError("This network has no polls");

  /// Whether the event is an open poll its [room]'s network lets someone
  /// end. Who may is the room's to say.
  bool canEndPoll(Event event, RoomSummary? room) =>
      event.poll?.ended == false &&
      event.eventId != null &&
      canPoll(room) &&
      room!.pollEnds;

  /// Ends the event's poll for everyone; only where [canEndPoll].
  Future<void> endPoll(Event event) =>
      throw UnsupportedError("This network has no polls");
  Future<void> retry(Event event, {String? reaction});
  Future<void> hide(Control prefs, Event event);
  Future<void> remove(Event event);
  Future<bool> edit(
    MutationTarget ref,
    Event event,
    String plain,
    String markdown,
  );

  /// Whether [send] and [media] put the message in the chat as they are
  /// called and only answer once the network has, which can take seconds.
  /// Elsewhere the answer is the message being queued.
  bool get showsBeforeConfirmed => false;

  /// Whether a [send] keeps a copy until the message is out, which has to be
  /// told apart from the saved draft it came from: that has to hold the same
  /// words as [send] is called.
  bool get keepsUnsent => false;

  /// Returns a user-facing failure, or null on acceptance.
  Future<String?> send(
    MutationTarget ref,
    String room,
    String plain,
    String markdown,
    Event? reply,
  );

  /// The saved draft of [room] holds the [plain] text of a [send] that failed.
  /// A network that kept a copy of it until then lets go of it.
  void handedBack(String room, String plain) {}

  /// The same for a [file] of [media].
  void handedBackFile(String room, ChatAttachment file) {}
  Future<String?> location(String room, String body, String geo);
  String? mediaIssue(String room, Event? reply);

  /// Sends a file, as an answer to [reply] if there is one. Returns a
  /// user-facing failure, or null on acceptance.
  Future<String?> media(String room, ChatAttachment item, Event? reply);
  // Leave local-only filenames and paths off the console by default.
  void reportReadError(
    String name,
    String? mime,
    Object error,
    StackTrace stack,
  ) {}
}
