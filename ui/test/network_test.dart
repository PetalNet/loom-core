import "package:checks/checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:loom_ui_shell/loom.dart";
import "package:loom_ui_shell/style.dart";

void main() {
  // m.bridge protocol IDs as the bridges write them: bridgev2's
  // BeeperBridgeType, or the legacy bridges' own protocol ID.
  test("every known bridge protocol names its network", () {
    const ids = {
      "whatsapp": Network.whatsapp,
      "signal": Network.signal,
      "telegram": Network.telegram,
      "gmessages": Network.messages,
      "gmessages-sms": Network.messages,
      "gmessages-rcs": Network.messages,
      "gvoice": Network.voice,
      "facebook": Network.messenger,
      "facebookgo": Network.messenger,
      "instagram": Network.instagram,
      "instagramgo": Network.instagram,
      "discord": Network.discord,
      "discordgo": Network.discord,
      "slack": Network.slack,
      "slackgo": Network.slack,
      "twitter": Network.twitter,
      "bluesky": Network.bluesky,
      "linkedin": Network.linkedin,
      "googlechat": Network.chat,
      "imessage": Network.imessage,
      "imessagego": Network.imessage,
      "zulip": Network.zulip,
      "go.mau.fi/mautrix-twilio": Network.twilio,
      "irc": Network.irc,
      "groupme": Network.groupme,
      "go.mau.fi/mautrix-teams": Network.teams,
      "github.com/bfdev/mautrix-kakaotalk": Network.kakaotalk,
      "wechat": Network.wechat,
      "steam": Network.steam,
      "skype": Network.skype,
      "tox": Network.tox,
      "matrix": Network.matrix,
    };
    for (final MapEntry(key: id, value: network) in ids.entries) {
      check(networkOf(id), because: id).equals(network);
    }
  });

  test("only an unknown bridge is called Bridge", () {
    check(networkOf("beeper.com/dummy")).equals(Network.bridge);
    check(networkOf("bridge")).equals(Network.bridge);
  });

  // #146: an on-device bridge's room has no timeline on the server.
  test("a local bridge room says where its messages are", () {
    RoomSummary room(
      String id, {
      String? last,
      String? local,
      bool pinned = false,
    }) => RoomSummary(
      faces: const [],
reactions: true,
      id: id,
      name: id,
      lastMessage: last,
      lastRead: false,
      unread: BigInt.zero,
      previewSettled: true,
      encrypted: true,
      network: local ?? "matrix",
      dmIdentifiers: const [],
      isDirect: true,
      markedUnread: false,
      invite: false,
      isSpace: false,
      isChannel: false,
      isBridgeBot: false,
      favourite: pinned,
      lowPriority: false,
      muted: false,
      archived: false,
      localBridge: local,
    );
    final rows = PeopleBook([], {}, {}, fromRooms: true).inbox("@me:x", [
      room("!a:ba_1.local-gvoice.localhost", local: "gvoice"),
      room("!b:ba_1.local-gvoice.localhost", last: "hi", local: "gvoice"),
      room("!c:beeper.local"),
      room("!d:ba_1.local-gvoice.localhost", local: "gvoice", pinned: true),
    ]);
    final body = {for (final r in rows) r.latest.roomId: r.latest.body};
    check(body).deepEquals({
      "!a:ba_1.local-gvoice.localhost":
          "Google Voice messages are on another device",
      "!b:ba_1.local-gvoice.localhost": "hi",
      "!c:beeper.local": "",
      "!d:ba_1.local-gvoice.localhost":
          "Google Voice messages are on another device",
    });
    // The pins grid shows pinned Chats rows; a pinned local room is one.
    final pinned = rows.singleWhere((r) => r.pinned);
    check((pinned.latest.roomId, pinned.folder))
        .equals(("!d:ba_1.local-gvoice.localhost", Folder.inbox));
    check(rows.every((r) => r.folder == Folder.inbox)).isTrue();
  });

  // Pins follow Beeper's m.favourite order, not recency (Parker, 12-06).
  test("pins keep Beeper's order; unordered pins go last", () {
    RoomSummary room(String id, double? order) => RoomSummary(
      faces: const [],
reactions: true,
      id: id,
      name: id,
      lastRead: false,
      unread: BigInt.zero,
      previewSettled: true,
      encrypted: true,
      network: "matrix",
      dmIdentifiers: const [],
      isDirect: true,
      markedUnread: false,
      invite: false,
      isSpace: false,
      isChannel: false,
      isBridgeBot: false,
      favourite: true,
      lowPriority: false,
      pinOrder: order,
      muted: false,
      archived: false,
    );
    // Newest first, as the inbox lists them.
    final rooms = [
      room("!janet:x", 0.9),
      room("!new:x", null),
      room("!elisha:x", 0.1),
      room("!notes:x", 0.2),
      room("!weather:x", 0.5),
      room("!jeff:x", 0.75),
    ];
    final rows = PeopleBook([], {}, {}, fromRooms: true).inbox("@me:x", rooms);
    final sorted = byPinOrder(rows, {for (final r in rooms) r.id: r});
    check(sorted.map((r) => r.latest.roomId)).deepEquals([
      "!elisha:x",
      "!notes:x",
      "!weather:x",
      "!jeff:x",
      "!janet:x",
      "!new:x",
    ]);
  });

  // Beeper's com.beeper.favourites_order gives listed pins their index in
  // the core; a person merged across networks takes their lowest one.
  test("a merged person's pin sits at its lowest favourites_order index", () {
    RoomSummary room(String id, double? order, {String? tel}) => RoomSummary(
      faces: const [],
reactions: true,
      id: id,
      name: id,
      lastRead: false,
      unread: BigInt.zero,
      previewSettled: true,
      encrypted: true,
      network: "matrix",
      dmIdentifiers: [?tel],
      isDirect: true,
      markedUnread: false,
      invite: false,
      isSpace: false,
      isChannel: false,
      isBridgeBot: false,
      favourite: true,
      lowPriority: false,
      pinOrder: order,
      muted: false,
      archived: false,
    );
    final rooms = [
      room("!homelab:mx.petalcat.dev", 4),
      room("!eli-sms:beeper.local", 6, tel: "tel:+15550100"),
      room("!a:beeper.com", 0),
      room("!new:beeper.local", null),
      room("!eli-gv:ba_1.local-gvoice.localhost", 2, tel: "tel:+15550100"),
      room("!b:beeper.local", 8),
    ];
    final rows = PeopleBook([], {}, {}, fromRooms: true).inbox("@me:x", rooms);
    final sorted = byPinOrder(rows, {for (final r in rooms) r.id: r});
    check(sorted.length, because: "Eli's two rooms are one tile").equals(5);
    check(sorted.map((r) => r.contact.routes.map((x) => x.roomId).toSet()))
        .deepEquals([
          {"!a:beeper.com"},
          {"!eli-sms:beeper.local", "!eli-gv:ba_1.local-gvoice.localhost"},
          {"!homelab:mx.petalcat.dev"},
          {"!b:beeper.local"},
          {"!new:beeper.local"},
        ]);
  });
}
