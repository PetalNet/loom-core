import "dart:async";
import "dart:convert";
import "dart:math" as math;
import "dart:typed_data";

import "package:collection/collection.dart";
import "package:http/http.dart" as http;

import "dto.dart";
export "dto.dart";

/// What a linked page says about itself (#172). `url` is where the link
/// ends up, after redirects and without trackers, `removed` names the
/// trackers taken out, and `image` is downloaded. `lookalike` names the
/// site a lookalike link imitates; such a preview has no title or image.
typedef LinkPreview = ({
  Uri url,
  List<String> removed,
  String? lookalike,
  String? title,
  String? siteName,
  Uint8List? image,
});

abstract interface class LoomSession {
  String userId();
  Stream<String> startSync();
  Stream<List<RoomSummary>> rooms();
  Stream<List<TimelineEntry>> timeline({required String roomId});
  Future<bool> paginateBack({required String roomId, required int count});

  /// Fetches the newest events of a room the inbox has no preview or time
  /// for yet, so its row fills in without being opened.
  Future<void> fillPreview({required String roomId});
  Future<void> sendText({required String roomId, required String body});

  /// Shares a location as m.location; [geoUri] is an RFC 5870 `geo:` URI
  /// and [body] the plain-text fallback other clients show.
  Future<void> sendLocation({
    required String roomId,
    required String body,
    required String geoUri,
  });
  Future<void> react({
    required String roomId,
    required String itemId,
    required String key,
  });
  Future<void> edit({
    required String roomId,
    required String itemId,
    required String body,
  });
  Future<void> recover({required String recoveryKey});
  Future<E2eeStatus> e2EeStatus();

  /// Verifying this device against the account's other devices, or null
  /// when the session has no devices to verify against (the offline
  /// preview).
  DeviceVerification? get verification;

  /// Chats decrypted so far while history recovers, as `[done, total]`, or
  /// null when nothing is recovering.
  List<int>? historyProgress();

  /// A restored session holds its sync back until the first frame is
  /// painted (#287); this lets it go. Does nothing once it runs.
  void resumeAfterPaint();

  /// Messages to notify about while the app is open (#95).
  Stream<InAppNotice> get notices;

  /// This account's avatar, a source for [mediaBytes].
  Future<String?> ownAvatar();

  /// Read receipt on the room's newest event; clears its unread count.
  Future<void> markRead({required String roomId});

  /// Chat-row long-press (stock1, 4). Pin is the `m.favourite` tag, Low is
  /// `m.lowpriority`, Mute is the room's push rule, and Mark unread sets
  /// `m.marked_unread`, so each follows the account to other clients.
  Future<void> setFavourite({required String roomId, required bool on});
  Future<void> setLowPriority({required String roomId, required bool on});

  /// Beeper's Archive (`com.beeper.inbox.done`); new activity brings the
  /// chat back to the inbox, as in Beeper.
  Future<void> setArchived({required String roomId, required bool on});

  /// The account's contacts combined or split by hand, as JSON (#111).
  Future<String> peopleLinks();
  Future<void> setPeopleLinks(String json);

  /// The people typing in the room right now, never this account; a new
  /// list on every change.
  Stream<List<Typer>> typing({required String roomId});

  /// The people who can be @mentioned in the room, sorted by name: its
  /// members other than this account and the bridge's bots (#140).
  Future<List<Typer>> mentionCandidates({required String roomId});
  Future<void> setMuted({required String roomId, required bool on});
  Future<void> markUnread({required String roomId});

  /// [itemId] is the original's item ID or, when it has one, its event ID.
  Future<void> reply({
    required String roomId,
    required String itemId,
    required String body,
  });

  /// "Delete for me": hides a message on this account's devices only; the
  /// list lives in account data and nothing is sent to the room.
  Future<void> hideForMe({required String roomId, required String itemId});

  /// Removes a sent message (redaction) for everyone.
  Future<void> redact({required String roomId, required String itemId});

  /// Re-sends a failed message with its original transaction ID, so a send
  /// that actually reached the server is never duplicated.
  Future<void> retry({required String roomId, required String itemId});

  /// Re-sends this account's failed tapback [key] on the item.
  Future<void> retryReaction({
    required String roomId,
    required String itemId,
    required String key,
  });

  /// Drops a failed or queued message that has not gone out.
  Future<void> cancel({required String roomId, required String itemId});
  Future<void> sendMedia({
    required String roomId,
    required List<int> bytes,
    required String filename,
    required String mimetype,
    String? caption,
    int? width,
    int? height,

    /// A video's length, sent as `info.duration`.
    int? durationMs,
  });

  /// The preview service's card for a web link (the device never fetches
  /// the page), or null when it has none or no service is configured.
  /// [shown] is the domain the message's link text displays, if any.
  /// [client] is the app's shared HTTP client (`httpClientProvider`).
  Future<LinkPreview?> linkPreview({
    required http.Client client,
    required String url,
    String? shown,
  });

  /// Downloaded and decrypted bytes for `MediaInfo.source` or `.thumbnail`.
  Future<List<int>> mediaBytes({
    required String source,
    int? width,
    int? height,
  });
}

/// One person's rooms as one timeline, oldest first: a stable sort by time
/// of the rooms' events, earlier rooms first on a tie. Each room's timeline
/// almost always arrives in time order already, so this checks and merges in
/// linear time instead of sorting the whole history on every snapshot,
/// which made paging back slower the further back it went (#100).
List<Event> byTime(List<List<Event>> rooms) {
  List<Event> ordered(List<Event> room) {
    for (var i = 1; i < room.length; i++) {
      if (room[i].time.isBefore(room[i - 1].time)) {
        final at = [...room.indexed]
          ..sort((a, b) {
            final c = a.$2.time.compareTo(b.$2.time);
            return c != 0 ? c : a.$1 - b.$1;
          });
        return [for (final (_, e) in at) e];
      }
    }
    return room;
  }

  final runs = [
    for (final r in rooms)
      if (r.isNotEmpty) ordered(r),
  ];
  if (runs.length <= 1) return runs.firstOrNull ?? const [];
  final at = List.filled(runs.length, 0);
  return [
    for (var n = runs.fold(0, (n, r) => n + r.length); n > 0; n--)
      () {
        var pick = -1;
        for (final (i, r) in runs.indexed) {
          if (at[i] < r.length &&
              (pick < 0 || r[at[i]].time.isBefore(runs[pick][at[pick]].time))) {
            pick = i;
          }
        }
        return runs[pick][at[pick]++];
      }(),
  ];
}

/// Reset is a splice replacing the entire vector. Future SDK deltas can enter
/// here without changing screens, person merging or stream ownership.
typedef ListEdit<T> = ({int index, int remove, List<T> insert});
Stream<ListEdit<T>> snapshots<T>(Stream<List<T>> source) =>
    Stream.multi((sink) {
      var length = 0;
      final sub = source.listen(
        (items) {
          sink.add((index: 0, remove: length, insert: items));
          length = items.length;
        },
        onError: sink.addError,
        onDone: sink.close,
      );
      sink.onCancel = sub.cancel;
    });

Stream<List<T>> applyEdits<T>(Stream<ListEdit<T>> edits) =>
    Stream.multi((sink) {
      final values = <T>[];
      final sub = edits.listen(
        (e) {
          values.replaceRange(e.index, e.index + e.remove, e.insert);
          sink.add(List.unmodifiable(values));
        },
        onError: sink.addError,
        onDone: sink.close,
      );
      sink.onCancel = sub.cancel;
    });

enum Network {
  matrix("Matrix", "matrix.svg", darkBadge: "matrix-dark.svg"),
  chat("Google Chat", "google-chat.svg"),
  discord("Discord", "discord.svg"),
  instagram("Instagram", "instagram.svg"),
  voice("Google Voice", "google-voice.svg"),
  messages("Google Messages", "google-messages.svg"),
  messenger("Messenger", "messenger.svg"),
  signal("Signal", "signal.svg"),
  slack("Slack", "slack.svg"),
  telegram("Telegram", "telegram.svg"),
  whatsapp("WhatsApp", "whatsapp.svg"),
  linkedin("LinkedIn", "linkedin.svg"),
  twitter("X", "x.svg"),
  bluesky("Bluesky", "bluesky.svg"),
  imessage("iMessage", "imessage.svg"),
  irc("IRC", "irc.png"),
  teams("Microsoft Teams", "teams.svg"),
  groupme("GroupMe", "groupme.svg"),
  tumblr("Tumblr", "tumblr-automattic.svg"),
  line("LINE", "line.svg"),
  wechat("WeChat", "wechat.svg"),
  viber("Viber", "viber.svg"),

  // Named bridges without their own mark yet (#99).
  zulip("Zulip", "generic-matrix-bridge.svg"),
  twilio("Twilio", "generic-matrix-bridge.svg"),
  kakaotalk("KakaoTalk", "generic-matrix-bridge.svg"),
  steam("Steam", "generic-matrix-bridge.svg"),
  skype("Skype", "generic-matrix-bridge.svg"),
  tox("Tox", "generic-matrix-bridge.svg"),

  /// A bridge Loom has no mark for yet.
  bridge("Bridge", "generic-matrix-bridge.svg");

  new(this.label, this.badge, {this.darkBadge});

  final String label;
  final String badge;

  /// The dark theme's variant, for marks that are black on white.
  final String? darkBadge;
}

enum Kind { chats, channels, agents }

/// [bridges] holds bridge bots' management chats: out of Chats, but one
/// filter away in search (Parker: Beeper hiding them "drives me bananas").
enum Folder { inbox, archive, low, bridges }

enum Delivery { received, sent, delivered, read, queued, failed, system }

typedef Endpoint = ({String roomId, Network network, String handle});
typedef Contact = ({String id, String name, List<Endpoint> routes, Kind kind});
typedef Event = ({
  String id,
  String roomId,
  String body,
  DateTime time,
  Delivery delivery,
  DateTime? readAt,

  /// Who reacted with each key, oldest first.
  Map<String, List<String>> reactions,
  MediaInfo? media,
  ReplyQuote? reply,

  /// Readers whose read receipt sits on this event (their latest read).
  List<ReadReceipt> readers,

  /// Set when the bridge rejected this message for good (FAIL_PERMANENT):
  /// its reason, shown instead of "Tap to retry".
  String? rejected,

  /// This account's reactions by key: sending, sent, delivered, failed or
  /// failed_permanent.
  Map<String, String> myReactions,

  /// This account's tapbacks by key with their receipt step (#5).
  Map<String, Tapback> tapbacks,

  /// The Matrix event ID once the server has it; replies point at it.
  String? eventId,

  /// A shared location: its RFC 5870 `geo:` URI.
  String? geo,

  /// The sanitized HTML `formatted_body` of a text, notice or emote, drawn
  /// instead of [body] when present (#29).
  String? html,

  /// Who sent it (a Matrix user ID), their display name and avatar (a media
  /// source for `mediaBytes`); groups show the name and avatar.
  String? sender,
  String? senderName,
  String? senderAvatar,
});
typedef ThreadRow = ({
  Contact contact,
  Event latest,
  int unread,
  bool pinned,
  Folder folder,

  /// Every room of this row is muted.
  bool muted,
});

/// Pinned rows in the order Beeper stores: each row's lowest `m.favourite`
/// tag `order` among its rooms, ascending; rows without one keep their
/// place after the ordered ones (the sort is stable).
List<ThreadRow> byPinOrder(
  List<ThreadRow> pins,
  Map<String, RoomSummary> rooms,
) {
  double at(ThreadRow r) => r.contact.routes
      .map((route) => rooms[route.roomId]?.pinOrder)
      .nonNulls
      .fold(double.infinity, math.min);
  final keyed = [for (final (i, r) in pins.indexed) (at(r), i, r)]
    ..sort((a, b) {
      final c = a.$1.compareTo(b.$1);
      return c != 0 ? c : a.$2 - b.$2;
    });
  return [for (final (_, _, r) in keyed) r];
}

/// Who has read each of your messages, keyed by (room, message ID). A
/// reader's receipt sits on the newest event they read, so it counts under
/// the last of your messages at or before that event, once per user with
/// their newest read even when several receipts land in one slot.
Map<(String, String), List<ReadReceipt>> seenAt(List<Event> list) {
  final at = <(String, String), Map<String, ReadReceipt>>{};
  final lastOwnIn = <String, Event>{};
  for (final e in list) {
    if (e.delivery != Delivery.received && e.delivery != Delivery.system) {
      lastOwnIn[e.roomId] = e;
    }
    final own = lastOwnIn[e.roomId];
    if (own == null || e.readers.isEmpty) continue;
    final readers = at[(own.roomId, own.id)] ??= {};
    for (final r in e.readers) {
      final was = readers[r.userId];
      if (was == null || (r.ts ?? BigInt.zero) > (was.ts ?? BigInt.zero)) {
        readers[r.userId] = r;
      }
    }
  }
  return {for (final MapEntry(:key, :value) in at.entries) key: [...value.values]};
}

/// Maps the core's bridge protocol ID to a Network.
Network networkOf(String protocol) => switch (protocol.trim().toLowerCase()) {
  "matrix" => Network.matrix,
  "googlechat" || "gchat" => Network.chat,
  "gvoice" || "googlevoice" => Network.voice,
  "gmessages" ||
  "gmessages-sms" ||
  "gmessages-rcs" ||
  "mautrix-gmessages" ||
  "googlemessages" ||
  "rcs" ||
  "sms" => Network.messages,
  "instagram" || "instagramgo" => Network.instagram,
  "discord" || "discordgo" => Network.discord,
  "facebook" || "facebookgo" || "meta" || "messenger" => Network.messenger,
  "signal" || "signalgo" => Network.signal,
  "slack" || "slackgo" => Network.slack,
  "telegram" || "telegramgo" => Network.telegram,
  "whatsapp" => Network.whatsapp,
  "linkedin" => Network.linkedin,
  "twitter" || "twittergo" || "x" => Network.twitter,
  "bluesky" || "bsky" => Network.bluesky,
  "imessage" || "imessagego" || "bluebubbles" => Network.imessage,
  "irc" || "heisenbridge" => Network.irc,
  "msteams" || "teams" || "go.mau.fi/mautrix-teams" => Network.teams,
  "groupme" => Network.groupme,
  "tumblr" => Network.tumblr,
  "line" => Network.line,
  "wechat" => Network.wechat,
  "viber" => Network.viber,
  "zulip" => Network.zulip,
  "twilio" || "go.mau.fi/mautrix-twilio" => Network.twilio,
  "kakaotalk" || "github.com/bfdev/mautrix-kakaotalk" => Network.kakaotalk,
  "steam" => Network.steam,
  "skype" => Network.skype,
  "tox" => Network.tox,
  _ => Network.bridge,
};

/// A Beeper on-device bridge's room: the server has no timeline (#146).
String onAnotherDevice(String network) =>
    "${networkOf(network).label} messages are on another device";

/// The identity a handle merges on: exact phone (`tel:`) or email
/// (`mailto:`) only, never usernames.
String? mergeKey(String handle) {
  final h = handle.trim().toLowerCase();
  if (h.startsWith("mailto:") && h.length > 7) return h;
  if (h.startsWith("tel:")) {
    final digits = h.substring(4).replaceAll(RegExp("[^0-9+]"), "");
    return digits.length > 4 ? "tel:$digits" : null;
  }
  return null;
}

/// Contacts combined or split by hand (#111), kept in the account data
/// `dev.petalnet.loom.people` so every device of the account agrees. Each
/// link is a set of room IDs shown as one person; an apart room never
/// merges on a shared phone number or email.
typedef PeopleLinks = ({List<Set<String>> links, Set<String> apart});

const PeopleLinks noLinks = (links: [], apart: {});

PeopleLinks parseLinks(String json) {
  final m = jsonDecode(json) as Map<String, Object?>;
  return (
    links: [
      for (final l in m["links"] as List? ?? const [])
        {...(l as List).cast<String>()},
    ],
    apart: {...(m["apart"] as List? ?? const []).cast<String>()},
  );
}

String encodeLinks(PeopleLinks p) => jsonEncode({
  "links": [for (final l in p.links) l.toList()..sort()],
  "apart": p.apart.toList()..sort(),
});

/// Shows [rooms] as one person, along with any person they were already
/// combined with by hand.
PeopleLinks combineRooms(PeopleLinks p, Set<String> rooms) {
  final joined = {...rooms};
  final rest = <Set<String>>[];
  for (final l in p.links) {
    l.any(rooms.contains) ? joined.addAll(l) : rest.add(l);
  }
  return (links: [...rest, joined], apart: p.apart.difference(joined));
}

/// Shows each of [rooms] on its own again, including rooms that shared a
/// phone number or email.
PeopleLinks splitRooms(PeopleLinks p, Set<String> rooms) => (
  links: [
    for (final l in p.links)
      if (!l.any(rooms.contains)) l,
  ],
  apart: {...p.apart, ...rooms},
);

class PeopleBook {
  new(
    this.contacts,
    this.pins,
    this.folders, {
    this.fromRooms = false,
    this.links = noLinks,
  });
  final List<Contact> contacts;
  final Set<String> pins;
  final Map<String, Folder> folders;
  final bool fromRooms;
  final PeopleLinks links;
  List<Contact> directory(List<RoomSummary> all) {
    if (!fromRooms) return contacts;
    // Spaces are containers, not chats.
    final rooms = [...all.where((r) => !r.isSpace)];
    // One person per set of DMs that share an exact phone number or email
    // (decision 8). Usernames and names never merge; groups stay their own.
    final parent = [for (var i = 0; i < rooms.length; i++) i];
    int root(int i) => parent[i] == i ? i : parent[i] = root(parent[i]);
    final owner = <String, int>{};
    for (final (i, r) in rooms.indexed) {
      if (!r.isDirect || links.apart.contains(r.id)) continue;
      for (final key in r.dmIdentifiers.map(mergeKey).nonNulls) {
        final j = owner.putIfAbsent(key, () => i);
        parent[root(i)] = root(j);
      }
    }
    // Then the people combined by hand.
    final index = {for (final (i, r) in rooms.indexed) r.id: i};
    for (final l in links.links) {
      final present = l.map((id) => index[id]).nonNulls.toList();
      for (final i in present.skip(1)) {
        parent[root(i)] = root(present.first);
      }
    }
    final groups = <int, List<RoomSummary>>{};
    for (final (i, r) in rooms.indexed) {
      (groups[root(i)] ??= []).add(r);
    }
    return [
      for (final g in groups.values)
        if (g case [final newest, ...])
          (
            // Stable while rooms reorder: keyed by the smallest room ID.
            id: g.length == 1
                ? newest.id
                : "person:${(g.map((r) => r.id).toList()..sort()).first}",
            name: newest.name.isEmpty ? newest.id : newest.name,
            // Discord guild channels belong in Channels; DMs and group
            // DMs stay in Chats.
            kind: g.any((r) => r.isChannel) ? Kind.channels : Kind.chats,
            routes: [
              for (final r in g)
                (
                  roomId: r.id,
                  network: networkOf(r.network),
                  handle: r.dmIdentifiers.firstOrNull ?? r.id,
                ),
            ],
          ),
    ];
  }

  List<ThreadRow> inbox(String me, List<RoomSummary> rooms) {
    final byId = {for (final r in rooms) r.id: r};
    // The core already lists rooms newest message first.
    // Preserve that order when selecting a merged person's preview and route.
    final rank = {for (final (i, r) in rooms.indexed) r.id: i};
    final rows = <ThreadRow>[];
    for (final p in directory(rooms)) {
      final group = p.routes.map((r) => byId[r.roomId]).nonNulls.toList()
        ..sort((a, b) => rank[a.id]!.compareTo(rank[b.id]!));
      if (group.isEmpty) continue;
      final r = group.first;
      rows.add((
        contact: p,
        // Live rows take pins and Low from the rooms' Matrix tags.
        pinned: pins.contains(p.id) || group.any((r) => r.favourite),
        folder:
            folders[p.id] ??
            (group.every((r) => r.isBridgeBot)
                ? Folder.bridges
                : group.every((r) => r.archived)
                ? Folder.archive
                : group.every((r) => r.lowPriority)
                ? Folder.low
                : Folder.inbox),
        muted: group.every((r) => r.muted),
        unread: group.fold(0, (n, r) => n + r.unread.toInt()),
        latest: (
          id: r.id,
          roomId: r.id,
          body: switch ((r.lastMessage, r.localBridge)) {
            (final text?, _) => plain(text),
            (null, final local?) => onAnotherDevice(local),
            _ => "",
          },
          time: DateTime.fromMillisecondsSinceEpoch(r.lastTs?.toInt() ?? 0),
          delivery: r.lastSender != me
              ? Delivery.received
              : r.lastRead
              ? Delivery.read
              : Delivery.sent,
          readAt: null,
          reactions: const <String, List<String>>{},
          media: null,
          reply: null,
          readers: const <ReadReceipt>[],
          rejected: null,
          myReactions: const <String, String>{},
          tapbacks: const <String, Tapback>{},
          eventId: null,
          geo: null,
          html: null,
          sender: null,
          senderName: null,
          senderAvatar: null,
        ),
      ));
    }
    return rows..sort(
      (a, b) => rank[a.latest.roomId]!.compareTo(rank[b.latest.roomId]!),
    );
  }
}

const _messageKinds = {
  "text",
  "notice",
  "emote",
  "image",
  "video",
  "audio",
  "file",
  "sticker",
  "location",
};

/// Some bridges put HTML-escaped text in the plain `body` (Google Chat sends
/// `&lt;name@x&gt;`). Decode the five XML entities once, `&amp;` last, so a
/// literal "&amp;lt;" stays "&lt;".
String plain(String body) => !body.contains("&")
    ? body
    : body
          .replaceAll("&lt;", "<")
          .replaceAll("&gt;", ">")
          .replaceAll("&quot;", '"')
          .replaceAll("&#39;", "'")
          .replaceAll("&#x27;", "'")
          .replaceAll("&amp;", "&");

const _deep = DeepCollectionEquality();

/// Collections from two snapshots: equal by content. Most are empty, which
/// skips the generic comparison.
bool _sameIn(Object a, Object b) => switch ((a, b)) {
  (final Map<Object?, Object?> x, final Map<Object?, Object?> y)
      when x.isEmpty && y.isEmpty =>
    true,
  (final List<Object?> x, final List<Object?> y) when x.isEmpty && y.isEmpty =>
    true,
  _ => _deep.equals(a, b),
};

/// Two snapshots of one timeline entry say the same thing.
bool _sameEntry(TimelineEntry a, TimelineEntry b) =>
    a.id == b.id &&
    a.body == b.body &&
    a.ts == b.ts &&
    a.kind == b.kind &&
    a.isOwn == b.isOwn &&
    a.sender == b.sender &&
    a.senderName == b.senderName &&
    a.senderAvatar == b.senderAvatar &&
    a.sendState == b.sendState &&
    a.delivery == b.delivery &&
    a.eventId == b.eventId &&
    a.replyTo == b.replyTo &&
    a.edited == b.edited &&
    a.threadRoot == b.threadRoot &&
    a.geoUri == b.geoUri &&
    a.html == b.html &&
    a.bridgeStatus == b.bridgeStatus &&
    a.editStatus == b.editStatus &&
    a.redactionStatus == b.redactionStatus &&
    a.media == b.media &&
    a.reply == b.reply &&
    _sameIn(a.reactions, b.reactions) &&
    _sameIn(a.myReactions, b.myReactions) &&
    _sameIn(a.reactionStates, b.reactionStates) &&
    _sameIn(a.reactionBridge, b.reactionBridge) &&
    _sameIn(a.tapbacks, b.tapbacks) &&
    _sameIn(a.readBy, b.readBy) &&
    _sameIn(a.readReceipts, b.readReceipts);

/// A room's events from its timeline snapshots. Each snapshot is mostly the
/// last one again, so an entry that didn't change keeps its old event
/// without being mapped again, and its row is reused rather than rebuilt
/// (#100).
class RoomEvents {
  new(this.me, this.roomId);
  final String me;
  final String roomId;
  var _last = <String, (TimelineEntry, Event)>{};

  List<Event> call(List<TimelineEntry> entries) {
    final last = _last;
    final next = <String, (TimelineEntry, Event)>{};
    final events = <Event>[];
    for (final e in entries) {
      if (e.kind == "state") continue;
      final was = last[e.id];
      final event = was != null && _sameEntry(was.$1, e)
          ? was.$2
          : _event(e, was?.$2);
      next[e.id] = (e, event);
      events.add(event);
    }
    _last = next;
    return events;
  }

  Event _event(TimelineEntry e, Event? was) {
    // Keep the old collections when equal, so an event whose entry changed
    // elsewhere can still compare equal to the old one.
    T same<T extends Object>(T? kept, T next) =>
        kept != null && _sameIn(kept, next) ? kept : next;
    final Event now = (
      id: e.id,
      roomId: roomId,
      body: e.kind == "utd"
          ? "Unable to decrypt this message"
          : e.kind == "redacted"
          ? "Message removed"
          : plain(e.body),
      time: DateTime.fromMillisecondsSinceEpoch(e.ts.toInt()),
      delivery: !_messageKinds.contains(e.kind)
          ? Delivery.system
          : !e.isOwn
          ? Delivery.received
          : switch (e.delivery ?? e.sendState) {
              "failed" || "failed_permanent" => Delivery.failed,
              "sending" => Delivery.queued,
              _ when e.readBy.any((id) => id != me) => Delivery.read,
              "delivered" => Delivery.delivered,
              _ => Delivery.sent,
            },
      readAt: null,
      reactions: same(was?.reactions, e.reactions),
      media: e.media,
      reply: e.reply,
      readers: same(was?.readers, [
        for (final r in e.readReceipts)
          if (r.userId != me) r,
      ]),
      rejected: e.delivery == "failed_permanent"
          ? (e.bridgeStatus?.message ??
                e.bridgeStatus?.reason ??
                "Not delivered")
          : null,
      myReactions: same(was?.myReactions, e.reactionStates),
      tapbacks: same(was?.tapbacks, e.tapbacks),
      eventId: e.eventId,
      geo: e.geoUri,
      html: e.html,
      sender: e.sender,
      senderName: e.senderName,
      senderAvatar: e.senderAvatar,
    );
    return now == was ? was! : now;
  }
}

/// Optional event relations not exposed by the spike DTO. Keys are room + event.
/// The emoji comparison with another device of this account (#48).
abstract interface class DeviceVerification {
  /// A request another device sent, if one is waiting.
  Future<String?> incomingVerification();
  Future<String> requestSelfVerification();
  Future<VerificationSnapshot> verificationState({required String flowId});

  /// ConfirmMatch must come from a person comparing all three numbers, never
  /// a timer.
  Future<void> verificationAction({
    required String flowId,
    required VerificationAction action,
  });
}

abstract interface class EventAnnotations {
  DateTime? readTime(String room, String event);
}
