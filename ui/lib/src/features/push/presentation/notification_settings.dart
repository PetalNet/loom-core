import "dart:async";

import "package:flutter/foundation.dart"
    show
        DiagnosticPropertiesBuilder,
        DiagnosticsProperty,
        EnumProperty,
        FlagProperty,
        ObjectFlagProperty,
        StringProperty,
        kIsWeb;
import "package:flutter/services.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:material_symbols_icons/symbols.dart";
import "package:material_ui/material_ui.dart";
import "package:shared_preferences/shared_preferences.dart";

import "../../../app/theme.dart";
import "../../../components/settings_rows.dart";
import "../../../components/unfold.dart";
import "../../../shared/storage.dart";
import "../../networks/registry.dart" show roomMapProvider;
import "../../openbubbles/application/alerts.dart";
import "../../openbubbles/application/network.dart";
import "../../session/application/account.dart";
import "../../session/data/live_session.dart";
import "../../session/domain/session.dart";
import "../../settings/application/control.dart";
import "../../settings/presentation/inherited.dart";
import "../application/matrix_delivery.dart";
import "../application/push.dart";
import "../application/web_notifications.dart";
import "../data/web_notify.dart";

class NotificationSettings extends ConsumerStatefulWidget {
  const new({this.scope, super.key});
  final String? scope;

  @override
  ConsumerState<NotificationSettings> createState() =>
      _NotificationSettingsState();

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(StringProperty("scope", scope));
  }
}

class _NotificationSettingsState extends ConsumerState<NotificationSettings> {
  String? _result;
  void _refresh() {
    if (mounted) setState(() {});
  }

  void _test() {
    final String? failure = showNotice(
      title: "Loom",
      body: "Local test notification",
      room: "local-test",
      tag: "local-test",
      onClick: () {},
    );

    setState(
      () => _result =
          failure ?? "Local test requested. Check your notifications.",
    );
  }

  @override
  Widget build(BuildContext context) {
    final LoomSession session = ref.watch(currentSessionProvider);
    final Control prefs = ref.watch(controlProvider(session));
    final String? scope = widget.scope;
    final apple = scope == localApple;
    final NoticePreview preview = NoticePreview.parse(
      prefs.value("notificationPreview", "full", scope: scope),
    );
    final String? browser = notifyPermission();

    Future<void> alerts(bool? enabled) =>
        prefs.set("notifications", enabled, scope: scope);
    final Inherited? alertsFrom = scope == null
        ? null
        : inherited(prefs, "notifications", scope);
    final Inherited? previewFrom = scope == null
        ? null
        : inherited(prefs, "notificationPreview", scope);

    return Scaffold(
      appBar: AppBar(
        title: Text(apple ? "iMessage previews" : "Notifications"),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            if (pushSupported && scope == null)
              SettingsGroup(null, [_backgroundDeliveryRow(context)]),
            if (!apple)
              SettingsGroup(scope == null ? "On this device" : "Alerts", [
                SettingsRow(
                  "Message alerts",
                  detail: [
                    if (scope == null) "Default for this login on this device.",
                    "Muted chats stay quiet. ${context.hold} a chat to mute it across Matrix clients.",
                  ].join(" "),
                  source: alertsFrom?.label,
                  own: alertsFrom?.own ?? false,
                  value: prefs.value<bool>("notifications", true, scope: scope),
                  onChanged: alerts,
                ),
                if (alertsFrom != null)
                  followRow(alertsFrom, () => alerts(null)),
              ]),
            if (scope != null && !apple)
              _QuietChats(scope, key: ValueKey(scope)),
            SettingsGroup("Notification previews", [
              for (final p in NoticePreview.values)
                SettingsRow(
                  p.label,
                  detail: p.description,
                  source: preview == p ? previewFrom?.label : null,
                  own: previewFrom?.own ?? false,
                  leading: Icon(
                    preview == p
                        ? Symbols.radio_button_checked_rounded
                        : Symbols.radio_button_unchecked_rounded,
                  ),
                  onTap: () =>
                      prefs.set("notificationPreview", p.name, scope: scope),
                ),
              if (previewFrom != null)
                followRow(
                  previewFrom,
                  () => prefs.set("notificationPreview", null, scope: scope),
                ),
            ]),
            if (scope != null) followNote(scope),
            if (kIsWeb)
              SettingsGroup("Browser delivery", [
                SettingsRow(
                  "Browser permission",
                  detail: switch (browser) {
                    "granted" => "Allowed",
                    "denied" =>
                      "Blocked · Change this site’s browser permissions",
                    "default" => "${context.tap} to request permission",
                    _ => "Unavailable",
                  },
                  onTap: browser == "default"
                      ? () async {
                          await requestNotifyPermission();
                          _refresh();
                        }
                      : null,
                ),
                if (browser != null)
                  SettingsRow(
                    "Background tab alerts",
                    detail: "Keep a Loom tab open. Closing every tab stops delivery.",
                    value: ref.watch(webNotificationsProvider),
                    onChanged: (enabled) async {
                      final WebNotifications action = ref.read(
                        webNotificationsProvider.notifier,
                      );
                      final bool granted =
                          enabled &&
                          await requestNotifyPermission() == "granted";
                      if (mounted) await action.change(enabled: granted);
                      _refresh();
                    },
                  ),
              ]),
            if (kIsWeb && browser != null && !apple)
              SettingsGroup("Presentation", [
                SettingsRow(
                  "Send local test",
                  detail: "Checks this device’s display only. Remote delivery is separate.",
                  onTap: _test,
                ),
                if (_result case final result?) SettingsRow(result),
              ]),
            // The account's own rules come last, apart from everything
            // this device decides above: they follow the account to
            // every client.
            if (scope == null)
              if (session case final AccountAlerts account)
                AccountAlertControls(account: account),
          ],
        ),
      ),
    );
  }
}

/// The chats of an account that has alerts on which an older setting for their
/// whole network still keeps quiet, each with its switch. Nothing turns them on
/// but the person. One that was turned on stays for as long as the page does,
/// to be turned off again.
class _QuietChats extends ConsumerStatefulWidget {
  const new(this.scope, {super.key});
  final String scope;

  @override
  ConsumerState<_QuietChats> createState() => _QuietChatsState();

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(StringProperty("scope", scope));
  }
}

class _QuietChatsState extends ConsumerState<_QuietChats> {
  static const _key = "notifications";
  final _listed = <String>{};

  Future<void> _set(Control prefs, String chat, {required bool on}) async {
    // Without the older value the chat does as its account does again.
    if (on && prefs.source(_key, chat) == SettingSource.network) {
      await prefs.set(_key, null, scope: chat);
      if (prefs.value(_key, true, scope: chat)) return;
    }
    await prefs.set(_key, on, scope: chat);
  }

  @override
  Widget build(BuildContext context) {
    final LoomSession session = ref.watch(currentSessionProvider);
    final Control prefs = ref.watch(controlProvider(session));
    final Map<String, RoomSummary> rooms =
        ref.watch(roomMapProvider(session)).value ?? const {};
    final bool on = prefs.value(_key, true, scope: widget.scope);
    final chats = <RoomSummary>[
      for (final RoomSummary room in rooms.values)
        if (!room.invite && prefs.account(room.id) == widget.scope)
          if (_listed.contains(room.id) ||
              on &&
                  prefs.source(_key, roomScope(room.id)) ==
                      SettingSource.network &&
                  !prefs.value(_key, true, scope: roomScope(room.id)))
            room,
    ];
    _listed.addAll(chats.map((room) => room.id));
    return UnfoldSlot(
      child: chats.isEmpty
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SettingsGroup("Chats an older setting turned off", [
                  for (final RoomSummary room in chats)
                    _row(prefs, room, roomScope(room.id)),
                ]),
                const SettingsNote(
                  Symbols.notifications_off_rounded,
                  "Alerts were off for this whole network before each account had its own setting. These chats stay quiet until you turn them on here.",
                ),
              ],
            ),
    );
  }

  SettingsRow _row(Control prefs, RoomSummary room, String chat) {
    final Inherited from = inherited(prefs, _key, chat);
    return SettingsRow(
      chatName(room),
      key: ValueKey(room.id),
      source: from.label,
      own: from.own,
      value: prefs.value(_key, true, scope: chat),
      onChanged: (on) => _set(prefs, chat, on: on),
    );
  }
}

SettingsRow _backgroundDeliveryRow(BuildContext context) => SettingsRow(
  "Background delivery",
  detail: "Connections, permissions and battery",
  leading: const Icon(Symbols.sync_rounded),
  onTap: () => context.openPage<void>(const BackgroundDeliveryPage()),
);

class BackgroundDeliveryPage extends ConsumerStatefulWidget {
  const new({super.key});

  @override
  ConsumerState<BackgroundDeliveryPage> createState() =>
      _BackgroundDeliveryState();
}

class _BackgroundDeliveryState extends ConsumerState<BackgroundDeliveryPage>
    with WidgetsBindingObserver {
  static const _system = MethodChannel("dev.petalnet.loom/alerts");
  Map<String, bool?> _status = {};
  int _revision = 0;
  bool _loading = true;
  bool? _enabled;
  bool _saving = false;
  String? _result;

  Future<void> _change(bool on) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _result = null;
    });
    try {
      await setBackgroundDelivery(on, ref.read(accountProvider).value, ref);
    } on Object {
      if (mounted) _result = "Couldn’t confirm background delivery. Check your account connections.";
    } finally {
      if (mounted) {
        await _refresh();
        if (mounted) setState(() => _saving = false);
      }
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_refresh());
  }

  Future<void> _refresh() async {
    final int revision = ++_revision;
    final bool? enabled = await _readGate();
    var status = <String, bool?>{};
    try {
      status = await _system.invokeMapMethod<String, bool?>("status") ?? {};
    } on Object {
      // Some Android devices omit these checks.
    }
    if (!mounted || revision != _revision) return;
    setState(() {
      _loading = false;
      _enabled = enabled;
      _status = status;
    });
  }

  Future<void> _open(String page) async {
    try {
      if (await _system.invokeMethod<bool>(page) ?? false) return;
    } on Object {
      // OEM settings activities vary.
    }
    if (mounted) {
      setState(() => _result = "Open Android Settings → Apps → Loom");
    }
  }

  Future<void> _test() async {
    String? failure;
    await _refresh();
    if (_status["permission"] == false || _status["channel"] == false) {
      failure = "Allow notifications in Android settings first";
    } else {
      try {
        await sendLocalTest();
      } on Object {
        failure = "Couldn’t post a test notification";
      }
    }
    if (mounted) {
      setState(
        () => _result =
            failure ?? "Local test requested. Check your notifications.",
      );
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text("Background delivery")),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          SettingsGroup(null, [
            SettingsRow(
              "Keep accounts connected",
              detail: switch (_enabled) {
                null => _loading ? "Checking this device…" : "Can’t confirm the current setting. Refresh to check again.",
                true => "Keep syncing after you leave Loom. This uses battery and may show ongoing notifications.",
                false => "Direct connections are paused. Push alerts can still arrive. Your account preferences are saved.",
              },
              value: _enabled,
              onChanged: _saving || _enabled == null ? null : _change,
            ),
            if (_saving) const LinearProgressIndicator(),
          ]),
          SettingsGroup("Android", [
            SettingsRow(
              "Notification permission",
              detail: switch (_status["permission"]) {
                true => "Allowed",
                false => "Blocked",
                null => "Unknown",
              },
              onTap: () => _open("notifications"),
            ),
            SettingsRow(
              "Messages channel",
              detail: switch (_status["channel"]) {
                true => "Enabled",
                false => "Blocked",
                null => "Unknown or not created yet",
              },
              onTap: () => _open("notifications"),
            ),
            SettingsRow(
              "Background activity",
              detail: switch (_status["restricted"]) {
                true => "Restricted · Check App info → Battery",
                false => "No app restriction reported",
                null => "Unknown",
              },
              onTap: () => _open("battery"),
            ),
            SettingsRow(
              "Battery optimization",
              detail: switch (_status["optimized"]) {
                true => "On · Choose Unrestricted if alerts arrive late",
                false => "Exempt",
                null => "Unknown",
              },
              onTap: () => _open("battery"),
            ),
          ]),
          SettingsGroup("Diagnostics", [
            SettingsRow("Refresh status", onTap: _saving ? null : _refresh),
            SettingsRow(
              "Send local test",
              detail: "Checks this device’s display only. Remote delivery is separate.",
              onTap: _test,
            ),
            if (_result case final result?) SettingsRow(result),
          ]),
        ],
      ),
    ),
  );
}

Future<bool?> _readGate() async {
  try {
    return await backgroundDeliveryEnabled();
  } on Object {
    return null;
  }
}

SettingsRow _gateLink(
  BuildContext context,
  bool? enabled,
  Future<void> Function() reload, {
  bool matrix = false,
}) => SettingsRow(
  "Background delivery",
  leading: const Icon(Symbols.sync_rounded),
  detail: enabled == false
      ? matrix
            ? "Paused for all accounts. Registered push alerts can still arrive."
            : "Paused for all accounts on this device"
      : "Check this device’s connection settings",
  onTap: () async {
    await context.openPage<void>(const BackgroundDeliveryPage());
    if (context.mounted) await reload();
  },
);

class MatrixDeliveryControls extends ConsumerStatefulWidget {
  const new({super.key});
  @override
  ConsumerState<MatrixDeliveryControls> createState() => _MatrixControls();
}

class _MatrixControls extends ConsumerState<MatrixDeliveryControls>
    with WidgetsBindingObserver {
  bool? _enabled;
  int _revision = 0;
  String _registration = "Unknown";
  String _received = "Unknown";
  String? _result;
  MatrixDeliveryStatus? _matrix;
  bool _savingMatrix = false;
  Timer? _matrixCheck;

  Future<void> _setMatrix(bool enabled) async {
    final session = ref.read(currentSessionProvider) as LiveSession;
    if (_savingMatrix) return;
    setState(() {
      _savingMatrix = true;
      _result = null;
    });
    try {
      if (enabled) {
        if (!await enableMatrixDelivery(session)) {
          throw StateError("Cannot start");
        }
      } else {
        await stopMatrixDelivery();
      }
    } on Object {
      if (mounted) _result = "Couldn’t change Matrix delivery. Try again.";
    } finally {
      if (mounted) {
        setState(() => _savingMatrix = false);
        await _refresh();
      }
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    _matrixCheck?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_refresh());
  }

  Future<void> _refresh() async {
    final int revision = ++_revision;
    final bool? enabled = await _readGate();
    MatrixDeliveryStatus? matrix;
    var registration = "Unknown";
    var received = "Unknown";
    try {
      matrix = await matrixDeliveryStatus();
    } on Object {
      // Do not infer connection health from preferences.
    }
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await reloadPrefs(prefs);
      registration = prefs.getString("push.registration") ?? "Unknown";
      if (prefs.getInt("push.received") case final stamp?) {
        received = DateTime.fromMillisecondsSinceEpoch(stamp)
            .toString()
            .split(".")
            .first;
      }
    } on Object {
      // No stored registration or delivery evidence available.
    }
    if (!mounted || revision != _revision) return;
    setState(() {
      _matrix = matrix;
      _matrixCheck?.cancel();
      if (enabled == true && matrix?.running == true && matrix?.ready != true) {
        _matrixCheck = Timer(
          const Duration(seconds: 5),
          () => unawaited(_refresh()),
        );
      }
      _registration = registration;
      _received = received;
      _enabled = enabled;
    });
  }

  Future<void> _register() async {
    var result = "Couldn’t register. Check your UnifiedPush distributor.";
    try {
      if (await startPush()) {
        result = "Registration requested. Refresh to check progress.";
      }
    } on Object {
      // The distributor may no longer be installed.
    }
    if (mounted) setState(() => _result = result);
    await _refresh();
  }

  @override
  Widget build(BuildContext context) => SettingsGroup(
    "Matrix delivery · All Matrix networks",
    [
      if (_enabled != true)
        _gateLink(context, _enabled, _refresh, matrix: true)
      else
        SettingsRow(
          "Keep Matrix connected",
          leading: const Icon(Symbols.sync_rounded),
          detail: switch (_matrix) {
            null => "Checking Android service…",
            (ready: true, running: _, enabled: _) =>
              "Connected · Shared by every Matrix network",
            (running: true, ready: _, enabled: _) => "Waiting for Matrix sync",
            (enabled: true, running: _, ready: _) =>
              "Paused · Reconnect to resume direct delivery.",
            _ => "Off · Registered push alerts can still arrive.",
          },
          value: _matrix?.enabled,
          onChanged: _matrix == null || _savingMatrix ? null : _setMatrix,
        ),
      if (_enabled == true &&
          _matrix?.enabled == true &&
          _matrix?.running == false)
        SettingsRow(
          "Reconnect Matrix",
          onTap: _savingMatrix ? null : () => _setMatrix(true),
        ),
      SettingsRow("UnifiedPush registration", detail: _registration),
      SettingsRow(
        "Retry registration",
        detail: "Requires a distributor such as ntfy",
        onTap: _register,
      ),
      SettingsRow("Last remote push received", detail: _received),

      SettingsRow("Refresh delivery status", onTap: _refresh),
      if (_result case final result?) SettingsRow(result),
    ],
  );
}

/// Local delivery has its own connection and no UnifiedPush endpoint.
class IMessageDelivery extends ConsumerStatefulWidget {
  const new({super.key});

  @override
  ConsumerState<IMessageDelivery> createState() => _IMessageDeliveryState();
}

class _IMessageDeliveryState extends ConsumerState<IMessageDelivery>
    with WidgetsBindingObserver {
  bool? _enabled;
  IMessageAlerts? _state;
  bool _running = false;
  bool _saving = false;
  String? _message;
  int _revision = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _network = ref.read(openBubblesProvider)..addListener(_connectionChanged);
    unawaited(_refresh());
  }

  late final OpenBubblesNetwork _network;
  bool? _connected;
  void _connectionChanged() {
    final bool active = _network.connected;
    if (active == _connected) return;
    _connected = active;
    unawaited(_refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _network.removeListener(_connectionChanged);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState next) {
    if (next == AppLifecycleState.resumed) unawaited(_refresh());
  }

  Future<void> _refresh() async {
    final int current = ++_revision;
    try {
      final bool? enabled = await _readGate();
      final IMessageAlerts next = await iMessageAlertSettings();
      final bool active = await iMessageBackgroundRunning();
      if (!mounted || _revision != current) return;
      setState(() {
        _enabled = enabled;
        _state = next;
        _running = active;
      });
    } on Object {
      if (mounted && _revision == current) {
        setState(
          () => _message = "Couldn’t check local delivery. Tap to retry.",
        );
      }
    }
  }

  Future<void> _save(Future<void> Function() change) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _message = null;
    });
    try {
      await change();
    } on Object {
      if (mounted) {
        setState(
          () => _message = "Couldn’t update delivery. Check notification permission and the iMessage connection.",
        );
      }
    } finally {
      if (mounted) {
        await _refresh();
        if (mounted) setState(() => _saving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final LoomSession? session = ref.watch(accountProvider).value;
    final Control? controls = session == null
        ? null
        : ref.watch(controlProvider(session));
    final bool active = _network.connected;
    final IMessageAlerts? current = _state;
    final bool background = current?.background == true || _running;
    final bool ready = !_saving && current != null;
    Future<void> alerts(bool? enabled) async {
      if (controls == null) return;
      if (enabled == true && !await requestIMessagePermission()) {
        throw StateError("Notification permission denied");
      }
      if (!mounted) return;
      await controls.set("notifications", enabled, scope: localApple);
      await syncIMessageAlerts(controls);
    }

    final Inherited? alertsFrom = controls == null
        ? null
        : inherited(controls, "notifications", localApple);
    return SettingsGroup("Delivery and alerts", [
      if (_enabled != true)
        _gateLink(context, _enabled, _refresh)
      else
        SettingsRow(
          "Receive in background",
          leading: const Icon(Symbols.sync_rounded),
          detail: current == null
              ? "Checking Android service…"
              : _running
              ? "Running on this device"
              : background
              ? "Paused · Reconnect iMessage to resume"
              : active
              ? "Off · Messages sync while Loom is open"
              : "Starts automatically when you connect iMessage",
          value: background,
          onChanged: !ready || (!active && !background)
              ? null
              : (on) => _save(() => changeIMessageBackground(on)),
        ),
      if (controls != null) ...[
        SettingsRow(
          "iMessage alerts",
          leading: const Icon(Symbols.notifications_rounded),
          source: alertsFrom!.label,
          own: alertsFrom.own,
          value: controls.value<bool>("notifications", true, scope: localApple),
          onChanged: !ready ? null : (on) => _save(() => alerts(on)),
        ),
        followRow(alertsFrom, _saving ? null : () => _save(() => alerts(null))),
      ],
      if (session != null)
        SettingsRow(
          "iMessage previews",
          detail: NoticePreview.parse(
            controls!.value("notificationPreview", "full", scope: localApple),
          ).label,
          onTap: () => context.openPage<void>(
            const NotificationSettings(scope: localApple),
          ),
        ),
      if (_message case final text?)
        SettingsRow(
          text,
          onTap: () {
            setState(() => _message = null);
            unawaited(_refresh());
          },
        ),
    ]);
  }
}

/// The longest keyword the account takes, as in the core.
const alertKeywordLength = 100;

/// Whether [word] can be an alert keyword: the core refuses the rest too.
/// Matrix reads `*` and `?` in one as "anything", with no way to mean the
/// character, so a lone `*` would alert for every message; and a rule's
/// name, which is the word, takes no slash and no leading dot.
bool alertKeywordFits(String word) =>
    word.runes.length <= alertKeywordLength &&
    !word.startsWith(".") &&
    !word.contains(RegExp(r"[*?/\\\x00-\x1f\x7f]"));

/// The Matrix account's own notification rules (#253): what alerts by
/// default in chats of two people and in larger ones, and the words that
/// alert like a mention. They are saved to the account, so Element and
/// every other client follow them; nothing here is a setting of this
/// device.
class AccountAlertControls extends StatefulWidget {
  const new({required this.account, super.key});
  final AccountAlerts account;

  @override
  State<AccountAlertControls> createState() => _AccountAlertState();

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(DiagnosticsProperty<AccountAlerts>("account", account));
  }
}

class _AccountAlertState extends State<AccountAlertControls> {
  AlertRules? _rules;

  /// Every keyword on show, the ones on their way out included, so a chip
  /// closes in place instead of vanishing.
  final _words = <String>[];
  final _word = TextEditingController();
  String? _failure;

  /// What the account last answered, and how many changes it has yet to
  /// answer. A change that did not save goes back to this, never to what
  /// an earlier change only hoped for.
  AlertRules? _held;
  int _waiting = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_save(widget.account.alertRules, null));
  }

  @override
  void dispose() {
    _word.dispose();
    super.dispose();
  }

  /// Shows [hoped] at once, then what the account answers. A change that
  /// did not save goes back to what the account holds and says so here.
  Future<void> _save(
    Future<AlertRules> Function() change,
    AlertRules? hoped,
  ) async {
    _waiting++;
    setState(() {
      _failure = null;
      if (hoped != null) _show(hoped);
    });
    var saved = true;
    try {
      _held = await change();
    } on Object {
      saved = false;
      // A change is more than one rule, and some may have been saved.
      try {
        _held = await widget.account.alertRules();
      } on Object {
        // Then what it last answered is the best there is.
      }
    }
    _waiting--;
    if (!mounted) return;
    setState(() {
      if (!saved) _failure = "Couldn’t save to your Matrix account. Try again.";
      // While another change is on its way what it hopes for stays; the
      // last answer settles them all.
      if (_held case final held? when _waiting == 0) _show(held);
    });
  }

  void _show(AlertRules rules) {
    _rules = rules;
    // With no motion a chip has no closing to show: it goes at once.
    if (context.motion == Duration.zero) _words.clear();
    // The account's order first, then the chips still closing.
    _words
      ..removeWhere(rules.keywords.contains)
      ..insertAll(0, rules.keywords);
  }

  void _level(bool direct, AlertLevel level) {
    final AlertRules? now = _rules;
    unawaited(
      _save(
        () => widget.account.setDefaultAlerts(direct: direct, level: level),
        now == null
            ? null
            : AlertRules(
                direct: direct ? level : now.direct,
                groups: direct ? now.groups : level,
                keywords: now.keywords,
              ),
      ),
    );
  }

  void _add() {
    final String word = _word.text.trim();
    if (word.isEmpty) return;
    if (!alertKeywordFits(word)) {
      setState(
        () => _failure =
            "A keyword can’t start with a dot, contain * ? / or \\, or be longer than $alertKeywordLength characters.",
      );
      return;
    }
    _word.clear();
    final AlertRules? now = _rules;
    if (now != null && now.keywords.contains(word)) return;
    unawaited(
      _save(
        () => widget.account.addAlertKeyword(word),
        now == null
            ? null
            : AlertRules(
                direct: now.direct,
                groups: now.groups,
                keywords: [word, ...now.keywords],
              ),
      ),
    );
  }

  void _remove(String word) {
    final AlertRules? now = _rules;
    unawaited(
      _save(
        () => widget.account.removeAlertKeyword(word),
        now == null
            ? null
            : AlertRules(
                direct: now.direct,
                groups: now.groups,
                keywords: [...now.keywords.where((w) => w != word)],
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final AlertRules? rules = _rules;
    final ThemeData theme = Theme.of(context);
    final ColorScheme s = theme.colorScheme;
    final Duration motion = context.motion;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsGroup("Matrix account", [
          _LevelRow(
            "Direct chats",
            icon: Symbols.person_rounded,
            level: rules?.direct,
            onChanged: (level) => _level(true, level),
          ),
          _LevelRow(
            "Group chats",
            icon: Symbols.group_rounded,
            level: rules?.groups,
            onChanged: (level) => _level(false, level),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 13, 16, 13),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  "Keywords",
                  style: theme.textTheme.bodyLarge?.copyWith(
                    color: s.onSurface,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  "A message with one of these words alerts like a mention",
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: s.onSurfaceVariant,
                  ),
                ),
                // Each chip opens and closes on its own clock; the rows
                // below follow frame by frame.
                SizedBox(
                  width: double.infinity,
                  child: Wrap(
                    children: [
                      for (final word in _words)
                        _KeywordChip(
                          word,
                          key: ValueKey(word),
                          show: rules?.keywords.contains(word) ?? false,
                          duration: motion,
                          onRemove: () => _remove(word),
                          onGone: () => setState(() => _words.remove(word)),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _word,
                  textInputAction: TextInputAction.done,
                  autocorrect: false,
                  onSubmitted: (_) => _add(),
                  decoration: InputDecoration(
                    hintText: "Add a keyword",
                    isDense: true,
                    border: const OutlineInputBorder(),
                    // The button is only there while there is a word to add.
                    suffixIcon: ValueListenableBuilder(
                      valueListenable: _word,
                      builder: (_, value, child) {
                        final bool ready = value.text.trim().isNotEmpty;
                        return IgnorePointer(
                          ignoring: !ready,
                          child: ExcludeSemantics(
                            excluding: !ready,
                            child: AnimatedOpacity(
                              opacity: ready ? 1 : 0,
                              duration: motion,
                              child: child,
                            ),
                          ),
                        );
                      },
                      child: IconButton(
                        tooltip: "Add keyword",
                        icon: const Icon(Symbols.add_rounded),
                        onPressed: _add,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (_failure case final failure?) SettingsRow(failure),
        ]),
        const SettingsNote(
          Symbols.sync_rounded,
          "Saved to your Matrix account, so Element and your other clients follow the same rules. Everything else on this page stays on this device.",
        ),
      ],
    );
  }
}

/// One kind of chat and what alerts in it by default: all messages,
/// mentions and keywords, or nothing.
class _LevelRow extends StatelessWidget {
  const new(
    this.title, {
    required this.icon,
    required this.level,
    required this.onChanged,
  });
  final String title;
  final IconData icon;

  /// Null until the account's rules are read.
  final AlertLevel? level;
  final ValueChanged<AlertLevel> onChanged;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 13, 16, 13),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          Row(
            spacing: 14,
            children: [
              Icon(icon),
              Text(
                title,
                style: theme.textTheme.bodyLarge?.copyWith(
                  color: theme.colorScheme.onSurface,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
          Semantics(
            label: title,
            container: true,
            child: SegmentedButton<AlertLevel>(
              // A tick would push the label sideways as it comes and goes.
              showSelectedIcon: false,
              emptySelectionAllowed: true,
              segments: const [
                ButtonSegment(value: AlertLevel.all, label: Text("All")),
                ButtonSegment(
                  value: AlertLevel.mentions,
                  label: Text("Mentions"),
                  tooltip: "Mentions and keywords",
                ),
                ButtonSegment(value: AlertLevel.off, label: Text("Off")),
              ],
              selected: {?level},
              onSelectionChanged: (picked) {
                if (picked.firstOrNull case final next?) onChanged(next);
              },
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
      ..add(StringProperty("title", title))
      ..add(DiagnosticsProperty<IconData>("icon", icon))
      ..add(EnumProperty<AlertLevel?>("level", level))
      ..add(
        ObjectFlagProperty<ValueChanged<AlertLevel>>.has(
          "onChanged",
          onChanged,
        ),
      );
  }
}

/// A keyword's chip. It opens and closes sideways, its width and opacity
/// on one clock, so its neighbours slide with it.
class _KeywordChip extends StatelessWidget {
  const new(
    this.word, {
    required this.show,
    required this.duration,
    required this.onRemove,
    required this.onGone,
    super.key,
  });
  final String word;
  final bool show;
  final Duration duration;
  final VoidCallback onRemove;

  /// The chip has finished closing.
  final VoidCallback onGone;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: 0, end: show ? 1 : 0),
    duration: duration,
    curve: Curves.easeInOutCubicEmphasized,
    onEnd: show ? null : onGone,
    builder: (_, t, child) => ClipRect(
      child: Align(
        alignment: Alignment.centerLeft,
        widthFactor: t,
        heightFactor: t,
        child: Opacity(opacity: t, child: child),
      ),
    ),
    child: Padding(
      padding: const EdgeInsets.only(top: 10, right: 8),
      child: InputChip(
        label: Text(word),
        deleteButtonTooltipMessage: "Remove $word",
        onDeleted: show ? onRemove : null,
      ),
    ),
  );

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(StringProperty("word", word))
      ..add(FlagProperty("show", value: show, ifTrue: "shown"))
      ..add(DiagnosticsProperty<Duration>("duration", duration))
      ..add(ObjectFlagProperty<VoidCallback>.has("onRemove", onRemove))
      ..add(ObjectFlagProperty<VoidCallback>.has("onGone", onGone));
  }
}
