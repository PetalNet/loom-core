import "package:flutter/widgets.dart";
import "package:flutter_hooks/flutter_hooks.dart";
import "package:hooks_riverpod/experimental/mutation.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";

import "../composer/application/room_drafts.dart";
import "../openbubbles/application/alerts.dart";
import "../openbubbles/application/contacts.dart";
import "../openbubbles/application/drafts.dart";
import "../openbubbles/application/network.dart" as apple;
import "../session/domain/session.dart";
import "../settings/application/control.dart";
import "chat_adapter.dart";

final class OpenBubblesChatAdapter extends ChatAdapter {
  const new(this.network, this.session, {this.readOnly = false});
  final apple.OpenBubblesNetwork network;
  final LoomSession session;
  @override
  final bool readOnly;
  @override
  bool get members => false;
  @override
  bool get linkPreviews => false;
  @override
  bool get canRetry => false;
  @override
  bool get showsBeforeConfirmed => true;
  @override
  bool get keepsUnsent => true;
  @override
  bool nativeVoice(Network service) => true;
  @override
  bool showBadge(Network service) => true;
  @override
  String removalNotice(Network service) =>
      "Also removed on ${service.label} for everyone";
  @override
  String get draftOwner => localApple;
  apple.Direct? _direct(String room) =>
      readOnly ? null : localDirect(room, network);
  apple.Wire? _row(Event event) =>
      network.chats[_direct(event.roomId)]?[event.id];
  @override
  VoidCallback listenConnection(Ref ref, ValueChanged<Link> report) {
    if (readOnly) return () {};
    Link? previous;
    void changed() {
      final Link link = network.connected
          ? .connected
          : network.state["lifecycle"] == "connecting"
          ? .reconnecting
          : .offline;
      if (previous == link) return;
      previous = link;
      report(link);
    }

    network.addListener(changed);
    changed();
    return () => network.removeListener(changed);
  }

  @override
  Widget? visibility(String room) {
    final apple.Direct? direct = _direct(room);
    if (direct == null) return null;
    return HookBuilder(
      key: ValueKey(room),
      builder: (context) {
        useVisibleIMessage(context, direct.sender, direct.peer);
        return const SizedBox.shrink();
      },
    );
  }

  @override
  Future<bool> older(String room) async => true;
  @override
  Future<ChatDraft> load(RoomDrafts cache, String room) async {
    // First what the app was last closed on, so the draft holds it. Both take
    // their place now: nothing saved from here on comes between them.
    final apple.Direct? route = _direct(room);
    final Future<void> recovering = route == null
        ? Future.value()
        : network.recoverUnsent(route);
    final Future<AppleDraft> loading = loadAppleDraft(room);
    await recovering;
    final AppleDraft saved = await loading;
    final apple.Direct? direct = _direct(room);
    final String? reply = saved.reply;
    if (direct == null || reply == null) return (text: saved.text, reply: null);
    final Event? target = localEvents(
      session.userId(),
      room,
      direct,
      network.chats[direct]!,
    ).where((e) => e.id == reply).firstOrNull;
    return (text: saved.text, reply: target);
  }

  @override
  Future<void> save(RoomDrafts cache, String room, ChatDraft draft) async {
    if (!readOnly) await saveAppleDraft(room, draft.text, draft.reply?.id);
  }

  // iMessage lives on this phone alone, and so do its drafts.
  @override
  Future<void> syncDraft(RoomDrafts cache, String room) async {}

  @override
  bool canReply(Event event) =>
      network.connected && apple.canRespond(_row(event));
  @override
  bool canChange(Event event, {required bool unsend}) {
    final apple.Wire? row = _row(event);
    return network.connected &&
        row != null &&
        apple.canChange(row, unsend: unsend);
  }

  @override
  bool canReact(Event event) => canReply(event);
  @override
  List<String> reactions(Network service) => apple.tapbacks.values.toList();
  @override
  bool multipleReactions(Network service) => false;
  Future<bool> _change(
    Event event,
    String action, {
    String? text,
    String? reaction,
  }) async {
    final apple.Direct? direct = _direct(event.roomId);
    return direct != null &&
        await network.changeMessage(
          direct,
          event.id,
          action,
          text: text,
          reaction: reaction,
        );
  }

  @override
  Future<void> react(Event event, String emoji) async {
    final String? key = apple.tapbacks.entries
        .where((e) => e.value == emoji)
        .firstOrNull
        ?.key;
    if (key == null || !await _change(event, "reaction", reaction: key)) {
      throw StateError("Reaction not confirmed");
    }
  }

  @override
  Future<void> retry(Event event, {String? reaction}) async =>
      throw UnsupportedError("No automatic retries");
  @override
  Future<void> hide(Control prefs, Event event) async {
    if (readOnly) throw UnsupportedError("Read only");
    await prefs.set("hidden.${event.id}", true, scope: roomScope(event.roomId));
  }

  @override
  Future<void> remove(Event event) async {
    if (!await _change(event, "unsend")) {
      throw StateError("Delete not confirmed");
    }
  }

  @override
  Future<bool> edit(
    MutationTarget ref,
    Event event,
    String plain,
    String markdown,
  ) => _change(event, "edit", text: plain);

  /// Why a send failed. It never left while iMessage is away.
  String _failure(String unconfirmed) =>
      network.error ??
      (network.connected
          ? unconfirmed
          : "Reconnect iMessage before trying again.");
  Future<String?> _send(String room, String text, Event? reply) async {
    final apple.Direct? direct = _direct(room);
    if (direct == null || (reply != null && reply.roomId != room)) {
      return "Check your iMessage account.";
    }
    if (await network.send(direct, text, replyTo: reply?.id)) return null;
    return _failure(
      "iMessage send not confirmed. Check the conversation before trying again.",
    );
  }

  @override
  Future<String?> send(
    MutationTarget ref,
    String room,
    String plain,
    String markdown,
    Event? reply,
  ) => _send(room, plain, reply);
  @override
  void handedBack(String room, String plain) => network.handedBack(room, plain);
  @override
  void handedBackFile(String room, ChatAttachment file) =>
      network.handedBack(room, file.caption, file: file.id);
  @override
  Future<String?> location(String room, String body, String geo) async {
    final text = "$body\n$geo";
    final String? issue = await _send(room, text, null);
    // It never was a draft, so it doesn't become one.
    if (issue != null) handedBack(room, text);
    return issue;
  }

  @override
  String? mediaIssue(String room, Event? reply) {
    if (reply != null) {
      return "Send the reply separately before attaching media.";
    }
    if (!network.connected || _direct(room) == null) {
      return "Reconnect iMessage to send attachments.";
    }
    return null;
  }

  @override
  Future<String?> media(String room, ChatAttachment item, Event? reply) async {
    final apple.Direct? direct = _direct(room);
    if (direct == null) return "Reconnect iMessage to send attachments.";
    if (await network.sendMedia(
      direct,
      item.bytes,
      fileId: item.id,
      name: item.name,
      mime: item.mime,
      caption: item.caption,
      voice: item.voice,
      voiceMs: item.durationMs,
      voiceBars: item.waveform,
    )) {
      return null;
    }
    return _failure(
      "iMessage attachment not confirmed. Check the chat before trying again.",
    );
  }
}
