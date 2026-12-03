// TextBubble, MessageHolder, TimestampSeparator, DeliveredIndicator, Reaction and
// ConversationTextField adapted from OpenBubbles / BlueBubbles (Apache-2.0).
// Loom supplies projected Matrix events and composer routes; see third_party/openbubbles/NOTICE.
import "dart:async";
import "dart:io";
import "dart:math" as math;

import "package:file_selector/file_selector.dart" show openFile;
import "package:flutter/services.dart";
import "package:flutter_hooks/flutter_hooks.dart";
import "package:flutter_svg/flutter_svg.dart";
import "package:hooks_riverpod/experimental/mutation.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:image_picker/image_picker.dart";
import "package:path_provider/path_provider.dart";
import "package:record/record.dart";

import "attachment_sheet.dart";
import "message_parts.dart";
import "openbubbles/reaction_clipper.dart";
import "providers.dart";
import "shared_media.dart";
import "style.dart";

const Color _sent = blue;
Color _received(BuildContext c) =>
    dark(c) ? const Color(0xff323332) : const Color(0xffe9e9e8);

/// Sheet result for the Edit action; never a reaction key.
const _edit = "\u0000edit";
const _reply = "\u0000reply";
const _delete = "\u0000delete";
const _hide = "\u0000hide";
const _reactions = {
  "love": "❤️",
  "like": "👍",
  "dislike": "👎",
  "laugh": "😂",
  "emphasize": "‼️",
  "question": "❓",
};

class Conversation extends ConsumerStatefulWidget {
  const new({
    required this.session,
    required this.person,
    required this.tick,
    super.key,
    this.initialRoom,
  });
  final LoomSession session;
  final Contact person;
  final String? initialRoom;
  final VoidCallback tick;
  @override
  ConsumerState<Conversation> createState() => _ConversationState();

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<LoomSession>("session", session))
      ..add(DiagnosticsProperty<Contact>("person", person))
      ..add(StringProperty("initialRoom", initialRoom))
      ..add(ObjectFlagProperty<VoidCallback>.has("tick", tick));
  }
}

class _ConversationState extends ConsumerState<Conversation> {
  late Endpoint route = widget.person.routes.firstWhere(
    (r) => r.roomId == widget.initialRoom,
    orElse: () => widget.person.routes.first,
  );
  EventAnnotations? get annotations => widget.session is EventAnnotations
      ? widget.session as EventAnnotations
      : null;
  final draft = TextEditingController();
  final scroll = ScrollController();
  (String, String)? expanded;
  String? error;
  final recorder = AudioRecorder();
  bool recording = false;
  bool capturing = false;
  XFile? photo;
  XFile? document;
  File? voice;
  bool uploading = false;

  /// The message the composer replies to (reply bar A1).
  Event? replyTo;

  /// Newest event per room this device sent a read receipt for.
  final _readUpTo = <String, String>{};

  /// Hidden here at once; the core drops them from later snapshots.
  final _hidden = <(String, String)>{};
  void insert(String value) {
    final selection = draft.selection;
    final start = selection.isValid ? selection.start : draft.text.length;
    draft.value = TextEditingValue(
      text: draft.text.replaceRange(
        start,
        selection.isValid ? selection.end : start,
        value,
      ),
      selection: TextSelection.collapsed(offset: start + value.length),
    );
  }

  Future<void> emoji() async {
    final pick = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: GridView.count(
          shrinkWrap: true,
          crossAxisCount: 6,
          children: [
            for (final symbol in [
              "🙂",
              "❤️",
              "👍",
              "😂",
              "✨",
              "🎉",
              "👀",
              "🙌",
              "💙",
              "🔥",
              "🎶",
              "☕",
              "👏",
              "💯",
              "🌱",
              "📷",
              "🥹",
              "🤝",
            ])
              InkWell(
                onTap: () => Navigator.pop(c, symbol),
                child: Center(
                  child: Text(symbol, style: const TextStyle(fontSize: 28)),
                ),
              ),
          ],
        ),
      ),
    );
    if (mounted && pick != null) insert(pick);
  }

  Future<void> attach() async {
    FocusScope.of(context).unfocus();
    final choice = await showModalBottomSheet<AttachmentChoice>(
      context: context,
      barrierColor: dark(context) ? Colors.transparent : null,
      isScrollControlled: true,
      clipBehavior: Clip.antiAlias,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => const AttachmentSheet(),
    );
    if (!mounted || choice == null) return;
    switch (choice.action) {
      case "Photo":
        setState(() => photo = XFile(choice.path!));
      case "Browse":
        await media(ImageSource.gallery);
      case "Camera":
        await media(ImageSource.camera);
      case "Voice":
        await media(null);
      case "File":
        try {
          final picked = await openFile();
          if (mounted && picked != null) setState(() => document = picked);
        } on Object {
          if (mounted) setState(() => error = "Could not open this file.");
        }
      case "Contact":
        final people = ref
            .read(contactsProvider(widget.session))
            .where((p) => p.kind == Kind.chats);
        final handle = await showModalBottomSheet<String>(
          context: context,
          showDragHandle: true,
          builder: (c) => SafeArea(
            child: ListView(
              children: [
                const Section("Share a contact"),
                for (final p in people)
                  ListTile(
                    title: Text(p.name),
                    subtitle: Text(p.routes.first.handle),
                    leading: Avatar(p, size: 40),
                    onTap: () =>
                        Navigator.pop(c, "${p.name}: ${p.routes.first.handle}"),
                  ),
              ],
            ),
          ),
        );
        if (mounted && handle != null) insert(handle);
      default:
        setState(
          () =>
              error = "${choice.action} is not supported by this session yet.",
        );
    }
  }

  Future<void> media(ImageSource? source) async {
    if (capturing) return;
    setState(() {
      capturing = true;
      error = null;
    });
    try {
      if (source != null) {
        final f = await ImagePicker().pickImage(source: source);
        if (mounted && f != null) setState(() => photo = f);
      } else if (recording) {
        await recorder.stop();
        if (mounted) setState(() => recording = false);
      } else if (await recorder.hasPermission()) {
        final dir = await getTemporaryDirectory();
        if (!mounted) return;
        voice = File(
          "${dir.path}/loom-voice-${DateTime.now().microsecondsSinceEpoch}.m4a",
        );
        await recorder.start(const RecordConfig(), path: voice!.path);
        if (mounted) setState(() => recording = true);
      } else if (mounted) {
        setState(() => error = "Microphone permission is needed to record.");
      }
    } on Object {
      if (mounted) setState(() => error = "Could not capture this attachment.");
    } finally {
      if (mounted) setState(() => capturing = false);
    }
  }

  Future<void> clearVoice() async {
    final f = voice;
    voice = null;
    if (f != null && f.existsSync()) await f.delete();
  }

  @override
  void dispose() {
    unawaited(recorder.dispose().whenComplete(clearVoice));
    draft.dispose();
    scroll.dispose();
    super.dispose();
  }

  Future<void> send() async {
    final text = draft.text.trim();
    if (text.isEmpty) return;
    widget.tick();
    setState(() => error = null);
    final target = route;
    final quoted = replyTo;
    if (quoted != null) {
      try {
        await widget.session.reply(
          roomId: quoted.roomId,
          itemId: quoted.id,
          body: text,
        );
        if (!mounted) return;
        setState(() => replyTo = null);
        draft.clear();
      } on Object {
        if (mounted) setState(() => error = "Reply not sent.");
      }
      return;
    }
    if (await submitText(ref, widget.session, target.roomId, text)) {
      if (!mounted || route != target || draft.text.trim() != text) return;
      draft.clear();
      if (scroll.hasClients) {
        if (MediaQuery.disableAnimationsOf(context)) {
          scroll.jumpTo(0);
        } else {
          scroll.animateTo(
            0,
            duration: const Duration(milliseconds: 150),
            curve: Curves.easeOut,
          );
        }
      }
    }
  }

  Network networkOf(String roomId) => widget.person.routes
      .firstWhere((r) => r.roomId == roomId, orElse: () => route)
      .network;

  /// D4 chip order: the network with the newest message first. Typing never
  /// reorders; only a message does.
  List<Endpoint> order(List<Event> events) {
    final last = <String, DateTime>{
      for (final e in events) e.roomId: e.time,
    };
    final epoch = DateTime.fromMillisecondsSinceEpoch(0);
    return [...widget.person.routes]..sort(
      (a, b) => (last[b.roomId] ?? epoch).compareTo(last[a.roomId] ?? epoch),
    );
  }

  void pickRoute(Endpoint r) {
    if (r == route) return;
    widget.tick();
    setState(() => route = r);
  }

  Future<void> routes() async {
    widget.tick();
    final picked = await showModalBottomSheet<Endpoint>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Text("Send via", style: type(24, FontWeight.w500)),
            ),
            for (final r in widget.person.routes)
              ListTile(
                leading: Mark(r.network, size: 36),
                title: Text(r.network.label),
                subtitle: Text(r.handle),
                trailing: r == route ? const Icon(Symbols.check_rounded) : null,
                onTap: () => Navigator.pop(c, r),
              ),
          ],
        ),
      ),
    );
    if (mounted && picked != null) setState(() => route = picked);
  }

  Future<void> react(Event e) async {
    widget.tick();
    final picked = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Wrap(
            alignment: WrapAlignment.center,
            children: [
              ListTile(
                leading: const Icon(Symbols.reply_rounded),
                title: const Text("Reply"),
                onTap: () => Navigator.pop(c, _reply),
              ),
              if (e.delivery != Delivery.received && e.media == null)
                ListTile(
                  leading: const Icon(Symbols.edit_rounded),
                  title: const Text("Edit"),
                  onTap: () => Navigator.pop(c, _edit),
                ),
              if (e.delivery != Delivery.received)
                ListTile(
                  leading: const Icon(Symbols.delete_rounded),
                  title: const Text("Delete for everyone"),
                  onTap: () => Navigator.pop(c, _delete),
                )
              else
                ListTile(
                  leading: const Icon(Symbols.visibility_off_rounded),
                  title: const Text("Delete for me"),
                  onTap: () => Navigator.pop(c, _hide),
                ),
              for (final key in _reactions.keys)
                IconButton(
                  tooltip: key,
                  onPressed: () => Navigator.pop(c, key),
                  icon: SvgPicture.asset(
                    "third_party/openbubbles/assets/$key-white.svg",
                    width: 24,
                    height: 24,
                    colorFilter: ColorFilter.mode(
                      Theme.of(c).colorScheme.onSurface,
                      BlendMode.srcIn,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    if (mounted && picked == _edit) return await edit(e);
    if (mounted && picked == _reply) {
      setState(() {
        replyTo = e;
        if (route.roomId != e.roomId) {
          route = widget.person.routes.firstWhere((r) => r.roomId == e.roomId);
        }
      });
      return;
    }
    if (mounted && picked == _hide) {
      setState(() => _hidden.add((e.roomId, e.id)));
      try {
        await widget.session.hideForMe(roomId: e.roomId, itemId: e.id);
      } on Object {
        if (mounted) {
          setState(() {
            _hidden.remove((e.roomId, e.id));
            error = "Could not delete this message for you.";
          });
        }
      }
      return;
    }
    if (mounted && picked == _delete) {
      try {
        await widget.session.redact(roomId: e.roomId, itemId: e.id);
      } on Object {
        if (mounted) setState(() => error = "Delete not confirmed.");
      }
      return;
    }
    if (mounted && picked != null) {
      try {
        await widget.session.react(
          roomId: e.roomId,
          itemId: e.id,
          key: _reactions[picked]!,
        );
      } on Object {
        if (mounted) setState(() => error = "Reaction not confirmed.");
      }
    }
  }

  Future<void> edit(Event e) async {
    final field = TextEditingController(text: e.body);
    final body = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text("Edit message"),
        content: TextField(
          controller: field,
          autofocus: true,
          minLines: 1,
          maxLines: 6,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text("Cancel"),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, field.text.trim()),
            child: const Text("Save"),
          ),
        ],
      ),
    );
    field.dispose();
    if (!mounted || body == null || body.isEmpty || body == e.body) return;
    if (!await submitEdit(ref, widget.session, e, body) && mounted) {
      setState(() => error = "Edit not confirmed.");
    }
  }

  @override
  Widget build(BuildContext c) {
    final p = widget.person;
    final s = ref.watch(mergedConversationProvider(widget.session, p.id));
    final list = [
      for (final Event e in s.value?.unlock ?? const <Event>[])
        if (!_hidden.contains((e.roomId, e.id))) e,
    ];
    final command = ref.watch(sendMessage((widget.session, route.roomId)));
    final sending = command is MutationPending || uploading;
    final rooms = {
      for (final r
          in ref.watch(roomListProvider(widget.session)).value?.unlock ??
              const <RoomSummary>[])
        r.id: r,
    };
    // Faces only make sense with more than one other reader possible.
    final group = p.routes.any((r) => rooms[r.roomId]?.isDirect == false);
    _markRead(list);
    // Each reader's receipt sits on the newest event they read; show it under
    // the last of your messages at or before that event, per room.
    final facesAt = <(String, String), List<ReadReceipt>>{};
    final lastOwnIn = <String, Event>{};
    for (final e in list) {
      if (e.delivery != Delivery.received && e.delivery != Delivery.system) {
        lastOwnIn[e.roomId] = e;
      }
      final own = lastOwnIn[e.roomId];
      if (own != null && e.readers.isNotEmpty) {
        (facesAt[(own.roomId, own.id)] ??= []).addAll(e.readers);
      }
    }
    final lastRead = list
        .where((e) => facesAt.containsKey((e.roomId, e.id)))
        .lastOrNull;
    return Scaffold(
      backgroundColor: dark(c) ? null : Colors.white,
      appBar: AppBar(
        actions: [
          IconButton(
            tooltip: "Shared media",
            icon: const Icon(Symbols.photo_library_rounded),
            onPressed: () => go<void>(c, SharedMediaPage(p, widget.session)),
          ),
        ],
        titleSpacing: 0,
        title: Row(
          children: [
            Hero(tag: p.id, child: Avatar(p, size: 36, badges: false)),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(p.name, style: type(18, FontWeight.w600)),
                  Text(
                    p.routes.map((r) => r.network.label).join(" · "),
                    style: type(12, FontWeight.w400, muted(c)),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            if (p.routes.length > 1)
              _NetworkChips(
                routes: order(list),
                current: route,
                onPick: pickRoute,
              )
            else
              const SizedBox(height: 4),
            Expanded(
              child: Builder(
                builder: (c) {
                  if (!s.hasValue || s.hasError) {
                    return Center(
                      child: Text(
                        s.hasError
                            ? "Timeline unavailable."
                            : "Loading messages…",
                      ),
                    );
                  }
                  return ListView.builder(
                    controller: scroll,
                    reverse: true,
                    physics: const BouncingScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                    itemCount: list.length,
                    itemBuilder: (c, j) {
                      final i = list.length - j - 1;
                      final e = list[i];
                      final prev = i > 0 ? list[i - 1] : null;
                      final next = j > 0 ? list[i + 1] : null;
                      if (e.delivery == Delivery.system) {
                        return Center(
                          child: Padding(
                            padding: const EdgeInsets.all(8),
                            child: Text(
                              e.body,
                              style: type(13, FontWeight.w400, muted(c)),
                            ),
                          ),
                        );
                      }
                      final own = e.delivery != Delivery.received;
                      bool same(Event? x) =>
                          x != null &&
                          x.delivery != Delivery.system &&
                          x.roomId == e.roomId &&
                          (x.delivery != Delivery.received) == own;
                      final tail =
                          !same(next) ||
                          next!.time.difference(e.time).inMinutes.abs() > 1;
                      final key = (e.roomId, e.id);
                      final reaction = e.reactions.keys.firstOrNull;
                      final read =
                          annotations?.readTime(e.roomId, e.id) ?? e.readAt;
                      final tapped = expanded == key;
                      final status = read != null
                          ? "Read"
                          : switch (e.delivery) {
                              Delivery.received => "Received",
                              Delivery.queued => "Sending…",
                              Delivery.failed => "Not sent",
                              Delivery.delivered => "Delivered",
                              Delivery.read => "Read",
                              _ => "Sent",
                            };
                      return Padding(
                        key: ValueKey(key),
                        padding: EdgeInsets.only(
                          top: prev == null
                              ? 0
                              : same(prev) &&
                                    e.time
                                            .difference(prev.time)
                                            .inMinutes
                                            .abs() <=
                                        1
                              ? 2
                              : 7,
                        ),
                        child: Column(
                          crossAxisAlignment: own
                              ? CrossAxisAlignment.end
                              : CrossAxisAlignment.start,
                          children: [
                            if (p.routes.length > 1 &&
                                (prev == null || prev.roomId != e.roomId))
                              _Bookend(network: networkOf(e.roomId)),
                            if (prev == null ||
                                e.time.difference(prev.time).inMinutes.abs() >
                                    30)
                              Center(
                                child: Padding(
                                  padding: const EdgeInsets.all(14),
                                  child: _stamp(
                                    DateUtils.isSameDay(e.time, DateTime.now())
                                        ? "Today"
                                        : MaterialLocalizations.of(c)
                                              .formatShortDate(e.time),
                                    clock(e.time),
                                  ),
                                ),
                              ),
                            Padding(
                              padding: EdgeInsets.only(
                                top: reaction != null ? 12 : 0,
                              ),
                              child: GestureDetector(
                                onTap:
                                    e.delivery == Delivery.failed &&
                                        e.rejected == null
                                    ? () => unawaited(retry(e))
                                    : () => setState(
                                        () => expanded = tapped ? null : key,
                                      ),
                                onLongPress: () => react(e),
                                child: Stack(
                                  clipBehavior: Clip.none,
                                  children: [
                                    ClipRRect(
                                      borderRadius: BorderRadius.only(
                                        topLeft: const Radius.circular(20),
                                        topRight: const Radius.circular(20),
                                        bottomLeft: Radius.circular(
                                          !own && tail ? 6 : 20,
                                        ),
                                        bottomRight: Radius.circular(
                                          own && tail ? 6 : 20,
                                        ),
                                      ),
                                      child: Container(
                                        constraints: BoxConstraints(
                                          maxWidth: math.min(
                                            480,
                                            MediaQuery.sizeOf(c).width * .78,
                                          ),
                                          minHeight: 40,
                                        ),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 13,
                                          vertical: 9,
                                        ),
                                        decoration: BoxDecoration(
                                          color: e.delivery == Delivery.failed
                                              ? null
                                              : own
                                              ? _sent
                                              : _received(c),
                                          border: e.delivery == Delivery.failed
                                              ? Border.all(
                                                  color: Theme.of(
                                                    c,
                                                  ).colorScheme.error,
                                                  width: 1.5,
                                                )
                                              : null,
                                          borderRadius: BorderRadius.circular(
                                            20,
                                          ),
                                        ),
                                        child: _content(c, e, own),
                                      ),
                                    ),
                                    if (reaction != null)
                                      Positioned(
                                        top: -14,
                                        left: own ? -20 : null,
                                        right: own ? null : -20,
                                        child: Semantics(
                                          label:
                                              'Reactions: ${e.reactions.entries.map((r) => "${r.key} ${r.value}").join(", ")}',
                                          child: Stack(
                                            children: [
                                              ClipPath(
                                                clipper: ReactionBorderClipper(
                                                  isFromMe: own,
                                                ),
                                                child: ColoredBox(
                                                  color: dark(c)
                                                      ? Theme.of(
                                                          c,
                                                        ).scaffoldBackgroundColor
                                                      : Colors.white,
                                                  child: const SizedBox.square(
                                                    dimension: 37,
                                                  ),
                                                ),
                                              ),
                                              ClipPath(
                                                clipper: ReactionClipper(
                                                  isFromMe: own,
                                                ),
                                                child: Container(
                                                  width: 35,
                                                  height: 35,
                                                  color: _sent,
                                                  alignment: own
                                                      ? Alignment.topRight
                                                      : Alignment.topLeft,
                                                  child: SizedBox.square(
                                                    dimension: 28,
                                                    child: Center(
                                                      child: Text(
                                                        _reactions[reaction] ??
                                                            reaction,
                                                        style: const TextStyle(
                                                          fontSize: 16,
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                            if (own && !tapped)
                              DeliveryLine(
                                event: e,
                                readers: facesAt[key] ?? const [],
                                group: group,
                                showRead: e == lastRead,
                                names: (id) => _name(list, id),
                              ),
                            if (tapped)
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  15,
                                  3,
                                  15,
                                  0,
                                ),
                                child: _stamp(
                                  status,
                                  e.delivery == Delivery.read && read == null
                                      ? ""
                                      : clock(read ?? e.time),
                                  tapped
                                      ? p.routes
                                            .firstWhere(
                                              (r) => r.roomId == e.roomId,
                                            )
                                            .network
                                            .label
                                      : null,
                                ),
                              ),
                          ],
                        ),
                      );
                    },
                  );
                },
              ),
            ),
            if (error != null || command is MutationError)
              Text(
                error ?? "Send not confirmed. Check the conversation before trying again.",
              ),
            if (photo != null || voice != null || document != null)
              ListTile(
                leading: photo == null
                    ? Icon(
                        document == null
                            ? Symbols.mic_rounded
                            : Symbols.description_rounded,
                      )
                    : Image.file(
                        File(photo!.path),
                        width: 40,
                        height: 40,
                        fit: BoxFit.cover,
                      ),
                title: Text(
                  recording
                      ? "Recording…"
                      : photo != null
                      ? "Photo draft"
                      : document?.name ?? "Voice draft",
                ),
                subtitle: Text(
                  uploading ? "Sending…" : "Tap send to share it here.",
                ),
                trailing: recording
                    ? null
                    : IconButton(
                        tooltip: "Discard draft",
                        onPressed: () async {
                          await clearVoice();
                          if (mounted) {
                            setState(() {
                              photo = null;
                              document = null;
                            });
                          }
                        },
                        icon: const Icon(Symbols.close_rounded),
                      ),
              ),
            _SendLabel(
              routes: order(list),
              current: route,
              onTap: routes,
              onPick: pickRoute,
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  IconButton(
                    tooltip: "Attachments",
                    onPressed:
                        sending ||
                            capturing ||
                            voice != null ||
                            photo != null ||
                            document != null
                        ? null
                        : attach,
                    icon: const Icon(Symbols.add_rounded),
                  ),
                  Expanded(
                    child: Container(
                      decoration: BoxDecoration(
                        color: plate(c),
                        borderRadius: BorderRadius.circular(26),
                      ),
                      clipBehavior: Clip.antiAlias,
                      // With a hardware keyboard, Enter sends and Shift+Enter
                      // adds a line.
                      child: CallbackShortcuts(
                        bindings: {
                          if (kIsWeb ||
                              defaultTargetPlatform == TargetPlatform.linux ||
                              defaultTargetPlatform == TargetPlatform.macOS ||
                              defaultTargetPlatform == TargetPlatform.windows)
                            const SingleActivator(
                              LogicalKeyboardKey.enter,
                            ): () =>
                                unawaited(send()),
                        },
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (replyTo case final r?)
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  14,
                                  6,
                                  4,
                                  0,
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      Symbols.reply_rounded,
                                      size: 16,
                                      color: muted(c),
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      r.delivery == Delivery.received
                                          ? p.name
                                          : "You",
                                      style: type(
                                        13,
                                        FontWeight.w600,
                                        Theme.of(c).colorScheme.primary,
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        r.media != null ? "Photo" : r.body,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: type(
                                          13,
                                          FontWeight.w400,
                                          muted(c),
                                        ),
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: "Cancel reply",
                                      visualDensity: VisualDensity.compact,
                                      iconSize: 18,
                                      onPressed: () =>
                                          setState(() => replyTo = null),
                                      icon: const Icon(Symbols.close_rounded),
                                    ),
                                  ],
                                ),
                              ),
                            TextField(
                              controller: draft,
                              readOnly: sending,
                              maxLines: 14,
                              minLines: 1,
                              keyboardType: TextInputType.multiline,
                              textCapitalization: TextCapitalization.sentences,
                              style: const TextStyle(
                                fontSize: 15,
                                fontFamily: textFamily,
                              ),
                              decoration: InputDecoration(
                                hintText: "Message",
                                filled: false,
                                isDense: true,
                                contentPadding: const EdgeInsets.fromLTRB(
                                  16,
                                  14,
                                  4,
                                  14,
                                ),
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                                border: InputBorder.none,
                                suffixIcon: ValueListenableBuilder(
                                  valueListenable: draft,
                                  builder: (c, v, _) => Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      IconButton(
                                        tooltip: "Emoji",
                                        onPressed: sending ? null : emoji,
                                        icon: const Icon(
                                          Symbols.sentiment_satisfied_rounded,
                                        ),
                                      ),
                                      if (recording)
                                        IconButton(
                                          tooltip: "Stop recording",
                                          onPressed: capturing
                                              ? null
                                              : () => media(null),
                                          icon: const Icon(
                                            Symbols.stop_rounded,
                                          ),
                                        )
                                      else if (!recording &&
                                          (photo != null ||
                                              document != null ||
                                              voice != null))
                                        IconButton(
                                          tooltip: "Send attachment",
                                          onPressed: sending ? null : sendDraft,
                                          icon: const Icon(
                                            Symbols.arrow_circle_up_rounded,
                                            color: _sent,
                                            size: 28,
                                          ),
                                        )
                                      else if (v.text.trim().isNotEmpty)
                                        IconButton(
                                          tooltip: "Send message",
                                          onPressed:
                                              sending ||
                                                  voice != null ||
                                                  photo != null ||
                                                  document != null
                                              ? null
                                              : send,
                                          icon: Icon(
                                            Symbols.arrow_circle_up_rounded,
                                            color: v.text.trim().isEmpty
                                                ? muted(c)
                                                : _sent,
                                            size: 28,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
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

  /// Bubble body: the quoted reply, then media or text. A failed message is
  /// an outline, so its text takes the error colour.
  Widget _content(BuildContext c, Event e, bool own) {
    final scheme = Theme.of(c).colorScheme;
    final ink = e.delivery == Delivery.failed
        ? scheme.error
        : own || dark(c)
        ? Colors.white
        : Colors.black;
    final text = Text(
      e.body,
      style: Typography.englishLike2021.bodyMedium!.copyWith(
        fontFamily: textFamily,
        fontSize: 15,
        height: Typography.englishLike2021.bodyMedium!.height! * .85,
        color: ink,
      ),
    );
    final media = e.media;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (e.reply case final q?) ReplyQuoteView(quote: q, color: ink),
        if (media != null) ...[
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: MediaView(session: widget.session, media: media),
          ),
          if (media.caption case final cap? when cap.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(cap, style: text.style),
          ],
        ] else
          text,
      ],
    );
  }

  /// Re-sends with the original transaction ID; never a second copy.
  Future<void> retry(Event e) async {
    widget.tick();
    try {
      await widget.session.retry(roomId: e.roomId, itemId: e.id);
    } on Object {
      if (mounted) setState(() => error = "Retry failed.");
    }
  }

  /// Sends a read receipt when a room's newest event changes while open.
  void _markRead(List<Event> list) {
    for (final r in widget.person.routes) {
      final newest = list.where((e) => e.roomId == r.roomId).lastOrNull;
      if (newest == null || _readUpTo[r.roomId] == newest.id) continue;
      _readUpTo[r.roomId] = newest.id;
      unawaited(
        widget.session.markRead(roomId: r.roomId).catchError((Object _) {}),
      );
    }
  }

  /// A reader's display name from their messages in this chat, else the
  /// Matrix ID's localpart.
  String _name(List<Event> list, String userId) =>
      widget.person.routes.length == 1 && widget.person.kind == Kind.chats
      ? widget.person.name
      : userId.split(":").first.replaceFirst("@", "");

  /// Sends the photo, file or voice draft through the core's send queue.
  Future<void> sendDraft() async {
    final path = photo?.path ?? document?.path ?? voice?.path;
    if (path == null || uploading) return;
    widget.tick();
    setState(() {
      uploading = true;
      error = null;
    });
    try {
      final bytes = await File(path).readAsBytes();
      final name = path.split("/").last;
      final ext = name.split(".").last.toLowerCase();
      final mime = switch (ext) {
        "jpg" || "jpeg" => "image/jpeg",
        "png" => "image/png",
        "gif" => "image/gif",
        "webp" => "image/webp",
        "heic" => "image/heic",
        "m4a" => "audio/mp4",
        "pdf" => "application/pdf",
        _ => "application/octet-stream",
      };
      int? w;
      int? h;
      if (mime.startsWith("image/")) {
        try {
          final img = await decodeImageFromList(bytes);
          (w, h) = (img.width, img.height);
          img.dispose();
        } on Object {
          // Size is optional metadata.
        }
      }
      final caption = draft.text.trim();
      await widget.session.sendMedia(
        roomId: route.roomId,
        bytes: bytes,
        filename: name,
        mimetype: mime,
        caption: caption.isEmpty ? null : caption,
        width: w,
        height: h,
      );
      await clearVoice();
      if (!mounted) return;
      draft.clear();
      setState(() {
        photo = null;
        document = null;
      });
    } on Object {
      if (mounted) setState(() => error = "Attachment not sent.");
    } finally {
      if (mounted) setState(() => uploading = false);
    }
  }

  Widget _stamp(String label, String time, [String? network]) => Text.rich(
    TextSpan(
      style: type(12, FontWeight.w400, muted(context)).merge(figures),
      children: [
        TextSpan(
          text: "$label ",
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        TextSpan(text: time),
        if (network != null) TextSpan(text: " · $network"),
      ],
    ),
  );

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<Endpoint>("route", route))
      ..add(
        DiagnosticsProperty<EventAnnotations?>("annotations", annotations),
      )
      ..add(DiagnosticsProperty<TextEditingController>("draft", draft))
      ..add(DiagnosticsProperty<ScrollController>("scroll", scroll))
      ..add(
        DiagnosticsProperty<(String, String)?>("expanded", expanded),
      )
      ..add(StringProperty("error", error))
      ..add(DiagnosticsProperty<AudioRecorder>("recorder", recorder))
      ..add(DiagnosticsProperty<bool>("recording", recording))
      ..add(DiagnosticsProperty<bool>("capturing", capturing))
      ..add(DiagnosticsProperty<XFile?>("photo", photo))
      ..add(DiagnosticsProperty<XFile?>("document", document))
      ..add(DiagnosticsProperty<File?>("voice", voice))
      ..add(DiagnosticsProperty<bool>("uploading", uploading))
      ..add(DiagnosticsProperty<Event?>("replyTo", replyTo));
  }
}

/// Combined timeline: where one network's stretch starts, its logo, name and
/// a hairline (Parker 23:58, bookend A).
class _Bookend extends StatelessWidget {
  const new({required this.network});
  final Network network;
  @override
  Widget build(BuildContext c) => Padding(
    padding: const EdgeInsets.fromLTRB(0, 14, 0, 6),
    child: Row(
      children: [
        Mark(network, size: 16),
        const SizedBox(width: 6),
        Text(network.label, style: type(12, FontWeight.w600, muted(c))),
        const SizedBox(width: 10),
        Expanded(
          child: Divider(
            height: 1,
            thickness: .5,
            color: muted(c).withValues(alpha: .4),
          ),
        ),
      ],
    ),
  );

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(EnumProperty<Network>("network", network));
  }
}

/// D4 network chip row: shown only with more than one network, in the bottom
/// bar's pill style; the selected chip is where sends go. No "All".
class _NetworkChips extends StatelessWidget {
  const new({
    required this.routes,
    required this.current,
    required this.onPick,
  });
  final List<Endpoint> routes;
  final Endpoint current;
  final ValueChanged<Endpoint> onPick;

  @override
  Widget build(BuildContext c) => SizedBox(
    height: 52,
    child: ListView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      children: [
        for (final r in routes)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Semantics(
              button: true,
              selected: r == current,
              label: r.network.label,
              child: Material(
                color: r == current
                    ? Theme.of(c).colorScheme.secondaryContainer
                    : plate(c),
                shape: const StadiumBorder(),
                child: InkWell(
                  customBorder: const StadiumBorder(),
                  onTap: () => onPick(r),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      children: [
                        Mark(r.network, size: 18),
                        if (r == current) ...[
                          const SizedBox(width: 6),
                          Text(
                            r.network.label,
                            style: type(13, FontWeight.w600),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    ),
  );

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(IterableProperty<Endpoint>("routes", routes))
      ..add(DiagnosticsProperty<Endpoint>("current", current))
      ..add(ObjectFlagProperty<ValueChanged<Endpoint>>.has("onPick", onPick));
  }
}

/// D4 label above the composer: the logo and the network name in its brand
/// colour. Tap opens the Send via sheet; a horizontal swipe steps through the
/// chips; press, hold and slide up picks from a list that grows out of the
/// label (locked 22:14, "YES THAT"), with the current network under the
/// thumb. Releasing off the list cancels.
class _SendLabel extends HookWidget {
  const new({
    required this.routes,
    required this.current,
    required this.onTap,
    required this.onPick,
  });
  final List<Endpoint> routes;
  final Endpoint current;
  final VoidCallback onTap;
  final ValueChanged<Endpoint> onPick;

  static const _row = 44.0;

  @override
  Widget build(BuildContext c) {
    final portal = useMemoized(OverlayPortalController.new);
    final link = useMemoized(LayerLink.new);
    final hover = useState<int?>(null);
    final drag = useState<double>(0);
    // Most recent nearest the thumb: the list reads upward from the label.
    final stack = [current, ...routes.where((r) => r != current)];
    void step(int by) {
      final i = routes.indexOf(current);
      final next = routes[(i + by).clamp(0, routes.length - 1)];
      if (next != current) onPick(next);
    }

    final label = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Mark(current.network, size: 16),
        const SizedBox(width: 6),
        Text(
          current.network.label,
          style: type(13, FontWeight.w600, ink(current.network)),
        ),
        if (routes.length > 1)
          Icon(Symbols.unfold_more_rounded, size: 16, color: muted(c)),
      ],
    );
    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 2, 20, 0),
        child: CompositedTransformTarget(
          link: link,
          child: OverlayPortal(
            controller: portal,
            overlayChildBuilder: (_) => CompositedTransformFollower(
              link: link,
              targetAnchor: Alignment.bottomLeft,
              followerAnchor: Alignment.bottomLeft,
              offset: const Offset(-12, 6),
              child: Align(
                alignment: Alignment.bottomLeft,
                child: Material(
                  color: Theme.of(c).colorScheme.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(18),
                  elevation: 0,
                  child: SizedBox(
                    width: 220,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final (i, r) in stack.indexed.toList().reversed)
                          Container(
                            height: _row,
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            decoration: BoxDecoration(
                              color: hover.value == i
                                  ? Theme.of(c).colorScheme.secondaryContainer
                                  : null,
                              borderRadius: BorderRadius.circular(18),
                            ),
                            child: Row(
                              children: [
                                Mark(r.network, size: 20),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    r.network.label,
                                    style: type(
                                      14,
                                      FontWeight.w600,
                                      ink(r.network),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            child: Tooltip(
              message: "Send via ${current.network.label}",
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onTap,
                onHorizontalDragStart: (_) => drag.value = 0,
                onHorizontalDragUpdate: (d) => drag.value += d.delta.dx,
                onHorizontalDragEnd: (_) {
                  if (drag.value.abs() > 24) step(drag.value < 0 ? 1 : -1);
                },
                onLongPressStart: (_) {
                  if (routes.length < 2) return;
                  hover.value = 0;
                  portal.show();
                  unawaited(HapticFeedback.selectionClick());
                },
                onLongPressMoveUpdate: (d) {
                  if (!portal.isShowing) return;
                  final up = -d.localOffsetFromOrigin.dy;
                  final i = (up / _row).floor();
                  final next =
                      d.localOffsetFromOrigin.dx.abs() > 220 ||
                          i < 0 ||
                          i >= stack.length
                      ? null
                      : i;
                  if (next != hover.value) {
                    hover.value = next;
                    if (next != null) {
                      unawaited(HapticFeedback.selectionClick());
                    }
                  }
                },
                onLongPressEnd: (_) {
                  if (!portal.isShowing) return;
                  portal.hide();
                  if (hover.value case final i?) onPick(stack[i]);
                  hover.value = null;
                },
                child: SizedBox(height: 28, child: label),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(IterableProperty<Endpoint>("routes", routes))
      ..add(DiagnosticsProperty<Endpoint>("current", current))
      ..add(ObjectFlagProperty<VoidCallback>.has("onTap", onTap))
      ..add(ObjectFlagProperty<ValueChanged<Endpoint>>.has("onPick", onPick));
  }
}
