import "dart:async";
import "dart:math" show min;

import "package:fast_immutable_collections/fast_immutable_collections.dart";
import "package:file_selector/file_selector.dart" show openFiles;
import "package:flutter/foundation.dart"
    show
        TargetPlatform,
        defaultTargetPlatform,
        kIsWeb,
        setEquals,
        visibleForTesting;
import "package:flutter/gestures.dart" show kDoubleTapTimeout;
import "package:flutter/services.dart";
import "package:flutter/widgets.dart"
    show AppLifecycleListener, FocusNode, TextEditingController, WidgetsBinding;
import "package:freezed_annotation/freezed_annotation.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:hooks_riverpod/misc.dart" show ProviderFamily;
import "package:image_picker/image_picker.dart";
import "package:riverpod_annotation/experimental/scope.dart";
import "package:riverpod_annotation/riverpod_annotation.dart";

import "../../../shared/storage.dart";
import "../../composer/application/draft_sync.dart";
import "../../composer/application/room_drafts.dart";
import "../../composer/data/load_attachment.dart";
import "../../composer/data/location.dart";
import "../../ghost/ghost_store.dart";
import "../../media/data/media_drafts.dart" show DamagedDraft;
import "../../media/data/staged_drafts.dart";
import "../../media/data/voice_recorder.dart";
import "../../networks/chat_adapter.dart";
import "../../networks/registry.dart";
import "../../session/application/account.dart";
import "../../session/data/saved_identity.dart"
    if (dart.library.js_interop) "../../session/data/saved_identity_web.dart";
import "../../session/domain/session.dart";
import "../../settings/application/control.dart";
import "../../settings/application/preferences.dart";
import "../presentation/chat_controls.dart";
import "chat.dart";
import "outgoing_typing.dart";

part "composer.freezed.dart";
part "composer.g.dart";

/// What the composer shows besides the text in its field.
@freezed
abstract class ComposerState with _$ComposerState {
  const factory({
    /// The red line above the message bar.
    String? error,

    /// Picked photos waiting for a caption, in pick order.
    @Default(IListConst<DraftPick>([])) IList<DraftPick> picks,

    /// Web and desktop: photos browsed in this chat, newest first.
    @Default(IListConst<XFile>([])) IList<XFile> library,
    VoiceDraft? voice,
    @Default(false) bool recording,

    /// Starting or stopping the microphone, or finding the location.
    @Default(false) bool capturing,

    /// Sending attachments, [processed] of [total] done; [retry] offers the
    /// ones that failed again.
    @Default(false) bool uploading,
    @Default(0) int processed,
    @Default(0) int total,
    @Default(false) bool retry,

    /// The attach panel (stock2b, 5) in the keyboard's place.
    @Default(false) bool attaching,

    /// A panel just closed for the keyboard, which is still on its
    /// way: its space is kept, so a second tap still hits the toggle.
    @Default(false) bool handoff,

    /// The emoji panel in the keyboard's place (stock1, 3). When [reactTo]
    /// is set, it picks a reaction for that message instead of typing.
    @Default(false) bool panel,
    Event? reactTo,

    /// The message the composer replies to (reply bar A1).
    Event? reply,

    /// Edit happens in the composer: the bar above the field says what is
    /// being edited, the draft holds its text, and send saves it.
    Event? editing,

    /// The words last submitted for [editing], while their answer is still
    /// to come. Sending those again does nothing; others go out after them.
    String? savingEdit,
  }) = _ComposerState;

  const new _();

  List<XFile> get files => [for (final pick in picks) pick.file];
  bool get hasMedia => voice != null || picks.isNotEmpty;

  /// The bar can't change network now, nor take a reply or an edit.
  bool get busy => uploading || recording || capturing;
}

/// A file for the bar that found it taken, and the recording it was if it was
/// one: its send failed, or it was in a draft that took a while to read.
typedef _Returned = ({DraftPick pick, VoiceDraft? voice, bool failed});

/// What the message bars of one login share about the rooms, or about one
/// thread, so that a chat
/// opened again knows what the bar before it left under way (#447).
class _Bars {
  /// The bars on screen, the last opened last.
  final open = <Composer>[];

  /// The bars sending files, which go on when their chat is closed.
  final sending = <Composer>{};

  /// The failed sends stacked at the top of each room's bar, to tell them from
  /// what was typed there since.
  final handedBack = <String, String>{};

  /// The last save of a room's words or files. One that failed is not tried
  /// again after a later one.
  final saves = <String, Object>{};

  final _adding = <String, Future<void>>{};
  final _waits = <Timer, Completer<void>>{};
  bool _closed = false;

  Composer? at(String room, {Composer? but}) => open
      .where((bar) => bar._route.roomId == room && !identical(bar, but))
      .lastOrNull;

  /// What is still being added to the saved draft [key] is for. A bar that
  /// opens on it reads the draft after it, or it would save over it.
  Future<void>? adding(String key) => _adding[key];

  /// Adds to a saved draft once its bar is gone, one at a time: each reads
  /// what the one before it wrote. While the phone can't get at its drafts,
  /// what is to be added waits here and is tried again.
  Future<void> add(String key, Future<void> Function() write) async {
    final Future<void>? before = _adding[key];
    final done = Completer<void>();
    _adding[key] = done.future;
    if (before != null) await before;
    await untilDone(write);
    if (identical(_adding[key], done.future)) unawaited(_adding.remove(key));
    done.complete();
  }

  /// Tries [write] until it works, or never can. It is tried once even when the
  /// login was left: its drafts are kept, and nothing else would save this or
  /// take out what was sent. Once signing out erased them, [RoomDrafts.ended]
  /// keeps each [write] from saving.
  Future<void> untilDone(Future<void> Function() write) async {
    for (var wait = 2; ; wait = min(wait * 2, 60)) {
      try {
        await write();
        break;
      } on Object catch (e) {
        // Files too large to save, or gone, stay so.
        if (_closed || e is StateError) break;
        final again = Completer<void>();
        final timer = Timer(Duration(seconds: wait), again.complete);
        _waits[timer] = again;
        await again.future;
        _waits.remove(timer);
        if (_closed) break;
      }
    }
  }

  void close() {
    _closed = true;
    for (final MapEntry(key: timer, value: again) in _waits.entries.toList()) {
      timer.cancel();
      if (!again.isCompleted) again.complete();
    }
  }

  /// The files on their way, sent or removed, by ID. A saved draft holds one
  /// until it is certainly gone, in case the app is closed, but no bar stages
  /// it from there or sends it again. A file that comes back leaves this.
  final away = <String>{};

  /// What the files that are voice notes play, by ID. One staged beside other
  /// files is a pick like them, and says it nowhere else.
  final voices = <String, DraftVoice>{};
}

/// The bars of the chats, or of the thread under a root: a chat and each of
/// its threads have a draft and files of their own (#236).
final ProviderFamily<_Bars, (LoomSession, String?)> _barsProvider = Provider
    .autoDispose
    .family<_Bars, (LoomSession, String?)>((ref, of) {
      ref.retainSession(of.$1);
      final bars = _Bars();
      ref.onDispose(bars.close);
      return bars;
    });

/// The open chat's composer: its draft in the network being sent on, what is
/// staged beside it, and sending. In a thread, that thread's.
@Riverpod(
  dependencies: [currentChat, PickedRoute, chatRoute, shownRoom, chatControls],
)
class Composer extends _$Composer {
  late LoomSession _session;
  late ChatControls _controls;
  late NetworkRegistry _registry;
  late Endpoint _route;

  /// The root of the thread this is the message bar of, or null in a chat.
  String? _thread;

  /// The rooms of on-device bridges. Kept here because the draft is saved
  /// while the chat closes, when no provider can be read.
  late ISet<String> _onDevice;
  late RoomDrafts _drafts;
  late _Bars _bars;
  late bool _persistMedia;
  late ProviderSubscription<Control> _policy;

  /// What was last set, which stays readable while the chat closes.
  ComposerState _now = const ComposerState();
  final _typing = OutgoingTyping();

  @override
  ComposerState build() {
    _session = ref.read(currentSessionProvider);
    _controls = ref.watch(chatControlsProvider);
    _thread = ref.read(currentChatProvider).thread?.root;
    ref
      ..listen(
        networkRegistryProvider(_session),
        fireImmediately: true,
        (_, next) => _registry = next,
      )
      ..listen(
        chatRouteProvider,
        fireImmediately: true,
        (_, next) => _route = next,
      )
      ..listen(
        roomMapProvider(_session).select(
          (rooms) => ISet({
            for (final r in rooms.value?.values ?? const <RoomSummary>[])
              if (r.localBridge) r.id,
          }),
        ),
        fireImmediately: true,
        (_, next) => _onDevice = next,
      );
    // Opened again on another room, or the person's routes changed. Providers
    // can't change while widgets build.
    ref.listen(currentChatProvider, (was, next) {
      final String? room = next.room == was?.room ? null : next.room;
      scheduleMicrotask(() {
        if (ref.mounted) _follow(room);
      });
    });
    _drafts = RoomDrafts(
      ref.read(deviceSettingsProvider),
      _session.userId(),
      _session,
      _thread,
    );
    _persistMedia =
        _session.storesOnDevice &&
        (kIsWeb || defaultTargetPlatform == TargetPlatform.android);
    // Ghost Mode or the typing setting turning off stops a typing notice
    // already sent.
    _policy = ref.listen(controlProvider(_session), (_, policy) {
      if (!_typingAllowed(policy)) _typing.stop();
    });
    ref
      ..listen(ghostProvider(_session), (_, ghost) {
        if (ghost.isRoomProtected(_route.roomId)) _typing.stop();
      })
      ..listen(typingPreferenceProvider, (_, enabled) {
        if (!enabled) _typing.stop();
      });
    _bars = ref.watch(_barsProvider((_session, _thread)));
    final Event? reply = _loadDraft();
    _controls.text.follow();
    _draft.addListener(queueDraft);
    _controls.text.field.addListener(_stopTypingOffField);
    StreamSubscription<String?>? news;
    // A thread's draft stays on this device.
    if (_thread == null) {
      ref.listen(draftSyncProvider(_session), fireImmediately: true, (_, next) {
        unawaited(news?.cancel());
        news = next.listen((room) {
          if (room == null ||
              ref
                  .read(currentChatProvider)
                  .person
                  .routes
                  .any((r) => r.roomId == room && room != _route.roomId)) {
            unawaited(_preferDraft());
          }
        });
      });
    }
    final lifecycle = AppLifecycleListener(
      onInactive: _typing.stop,
      onHide: () {
        _typing.stop();
        if ((_draftTimer?.isActive ?? false) || _draftFailed || _mediaFailed) {
          saveDraft();
        }
        // Coming back is like opening the chat again: what was written on
        // another device meanwhile shows.
        if (!_loadingDraft && _now.editing == null && !_now.hasMedia) {
          _loaded = (text: _draft.text, reply: _now.reply);
          _loadedAt = _touched;
          _drafts.offer(_route.roomId);
        }
        _syncDrafts();
      },
    );
    final void Function() stopPageListener = onPageExit(() {
      _typing.stop();
      saveDraft();
    });
    ref.onDispose(() {
      _typing.stop();
      lifecycle.dispose();
      _handoff?.cancel();
      _draft.removeListener(queueDraft);
      _controls.text.field.removeListener(_stopTypingOffField);
      unawaited(news?.cancel());
      _bars.open.remove(this);
      _leave();
      _syncDrafts();
      stopPageListener();
    });
    // Both look at the state, which is there once this returns.
    scheduleMicrotask(() {
      if (!ref.mounted) return;
      unawaited(_restoreMedia());
      unawaited(_preferDraft());
    });
    return _now = ComposerState(reply: reply);
  }

  void _set(ComposerState next) {
    _now = next;
    if (ref.mounted) state = next;
    if (_returned.isNotEmpty) scheduleMicrotask(_takeBack);
  }

  /// Shows [next], as a test's stand-in for the microphone or an upload.
  @visibleForTesting
  void show(ComposerState next) => _set(next);

  /// The red line above the message bar.
  void report(String? error) => _set(_now.copyWith(error: error));

  TextEditingController get _draft => _controls.text.draft;
  FocusNode get _field => _controls.text.field;
  ChatAdapter _chat(String room) => _registry.chatIn(room, _thread);

  /// Where [room]'s staged files are kept.
  String _staged(String room) =>
      _thread == null ? room : "$room thread $_thread";
  bool get _readOnly => _cannotSend(_route.roomId);

  /// Imported history, or an on-device bridge's room: that bridge's messages
  /// never pass through the server, so nothing can be sent from here (#146).
  bool _cannotSend(String room) =>
      _chat(room).readOnly || _onDevice.contains(room);
  void _tick() => ref.read(preferencesProvider.notifier).tick();

  bool _carries(String room, bool Function(RoomSummary) feature) =>
      ref.read(roomMapProvider(_session)).carries(room, feature);

  // Typing notices.

  void _stopTypingOffField() {
    if (!_field.hasFocus) _typing.stop();
  }

  /// Ghost Mode and the typing setting (device-wide or this room's) allow
  /// sending typing notices here.
  bool _typingAllowed(Control policy) =>
      !ref.read(ghostProvider(_session)).isRoomProtected(_route.roomId) &&
      policy.value(
        "typing",
        ref.read(typingPreferenceProvider),
        scope: roomScope(_route.roomId),
      );

  /// The user typed, rather than a draft loading.
  void typed(String value) {
    _touched++;
    if (_readOnly) return;
    if (_now.editing != null ||
        _now.recording ||
        _now.uploading ||
        value.trim().isEmpty ||
        !_typingAllowed(_policy.read())) {
      _typing.stop();
      return;
    }
    _typing.input(_registry.forRoom(_route.roomId), _route.roomId);
  }

  // Drafts.

  /// Counts what the user did, so a delayed draft read never overrides it.
  int _touched = 0;
  Timer? _draftTimer;

  // Rooms whose saved draft has yet to go to the account. It follows a pause
  // in typing rather than every save, and goes at once on leaving the chat.
  final _unsynced = <String>{};
  Timer? _syncTimer;
  final _draftTickets = <String, Object>{};

  /// The room's saved draft is still to be read. Nothing is saved over it
  /// until then: it can hold messages already sent off once, which are
  /// nowhere else (#447).
  bool _loadingDraft = false;

  /// Reading it failed for now. It is read again while there is something to
  /// save.
  bool _draftFailed = false;
  static const _unreadDraft = "Could not restore this draft.";

  /// Failed sends that came back while files were being sent. The bar is set
  /// anew when those are done, and gets this then.
  ChatDraft? _held;

  /// What belongs in the room's saved draft, whatever has the bar just now.
  ChatDraft get _words => _now.editing != null
      ? (text: _beforeEdit?.$1.text ?? "", reply: _beforeEdit?.$2)
      : _sending != null
      ? _held ?? (text: "", reply: null)
      : (text: _now.hasMedia ? "" : _draft.text, reply: _now.reply);

  // Probe existing route-scoped drafts only on first opening a combined
  // contact, on this device and then in the account, which may only hear of
  // them later. A user interaction always wins over a delayed storage read.
  Future<void> _preferDraft() async {
    final List<Endpoint> routes = ref.read(currentChatProvider).person.routes;
    if (_touched > 0 ||
        ref.read(shownRoomProvider) != null ||
        routes.length < 2 ||
        _now.reply != null ||
        _draft.text.isNotEmpty) {
      return;
    }
    @Dependencies([shownRoom])
    bool untouched() =>
        ref.mounted &&
        _touched == 0 &&
        ref.read(shownRoomProvider) == null &&
        !_field.hasFocus &&
        _now.editing == null &&
        _draft.text.isEmpty &&
        _now.reply == null &&
        !_now.hasMedia &&
        !_now.busy &&
        !_now.attaching &&
        !_now.panel;
    final List<Endpoint> candidates = [
      _route,
      ...routes.where((r) => r.roomId != _route.roomId),
    ];
    for (final (int i, Endpoint candidate) in [
      ...candidates,
      if (_thread == null) ...candidates,
    ].indexed) {
      if (!untouched()) return;
      final String room = candidate.roomId;
      final ChatAdapter adapter = _chat(room);
      if (_cannotSend(room)) continue;
      try {
        if (i >= candidates.length) {
          await adapter.newerDraft(_drafts, room);
          if (!untouched()) return;
        }
        final ChatDraft saved = await adapter.load(_drafts, room);
        if (!untouched()) return;
        if (saved.text.isEmpty &&
            saved.reply == null &&
            (!_persistMedia ||
                (await StagedDrafts.load(
                  adapter.draftOwner,
                  _staged(room),
                )).items.isEmpty)) {
          continue;
        }
        if (untouched() &&
            room != _route.roomId &&
            ref
                .read(currentChatProvider)
                .person
                .routes
                .any((r) => r.roomId == room)) {
          _activate(candidate);
        }
        return;
      } on Object {
        // Never replace an unreadable draft. A manual switch can retry it.
        return;
      }
    }
  }

  /// Has a draft that couldn't be read tried again while the bar has something
  /// to save, so that needn't wait for more typing.
  void _readAgain() {
    if ((_draftTimer?.isActive ?? false) ||
        !(_says(_words) || _now.hasMedia || _returned.isNotEmpty)) {
      return;
    }
    _draftTimer = Timer(const Duration(seconds: 2), saveDraft);
  }

  /// Saves the bar. When it is just [sent], failing to is nothing to tell or
  /// to try again: it is cleared next.
  void saveDraft({bool sent = false}) {
    _draftTimer?.cancel();
    if (_now.editing != null || _outdated) return;
    // The words wait for the files, which are saved until they are gone.
    if (_now.uploading) return unawaited(_storeMedia());
    final String room = _route.roomId;
    if (_cannotSend(room)) return;
    _saveWords(sent: sent);
    if (!_loadingDraft) {
      _unsynced.add(room);
      _syncTimer?.cancel();
      _syncTimer = Timer(const Duration(seconds: 2), _syncDrafts);
    }
    unawaited(_storeMedia());
  }

  static bool _says(ChatDraft draft) =>
      draft.text.trim().isNotEmpty || draft.reply != null;

  /// Failed sends that are back in the bar and yet to be saved with its
  /// draft. Their network keeps a copy of each until then (#447).
  List<String> _owed = [];

  /// Lets the network go of the [owed] texts the saved draft now holds.
  void _settle(String room, List<String> owed, List<String> held) {
    for (final text in held) {
      if (owed.remove(text)) _chat(room).handedBack(room, text);
    }
  }

  /// Saves [_words], or first reads the draft they would replace.
  void _saveWords({bool sent = false}) {
    final String room = _route.roomId;
    final ChatDraft words = _words;
    if (!_loadingDraft) {
      // Files have the bar's words with them, which [_storeMedia] saves.
      final bool apart =
          _now.hasMedia && _now.editing == null && _sending == null;
      _textSave = _saveText(
        room,
        words.text,
        words.reply,
        apart ? null : _owed,
        sent,
      );
    } else if (_draftFailed && _says(words)) {
      _draftFailed = false;
      final Object ticket = _draftTickets[room] = Object();
      unawaited(
        _finishRestore(
          room,
          Future.sync(() => _chat(room).load(_drafts, room)),
          ticket,
        ),
      );
    }
  }

  /// While another bar is open over this one on the same room: what this one
  /// held as that opened. Until it changes, the other has the newer draft.
  Object? _covered;
  bool get _outdated => _covered != null && _covered == _content;

  /// What is under an edit counts, not the words of the edit: those are no
  /// part of the draft.
  Object get _content => (
    _now.editing != null ? _beforeEdit?.$1.text : _draft.text,
    _now.editing != null ? _beforeEdit?.$2 : _now.reply,
    _now.picks,
    _now.voice,
    _now.uploading,
    _returned.length,
  );

  /// Makes this the room's newest bar, before it reads the draft.
  void _cover() {
    _covered = null;
    final String room = _route.roomId;
    _bars.open.remove(this);
    for (final Composer bar in _bars.open) {
      if (bar._route.roomId != room) continue;
      if (bar._draftTimer?.isActive ?? false) bar.saveDraft();
      // Words typed beside a draft still to be read aren't in that yet.
      if (bar._loadingDraft && _says(bar._words)) continue;
      bar._covered ??= bar._content;
    }
    _bars.open.add(this);
  }

  /// Saves the bar as its room is left. What is in it joins a draft that is
  /// still to be read, as it would have in the bar.
  void _leave() {
    _draftTimer?.cancel();
    if (_outdated) return _drafts.closed(_route.roomId, _showDraft);
    // Joining it below reads it again, so saving needn't.
    _draftFailed = _mediaFailed = false;
    saveDraft();
    final String room = _route.roomId;
    _drafts.closed(room, _showDraft);
    // What comes back from here on is added after these, however long they
    // take, or they would replace it.
    if (_textSave case final save?) unawaited(_bars.add(room, () => save));
    if (_filesSave case final save?) {
      unawaited(_bars.add(_filesOf(room), () => save));
    }
    _textSave = _filesSave = null;
    if (!_cannotSend(room)) {
      final ChatDraft words = _words;
      // Those being sent are still to be handed over, or handed back.
      final List<_Returned> files = _sending == null
          ? _holding
          : [..._returned];
      final List<_Returned> all = _holding;
      final List<String> owed = _loadingDraft ? _owed : [];
      final List<VoidCallback> copies = _loadingMedia ? _copies : [];
      final bool read = !_loadingDraft;
      final bool restored = !_loadingMedia || !_persistMedia;
      void keep() {
        if (!read && _says(words)) {
          unawaited(
            _bars.add(
              room,
              () => _join(
                room,
                (saved) => _lines([saved, words.text]),
                words.reply,
                owed,
              ),
            ),
          );
        }
        if (!restored) _keep(room, all, copies);
      }

      if (_bars.at(room, but: this) == null) {
        keep();
      } else {
        // Providers can't change while a chat closes.
        scheduleMicrotask(() {
          final Composer? bar = _bars.at(room, but: this);
          if (bar == null) return keep();
          bar
            .._owed.addAll(owed)
            .._copies.addAll(copies)
            .._takeOver(words, files, whole: read && restored);
        });
      }
    }
    // They are saved, or handed on above.
    _returned.clear();
  }

  static String _lines(List<String> texts) =>
      texts.where((text) => text.trim().isNotEmpty).join("\n");

  /// Whether [text] is in the field, or waits under an edit, on lines of its
  /// own.
  bool _has(String text) {
    final String held = _now.editing != null
        ? _beforeEdit?.$1.text ?? ""
        : _draft.text;
    return text.isEmpty || "\n$held\n".contains("\n$text\n");
  }

  /// Takes the [words] and [files] of a newer bar on this room as it closes.
  /// They replace what this one holds if they are the [whole] draft and this
  /// one wasn't used since, or else are added.
  void _takeOver(
    ChatDraft words,
    List<_Returned> files, {
    required bool whole,
  }) {
    final bool older = whole && _outdated && !_now.busy;
    final bool replace = older && _now.editing == null;
    _covered = null;
    if (!replace) {
      if (older) {
        // They wait under the edit in place of the older ones, which may have
        // been sent since.
        _loadingDraft = _draftFailed = false;
        _draftTickets[_route.roomId] = Object();
        _beforeEdit = (
          TextEditingValue(
            text: words.text,
            selection: TextSelection.collapsed(offset: words.text.length),
          ),
          words.reply,
        );
      } else if (!_has(words.text)) {
        _takeText(words.text, words.reply);
      }
      // The other bar may have sent some of the files both had.
      if (_sending == null) _onlyOurs();
      _returned.addAll(_missing(files));
      _takeBack();
      if (_returned.isNotEmpty) unawaited(_storeMedia());
      return saveDraft();
    }
    // This has all there is, so nothing is left to read.
    _loadingDraft = _draftFailed = false;
    _draftTickets[_route.roomId] = Object();
    _generation++;
    _loadingMedia = _mediaFailed = false;
    _storedMedia = true;
    _returned.clear();
    _set(_now.copyWith(voice: null, picks: const .empty(), reply: words.reply));
    final List<_Returned> left = _missing(files);
    _bars.voices.addAll(_voices(left));
    if (left case [(:final pick, :final voice?, failed: _)]) {
      stage([]);
      _stageVoice(voice, pick);
    } else {
      stage([for (final file in left) file.pick]);
      if (left.isEmpty) _draft.text = words.text;
    }
    _loaded = words;
    _loadedAt = _touched;
    saveDraft();
  }

  void _syncDrafts() {
    _syncTimer?.cancel();
    final List<String> rooms = _unsynced.toList();
    _unsynced.clear();
    for (final room in rooms) {
      // A draft that can't sync now stays on this device and is retried, here
      // or by [draftSyncProvider].
      unawaited(
        _chat(room)
            .syncDraft(_drafts, room)
            .catchError((Object _) => _unsynced.add(room)),
      );
    }
  }

  void queueDraft() {
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 300), saveDraft);
  }

  /// The last saves of the room's words and files, for as long as it takes.
  Future<void>? _textSave;
  Future<void>? _filesSave;

  /// Saves [text] as the room's draft, with what it is [owed] in it.
  Future<void> _saveText(
    String room,
    String text,
    Event? reply, [
    List<String>? owed,
    bool sent = false,
  ]) async {
    final held = <String>[...?owed];
    final Object turn = _bars.saves[room] = Object();
    Future<void> save() async {
      if (_drafts.ended || !identical(_bars.saves[room], turn)) return;
      await _chat(room).save(_drafts, room, (text: text, reply: reply));
      if (owed != null) _settle(room, owed, held);
    }

    try {
      await save();
    } on Object {
      if (sent) return;
      if (ref.mounted && _route.roomId == room) {
        report("Could not save this draft.");
      } else if (_bars.at(room) case final bar?) {
        // Opened before this failed, so it read the draft from before.
        if (!bar._has(text)) bar._takeText(text, reply);
      } else {
        // The bar is gone, so nothing else will try again.
        await _bars.untilDone(save);
      }
    }
  }

  Future<void> _finishRestore(
    String room,
    Future<ChatDraft> loading,
    Object ticket,
  ) async {
    bool here() =>
        ref.mounted && _route.roomId == room && _draftTickets[room] == ticket;
    ChatDraft saved = (text: "", reply: null);
    try {
      saved = await loading;
      if (here() && _now.error == _unreadDraft) report(null);
    } on DamagedDraft {
      // It never can be, so what is saved next goes in its place.
      if (here()) report(_unreadDraft);
    } on Object {
      if (!here()) return;
      _draftFailed = true;
      report(_unreadDraft);
      return _readAgain();
    }
    if (!here()) return;
    _loadingDraft = false;
    final bool under = _outdated;
    if (_draft.text.isEmpty && _now.editing == null && !_now.hasMedia) {
      _draft.text = saved.text;
      _loaded = saved;
      _loadedAt = _touched;
      _set(_now.copyWith(reply: _now.reply ?? saved.reply));
      if (under) _covered = _content;
      unawaited(
        _chat(room).newerDraft(_drafts, room).catchError((Object _) {}),
      );
    } else if (saved.text.trim().isNotEmpty) {
      // Older than what was typed or picked meanwhile, so it goes above.
      _takeText(saved.text, saved.reply);
    } else if (_now.editing != null || _sending != null) {
      _saveWords();
    } else {
      saveDraft();
    }
  }

  /// Puts this room's saved draft in the field and returns its reply. What
  /// takes longer to read follows.
  Event? _loadDraft() {
    _cover();
    final String room = _route.roomId;
    _loadingDraft = _draftFailed = false;
    // What the last bar still owed stays with its network.
    _owed = [];
    _copies = [];
    // Those are for the chat, which a thread is opened over.
    final Event? pending = _thread != null
        ? null
        : ref.read(pendingRepliesProvider).remove(room);
    final ChatAdapter adapter = _chat(room);
    if (_cannotSend(room)) {
      _draft.clear();
      return pending;
    }
    _drafts.opened(room, _showDraft);
    final FutureOr<ChatDraft> saved =
        _bars.adding(room)?.then((_) => adapter.load(_drafts, room)) ??
        adapter.load(_drafts, room);
    final Object ticket = _draftTickets[room] = Object();
    if (saved is Future<ChatDraft>) {
      _draft.clear();
      _loadingDraft = true;
      unawaited(_finishRestore(room, saved, ticket));
      return pending;
    }
    _draft.text = saved.text;
    _loaded = saved;
    _loadedAt = _touched;
    unawaited(adapter.newerDraft(_drafts, room).catchError((Object _) {}));
    return pending ?? saved.reply;
  }

  /// The draft last put in the bar, and [_touched] as it was then.
  ChatDraft _loaded = (text: "", reply: null);
  int _loadedAt = 0;

  /// Swaps in a [newer] draft from beyond this device, unless the bar was used
  /// since it was opened.
  bool _showDraft(ChatDraft newer) {
    if (!ref.mounted ||
        _loadingDraft ||
        _touched != _loadedAt ||
        _draft.text != _loaded.text ||
        _now.reply?.eventId != _loaded.reply?.eventId ||
        _now.editing != null ||
        _now.busy ||
        _now.hasMedia) {
      return false;
    }
    _loaded = newer;
    _draft.value = TextEditingValue(
      text: newer.text,
      selection: TextSelection.collapsed(offset: newer.text.length),
    );
    _set(_now.copyWith(reply: newer.reply));
    return true;
  }

  // Staged attachments.

  /// The ID of the recording staged, if there is one.
  String _voiceId = "";
  bool _storedMedia = false;

  /// The same as [_loadingDraft], for the files.
  bool _loadingMedia = false;
  bool _mediaFailed = false;
  static const _unreadMedia = "Could not restore attachments.";
  static const _unsavedMedia =
      "Could not save this draft. Keep the chat open. The limit is 32 MB.";
  int _generation = 0;
  String get _draftOwner => _chat(_route.roomId).draftOwner;

  /// What is staged, each with its caption: the field holds the first's.
  List<DraftPick> staged() => [
    if (_now.voice case final v?)
      (id: _voiceId, file: v.file, caption: _draft.text),
    if (_now.picks.firstOrNull case final first?)
      _captioned(first, _draft.text),
    ..._now.picks.skip(1),
  ];

  static DraftPick _captioned(DraftPick pick, String caption) =>
      (id: pick.id, file: pick.file, caption: caption);

  /// The recording that [pick] is, if it is one.
  VoiceDraft? _voiceOf(DraftPick pick) {
    if (_now.voice case final voice? when pick.id == _voiceId) return voice;
    final DraftVoice? kept = _bars.voices[pick.id];
    return kept == null
        ? null
        : VoiceDraft(file: pick.file, durationMs: kept.ms, bars: kept.bars);
  }

  static Map<String, DraftVoice> _voices(List<_Returned> files) => {
    for (final file in files)
      if (file.voice case VoiceDraft(:final durationMs, :final bars))
        file.pick.id: (ms: durationMs, bars: bars),
  };

  void _stageVoice(VoiceDraft voice, DraftPick pick) {
    _voiceId = pick.id;
    _set(_now.copyWith(voice: voice));
    _draft.text = pick.caption;
  }

  /// Those of [files] this bar neither has nor may stage.
  List<_Returned> _missing(List<_Returned> files) {
    final Set<String> held = {for (final file in _holding) file.pick.id};
    return [
      for (final file in files)
        if (!_bars.away.contains(file.pick.id) && held.add(file.pick.id)) file,
    ];
  }

  /// Lets go of staged files another bar of the room sent or removed.
  void _onlyOurs() {
    final List<DraftPick> all = staged();
    final List<DraftPick> ours = [
      for (final pick in all)
        if (!_bars.away.contains(pick.id)) pick,
    ];
    if (ours.length == all.length) return;
    // The caption goes with its file, but for what was typed since.
    final String text = _draft.text;
    final bool typed =
        ours.firstOrNull?.id != all.first.id &&
        text != _now.picks.firstOrNull?.caption;
    _set(_now.copyWith(voice: null));
    stage(ours);
    if (typed) _draft.text = _lines([text, _draft.text]);
  }

  /// Where [_bars] keeps what is being added to a room's files.
  static String _filesOf(String room) => "files $room";

  /// Stages what the room's draft holds, but for what a bar closed since is
  /// still sending.
  Future<void> _restoreMedia() async {
    _loadingMedia = _mediaFailed = false;
    if (!_persistMedia || _readOnly) return;
    final int version = ++_generation;
    final String room = _route.roomId;
    final String text = _draft.text;
    _loadingMedia = true;
    try {
      StagedMedia saved = (items: const [], voices: const {});
      try {
        if (_bars.adding(_filesOf(room)) case final adding?) await adding;
        saved = await StagedDrafts.load(_draftOwner, _staged(room));
        if (ref.mounted &&
            version == _generation &&
            _now.error == _unreadMedia) {
          report(null);
        }
      } on DamagedDraft {
        // They never can be, so what is saved next goes in their place.
        if (ref.mounted && version == _generation) report(_unreadMedia);
      }
      if (!ref.mounted || version != _generation) return;
      _loadingMedia = false;
      final bool under = _outdated;
      if (saved.items.isNotEmpty) _storedMedia = true;
      _bars.voices.addAll(saved.voices);
      final List<_Returned> files = _missing([
        for (final item in saved.items)
          (pick: item, voice: _voiceOf(item), failed: false),
        // What couldn't be saved from the bar under this one.
        for (final bar in _bars.open)
          if (!identical(bar, this) && bar._route.roomId == room)
            ...bar._holding,
      ]);
      _bars.voices.addAll(_voices(files));
      if (_holding.isNotEmpty ||
          _now.editing != null ||
          _now.recording ||
          _now.capturing ||
          _draft.text != text) {
        // The bar was used meanwhile, so they join what it holds.
        _returned.insertAll(0, files);
        _takeBack();
      } else if (files case [(:final pick, :final voice?, failed: _)]) {
        _stageVoice(voice, pick);
      } else if (files.isNotEmpty) {
        stage([for (final file in files) file.pick]);
      }
      if (under) _covered = _content;
      // What was picked meanwhile is still to be saved, and what was sent is
      // still to be taken out.
      if (!setEquals(
        {for (final file in _inRoom(room)) file.pick.id},
        {for (final item in saved.items) item.id},
      )) {
        unawaited(_storeMedia());
      }
    } on Object {
      if (ref.mounted && version == _generation) {
        _mediaFailed = true;
        report(_unreadMedia);
        _readAgain();
      }
    }
  }

  /// The files being sent that are still to be handed over.
  List<DraftPick>? _sending;

  /// The network's own copies of the files that came back, let go of once
  /// those are saved with the draft (#447).
  List<VoidCallback> _copies = [];

  /// Every file this bar has: staged or still to go out, then those waiting
  /// for it.
  List<_Returned> get _holding => [
    for (final pick in _sending ?? staged())
      (pick: pick, voice: _voiceOf(pick), failed: false),
    ..._returned,
  ];

  /// Every file of [room]'s draft: those on their way, then what each bar on it
  /// has, the newest's first.
  List<_Returned> _inRoom(String room) {
    final seen = <String>{};
    return [
      for (final bar in _bars.sending)
        if (bar._route.roomId == room)
          for (final pick in bar._sending!)
            if (seen.add(pick.id))
              (pick: pick, voice: bar._voiceOf(pick), failed: false),
      for (final bar in {
        if (!_bars.open.contains(this)) this,
        ..._bars.open.reversed,
      })
        if (bar._route.roomId == room)
          for (final file in bar._holding)
            if (!_bars.away.contains(file.pick.id) && seen.add(file.pick.id))
              file,
    ];
  }

  /// Saves the room's files.
  Future<void> _storeMedia() async {
    final String room = _route.roomId;
    final List<_Returned> files = _inRoom(room);
    if (!_persistMedia || (!_storedMedia && files.isEmpty)) return;
    if (_loadingMedia) {
      if (_mediaFailed && files.isNotEmpty) await _restoreMedia();
      return;
    }
    final int version = ++_generation;
    _storedMedia = files.isNotEmpty;
    final List<String> owed = _owed;
    final held = <String>[if (_now.hasMedia && _sending == null) ...owed];
    final List<VoidCallback> copies = _copies;
    final given = <VoidCallback>[...copies];
    final Object turn = _bars.saves[_filesOf(room)] = Object();
    final String owner = _draftOwner;
    final List<DraftPick> picks = [for (final file in files) file.pick];
    final Map<String, DraftVoice> voices = _voices(files);
    Future<void> save() async {
      if (_drafts.ended || !identical(_bars.saves[_filesOf(room)], turn)) {
        return;
      }
      await StagedDrafts.save(owner, _staged(room), picks, voices);
      if (ref.mounted && _now.error == _unsavedMedia) report(null);
      _settle(room, owed, held);
      for (final copy in given) {
        if (copies.remove(copy)) copy();
      }
    }

    Future<void> attempt() async {
      try {
        await save();
      } on Object catch (e) {
        if (!ref.mounted || _route.roomId != room) {
          // The bar is gone, so nothing else will try again.
          await _bars.untilDone(save);
        } else if (version == _generation) {
          _storedMedia = true;
          report(_unsavedMedia);
          if (e is! StateError && !(_draftTimer?.isActive ?? false)) {
            // A bar opened over this one saves for both.
            _draftTimer = Timer(const Duration(seconds: 2), () {
              final Composer? bar = _bars.at(room);
              if (bar == null || identical(bar, this)) return saveDraft();
              unawaited(bar._storeMedia());
            });
          }
        }
      }
    }

    await (_filesSave = attempt());
  }

  /// Takes a file that was sent out of the [room]'s saved draft, whichever bar
  /// saved the rest.
  void _drop(String room, DraftPick sent) {
    if (!_persistMedia) return;
    final String owner = _chat(room).draftOwner;
    unawaited(
      _bars.add(_filesOf(room), () async {
        // It can have come back while this waited.
        if (_drafts.ended || !_bars.away.contains(sent.id)) return;
        await StagedDrafts.remove(owner, _staged(room), sent.id);
      }),
    );
  }

  /// Stages exactly [items], the first's caption in the field.
  void stage(List<DraftPick> items) {
    _set(_now.copyWith(picks: items.toIList()));
    _draft.text = items.firstOrNull?.caption ?? "";
  }

  /// Stages what is left of the staged files after a review.
  void review(List<DraftPick> items) {
    final Set<String> left = {for (final item in items) item.id};
    _bars.away.addAll(
      staged().map((item) => item.id).where((id) => !left.contains(id)),
    );
    stage(items);
  }

  bool get _canPick =>
      !_readOnly &&
      !_now.uploading &&
      !_now.recording &&
      _now.voice == null &&
      _now.editing == null;

  void togglePick(XFile x) {
    if (!_canPick) return;
    final List<XFile> files = _now.files;
    final int i = files.contains(x)
        ? files.indexOf(x)
        // A pasted file can have no path.
        : files.indexWhere((p) => p.path.isNotEmpty && p.path == x.path);
    if (i >= 0) return removePick(_now.picks[i]);
    _pick([x]);
    saveDraft();
  }

  void removePick(DraftPick pick) {
    if (!_canPick) return;
    final int i = _now.picks.indexWhere((other) => other.id == pick.id);
    if (i < 0) return;
    final String typed = _draft.text;
    _bars.away.add(pick.id);
    stage(staged()..removeAt(i));
    // What was typed captions the next photo, unless it has its own.
    if (i == 0 && _draft.text.isEmpty) _draft.text = typed;
    if (_now.picks.isEmpty) _set(_now.copyWith(retry: false));
    saveDraft();
  }

  void _pick(List<XFile> files) =>
      _set(_now.copyWith(picks: _now.picks.addAll(files.map(newPick))));

  void addPhotos(List<XFile> files) {
    if (!_canPick) return;
    _set(_now.copyWith(library: _now.library.insertAll(0, files)));
    _pick(files);
    saveDraft();
  }

  Future<void> browse() async {
    if (_readOnly) return;
    try {
      final List<XFile> files = await ImagePicker().pickMultipleMedia();
      if (ref.mounted && files.isNotEmpty) addPhotos(files);
    } on Object {
      if (ref.mounted) report("Could not open these photos.");
    }
  }

  Future<void> takePhoto() async {
    if (_readOnly) return;
    try {
      final XFile? f = await ImagePicker().pickImage(
        source: ImageSource.camera,
      );
      if (ref.mounted && f != null) addPhotos([f]);
    } on Object {
      if (ref.mounted) report("Could not open the camera.");
    }
  }

  Future<void> pickFiles() async {
    if (_readOnly) return;
    try {
      final List<XFile> picked = await openFiles();
      if (ref.mounted && picked.isNotEmpty && _canPick) {
        _set(_now.copyWith(attaching: false));
        _pick(picked);
        saveDraft();
      }
    } on Object {
      if (ref.mounted) report("Could not open this file.");
    }
  }

  void insert(String value) {
    if (!_readOnly) _controls.text.insert(value);
  }

  /// Location from the attach panel: the browser or Android asks for
  /// permission on this tap, then [confirm] shows exactly what Loom will
  /// send and where: it goes to that chat even if another is picked
  /// meanwhile.
  Future<void> shareLocation(
    Future<bool> Function(GeoPoint point, Endpoint route) confirm,
  ) async {
    final Endpoint route = _route;
    if (_readOnly || !_carries(route.roomId, (r) => r.locations)) return;
    if (_now.capturing) return;
    _set(_now.copyWith(capturing: true, error: null));
    try {
      final GeoPoint point = await currentLocation();
      if (!ref.mounted) return;
      if (!await confirm(point, route) || !ref.mounted) return;
      final String? issue = await _chat(route.roomId)
          .location(route.roomId, "Location: ${coords(point)}", geoUri(point));
      if (!ref.mounted) return;
      _set(_now.copyWith(error: issue ?? _now.error, attaching: false));
    } on LocationUnavailable catch (e) {
      if (ref.mounted) report(e.reason);
    } on Object {
      if (ref.mounted) report("Could not get your location.");
    } finally {
      if (ref.mounted) _set(_now.copyWith(capturing: false));
    }
  }

  /// Starts [poll] in [room], the chat its form was opened for (#237). False
  /// when it was not taken, which the form says.
  Future<bool> sendPoll(String room, PollDraft poll) async {
    final ChatAdapter chat = _chat(room);
    if (!chat.canPoll(ref.read(roomMapProvider(_session)).value?[room])) {
      return false;
    }
    try {
      await chat.poll(room, poll);
    } on Object {
      return false;
    }
    if (ref.mounted) _set(_now.copyWith(error: null, attaching: false));
    return true;
  }

  /// Starts the microphone, stops it into a draft, or drops both.
  Future<void> record({bool discard = false}) async {
    if (_readOnly) return;
    if (_now.capturing ||
        _now.uploading ||
        _now.editing != null ||
        _now.picks.isNotEmpty) {
      return;
    }
    _typing.stop();
    _set(_now.copyWith(capturing: true, error: null, attaching: false));
    try {
      if (discard) {
        if (_now.recording) await _controls.recorder.cancel();
        if (!ref.mounted) return;
        if (_now.voice != null) _bars.away.add(_voiceId);
        _set(_now.copyWith(voice: null, recording: false));
        _draft.clear();
      } else if (_now.recording) {
        final VoiceDraft voice = await _controls.recorder.stop();
        if (!ref.mounted) return;
        _voiceId = newPick(voice.file).id;
        _set(_now.copyWith(voice: voice, recording: false));
      } else if (await _controls.recorder.start()) {
        _set(_now.copyWith(recording: true));
      } else {
        report("Microphone permission is needed to record.");
      }
      if (ref.mounted) saveDraft();
    } on Object {
      _set(
        _now.copyWith(
          recording: false,
          error: "Could not capture this attachment.",
        ),
      );
    } finally {
      _set(_now.copyWith(capturing: false));
    }
  }

  // The panels in the keyboard's place.

  Timer? _handoff;

  /// The add button opens the attach panel; with the panel open it is the
  /// keyboard button that closes it (stock2b, 5). A computer shows the
  /// panel as a popover over the add button.
  void attach() {
    if (_readOnly) return;
    _tick();
    if (_now.attaching) {
      _toKeyboard();
      _field.requestFocus();
    } else {
      _handoff?.cancel();
      _field.unfocus();
      _set(
        _now.copyWith(
          attaching: true,
          panel: false,
          error: null,
          handoff: false,
        ),
      );
    }
  }

  void closePanels() => _set(_now.copyWith(panel: false, attaching: false));

  /// The field was tapped: an open panel gives way to the keyboard.
  void tapped() {
    if (_now.panel || _now.attaching) _toKeyboard();
  }

  /// Closes the panel but keeps its space until the keyboard takes it. A
  /// second tap then still hits the toggle before Android delivers its first
  /// IME inset. The space goes even without a soft keyboard.
  void _toKeyboard() {
    _handoff?.cancel();
    _handoff = Timer(
      kDoubleTapTimeout,
      () => _set(_now.copyWith(handoff: false)),
    );
    _set(_now.copyWith(panel: false, attaching: false, handoff: true));
  }

  /// The attach popover closed: typing goes on in the field.
  void closeAttach() {
    if (!_now.attaching) return;
    _set(_now.copyWith(attaching: false));
    _field.requestFocus();
  }

  /// The emoji button, and Esc in the picker.
  void toggleEmoji({required bool popover}) {
    _tick();
    if (_controls.emojiMenu.isOpen) {
      _controls.emojiMenu.close();
      _field.requestFocus();
    } else if (_now.panel) {
      _toKeyboard();
      _field.requestFocus();
    } else {
      openEmoji(null, popover: popover);
    }
  }

  /// Opens the emoji picker: typing when [e] is null, else reacting to [e].
  /// On a computer the picker is a [popover], beside [at] when given.
  void openEmoji(Event? e, {required bool popover, Rect? at}) {
    _field.unfocus();
    _handoff?.cancel();
    _set(
      _now.copyWith(
        panel: !popover,
        attaching: false,
        handoff: false,
        reactTo: e,
      ),
    );
    if (popover) _controls.openEmojiMenu(at);
    _controls.focusEmoji();
  }

  /// Types [emoji], or returns the message it reacts to.
  Event? pickEmoji(String emoji) {
    final Event? target = _now.reactTo;
    if (_controls.emojiMenu.isOpen) {
      _controls.emojiMenu.close();
      if (target == null) _field.requestFocus();
    }
    if (target == null) {
      insert(emoji);
    } else {
      _set(_now.copyWith(panel: false, reactTo: null));
    }
    return target;
  }

  // The network, reply and edit.

  /// Follows the chat's routes, or the [room] it was opened on again with.
  void _follow(String? room) {
    final List<Endpoint> routes = ref.read(currentChatProvider).person.routes;
    Endpoint? at(String? id) => routes.where((r) => r.roomId == id).firstOrNull;
    final Endpoint? next = at(room) ?? at(_route.roomId);
    if (next?.roomId == _route.roomId) return;
    if (routes.isEmpty || _now.busy) return;
    if (_now.editing != null) cancelEdit();
    _typing.stop();
    _activate(next ?? routes.first);
  }

  void pickRoute(Endpoint r) {
    _touched++;
    if (r == _route || _now.editing != null || _now.busy) return;
    _typing.stop();
    _tick();
    _activate(r);
    _controls.go(r);
  }

  void _activate(Endpoint next) {
    _touched++;
    _leave();
    _generation++;
    ref.read(pickedRouteProvider.notifier).pick(next);
    _route = next;
    _storedMedia = false;
    _set(_now.copyWith(error: null, voice: null));
    stage([]);
    _set(_now.copyWith(reply: _loadDraft()));
    unawaited(_restoreMedia());
  }

  void startReply(Event e) {
    if (!_carries(e.roomId, (r) => r.replies)) return;
    if (!_chat(e.roomId).canReply(e)) {
      return report("This message can no longer receive replies.");
    }
    if (_now.hasMedia || _now.busy) return;
    final here = _route.roomId == e.roomId;
    if (!here) _typing.stop();
    if (_now.editing != null) cancelEdit();
    if (!here) {
      ref.read(pendingRepliesProvider)[e.roomId] = e;
      return pickRoute(
        ref
            .read(currentChatProvider)
            .person
            .routes
            .firstWhere((r) => r.roomId == e.roomId),
      );
    }
    _setReply(e);
    _field.requestFocus();
  }

  void cancelReply() => _setReply(null);

  void _setReply(Event? target) {
    _set(_now.copyWith(reply: target));
    queueDraft();
  }

  (TextEditingValue, Event?)? _beforeEdit;

  /// The edit open in the bar, to tell it from one opened later, and the last
  /// time one was submitted (#447).
  Object? _edit;
  Object? _submitted;

  /// What the message being edited says, with the edits submitted so far.
  String? _editedTo;

  /// The words of [e] an edit changes: of a file, its caption. The body of a
  /// file with no caption is its name.
  String _said(Event e) => e.media == null ? e.body : e.media!.caption ?? "";

  void edit(Event e) {
    if (_now.hasMedia || _now.busy || _cannotSend(e.roomId)) return;
    if (_route.roomId != e.roomId) {
      final Endpoint? next = ref
          .read(currentChatProvider)
          .person
          .routes
          .where((r) => r.roomId == e.roomId)
          .firstOrNull;
      if (next == null) return;
      if (_now.editing != null) cancelEdit();
      pickRoute(next);
    }
    _typing.stop();
    if (_now.editing == null) {
      saveDraft();
      _beforeEdit = (_draft.value, _now.reply);
    }
    _edit = Object();
    _editedTo = null;
    _set(
      _now.copyWith(
        editing: e,
        savingEdit: null,
        panel: false,
        attaching: false,
        picks: const IListConst([]),
      ),
    );
    _setReply(null);
    final String words = _said(e);
    _draft.value = TextEditingValue(
      text: words,
      selection: TextSelection.collapsed(offset: words.length),
    );
    _field.requestFocus();
  }

  void cancelEdit() {
    _edit = _editedTo = null;
    _set(_now.copyWith(editing: null, savingEdit: null));
    _draft.value = _beforeEdit?.$1 ?? TextEditingValue.empty;
    _setReply(_beforeEdit?.$2);
    _beforeEdit = null;
  }

  // Sending.

  /// Submits the edit of [e]. The words can be changed and submitted again
  /// while it waits, and go out after it. An answer closes only the edit it is
  /// about, and only the last one submitted speaks for it.
  Future<void> _saveEdit(Event e, String raw, String text) async {
    final Object? edit = _edit;
    final Object turn = _submitted = Object();
    _set(_now.copyWith(savingEdit: raw));
    var saved = false;
    try {
      saved = await _chat(e.roomId).edit(ref, e, raw, text);
    } finally {
      if (ref.mounted &&
          identical(_edit, edit) &&
          identical(_submitted, turn)) {
        _set(_now.copyWith(savingEdit: null));
      }
    }
    if (!ref.mounted) return;
    if (!identical(_edit, edit)) {
      // Another edit's bar is no place to report on this one.
      if (!saved && _now.editing == null) report("Edit not confirmed.");
    } else if (!identical(_submitted, turn)) {
      if (saved) _editedTo = raw;
    } else if (!saved) {
      report("Edit not confirmed.");
    } else if (_draft.text.trim() == raw) {
      cancelEdit();
    } else {
      // The words were changed again meanwhile, and are still to be sent.
      _editedTo = raw;
    }
  }

  Future<void> send() async {
    if (_readOnly || _now.busy) return;
    final String raw = _draft.text.trim();
    if (raw.isEmpty) return;
    // Already on its way, as the bar shows.
    if (raw == _now.savingEdit) return;
    _tick();
    report(null);
    final Endpoint target = _route;
    final Event? quoted = _now.reply;
    final String text = _controls.text.draft.toMarkdown(raw);
    if (_now.editing case final e?) {
      if (_now.savingEdit == null && raw == (_editedTo ?? _said(e))) {
        return cancelEdit();
      }
      return await _saveEdit(e, raw, text);
    }
    if (quoted != null && quoted.roomId != target.roomId) {
      return report("Choose the original network to reply.");
    }
    final ChatAdapter chat = _chat(target.roomId);
    // Nothing waits for this: it only has its place before the copy.
    if (chat.keepsUnsent) saveDraft(sent: true);
    // The field stays editable during a send (#120): clear it now, so text
    // typed meanwhile starts the next message, and put it back on failure.
    _setReply(null);
    _typing.stop();
    _draft.clear();
    // The next message is still to be begun, here or on another device.
    _loaded = (text: "", reply: null);
    _loadedAt = _touched;
    final Future<String?> answer = chat.send(
      ref,
      target.roomId,
      raw,
      text,
      quoted,
    );
    // Only now, as a network that keeps a copy of what waits to go out has
    // taken it over (#447).
    saveDraft();
    // Where the message shows before the network answers, follow it down
    // now, on the frame its row comes in, not when the answer lands (#447).
    if (chat.showsBeforeConfirmed) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _followSent(target));
    }
    final String? issue = await answer;
    if (issue != null) {
      _putBack(target.roomId, raw, quoted);
      _bars.at(target.roomId)?.report(issue);
    } else if (!chat.showsBeforeConfirmed) {
      _followSent(target);
    }
  }

  /// Brings the newest message into view after a send to [target].
  void _followSent(Endpoint target) {
    if (ref.mounted && _route == target) {
      _controls.toBottom(const Duration(milliseconds: 150));
    }
  }

  /// A failed send's [text] joined to what its message bar already [holds],
  /// each on a line of its own, so neither is lost. Sends fail in the order
  /// they were made, so it goes under the ones handed back before it and
  /// above anything typed since, which is newer. Returns the joined text
  /// and where in [holds] the new lines went in.
  (String, int) _rejoin(String room, String text, String holds) {
    if (holds.trim().isEmpty) {
      return (_bars.handedBack[room] = text, 0);
    }
    final String? before = _bars.handedBack[room];
    if (before != null && (holds == before || holds.startsWith("$before\n"))) {
      _bars.handedBack[room] = "$before\n$text";
      return ("$before\n$text${holds.substring(before.length)}", before.length);
    }
    _bars.handedBack[room] = text;
    return ("$text\n$holds", 0);
  }

  /// Restores a failed send to [room]: to the message bar open on it, which
  /// may be a later one than it was sent from, or else to its saved draft.
  void _putBack(String room, String text, Event? reply) {
    if (_bars.at(room) case final bar?) {
      bar._takeText(text, reply);
    } else {
      unawaited(
        _bars.add(
          room,
          () => _join(room, (saved) => _rejoin(room, text, saved).$1, reply, [
            text,
          ]),
        ),
      );
    }
  }

  /// Joins an unsent [text] to this bar. Several sends can be on their way at
  /// once and fail one after another, or fail under a message being typed
  /// (#447): each comes back on a line of its own, never dropped.
  void _takeText(String text, Event? reply) {
    final String room = _route.roomId;
    _owed.add(text);
    if (_sending != null) {
      final String joined = _rejoin(room, text, _held?.text ?? "").$1;
      _held = (text: joined, reply: _held?.reply ?? reply);
      // The network lets go of its own copy after this.
      _saveWords();
    } else if (_now.editing != null) {
      // The bar holds the message being edited, so the text joins the draft
      // that comes back after the edit.
      final (TextEditingValue was, Event? quoted) =
          _beforeEdit ?? (TextEditingValue.empty, null);
      final String joined = _rejoin(room, text, was.text).$1;
      _beforeEdit = (
        TextEditingValue(
          text: joined,
          selection: TextSelection.collapsed(offset: joined.length),
        ),
        quoted ?? reply,
      );
      _saveWords();
    } else {
      final TextEditingValue was = _draft.value;
      final (String joined, int at) = _rejoin(room, text, was.text);
      // Text typed since keeps its caret: it moved down by what came back.
      final int moved = joined.length - was.text.length;
      int shift(int offset) => offset >= at ? offset + moved : offset;
      _draft.value = TextEditingValue(
        text: joined,
        selection: was.selection.isValid && was.text.isNotEmpty
            ? TextSelection(
                baseOffset: shift(was.selection.baseOffset),
                extentOffset: shift(was.selection.extentOffset),
              )
            : TextSelection.collapsed(offset: joined.length),
      );
      _setReply(_now.reply ?? reply);
      saveDraft();
    }
  }

  /// Saves the room's draft again with [words] made of it, and what it is
  /// [owed] in it.
  Future<void> _join(
    String room,
    String Function(String saved) words,
    Event? reply,
    List<String> owed,
  ) async {
    if (_drafts.ended) return;
    ChatDraft saved = (text: "", reply: null);
    try {
      saved = await _chat(room).load(_drafts, room);
    } on DamagedDraft {
      // This goes in its place.
    }
    await _chat(room).save(_drafts, room, (
      text: words(saved.text),
      reply: saved.reply ?? reply,
    ));
    _settle(room, owed, [...owed]);
  }

  /// Files that came while the bar had no room for them. They are saved with
  /// the ones staged there.
  final _returned = <_Returned>[];

  /// Waits for the network's answer about a file already shown in the chat,
  /// and hands the file back if it wasn't sent.
  Future<void> _confirmFile(
    Endpoint target,
    Future<String?> answer,
    _Returned file,
    VoidCallback copy,
  ) async {
    String? issue;
    try {
      issue = await answer;
    } on Object {
      issue = "Attachment not sent.";
    }
    if (issue != null) _handBack(target, [file], issue, [copy]);
  }

  /// Gives [files] to the message bar open on [target], which may be a later
  /// one than they were sent from, or else to its saved draft. Once they are
  /// saved there, the network's [copies] can go.
  void _handBack(
    Endpoint target,
    List<_Returned> files,
    String issue, [
    List<VoidCallback> copies = const [],
  ]) {
    _bars.away.removeAll(files.map((file) => file.pick.id));
    final Composer? bar = _bars.at(target.roomId);
    if (bar == null) return _keep(target.roomId, files, copies);
    bar
      .._returned.addAll(bar._missing(files))
      .._copies.addAll(copies)
      ..report(issue)
      .._takeBack();
    // A file that has to wait for the bar is saved now, and the copies go once
    // one it had already is.
    if (bar._returned.isNotEmpty || copies.isNotEmpty) {
      unawaited(bar._storeMedia());
    }
  }

  /// Stages what came back, after what is staged since. A recording, a voice
  /// note or an edit has the bar to itself, so the files wait for it.
  void _takeBack() {
    if (_returned.isEmpty ||
        !ref.mounted ||
        _now.busy ||
        _now.voice != null ||
        _now.editing != null) {
      return;
    }
    final List<_Returned> files = [..._returned];
    _returned.clear();
    _bars.voices.addAll(_voices(files));
    if (_now.picks.isEmpty) {
      // The field holds the first one's caption.
      final String joined = [
        files.first.pick.caption,
        _draft.text,
      ].where((text) => text.trim().isNotEmpty).join("\n");
      _draft.value = TextEditingValue(
        text: joined,
        selection: TextSelection.collapsed(offset: joined.length),
      );
    }
    if (files case [(:final pick, :final voice?, failed: _)]
        when _now.picks.isEmpty) {
      _voiceId = pick.id;
      _set(_now.copyWith(voice: voice));
    } else {
      _set(
        _now.copyWith(
          picks: _now.picks.addAll(files.map((f) => f.pick)),
          retry: _now.retry || files.any((f) => f.failed),
        ),
      );
    }
    saveDraft();
  }

  /// Adds [files] to what the [room]'s draft holds, for when it is opened.
  /// The network's [copies] of them can go then.
  void _keep(String room, List<_Returned> files, List<VoidCallback> copies) {
    if (!_persistMedia || files.isEmpty) return;
    final Map<String, DraftVoice> voices = _voices(files);
    final List<DraftPick> picks = [for (final file in files) file.pick];
    final String owner = _chat(room).draftOwner;
    unawaited(
      _bars.add(_filesOf(room), () async {
        if (_drafts.ended) return;
        await StagedDrafts.add(owner, _staged(room), picks, voices);
        for (final copy in copies) {
          copy();
        }
      }),
    );
  }

  /// Sends the picked photos (the caption rides on the first), or the file
  /// or voice draft, through the core's send queue. Bytes come from the
  /// XFile so this works with the web's blob URLs too. [confirmAudio] asks
  /// before a voice note goes out as a plain audio file.
  Future<void> sendMedia(
    Future<bool> Function(Network network) confirmAudio,
  ) async {
    if (_readOnly || !_now.hasMedia || _now.busy) return;
    final Endpoint target = _route;
    final VoiceDraft? audio = _now.voice;
    final ChatAdapter adapter = _chat(target.roomId);
    // The first file to go out answers the message quoted.
    Event? quoted = _now.reply;
    final String? issue = adapter.mediaIssue(target.roomId, quoted);
    if (issue != null) return report(issue);
    final bool native = adapter.nativeVoice(target.network);
    if (!native && staged().any((item) => _voiceOf(item) != null)) {
      if (!await confirmAudio(target.network) ||
          !ref.mounted ||
          target != _route ||
          _now.voice != audio ||
          _now.uploading) {
        return;
      }
    }
    // Another bar of the room may have sent some of them.
    _onlyOurs();
    if (!_now.hasMedia) return;
    _tick();
    _typing.stop();
    final List<DraftPick> batch = staged();
    final remaining = [...batch];
    final List<VoiceDraft?> voices = batch.map(_voiceOf).toList();
    saveDraft();
    _sending = remaining;
    _bars
      ..sending.add(this)
      ..away.addAll(batch.map((item) => item.id));
    _set(
      _now.copyWith(
        uploading: true,
        attaching: false,
        error: null,
        total: batch.length,
        processed: 0,
        retry: false,
      ),
    );
    // Every file is read and measured at once, so none waits on another's
    // upload; they still go out in pick order.
    final List<Future<ChatAttachment>> loads = [
      for (final (i, item) in batch.indexed)
        // A failed read is reported at its turn below.
        loadAttachment(
          _captioned(item, _controls.text.draft.toMarkdown(item.caption)),
          voiceMs: native ? voices[i]?.durationMs : null,
          // The same levels the recording bar drew, so both agree.
          waveform: native ? voices[i]?.bars : null,
        )..ignore(),
    ];
    for (final (i, item) in batch.indexed) {
      final XFile x = item.file;
      var reading = true;
      try {
        final ChatAttachment file = await loads[i];
        reading = false;
        final Future<String?> answer = adapter.media(
          target.roomId,
          file,
          quoted,
        );
        if (adapter.showsBeforeConfirmed) {
          // It is in the chat and in line, so the bar is free again.
          unawaited(
            _confirmFile(target, answer, (
              pick: item,
              voice: voices[i],
              failed: true,
            ), () => adapter.handedBackFile(target.roomId, file)),
          );
          WidgetsBinding.instance.addPostFrameCallback(
            (_) => _followSent(target),
          );
        } else if (await answer case final problem?) {
          report(problem);
          break;
        }
        remaining.removeWhere((other) => other.id == item.id);
        if (quoted != null) {
          quoted = null;
          if (ref.mounted) _set(_now.copyWith(reply: null));
        }
        _drop(target.roomId, item);
      } on Object catch (e, stack) {
        if (reading) adapter.reportReadError(x.name, x.mimeType, e, stack);
      }
      if (ref.mounted && _now.processed + 1 < _now.total) {
        _set(_now.copyWith(processed: _now.processed + 1));
      }
    }
    _sending = null;
    _bars.sending.remove(this);
    final Composer? newest = _bars.at(target.roomId);
    if (!identical(newest, this)) {
      if (remaining.isNotEmpty) {
        _handBack(target, [
          for (final pick in remaining)
            (pick: pick, voice: voices[batch.indexOf(pick)], failed: true),
        ], _now.error ?? "Attachment not sent.");
      }
      if (ref.mounted) {
        // Under a newer bar, which has all of the draft now.
        _returned.clear();
        _held = null;
        _set(_now.copyWith(uploading: false, voice: null));
        stage([]);
        _covered = _content;
      }
      return;
    }
    _bars.away.removeAll(remaining.map((item) => item.id));
    final bool retry = remaining.isNotEmpty && _now.error == null;
    _set(
      _now.copyWith(
        uploading: false,
        retry: retry,
        error: retry ? "Attachment not sent." : _now.error,
      ),
    );
    if (audio == null || remaining.isEmpty) {
      _set(_now.copyWith(voice: null));
      stage(remaining);
    }
    _storedMedia = remaining.isNotEmpty || _returned.isNotEmpty;
    if (_held case (:final text, :final reply)) {
      _held = null;
      _takeText(text, reply);
    } else {
      saveDraft();
    }
  }
}
