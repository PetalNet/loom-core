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
      if (scroll.hasClients && MediaQuery.disableAnimationsOf(context)) {
        scroll.jumpTo(0);
      } else if (scroll.hasClients) {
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
            Hero(tag: p.id, child: Avatar(p, size: 36, badges: false)),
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
                      final prev = i == 0 ? null : list[i - 1];
                      final next = i == list.length - 1 ? null : list[i + 1];
                      final own = e.delivery != Delivery.received;
                      final net = p.routes
                          .firstWhere((r) => r.roomId == e.roomId)
                          .network;
                      bool cluster(Event? other) =>
                          other != null &&
                          other.delivery != Delivery.system &&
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
                          tuck = Radius.circular(7);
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
                          GestureDetector(
                            onTap: () => setState(
                              () => expanded = expanded == e.id ? null : e.id,
                            ),
                            child: Stack(
                              clipBehavior: Clip.none,
                              children: [
                                if (!cluster(next))
                                  Positioned(
                                    bottom: 0,
                                    left: own ? null : -4,
                                    right: own ? -4 : null,
                                    child: CustomPaint(
                                      size: const Size(13, 11),
                                      painter: _Tail(
                                        own,
                                        own ? blue : plate(c),
                                      ),
                                    ),
                                  ),
                                Container(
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
                                      topLeft: !own && cluster(prev)
                                          ? tuck
                                          : round,
                                      bottomLeft: !own ? tuck : round,
                                      topRight: own && cluster(prev)
                                          ? tuck
                                          : round,
                                      bottomRight: own ? tuck : round,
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
                              ],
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
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (error != null) Text(error!),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      IconButton(
                        tooltip: 'Send via ${route.network.label}',
                        onPressed: routes,
                        icon: Mark(route.network, size: 26),
                      ),
                      Expanded(
                        child: TextField(
                          controller: draft,
                          readOnly: sending,
                          maxLines: 4,
                          minLines: 1,
                          decoration: InputDecoration(
                            hintText: 'Message via ${route.network.label}',
                            border: const OutlineInputBorder(
                              borderSide: BorderSide.none,
                              borderRadius: BorderRadius.all(
                                Radius.circular(24),
                              ),
                            ),
                            suffixIcon: ValueListenableBuilder(
                              valueListenable: draft,
                              builder: (c, v, _) => IconButton(
                                tooltip: 'Send message',
                                onPressed: v.text.trim().isEmpty || sending
                                    ? null
                                    : send,
                                icon: const Icon(LucideIcons.arrowUp),
                              ),
                            ),
                          ),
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
  Event? get lastWhereOrNullOwn => where(
    (e) => e.delivery != Delivery.received && e.delivery != Delivery.system,
  ).lastOrNull;
}

class _Tail extends CustomPainter {
  final bool own;
  final Color color;
  const _Tail(this.own, this.color);
  @override
  void paint(Canvas canvas, Size size) {
    if (!own) {
      canvas.translate(size.width, 0);
      canvas.scale(-1, 1);
    }
    canvas.drawPath(
      Path()
        ..moveTo(0, 0)
        ..lineTo(9, 0)
        ..quadraticBezierTo(9, 8, 13, 11)
        ..quadraticBezierTo(4, 11, 0, 6)
        ..close(),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(_Tail old) => own != old.own || color != old.color;
}
