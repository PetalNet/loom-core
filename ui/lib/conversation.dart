// TextBubble, MessageHolder, TimestampSeparator, DeliveredIndicator, Reaction and
// ConversationTextField adapted from OpenBubbles / BlueBubbles (Apache-2.0).
// Loom supplies projected Matrix events and composer routes; see third_party/openbubbles/NOTICE.
import "dart:async";
import "dart:io";
import "dart:math" as math;

import "package:file_selector/file_selector.dart" show openFile;
import "package:flutter/gestures.dart" show PointerDeviceKind;
import "package:flutter/services.dart";
import "package:flutter_hooks/flutter_hooks.dart";
import "package:geolocator/geolocator.dart" show Geolocator;
import "package:go_router/go_router.dart";
import "package:hooks_riverpod/experimental/mutation.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:image_picker/image_picker.dart";
import "package:path_provider/path_provider.dart";
import "package:record/record.dart";

import "ago.dart";
import "attach_panel.dart";
import "attachment_input.dart"
    if (dart.library.js_interop) "attachment_input_web.dart";
import "body_text.dart";
import "confirm.dart";
import "emoji_panel.dart";
import "expandable_body.dart";
import "lightbox.dart";
import "link_card.dart";
import "location.dart";
import "mentions.dart";
import "message_menu.dart";
import "message_parts.dart";
import "photo.dart";
import "providers.dart";
import "save_attachment.dart";
import "saved_identity.dart"
    if (dart.library.js_interop) "saved_identity_web.dart";
import "select_text.dart";
import "shared_media.dart";
import "shell.dart" show isWide;
import "src/features/conversation/presentation/message_text.dart";
import "src/shared/browser_menu.dart";
import "style.dart";
import "tapback.dart";
import "video_source.dart";
import "web_notify.dart";

// Bubbles use M3 roles, per the mocks: yours primaryContainer, theirs
// surfaceContainerHigh.
Color _sent(BuildContext c) => Theme.of(c).colorScheme.primaryContainer;
Color _received(BuildContext c) => Theme.of(c).colorScheme.surfaceContainerHigh;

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
  late final draft = MentionController(
    pill: (m) => _MentionPill(session: widget.session, mention: m),
  );
  final _inputState = ValueNotifier<(bool, String?)>((false, null));
  void _updateInputState() {
    _inputState.value = (draft.text.trim().isNotEmpty, shortcode(draft.value));
    final q = _caretOk(draft.value)
        ? mentionQuery(draft.text, draft.selection.start)
        : null;
    if (q != _mentionQuery.value) _mentionPick.value = 0;
    _mentionQuery.value = q;
  }

  /// The "@name" being typed (#140), the highlighted row of its picker, and
  /// the room's people once loaded.
  final _mentionQuery = ValueNotifier<String?>(null);
  final _mentionPick = ValueNotifier<int>(0);
  final _people = <String, Future<List<Typer>>>{};
  final _peopleNow = <String, List<Typer>>{};

  /// The picker's people for the query being typed, if it shows.
  List<Typer> get _mentionRows => switch (_mentionQuery.value) {
    final q? => mentionMatches(_peopleNow[route.roomId] ?? const [], q),
    null => const [],
  };

  /// Arrows move the picker's highlight and Tab picks, while it shows;
  /// Enter and Esc are in the composer's shortcuts.
  KeyEventResult _mentionKeys(FocusNode _, KeyEvent k) {
    final rows = _mentionRows;
    if (rows.isEmpty || k is KeyUpEvent) return KeyEventResult.ignored;
    final at = _mentionPick.value;
    switch (k.logicalKey) {
      case LogicalKeyboardKey.arrowDown:
        _mentionPick.value = (at + 1) % rows.length;
      case LogicalKeyboardKey.arrowUp:
        _mentionPick.value = (at - 1) % rows.length;
      case LogicalKeyboardKey.tab:
        completeMention(_mentionQuery.value!, rows[at.clamp(0, rows.length - 1)]);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  Future<List<Typer>> peopleIn(String roomId) => _people.putIfAbsent(
    roomId,
    () => widget.session
        .mentionCandidates(roomId: roomId)
        .then((p) => _peopleNow[roomId] = p, onError: (Object _) => <Typer>[]),
  );

  /// Up to five people whose name, a word of it, or user ID starts with [q].
  List<Typer> mentionMatches(List<Typer> people, String q) {
    final l = q.toLowerCase();
    bool hit(Typer p) =>
        p.name.toLowerCase().split(RegExp(r"\s+")).any((w) => w.startsWith(l)) ||
        p.name.toLowerCase().startsWith(l) ||
        p.userId.toLowerCase().startsWith("@$l");
    return people.where(hit).take(5).toList();
  }

  void completeMention(String query, Typer person) {
    final end = draft.selection.start;
    final start = end - query.length - 1;
    final pill = draft.add((
      userId: person.userId,
      label: mentionLabel(person.name, person.userId),
      avatar: person.avatar,
    ));
    draft.value = TextEditingValue(
      text: draft.text.replaceRange(start, end, "$pill "),
      selection: TextSelection.collapsed(offset: start + pill.length + 1),
    );
    field.requestFocus();
  }

  /// Trackers stripped from links as they were typed or pasted (#172):
  /// each cleaned link with the original it came from and the names
  /// removed, for the helper line and its Undo. [_keepTracked] holds the
  /// originals Undo put back, which stay as they are.
  final _stripped = <({String clean, String original, int count})>[];
  final _keepTracked = <String>{};
  bool _stripping = false;
  void _stripTrackers() {
    if (_stripping) return;
    final text = draft.text;
    final found = trackedLinks(text, keep: _keepTracked);
    _stripped.removeWhere((s) => !text.contains(s.clean));
    if (found.isEmpty) return;
    var out = text;
    var sel = draft.selection;
    // Right to left, so earlier offsets stay valid; a caret after a link
    // moves left by what was cut from it.
    for (final f in found.reversed) {
      final cut = (f.end - f.start) - f.clean.length;
      out = out.replaceRange(f.start, f.end, f.clean);
      int moved(int o) => o >= f.end ? o - cut : o > f.start + f.clean.length ? f.start + f.clean.length : o;
      if (sel.isValid) {
        sel = sel.copyWith(baseOffset: moved(sel.baseOffset), extentOffset: moved(sel.extentOffset));
      }
      _stripped.add((
        clean: f.clean,
        original: text.substring(f.start, f.end),
        count: f.removed.length,
      ));
    }
    _stripping = true;
    draft.value = draft.value.copyWith(text: out, selection: sel, composing: TextRange.empty);
    _stripping = false;
  }

  /// Puts the stripped links back as they were, and leaves them alone.
  void _undoStrip() {
    var out = draft.text;
    for (final s in _stripped) {
      final i = out.indexOf(s.clean);
      if (i < 0) continue;
      out = out.replaceRange(i, i + s.clean.length, s.original);
      _keepTracked.add(s.original);
    }
    _stripped.clear();
    _stripping = true;
    draft.value = TextEditingValue(
      text: out,
      selection: TextSelection.collapsed(offset: out.length),
    );
    _stripping = false;
    setState(() {});
  }

  final scroll = ScrollController();
  late final _drafts = RoomDrafts(
    ref.read(deviceSettingsProvider),
    widget.session.userId(),
  );
  Timer? _draftTimer;
  late final void Function() _stopPageListener;
  late final void Function() _stopAttachments;
  void saveDraft() {
    _draftTimer?.cancel();
    if (editing == null) _drafts.write(route.roomId, draft.text, replyTo);
  }

  void queueDraft() {
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 300), saveDraft);
  }

  void restoreDraft() {
    final saved = _drafts.read(route.roomId);
    draft.text = saved.text;
    _reply = saved.reply;
  }

  /// Unread count across this person's rooms when the chat opened (the
  /// SDK's count of others' messages); the pill shows until it is used or
  /// the first unread has been on screen (#28).
  int unreadAtOpen = 0;
  GlobalKey? firstUnread;

  /// The first unread is built and below the view, so the pill points down.
  bool unreadBelow = false;

  /// Hides the pill once the first unread is on screen, and turns its arrow
  /// to where that message is. A row not built yet is up in history.
  void _checkUnread() {
    if (unreadAtOpen == 0 || !mounted) return;
    final row = firstUnread?.currentContext?.findRenderObject() as RenderBox?;
    final area = _timelineArea.currentContext?.findRenderObject() as RenderBox?;
    if (area == null || !area.hasSize) return;
    if (row == null || !row.attached || !row.hasSize) {
      if (unreadBelow) setState(() => unreadBelow = false);
      return;
    }
    final top = area.localToGlobal(Offset.zero).dy;
    final bottom = top + area.size.height - _under;
    final rowTop = row.localToGlobal(Offset.zero).dy;
    if (rowTop + row.size.height > top && rowTop < bottom) {
      setState(() => unreadAtOpen = 0);
    } else if ((rowTop >= bottom) != unreadBelow) {
      setState(() => unreadBelow = rowTop >= bottom);
    }
  }
  bool scrolledUp = false;
  /// Messages from others that arrived while scrolled up; the jump-down
  /// button's badge.
  int newBelow = 0;

  /// Height of the controls under the timeline (composer, reply bar, drafts,
  /// panels). History scrolls on under them and eases out above them (#155,
  /// Beeper), so the list reaches past its own box by this much.
  double _under = 0;
  final GlobalKey _body = GlobalKey();
  final GlobalKey _timelineArea = GlobalKey();

  /// The eased edge above the controls, which the newest message clears.
  static const _edge = 24.0;

  void _measureUnder() {
    final body = _body.currentContext?.findRenderObject() as RenderBox?;
    final area = _timelineArea.currentContext?.findRenderObject() as RenderBox?;
    if (!mounted || body == null || area == null || !body.hasSize || !area.hasSize) {
      return;
    }
    final bottom = body.globalToLocal(area.localToGlobal(Offset(0, area.size.height))).dy;
    final under = body.size.height - bottom;
    if ((under - _under).abs() > .5) setState(() => _under = under);
  }

  /// Newest event seen; only a newer one (not older history) lights the dot.
  String? seen;

  /// The header says "Offline · reconnecting" only once sync has failed
  /// twice in a row or for 10 s straight, and stops on its first success.
  /// A single failed request, such as one cut off by the app pausing,
  /// recovers on the next and shouldn't flash it.
  bool offline = false;
  int _syncFailures = 0;
  Timer? _offlineSoon;

  void _onSync(AsyncValue<String>? _, AsyncValue<String> sync) {
    final failing =
        sync.hasError ||
        sync.value == "terminated" ||
        (sync.value?.startsWith("error") ?? false);
    if (!failing) {
      if (sync.isLoading) return;
      _syncFailures = 0;
      _offlineSoon?.cancel();
      _offlineSoon = null;
      if (offline) setState(() => offline = false);
      return;
    }
    _syncFailures++;
    if (_syncFailures >= 2) {
      _offlineSoon?.cancel();
      if (!offline) setState(() => offline = true);
      return;
    }
    _offlineSoon ??= Timer(const Duration(seconds: 10), () {
      if (mounted && _syncFailures > 0) setState(() => offline = true);
    });
  }

  @override
  void initState() {
    super.initState();
    restoreDraft();
    _updateInputState();
    draft.addListener(_stripTrackers);
    draft.addListener(_updateInputState);
    draft.addListener(queueDraft);
    _stopPageListener = onPageExit(saveDraft);
    _stopAttachments = listenForAttachments(
      accepts: (point) {
        if (uploading ||
            recording ||
            editing != null ||
            ModalRoute.of(context)?.isCurrent != true) {
          return false;
        }
        if (point == null) return field.hasFocus;
        final box = context.findRenderObject() as RenderBox?;
        return box != null && box.size.contains(box.globalToLocal(point));
      },
      onFiles: (files) => setState(() => picks.addAll(files)),
    );
    ref.listenManual(
      syncStatusProvider(widget.session),
      _onSync,
      fireImmediately: true,
    );
    final rooms = ref.read(roomListProvider(widget.session)).value;
    final ids = {for (final r in widget.person.routes) r.roomId};
    for (final r in rooms ?? const <RoomSummary>[]) {
      if (!ids.contains(r.id) || r.unread == BigInt.zero) continue;
      unreadAtOpen += r.unread.toInt();
    }
    if (!(ref
            .read(timelineProvider(widget.session, route.roomId))
            .value
            ?.isNotEmpty ??
        false)) {
      unawaited(older());
    }
    scroll.addListener(() {
      if (scroll.hasClients &&
          scroll.position.extentAfter < 600 &&
          !paging &&
          !atStart) {
        unawaited(older());
      }
      _checkUnread();
      final p = scroll.hasClients ? scroll.position : null;
      _pinned = p == null || p.pixels <= p.minScrollExtent + 1;
      final up = p != null && p.pixels - p.minScrollExtent > 240;
      if (up != scrolledUp) {
        setState(() {
          scrolledUp = up;
          if (!up) newBelow = 0;
        });
      }
    });
  }

  /// v3 sync hands the timeline only what arrived live, so history comes
  /// from back-pagination: on open, then whenever the top is near.
  bool paging = false;
  bool atStart = false;

  Future<void> older() async {
    setState(() => paging = true);
    try {
      final done = await Future.wait([
        for (final r in widget.person.routes)
          widget.session.paginateBack(roomId: r.roomId, count: 30),
      ]);
      atStart = done.every((d) => d);
    } on Object {
      // Offline or the room is gone; the header already says so.
    } finally {
      if (mounted) setState(() => paging = false);
    }
  }

  void jumpDown() {
    setState(() => newBelow = 0);
    if (!scroll.hasClients) return;
    final bottom = scroll.position.minScrollExtent;
    if (MediaQuery.disableAnimationsOf(context)) return scroll.jumpTo(bottom);
    scroll.animateTo(
      bottom,
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOut,
    );
  }

  /// The list is lazy and reversed, so page up until the first unread is
  /// built, then bring it into view.
  Future<void> jumpToUnread(int length) async {
    for (var i = 0; i < 200 && firstUnread?.currentContext == null; i++) {
      if (!scroll.hasClients) return;
      final p = scroll.position;
      if (p.pixels >= p.maxScrollExtent) break;
      scroll.jumpTo(
        math.min(p.pixels + p.viewportDimension, p.maxScrollExtent),
      );
      await WidgetsBinding.instance.endOfFrame;
    }
    final target = firstUnread?.currentContext;
    if (target != null && target.mounted && mounted) {
      await Scrollable.ensureVisible(
        target,
        alignment: .9,
        duration: motion(target),
      );
    }
    if (mounted) setState(() => unreadAtOpen = 0);
  }

  /// The original may be on either side of the tapped row in a merged chat.
  Future<void> jumpToEvent(Event e, {required bool older}) async {
    if (!scroll.hasClients) return;
    final seq = ++_jumpSeq;
    final key = (e.roomId, e.id);
    final row = _rows[key]!;
    final start = scroll.offset;
    if (_flash != null) setState(() => _flash = null);
    for (
      var i = 0;
      i < 200 && row.currentContext == null && _rows.containsKey(key);
      i++
    ) {
      final p = scroll.position;
      final step = older ? p.viewportDimension : -p.viewportDimension;
      final next = (p.pixels + step).clamp(
        p.minScrollExtent,
        p.maxScrollExtent,
      );
      if (next == p.pixels) break;
      scroll.jumpTo(next);
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || seq != _jumpSeq || !scroll.hasClients) return;
    }
    final target = row.currentContext;
    if (target == null || !target.mounted) {
      final p = scroll.position;
      scroll.jumpTo(start.clamp(p.minScrollExtent, p.maxScrollExtent));
      return;
    }
    await Scrollable.ensureVisible(
      target,
      alignment: .5,
      duration: motion(target),
    );
    if (!mounted || seq != _jumpSeq || !target.mounted) return;
    setState(() => _flash = key);
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    if (mounted && seq == _jumpSeq) setState(() => _flash = null);
  }

  (String, String)? expanded;
  String? error;
  final recorder = AudioRecorder();
  bool recording = false;
  bool capturing = false;

  /// Picked photos waiting in the composer for a caption, in pick order.
  final picks = <XFile>[];

  /// Web and desktop: photos browsed in this chat, newest first.
  final library = <XFile>[];

  /// The attach panel (stock2b, 5) in the keyboard's place.
  bool attaching = false;
  XFile? document;
  File? voice;
  bool uploading = false;

  /// The message the composer replies to (reply bar A1).
  Event? _reply;
  Event? get replyTo => _reply;
  set replyTo(Event? target) {
    _reply = target;
    queueDraft();
  }

  int _jumpSeq = 0;

  /// The newest row of the center sliver (see the timeline in build), by key
  /// and by its index last build, for when that row is replaced.
  (String, String)? _splitKey;
  int _splitIndex = -1;
  final _center = UniqueKey();

  /// At the newest message: content added below follows into view.
  bool _pinned = true;

  int _splitAt(List<Event> list) {
    if (list.isEmpty) return _splitIndex = -1;
    var i = _splitKey == null
        ? -1
        : list.indexWhere((e) => (e.roomId, e.id) == _splitKey);
    if (i < 0) i = _splitIndex < 0 ? list.length - 1 : math.min(_splitIndex, list.length - 1);
    _splitKey = (list[i].roomId, list[i].id);
    return _splitIndex = i;
  }

  void _holdBottom() {
    if (!_pinned || !scroll.hasClients) return;
    final p = scroll.position;
    if ((p.pixels - p.minScrollExtent).abs() > .5) scroll.jumpTo(p.minScrollExtent);
  }
  (String, String)? _flash;
  Map<(String, String), GlobalKey> _rows = {};

  /// The original's face beside each reply's pill, where its thread
  /// line starts.
  final _pillFaces = <(String, String), GlobalKey>{};

  /// Each row's last widget and the inputs it was built from (#100).
  final _rowCache = <(String, String), (Object, Widget)>{};

  /// The timeline's width, from its last layout.
  double _pane = 0;

  /// A bubble's widest: 60% of the pane on a wide window, as Beeper's
  /// (Eli 12-09: fewer lines), and never less than 480 dp or 70% of a
  /// phone's width.
  double _bubbleMax(BuildContext c) {
    final screen = MediaQuery.sizeOf(c).width;
    final pane = _pane > 0 ? _pane : screen;
    return math.min(
      screen * .70,
      math.max(math.min(_messageWidth, screen * .70), pane * .6),
    );
  }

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

  /// Emoji panel in the keyboard's place (stock1, 3). When [reactTo] is set,
  /// the panel picks a reaction for that message instead of typing.
  bool panel = false;
  Event? reactTo;
  final field = FocusNode();
  final emojiMenu = MenuController();
  final GlobalKey _emojiButton = GlobalKey();

  /// The emoji popover's focus while open, so Esc reaches it first.
  final _emojiFocus = FocusNode(debugLabel: "emoji popover");

  /// Wide layouts: the attach panel as a popover, open while [attaching].
  final attachMenu = MenuController();

  static final _shortcode = RegExp(
    r"(?:^|\s):([a-z0-9_+\-]+)$",
    caseSensitive: false,
  );
  bool _caretOk(TextEditingValue v) =>
      field.hasFocus &&
      v.selection.isValid &&
      v.selection.isCollapsed &&
      v.composing.isCollapsed;

  String? shortcode(TextEditingValue v) {
    if (!_caretOk(v)) return null;
    return _shortcode
        .firstMatch(v.text.substring(0, v.selection.start))
        ?.group(1);
  }

  void completeEmoji(String prefix, String emoji) {
    final end = draft.selection.start;
    final start = end - prefix.length - 1;
    draft.value = TextEditingValue(
      text: draft.text.replaceRange(start, end, emoji),
      selection: TextSelection.collapsed(offset: start + emoji.length),
    );
    field.requestFocus();
  }

  void emoji() {
    widget.tick();
    if (emojiMenu.isOpen) {
      emojiMenu.close();
      field.requestFocus();
    } else if (panel) {
      setState(() => panel = false);
      field.requestFocus();
    } else {
      openEmoji(null);
    }
  }

  Future<void> pickEmoji(String e) async {
    final target = reactTo;
    if (emojiMenu.isOpen) {
      emojiMenu.close();
      if (target == null) field.requestFocus();
    }
    if (target == null) return insert(e);
    setState(() {
      panel = false;
      reactTo = null;
    });
    try {
      await widget.session.react(
        roomId: target.roomId,
        itemId: target.id,
        key: e,
      );
    } on Object {
      if (mounted) setState(() => error = "Reaction not confirmed.");
    }
  }

  /// The add button opens the attach panel; with the panel open it is the
  /// keyboard button that closes it (stock2b, 5). Wide layouts show the
  /// panel as a popover over the add button.
  void attach() {
    widget.tick();
    if (attaching) {
      setState(() => attaching = false);
      field.requestFocus();
    } else {
      field.unfocus();
      setState(() {
        attaching = true;
        panel = false;
        error = null;
      });
    }
  }

  void togglePick(XFile x) => setState(() {
    final i = picks.indexWhere((p) => p.path == x.path);
    if (i >= 0) {
      picks.removeAt(i);
    } else {
      picks.add(x);
    }
  });

  /// Adds newly chosen photos to the grid and picks them.
  void addPhotos(List<XFile> files) => setState(() {
    library.insertAll(0, files);
    picks.addAll(files);
  });

  Future<void> browse() async {
    try {
      final files = await ImagePicker().pickMultipleMedia();
      if (mounted && files.isNotEmpty) addPhotos(files);
    } on Object {
      if (mounted) setState(() => error = "Could not open these photos.");
    }
  }

  Future<void> attachAction(String action) async {
    switch (action) {
      case "Camera":
        try {
          final f = await ImagePicker().pickImage(source: ImageSource.camera);
          if (mounted && f != null) addPhotos([f]);
        } on Object {
          if (mounted) setState(() => error = "Could not open the camera.");
        }
      case "File":
        try {
          final picked = await openFile();
          if (mounted && picked != null) {
            setState(() {
              document = picked;
              attaching = false;
            });
          }
        } on Object {
          if (mounted) setState(() => error = "Could not open this file.");
        }
      case "Location":
        await shareLocation();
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
    }
  }

  /// Location from the attach panel: the browser or Android asks for
  /// permission on this tap, then Loom shows exactly what it will send.
  Future<void> shareLocation() async {
    if (capturing) return;
    setState(() {
      capturing = true;
      error = null;
    });
    try {
      final point = await currentLocation();
      if (!mounted) return;
      final net = route.network;
      final ok = await confirm(
        context,
        title: "Send your location?",
        action: "Send",
        icon: Symbols.location_on_rounded,
        subject: Text(
          [
            coords(point),
            if (point.accuracy case final a?) "±${a.round()} m",
          ].join(" · "),
          style: type(
            15,
            FontWeight.w400,
            Theme.of(context).colorScheme.onSurface,
          ),
        ),
        network: net,
        destructive: false,
        note: "Sent once to ${widget.person.name} via ${net.label}",
      );
      if (!ok || !mounted) return;
      await widget.session.sendLocation(
        roomId: route.roomId,
        body: "Location: ${coords(point)}",
        geoUri: geoUri(point),
      );
      if (mounted) setState(() => attaching = false);
    } on LocationUnavailable catch (e) {
      if (mounted) setState(() => error = e.reason);
    } on Object {
      if (mounted) setState(() => error = "Could not get your location.");
    } finally {
      if (mounted) setState(() => capturing = false);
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
        if (mounted && f != null) addPhotos([f]);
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
    _offlineSoon?.cancel();
    saveDraft();
    _stopPageListener();
    _stopAttachments();
    unawaited(recorder.dispose().whenComplete(clearVoice));
    draft.dispose();
    field.dispose();
    _emojiFocus.dispose();
    _inputState.dispose();
    _mentionQuery.dispose();
    _mentionPick.dispose();
    scroll.dispose();
    super.dispose();
  }

  Future<void> send() async {
    final raw = draft.text.trim();
    if (raw.isEmpty) return;
    widget.tick();
    setState(() => error = null);
    final target = route;
    final quoted = replyTo;
    final text = draft.toMarkdown(raw);
    if (editing case final e?) {
      if (raw == e.body) return cancelEdit();
      if (await submitEdit(ref, widget.session, e, text)) {
        if (mounted) cancelEdit();
      } else if (mounted) {
        setState(() => error = "Edit not confirmed.");
      }
      return;
    }
    // The field stays editable during a send (#120): clear it now, so text
    // typed meanwhile starts the next message, and put it back on failure.
    setState(() => replyTo = null);
    draft.clear();
    saveDraft();
    if (quoted != null) {
      try {
        await widget.session.reply(
          roomId: quoted.roomId,
          // The event ID outlives this session's item IDs, so a reply
          // draft restored after a reload still reaches its original.
          itemId: quoted.eventId ?? quoted.id,
          body: text,
        );
      } on Object {
        putBack(target, raw, quoted);
        if (mounted) setState(() => error = "Reply not sent.");
      }
      return;
    }
    if (!await submitText(ref, widget.session, target.roomId, text)) {
      putBack(target, raw, null);
      return;
    }
    if (mounted && route == target) {
      if (scroll.hasClients) {
        final bottom = scroll.position.minScrollExtent;
        if (MediaQuery.disableAnimationsOf(context)) {
          scroll.jumpTo(bottom);
        } else {
          scroll.animateTo(
            bottom,
            duration: const Duration(milliseconds: 150),
            curve: Curves.easeOut,
          );
        }
      }
    }
  }

  /// Restores an unsent draft to [target], unless something new was typed
  /// there since.
  void putBack(Endpoint target, String text, Event? reply) {
    if (mounted && route == target) {
      if (draft.text.trim().isNotEmpty) return;
      draft.text = text;
      setState(() => replyTo = reply);
      saveDraft();
    } else if (_drafts.read(target.roomId).text.trim().isEmpty) {
      _drafts.write(target.roomId, text, reply);
    }
  }

  /// Saves a file attachment's original bytes where the user picks (#92).
  Future<void> download(MediaInfo media) async {
    setState(() => error = null);
    // Only the name: a bridged file name may carry a path.
    final name = media.filename
        .split(RegExp(r"[/\\]"))
        .last
        .replaceAll(RegExp(r"[\x00-\x1f\x7f]"), "")
        .trim();
    try {
      await saveAttachment(
        bytes: Uint8List.fromList(
          await widget.session.mediaBytes(source: media.source),
        ),
        filename: switch (name) {
          "" || "." || ".." => "attachment",
          _ => name,
        },
        mimeType: media.mimetype ?? "application/octet-stream",
      );
    } on Object {
      if (mounted) setState(() => error = "File not downloaded.");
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
    if (GoRouter.maybeOf(context) case final router?) {
      router.go(Uri(pathSegments: ["", "room", r.roomId]).toString());
      return;
    }
    setState(() => route = r);
  }

  void startReply(Event e) {
    if (editing != null) cancelEdit();
    if (route.roomId != e.roomId && GoRouter.maybeOf(context) != null) {
      _drafts.write(e.roomId, _drafts.read(e.roomId).text, e);
      pickRoute(widget.person.routes.firstWhere((r) => r.roomId == e.roomId));
      return;
    }
    setState(() {
      replyTo = e;
      if (route.roomId != e.roomId) {
        route = widget.person.routes.firstWhere((r) => r.roomId == e.roomId);
      }
    });
    field.requestFocus();
  }

  /// Opens the emoji picker: typing when [e] is null, else reacting to [e].
  /// On wide layouts the picker is a popover, beside [at] (a message's React
  /// button, in global coordinates) when given, else above the composer's
  /// emoji button.
  void openEmoji(Event? e, {Rect? at}) {
    field.unfocus();
    final popover = isWide(context);
    setState(() {
      panel = !popover;
      attaching = false;
      reactTo = e;
    });
    if (popover) emojiMenu.open(position: at == null ? null : _besides(at));
    // The composer gives up focus, so the picker takes it and Esc reaches
    // the picker before the composer's own Esc.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_emojiFocus.context != null) _emojiFocus.requestFocus();
    });
  }

  /// Where the emoji popover goes beside [at], relative to the composer's
  /// emoji button that anchors it: the side of [at] with room, top-aligned
  /// with it, or bottom-aligned when that would run off the bottom.
  Offset? _besides(Rect at) {
    final anchor = _emojiButton.currentContext?.findRenderObject();
    final screen = Overlay.of(context).context.findRenderObject();
    if (anchor is! RenderBox || screen is! RenderBox) return null;
    const edge = 12.0;
    const gap = 4.0;
    const s = emojiPopoverSize;
    final area = (Offset.zero & screen.size).deflate(edge);
    final rect = Rect.fromPoints(
      screen.globalToLocal(at.topLeft),
      screen.globalToLocal(at.bottomRight),
    );
    var x = rect.right + gap;
    if (x + s.width > area.right) x = rect.left - gap - s.width;
    var y = rect.top;
    if (y + s.height > area.bottom) y = rect.bottom - s.height;
    final topLeft = Offset(
      x.clamp(area.left, math.max(area.left, area.right - s.width)),
      y.clamp(area.top, math.max(area.top, area.bottom - s.height)),
    );
    return topLeft - screen.globalToLocal(anchor.localToGlobal(Offset.zero));
  }

  /// Whether [e]'s network takes reactions (#35); unknown rooms do.
  bool _reacts(Event e) =>
      ref
          .read(roomListProvider(widget.session))
          .value
          ?.where((r) => r.id == e.roomId)
          .firstOrNull
          ?.reactions ??
      true;

  /// Long-press on a bubble: the locked menu (longpress3). Delete asks first
  /// with the locked confirm dialog (confirm2, L1).
  Future<void> react(Event e, BuildContext bubble) async {
    widget.tick();
    final box = bubble.findRenderObject()! as RenderBox;
    final own = e.delivery != Delivery.received;
    final from = box.localToGlobal(Offset.zero) & box.size;
    final picked = await showMessageMenu(
      context,
      event: e,
      own: own,
      from: from,
      reactions: _reacts(e),
    );
    if (!mounted) return;
    switch (picked) {
      case null || MessageAction.copy:
        return;
      case MessageAction.reply:
        startReply(e);
      case MessageAction.hide:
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
      case MessageAction.selectLong:
        await go<void>(
          context,
          SelectTextPage(
            body: e.body,
            sender: own ? "You" : widget.person.name,
            time: e.time,
          ),
        );
      case MessageAction.moreReactions:
        openEmoji(e, at: from);
      case MessageAction.edit:
        edit(e);
      case MessageAction.delete:
        final net = networkOf(e.roomId);
        final ok = await confirm(
          context,
          title: "Delete this message?",
          action: "Delete",
          icon: Symbols.delete_rounded,
          subject: Align(
            alignment: own ? Alignment.centerRight : Alignment.centerLeft,
            child: PlainBubble(e.body, own: own, html: e.html),
          ),
          network: net,
          note: net == Network.matrix
              ? "Removed for everyone in this chat"
              : "Also removed on ${net.label} for everyone",
        );
        if (!ok || !mounted) return;
        try {
          await widget.session.redact(roomId: e.roomId, itemId: e.id);
        } on Object {
          if (mounted) setState(() => error = "Delete not confirmed.");
        }
      case ReactWith(:final key):
        try {
          await widget.session.react(roomId: e.roomId, itemId: e.id, key: key);
        } on Object {
          if (mounted) setState(() => error = "Reaction not confirmed.");
        }
    }
  }

  /// Lightbox A over the chat's photos, oldest first (stock2, 8).
  Future<void> openLightbox(Event at) {
    final p = widget.person;
    final photos = [
      for (final Event e
          in ref
                  .read(mergedConversationProvider(widget.session, p.id))
                  .value
                  ?.unlock ??
              const <Event>[])
        if (_viewable(e.media) && !_hidden.contains((e.roomId, e.id))) e,
    ];
    // Groups name and show the actual sender, as their bubbles do.
    final rooms = ref.read(roomListProvider(widget.session)).value?.unlock;
    final group = p.routes.any(
      (r) => rooms?.any((x) => x.id == r.roomId && !x.isDirect) ?? false,
    );
    return Lightbox.open(
      context,
      session: widget.session,
      items: photos.isEmpty ? [at] : photos,
      at: at,
      sender: (e) => e.delivery != Delivery.received
          ? "You"
          : group
          ? _senderLabel(e)
          : p.name,
      // Your own photos show your account photo.
      avatar: (e) => e.delivery == Delivery.received
          ? group
                ? SizedBox.square(
                    dimension: 32,
                    child: FittedBox(
                      child: _SenderFace(
                        session: widget.session,
                        name: _senderLabel(e),
                        avatar: e.senderAvatar,
                      ),
                    ),
                  )
                : Avatar(p, size: 32, badges: false)
          : AccountPhoto(session: widget.session, size: 32),
      network: (e) => networkOf(e.roomId),
      reacts: _reacts,
      onReply: (e) {
        if (!mounted) return;
        startReply(e);
      },
      onReact: (e) {
        if (!mounted) return;
        openEmoji(e);
      },
    );
  }

  /// Edit happens in the composer: the bar above the field says what is
  /// being edited, the draft holds its text, and send saves it.
  Event? editing;

  void edit(Event e) {
    setState(() {
      editing = e;
      replyTo = null;
      panel = false;
      attaching = false;
      picks.clear();
      draft.value = TextEditingValue(
        text: e.body,
        selection: TextSelection.collapsed(offset: e.body.length),
      );
    });
    field.requestFocus();
  }

  void cancelEdit() => setState(() {
    editing = null;
    draft.clear();
  });

  @override
  Widget build(BuildContext c) {
    // Whatever this build changes under the timeline is measured once laid out.
    WidgetsBinding.instance.addPostFrameCallback((_) => _measureUnder());
    final p = widget.person;
    final widePicker = isWide(c);
    // The attach popover follows [attaching]; MenuController opens and
    // closes outside build.
    if ((widePicker && attaching) != attachMenu.isOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (isWide(context) && attaching) {
          attachMenu.open();
        } else {
          attachMenu.close();
        }
      });
    }
    final attachPanel = AttachPanel(
      picks: picks,
      library: library,
      onToggle: togglePick,
      onBrowse: () => unawaited(browse()),
      onAction: (a) => unawaited(attachAction(a)),
    );
    final s = ref.watch(mergedConversationProvider(widget.session, p.id));
    final list = [
      for (final Event e in s.value?.unlock ?? const <Event>[])
        if (!_hidden.contains((e.roomId, e.id))) e,
    ];
    final newest = list.lastOrNull?.id;
    if (newest != seen) {
      if (seen != null && scrolledUp) {
        final from = list.lastIndexWhere((e) => e.id == seen);
        newBelow += from < 0
            ? 1
            : list
                  .skip(from + 1)
                  .where((e) => e.delivery == Delivery.received)
                  .length;
      }
      seen = newest;
    }
    final command = ref.watch(sendMessage((widget.session, route.roomId)));
    final sending = command is MutationPending || uploading;
    final rooms = {
      for (final r
          in ref.watch(roomListProvider(widget.session)).value?.unlock ??
              const <RoomSummary>[])
        r.id: r,
    };
    final local = rooms[route.roomId]?.localBridge;
    // Faces only make sense with more than one other reader possible.
    final group = p.routes.any((r) => rooms[r.roomId]?.isDirect == false);
    final direct = p.routes.every((r) => rooms[r.roomId]?.isDirect == true);
    _markRead(list);
    final facesAt = seenAt(list);
    // Readers' names and photos come from the room's members (#34), in DMs
    // too: bridge bots and service accounts send receipts, and a DM would
    // otherwise name each of them after the person ("Seen by Parker and
    // Parker", Eli 12-08). Once the members are known, only they count.
    for (final key in facesAt.keys.toList()) {
      final people = _peopleNow[key.$1];
      if (people == null) {
        if (!_people.containsKey(key.$1)) {
          unawaited(
            peopleIn(key.$1).then((_) {
              if (mounted) setState(() {});
            }),
          );
        }
        continue;
      }
      final readers = facesAt[key]!
        ..retainWhere((r) => people.any((p) => p.userId == r.userId));
      if (readers.isEmpty) facesAt.remove(key);
    }
    final lastRead = list
        .where((e) => facesAt.containsKey((e.roomId, e.id)))
        .lastOrNull;
    ({bool expanded, bool delivery, TapbackEntry? retry}) footer(Event e, List<TapbackEntry> taps) {
      final key = (e.roomId, e.id);
      final open = expanded == key;
      final readers = facesAt[key]?.isNotEmpty ?? false;
      final delivery = e.delivery != Delivery.received && !open &&
          (e.delivery == Delivery.queued || e.delivery == Delivery.failed ||
              (readers && (group || e == lastRead)));
      final retry = taps.where((t) => t.mine &&
          (t.step?.step == "failed" || (t.step?.retry ?? false))).firstOrNull;
      return (expanded: open, delivery: delivery, retry: retry);
    }
    _rows = {
      for (final e in list)
        if (e.delivery != Delivery.system)
          (e.roomId, e.id): _rows[(e.roomId, e.id)] ?? GlobalKey(),
    };
    _rowCache.removeWhere((k, _) => !_rows.containsKey(k));
    final unread = firstUnreadIndex(list, unreadAtOpen);
    firstUnread = unread == null
        ? null
        : _rows[(list[unread].roomId, list[unread].id)];
    if (unread != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _checkUnread());
    }
    final originals = {
      for (final (i, e) in list.indexed)
        if (e.eventId != null && e.delivery != Delivery.system)
          (e.roomId, e.eventId): i,
    };
    // The line runs in the face column, which only incoming group
    // bubbles have; a reply to yours starts at a ring across from it.
    final lines = nearbyReplyLines(
      list,
      gutter: (e) =>
          e.delivery == Delivery.received &&
          rooms[e.roomId]?.isDirect == false,
      ringed: (e) =>
          e.delivery != Delivery.received &&
          e.delivery != Delivery.system &&
          rooms[e.roomId]?.isDirect == false,
    );
    // Header per the mocks: 64 dp, 40 dp avatar with its badge, name, and a
    // status line ("Active on X · 2m", from their latest message here).
    final heard = list.where((e) => e.delivery == Delivery.received).lastOrNull;
    final heardOn = heard == null
        ? null
        : p.routes.where((r) => r.roomId == heard.roomId).firstOrNull?.network;
    // Typing (stock2, 7): "Ava is typing…" in the header, plus a dots
    // bubble where their message will land. Every network of the person
    // counts, since their messages land in this one merged timeline.
    final typers = {
      for (final r in p.routes)
        ...?ref.watch(typingProvider(widget.session, r.roomId)).value,
    }.toList();
    // Connection trouble lives in the header, in the error colour (stock1,
    // 2), once it has lasted ([offline]).
    // The mocks' second line (stock2, msgstates2): who is in a group, else
    // where a DM lives, with when they were last active when known.
    final inGroup = rooms[route.roomId]?.isDirect == false;
    if (inGroup && !_people.containsKey(route.roomId)) {
      unawaited(
        peopleIn(route.roomId).then((_) {
          if (mounted) setState(() {});
        }),
      );
    }
    final members = [
      for (final m in _peopleNow[route.roomId] ?? const <Typer>[])
        if (m.userId != widget.session.userId()) m.name,
    ];
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 64,
        actions: [
          // Beeper's (i) (Parker 12-08): the chat's details, which so far
          // are its shared media.
          IconButton(
            tooltip: "Chat info",
            icon: const Icon(Symbols.info_rounded, size: 24),
            onPressed: () => go<void>(c, SharedMediaPage(p, widget.session)),
          ),
          const SizedBox(width: 4),
        ],
        titleSpacing: 0,
        title: Row(
          children: [
            Hero(
              tag: p.id,
              // A Matrix-native DM wears no badge (Parker, 12-03).
              child: Avatar(
                p,
                size: 44,
                active: route.roomId,
                // Rooms often lack an avatar while the partner has one.
                photoSource: direct ? heard?.senderAvatar : null,
                badges:
                    !(direct && p.routes.length == 1 &&
                        p.routes.single.network == Network.matrix),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    ref.watch(roomNameProvider(widget.session, route.roomId)) ??
                        p.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: type(20),
                  ),
                  if (offline)
                    Row(
                      spacing: 4,
                      children: [
                        Icon(
                          Symbols.cloud_off_rounded,
                          size: 14,
                          color: Theme.of(c).colorScheme.error,
                        ),
                        Text(
                          "Offline · reconnecting",
                          style: type(
                            12,
                            FontWeight.w400,
                            Theme.of(c).colorScheme.error,
                          ),
                        ),
                      ],
                    )
                  else if (typers.isNotEmpty)
                    Text(
                      _typingLine([for (final t in typers) t.name]),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: type(12, FontWeight.w400, muted(c)),
                    )
                  // A two-person room flagged as a group would just repeat
                  // the name, so it reads like a DM instead.
                  else if (inGroup &&
                      (members.length > 1 ||
                          members.any((m) => m != p.name)))
                    Text(
                      members.join(", "),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: type(12, FontWeight.w400, muted(c)),
                    )
                  else if (heard != null && heardOn != null)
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
          key: _body,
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
              // The controls below grow and shrink (reply bar, drafts, a
              // multi-line draft); each change re-measures what's under them.
              child: NotificationListener<SizeChangedLayoutNotification>(
                onNotification: (_) {
                  WidgetsBinding.instance.addPostFrameCallback((_) => _measureUnder());
                  return true;
                },
                child: SizeChangedLayoutNotifier(
              child: Stack(
                key: _timelineArea,
                // History paints on under the controls, which paint after it.
                clipBehavior: Clip.none,
                children: [
                  Positioned(
                    left: 0,
                    top: 0,
                    right: 0,
                    bottom: -_under,
                    child: Builder(
                      builder: (c) {
                        if (!s.hasValue || s.hasError) {
                          // Errors are red, in the error colour (stock3, 11).
                          return s.hasError
                              ? const EmptyState(
                                  Symbols.error_rounded,
                                  "Can't load this chat",
                                  "Loom will retry when the connection is back.",
                                )
                              : const KnotLoader();
                        }
                        // J2 overlays history. Reserve only the normal inset
                        // below the newest message, not a row for the button.
                        // What you are reading holds still (Eli 12-05):
                        // history up to the split row is the center sliver,
                        // so older pages add above it, and newer rows and
                        // the typing bubble sit below it, where growing
                        // never moves what is on screen.
                        final split = _splitAt(list);
                        Widget row(BuildContext c, int i) {
                              final e = list[i];
                              final prev = i > 0 ? list[i - 1] : null;
                              if (e.delivery == Delivery.system) {
                                return Center(
                                  child: Padding(
                                    padding: const EdgeInsets.all(8),
                                    child: Text(
                                      e.body,
                                      style: type(
                                        13,
                                        FontWeight.w400,
                                        muted(c),
                                      ),
                                    ),
                                  ),
                                );
                              }
                              final own = e.delivery != Delivery.received;
                              final key = (e.roomId, e.id);
                              final original = originals[(e.roomId, e.reply?.eventId)];
                              // Who wrote what (stock2 5-7, Beeper): the
                              // name above the first bubble of a run, the
                              // face beside its last.
                              final next = i + 1 < list.length
                                  ? list[i + 1]
                                  : null;
                              final face = !own && rooms[e.roomId]?.isDirect == false;
                              final firstInRun = !_sameRun(prev, e);
                              final joinsNext = _sameRun(e, next);
                              final taps = tapbacksOf(e);
                              final below = footer(e, taps);
                              // Identity still groups names and faces across a footer;
                              // only the two edges on either side of it untuck.
                              final above = firstInRun ? null : footer(prev!, tapbacksOf(prev));
                              final corners = _corners(
                                own: own,
                                first: above == null || above.expanded || above.delivery ||
                                    above.retry != null || taps.isNotEmpty,
                                last: !joinsNext || below.expanded || below.delivery ||
                                    below.retry != null || next!.reactions.isNotEmpty,
                              );
                              final read =
                                  annotations?.readTime(e.roomId, e.id) ??
                                  e.readAt;
                              final tapped = below.expanded;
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
                              // Everything the row draws from. While it is
                              // unchanged the row's old widget is returned,
                              // so a new snapshot or page doesn't rebuild
                              // every row on screen (#100).
                              final inputs = (
                                e, prev, next, below, above, lines[i],
                                original == null ? null : original == i - 1,
                                facesAt[key]?.map((r) => "${r.userId}@${r.ts}").join(","),
                                read, face, group, _flash == key,
                                Theme.of(c), MediaQuery.sizeOf(c).width, _pane,
                                dayLabel(e.time, DateTime.now()), p.routes.length,
                                rooms[e.roomId]?.reactions,
                              );
                              if (_rowCache[key] case (final was, final w) when was == inputs) {
                                return w;
                              }
                              // The cached row resolves sizes, themes and
                              // routes through its own element: the list
                              // slot that first built it can be gone by the
                              // time a reused row rebuilds (Eli 12-08:
                              // "Couldn't show this message" on most rows).
                              final built = Builder(builder: (c) => Padding(
                                key: _rows[key],
                                // Runs sit 2 dp apart, runs 8 dp.
                                padding: EdgeInsets.only(
                                  top: prev == null
                                      ? 0
                                      : firstInRun
                                      ? 8
                                      : 2,
                                ),
                                child: ThreadLine(
                                  into: lines[i].into,
                                  onward: lines[i].onward,
                                  hook: lines[i].hook,
                                  ring: own,
                                  // Your reply's pill face starts the line:
                                  // a loop if the thread carries on past it,
                                  // else the end hook (threadsend1).
                                  from: own &&
                                          !lines[i].into &&
                                          (lines[i].onward ||
                                              e.reply != null &&
                                                  rooms[e.roomId]?.isDirect ==
                                                      false)
                                      ? _pillFaces[key] ??= GlobalKey()
                                      : null,
                                  x: 14,
                                  reach: 16,
                                  gap: prev == null
                                      ? 0
                                      : firstInRun
                                      ? 8
                                      : 2,
                                  buildRow: (bubbleKey) => AnimatedContainer(
                                    duration: const Duration(milliseconds: 300),
                                    decoration: BoxDecoration(
                                      color: _flash == key
                                          ? Theme.of(c).colorScheme.primary
                                                .withValues(alpha: .16)
                                          : Colors.transparent,
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    child: Column(
                                      crossAxisAlignment: own
                                          ? CrossAxisAlignment.end
                                          : CrossAxisAlignment.start,
                                      children: [
                                        if (p.routes.length > 1 &&
                                            (prev == null ||
                                                prev.roomId != e.roomId))
                                          _Bookend(
                                            network: networkOf(e.roomId),
                                          ),
                                        // Quiet day dividers (stock2, 3), only where
                                        // the calendar day changes.
                                        if (prev == null ||
                                            !DateUtils.isSameDay(
                                              prev.time,
                                              e.time,
                                            ))
                                          _DayDivider(
                                            dayLabel(e.time, DateTime.now()),
                                          ),
                                        // The thread line is the only reply
                                        // marker (Eli 12-09): the original
                                        // sits above as Beeper's pill, on its
                                        // sender's side, only when no line
                                        // reaches it from there.
                                        // A photo's quote keeps its pill: a
                                        // bare thumbnail clipped its caption
                                        // (Eli 12-09).
                                        if (e.reply case final q?
                                            when !lines[i].joined ||
                                                q.media != null)
                                          _quotePill(
                                            c,
                                            q,
                                            i,
                                            original,
                                            list,
                                            face: rooms[e.roomId]?.isDirect ==
                                                    false
                                                ? _pillFaces[key] ??=
                                                      GlobalKey()
                                                : null,
                                          ),
                                        // A 1:1 header already says who it is.
                                        // With tapbacks the name shares their
                                        // row instead (Eli 12-09, Beeper).
                                        if (face && firstInRun && taps.isEmpty)
                                          _SenderName(e),
                                        _withFace(
                                          session: widget.session,
                                          face: face,
                                          shown: !joinsNext,
                                          e: e,
                                          child: SwipeToReply(
                                            own: own,
                                            onReply: () => startReply(e),
                                            child: Builder(
                                              builder: (bubble) => _HoverActions(
                                                own: own,
                                                onReact:
                                                    rooms[e.roomId]?.reactions ==
                                                        false
                                                    ? null
                                                    : (at) => openEmoji(e, at: at),
                                                onReply: () => startReply(e),
                                                onMore: () => react(e, bubble),
                                                child: GestureDetector(
                                                  // A finger's hold; a mouse's
                                                  // press-and-drag selects text.
                                                  supportedDevices: const {
                                                    PointerDeviceKind.touch,
                                                    PointerDeviceKind.stylus,
                                                    PointerDeviceKind.invertedStylus,
                                                    PointerDeviceKind.unknown,
                                                  },
                                                  onLongPress: () =>
                                                      react(e, bubble),
                                                  child: GestureDetector(
                                                  onTap: () => _tapBubble(e),
                                                  // Loom's menu, not the browser's too.
                                                  onSecondaryTapDown: (_) =>
                                                      skipBrowserMenu(),
                                                  onSecondaryTap: () =>
                                                      react(e, bubble),
                                                  child: Stack(
                                                    clipBehavior: Clip.none,
                                                    children: [
                                                      // Room above the corner for
                                                      // the tapbacks (#5): the tail's
                                                      // small dot meets the bubble.
                                                      Padding(
                                                        padding: taps.isEmpty
                                                            ? EdgeInsets.zero
                                                            : EdgeInsets.only(
                                                                top: face && firstInRun ? 0 : 29,
                                                                left: own
                                                                    ? 10
                                                                    : 0,
                                                                right: own
                                                                    ? 0
                                                                    : 10,
                                                              ),
                                                        child: _nameBeside(face && firstInRun && taps.isNotEmpty ? e : null, taps.length, _linked(e, own, ClipRRect(
                                                          key: bubbleKey,
                                                          borderRadius: corners,
                                                          child: Container(
                                                            constraints: BoxConstraints(
                                                              maxWidth: _bubbleMax(c),
                                                            ),
                                                            padding: _isTile(e)
                                                                ? EdgeInsets
                                                                      .zero
                                                                : bubblePadding,
                                                            decoration: BoxDecoration(
                                                              color:
                                                                  e.delivery ==
                                                                          Delivery
                                                                              .failed ||
                                                                      _isTile(e)
                                                                  ? null
                                                                  : own
                                                                  ? _sent(c)
                                                                  : _received(
                                                                      c,
                                                                    ),
                                                              border:
                                                                  e.delivery ==
                                                                      Delivery
                                                                          .failed
                                                                  ? Border.all(
                                                                      color: Theme.of(
                                                                        c,
                                                                      ).colorScheme.error,
                                                                      width:
                                                                          1.5,
                                                                    )
                                                                  : null,
                                                              borderRadius: corners,
                                                            ),
                                                            child: _content(
                                                              c,
                                                              e,
                                                              own,
                                                              quote: !lines[i]
                                                                      .joined ||
                                                                  e.reply?.media !=
                                                                      null,
                                                              onMenu: () =>
                                                                  react(e, bubble),
                                                            ),
                                                          ),
                                                        ))),
                                                      ),
                                                      if (taps.isNotEmpty)
                                                        Positioned(
                                                          top: 0,
                                                          left: own ? 0 : null,
                                                          right: own ? null : 0,
                                                          child: Tapbacks(
                                                            entries: taps,
                                                            own: own,
                                                            label: (k) =>
                                                                _reactions[k] ??
                                                                k,
                                                            onToggle: (k) =>
                                                                unawaited(
                                                                  toggleTapback(
                                                                    e,
                                                                    k,
                                                                  ),
                                                                ),
                                                          ),
                                                        ),
                                                    ],
                                                  ),
                                                ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                        if (below.retry case final bad?) TapbackRetry(
                                          bad: bad,
                                          onRetry: (k) =>
                                              unawaited(retryTapback(e, k)),
                                        ),
                                        if (below.delivery)
                                          DeliveryLine(
                                            event: e,
                                            readers: facesAt[key] ?? const [],
                                            names: (id) =>
                                                _name(list, e.roomId, id, direct: direct),
                                            face: (id, size) => _SenderFace(
                                              session: widget.session,
                                              name: _name(list, e.roomId, id, direct: direct),
                                              avatar: _member(e.roomId, id)?.avatar,
                                              size: size,
                                            ),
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
                                              e.delivery == Delivery.read &&
                                                      read == null
                                                  ? ""
                                                  : clock(read ?? e.time),
                                              tapped
                                                  ? p.routes
                                                        .firstWhere(
                                                          (r) =>
                                                              r.roomId ==
                                                              e.roomId,
                                                        )
                                                        .network
                                                        .label
                                                  : null,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                              ));
                              _rowCache[key] = (inputs, built);
                              return built;
                        }
                        const edge = EdgeInsets.symmetric(horizontal: 16);
                        return RepaintBoundary(
                          child: NotificationListener<ScrollMetricsNotification>(
                            onNotification: (_) {
                              _holdBottom();
                              return false;
                            },
                            // Bubbles size to the pane, not the window.
                            child: LayoutBuilder(builder: (_, box) {
                              _pane = box.maxWidth;
                              return CustomScrollView(
                              controller: scroll,
                              reverse: true,
                              physics: const BouncingScrollPhysics(),
                              center: _center,
                              slivers: [
                                // The newest message sits clear of the controls and
                                // of the eased edge above them.
                                SliverToBoxAdapter(child: SizedBox(height: _under + _edge)),
                                if (typers.isNotEmpty)
                                  SliverPadding(
                                    padding: edge,
                                    sliver: SliverToBoxAdapter(
                                      // Each typer's own face, even when
                                      // they sent the message above (Eli
                                      // 12-09: "I don't know who's typing").
                                      child: _TypingBubble(
                                        face: group
                                            ? _TypingFaces(
                                                session: widget.session,
                                                typers: typers,
                                              )
                                            : null,
                                      ),
                                    ),
                                  ),
                                SliverPadding(
                                  padding: edge,
                                  sliver: SliverList.builder(
                                    itemCount: list.length - split - 1,
                                    itemBuilder: (c, k) => row(c, split + 1 + k),
                                  ),
                                ),
                                SliverPadding(
                                  key: _center,
                                  padding: edge,
                                  // The oldest slot (top) says where history
                                  // stands: loading more, or the very start.
                                  sliver: SliverList.builder(
                                    itemCount: split + 1 + (paging || atStart || local != null ? 1 : 0),
                                    itemBuilder: (c, k) => k <= split
                                        ? row(c, split - k)
                                        : local != null && !paging
                                        ? _StartDivider(onAnotherDevice(local))
                                        : atStart && !paging
                                        ? const _StartDivider()
                                        : const Padding(
                                            padding: EdgeInsets.all(12),
                                            child: SizedBox.square(
                                              dimension: 32,
                                              child: FittedBox(
                                                child: KnotLoader(),
                                              ),
                                            ),
                                          ),
                                  ),
                                ),
                                const SliverToBoxAdapter(child: SizedBox(height: 8)),
                              ],
                            );
                            }),
                          ),
                        );
                      },
                    ),
                  ),
                  if (s.hasValue && !s.hasError) ...[
                    const ScrollEdgeFade(extent: 20),
                    // History eases out above the controls and on under them,
                    // always, with no threshold to pop in at (Eli 12-05,
                    // #155; Beeper). At rest it lies over empty background,
                    // so the newest message is never covered.
                    // The ramp runs on 12 px under the controls' top edge, so
                    // history meets the composer half-faded, as in Beeper,
                    // rather than stopping short of it.
                    ScrollEdgeFade(
                      extent: _under + _edge,
                      clearance: math.max(0, _under - 12),
                      overhang: _under,
                      bottom: true,
                    ),
                  ],
                  // Jump up (jumpdown2, P2): a tonal pill under the header that
                  // jumps to the first unread from when the chat was opened.
                  if (firstUnreadIndex(list, unreadAtOpen) case final i?)
                    Positioned(
                      top: 8,
                      left: 0,
                      right: 0,
                      child: Center(
                        child: _JumpPill(
                          "$unreadAtOpen unread since ${clock(list[i].time)}",
                          down: unreadBelow,
                          onTap: () => unawaited(jumpToUnread(list.length)),
                        ),
                      ),
                    ),
                  // Jump down (stock2b, 6): a small round button at the bottom right,
                  // floating over history only while scrolled up, with a
                  // count of what came in since (Eli 12-08 19:06). It fades
                  // in and out quickly, as Beeper's does, rather than
                  // popping.
                  Positioned(
                    right: 16,
                    bottom: 36,
                    child: IgnorePointer(
                      ignoring: !scrolledUp,
                      child: ExcludeSemantics(
                        excluding: !scrolledUp,
                        child: AnimatedOpacity(
                          opacity: scrolledUp ? 1 : 0,
                          duration: MediaQuery.disableAnimationsOf(context)
                              ? Duration.zero
                              : const Duration(milliseconds: 150),
                          curve: Curves.easeOut,
                          child: _JumpDown(
                            count: _forceDot ? 3 : newBelow,
                            onTap: jumpDown,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
                ),
              ),
            ),
            if (error != null || command is MutationError)
              // Composer errors take stock3's red failed treatment: the
              // error icon and colour. A blocked location opens the app's
              // settings on Android.
              GestureDetector(
                onTap:
                    error == LocationUnavailable.blocked &&
                        !kIsWeb &&
                        defaultTargetPlatform == TargetPlatform.android
                    ? () => unawaited(Geolocator.openAppSettings())
                    : null,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    spacing: 6,
                    children: [
                      Icon(
                        Symbols.error_rounded,
                        size: 16,
                        color: Theme.of(context).colorScheme.error,
                      ),
                      Flexible(
                        child: Text(
                          error ?? "Send not confirmed. Check the conversation before trying again.",
                          style: type(
                            13,
                            FontWeight.w500,
                            Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            if (voice != null || document != null)
              ListTile(
                leading: Icon(
                  document == null
                      ? Symbols.mic_rounded
                      : Symbols.description_rounded,
                ),
                title: Text(
                  recording ? "Recording…" : document?.name ?? "Voice draft",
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
                            setState(() => document = null);
                          }
                        },
                        icon: const Icon(Symbols.close_rounded),
                      ),
              ),
            ValueListenableBuilder(
              valueListenable: _inputState,
              builder: (c, state, _) {
                final prefix = state.$2;
                if (prefix == null) return const SizedBox.shrink();
                final matches = shortcodeMatches(prefix.toLowerCase()).take(5);
                if (matches.isEmpty) return const SizedBox.shrink();
                return SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final alias in matches)
                        TextButton(
                          onPressed: () => completeEmoji(prefix, alias.value),
                          child: Text("${alias.value} :${alias.key}:"),
                        ),
                    ],
                  ),
                );
              },
            ),
            // The @ picker (M3 menu, no mock): above the composer at the
            // field's start, a row per person with their face, name and
            // handle; arrows move the highlight, Enter or Tab picks, Esc
            // closes it.
            ValueListenableBuilder(
              valueListenable: _mentionQuery,
              builder: (c, query, _) {
                if (query == null) return const SizedBox.shrink();
                return FutureBuilder(
                  future: peopleIn(route.roomId),
                  builder: (c, people) {
                    final matches = mentionMatches(people.data ?? [], query);
                    if (matches.isEmpty) return const SizedBox.shrink();
                    return Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Padding(
                        padding: const EdgeInsetsDirectional.fromSTEB(
                          60,
                          0,
                          12,
                          6,
                        ),
                        child: ValueListenableBuilder(
                          valueListenable: _mentionPick,
                          builder: (c, pick, _) => _MentionMenu(
                            session: widget.session,
                            people: matches,
                            highlight: pick.clamp(0, matches.length - 1),
                            onPick: (p) => completeMention(query, p),
                          ),
                        ),
                      ),
                    );
                  },
                );
              },
            ),
            // Composer per the mocks: add_circle, a 48 dp surfaceContainer
            // field with the emoji button, and a separate 48 dp
            // primaryContainer circle (mic when empty on devices that can
            // record, otherwise send). It spans the timeline column, like
            // the message list above it (Eli 12-05).
            SizedBox(
              width: double.infinity,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    MenuAnchor(
                      controller: attachMenu,
                      onClose: () {
                        if (attaching) setState(() => attaching = false);
                      },
                      // Above the composer, which grows by the staged row.
                      alignmentOffset: Offset(
                        0,
                        -panelHeight - 56 - (picks.isEmpty ? 0 : stagedHeight),
                      ),
                      reservedPadding: const EdgeInsets.all(12),
                      clipBehavior: Clip.antiAlias,
                      style: const MenuStyle(
                        shape: WidgetStatePropertyAll(
                          RoundedRectangleBorder(
                            borderRadius: BorderRadius.all(Radius.circular(16)),
                          ),
                        ),
                        padding: WidgetStatePropertyAll(EdgeInsets.zero),
                      ),
                      menuChildren: [
                        if (widePicker)
                          SizedBox(width: 384, child: attachPanel),
                      ],
                      // Beeper's place and 48 dp target, the mocks' plain
                      // outlined add_circle (stock2, threads4).
                      child: SizedBox(
                        height: 48,
                        child: IconButton(
                          style: IconButton.styleFrom(
                            fixedSize: const Size.square(48),
                          ),
                          tooltip: attaching && !widePicker
                              ? "Keyboard"
                              : "Attachments",
                          color: attaching
                              ? Theme.of(c).colorScheme.primary
                              : Theme.of(c).colorScheme.onSurfaceVariant,
                          onPressed:
                              sending ||
                                  capturing ||
                                  voice != null ||
                                  document != null
                              ? null
                              : attach,
                          icon: Badge.count(
                            count: picks.length,
                            isLabelVisible: picks.isNotEmpty,
                            child: Icon(
                              attaching && !widePicker
                                  ? Symbols.keyboard_rounded
                                  : Symbols.add_circle_rounded,
                              size: 24,
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (p.routes.length > 1)
                      _SendLabel(
                        routes: order(list),
                        current: route,
                        last: {
                          for (final e in list)
                            if (e.delivery != Delivery.system) e.roomId: e.time,
                        },
                        onPick: pickRoute,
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
                              ): () {
                                if (_mentionQuery.value case final q?) {
                                  final rows = _mentionRows;
                                  if (rows.isNotEmpty) {
                                    completeMention(
                                      q,
                                      rows[_mentionPick.value.clamp(
                                        0,
                                        rows.length - 1,
                                      )],
                                    );
                                    return;
                                  }
                                }
                                final prefix = shortcode(draft.value);
                                if (prefix != null) {
                                  final alias = shortcodeMatches(
                                    prefix.toLowerCase(),
                                  ).firstOrNull;
                                  if (alias != null) {
                                    completeEmoji(prefix, alias.value);
                                    return;
                                  }
                                }
                                unawaited(
                                  picks.isNotEmpty ||
                                          document != null ||
                                          voice != null
                                      ? sendDraft()
                                      : send(),
                                );
                              },
                            const SingleActivator(
                              LogicalKeyboardKey.escape,
                            ): () {
                              // Esc closes the topmost thing first: a popover
                              // or panel, then an edit, then the reply. The
                              // draft and focus stay (Eli 12-05).
                              if (_mentionRows.isNotEmpty) {
                                _mentionQuery.value = null;
                              } else if (emojiMenu.isOpen) {
                                emojiMenu.close();
                              } else if (panel || attaching) {
                                setState(() {
                                  panel = false;
                                  attaching = false;
                                });
                              } else if (editing != null) {
                                cancelEdit();
                              } else if (replyTo != null) {
                                setState(() => replyTo = null);
                              }
                            },
                          },
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (picks.isNotEmpty)
                                StagedPicks(
                                  picks: picks,
                                  onRemove: togglePick,
                                ),
                              if (editing ?? replyTo case final r?)
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    16,
                                    8,
                                    4,
                                    0,
                                  ),
                                  child: Row(
                                    spacing: 6,
                                    children: [
                                      Icon(
                                        editing != null
                                            ? Symbols.edit_rounded
                                            : Symbols.reply_rounded,
                                        size: 16,
                                        color: muted(c),
                                      ),
                                      // A1: who wrote the message, in their
                                      // hue, never the chat's name; without
                                      // a sender, only the preview (Eli 12-05).
                                      if (editing != null
                                              ? "Editing"
                                              : r.delivery != Delivery.received
                                              ? "You"
                                              : r.senderName
                                          case final who?)
                                        Text(
                                          who,
                                          style: type(
                                            13,
                                            FontWeight.w600,
                                            editing == null &&
                                                    r.delivery ==
                                                        Delivery.received
                                                ? nameHue(r.sender ?? who)
                                                : Theme.of(c).colorScheme.primary,
                                          ),
                                        ),
                                      Expanded(
                                        child: Text(
                                          r.media != null
                                              ? "Photo"
                                              : previewOf(r.body),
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
                                        tooltip: editing != null
                                            ? "Cancel edit"
                                            : "Cancel reply",
                                        visualDensity: VisualDensity.compact,
                                        iconSize: 18,
                                        onPressed: editing != null
                                            ? cancelEdit
                                            : () => setState(
                                                () => replyTo = null,
                                              ),
                                        icon: const Icon(Symbols.close_rounded),
                                      ),
                                    ],
                                  ),
                                ),
                              Focus(
                                canRequestFocus: false,
                                skipTraversal: true,
                                onKeyEvent: _mentionKeys,
                                child: TextField(
                                  controller: draft,
                                  focusNode: field,
                                  onTap: () => setState(() {
                                    panel = false;
                                    attaching = false;
                                  }),
                                  // About six lines, then it scrolls inside.
                                  maxLines: 6,
                                  minLines: 1,
                                  textAlignVertical: TextAlignVertical.center,
                                  // Every line is exactly 18 px with its
                                  // leading split evenly, and the field's
                                  // padding is (48 - 18) / 2 a side, so one
                                  // line sits in the middle of the 48 px pill
                                  // (#37).
                                  strutStyle: const StrutStyle(
                                    fontSize: 15,
                                    height: 1.2,
                                    leadingDistribution:
                                        TextLeadingDistribution.even,
                                    forceStrutHeight: true,
                                  ),
                                  keyboardType: TextInputType.multiline,
                                  textCapitalization:
                                      TextCapitalization.sentences,
                                  style: _composerText(
                                    Theme.of(c).colorScheme.onSurface,
                                  ),
                                  decoration: InputDecoration(
                                    hintText: picks.isNotEmpty
                                        ? "Add a caption"
                                        : "Message",
                                    hintStyle: _composerText(muted(c)),
                                    filled: false,
                                    isDense: true,
                                    contentPadding: const EdgeInsets.fromLTRB(
                                      16,
                                      15,
                                      4,
                                      15,
                                    ),
                                    // The buttons keep their 48 px targets
                                    // without making the field taller.
                                    suffixIconConstraints: const BoxConstraints(
                                      minHeight: 48,
                                      maxHeight: 48,
                                    ),
                                    enabledBorder: InputBorder.none,
                                    focusedBorder: InputBorder.none,
                                    border: InputBorder.none,
                                    // Beeper's field (Parker 12-08): mic or
                                    // send inside it; the emoji button only
                                    // where there is no emoji keyboard.
                                    suffixIcon: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                    if (canHover(c)) MenuAnchor(
                                      controller: emojiMenu,
                                      alignmentOffset: Offset(
                                        -emojiPopoverSize.width,
                                        -emojiPopoverSize.height - 8,
                                      ),
                                      reservedPadding: const EdgeInsets.all(12),
                                      clipBehavior: Clip.antiAlias,
                                      style: const MenuStyle(
                                        alignment: AlignmentDirectional.topEnd,
                                        shape: WidgetStatePropertyAll(
                                          RoundedRectangleBorder(
                                            borderRadius: BorderRadius.all(
                                              Radius.circular(16),
                                            ),
                                          ),
                                        ),
                                        padding: WidgetStatePropertyAll(
                                          EdgeInsets.zero,
                                        ),
                                      ),
                                      menuChildren: [
                                        // Esc closes the picker first; see
                                        // openEmoji.
                                        CallbackShortcuts(
                                          bindings: {
                                            const SingleActivator(
                                              LogicalKeyboardKey.escape,
                                            ): emoji,
                                          },
                                          child: Focus(
                                            focusNode: _emojiFocus,
                                            child: SizedBox(
                                              width: emojiPopoverSize.width,
                                              child: EmojiPanel(
                                                popover: true,
                                                onPick: (e) =>
                                                    unawaited(pickEmoji(e)),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                      child: IconButton(
                                        key: _emojiButton,
                                        tooltip: panel && !widePicker
                                            ? "Keyboard"
                                            : "Emoji",
                                        color: muted(c),
                                        onPressed: sending ? null : emoji,
                                        icon: Icon(
                                          panel && !widePicker
                                              ? Symbols.keyboard_rounded
                                              : Symbols.mood_rounded,
                                          size: 22,
                                        ),
                                      ),
                                    ),
                                    ValueListenableBuilder(
                                      valueListenable: _inputState,
                                      builder: (c, state, _) {
                                        final cs = Theme.of(c).colorScheme;
                                        final typed = state.$1;
                                        final (tip, icon, action) = recording
                                            ? (
                                                "Stop recording",
                                                Symbols.stop_rounded,
                                                capturing ? null : () => media(null),
                                              )
                                            : typed ||
                                                  kIsWeb ||
                                                  picks.isNotEmpty ||
                                                  document != null ||
                                                  voice != null
                                            ? (
                                                "Send message",
                                                Symbols.arrow_upward_rounded,
                                                sending
                                                    ? null
                                                    : picks.isNotEmpty ||
                                                          document != null ||
                                                          voice != null
                                                    ? sendDraft
                                                    : typed
                                                    ? send
                                                    : null,
                                              )
                                            : (
                                                "Record voice",
                                                Symbols.mic_rounded,
                                                capturing || sending ? null : () => media(null),
                                              );
                                        return SizedBox.square(
                                          dimension: 48,
                                          child: Center(
                                            child: IconButton.filled(
                                              tooltip: tip,
                                              style: IconButton.styleFrom(
                                                fixedSize: const Size.square(40),
                                                backgroundColor: cs.primaryContainer,
                                                foregroundColor: cs.onPrimaryContainer,
                                                disabledBackgroundColor: cs.primaryContainer,
                                                disabledForegroundColor: cs.onPrimaryContainer
                                                    .withValues(alpha: .5),
                                              ),
                                              onPressed: action,
                                              icon: Icon(icon, size: 22),
                                            ),
                                          ),
                                        );
                                      },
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
            ),
            ListenableBuilder(
              listenable: draft,
              builder: (c, _) {
                final n = _stripped.fold(0, (a, s) => a + s.count);
                if (n == 0) return const SizedBox.shrink();
                final cs = Theme.of(c).colorScheme;
                return Padding(
                  padding: const EdgeInsets.fromLTRB(28, 0, 16, 4),
                  child: Row(
                    spacing: 6,
                    children: [
                      Icon(
                        Symbols.verified_user_rounded,
                        size: 16,
                        fill: 1,
                        color: cs.primary,
                      ),
                      Text(
                        "$n tracker${n == 1 ? "" : "s"} removed",
                        style: type(12, FontWeight.w500, muted(c)),
                      ),
                      TextButton(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        onPressed: _undoStrip,
                        child: const Text("Undo"),
                      ),
                    ],
                  ),
                );
              },
            ),
            if (panel && !widePicker)
              CallbackShortcuts(
                bindings: {
                  const SingleActivator(LogicalKeyboardKey.escape): emoji,
                },
                child: Focus(
                  focusNode: _emojiFocus,
                  child: EmojiPanel(onPick: (e) => unawaited(pickEmoji(e))),
                ),
              ),
            if (attaching && !widePicker) attachPanel,
          ],
        ),
      ),
    );
  }

  /// A text message with a web link gets its preview card (#172).
  Widget _linked(Event e, bool own, Widget bubble) {
    final link = e.media == null && e.geo == null &&
            e.delivery != Delivery.failed
        ? firstLink(e.body)
        : null;
    if (link == null) return bubble;
    return LinkCard(
      session: widget.session,
      uri: link.uri,
      shown: link.shown,
      whole: link.whole,
      own: own,
      bubble: bubble,
    );
  }

  /// Bubble body: the quoted reply, then media or text. A failed message is
  /// an outline, so its text takes the error colour.
  /// The original a reply answers, above it on the original's side: yours
  /// at the end, theirs at the start beside the face column, as wide as a
  /// bubble may be. Tapping it jumps to the original when it is loaded.
  Widget _quotePill(
    BuildContext c,
    ReplyQuote q,
    int i,
    int? original,
    List<Event> list, {
    GlobalKey? face,
  }) {
    final mine = q.sender == widget.session.userId();
    final name =
        q.senderName ?? (q.sender ?? "").split(":").first.replaceFirst("@", "");
    final pill = Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: _bubbleMax(c),
          ),
          child: ReplyQuoteView(
            quote: q,
            name: mine ? null : name,
            hue: nameHue(q.sender ?? q.senderName ?? ""),
            session: widget.session,
            onTap: original == null
                ? null
                : () => unawaited(
                    jumpToEvent(list[original], older: original < i),
                  ),
          ),
        ),
    );
    if (mine) {
      return Align(alignment: AlignmentDirectional.centerEnd, child: pill);
    }
    if (face == null) {
      return Align(alignment: AlignmentDirectional.centerStart, child: pill);
    }
    // In a group the original's small face stands in the face column
    // beside the pill, where the thread line starts (threads4, Beeper).
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        SizedBox(
          width: 36,
          child: Padding(
            padding: const EdgeInsetsDirectional.only(start: 5, bottom: 13),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: _SenderFace(
                key: face,
                session: widget.session,
                name: name,
                avatar: original == null ? null : list[original].senderAvatar,
                size: 18,
              ),
            ),
          ),
        ),
        Flexible(child: pill),
      ],
    );
  }

  /// A photo or video: a bare rounded tile, no bubble (#119). A reply's
  /// original sits above it as a pill, so a reply can be a tile too.
  bool _isTile(Event e) =>
      e.delivery != Delivery.failed &&
      e.media != null &&
      MediaView.isTile(e.media!);

  Widget _content(
    BuildContext c,
    Event e,
    bool own, {
    required VoidCallback onMenu,
    bool quote = true,
  }) {
    final scheme = Theme.of(c).colorScheme;
    Widget selectable(Widget text) =>
        MessageText(onTap: () => _tapBubble(e), onMenu: onMenu, child: text);
    final ink = e.delivery == Delivery.failed
        ? scheme.error
        : own
        ? scheme.onPrimaryContainer
        : scheme.onSurface;
    final bodyStyle = bubbleText(ink);
    final media = e.media;
    return Column(
      crossAxisAlignment: own && _isTile(e)
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        // Where the thread line stands in for the quote, a reply to a photo
        // still shows which photo.
        if (e.reply?.media case final m? when !quote && QuoteThumb.shows(m))
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: QuoteThumb(
              session: widget.session,
              media: m,
              size: 48,
              fallback: Text(
                QuoteThumb.label(m),
                style: type(13, FontWeight.w400, ink.withValues(alpha: .75)),
              ),
            ),
          ),
        if (media != null && _isTile(e)) ...[
          // Its time shows on tap, under it, as for a text bubble.
          MediaView(
            session: widget.session,
            media: media,
            radius: 20,
            // Toggles like a text bubble's tap.
            onTap: () => setState(
              () => expanded = expanded == (e.roomId, e.id)
                  ? null
                  : (e.roomId, e.id),
            ),
            onOpen: _viewable(media) ? () => unawaited(openLightbox(e)) : null,
          ),
          // The caption is its own ordinary bubble under the tile.
          if (media.caption case final cap? when cap.trim().isNotEmpty) ...[
            const SizedBox(height: 2),
            Container(
              constraints: BoxConstraints(
                maxWidth: math.max(220, MediaView.tileSize(c, media).width),
              ),
              padding: bubblePadding,
              decoration: BoxDecoration(
                color: own ? _sent(c) : _received(c),
                borderRadius: BorderRadius.circular(20),
              ),
              child: selectable(Text(cap, style: bodyStyle)),
            ),
          ],
        ] else if (media != null) ...[
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: MediaView(
              session: widget.session,
              media: media,
              onOpen: _viewable(media)
                  ? () => unawaited(openLightbox(e))
                  : MediaView.isTile(media)
                  ? null
                  : () => unawaited(download(media)),
            ),
          ),
          if (media.caption case final cap? when cap.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            selectable(Text(cap, style: bodyStyle)),
          ],
        ] else if (parseGeo(e.geo) case final point?)
          LocationCard(point, ink: ink)
        else
          selectable(
            HookBuilder(
              builder: (_) => ExpandableBody(
                useLinkedBodySpan(
                  e.body,
                  bodyStyle,
                  link: own ? ink : scheme.primary,
                  html: e.html,
                ),
                actionColor: own ? ink : scheme.primary,
                key: ValueKey((e.roomId, e.id)),
              ),
            ),
          ),
      ],
    );
  }

  /// A click on a bubble: retries a failed send, or shows or hides its time.
  void _tapBubble(Event e) {
    if (e.delivery == Delivery.failed && e.rejected == null) {
      unawaited(retry(e));
      return;
    }
    final key = (e.roomId, e.id);
    setState(() => expanded = expanded == key ? null : key);
  }

  /// Re-sends with the original transaction ID; never a second copy.
  Future<void> toggleTapback(Event e, String key) async {
    widget.tick();
    try {
      await widget.session.react(roomId: e.roomId, itemId: e.id, key: key);
    } on Object {
      if (mounted) setState(() => error = "Reaction not confirmed.");
    }
  }

  Future<void> retryTapback(Event e, String key) async {
    widget.tick();
    try {
      await widget.session.retryReaction(
        roomId: e.roomId,
        itemId: e.id,
        key: key,
      );
    } on Object {
      if (mounted) setState(() => error = "Retry failed.");
    }
  }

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
      // Seen: its notifications go, unless the tab is behind something
      // and this is only a rebuild for the message that just notified.
      if (!tabInBackground) closeNotices(r.roomId);
      unawaited(
        widget.session.markRead(roomId: r.roomId).catchError((Object _) {}),
      );
    }
  }

  /// A reader from the room's members, once loaded (#34).
  Typer? _member(String roomId, String userId) =>
      _peopleNow[roomId]?.where((p) => p.userId == userId).firstOrNull;

  /// A reader's name: their room member name, else the name on their
  /// messages here, else in a DM the person's, else the ID's localpart. A
  /// group's own name is never a reader's (#34).
  String _name(
    List<Event> list,
    String roomId,
    String userId, {
    required bool direct,
  }) =>
      _member(roomId, userId)?.name ??
      list.reversed
          .where((e) => e.sender == userId && e.senderName != null)
          .firstOrNull
          ?.senderName ??
      (direct ? widget.person.name : userId.split(":").first.replaceFirst("@", ""));

  /// Sends the picked photos (the caption rides on the first), or the file
  /// or voice draft, through the core's send queue. Bytes come from the
  /// XFile so this works with the web's blob URLs too.
  Future<void> sendDraft() async {
    final files = [
      ...picks,
      ?document,
      if (voice case final v?) XFile(v.path),
    ];
    if (files.isEmpty || uploading) return;
    widget.tick();
    setState(() {
      uploading = true;
      error = null;
    });
    final target = route;
    var caption = draft.text.trim();
    draft.clear();
    saveDraft();
    try {
      for (final x in files) {
        final bytes = await x.readAsBytes();
        final name = x.name.isNotEmpty ? x.name : x.path.split("/").last;
        final ext = name.split(".").last.toLowerCase();
        final mime =
            x.mimeType ??
            switch (ext) {
              "jpg" || "jpeg" => "image/jpeg",
              "png" => "image/png",
              "gif" => "image/gif",
              "webp" => "image/webp",
              "heic" => "image/heic",
              "m4a" => "audio/mp4",
              "mp4" || "m4v" => "video/mp4",
              "mov" => "video/quicktime",
              "webm" => "video/webm",
              "pdf" => "application/pdf",
              _ => "application/octet-stream",
            };
        int? w;
        int? h;
        int? ms;
        if (mime.startsWith("video/")) {
          // The player reads the length and frame size from the file's
          // metadata (the browser's video element on web).
          (w, h, ms) = await videoInfo(bytes, mime, name);
        } else if (mime.startsWith("image/")) {
          try {
            final img = await decodeImageFromList(bytes);
            (w, h) = (img.width, img.height);
            img.dispose();
          } on Object {
            // Size is optional metadata.
          }
        }
        await widget.session.sendMedia(
          roomId: target.roomId,
          bytes: bytes,
          filename: name,
          mimetype: mime,
          caption: caption.isEmpty ? null : caption,
          width: w,
          height: h,
          durationMs: ms,
        );
        caption = "";
        // A sent photo leaves the field at once, so a later failure
        // retries only what is left.
        if (mounted) setState(() => picks.remove(x));
      }
      await clearVoice();
      if (!mounted) return;
      setState(() {
        document = null;
        attaching = false;
      });
    } on Object {
      if (caption.isNotEmpty) putBack(target, caption, null);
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
      ..add(DiagnosticsProperty<MenuController>("emojiMenu", emojiMenu))
      ..add(DiagnosticsProperty<MenuController>("attachMenu", attachMenu))
      ..add(DiagnosticsProperty<ScrollController>("scroll", scroll))
      ..add(
        DiagnosticsProperty<(String, String)?>("expanded", expanded),
      )
      ..add(StringProperty("error", error))
      ..add(DiagnosticsProperty<AudioRecorder>("recorder", recorder))
      ..add(DiagnosticsProperty<bool>("recording", recording))
      ..add(DiagnosticsProperty<bool>("capturing", capturing))
      ..add(IterableProperty<XFile>("picks", picks))
      ..add(IterableProperty<XFile>("library", library))
      ..add(DiagnosticsProperty<bool>("attaching", attaching))
      ..add(DiagnosticsProperty<XFile?>("document", document))
      ..add(DiagnosticsProperty<File?>("voice", voice))
      ..add(DiagnosticsProperty<bool>("panel", panel))
      ..add(DiagnosticsProperty<Event?>("reactTo", reactTo))
      ..add(DiagnosticsProperty<FocusNode>("field", field))
      ..add(IntProperty("unreadAtOpen", unreadAtOpen))
      ..add(FlagProperty("unreadBelow", value: unreadBelow, ifTrue: "unread below"))
      ..add(DiagnosticsProperty<GlobalKey>("firstUnread", firstUnread))
      ..add(DiagnosticsProperty<bool>("scrolledUp", scrolledUp))
      ..add(FlagProperty("offline", value: offline, ifTrue: "offline"))
      ..add(IntProperty("newBelow", newBelow))
      ..add(StringProperty("seen", seen))
      ..add(DiagnosticsProperty<bool>("uploading", uploading))
      ..add(DiagnosticsProperty<Event?>("replyTo", replyTo))
      ..add(DiagnosticsProperty<Event?>("editing", editing))
      ..add(DiagnosticsProperty<bool>("paging", paging))
      ..add(DiagnosticsProperty<bool>("atStart", atStart));
  }
}

/// The index in [list] (oldest first) of the first of the [unread] newest
/// messages from others: the SDK counts only those, not your own messages
/// or room events, so they are skipped when counting back. Null when there
/// is none or the list doesn't reach back that far yet.
int? firstUnreadIndex(List<Event> list, int unread) {
  if (unread <= 0) return null;
  var left = unread;
  for (var i = list.length - 1; i >= 0; i--) {
    if (list[i].delivery == Delivery.received && --left == 0) return i;
  }
  return null;
}

/// Combined timeline: where one network's stretch starts, its logo, name and
/// a hairline (Parker 23:58, bookend A).
class _JumpPill extends StatelessWidget {
  const new(this.label, {required this.onTap, this.down = false});
  final String label;
  final VoidCallback onTap;

  /// The unread is below the view, not up in history.
  final bool down;

  @override
  Widget build(BuildContext c) {
    final s = Theme.of(c).colorScheme;
    return Material(
      color: s.surfaceContainerHigh,
      shape: const StadiumBorder(),
      elevation: 1,
      shadowColor: Colors.black,
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 16, 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 6,
            children: [
              Icon(
                down ? Symbols.arrow_downward_rounded : Symbols.arrow_upward_rounded,
                size: 18,
                color: s.onSurface,
              ),
              Text(label, style: type(13, FontWeight.w500, s.onSurface)),
            ],
          ),
        ),
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(StringProperty("label", label))
      ..add(ObjectFlagProperty<VoidCallback>.has("onTap", onTap))
      ..add(FlagProperty("down", value: down, ifTrue: "down"));
  }
}

/// Review switch: `?debug=j2dot` puts a count of 3 on the jump-down button
/// whenever it shows, so it can be captured without sending a message.
final bool _forceDot = Uri.base.queryParameters["debug"] == "j2dot";

const _messageWidth = 480.0;

/// The jump-down button: a small round tonal button with stock2b's double
/// chevron, as Beeper sizes it (Eli 12-08 23:45), and a small badge on its
/// corner counting what came in below.
class _JumpDown extends StatelessWidget {
  const new({required this.count, required this.onTap});
  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext c) {
    final s = Theme.of(c).colorScheme;
    return Tooltip(
      message: "Jump to latest",
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Material(
            color: s.secondaryContainer,
            shape: const CircleBorder(),
            // Level 2 (3 dp): enough to float over history, no FAB bulk.
            elevation: 3,
            shadowColor: Colors.black,
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: onTap,
              child: SizedBox.square(
                dimension: 40,
                child: Icon(
                  Symbols.keyboard_double_arrow_down_rounded,
                  size: 20,
                  color: s.onSecondaryContainer,
                ),
              ),
            ),
          ),
          if (count > 0)
            Positioned(
              top: -4,
              right: -4,
              child: Container(
                constraints: const BoxConstraints(minWidth: 16),
                height: 16,
                padding: const EdgeInsets.symmetric(horizontal: 4),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: s.primary,
                  borderRadius: const BorderRadius.all(Radius.circular(8)),
                ),
                child: Text(
                  count > 99 ? "99+" : "$count",
                  style: type(10, FontWeight.w600, s.onPrimary),
                ),
              ),
            ),
        ],
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(IntProperty("count", count))
      ..add(ObjectFlagProperty<VoidCallback>.has("onTap", onTap));
  }
}

class _DayDivider extends StatelessWidget {
  const new(this.label);
  final String label;

  @override
  Widget build(BuildContext c) {
    final line = Expanded(
      child: Divider(height: 1, color: Theme.of(c).colorScheme.outlineVariant),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 16, 8, 12),
      child: Row(
        spacing: 12,
        children: [
          line,
          Text(label, style: type(12, FontWeight.w500, muted(c))),
          line,
        ],
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(StringProperty("label", label));
  }
}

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

/// Inline network choice. Press, hold and slide up picks from a list that grows out of the
/// label (hold3, locked 22:14, "YES THAT"), with the current network under
/// the thumb; releasing off the list cancels. A tap opens the same list and
/// leaves it open to click, which is the Send via sheet on desktop and web;
/// a horizontal swipe steps through the chips.
class _SendLabel extends HookWidget {
  const new({
    required this.routes,
    required this.current,
    required this.last,
    required this.onPick,
  });
  final List<Endpoint> routes;
  final Endpoint current;

  /// Newest message time per room, for each row's second line.
  final Map<String, DateTime> last;
  final ValueChanged<Endpoint> onPick;

  static const _row = 52.0;
  static const _width = 230.0;

  @override
  Widget build(BuildContext c) {
    final portal = useMemoized(OverlayPortalController.new);
    final link = useMemoized(LayerLink.new);
    final hover = useState<int?>(null);
    final drag = useState<double>(0);
    // Opened by a tap: stays until a row is picked or a tap outside.
    final sticky = useState(false);
    void close() {
      portal.hide();
      hover.value = null;
      sticky.value = false;
    }

    final s = Theme.of(c).colorScheme;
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
    return CompositedTransformTarget(
      link: link,
      child: OverlayPortal(
        controller: portal,
        overlayChildBuilder: (_) => Stack(
          children: [
            if (sticky.value)
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: close,
                ),
              ),
            CompositedTransformFollower(
              link: link,
              targetAnchor: Alignment.bottomLeft,
              followerAnchor: Alignment.bottomLeft,
              offset: const Offset(-12, 4),
              child: Align(
                alignment: Alignment.bottomLeft,
                child: Material(
                  color: s.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(20),
                  elevation: 3,
                  shadowColor: Colors.black,
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: SizedBox(
                      width: _width,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final (i, r) in stack.indexed.toList().reversed)
                            _SendRow(
                              route: r,
                              last: last[r.roomId],
                              current: r == current,
                              lit: hover.value == i,
                              onTap: sticky.value
                                  ? () {
                                      close();
                                      if (r != current) onPick(r);
                                    }
                                  : null,
                              onHover: sticky.value
                                  ? (on) => hover.value = on ? i : null
                                  : null,
                            ),
                          // The label stays visible under the list.
                          SizedBox(
                            height: 28,
                            child: Padding(
                              padding: const EdgeInsets.only(left: 8),
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: label,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        child: Tooltip(
          message: "Send via ${current.network.label}",
          child: MouseRegion(
            cursor: routes.length < 2
                ? MouseCursor.defer
                : SystemMouseCursors.click,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: routes.length < 2
                  ? null
                  : () {
                      sticky.value = true;
                      hover.value = null;
                      portal.show();
                    },
              onHorizontalDragStart: (_) => drag.value = 0,
              onHorizontalDragUpdate: (d) => drag.value += d.delta.dx,
              onHorizontalDragEnd: (_) {
                if (drag.value.abs() > 24) step(drag.value < 0 ? 1 : -1);
              },
              onLongPressStart: (_) {
                if (routes.length < 2) return;
                sticky.value = false;
                hover.value = 0;
                portal.show();
                unawaited(HapticFeedback.selectionClick());
              },
              onLongPressMoveUpdate: (d) {
                if (!portal.isShowing) return;
                // The label row sits under the list, so rows start above it.
                final up = -d.localOffsetFromOrigin.dy - 14;
                final i = (up / _row).floor();
                final next =
                    d.localOffsetFromOrigin.dx.abs() > _width ||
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
              child: SizedBox.square(
                dimension: 48,
                child: Center(child: Mark(current.network, size: 22)),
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
      ..add(DiagnosticsProperty<Map<String, DateTime>>("last", last))
      ..add(ObjectFlagProperty<ValueChanged<Endpoint>>.has("onPick", onPick));
  }
}

/// One network in the Send via list (hold3): the mark, the network name and
/// when its last message was, lit under the thumb or pointer.
class _SendRow extends StatelessWidget {
  const new({
    required this.route,
    required this.last,
    required this.current,
    required this.lit,
    required this.onTap,
    required this.onHover,
  });
  final Endpoint route;
  final DateTime? last;
  final bool current;
  final bool lit;
  final VoidCallback? onTap;
  final ValueChanged<bool>? onHover;

  @override
  Widget build(BuildContext c) {
    final s = Theme.of(c).colorScheme;
    return Material(
      color: lit ? s.secondaryContainer : Colors.transparent,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onHover: onHover,
        child: SizedBox(
          height: _SendLabel._row,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              spacing: 12,
              children: [
                Mark(route.network, size: 26),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        route.network.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: type(
                          15,
                          lit ? FontWeight.w600 : FontWeight.w500,
                          lit ? s.onSecondaryContainer : s.onSurface,
                        ),
                      ),
                      if (last case final t?)
                        DefaultTextStyle.merge(
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          child: Ago(
                            t,
                            prefix: "Last message ",
                            style: type(12, FontWeight.w400, muted(c)),
                          ),
                        ),
                    ],
                  ),
                ),
                if (current)
                  Icon(Symbols.check_rounded, size: 18, color: s.primary),
              ],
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
      ..add(DiagnosticsProperty<Endpoint>("route", route))
      ..add(DiagnosticsProperty<DateTime?>("last", last))
      ..add(DiagnosticsProperty<bool>("current", current))
      ..add(DiagnosticsProperty<bool>("lit", lit))
      ..add(ObjectFlagProperty<VoidCallback?>.has("onTap", onTap))
      ..add(ObjectFlagProperty<ValueChanged<bool>?>.has("onHover", onHover));
  }
}

/// "Ava is typing…", "Ava and Eli are typing…", "3 people are typing…".
String _typingLine(List<String> names) => switch (names) {
  [final a] => "$a is typing…",
  [final a, final b] => "$a and $b are typing…",
  _ => "${names.length} people are typing…",
};

/// stock2, 7: three dots in a received bubble, where their message lands.
/// The dots pulse in turn; with reduced motion they stay still.
class _TypingBubble extends HookWidget {
  const new({this.face});

  /// The typer's face in groups (stock2, 7); DMs have none.
  final Widget? face;

  @override
  Widget build(BuildContext c) {
    final still = MediaQuery.disableAnimationsOf(c);
    final t = useAnimationController(
      duration: const Duration(milliseconds: 1200),
    );
    useEffect(() {
      if (!still) t.repeat();
      return null;
    }, [still]);
    final v = useAnimation(t);
    final dot = Theme.of(c).colorScheme.onSurfaceVariant;
    return Semantics(
      label: "Typing",
      child: Align(
        alignment: Alignment.centerLeft,
        child: Padding(
          padding: const EdgeInsets.only(top: 4),
          child: _faceRow(
            face,
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
              decoration: BoxDecoration(
                color: _received(c),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 5,
                children: [
                  for (var i = 0; i < 3; i++)
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: dot.withValues(
                          alpha: still
                              ? .7
                              : .35 + .65 * _pulse((v - i / 6) % 1),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Who is typing in a group: up to three faces, the first in front and
/// each next one tucked 12 dp behind it, each ringed in the background so
/// they read apart. An initial stands in for a missing photo.
class _TypingFaces extends StatelessWidget {
  const new({required this.session, required this.typers});
  final LoomSession session;
  final List<Typer> typers;

  @override
  Widget build(BuildContext c) {
    final shown = typers.take(3).toList();
    final ring = Theme.of(c).scaffoldBackgroundColor;
    return SizedBox(
      width: 28 + 16.0 * (shown.length - 1),
      height: 28,
      child: Stack(
        children: [
          for (final (i, t) in shown.indexed.toList().reversed)
            Positioned(
              left: 16.0 * i,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: shown.length > 1
                      ? Border.all(color: ring, width: 1.5)
                      : null,
                ),
                child: Tooltip(
                  message: t.name,
                  child: _SenderFace(
                    session: session,
                    name: t.name,
                    avatar: t.avatar,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<LoomSession>("session", session))
      ..add(IterableProperty<Typer>("typers", typers));
  }
}

/// 0 to 1 and back over the first half of the cycle, then rest.
double _pulse(double x) => x < .5 ? 1 - (x * 4 - 1).abs() : 0;

/// Radius 20 with tucked corners on the sender's side inside a run.
BorderRadius _corners({
  required bool own,
  required bool first,
  required bool last,
}) {
  const r = Radius.circular(20);
  const t = Radius.circular(6);
  return own
      ? BorderRadius.only(
          topLeft: r,
          bottomLeft: r,
          topRight: first ? r : t,
          bottomRight: last ? r : t,
        )
      : BorderRadius.only(
          topRight: r,
          bottomRight: r,
          topLeft: first ? r : t,
          bottomLeft: last ? r : t,
        );
}

bool _sameRun(Event? a, Event? b) =>
    a != null &&
    b != null &&
    a.delivery != Delivery.system &&
    b.delivery != Delivery.system &&
    a.delivery != Delivery.failed &&
    b.delivery != Delivery.failed &&
    (a.delivery == Delivery.received) == (b.delivery == Delivery.received) &&
    a.sender != null &&
    a.sender == b.sender &&
    a.roomId == b.roomId &&
    DateUtils.isSameDay(a.time, b.time) &&
    b.time.difference(a.time).abs() < const Duration(minutes: 5);

/// A received group bubble with its 28 dp face slot; only the last bubble
/// of a run shows the face, the rest keep the slot so the run lines up.
Widget _withFace({
  required LoomSession session,
  required bool face,
  required bool shown,
  required Event e,
  required Widget child,
}) => face
    ? _faceRow(
        shown
            ? _SenderFace(
                session: session,
                name: _senderLabel(e),
                avatar: e.senderAvatar,
              )
            : const SizedBox(width: 28),
        child,
      )
    : child;

/// [bubble] under its sender's name on the tapbacks' 29 dp row: the name
/// on the left, the tapbacks on the right, so neither adds a line (Eli
/// 12-09, Beeper). Without [e] the bubble alone.
Widget _nameBeside(Event? e, int taps, Widget bubble) => e == null
    ? bubble
    : Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            height: 29,
            child: Padding(
              // Clear of the tapback stack, which overhangs 10 dp.
              padding: EdgeInsets.only(
                left: 13,
                right: Tapbacks.box + Tapbacks.step * (taps - 1) - 6,
                bottom: 3,
              ),
              child: Align(
                alignment: Alignment.bottomLeft,
                widthFactor: 1,
                child: _SenderName.text(e),
              ),
            ),
          ),
          bubble,
        ],
      );

Widget _faceRow(Widget? face, Widget child) => face == null
    ? child
    : Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        spacing: 8,
        children: [
          face,
          Flexible(child: child),
        ],
      );

/// The composer's text and hint: 15 px on the same evenly split 18 px line
/// as its strut, so the glyphs sit centred in the line box (#37).
TextStyle _composerText(Color color) => type(15, FontWeight.w400, color)
    .copyWith(height: 1.2, leadingDistribution: TextLeadingDistribution.even);

String _senderLabel(Event e) =>
    e.senderName ?? (e.sender ?? "?").split(":").first.replaceFirst("@", "");

/// Sender names take one of a few stable hues, as in the mocks (Eli blue,
/// Ava orange), picked from the user ID so a person keeps theirs.
class _SenderName extends StatelessWidget {
  const new(this.e);
  final Event e;

  /// The name alone, for a row that places it.
  static Widget text(Event e) => Text(
    _senderLabel(e),
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: type(12.5, FontWeight.w500, nameHue(e.sender ?? _senderLabel(e))),
  );

  @override
  Widget build(BuildContext c) => Padding(
    padding: const EdgeInsets.fromLTRB(36 + 13, 6, 0, 3),
    child: text(e),
  );

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(StringProperty("sender", e.sender));
  }
}

/// A 28 dp face: their Matrix avatar when they have one, else an initial.
class _SenderFace extends StatelessWidget {
  const new({
    required this.session,
    required this.name,
    this.avatar,
    this.size = 28,
    super.key,
  });
  final LoomSession session;
  final String name;
  final String? avatar;
  final double size;

  @override
  Widget build(BuildContext c) => SizedBox.square(
    dimension: size,
    child: ClipOval(
      child: MatrixPhoto(
        session: session,
        source: avatar,
        size: size,
        fallback: Face(name, size: size),
      ),
    ),
  );

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<LoomSession>("session", session))
      ..add(StringProperty("name", name))
      ..add(StringProperty("avatar", avatar))
      ..add(DoubleProperty("size", size));
  }
}

/// Photos and videos open in the lightbox; other files do not.
bool _viewable(MediaInfo? m) =>
    (m?.mimetype ?? "").startsWith("image/") ||
    (m?.mimetype ?? "").startsWith("video/");

/// The top of a chat's history, once back-pagination reaches it.
class _StartDivider extends StatelessWidget {
  const new([this.label = "Start of conversation"]);
  final String label;

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(StringProperty("label", label));
  }
  @override
  Widget build(BuildContext c) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 16),
    child: Row(
      spacing: 12,
      children: [
        const Expanded(child: Divider()),
        Text(
          label,
          style: type(12, FontWeight.w500, muted(c)),
        ),
        const Expanded(child: Divider()),
      ],
    ),
  );
}

/// Desktop: hovering a bubble shows React, Reply and More beside it, since
/// a mouse has no long-press. Touch never hovers, so phones are unchanged.
class _HoverActions extends HookWidget {
  const new({
    required this.own,
    required this.onReact,
    required this.onReply,
    required this.onMore,
    required this.child,
  });
  final bool own;

  /// Gets the React button's global rect, for the picker to open beside.
  /// Null where the network takes no reactions (#35).
  final ValueChanged<Rect>? onReact;
  final VoidCallback onReply;
  final VoidCallback onMore;
  final Widget child;

  @override
  Widget build(BuildContext c) {
    final hover = useState(false);
    final cs = Theme.of(c).colorScheme;
    // On a phone the bar never shows, and the room it keeps would narrow
    // every bubble (Parker 12-08).
    if (!canHover(c)) return child;
    Widget action(IconData icon, String tip, VoidCallback onTap) => IconButton(
      tooltip: tip,
      onPressed: onTap,
      iconSize: 18,
      visualDensity: VisualDensity.compact,
      style: IconButton.styleFrom(foregroundColor: cs.onSurfaceVariant),
      icon: Icon(icon),
    );
    final bar = AnimatedOpacity(
      opacity: hover.value ? 1 : 0,
      duration: motion(c),
      child: IgnorePointer(
        ignoring: !hover.value,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (onReact case final react?)
              Builder(
                builder: (b) => action(
                  Symbols.add_reaction_rounded,
                  "React",
                  () {
                    final box = b.findRenderObject()! as RenderBox;
                    react(box.localToGlobal(Offset.zero) & box.size);
                  },
                ),
              ),
            action(Symbols.reply_rounded, "Reply", onReply),
            action(Symbols.more_vert_rounded, "More", onMore),
          ],
        ),
      ),
    );
    return MouseRegion(
      onEnter: (_) => hover.value = true,
      onExit: (_) => hover.value = false,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (own) bar,
          Flexible(
            child: MouseRegion(cursor: SystemMouseCursors.click, child: child),
          ),
          if (!own) bar,
        ],
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<bool>("own", own))
      ..add(ObjectFlagProperty<ValueChanged<Rect>?>.has("onReact", onReact))
      ..add(ObjectFlagProperty<VoidCallback>.has("onReply", onReply))
      ..add(ObjectFlagProperty<VoidCallback>.has("onMore", onMore));
  }
}

/// A picked mention in the composer: an M3 input chip, face and short name,
/// that the caret steps over and backspace deletes whole.
class _MentionPill extends StatelessWidget {
  const new({required this.session, required this.mention});
  final LoomSession session;
  final Mention mention;

  @override
  Widget build(BuildContext c) {
    final s = Theme.of(c).colorScheme;
    return Container(
      height: 24,
      margin: const EdgeInsets.symmetric(horizontal: 1),
      padding: const EdgeInsetsDirectional.fromSTEB(2, 2, 8, 2),
      decoration: BoxDecoration(
        color: s.secondaryContainer,
        borderRadius: const BorderRadius.all(Radius.circular(12)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 4,
        children: [
          _SenderFace(
            session: session,
            name: mention.label,
            avatar: mention.avatar,
            size: 20,
          ),
          Text(
            mention.label,
            style: type(14, FontWeight.w500, s.onSecondaryContainer),
          ),
        ],
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<LoomSession>("session", session))
      ..add(DiagnosticsProperty<Mention>("mention", mention));
  }
}

/// The @ picker: an M3 menu surface with a row per person (face, short
/// name, handle) and the highlighted row tinted.
class _MentionMenu extends StatelessWidget {
  const new({
    required this.session,
    required this.people,
    required this.highlight,
    required this.onPick,
  });
  final LoomSession session;
  final List<Typer> people;
  final int highlight;
  final ValueChanged<Typer> onPick;

  @override
  Widget build(BuildContext c) {
    final s = Theme.of(c).colorScheme;
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 240, maxWidth: 360),
      child: Material(
        color: s.surfaceContainer,
        elevation: 3,
        shadowColor: Colors.black,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(12)),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (i, p) in people.indexed)
                InkWell(
                  onTap: () => onPick(p),
                  child: Container(
                    height: 48,
                    color: i == highlight
                        ? s.onSurface.withValues(alpha: .1)
                        : null,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      spacing: 12,
                      children: [
                        _SenderFace(
                          session: session,
                          name: p.name,
                          avatar: p.avatar,
                          size: 28,
                        ),
                        Flexible(
                          child: Text(
                            mentionLabel(p.name, p.userId),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: type(14, FontWeight.w500, s.onSurface),
                          ),
                        ),
                        Flexible(
                          child: Text(
                            p.userId,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: type(12, FontWeight.w400, muted(c)),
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
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<LoomSession>("session", session))
      ..add(IterableProperty<Typer>("people", people))
      ..add(IntProperty("highlight", highlight))
      ..add(ObjectFlagProperty<ValueChanged<Typer>>.has("onPick", onPick));
  }
}
