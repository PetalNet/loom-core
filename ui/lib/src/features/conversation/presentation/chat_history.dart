import "dart:async";
import "dart:math" as math;

import "package:fast_immutable_collections/fast_immutable_collections.dart";
import "package:flutter/widgets.dart";
import "package:freezed_annotation/freezed_annotation.dart";
import "package:riverpod_annotation/riverpod_annotation.dart";

import "../../../app/theme.dart";
import "../../networks/registry.dart";
import "../../session/application/account.dart";
import "../../session/domain/session.dart";
import "../application/chat.dart";
import "../application/composer.dart";
import "../application/message_search.dart";
import "../application/receipts.dart";
import "../application/seen.dart";
import "../application/timeline.dart";
import "../application/timeline_view.dart";
import "../domain/photo_stack.dart";
import "chat_controls.dart";
import "open_chat.dart" show openThread;
import "row_anchors.dart";

part "chat_history.freezed.dart";
part "chat_history.g.dart";

/// How far back an open chat's messages go and which of them are on screen.
@freezed
abstract class ChatHistoryState with _$ChatHistoryState {
  const factory({
    /// v3 sync hands the timeline only what arrived live, so history comes
    /// from back-pagination: on open, then whenever the top is near.
    @Default(false) bool paging,
    @Default(false) bool atStart,

    /// How many of this person's messages were unread when the chat opened
    /// (the SDK's count of others' messages, less those in threads); the pill
    /// shows until it is used or the first unread has been on screen (#28).
    @Default(0) int unread,

    /// The first unread is built and below the view, so the pill points down.
    @Default(false) bool unreadBelow,

    /// The message being fetched from further back than the chat has loaded,
    /// as [ChatHistory.openMessage] was given it.
    String? seeking,

    /// Which search hit is shown.
    @Default(0) int match,

    /// Hits the contact page's search handed to this chat (#256).
    ChatMatches? found,

    /// Height of the controls under the timeline (composer, reply bar,
    /// drafts, panels). History scrolls on under them and eases out above
    /// them (#155, Beeper), so the list reaches past its own box by this
    /// much.
    @Default(0) double under,

    /// How far the message bar's top is below the controls' top (a send label
    /// or an error row can sit above it). Null where there is no bar.
    double? barTop,
  }) = _ChatHistoryState;

  const new _();

  /// Nothing sits between the timeline and the message bar, so history
  /// fades through the bar itself (#392).
  bool get barOnTop => barTop != null && barTop! < 1;

  /// The hits to step through, newest first: the ones the chat was [opened]
  /// with, else the ones a search has handed it since.
  List<(String, String)> matches(IList<(String, String)> opened) =>
      opened.isNotEmpty ? opened.unlockView : found?.keys ?? const [];
}

/// The open chat's timeline as it scrolls: paging, jumps, the unread pill,
/// and holding still what is being read.
@Riverpod(
  dependencies: [
    currentChat,
    searchMatches,
    shownRoom,
    shownTimeline,
    chatControls,
    Composer,
    Receipts,
  ],
)
class ChatHistory extends _$ChatHistory {
  late ChatControls _controls;
  final anchors = RowAnchors();

  /// The chat below its header, and the timeline's own box in it.
  final GlobalKey body = GlobalKey();
  final GlobalKey area = GlobalKey();

  @override
  ChatHistoryState build() {
    _controls = ref.watch(chatControlsProvider);
    _scroll.addListener(_onScroll);
    // A search on the contact page hands its hits to the open chat (#256).
    // One made before this chat opened is here already.
    final FoundInChat handed = ref.read(foundInChatProvider.notifier);
    // A thread is not where a search or a notification leads: the chat under
    // it is, and opens the thread from there.
    final inChat = ref.read(currentChatProvider).thread == null;
    _held = inChat && ref.read(searchMatchesProvider).isEmpty
        ? _mine(ref.read(foundInChatProvider))
        : null;
    ref
      ..listen(shownTimelineProvider, _onTimeline)
      ..listen(composerProvider, (was, next) {
        // The bar above the field closed: a reply or an edit was cancelled,
        // or sent.
        if ((was?.editing ?? was?.reply) != null &&
            (next.editing ?? next.reply) == null) {
          unlight();
        }
      })
      // The threads told of say which of the unread are in the chat itself.
      ..listen(receiptsProvider, (_, _) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _checkUnread());
      })
      ..listen(foundInChatProvider, (_, found) {
        if (inChat && ref.read(searchMatchesProvider).isEmpty) {
          _takeFound(_mine(found));
        }
      })
      ..listen(noticedMessageProvider, (_, _) {
        if (inChat) scheduleMicrotask(_openNoticed);
      })
      ..onDispose(() {
        _scroll.removeListener(_onScroll);
        // Hits belong to the chat they were handed to. A provider cannot
        // change while another is being disposed, hence the microtask.
        final ChatMatches? held = _held;
        scheduleMicrotask(() => handed.done(held));
      });
    final LoomSession session = ref.read(currentSessionProvider);
    final (:Contact person, room: _, thread: _) = ref.read(currentChatProvider);
    final (:String? room, :IList<Event> events) = ref.read(
      shownTimelineProvider,
    );
    final Set<String> ids = {
      for (final r in person.routes)
        if (room == null || r.roomId == room) r.roomId,
    };
    var unread = 0;
    for (final RoomSummary r
        in ref.read(unifiedRoomsProvider(session)).value ??
            const IListConst<RoomSummary>([])) {
      if (ids.contains(r.id)) unread += r.unread.toInt();
    }
    anchors.index(events);
    _seen = events.lastOrNull?.id;
    _unread = unread;
    ref.read(receiptsProvider.notifier).watchSummaries(_summaryShows);
    // What is under the timeline is measured once laid out (before the
    // unread check uses it), and again whenever its size changes.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!ref.mounted) return;
      measure();
      _checkUnread();
      _openMatch();
      if (inChat) unawaited(_openNoticed());
    });
    // Nothing to show yet: a new room's create and join events are hidden,
    // so page back until history shows or the start is reached (#330).
    if (events.isEmpty) {
      scheduleMicrotask(() {
        if (ref.mounted) unawaited(_older());
      });
    }
    return ChatHistoryState(
      unread: _threaded(events) ? 0 : unread,
      paging: events.isEmpty,
      found: _held,
      match: _held?.first ?? 0,
    );
  }

  ScrollController get _scroll => _controls.scroll;

  /// The open time, the jump's highlight and what was hidden here (#291).
  TimelineView get _view {
    final LoomSession session = ref.read(currentSessionProvider);
    final (:Contact person, room: _, :ThreadRef? thread) = ref.read(
      currentChatProvider,
    );
    return ref.read(
      timelineViewProvider(session, person.id, thread: thread).notifier,
    );
  }

  /// The row a jump lit up.
  (String, String)? get _lit {
    final LoomSession session = ref.read(currentSessionProvider);
    final (:Contact person, room: _, :ThreadRef? thread) = ref.read(
      currentChatProvider,
    );
    return ref
        .read(timelineViewProvider(session, person.id, thread: thread))
        .flash;
  }

  /// Newest event seen; only a newer one (not older history) lights the dot.
  String? _seen;

  /// A new snapshot: eases in what arrived, counts what came in below while
  /// scrolled up, and checks the unread pill once the rows are laid out.
  void _onTimeline(ShownTimeline? prev, ShownTimeline next) {
    final List<Event> list = next.events.unlockView;
    if (prev != null && prev.room != next.room) return _onRoom(list);
    if (prev != null) anchors.arrive(prev.events.unlockView, list);
    // A change of the ignore list lets go of everything loaded in the Matrix
    // rooms, also of a chat read back to its start (#252). Another network's
    // messages beside them stay.
    if (prev != null) {
      final Set<String> left = {for (final e in list) e.roomId};
      if (prev.events.any((e) => !left.contains(e.roomId))) {
        scheduleMicrotask(() {
          if (ref.mounted) _reload();
        });
      }
    }
    anchors.index(list);
    _openMatch();
    final String? newest = list.lastOrNull?.id;
    if (newest != _seen) {
      if (list.lastOrNull case final last?
          when _seen != null &&
              last.delivery != Delivery.received &&
              last.delivery != Delivery.system) {
        // The snapshot can come while the page builds, when nothing may
        // change.
        scheduleMicrotask(() {
          if (ref.mounted) unlight();
        });
      }
      final int? from = _seen == null
          ? null
          : list.lastIndexWhere((e) => e.id == _seen);
      if (from != null) {
        _view.received(
          from < 0
              ? 1
              : list
                    .skip(from + 1)
                    .where((e) => e.delivery == Delivery.received)
                    .length,
        );
      }
      final ThreadRef? thread = ref.read(currentChatProvider).thread;
      if (thread != null) {
        // A long thread opens at its latest replies: its original is further
        // back, and says where the thread starts.
        if (_seen == null) {
          if (list.every((e) => e.eventId != thread.root) && !state.paging) {
            scheduleMicrotask(() {
              if (ref.mounted && !state.paging) unawaited(_older());
            });
          }
        } else if (state.atStart && list.last.delivery == .received) {
          unawaited(_missed(thread));
        }
      }
      _seen = newest;
    }
    if (_unread > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _checkUnread());
    }
  }

  /// Another room shows: a route pick, the combined-chat setting, or new
  /// routes. What belonged to the one before goes.
  void _onRoom(List<Event> list) {
    _generation++;
    _emptied = false;
    _splitKey = null;
    _splitIndex = -1;
    _roomMoved = true;
    anchors.index(list);
    _seen = list.lastOrNull?.id;
    _unread = 0;
    state = state.copyWith(paging: false, atStart: false, unread: 0);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _roomMoved = false;
      if (!ref.mounted) return;
      _view
        ..clearCount()
        ..flash(null);
      if (_scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.minScrollExtent);
      }
      if (ref.read(shownTimelineProvider).events.isEmpty &&
          !state.paging &&
          !state.atStart) {
        unawaited(_older());
      }
    });
    _openMatch();
  }

  void _onScroll() {
    final ScrollPosition? p = _scroll.hasClients ? _scroll.position : null;
    if (p != null && p.extentAfter < 600 && !state.paging && !state.atStart) {
      unawaited(_older());
    }
    _checkUnread();
    _pinned = p == null || p.pixels <= p.minScrollExtent + 1;
    ref.read(receiptsProvider.notifier).look(newest: _pinned);
    _view.scroll(up: p != null && p.pixels - p.minScrollExtent > 240);
  }

  // Paging.

  int _generation = 0;

  /// Whether what the page now loading was asked for is gone, and has to be
  /// asked for again after it.
  bool _emptied = false;

  void _reload() {
    if (state.paging) {
      _emptied = true;
    } else {
      state = state.copyWith(atStart: false);
      unawaited(_older());
    }
  }

  Future<void> _older() async {
    final int version = _generation;
    final LoomSession session = ref.read(currentSessionProvider);
    final (:Contact person, room: _, :ThreadRef? thread) = ref.read(
      currentChatProvider,
    );
    final String? shown = ref.read(shownRoomProvider);
    final NetworkRegistry registry = ref.read(networkRegistryProvider(session));
    state = state.copyWith(paging: true);
    bool atStart = state.atStart;
    try {
      final List<bool> done = await Future.wait([
        for (final r in person.routes)
          if (shown == null || shown == r.roomId)
            registry.chatIn(r.roomId, thread?.root).older(r.roomId),
      ]);
      atStart = done.every((d) => d);
    } on Object {
      // Offline or the room is gone; the header already says so.
    }
    if (ref.mounted && version == _generation) {
      final bool again = _emptied;
      _emptied = false;
      state = state.copyWith(paging: false, atStart: atStart && !again);
      if (again) unawaited(_older());
    }
  }

  /// A sync that leaves some of a thread's replies out leaves them for
  /// paging, in a thread that had been read back to its start.
  Future<void> _missed(ThreadRef thread) async {
    final LoomSession session = ref.read(currentSessionProvider);
    try {
      final bool done = await ref
          .read(networkRegistryProvider(session))
          .chatIn(thread.room, thread.root)
          .older(thread.room);
      if (!done && ref.mounted) state = state.copyWith(atStart: false);
    } on Object {
      // Offline: the next reply asks again.
    }
  }

  // Threads (#236).

  /// Threads opened from here, kept loaded for as long as the chat is open:
  /// its photos and videos include theirs.
  final _threads = <ThreadRef>{};

  /// Opens the thread under [e], or the one [e] is in while the chat still
  /// shows it by itself.
  void openThreadOf(Event e) {
    if (e.threadRoot ?? e.eventId case final root?) {
      _openThread((room: e.roomId, root: root));
    }
  }

  void _openThread(ThreadRef thread, {String? at}) {
    final BuildContext? context = _controls.page.currentContext;
    if (context == null) return;
    if (_threads.add(thread)) {
      ref.listen(
        threadTimelineProvider(ref.read(currentSessionProvider), thread),
        (_, _) {},
        // The thread's own page says so.
        onError: (_, _) {},
      );
    }
    openThread(context, ref.read(currentChatProvider).person, thread, at: at);
  }

  /// Opens the latest of the threads the chat tells of.
  void openNewReply() {
    if (ref.read(receiptsProvider).threads.lastOrNull case final thread?) {
      _openThread(thread);
    }
  }

  /// How long a jump waits to hear whether a message is in a thread, before
  /// it looks for it in the chat.
  static const _askFor = Duration(seconds: 3);

  /// Opens the thread the message is in, at that message. False when it is in
  /// none, or that can't be told [within] the time given.
  Future<bool> _openInThread(
    String room,
    String id, {
    Duration within = _askFor,
    bool Function()? dropped,
  }) async {
    if (ref.read(currentChatProvider).thread != null) return false;
    final LoomSession session = ref.read(currentSessionProvider);
    final String? root;
    try {
      root = await ref
          .read(networkRegistryProvider(session))
          .forRoom(room)
          .chat
          .threadOf(room, id)
          .timeout(within);
    } on Object {
      return false;
    }
    if (root == null || !ref.mounted) return false;
    if (!(dropped?.call() ?? false)) {
      _openThread((room: room, root: root), at: id);
    }
    return true;
  }

  /// A tapped notification's message, if it is in a thread.
  Future<void> _openNoticed() async {
    if (!ref.mounted) return;
    final Contact person = ref.read(currentChatProvider).person;
    final ({String event, String room})? noticed = ref
        .read(noticedMessageProvider.notifier)
        .take({for (final r in person.routes) r.roomId});
    if (noticed == null) return;
    // Nothing else is tried after this one, and the app may just have
    // started.
    await _openInThread(
      noticed.room,
      noticed.event,
      within: const Duration(seconds: 10),
    );
  }

  // The unread pill.

  /// How many were unread when the chat opened, threads included, until the
  /// pill is done with.
  int _unread = 0;

  bool _threaded(Iterable<Event> events) =>
      threadNews(events, ref.read(currentSessionProvider).userId()).isNotEmpty;

  /// The first message of [list] that was unread as the chat opened, and how
  /// many are. Replies in threads are counted with the rest but not in the
  /// list, so with some of those unread the account's read marker says where
  /// it is.
  ({int count, int? first}) unreadIn(List<Event> list) {
    if (_unread == 0) return (count: 0, first: null);
    final String me = ref.read(currentSessionProvider).userId();
    final IMap<String, int> opened = ref.read(receiptsProvider).opened;
    final List<ThreadNews> news = threadNews(list, me).toList();
    // Not known yet.
    if (news.any((n) => !opened.containsKey(n.thread.room))) {
      return (count: 0, first: null);
    }
    final int hidden = news.where((n) => n.ts > opened[n.thread.room]!).length;
    if (hidden == 0) {
      return (count: _unread, first: firstUnreadIndex(list, _unread));
    }
    bool isNew(Event e) =>
        e.time.millisecondsSinceEpoch > (opened[e.roomId] ?? 0);
    final int first = list.indexWhere(
      (e) => e.delivery == Delivery.received && isNew(e),
    );
    if (first < 0) return (count: 0, first: null);
    // Older ones may not be loaded yet.
    if (isNew(list.first) && !state.atStart) {
      return (count: math.max(1, _unread - hidden), first: null);
    }
    final int count = list
        .skip(first)
        .where((e) => e.delivery == Delivery.received && isNew(e))
        .length;
    return (count: math.min(count, _unread), first: first);
  }

  /// Whether the summary of [thread] is on screen, under its message.
  bool _summaryShows(ThreadRef thread) {
    final Event? root = _events
        .where((e) => e.roomId == thread.room && e.eventId == thread.root)
        .firstOrNull;
    final pill =
        anchors.summaries[(root?.roomId, root?.id)]?.currentContext
                ?.findRenderObject()
            as RenderBox?;
    final box = area.currentContext?.findRenderObject() as RenderBox?;
    if (pill == null || box == null || !pill.hasSize || !box.hasSize) {
      return false;
    }
    final double top = box.localToGlobal(Offset.zero).dy;
    final double middle = pill
        .localToGlobal(Offset(0, pill.size.height / 2))
        .dy;
    return middle > top && middle < top + box.size.height;
  }

  /// The first unread row's key, worked out when asked rather than on
  /// every build.
  GlobalKey? get _firstUnread {
    final List<Event> list = ref.read(shownTimelineProvider).events.unlockView;
    final int? i = unreadIn(list).first;
    return i == null ? null : anchors.rows[(list[i].roomId, list[i].id)];
  }

  /// Hides the pill once the first unread is on screen, and turns its arrow
  /// to where that message is. A row not built yet is up in history.
  void _checkUnread() {
    if (!ref.mounted || _unread == 0) return;
    final int count = unreadIn(_events.unlockView).count;
    if (count != state.unread) state = state.copyWith(unread: count);
    if (count == 0) return;
    final row = _firstUnread?.currentContext?.findRenderObject() as RenderBox?;
    final box = area.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    if (row == null || !row.attached || !row.hasSize) {
      state = state.copyWith(unreadBelow: false);
      return;
    }
    final double top = box.localToGlobal(Offset.zero).dy;
    final double bottom = top + box.size.height - state.under;
    final double rowTop = row.localToGlobal(Offset.zero).dy;
    if (rowTop + row.size.height > top && rowTop < bottom) {
      _unread = 0;
      state = state.copyWith(unread: 0);
    } else {
      state = state.copyWith(unreadBelow: rowTop >= bottom);
    }
  }

  /// Measures the controls under the timeline.
  void measure() {
    if (!ref.mounted) return;
    final page = body.currentContext?.findRenderObject() as RenderBox?;
    final box = area.currentContext?.findRenderObject() as RenderBox?;
    if (page == null || box == null || !page.hasSize || !box.hasSize) return;
    final double bottom = page
        .globalToLocal(box.localToGlobal(Offset(0, box.size.height)))
        .dy;
    final double under = page.size.height - bottom;
    final bar = _controls.bar.currentContext?.findRenderObject() as RenderBox?;
    final double? barTop = bar == null || !bar.hasSize
        ? null
        : page.globalToLocal(bar.localToGlobal(Offset.zero)).dy - bottom;
    final double? was = state.barTop;
    if ((under - state.under).abs() > .5 ||
        (barTop == null) != (was == null) ||
        ((barTop ?? 0) - (was ?? 0)).abs() > .5) {
      state = state.copyWith(under: under, barTop: barTop);
    }
  }

  // Jumps.

  void jumpDown() {
    _view.clearCount();
    _controls.toBottom(const Duration(milliseconds: 250));
  }

  /// The list is lazy and reversed, so page up until the first unread is
  /// built, then bring it into view.
  Future<void> jumpToUnread() async {
    for (var i = 0; i < 200 && _firstUnread?.currentContext == null; i++) {
      if (!_scroll.hasClients) return;
      final ScrollPosition p = _scroll.position;
      if (p.pixels >= p.maxScrollExtent) break;
      _scroll.jumpTo(
        math.min(p.pixels + p.viewportDimension, p.maxScrollExtent),
      );
      await WidgetsBinding.instance.endOfFrame;
      if (!ref.mounted) return;
    }
    final BuildContext? target = _firstUnread?.currentContext;
    if (target != null && target.mounted) {
      await Scrollable.ensureVisible(
        target,
        alignment: .9,
        duration: target.motion,
      );
    }
    if (!ref.mounted) return;
    _unread = 0;
    state = state.copyWith(unread: 0);
  }

  // Search hits.

  bool _openedMatch = false;

  /// The shown room changed and the list has not been put at its newest
  /// message yet.
  bool _roomMoved = false;

  /// The state's `found`, for when the chat closes.
  ChatMatches? _held;

  List<(String, String)> get _matches =>
      state.matches(ref.read(searchMatchesProvider));

  /// [found] when it is about one of this person's rooms.
  ChatMatches? _mine(ChatMatches? found) =>
      found != null &&
          ref
              .read(currentChatProvider)
              .person
              .routes
              .any((r) => found.rooms.contains(r.roomId))
      ? found
      : null;

  void _takeFound(ChatMatches? found) {
    if (found == null && _held == null) return;
    _held = found;
    state = state.copyWith(found: found, match: found?.first ?? 0);
    if (found == null) return unlight();
    _openedMatch = false;
    final (String, String) key = found.keys[state.match];
    // A room moved to opens the hit once its timeline shows.
    if (_shows(key.$1)) {
      _openMatch();
    } else {
      _showMatchRoom(key);
    }
  }

  /// Whether [room]'s messages are in the shown timeline: all of them in a
  /// combined chat, else those of the network picked.
  bool _shows(String room) {
    final String? shown = ref.read(shownRoomProvider);
    return shown == null || shown == room;
  }

  /// A chat showing one network at a time moves to the hit's. False when it
  /// cannot just now (an edit, upload or recording holds the chat where it
  /// is), so nothing goes looking for the hit in a room it is not in.
  bool _showMatchRoom((String, String) key) {
    final Endpoint? next = ref
        .read(currentChatProvider)
        .person
        .routes
        .where((r) => r.roomId == key.$1)
        .firstOrNull;
    if (next == null) return false;
    ref.read(composerProvider.notifier).pickRoute(next);
    return _shows(key.$1);
  }

  /// The loaded message a hit names. The server names a message by its
  /// event ID; a hit from the loaded timeline by its row.
  Event? _matchEvent((String, String) key) {
    for (final Event e in ref.read(shownTimelineProvider).events) {
      if (e.roomId == key.$1 && (e.id == key.$2 || e.eventId == key.$2)) {
        return anchors.rows.containsKey((e.roomId, e.id)) ? e : null;
      }
    }
    return null;
  }

  /// Jumps to the search hit to show once its row is there, paging back for
  /// one older than what is loaded.
  void _openMatch() {
    final List<(String, String)> matches = _matches;
    final int at = state.match;
    if (_openedMatch || at >= matches.length || !_shows(matches[at].$1)) {
      return;
    }
    if (_matchEvent(matches[at]) == null) return unawaited(_seekMatch());
    _openedMatch = true;
    final bool moved = _roomMoved;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // A room just moved to is laid out from its newest message on the
      // frame after this one: the jump starts from there.
      if (moved) await WidgetsBinding.instance.endOfFrame;
      if (ref.mounted && at < _matches.length) jumpToMatch(at);
    });
  }

  void jumpToMatch(int index) {
    final (String, String) key = _matches[index];
    final (int match, bool opened) = (state.match, _openedMatch);
    if (!_shows(key.$1)) {
      // A hit in another of the person's rooms: the chat moves there, and
      // that room's timeline opens the hit once it shows. Where the chat
      // cannot move, the step is not taken.
      state = state.copyWith(match: index);
      _openedMatch = false;
      if (!_showMatchRoom(key)) {
        state = state.copyWith(match: match);
        _openedMatch = opened;
      }
      return;
    }
    final Event? event = _matchEvent(key);
    state = state.copyWith(match: index);
    _openedMatch = event != null;
    if (event == null) return unawaited(_seekMatch());
    unawaited(jumpTo(event, older: index >= match));
  }

  bool _seeking = false;

  /// Seeks the hit to show, and whichever has taken its place meanwhile.
  Future<void> _seekMatch() async {
    if (_seeking) return;
    _seeking = true;
    try {
      (String, String)? sought;
      while (ref.mounted &&
          !_openedMatch &&
          state.match < _matches.length &&
          _shows(_matches[state.match].$1) &&
          _matches[state.match] != sought) {
        sought = _matches[state.match];
        await _seek(sought);
      }
    } finally {
      _seeking = false;
    }
  }

  /// A hit the server found can be older than anything loaded: pages back
  /// until its row is here, the chat's start is reached, or paging stops
  /// bringing anything (offline). The timeline listener jumps to it.
  Future<void> _seek((String, String) key) async {
    // The caller may be about to page for reasons of its own.
    await Future<void>.value();
    bool moved() =>
        !ref.mounted ||
        state.match >= _matches.length ||
        _matches[state.match] != key;
    if (moved()) return;
    // One in a thread is not in the chat, however far back it goes.
    if (await _openInThread(key.$1, key.$2, dropped: moved)) {
      if (!moved()) _openedMatch = true;
      return;
    }
    var stalled = 0;
    for (
      var i = 0;
      i < 200 &&
          stalled < 3 &&
          !moved() &&
          !_openedMatch &&
          !state.atStart &&
          _shows(key.$1);
      i++
    ) {
      if (state.paging) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        continue;
      }
      final int before = ref.read(shownTimelineProvider).events.length;
      await _older();
      if (!ref.mounted) return;
      stalled = ref.read(shownTimelineProvider).events.length == before
          ? stalled + 1
          : 0;
    }
  }

  int _openSeq = 0;

  /// How many pages back the chat reads to reach a message.
  static const _openPages = 20;

  IList<Event> get _events => ref.read(shownTimelineProvider).events;

  /// Goes to the message a quote is of, or says that it can't.
  Future<void> openQuoted({required String room, required String id}) async {
    if (await openMessage(room: room, id: id) || !ref.mounted) return;
    ref
        .read(composerProvider.notifier)
        .report("That message is too far back to show here.");
  }

  /// Brings a message into view, loading older history up to it. [id] is its
  /// event ID, or its row's while it has none. False when it is too far back
  /// for that, or nowhere in the chat.
  Future<bool> openMessage({required String room, required String id}) async {
    Event? find() => _events
        .where((e) => e.roomId == room && (e.eventId == id || e.id == id))
        .firstOrNull;
    final int seq = ++_openSeq;
    final int version = _generation;
    // Another message was asked for, or another room shows: this one is
    // dropped.
    bool dropped() => !ref.mounted || seq != _openSeq || version != _generation;
    Event? event = find();
    if (event == null) {
      state = state.copyWith(seeking: id);
      final bool opened = await _openInThread(room, id, dropped: dropped);
      if (ref.mounted && seq == _openSeq) {
        state = state.copyWith(seeking: null);
      }
      if (opened || dropped()) return true;
      event = find();
    }
    try {
      for (var page = 0; event == null && page < _openPages; page++) {
        if (state.atStart && !state.paging) break;
        state = state.copyWith(seeking: id);
        final int had = _events.length;
        if (!state.paging) await _older();
        // The page reaches the list a moment after the request returns.
        for (var i = 0; i < 10; i++) {
          if (dropped()) return true;
          event = find();
          if (event != null || _events.length != had) break;
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }
    } finally {
      if (ref.mounted && seq == _openSeq) {
        state = state.copyWith(seeking: null);
      }
    }
    if (dropped()) return true;
    final (String, String)? key = event == null
        ? null
        : (event.roomId, event.id);
    if (event == null || !anchors.rows.containsKey(key)) return false;
    // It may be on either side of what is on screen. A row outside it can be
    // built too, so the other way is tried when this one misses.
    final Event? top = _events
        .where((e) => anchors.rows[(e.roomId, e.id)]?.currentContext != null)
        .firstOrNull;
    final bool older =
        top == null || _events.indexOf(event) < _events.indexOf(top);
    await jumpTo(event, older: older);
    if (!dropped() && anchors.rows[key]?.currentContext == null) {
      await jumpTo(event, older: !older);
    }
    return true;
  }

  int _jumpSeq = 0;

  /// Puts out the message a jump lit up: the chat's background was tapped,
  /// or what the jump was for (a reply, an edit, a search) is over.
  void unlight() {
    if (_lit != null) _view.flash(null);
  }

  /// Brings [e] into view and lights it up. It stays lit until the next jump
  /// or an [unlight].
  /// The original may be on either side of the tapped row in a merged chat.
  Future<void> jumpTo(Event e, {required bool older}) async {
    if (!_scroll.hasClients) return;
    final int seq = ++_jumpSeq;
    final (String, String) key = (e.roomId, e.id);
    final GlobalKey<State<StatefulWidget>> row = anchors.rows[key]!;
    final double start = _scroll.offset;
    if (_lit != key) _view.flash(null);
    for (
      var i = 0;
      i < 200 && row.currentContext == null && anchors.rows.containsKey(key);
      i++
    ) {
      final ScrollPosition p = _scroll.position;
      final double step = older ? p.viewportDimension : -p.viewportDimension;
      final double next = (p.pixels + step).clamp(
        p.minScrollExtent,
        p.maxScrollExtent,
      );
      if (next == p.pixels) break;
      _scroll.jumpTo(next);
      await WidgetsBinding.instance.endOfFrame;
      if (!ref.mounted || seq != _jumpSeq || !_scroll.hasClients) return;
    }
    final BuildContext? target = row.currentContext;
    if (target == null || !target.mounted) {
      final ScrollPosition p = _scroll.position;
      _scroll.jumpTo(start.clamp(p.minScrollExtent, p.maxScrollExtent));
      return;
    }
    await Scrollable.ensureVisible(
      target,
      alignment: .5,
      duration: target.motion,
    );
    if (!ref.mounted || seq != _jumpSeq || !target.mounted) return;
    _view.flash(key);
  }

  // Holding still.

  /// The newest row of the center sliver, by key and by its last index, for
  /// when that row is replaced.
  (String, String)? _splitKey;
  int _splitIndex = -1;

  /// Where [list] splits into what is being read, which holds still, and
  /// what came in since, which grows below it.
  int splitAt(List<Event> list) {
    if (list.isEmpty) return _splitIndex = -1;
    int i = _splitKey == null
        ? -1
        : list.indexWhere((e) => (e.roomId, e.id) == _splitKey);
    if (i < 0) {
      i = _splitIndex < 0
          ? list.length - 1
          : math.min(_splitIndex, list.length - 1);
    }
    // A photo that joins the split row's stack takes that row's place
    // (#399): the split goes with it, so the stack changes size above the
    // anchor and what is on screen never waits a frame to be re-pinned.
    while (i + 1 < list.length && stacksWith(list[i], list[i + 1])) {
      i++;
    }
    _splitKey = (list[i].roomId, list[i].id);
    return _splitIndex = i;
  }

  /// At the newest message: content added below follows into view.
  bool _pinned = true;

  /// A finger rests on the timeline before it has scrolled, or is swiping
  /// the times in (#400): what it is on must not move under it.
  bool _touching = false;

  /// The chat is at its newest message and stays there as things change size.
  bool pinned() => _pinned && !_touching;

  void holdBottom() {
    if (!_pinned || !_scroll.hasClients) return;
    final ScrollPosition p = _scroll.position;
    // A drag starts before bounce physics moves the first pixel. During
    // that window _pinned is still true. Jumping to a new extent (a message
    // or typing bubble) would cancel the gesture and move the page under it.
    if (p.isScrollingNotifier.value || _touching) return;
    if ((p.pixels - p.minScrollExtent).abs() > .5) {
      _scroll.jumpTo(p.minScrollExtent);
    }
  }

  void touch(bool held) {
    _touching = held;
    if (held) return;
    // After this frame: a scroll that took the finger over has started by
    // then, and keeps the page where it is.
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (ref.mounted) holdBottom();
      })
      ..scheduleFrame();
  }
}

/// The index in [list] (oldest first) of the first of the [unread] newest
/// messages from others: the SDK counts only those, not your own messages
/// or room events, so they are skipped when counting back. Null when there
/// is none or the list doesn't reach back that far yet.
int? firstUnreadIndex(List<Event> list, int unread) {
  if (unread <= 0) return null;
  var left = unread;
  for (int i = list.length - 1; i >= 0; i--) {
    if (list[i].delivery == Delivery.received && --left == 0) return i;
  }
  return null;
}
