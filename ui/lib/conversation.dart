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

import "ago.dart";
import "attachment_sheet.dart";
import "openbubbles/reaction_clipper.dart";
import "providers.dart";
import "shared_media.dart";
import "style.dart";

// Bubbles use M3 roles, per the mocks: yours primaryContainer, theirs
// surfaceContainerHigh.
Color _sent(BuildContext c) => Theme.of(c).colorScheme.primaryContainer;
Color _received(BuildContext c) => Theme.of(c).colorScheme.surfaceContainerHigh;

/// Sheet result for the Edit action; never a reaction key.
const _edit = "\u0000edit";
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
              if (e.delivery != Delivery.received)
                ListTile(
                  leading: const Icon(Symbols.edit_rounded),
                  title: const Text("Edit"),
                  onTap: () => Navigator.pop(c, _edit),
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
    final list = s.value?.unlock ?? const <Event>[];
    final command = ref.watch(sendMessage((widget.session, route.roomId)));
    final sending = command is MutationPending;
    // Header per the mocks: 64 dp, 40 dp avatar with its badge, name, and a
    // status line ("Active on X · 2m", from their latest message here).
    final heard = list.where((e) => e.delivery == Delivery.received).lastOrNull;
    final heardOn = heard == null
        ? null
        : p.routes.where((r) => r.roomId == heard.roomId).firstOrNull?.network;
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 64,
        actions: [
          PopupMenuButton<String>(
            tooltip: "More",
            icon: Icon(Symbols.more_vert_rounded, color: muted(c), size: 22),
            onSelected: (_) => go<void>(c, SharedMediaPage(p, widget.session)),
            itemBuilder: (_) => const [
              PopupMenuItem(value: "media", child: Text("Shared media")),
            ],
          ),
          const SizedBox(width: 4),
        ],
        titleSpacing: 0,
        title: Row(
          children: [
            Hero(
              tag: p.id,
              child: Avatar(p, size: 40, active: route.roomId),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    p.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: type(16, FontWeight.w500),
                  ),
                  if (heard != null && heardOn != null)
                    Ago(
                      heard.time,
                      prefix: "Active on ${heardOn.label} · ",
                      style: type(12, FontWeight.w400, muted(c)),
                    )
                  else
                    Text(
                      route.network.label,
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
                  final lastOwn = list
                      .where(
                        (e) =>
                            e.delivery != Delivery.system &&
                            e.delivery != Delivery.received,
                      )
                      .lastOrNull;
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
                        // Mock spacing: 4 dp between bubbles.
                        padding: EdgeInsets.only(top: prev == null ? 0 : 4),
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
                                onTap: () => setState(
                                  () => expanded = tapped ? null : key,
                                ),
                                onLongPress: () => react(e),
                                child: Stack(
                                  clipBehavior: Clip.none,
                                  children: [
                                    ClipRRect(
                                      borderRadius: BorderRadius.circular(20),
                                      child: Container(
                                        constraints: BoxConstraints(
                                          maxWidth: math.min(
                                            480,
                                            MediaQuery.sizeOf(c).width * .78,
                                          ),
                                        ),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 13,
                                          vertical: 9,
                                        ),
                                        color: own ? _sent(c) : _received(c),
                                        child: Text(
                                          e.body,
                                          style: type(
                                            15,
                                            FontWeight.w400,
                                            own
                                                ? Theme.of(
                                                        c,
                                                      )
                                                      .colorScheme
                                                      .onPrimaryContainer
                                                : Theme.of(
                                                    c,
                                                  ).colorScheme.onSurface,
                                          ).copyWith(height: 20 / 15),
                                        ),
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
                                                  color: _sent(c),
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
                            if (tapped ||
                                e == lastOwn ||
                                e.delivery == Delivery.failed ||
                                e.delivery == Delivery.queued)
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
                subtitle: const Text(
                  "Local only. Media sending is not available.",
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
            // Composer per the mocks: add_circle, a 48 dp surfaceContainer
            // field with the emoji button, and a separate 48 dp
            // primaryContainer circle (mic when empty on devices that can
            // record, otherwise send).
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  SizedBox(
                    height: 48,
                    child: IconButton(
                      tooltip: "Attachments",
                      color: Theme.of(c).colorScheme.onSurfaceVariant,
                      onPressed:
                          sending ||
                              capturing ||
                              voice != null ||
                              photo != null ||
                              document != null
                          ? null
                          : attach,
                      icon: const Icon(Symbols.add_circle_rounded, size: 24),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 48),
                      decoration: BoxDecoration(
                        color: Theme.of(c).colorScheme.surfaceContainer,
                        borderRadius: BorderRadius.circular(24),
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
                        child: TextField(
                          controller: draft,
                          readOnly: sending,
                          maxLines: 14,
                          minLines: 1,
                          keyboardType: TextInputType.multiline,
                          textCapitalization: TextCapitalization.sentences,
                          style: type(
                            15,
                            FontWeight.w400,
                            Theme.of(c).colorScheme.onSurface,
                          ),
                          decoration: InputDecoration(
                            hintText: "Message",
                            hintStyle: type(15, FontWeight.w400, muted(c)),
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
                            suffixIcon: IconButton(
                              tooltip: "Emoji",
                              color: muted(c),
                              onPressed: sending ? null : emoji,
                              icon: const Icon(Symbols.mood_rounded, size: 22),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ValueListenableBuilder(
                    valueListenable: draft,
                    builder: (c, v, _) {
                      final cs = Theme.of(c).colorScheme;
                      final typed = v.text.trim().isNotEmpty;
                      final (tip, icon, action) = recording
                          ? (
                              "Stop recording",
                              Symbols.stop_rounded,
                              capturing ? null : () => media(null),
                            )
                          : typed || kIsWeb
                          ? (
                              "Send message",
                              Symbols.arrow_upward_rounded,
                              !typed ||
                                      sending ||
                                      voice != null ||
                                      photo != null ||
                                      document != null
                                  ? null
                                  : send,
                            )
                          : (
                              "Record voice",
                              Symbols.mic_rounded,
                              capturing || sending ? null : () => media(null),
                            );
                      return SizedBox.square(
                        dimension: 48,
                        child: IconButton.filled(
                          tooltip: tip,
                          style: IconButton.styleFrom(
                            backgroundColor: cs.primaryContainer,
                            foregroundColor: cs.onPrimaryContainer,
                            disabledBackgroundColor: cs.primaryContainer,
                            disabledForegroundColor: cs.onPrimaryContainer
                                .withValues(alpha: .5),
                          ),
                          onPressed: action,
                          icon: Icon(icon, size: 22),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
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
      ..add(DiagnosticsProperty<File?>("voice", voice));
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
