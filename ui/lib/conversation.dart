import 'style.dart';

class Conversation extends StatefulWidget {
  final LoomSession session;
  final PeopleBook people;
  final Contact person;
  final String? initialRoom;
  final VoidCallback tick;
  const Conversation({
    super.key,
    required this.session,
    required this.people,
    required this.person,
    this.initialRoom,
    required this.tick,
  });
  @override
  State<Conversation> createState() => _ConversationState();
}

class _ConversationState extends State<Conversation> {
  late final stream = widget.people.conversation(widget.session, widget.person);
  late Endpoint route = widget.person.routes.firstWhere(
    (r) => r.roomId == widget.initialRoom,
    orElse: () => widget.person.routes.first,
  );
  final draft = TextEditingController(), scroll = ScrollController();
  String? expanded, error;
  bool sending = false;
  @override
  void dispose() {
    draft.dispose();
    scroll.dispose();
    super.dispose();
  }

  Future<void> send() async {
    final text = draft.text.trim();
    if (text.isEmpty || sending) return;
    widget.tick();
    setState(() {
      sending = true;
      error = null;
    });
    try {
      await widget.session.sendText(roomId: route.roomId, body: text);
      if (!mounted) return;
      draft.clear();
      if (scroll.hasClients) {
        scroll.animateTo(
          0,
          duration: const Duration(milliseconds: 150),
          curve: Curves.easeOut,
        );
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => error =
              'Send not confirmed. Check the conversation before trying again.',
        );
      }
    } finally {
      if (mounted) setState(() => sending = false);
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
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
    if (mounted && picked != null) setState(() => route = picked);
  }

  @override
  Widget build(BuildContext c) {
    final p = widget.person;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Row(
          children: [
            Avatar(p, size: 36, badges: false),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(p.name, style: type(18, FontWeight.w600)),
                  Text(
                    p.routes.map((e) => e.network.label).join(' · '),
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
              child: StreamBuilder(
                stream: stream,
                builder: (c, s) {
                  if (!s.hasData) {
                    return Center(
                      child: Text(
                        s.hasError
                            ? 'Timeline unavailable.'
                            : 'Loading messages…',
                      ),
                    );
                  }
                  final list = s.requireData;
                  final lastOwn = list.lastWhereOrNullOwn;
                  return ListView.builder(
                    controller: scroll,
                    reverse: true,
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 18),
                    itemCount: list.length,
                    itemBuilder: (c, reverseIndex) {
                      final i = list.length - 1 - reverseIndex;
                      final e = list[i];
                      final prev = i == 0 ? null : list[i - 1];
                      final next = i == list.length - 1 ? null : list[i + 1];
                      final own = e.delivery != Delivery.received;
                      final net = p.routes
                          .firstWhere((r) => r.roomId == e.roomId)
                          .network;
                      bool cluster(Event? other) =>
                          other != null &&
                          other.roomId == e.roomId &&
                          ((other.delivery != Delivery.received) == own) &&
                          other.time.difference(e.time).abs().inMinutes < 5;
                      final divider =
                          prev == null ||
                          e.time.difference(prev.time).inMinutes >= 15;
                      final show =
                          expanded == e.id ||
                          e == list.last ||
                          e == lastOwn ||
                          e.delivery == Delivery.failed ||
                          e.delivery == Delivery.queued;
                      const round = Radius.circular(20),
                          tuck = Radius.circular(5);
                      return Column(
                        key: ValueKey((e.roomId, e.id)),
                        crossAxisAlignment: own
                            ? CrossAxisAlignment.end
                            : CrossAxisAlignment.start,
                        children: [
                          if (divider)
                            Center(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 16,
                                ),
                                child: Text(
                                  '${DateUtils.isSameDay(e.time, DateTime.now()) ? 'Today' : MaterialLocalizations.of(c).formatShortDate(e.time)} · ${clock(e.time)}',
                                  style: type(12, FontWeight.w500, muted(c)),
                                ),
                              ),
                            ),
                          if (!own && !cluster(prev))
                            Padding(
                              padding: const EdgeInsets.fromLTRB(3, 5, 0, 5),
                              child: Row(
                                children: [
                                  Mark(net, size: 16),
                                  const SizedBox(width: 6),
                                  Text(
                                    net.label,
                                    style: type(12, FontWeight.w500, muted(c)),
                                  ),
                                ],
                              ),
                            ),
                          GestureDetector(
                            onTap: () => setState(
                              () => expanded = expanded == e.id ? null : e.id,
                            ),
                            child: Container(
                              constraints: BoxConstraints(
                                maxWidth: MediaQuery.sizeOf(c).width * .76,
                              ),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 10,
                              ),
                              decoration: BoxDecoration(
                                color: own ? blue : plate(c),
                                borderRadius: BorderRadius.only(
                                  topLeft: !own && cluster(prev) ? tuck : round,
                                  bottomLeft: !own && cluster(next)
                                      ? tuck
                                      : round,
                                  topRight: own && cluster(prev) ? tuck : round,
                                  bottomRight: own && cluster(next)
                                      ? tuck
                                      : round,
                                ),
                              ),
                              child: Text(
                                e.body,
                                style: type(
                                  16,
                                  FontWeight.w400,
                                  own ? Colors.white : null,
                                ),
                              ),
                            ),
                          ),
                          AnimatedSize(
                            duration: motion(c),
                            child: show
                                ? Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                      5,
                                      5,
                                      5,
                                      0,
                                    ),
                                    child: Text(
                                      '${clock(e.time)} · ${net.label}${own ? ' · ${e.delivery.name}' : ''}',
                                      style: type(
                                        11,
                                        FontWeight.w500,
                                        muted(c),
                                      ),
                                    ),
                                  )
                                : const SizedBox.shrink(),
                          ),
                          SizedBox(height: cluster(next) ? 3 : 9),
                        ],
                      );
                    },
                  );
                },
              ),
            ),
            const Divider(),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextButton(
                    onPressed: routes,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Mark(route.network, size: 18),
                        const SizedBox(width: 8),
                        Text('Send via ${route.network.label}'),
                        const SizedBox(width: 5),
                        const Icon(LucideIcons.chevronDown, size: 14),
                      ],
                    ),
                  ),
                  if (error != null) Text(error!),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(
                        child: TextField(
                          controller: draft,
                          readOnly: sending,
                          maxLines: 4,
                          minLines: 1,
                          decoration: const InputDecoration(
                            hintText: 'Message…',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      ValueListenableBuilder(
                        valueListenable: draft,
                        builder: (c, v, _) => IconButton.filled(
                          tooltip: 'Send message',
                          onPressed: v.text.trim().isEmpty || sending
                              ? null
                              : send,
                          icon: const Icon(LucideIcons.arrowUp),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

extension on List<Event> {
  Event? get lastWhereOrNullOwn =>
      where((e) => e.delivery != Delivery.received).lastOrNull;
}
