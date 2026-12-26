import "package:checks/checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:loom_ui_shell/src/features/inbox/domain/pin_order.dart";
import "package:loom_ui_shell/src/features/session/domain/session.dart";

import "people_book.dart";

void main() {
  // m.bridge protocol IDs as the bridges write them: bridgev2's
  // BeeperBridgeType, or the legacy bridges' own protocol ID.
  test("every known bridge protocol names its network", () {
    const Map<String, Network> ids = {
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
      "snapchat": Network.snapchat,
      " Snapchat ": Network.snapchat,
      "snapchatgo": Network.snapchat,
      "mautrix-snapchat": Network.snapchat,
      "go.mau.fi/mautrix-snapchat": Network.snapchat,
      "snap": Network.snapchat,
      "openbubbles": Network.imessage,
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

  // #102: the IDs the bridges' own sources declare today (bridgev2
  // BeeperBridgeType, else NetworkID), read from Beeper's bridge-manager and
  // bridge repos, the mautrix bridges, community bridgev2 bridges and the
  // lab's own. One fixture room each: the right name and the right logo.
  test("a room of every supported bridge shows its network and logo", () {
    const rooms = {
      // Beeper cloud and bbctl (officialBridges) names.
      "whatsapp": ("WhatsApp", "whatsapp.svg"),
      "signal": ("Signal", "signal.svg"),
      "telegram": ("Telegram", "telegram.svg"),
      "gmessages": ("Google Messages", "google-messages.svg"),
      "googlemessages": ("Google Messages", "google-messages.svg"),
      "rcs": ("Google Messages", "google-messages.svg"),
      "sms": ("Google Messages", "google-messages.svg"),
      "androidsms": ("Google Messages", "google-messages.svg"),
      "android-sms": ("Google Messages", "google-messages.svg"),
      "gvoice": ("Google Voice", "google-voice.svg"),
      "googlevoice": ("Google Voice", "google-voice.svg"),
      "googlechat": ("Google Chat", "google-chat.svg"),
      "gchat": ("Google Chat", "google-chat.svg"),
      "hangouts": ("Google Chat", "google-chat.svg"),
      "meta": ("Messenger", "messenger.svg"),
      "facebook": ("Messenger", "messenger.svg"),
      "facebookgo": ("Messenger", "messenger.svg"),
      "instagram": ("Instagram", "instagram.svg"),
      "instagramgo": ("Instagram", "instagram.svg"),
      "discord": ("Discord", "discord.svg"),
      "discordgo": ("Discord", "discord.svg"),
      "slack": ("Slack", "slack.svg"),
      "slackgo": ("Slack", "slack.svg"),
      "twitter": ("X", "x.svg"),
      "bluesky": ("Bluesky", "bluesky.svg"),
      "bsky": ("Bluesky", "bluesky.svg"),
      "linkedin": ("LinkedIn", "linkedin.svg"),
      "imessage": ("iMessage", "imessage.png"),
      "imessagego": ("iMessage", "imessage.png"),
      "imessagecloud": ("iMessage", "imessage.png"),
      "imsgbus": ("iMessage", "imessage.png"),
      // mautrix-imessage says which of its ways to iMessage it uses.
      "imessage-ios": ("iMessage", "imessage.png"),
      "imessage-nosip": ("iMessage", "imessage.png"),
      "imessage-sms": ("iMessage", "imessage.png"),
      "irc": ("IRC", "irc.svg"),
      "heisenbridge": ("IRC", "irc.svg"),
      // Beeper's own bridge repos.
      "groupme": ("GroupMe", "groupme.svg"),
      "github.com/highesttt/matrix-line-messenger": ("LINE", "line.svg"),
      "line": ("LINE", "line.svg"),
      "tumblrdms": ("Tumblr", "tumblr.svg"),
      "tumblr": ("Tumblr", "tumblr.svg"),
      "reddit": ("Reddit", "reddit.svg"),
      // mautrix and community bridges.
      "zulip": ("Zulip", "zulip.svg"),
      "go.mau.fi/mautrix-twilio": ("Twilio", "generic-matrix-bridge.svg"),
      "twilio": ("Twilio", "generic-matrix-bridge.svg"),
      "go.mau.fi/mautrix-teams": ("Microsoft Teams", "teams.svg"),
      "msteams": ("Microsoft Teams", "teams.svg"),
      "teamswork": ("Microsoft Teams", "teams.svg"),
      "snapchat": ("Snapchat", "snapchat.svg"),
      "github.com/beeper/snapchat-bridge": ("Snapchat", "snapchat.svg"),
      "kakaotalk": ("KakaoTalk", "kakaotalk.svg"),
      "github.com/bfdev/mautrix-kakaotalk": ("KakaoTalk", "kakaotalk.svg"),
      "cc.libhwang.kakaobridge": ("KakaoTalk", "kakaotalk.svg"),
      "steam": ("Steam", "steam.svg"),
      "go.shadowdrake.org/steam": ("Steam", "steam.svg"),
      "wechat": ("WeChat", "wechat.svg"),
      "github.com/errordlien/honeycomb-wechat": ("WeChat", "wechat.svg"),
      "viber": ("Viber", "viber.svg"),
      "whatsapp-cloud": ("WhatsApp", "whatsapp.svg"),
      "mattermost": ("Mattermost", "mattermost.svg"),
      "github.com/bostrot/mautrix-mattermost": ("Mattermost", "mattermost.svg"),
      "xmpp": ("XMPP", "xmpp.svg"),
      "github.com/keplersj/mautrix-xmpp": ("XMPP", "xmpp.svg"),
      "simplex": ("SimpleX", "simplex.svg"),
      "zalo": ("Zalo", "zalo.svg"),
      "github.com/httpjamesm/matrix-tiktok": ("TikTok", "tiktok.svg"),
      "github.com/duo/matrix-qq": ("QQ", "qq.svg"),
      "rocketchat-bridge": ("Rocket.Chat", "rocketchat.svg"),
      "skype": ("Skype", "generic-matrix-bridge.svg"),
      "tox": ("Tox", "tox.svg"),
      "matrix": ("Matrix", "matrix.svg"),
    };
    for (final MapEntry(key: id, value: (name, logo)) in rooms.entries) {
      final room = RoomSummary(
        faces: const [],
        reactions: true,
        id: "!${id.hashCode}:loom.test",
        name: "Weekend plans",
        lastRead: false,
        unread: BigInt.zero,
        previewSettled: true,
        encrypted: true,
        network: id,
        dmIdentifiers: const [],
        isDirect: true,
        markedUnread: false,
        invite: false,
        isSpace: false,
        isChannel: false,
        isBridgeBot: false,
        favourite: false,
        lowPriority: false,
        muted: false,
        archived: false,
      );
      final Network network = networkOf(room.network);
      check((network.label, network.badge), because: id).equals((name, logo));
    }
  });

  test("only an unknown bridge is called Bridge", () {
    check(networkOf("beeper.com/dummy")).equals(Network.bridge);
    check(networkOf("bridge")).equals(Network.bridge);
    check(networkOf("github.com/example/matrix-pager")).equals(Network.bridge);
    check(networkOf("sh-unknown")).equals(Network.bridge);
    check(networkOf("")).equals(Network.bridge);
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
      localBridge: local != null,
    );
    final List<ThreadRow> rows = inboxOf("@me:x", [
      room("!a:ba_1.local-gvoice.localhost", local: "gvoice"),
      room("!b:ba_1.local-gvoice.localhost", last: "hi", local: "gvoice"),
      room("!c:beeper.local"),
      room("!d:ba_1.local-gvoice.localhost", local: "gvoice", pinned: true),
    ]);
    final Map<String, String> body = {
      for (final r in rows) r.latest.roomId: r.latest.body,
    };
    check(body).deepEquals({
      "!a:ba_1.local-gvoice.localhost":
          "Google Voice messages are on another device",
      "!b:ba_1.local-gvoice.localhost": "hi",
      "!c:beeper.local": "",
      "!d:ba_1.local-gvoice.localhost":
          "Google Voice messages are on another device",
    });
    // The pins grid shows pinned Chats rows; a pinned local room is one.
    final ThreadRow pinned = rows.singleWhere((r) => r.pinned);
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
    final List<RoomSummary> rooms = [
      room("!janet:x", 0.9),
      room("!new:x", null),
      room("!elisha:x", 0.1),
      room("!notes:x", 0.2),
      room("!weather:x", 0.5),
      room("!theo:x", 0.75),
    ];
    final List<ThreadRow> rows = inboxOf("@me:x", rooms);
    final List<ThreadRow> sorted = byPinOrder(rows, {
      for (final r in rooms) r.id: r,
    });
    check(sorted.map((r) => r.latest.roomId)).deepEquals([
      "!elisha:x",
      "!notes:x",
      "!weather:x",
      "!theo:x",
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
    final List<RoomSummary> rooms = [
      room("!homelab:matrix.example.org", 4),
      room("!emre-sms:beeper.local", 6, tel: "tel:+15550100"),
      room("!a:beeper.com", 0),
      room("!new:beeper.local", null),
      room("!emre-gv:ba_1.local-gvoice.localhost", 2, tel: "tel:+15550100"),
      room("!b:beeper.local", 8),
    ];
    final List<ThreadRow> rows = inboxOf("@me:x", rooms);
    final List<ThreadRow> sorted = byPinOrder(rows, {
      for (final r in rooms) r.id: r,
    });
    check(sorted.length, because: "Emre's two rooms are one tile").equals(5);
    check(sorted.map((r) => r.contact.routes.map((x) => x.roomId).toSet()))
        .deepEquals([
          {"!a:beeper.com"},
          {"!emre-sms:beeper.local", "!emre-gv:ba_1.local-gvoice.localhost"},
          {"!homelab:matrix.example.org"},
          {"!b:beeper.local"},
          {"!new:beeper.local"},
        ]);
  });
}
