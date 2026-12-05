import "package:flutter_test/flutter_test.dart";
import "package:loom_ui_shell/loom.dart";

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
      expect(networkOf(id), network, reason: id);
    }
  });

  test("only an unknown bridge is called Bridge", () {
    expect(networkOf("beeper.com/dummy"), Network.bridge);
    expect(networkOf("bridge"), Network.bridge);
  });
}
