// TextBubble, MessageHolder, TimestampSeparator, DeliveredIndicator, Reaction and
// ConversationTextField adapted from OpenBubbles / BlueBubbles (Apache-2.0).
// Loom supplies projected Matrix events and composer routes; see third_party/openbubbles/NOTICE.
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'dart:io';

import 'package:image_picker/image_picker.dart';
import 'package:record/record.dart';
import 'package:path_provider/path_provider.dart';

import 'openbubbles/tail_clipper.dart';
import 'openbubbles/reaction_clipper.dart';
import 'style.dart';
import 'providers.dart';

const _sent = Color(0xff1982fc);
Color _received(BuildContext c) =>
    dark(c) ? const Color(0xff323332) : const Color(0xffe9e9e8);
const _reactions = {
  'love': '❤️',
  'like': '👍',
  'dislike': '👎',
  'laugh': '😂',
  'emphasize': '‼️',
  'question': '❓',
};

class Conversation extends ConsumerStatefulWidget {
  final LoomSession session;
  final Contact person;
  final String? initialRoom;
  final VoidCallback tick;
  const Conversation({
    super.key,
    required this.session,
    required this.person,
    this.initialRoom,
    required this.tick,
  });
  @override
  ConsumerState<Conversation> createState() => _ConversationState();
}

class _ConversationState extends ConsumerState<Conversation> {
  late Endpoint route = widget.person.routes.firstWhere(
    (r) => r.roomId == widget.initialRoom,
    orElse: () => widget.person.routes.first,
  );
  EventAnnotations? get annotations => widget.session is EventAnnotations
      ? widget.session as EventAnnotations
      : null;
  final draft = TextEditingController(), scroll = ScrollController();
  (String, String)? expanded;
  String? error;
  final recorder = AudioRecorder();
  bool recording = false, capturing = false;
  XFile? photo;
  File? voice;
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
          '${dir.path}/loom-voice-${DateTime.now().microsecondsSinceEpoch}.m4a',
        );
        await recorder.start(const RecordConfig(), path: voice!.path);
        if (mounted) setState(() => recording = true);
      } else if (mounted) {
        setState(() => error = 'Microphone permission is needed to record.');
      }
    } catch (_) {
      if (mounted) setState(() => error = 'Could not capture this attachment.');
    } finally {
      if (mounted) setState(() => capturing = false);
    }
  }

  Future<void> clearVoice() async {
    final f = voice;
    voice = null;
    if (f != null && await f.exists()) await f.delete();
  }

  @override
  void dispose() {
    recorder.dispose().whenComplete(clearVoice);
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
    if (await ref
        .read(sendProvider(widget.session, target.roomId).notifier)
        .submit(text)) {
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
              child: Text('Send via', style: type(24, FontWeight.w500)),
            ),
            for (final r in widget.person.routes)
              ListTile(
                leading: Mark(r.network, size: 36),
                title: Text(r.network.label),
                subtitle: Text(r.handle),
                trailing: r == route ? const Icon(LucideIcons.check) : null,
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
              for (final key in _reactions.keys)
                IconButton(
                  tooltip: key,
                  onPressed: () => Navigator.pop(c, key),
                  icon: SvgPicture.asset(
                    'third_party/openbubbles/assets/$key-white.svg',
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
    if (mounted && picked != null) {
      try {
        await widget.session.react(
          roomId: e.roomId,
          itemId: e.id,
          key: _reactions[picked]!,
        );
      } catch (_) {
        if (mounted) setState(() => error = 'Reaction not confirmed.');
      }
    }
  }

  @override
  Widget build(BuildContext c) {
    final p = widget.person;
    final s = ref.watch(mergedConversationProvider(widget.session, p.id));
    final command = ref.watch(sendProvider(widget.session, route.roomId));
    final sending = command.isLoading;
    return Scaffold(
      backgroundColor: dark(c) ? Colors.black : Colors.white,
      appBar: AppBar(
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
                    p.routes.map((r) => r.network.label).join(' · '),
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
            const Divider(),
            Expanded(
              child: Builder(
                builder: (c) {
                  if (!s.hasValue || s.hasError) {
                    return Center(
                      child: Text(
                        s.hasError
                            ? 'Timeline unavailable.'
                            : 'Loading messages…',
                      ),
                    );
                  }
                  final list = s.requireValue;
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
                      final i = list.length - j - 1,
                          e = list[i],
                          prev = i > 0 ? list[i - 1] : null,
                          next = j > 0 ? list[i + 1] : null;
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
                      final key = (e.roomId, e.id),
                          reaction = e.reactions.keys.firstOrNull,
                          read =
                              annotations?.readTime(e.roomId, e.id) ?? e.readAt;
                      final tapped = expanded == key;
                      final status = read != null
                          ? 'Read'
                          : switch (e.delivery) {
                              Delivery.received => 'Received',
                              Delivery.queued => 'Sending…',
                              Delivery.failed => 'Not sent',
                              Delivery.delivered => 'Delivered',
                              Delivery.read => 'Read',
                              _ => 'Sent',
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
                            if (prev == null ||
                                e.time.difference(prev.time).inMinutes.abs() >
                                    30)
                              Center(
                                child: Padding(
                                  padding: const EdgeInsets.all(14),
                                  child: _stamp(
                                    DateUtils.isSameDay(e.time, DateTime.now())
                                        ? 'Today'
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
                                    ClipPath(
                                      clipper: TailClipper(own, tail),
                                      child: Container(
                                        constraints: BoxConstraints(
                                          maxWidth:
                                              MediaQuery.sizeOf(c).width * .78,
                                          minHeight: 40,
                                        ),
                                        padding: EdgeInsets.fromLTRB(
                                          own ? 13 : 23,
                                          9,
                                          own ? 23 : 13,
                                          9,
                                        ),
                                        color: own ? _sent : _received(c),
                                        child: Text(
                                          e.body,
                                          style: Typography
                                              .englishLike2021
                                              .bodyMedium!
                                              .copyWith(
                                                fontFamily: textFamily,
                                                fontSize: 15,
                                                height:
                                                    Typography
                                                        .englishLike2021
                                                        .bodyMedium!
                                                        .height! *
                                                    .85,
                                                color: own || dark(c)
                                                    ? Colors.white
                                                    : Colors.black,
                                              ),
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
                                                      ? Colors.black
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
                                      ? ''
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
            if (error != null || command.hasError)
              Text(
                error ?? 'Send not confirmed. Check the conversation before trying again.',
              ),
            if (photo != null || voice != null)
              ListTile(
                leading: photo == null
                    ? const Icon(LucideIcons.mic)
                    : Image.file(
                        File(photo!.path),
                        width: 40,
                        height: 40,
                        fit: BoxFit.cover,
                      ),
                title: Text(
                  recording
                      ? 'Recording…'
                      : photo != null
                      ? 'Photo draft'
                      : 'Voice draft',
                ),
                subtitle: const Text(
                  'Local only. Media sending is not available.',
                ),
                trailing: recording
                    ? null
                    : IconButton(
                        tooltip: 'Discard draft',
                        onPressed: () async {
                          await clearVoice();
                          if (mounted) setState(() => photo = null);
                        },
                        icon: const Icon(LucideIcons.x),
                      ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  IconButton(
                    tooltip: 'Send via ${route.network.label}',
                    constraints: const BoxConstraints.tightFor(
                      width: 48,
                      height: 48,
                    ),
                    onPressed: routes,
                    icon: ExcludeSemantics(
                      child: Mark(route.network, size: 24),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Container(
                      decoration: BoxDecoration(
                        color: plate(c),
                        borderRadius: BorderRadius.circular(26),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: TextField(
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
                          hintText: 'Message',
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
                            builder: (c, v, _) =>
                                recording || v.text.trim().isEmpty
                                ? Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      for (final action in [
                                        (
                                          LucideIcons.camera,
                                          'Camera',
                                          ImageSource.camera,
                                        ),
                                        (
                                          LucideIcons.image,
                                          'Gallery',
                                          ImageSource.gallery,
                                        ),
                                        (
                                          recording
                                              ? LucideIcons.square
                                              : LucideIcons.mic,
                                          recording
                                              ? 'Stop recording'
                                              : 'Record voice',
                                          null,
                                        ),
                                      ])
                                        IconButton(
                                          constraints:
                                              const BoxConstraints.tightFor(
                                                width: 48,
                                                height: 48,
                                              ),
                                          tooltip: action.$2,
                                          onPressed:
                                              capturing ||
                                                  (recording &&
                                                      action.$3 != null) ||
                                                  (!recording &&
                                                      (voice != null ||
                                                          photo != null))
                                              ? null
                                              : () => media(action.$3),
                                          icon: Icon(action.$1, size: 19),
                                        ),
                                    ],
                                  )
                                : IconButton(
                                    tooltip: 'Send message',
                                    onPressed: sending || v.text.trim().isEmpty
                                        ? null
                                        : send,
                                    icon: Icon(
                                      Icons.arrow_circle_up,
                                      color: v.text.trim().isEmpty
                                          ? muted(c)
                                          : _sent,
                                      size: 28,
                                    ),
                                  ),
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

  Widget _stamp(String label, String time, [String? network]) => Text.rich(
    TextSpan(
      style: type(12, FontWeight.w400, muted(context)),
      children: [
        TextSpan(
          text: '$label ',
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        TextSpan(text: time, style: figures),
        if (network != null) TextSpan(text: ' · $network'),
      ],
    ),
  );
}
