//! Running a Matrix room (#245): who may join, who sees history, its
//! address, people's roles, answering a request to join, and removing or
//! banning someone.
//!
//! Everything here is decided from room state (`m.room.power_levels`,
//! `m.room.member`), never from a display name, and every change checks this
//! account's power, and the other person's membership, in the state as it
//! is when the change is asked for. A bridged room is run on its own
//! network: it offers none of this.
//!
//! The homeserver enforces the real power levels whatever is offered here,
//! so each doubt is settled toward the room being Matrix's own: a wrong
//! "bridged" takes an admin's controls away, while a wrong "Matrix" offers
//! only what the server would allow anyway.

use anyhow::{Context, Result, bail, ensure};
use matrix_sdk::{
    RoomMemberships, RoomState,
    ruma::{
        Int, OwnedRoomAliasId, OwnedRoomId, RoomAliasId, RoomId, UserId,
        api::{client::state::get_state_event_for_key, error::ErrorKind},
        events::{
            MessageLikeEventType, StateEventType,
            room::{
                history_visibility::HistoryVisibility,
                join_rules::{AllowRule, JoinRule, Restricted},
                member::MembershipState,
                power_levels::{RoomPowerLevels, UserPowerLevel},
            },
        },
    },
};

use crate::{
    LoomClient, SdkResult, avatar_source, bridge_accounts, bridge_bot, from_own_bridge,
    made_by_own_local,
    pins::{clean_line, clean_name, name_beside_id, shown_id},
    raw_state, sourced_state,
};

/// The levels the three roles are granted at, as every client does.
const MODERATOR: i32 = 50;
const ADMIN: i32 = 100;

/// The longest reason a removal or ban carries, in characters.
const REASON_MAX: usize = 500;

/// The longest name of a room address, before `:server`.
const ALIAS_NAME_MAX: usize = 100;

/// A space a room can be limited to, for the confirmation: its ID, which
/// is what the rule names, and the name the space gives itself.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RoomSpace {
    pub room_id: String,
    pub name: Option<String>,
}

/// What this account may do in a room, and the room's access settings.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct RoomPowers {
    /// A Matrix room, not a bridge's: the only kind with settings here.
    pub native: bool,
    /// "public", "invite", "knock", "restricted", or the rule's own name
    /// for one Loom doesn't set.
    pub join_rule: String,
    /// The rules this account may switch to; empty without the power.
    /// "knock" and "restricted" need a room version that has them, and
    /// "restricted" a space to restrict to.
    pub join_rule_choices: Vec<String>,
    /// The spaces "restricted" would let in: the ones the room's rule
    /// already names, or the spaces it verifiably belongs to. To be shown,
    /// by ID, before the rule is set, and handed back to `set_join_rule`.
    pub restricted_spaces: Vec<RoomSpace>,
    /// "shared", "invited", "joined" or "world_readable".
    pub history_visibility: String,
    pub can_set_history: bool,
    /// The room's main address (`#name:server`).
    pub alias: Option<String>,
    pub can_set_alias: bool,
    /// May send messages, so may edit its own.
    pub can_edit: bool,
    pub can_delete_own: bool,
    /// May delete other people's messages. Never in a bridged room.
    pub can_delete_others: bool,
    /// May lift a ban.
    pub can_unban: bool,
}

/// Someone in a room, asking to join it or banned from it, and what this
/// account may do to them.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RoomPerson {
    /// The membership event's state key: who this is, whatever they are
    /// called.
    pub user_id: String,
    pub name: String,
    /// A source for `media_bytes`.
    pub avatar: Option<String>,
    /// "join", "invite", "knock" (asking to join) or "ban".
    pub membership: String,
    /// "owner" (a creator no one can demote), "admin", "moderator" or
    /// "member": from the room's power levels and its version's rules.
    pub role: String,
    /// Why they were banned, or why they ask to join, when either says. It
    /// is whatever its writer typed, as one cleaned line.
    pub reason: Option<String>,
    /// The roles this account may give them, other than the one they have.
    pub roles: Vec<String>,
    pub can_kick: bool,
    pub can_ban: bool,
    pub can_unban: bool,
    /// They ask to join, and this account may let them in.
    pub can_accept: bool,
    /// They ask to join, and this account may turn them down.
    pub can_decline: bool,
    /// The membership event this was read from: someone who asks again asks
    /// with another one.
    pub event_id: Option<String>,
    /// This account itself.
    pub me: bool,
    /// On this account's own entry: nobody else in the room is at its
    /// level or above, so a role it gives up no one can give back.
    pub only_admin: bool,
}

fn role_of(level: UserPowerLevel) -> &'static str {
    match level {
        UserPowerLevel::Infinite => "owner",
        UserPowerLevel::Int(l) if l >= Int::from(ADMIN) => "admin",
        UserPowerLevel::Int(l) if l >= Int::from(MODERATOR) => "moderator",
        _ => "member",
    }
}

/// The level a role is granted at here: a member gets the room's default.
fn level_of(role: &str, levels: &RoomPowerLevels) -> Result<Int> {
    Ok(match role {
        "member" => levels.users_default,
        "moderator" => Int::from(MODERATOR),
        "admin" => Int::from(ADMIN),
        other => bail!("unknown role {other}"),
    })
}

/// The roles `me` may give `them`: never one above its own level, and not
/// the one they have. Empty when it may not change their level at all.
fn grantable(levels: &RoomPowerLevels, me: &UserId, them: &UserId) -> Vec<String> {
    if !levels.user_can_change_user_power_level(me, them) {
        return Vec::new();
    }
    let mine = levels.for_user(me);
    let theirs = role_of(levels.for_user(them));
    ["member", "moderator", "admin"]
        .into_iter()
        .filter(|role| {
            *role != theirs && level_of(role, levels).is_ok_and(|l| UserPowerLevel::Int(l) <= mine)
        })
        .map(str::to_owned)
        .collect()
}

fn join_rule_name(rule: &JoinRule) -> String {
    match rule {
        JoinRule::Public => "public".into(),
        JoinRule::Invite => "invite".into(),
        JoinRule::Knock => "knock".into(),
        JoinRule::Restricted(_) => "restricted".into(),
        other => other.as_str().to_owned(),
    }
}

fn history_name(v: &HistoryVisibility) -> String {
    v.as_str().to_owned()
}

/// A room address as typed: `#name:server`, or just the name. It is made
/// on this account's `server`, the only one that will register it, and
/// spelled with lowercase letters, digits, `-`, `_` and `.` alone: nothing
/// that reads as another address.
fn typed_alias(text: &str, server: &str) -> Result<OwnedRoomAliasId> {
    let text = text.trim();
    let text = text.strip_prefix('#').unwrap_or(text);
    let (name, on) = match text.split_once(':') {
        Some((name, on)) => (name, Some(on)),
        None => (text, None),
    };
    ensure!(
        on.is_none_or(|on| on == server),
        "an address is made on your own server, {server}"
    );
    ensure!(!name.is_empty(), "an address needs a name");
    ensure!(
        name.len() <= ALIAS_NAME_MAX,
        "an address is at most {ALIAS_NAME_MAX} characters"
    );
    ensure!(
        name.chars()
            .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || matches!(c, '-' | '_' | '.')),
        "an address uses lowercase letters, numbers, - _ and . only"
    );
    Ok(RoomAliasId::parse(format!("#{name}:{server}"))?)
}

/// A reason as typed, as plain text, or None for an empty one.
pub(crate) fn given(reason: Option<&str>) -> Result<Option<String>> {
    // Too long is refused below rather than cut.
    let Some(reason) = reason
        .map(|r| clean_line(r, usize::MAX))
        .filter(|r| !r.is_empty())
    else {
        return Ok(None);
    };
    ensure!(
        reason.chars().count() <= REASON_MAX,
        "a reason is at most {REASON_MAX} characters"
    );
    Ok(Some(reason))
}

/// Whether a bridge runs this room, decided only from what a member can't
/// make up: this account's own on-device bridge made it, or a bridge state event
/// (`m.bridge` and its older names) from a sender to believe. A sender is
/// believed when it is one of this account's own bridges, whose bot is in
/// the room; or
/// when it lives on the server of the bot it names or may send that state
/// now, and it outranks this account. Nobody at this account's level or
/// below can take its controls away by claiming a bridge, and
/// profile fields, which anyone writes on their own member event, say
/// nothing here.
async fn bridged(
    room: &matrix_sdk::Room,
    accounts: &serde_json::Value,
    levels: &RoomPowerLevels,
) -> bool {
    if made_by_own_local(room, accounts).await.unwrap_or(false) {
        return true;
    }
    let mine = levels.for_user(room.own_user_id());
    for kind in ["m.bridge", "uk.half-shot.bridge", "com.beeper.bridge"] {
        for event in raw_state(room, kind).await {
            if event["content"].as_object().is_none_or(|c| c.is_empty()) {
                continue;
            }
            let Some(sender) = event["sender"].as_str().and_then(|s| UserId::parse(s).ok()) else {
                continue;
            };
            let bot = bridge_bot(&event);
            // Beeper's bridge servers hold only its bridges, and the
            // bridge's name is in this account's own data.
            if from_own_bridge(room, accounts, &event).await {
                return true;
            }
            let vouched =
                bot.is_some() || levels.user_can_send_state(&sender, StateEventType::from(kind));
            if vouched && levels.for_user(&sender) > mine {
                return true;
            }
        }
    }
    false
}

/// Whether nothing at all says that a bridge has to do with this room, for a
/// change that can never be undone. [`bridged`] settles doubt toward Matrix,
/// since the server refuses what a wrong guess offers; no server refuses an
/// admin who encrypts a room its bridge then can't read. So here any claim
/// of a bridge counts, whoever made it: in the room's state, or by anyone in
/// the room or invited to it ([`of_a_bridge`], [`bridge_bot_name`]). What
/// can't be read, and a
/// room whose people are not all known, is an error, not a no.
pub(crate) async fn never_bridged(room: &matrix_sdk::Room) -> Result<bool> {
    Ok(matches!(bridge_signs(room).await?, BridgeSigns::None))
}

/// What says that a bridge has to do with a room.
pub(crate) enum BridgeSigns {
    None,
    /// Only the ID of someone in it, which is this one: a guess.
    Name(String),
    Claim,
}

/// See [`never_bridged`].
pub(crate) async fn bridge_signs(room: &matrix_sdk::Room) -> Result<BridgeSigns> {
    ensure!(
        room.are_members_synced(),
        "not everyone in this room is known"
    );
    for kind in ["m.bridge", "uk.half-shot.bridge", "com.beeper.bridge"] {
        let claims = sourced_state(room, kind).await?;
        if claims
            .iter()
            .any(|(e, _)| e["content"].as_object().is_some_and(|c| !c.is_empty()))
        {
            return Ok(BridgeSigns::Claim);
        }
    }
    let mut signs = BridgeSigns::None;
    for (member, _) in &sourced_state(room, "m.room.member").await? {
        if !matches!(
            member["content"]["membership"].as_str(),
            Some("join" | "invite")
        ) || member["state_key"] == room.own_user_id().as_str()
        {
            continue;
        }
        if of_a_bridge(member) {
            return Ok(BridgeSigns::Claim);
        }
        let id = member["state_key"].as_str().unwrap_or_default();
        let name = id.strip_prefix('@').and_then(|id| id.split_once(':'));
        if name.is_some_and(|(name, _)| bridge_bot_name(name)) {
            // The same one each time.
            signs = match signs {
                BridgeSigns::Name(first) if first.as_str() <= id => BridgeSigns::Name(first),
                _ => BridgeSigns::Name(id.to_owned()),
            };
        }
    }
    Ok(signs)
}

/// The networks bridges are run for, as their bots' IDs name them.
#[rustfmt::skip]
const NETWORKS: &[&str] = &[
    "androidsms", "bluebubbles", "bluesky", "bsky", "discord", "discordgo", "facebook",
    "facebookgo", "gchat", "gmessages", "googlechat", "googlemessages", "googlevoice",
    "groupme", "gvoice", "hangouts", "imessage", "imessagego", "instagram", "instagramgo",
    "irc", "jabber", "kakaotalk", "line", "linkedin", "mattermost", "messenger", "meta",
    "msteams", "openbubbles", "qq", "rcs", "reddit", "rocketchat", "signal", "signalgo",
    "simplex", "skype", "slack", "slackgo", "sms", "snapchat", "steam", "teams",
    "telegram", "telegramgo", "tiktok", "tox", "tumblr", "twilio", "twitter", "viber",
    "wechat", "whatsapp", "xmpp", "zalo", "zulip",
];

/// Whether anything about someone's member event says they are a bridge's:
/// they claim it themselves, or they live where only bridges do.
fn of_a_bridge(member: &serde_json::Value) -> bool {
    let claims = member["content"].as_object().is_some_and(|content| {
        content.iter().any(|(key, value)| {
            key.starts_with("com.beeper.bridge.")
                && !(value.is_null() || *value == false || *value == "")
        })
    });
    let Some((_, server)) = member["state_key"]
        .as_str()
        .and_then(|id| id.strip_prefix('@')?.split_once(':'))
    else {
        return claims;
    };
    claims || bridge_server(server)
}

/// Whether `id` is one that only a bridge's user has, or that a bridge's bot
/// goes by, which is a guess: [`bridge_bot_name`]. Nothing its owner says of
/// itself counts.
pub(crate) fn bridge_id(id: &str) -> bool {
    id.strip_prefix('@')
        .and_then(|id| id.split_once(':'))
        .is_some_and(|(name, server)| bridge_server(server) || bridge_bot_name(name))
}

/// Whether only bridges live on `server`.
fn bridge_server(server: &str) -> bool {
    server == "beeper.local"
        // An on-device bridge's own server.
        || (server.ends_with(".localhost") && server.contains(".local-"))
}

/// Whether the localpart `name` is one a bridge's bot goes by:
/// `whatsappbot`, `sh-whatsappbot`, `_discord_bot`, `telegram-bridge`,
/// `_slackpuppet_bot`, `slackbridgebot`, or `bridge`, `bridgebot`,
/// `matterbridge`, `hookshot` and `_bifrost_bot` without a network.
/// The bot of anything else, such as `weatherbot`, is not. This is a guess, as
/// such a bot says nothing else about itself: a wrong one costs an offer to
/// encrypt, and missing one costs the bridge.
fn bridge_bot_name(name: &str) -> bool {
    let name = name.to_ascii_lowercase();
    // One of several has a number after it.
    let name = name.trim_end_matches(|c: char| !c.is_ascii_alphabetic());
    // Alone it is a bridge's; `golden-gate-bridge` need not be.
    if name.trim_start_matches(|c: char| !c.is_ascii_alphanumeric()) == "bridge" {
        return true;
    }
    let bot = name.strip_suffix("bot");
    let bridge = name.strip_suffix("bridge");
    bot.or(bridge)
        .unwrap_or(name)
        .split(|c: char| !c.is_ascii_alphanumeric())
        .chain(name.split(|c: char| !c.is_ascii_alphanumeric()))
        .any(|word| {
            matches!(
                word,
                "heisenbridge" | "matterbridge" | "appservice" | "hookshot"
            ) || (bot.is_some() && matches!(word, "bridge" | "bifrost"))
                || word
                    .strip_suffix("puppet")
                    .or_else(|| word.strip_suffix("bridge"))
                    .is_some_and(|network| NETWORKS.contains(&network))
                || ((bot.is_some() || bridge.is_some())
                    && NETWORKS
                        .iter()
                        // A short name is part of too many words: `online`.
                        .any(|n| word == *n || (n.len() >= 6 && word.contains(n))))
        })
}

impl LoomClient {
    /// A room and whether it is Matrix's own: not a bridge's portal.
    pub(crate) async fn room_kind(&self, room_id: &str) -> Result<(matrix_sdk::Room, bool)> {
        let room = self.room(room_id)?;
        let accounts = bridge_accounts(&self.client).await;
        let levels = room.power_levels_or_default().await;
        let native = !bridged(&room, &accounts, &levels).await;
        Ok((room, native))
    }

    /// A Matrix room to change, with its power levels as they are now: read
    /// again for every change, so a level given or taken since the screen
    /// was drawn decides.
    pub(crate) async fn moderated(
        &self,
        room_id: &str,
    ) -> Result<(matrix_sdk::Room, RoomPowerLevels)> {
        let (room, native) = self.room_kind(room_id).await?;
        ensure!(native, "a bridged room is run on its own network");
        // An invite's state is whatever the inviter's server sent.
        ensure!(
            room.state() == RoomState::Joined,
            "you are not in this room"
        );
        let levels = room.power_levels().await.sdk()?;
        Ok((room, levels))
    }

    /// `user`'s membership in `room`, from the room's member state.
    async fn membership(
        &self,
        room: &matrix_sdk::Room,
        user: &UserId,
    ) -> Result<Option<MembershipState>> {
        Ok(room
            .get_member(user)
            .await
            .sdk()?
            .map(|m| m.membership().clone()))
    }

    /// Whether `parent` is a space `room` belongs to, by the spec's rule
    /// for believing an `m.space.parent`: the space lists the room with a
    /// non-empty `m.space.child`, or whoever named the parent could list it
    /// there. Anyone with state power in the room can name any space, so
    /// the claim alone opens nothing.
    async fn is_parent(
        &self,
        room: &matrix_sdk::Room,
        parent: &matrix_sdk::Room,
        claimed_by: Option<&str>,
    ) -> bool {
        let listed = raw_state(parent, "m.space.child").await.iter().any(|e| {
            e["state_key"].as_str() == Some(room.room_id().as_str())
                && e["content"]["via"]
                    .as_array()
                    .is_some_and(|v| !v.is_empty())
        });
        if listed {
            return true;
        }
        let Some(sender) = claimed_by.and_then(|s| UserId::parse(s).ok()) else {
            return false;
        };
        parent
            .power_levels()
            .await
            .is_ok_and(|levels| levels.user_can_send_state(&sender, StateEventType::SpaceChild))
    }

    /// The spaces a restricted room lets in: the ones its rule already
    /// names, or the spaces the room verifiably belongs to (see
    /// [`Self::is_parent`]). A parent this account is not in can't be
    /// checked, so it is left out.
    async fn restricted_to(&self, room: &matrix_sdk::Room) -> Vec<RoomSpace> {
        let space = |id: &RoomId| RoomSpace {
            room_id: id.to_string(),
            name: self
                .client
                .get_room(id)
                .and_then(|r| r.name())
                .and_then(|n| clean_name(&n)),
        };
        if let Some(JoinRule::Restricted(r) | JoinRule::KnockRestricted(r)) = room.join_rule() {
            let rooms: Vec<_> = r
                .allow
                .iter()
                .filter_map(|a| match a {
                    AllowRule::RoomMembership(m) => Some(space(&m.room_id)),
                    _ => None,
                })
                .collect();
            if !rooms.is_empty() {
                return rooms;
            }
        }
        let mut spaces = Vec::<RoomSpace>::new();
        for claim in raw_state(room, "m.space.parent").await {
            if claim["content"]["via"]
                .as_array()
                .is_none_or(|v| v.is_empty())
            {
                continue;
            }
            let Some(id) = claim["state_key"]
                .as_str()
                .and_then(|k| k.parse::<OwnedRoomId>().ok())
            else {
                continue;
            };
            let Some(parent) = self
                .client
                .get_room(&id)
                .filter(|p| p.state() == RoomState::Joined)
            else {
                continue;
            };
            if self
                .is_parent(room, &parent, claim["sender"].as_str())
                .await
                && spaces.iter().all(|s| s.room_id != id.as_str())
            {
                spaces.push(space(&id));
            }
        }
        spaces
    }

    /// What this account may do in a room, from the room's power levels.
    /// A room whose levels aren't known yet allows what a member may do,
    /// and a room this account is only invited to, nothing.
    pub async fn room_powers(&self, room_id: &str) -> Result<RoomPowers> {
        let (room, native) = self.room_kind(room_id).await?;
        let me = room.own_user_id();
        let levels = room.power_levels_or_default().await;
        let run = native && room.state() == RoomState::Joined;
        let state = |kind: StateEventType| run && levels.user_can_send_state(me, kind);
        let rules = room.clone_info().room_version_rules_or_default();
        let mut join_rule_choices = Vec::new();
        let mut restricted_spaces = Vec::new();
        if state(StateEventType::RoomJoinRules) {
            join_rule_choices.extend(["invite".to_owned(), "public".to_owned()]);
            if rules.authorization.knocking {
                join_rule_choices.push("knock".to_owned());
            }
            if rules.authorization.restricted_join_rule {
                restricted_spaces = self.restricted_to(&room).await;
                if !restricted_spaces.is_empty() {
                    join_rule_choices.push("restricted".to_owned());
                }
            }
        }
        let message = if room.encryption_state().is_encrypted() {
            MessageLikeEventType::RoomEncrypted
        } else {
            MessageLikeEventType::RoomMessage
        };
        Ok(RoomPowers {
            native,
            join_rule: room
                .join_rule()
                .as_ref()
                .map_or_else(|| "invite".into(), join_rule_name),
            join_rule_choices,
            restricted_spaces,
            history_visibility: history_name(&room.history_visibility_or_default()),
            can_set_history: state(StateEventType::RoomHistoryVisibility),
            alias: room.canonical_alias().map(|a| a.to_string()),
            can_set_alias: state(StateEventType::RoomCanonicalAlias),
            can_edit: levels.user_can_send_message(me, message),
            can_delete_own: levels.user_can_redact_own_event(me),
            can_delete_others: run
                && levels.user_can_redact_own_event(me)
                && levels.user_can_redact_event_of_other(me),
            can_unban: run && levels.user_can_unban(me),
        })
    }

    /// Stops an edit or a deletion the room's power levels don't allow,
    /// before it is queued. A room whose levels aren't known is left to the
    /// server.
    pub(crate) async fn ensure_may_change(
        &self,
        room_id: &str,
        own: bool,
        delete: bool,
    ) -> Result<()> {
        let (room, native) = self.room_kind(room_id).await?;
        if room.power_levels().await.is_err() {
            return Ok(());
        }
        let powers = self.room_powers(room_id).await?;
        match (delete, own) {
            (false, _) => ensure!(powers.can_edit, "this room does not let you send messages"),
            (true, true) => ensure!(
                powers.can_delete_own,
                "this room does not let you delete messages"
            ),
            // A bridge decides for its own network what a redaction does.
            (true, false) => ensure!(
                !native || powers.can_delete_others,
                "this room does not let you delete other people's messages"
            ),
        }
        Ok(())
    }

    /// Everyone joined, invited, asking to join or banned in a Matrix room,
    /// with their role and what this account may do to them: highest role
    /// first, then by name. This account is listed too. Who is banned or
    /// asking comes from the room's member state alone. Someone asking is
    /// not in the room: they can only be let in or turned down.
    pub async fn moderated_people(&self, room_id: &str) -> Result<Vec<RoomPerson>> {
        let (room, native) = self.room_kind(room_id).await?;
        ensure!(native, "a bridged room is run on its own network");
        ensure!(
            room.state() == RoomState::Joined,
            "you are not in this room"
        );
        if !room.are_members_synced() {
            room.sync_members().await.sdk()?;
        }
        let levels = room.power_levels_or_default().await;
        let me = room.own_user_id();
        let mine = levels.for_user(me);
        let members = room
            .members_no_sync(
                RoomMemberships::JOIN
                    | RoomMemberships::INVITE
                    | RoomMemberships::KNOCK
                    | RoomMemberships::BAN,
            )
            .await
            .sdk()?;
        // Whoever could give this account a role back, were it to give
        // its own up.
        let rivalled = members.iter().any(|m| {
            m.user_id() != me
                && *m.membership() == MembershipState::Join
                && levels.for_user(m.user_id()) >= mine
        });
        let mut people: Vec<(UserPowerLevel, RoomPerson)> = members
            .iter()
            .map(|m| {
                let them = m.user_id();
                let other = them != me;
                let banned = *m.membership() == MembershipState::Ban;
                let asking = *m.membership() == MembershipState::Knock;
                let here = !banned && !asking;
                let level = levels.for_user(them);
                let person = RoomPerson {
                    user_id: them.to_string(),
                    // Cleaned like any name a stranger picks; one that is
                    // empty or poses as another Matrix ID gives way to
                    // the person's own ID.
                    name: m
                        .display_name()
                        .and_then(|n| name_beside_id(n, them))
                        .unwrap_or_else(|| shown_id(them.as_str())),
                    // Only Matrix media: nothing is fetched from anywhere
                    // else a profile points.
                    avatar: m
                        .avatar_url()
                        .filter(|url| url.is_valid())
                        .and_then(avatar_source),
                    membership: m.membership().to_string(),
                    role: role_of(level).to_owned(),
                    reason: m
                        .event()
                        .reason()
                        .map(|r| clean_line(r, REASON_MAX))
                        .filter(|r| !here && !r.is_empty()),
                    roles: if here {
                        grantable(&levels, me, them)
                    } else {
                        Vec::new()
                    },
                    can_kick: other && here && levels.user_can_kick_user(me, them),
                    can_ban: other && here && levels.user_can_ban_user(me, them),
                    can_unban: banned && levels.user_can_unban_user(me, them),
                    can_accept: other && asking && levels.user_can_invite(me),
                    can_decline: other && asking && levels.user_can_kick_user(me, them),
                    event_id: m.event().event_id().map(ToString::to_string),
                    me: !other,
                    only_admin: !other && !rivalled,
                };
                (level, person)
            })
            .collect();
        people.sort_by(|(la, a), (lb, b)| {
            lb.cmp(la)
                .then_with(|| a.name.to_lowercase().cmp(&b.name.to_lowercase()))
                .then_with(|| a.user_id.cmp(&b.user_id))
        });
        Ok(people.into_iter().map(|(_, p)| p).collect())
    }

    /// Sets who may join: "public", "invite", "knock" or "restricted" (to
    /// members of `spaces`). `spaces` is what the person was shown and
    /// agreed to, from [`RoomPowers::restricted_spaces`]: each must still be
    /// a space the room can be limited to, and no other is added.
    pub async fn set_join_rule(&self, room_id: &str, rule: &str, spaces: &[String]) -> Result<()> {
        let (room, levels) = self.moderated(room_id).await?;
        ensure!(
            levels.user_can_send_state(room.own_user_id(), StateEventType::RoomJoinRules),
            "you can't change who may join this room"
        );
        let rules = room.clone_info().room_version_rules_or_default();
        let new = match rule {
            "public" => JoinRule::Public,
            "invite" => JoinRule::Invite,
            "knock" => {
                ensure!(
                    rules.authorization.knocking,
                    "this room is too old for asking to join"
                );
                JoinRule::Knock
            }
            "restricted" => {
                ensure!(
                    rules.authorization.restricted_join_rule,
                    "this room is too old to be limited to a space"
                );
                ensure!(!spaces.is_empty(), "this room is in no space");
                let known = self.restricted_to(&room).await;
                let mut allow = Vec::<OwnedRoomId>::new();
                for space in spaces {
                    ensure!(
                        known.iter().any(|k| &k.room_id == space),
                        "this room is no longer known to be in {space}"
                    );
                    let id: OwnedRoomId = space.parse()?;
                    if !allow.contains(&id) {
                        allow.push(id);
                    }
                }
                JoinRule::Restricted(Restricted::new(
                    allow.into_iter().map(AllowRule::room_membership).collect(),
                ))
            }
            other => bail!("unknown join rule {other}"),
        };
        room.privacy_settings().update_join_rule(new).await.sdk()
    }

    /// Sets who may read history: "shared", "invited", "joined" or
    /// "world_readable".
    pub async fn set_history_visibility(&self, room_id: &str, visibility: &str) -> Result<()> {
        let (room, levels) = self.moderated(room_id).await?;
        ensure!(
            levels.user_can_send_state(room.own_user_id(), StateEventType::RoomHistoryVisibility),
            "you can't change who may read this room's history"
        );
        let new = match visibility {
            "shared" => HistoryVisibility::Shared,
            "invited" => HistoryVisibility::Invited,
            "joined" => HistoryVisibility::Joined,
            "world_readable" => HistoryVisibility::WorldReadable,
            other => bail!("unknown history visibility {other}"),
        };
        room.privacy_settings()
            .update_room_history_visibility(new)
            .await
            .sdk()
    }

    /// Sets the room's main address, registering it first, or with None
    /// removes it. `alias` is `#name:server` or just the name; it goes on
    /// this account's server (see [`typed_alias`]). The address is in the
    /// server's directory, leading to this room, before the room's state
    /// names it. The address the room had on this account's server is
    /// given up, so it no longer leads here. Returns the address now set.
    pub async fn set_room_alias(
        &self,
        room_id: &str,
        alias: Option<&str>,
    ) -> Result<Option<String>> {
        let (room, levels) = self.moderated(room_id).await?;
        let me = room.own_user_id();
        ensure!(
            levels.user_can_send_state(me, StateEventType::RoomCanonicalAlias),
            "you can't change this room's address"
        );
        let old = room.canonical_alias();
        let typed = alias.map(str::trim).filter(|a| !a.is_empty());
        // The address it has is kept as it is, however it is spelled.
        if let (Some(typed), Some(old)) = (typed, &old)
            && typed.strip_prefix('#').unwrap_or(typed) == &old.as_str()[1..]
        {
            return Ok(Some(old.to_string()));
        }
        let new = typed
            .map(|a| typed_alias(a, me.server_name().as_str()))
            .transpose()?;
        if new == old {
            return Ok(old.map(|a| a.to_string()));
        }
        let privacy = room.privacy_settings();
        if let Some(new) = &new
            && !privacy
                .publish_room_alias_in_room_directory(new)
                .await
                .sdk()?
        {
            let taken = self.client.resolve_room_alias(new).await.sdk()?;
            ensure!(
                taken.room_id == room.room_id(),
                "{new} is another room's address"
            );
        }
        // Only an address that leads here is this room's to give up: its
        // state could name one that belongs to another room.
        let given_up = match old.filter(|o| o.server_name() == me.server_name()) {
            Some(old) => match self.client.resolve_room_alias(&old).await {
                Ok(found) if found.room_id == room.room_id() => Some(old),
                _ => None,
            },
            None => None,
        };
        // The room stops naming it at all before the directory lets it go:
        // whoever registers it next must not be named by this room.
        let others = room
            .alt_aliases()
            .into_iter()
            .filter(|a| Some(a) != new.as_ref() && Some(a) != given_up.as_ref())
            .collect();
        privacy
            .update_canonical_alias(new.clone(), others)
            .await
            .sdk()?;
        if let Some(old) = given_up
            && let Err(e) = self.client.remove_room_alias(&old).await
        {
            tracing::warn!("old room address kept: {e}");
        }
        Ok(new.map(|a| a.to_string()))
    }

    /// Gives someone a role: "member", "moderator" or "admin". Never one
    /// above this account's own level, and never to someone at or above
    /// it, other than itself.
    pub async fn set_role(&self, room_id: &str, user_id: &str, role: &str) -> Result<()> {
        let (room, levels) = self.moderated(room_id).await?;
        let them = UserId::parse(user_id.trim())?;
        ensure!(
            grantable(&levels, room.own_user_id(), &them)
                .iter()
                .any(|r| r == role),
            "you can't make {them} a {role} here"
        );
        let level = level_of(role, &levels)?;
        // A role is only given to someone who is here; one left behind by
        // someone who is not can still be taken away.
        ensure!(
            UserPowerLevel::from(level) <= levels.for_user(&them)
                || matches!(
                    self.membership(&room, &them).await?,
                    Some(MembershipState::Join | MembershipState::Invite)
                ),
            "{them} is not in this room"
        );
        room.update_power_levels(vec![(&them, level)]).await.sdk()?;
        Ok(())
    }

    /// Lets in someone who asks to join, by inviting them. An invite can
    /// hand over the keys to what was said before, so it goes only to
    /// someone the server says is still asking: false, with nothing sent,
    /// when they are not.
    pub async fn accept_knock(&self, room_id: &str, user_id: &str) -> Result<bool> {
        let (room, levels) = self.moderated(room_id).await?;
        let (me, them) = (room.own_user_id(), UserId::parse(user_id.trim())?);
        ensure!(
            me != them && levels.user_can_invite(me),
            "you can't let {them} into this room"
        );
        if !self.asking(&room, &them).await? {
            return Ok(false);
        }
        room.invite_user_by_id(&them).await.sdk()?;
        Ok(true)
    }

    /// Turns down someone who asks to join; they may ask again. It is a
    /// kick, which on someone let in meanwhile would remove them, so it is
    /// only sent while the server says they are still asking: false when
    /// they are not.
    pub async fn decline_knock(
        &self,
        room_id: &str,
        user_id: &str,
        reason: Option<&str>,
    ) -> Result<bool> {
        let (room, levels) = self.moderated(room_id).await?;
        let (me, them) = (room.own_user_id(), UserId::parse(user_id.trim())?);
        let reason = given(reason)?;
        ensure!(
            me != them && levels.user_can_kick_user(me, &them),
            "you can't turn down {them} in this room"
        );
        if !self.asking(&room, &them).await? {
            return Ok(false);
        }
        room.kick_user(&them, reason.as_deref()).await.sdk()?;
        Ok(true)
    }

    /// Whether someone still asks to join: they may have given up, or been
    /// answered by someone else. Read from the server, since this device
    /// may not have heard yet.
    async fn asking(&self, room: &matrix_sdk::Room, user: &UserId) -> Result<bool> {
        let member = self
            .server_state(room, StateEventType::RoomMember, user.as_str())
            .await?;
        Ok(member["membership"] == MembershipState::Knock.as_str())
    }

    /// The content of one of the room's state events as its server has it
    /// now; null when it has none. Only the server's own word for that
    /// counts: a 404 from anything in between is an error.
    pub(crate) async fn server_state(
        &self,
        room: &matrix_sdk::Room,
        kind: StateEventType,
        key: &str,
    ) -> Result<serde_json::Value> {
        let request = get_state_event_for_key::v3::Request::new(
            room.room_id().to_owned(),
            kind,
            key.to_owned(),
        );
        match self.client.send(request).await {
            Ok(response) => Ok(response.into_content().deserialize_as_unchecked()?),
            Err(e) if matches!(e.client_api_error_kind(), Some(ErrorKind::NotFound)) => {
                Ok(serde_json::Value::Null)
            }
            Err(e) => Err(e).sdk(),
        }
    }

    /// Removes someone who is in the room or invited to it; they can come
    /// back if the room lets them. A kick is a leave, which on someone
    /// banned would lift the ban, so they are left to [`Self::unban`].
    pub async fn kick(&self, room_id: &str, user_id: &str, reason: Option<&str>) -> Result<()> {
        let (room, levels) = self.moderated(room_id).await?;
        let (me, them) = (room.own_user_id(), UserId::parse(user_id.trim())?);
        let reason = given(reason)?;
        ensure!(
            me != them && levels.user_can_kick_user(me, &them),
            "you can't remove {them} from this room"
        );
        ensure!(
            matches!(
                self.membership(&room, &them).await?,
                Some(MembershipState::Join | MembershipState::Invite | MembershipState::Knock)
            ),
            "{them} is not in this room"
        );
        room.kick_user(&them, reason.as_deref()).await.sdk()
    }

    /// Removes someone and keeps them out until the ban is lifted.
    pub async fn ban(&self, room_id: &str, user_id: &str, reason: Option<&str>) -> Result<()> {
        let (room, levels) = self.moderated(room_id).await?;
        let (me, them) = (room.own_user_id(), UserId::parse(user_id.trim())?);
        let reason = given(reason)?;
        ensure!(
            me != them && levels.user_can_ban_user(me, &them),
            "you can't ban {them} from this room"
        );
        room.ban_user(&them, reason.as_deref()).await.sdk()
    }

    /// Lifts a ban the room's member state holds. They are not brought
    /// back or invited: they may join or be invited again.
    pub async fn unban(&self, room_id: &str, user_id: &str) -> Result<()> {
        let (room, levels) = self.moderated(room_id).await?;
        let them = UserId::parse(user_id.trim())?;
        ensure!(
            levels.user_can_unban_user(room.own_user_id(), &them),
            "you can't lift bans in this room"
        );
        ensure!(
            self.membership(&room, &them).await? == Some(MembershipState::Ban),
            "{them} is not banned from this room"
        );
        room.unban_user(&them, None)
            .await
            .sdk()
            .context("the ban was not lifted")
    }
}

#[cfg(all(test, not(target_family = "wasm")))]
mod tests {
    use std::sync::{Arc, Mutex};

    use matrix_sdk::{Client, test_utils::mocks::MatrixMockServer};
    use serde_json::{Value, json};
    use wiremock::{
        Mock, Request, ResponseTemplate,
        matchers::{method, path_regex},
    };

    use super::*;

    const ROOM: &str = "!den:loom.test";
    const ADA: &str = "@ada:loom.test";
    const BRAM: &str = "@bram:loom.test";
    const CLEO: &str = "@cleo:loom.test";
    const DOV: &str = "@dov:loom.test";

    type Bodies = Arc<Mutex<Vec<(String, Value)>>>;

    fn state_by(sender: &str, kind: &str, key: &str, content: Value) -> Value {
        json!({
            "type": kind, "state_key": key, "content": content,
            "sender": sender, "origin_server_ts": 1,
            "event_id": format!("${kind}-{}-{sender}", key.trim_start_matches('@')),
        })
    }

    fn state(kind: &str, key: &str, content: Value) -> Value {
        state_by(ADA, kind, key, content)
    }

    fn member(user: &str, name: &str, membership: &str) -> Value {
        state(
            "m.room.member",
            user,
            json!({"membership": membership, "displayname": name}),
        )
    }

    /// A version 11 room made by Ada (100), with this account at
    /// `my_level`, Bram a moderator, Cleo a member and Dov banned.
    async fn room(my_level: i64, extra: Vec<Value>) -> (MatrixMockServer, Client, LoomClient) {
        rooms(my_level, extra, vec![]).await
    }

    /// The same room, with `others` synced beside it.
    async fn rooms(
        my_level: i64,
        extra: Vec<Value>,
        others: Vec<(&str, Value)>,
    ) -> (MatrixMockServer, Client, LoomClient) {
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_string();
        let mut events = vec![
            state(
                "m.room.create",
                "",
                json!({"room_version": "11", "creator": ADA}),
            ),
            state(
                "m.room.power_levels",
                "",
                json!({
                    "users": {ADA: 100, BRAM: 50, me.clone(): my_level},
                    "users_default": 0, "events_default": 0, "state_default": 50,
                    "ban": 50, "kick": 50, "redact": 50, "invite": 0,
                    "events": {"m.room.power_levels": 100},
                }),
            ),
            state("m.room.join_rules", "", json!({"join_rule": "invite"})),
            state(
                "m.room.history_visibility",
                "",
                json!({"history_visibility": "shared"}),
            ),
            member(ADA, "Ada", "join"),
            member(BRAM, "Bram", "join"),
            member(CLEO, "Cleo", "join"),
            member(&me, "Me", "join"),
            state(
                "m.room.member",
                DOV,
                json!({"membership": "ban", "displayname": "Dov", "reason": "spam"}),
            ),
        ];
        events.extend(extra);
        let (server, loom) = synced(server, client.clone(), events, others).await;
        (server, client, loom)
    }

    /// Syncs the room with `events` as its state, and `others` beside it.
    async fn synced(
        server: MatrixMockServer,
        client: Client,
        events: Vec<Value>,
        others: Vec<(&str, Value)>,
    ) -> (MatrixMockServer, LoomClient) {
        Mock::given(method("GET"))
            .and(path_regex("/members$"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({"chunk": events})))
            .mount(server.server())
            .await;
        let mut joined = serde_json::Map::new();
        joined.insert(ROOM.to_owned(), json!({"state": {"events": events}}));
        joined.extend(others.into_iter().map(|(id, room)| (id.to_owned(), room)));
        server
            .mock_sync()
            .respond_with_code_and_json(200, json!({"next_batch": "s1", "rooms": {"join": joined}}))
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        let loom = LoomClient::new(client.clone(), std::env::temp_dir());
        (server, loom)
    }

    /// Accepts every write the tests make and keeps each path and body.
    async fn writes(server: &MatrixMockServer) -> Bodies {
        let bodies = Bodies::default();
        for (verb, at, answer) in [
            ("PUT", "/state/", json!({"event_id": "$sent"})),
            ("POST", "/(kick|ban|unban|invite)$", json!({})),
            ("PUT", "/directory/room/", json!({})),
            ("DELETE", "/directory/room/", json!({})),
        ] {
            let seen = bodies.clone();
            Mock::given(method(verb))
                .and(path_regex(at))
                .respond_with(move |req: &Request| {
                    seen.lock().unwrap().push((
                        req.url.path().to_owned(),
                        req.body_json().unwrap_or(Value::Null),
                    ));
                    ResponseTemplate::new(200).set_body_json(answer.clone())
                })
                .mount(server.server())
                .await;
        }
        bodies
    }

    fn sent(bodies: &Bodies) -> Vec<(String, Value)> {
        bodies.lock().unwrap().clone()
    }

    fn person<'a>(people: &'a [RoomPerson], id: &str) -> &'a RoomPerson {
        people.iter().find(|p| p.user_id == id).unwrap()
    }

    #[tokio::test]
    async fn a_member_may_change_nothing() {
        let (server, _, loom) = room(0, vec![]).await;
        let bodies = writes(&server).await;
        let powers = loom.room_powers(ROOM).await.unwrap();
        assert!(powers.native);
        assert_eq!(powers.join_rule, "invite");
        assert_eq!(powers.history_visibility, "shared");
        assert!(powers.join_rule_choices.is_empty());
        assert!(!powers.can_set_history && !powers.can_set_alias);
        assert!(powers.can_edit && powers.can_delete_own);
        assert!(!powers.can_delete_others && !powers.can_unban);
        let people = loom.moderated_people(ROOM).await.unwrap();
        assert!(
            people
                .iter()
                .all(|p| !p.can_kick && !p.can_ban && !p.can_unban && p.roles.is_empty())
        );
        // The core refuses too, without asking the server.
        assert!(loom.set_join_rule(ROOM, "public", &[]).await.is_err());
        assert!(loom.set_history_visibility(ROOM, "joined").await.is_err());
        assert!(loom.set_room_alias(ROOM, Some("den")).await.is_err());
        assert!(loom.set_role(ROOM, CLEO, "moderator").await.is_err());
        assert!(loom.kick(ROOM, CLEO, None).await.is_err());
        assert!(loom.ban(ROOM, CLEO, None).await.is_err());
        assert!(loom.unban(ROOM, DOV).await.is_err());
        assert!(loom.ensure_may_change(ROOM, false, true).await.is_err());
        assert!(loom.ensure_may_change(ROOM, true, true).await.is_ok());
        assert!(loom.ensure_may_change(ROOM, true, false).await.is_ok());
        assert_eq!(sent(&bodies), vec![]);
    }

    const FERN: &str = "@fern:far.test";

    /// Fern asks to join, giving a reason that would turn the words after
    /// it around.
    fn knock(user: &str) -> Value {
        state_by(
            user,
            "m.room.member",
            user,
            json!({"membership": "knock", "displayname": "Fern\u{202e}",
                "reason": "I walk\n\u{202e}there\u{0} too"}),
        )
    }

    /// Who may invite and remove people, with this account at `mine`.
    fn needs(me: &str, mine: i64, invite: i64, kick: i64) -> Value {
        state(
            "m.room.power_levels",
            "",
            json!({"users": {ADA: 100, me: mine}, "invite": invite, "kick": kick}),
        )
    }

    /// The server's own word on `user`'s membership, or none.
    async fn server_says(server: &MatrixMockServer, user: &str, membership: Option<&str>) {
        let answer = match membership {
            Some(m) => ResponseTemplate::new(200).set_body_json(json!({"membership": m})),
            None => ResponseTemplate::new(404)
                .set_body_json(json!({"errcode": "M_NOT_FOUND", "error": "none"})),
        };
        let name = user.trim_start_matches('@').split(':').next().unwrap();
        Mock::given(method("GET"))
            .and(path_regex(format!("/state/m.room.member/.*{name}")))
            .respond_with(answer)
            .mount(server.server())
            .await;
    }

    #[tokio::test]
    async fn someone_asking_to_join_is_listed_with_their_id_and_reason() {
        let (_server, _, loom) = room(100, vec![knock(FERN)]).await;
        let people = loom.moderated_people(ROOM).await.unwrap();
        let fern = person(&people, FERN);
        assert_eq!(fern.membership, "knock");
        assert_eq!(fern.user_id, FERN);
        assert_eq!(fern.name, "Fern");
        assert_eq!(fern.reason.as_deref(), Some("I walk there too"));
        assert!(fern.can_accept && fern.can_decline);
        assert!(fern.event_id.is_some());
        // They are not in the room: there is no role to give them and
        // nothing to remove them from.
        assert!(fern.roles.is_empty());
        assert!(!fern.can_kick && !fern.can_ban && !fern.can_unban);
        // Nobody else is asking.
        assert!(
            people
                .iter()
                .all(|p| p.user_id == FERN || (!p.can_accept && !p.can_decline))
        );
    }

    #[tokio::test]
    async fn someone_asking_to_join_cannot_pose_as_another_id() {
        let mut posing = knock(FERN);
        posing["content"]["displayname"] = json!("@ada:loom.test");
        let (_server, _, loom) = room(100, vec![posing]).await;
        let people = loom.moderated_people(ROOM).await.unwrap();
        assert_eq!(person(&people, FERN).name, FERN);
    }

    #[tokio::test]
    async fn letting_someone_in_invites_them_and_turning_them_down_removes_the_request() {
        let (server, _, loom) = room(50, vec![knock(FERN)]).await;
        server_says(&server, FERN, Some("knock")).await;
        let bodies = writes(&server).await;
        assert!(loom.accept_knock(ROOM, FERN).await.unwrap());
        assert!(
            loom.decline_knock(ROOM, FERN, Some("full\u{202e}"))
                .await
                .unwrap()
        );
        assert!(loom.decline_knock(ROOM, FERN, None).await.unwrap());
        let sent = sent(&bodies);
        assert_eq!(sent.len(), 3, "{sent:?}");
        assert!(sent[0].0.ends_with("/invite"));
        assert_eq!(sent[0].1, json!({"user_id": FERN}));
        assert!(sent[1].0.ends_with("/kick"));
        assert_eq!(sent[1].1, json!({"user_id": FERN, "reason": "full"}));
        assert_eq!(sent[2].1, json!({"user_id": FERN}));
    }

    #[tokio::test]
    async fn each_answer_to_a_request_needs_its_own_power() {
        for (invite, kick) in [(50, 50), (0, 50), (50, 0)] {
            let me = "@example:localhost";
            let levels = needs(me, 25, invite, kick);
            let (server, client, loom) = room(0, vec![levels, knock(FERN)]).await;
            assert_eq!(client.user_id().unwrap(), me);
            server_says(&server, FERN, Some("knock")).await;
            let bodies = writes(&server).await;
            let people = loom.moderated_people(ROOM).await.unwrap();
            let fern = person(&people, FERN);
            assert_eq!(fern.can_accept, invite == 0);
            assert_eq!(fern.can_decline, kick == 0);
            // The core decides again, whatever a screen offered.
            assert_eq!(loom.accept_knock(ROOM, FERN).await.is_ok(), invite == 0);
            assert_eq!(
                loom.decline_knock(ROOM, FERN, None).await.is_ok(),
                kick == 0
            );
            let calls = usize::from(invite == 0) + usize::from(kick == 0);
            assert_eq!(sent(&bodies).len(), calls);
        }
    }

    /// Declining is a kick, and accepting can hand over keys: neither may
    /// reach someone whose request is over, though this device still shows
    /// it.
    #[tokio::test]
    async fn an_answer_to_a_request_that_is_over_is_not_sent() {
        for now in [
            Some("join"),
            Some("invite"),
            Some("leave"),
            Some("ban"),
            None,
        ] {
            let (server, _, loom) = room(100, vec![knock(FERN)]).await;
            server_says(&server, FERN, now).await;
            let bodies = writes(&server).await;
            // Told apart from an answer that failed.
            assert!(
                matches!(loom.accept_knock(ROOM, FERN).await, Ok(false)),
                "{now:?}"
            );
            assert!(
                matches!(loom.decline_knock(ROOM, FERN, None).await, Ok(false)),
                "{now:?}"
            );
            assert_eq!(sent(&bodies), vec![], "{now:?}");
        }
    }

    #[tokio::test]
    async fn a_proxys_404_does_not_say_that_a_request_is_over() {
        let (server, _, loom) = room(100, vec![knock(FERN)]).await;
        Mock::given(method("GET"))
            .and(path_regex("/state/m.room.member/"))
            .respond_with(ResponseTemplate::new(404).set_body_string("<h1>Not here</h1>"))
            .mount(server.server())
            .await;
        let bodies = writes(&server).await;
        assert!(loom.accept_knock(ROOM, FERN).await.is_err());
        assert!(loom.decline_knock(ROOM, FERN, None).await.is_err());
        assert_eq!(sent(&bodies), vec![]);
    }

    #[tokio::test]
    async fn requests_in_a_bridged_room_are_not_answered_here() {
        let bridge = state(
            "m.bridge",
            "net.example.chat",
            json!({"protocol": {"id": "examplechat"}, "bridgebot": "@chatbot:loom.test"}),
        );
        let (server, _, loom) = room(50, vec![bridge, knock(FERN)]).await;
        server_says(&server, FERN, Some("knock")).await;
        let bodies = writes(&server).await;
        assert!(loom.moderated_people(ROOM).await.is_err());
        assert!(loom.accept_knock(ROOM, FERN).await.is_err());
        assert!(loom.decline_knock(ROOM, FERN, None).await.is_err());
        assert_eq!(sent(&bodies), vec![]);
    }

    #[tokio::test]
    async fn a_member_cannot_pose_as_someone_else_by_name() {
        for (name, shown) in [
            (ADA, CLEO),
            ("\u{202e}\u{200f}", CLEO),
            ("Cleo\u{202e}\nadmin", "Cleo"),
        ] {
            let (_server, _, loom) = room(50, vec![member(CLEO, name, "join")]).await;
            let people = loom.moderated_people(ROOM).await.unwrap();
            let got = &person(&people, CLEO).name;
            assert!(got.starts_with(shown), "{name:?} gave {got:?}");
            assert!(
                !got.contains(['\u{202e}', '\u{200f}', '\n']),
                "{name:?} gave {got:?}"
            );
        }
        // Without a name, an ID that hides something shows that it does.
        let odd = "@cl\u{200b}eo:loom.test";
        let (_server, _, loom) = room(50, vec![member(odd, "\u{3164}", "join")]).await;
        let people = loom.moderated_people(ROOM).await.unwrap();
        assert_eq!(person(&people, odd).name, r"@cl\u{200b}eo:loom.test");
    }

    #[tokio::test]
    async fn a_moderator_removes_people_below_them_only() {
        let (server, client, loom) = room(50, vec![]).await;
        let bodies = writes(&server).await;
        let me = client.user_id().unwrap().to_string();
        let powers = loom.room_powers(ROOM).await.unwrap();
        assert!(powers.can_delete_others && powers.can_unban);
        assert_eq!(powers.join_rule_choices, ["invite", "public", "knock"]);
        assert!(loom.ensure_may_change(ROOM, false, true).await.is_ok());

        let people = loom.moderated_people(ROOM).await.unwrap();
        let order: Vec<_> = people.iter().map(|p| p.name.as_str()).collect();
        assert_eq!(order, ["Ada", "Bram", "Me", "Cleo", "Dov"]);
        assert_eq!(person(&people, ADA).role, "admin");
        assert_eq!(person(&people, BRAM).role, "moderator");
        assert_eq!(person(&people, CLEO).role, "member");
        let cleo = person(&people, CLEO);
        assert!(cleo.can_kick && cleo.can_ban);
        // Roles need level 100 here.
        assert!(cleo.roles.is_empty());
        for id in [ADA, BRAM, me.as_str()] {
            let p = person(&people, id);
            assert!(!p.can_kick && !p.can_ban, "{id}");
        }
        let dov = person(&people, DOV);
        assert_eq!(dov.membership, "ban");
        assert_eq!(dov.reason.as_deref(), Some("spam"));
        assert!(dov.can_unban && !dov.can_kick && !dov.can_ban);

        assert!(loom.kick(ROOM, BRAM, None).await.is_err());
        assert!(loom.ban(ROOM, ADA, None).await.is_err());
        assert!(loom.kick(ROOM, &me, None).await.is_err());
        loom.kick(ROOM, CLEO, Some("  ")).await.unwrap();
        loom.ban(ROOM, CLEO, Some(" off topic ")).await.unwrap();
        loom.unban(ROOM, DOV).await.unwrap();
        let sent = sent(&bodies);
        assert_eq!(sent.len(), 3);
        assert!(sent[0].0.ends_with("/kick"));
        assert_eq!(sent[0].1, json!({"user_id": CLEO}));
        assert!(sent[1].0.ends_with("/ban"));
        assert_eq!(sent[1].1, json!({"user_id": CLEO, "reason": "off topic"}));
        assert!(sent[2].0.ends_with("/unban"));
        assert_eq!(sent[2].1["user_id"], DOV);
    }

    #[tokio::test]
    async fn an_admin_sets_access_and_roles() {
        let (server, client, loom) = room(100, vec![]).await;
        let bodies = writes(&server).await;
        let me = client.user_id().unwrap().to_string();
        let powers = loom.room_powers(ROOM).await.unwrap();
        assert!(powers.can_set_history && powers.can_set_alias);

        loom.set_join_rule(ROOM, "knock", &[]).await.unwrap();
        loom.set_history_visibility(ROOM, "joined").await.unwrap();
        assert!(loom.set_join_rule(ROOM, "anyone", &[]).await.is_err());
        // In no space, so there is nothing to restrict it to.
        assert!(loom.set_join_rule(ROOM, "restricted", &[]).await.is_err());

        let people = loom.moderated_people(ROOM).await.unwrap();
        assert_eq!(person(&people, CLEO).roles, ["moderator", "admin"]);
        assert_eq!(person(&people, BRAM).roles, ["member", "admin"]);
        // An equal can't be demoted; this account can step down.
        assert!(person(&people, ADA).roles.is_empty());
        assert_eq!(person(&people, &me).roles, ["member", "moderator"]);
        assert!(loom.set_role(ROOM, ADA, "member").await.is_err());
        assert!(loom.set_role(ROOM, CLEO, "owner").await.is_err());
        loom.set_role(ROOM, CLEO, "moderator").await.unwrap();
        loom.set_role(ROOM, BRAM, "member").await.unwrap();

        let sent = sent(&bodies);
        assert_eq!(sent.len(), 4);
        assert!(sent[0].0.contains("/state/m.room.join_rules"));
        assert_eq!(sent[0].1, json!({"join_rule": "knock"}));
        assert!(sent[1].0.contains("/state/m.room.history_visibility"));
        assert_eq!(sent[1].1, json!({"history_visibility": "joined"}));
        assert!(sent[2].0.contains("/state/m.room.power_levels"));
        assert_eq!(sent[2].1["users"][CLEO], 50);
        assert_eq!(sent[2].1["users"][ADA], 100);
        // The rest of the event is sent back as it was.
        assert_eq!(sent[2].1["events"]["m.room.power_levels"], 100);
        assert_eq!(sent[3].1["users"].get(BRAM), None);
    }

    /// A space this account is in, named `name` and run by Ada (Bram may
    /// send nothing there), holding `extra` state.
    fn space(name: &str, extra: Vec<Value>) -> Value {
        let mut events = vec![
            state(
                "m.room.create",
                "",
                json!({"room_version": "11", "creator": ADA, "type": "m.space"}),
            ),
            state("m.room.name", "", json!({"name": name})),
            state(
                "m.room.power_levels",
                "",
                json!({"users": {ADA: 100}, "state_default": 50}),
            ),
        ];
        events.extend(extra);
        other_room(events)
    }

    fn claim(sender: &str, space: &str) -> Value {
        state_by(
            sender,
            "m.space.parent",
            space,
            json!({"via": ["loom.test"]}),
        )
    }

    #[tokio::test]
    async fn a_room_in_a_space_can_be_limited_to_it() {
        // Bram names two spaces. The first lists this room as a child; the
        // second was named by Ada, who could list it there.
        let child = state("m.space.child", ROOM, json!({"via": ["loom.test"]}));
        let (server, _, loom) = rooms(
            100,
            vec![
                claim(BRAM, "!club:loom.test"),
                claim(ADA, "!guild:loom.test"),
            ],
            vec![
                ("!club:loom.test", space("Club\u{202e}", vec![child])),
                ("!guild:loom.test", space("Guild", vec![])),
            ],
        )
        .await;
        let bodies = writes(&server).await;
        let powers = loom.room_powers(ROOM).await.unwrap();
        assert!(powers.join_rule_choices.contains(&"restricted".to_owned()));
        // What the confirmation shows: each space's ID, and its name as
        // plain text.
        let mut spaces = powers.restricted_spaces.clone();
        spaces.sort_by(|a, b| a.room_id.cmp(&b.room_id));
        assert_eq!(
            spaces,
            [
                RoomSpace {
                    room_id: "!club:loom.test".into(),
                    name: Some("Club".into())
                },
                RoomSpace {
                    room_id: "!guild:loom.test".into(),
                    name: Some("Guild".into())
                },
            ]
        );
        // Nothing is sent without the spaces that were agreed to, or for
        // one the room isn't known to be in.
        assert!(loom.set_join_rule(ROOM, "restricted", &[]).await.is_err());
        assert!(
            loom.set_join_rule(ROOM, "restricted", &["!other:loom.test".into()])
                .await
                .is_err()
        );
        assert_eq!(sent(&bodies), vec![]);
        loom.set_join_rule(ROOM, "restricted", &["!club:loom.test".into()])
            .await
            .unwrap();
        assert_eq!(
            sent(&bodies)[0].1,
            json!({
                "join_rule": "restricted",
                "allow": [{"type": "m.room_membership", "room_id": "!club:loom.test"}],
            })
        );
    }

    #[tokio::test]
    async fn a_child_listing_without_servers_is_a_removed_one() {
        // An `m.space.child` with no `via` is how a space drops a room.
        let dropped = state("m.space.child", ROOM, json!({}));
        let (_server, _, loom) = rooms(
            100,
            vec![claim(BRAM, "!club:loom.test")],
            vec![("!club:loom.test", space("Club", vec![dropped]))],
        )
        .await;
        let powers = loom.room_powers(ROOM).await.unwrap();
        assert_eq!(powers.restricted_spaces, []);
        assert!(!powers.join_rule_choices.contains(&"restricted".to_owned()));
    }

    #[tokio::test]
    async fn the_spaces_a_rule_already_names_are_the_ones_shown() {
        let rule = state(
            "m.room.join_rules",
            "",
            json!({
                "join_rule": "knock_restricted",
                "allow": [{"type": "m.room_membership", "room_id": "!far:far.test"}],
            }),
        );
        let (server, _, loom) = room(100, vec![rule]).await;
        let bodies = writes(&server).await;
        let powers = loom.room_powers(ROOM).await.unwrap();
        assert_eq!(powers.join_rule, "knock_restricted");
        assert_eq!(
            powers.restricted_spaces,
            [RoomSpace {
                room_id: "!far:far.test".into(),
                name: None
            }]
        );
        loom.set_join_rule(ROOM, "restricted", &["!far:far.test".into()])
            .await
            .unwrap();
        assert_eq!(sent(&bodies)[0].1["allow"][0]["room_id"], "!far:far.test");
    }

    #[tokio::test]
    async fn stepping_down_alone_is_marked_as_final() {
        // Ada is at this account's level: she could give the role back.
        let (_server, client, loom) = room(100, vec![]).await;
        let me = client.user_id().unwrap().to_string();
        let people = loom.moderated_people(ROOM).await.unwrap();
        let mine = person(&people, &me);
        assert!(mine.me && !mine.only_admin);
        assert!(people.iter().all(|p| p.me == (p.user_id == me)));
        assert!(people.iter().all(|p| !p.only_admin));

        // Here nobody is: Ada left, and Bram is below.
        let left = state_by(BRAM, "m.room.member", ADA, json!({"membership": "leave"}));
        let (_server, client, loom) = room(100, vec![left]).await;
        let me = client.user_id().unwrap().to_string();
        let people = loom.moderated_people(ROOM).await.unwrap();
        let mine = person(&people, &me);
        assert!(mine.me && mine.only_admin);
        assert_eq!(mine.roles, ["member", "moderator"]);
        assert!(people.iter().all(|p| p.me || !p.only_admin));
    }

    #[tokio::test]
    async fn this_accounts_own_bridge_is_believed_whatever_the_levels() {
        // A portal of this account's own Beeper bridge, where it holds
        // more power than the bot that wrote the bridge state.
        let bot = "@examplechatbot:beeper.local";
        assert!(!powers_beside_a_bridge(bot, "join").await.native);
        assert!(
            !powers_beside_a_bridge("@examplechat_7:beeper.local", "join")
                .await
                .native
        );
        // Someone else's user on the same server who names that bot, or
        // the bridge of a bot that is not in the room, takes nothing away.
        assert!(
            powers_beside_a_bridge("@othernet_7:beeper.local", "join")
                .await
                .native
        );
        assert!(powers_beside_a_bridge(bot, "leave").await.native);
    }

    /// What this account, an admin, may do in a room where `sender` says
    /// its own bridge runs it, whose bot's membership is `there`.
    async fn powers_beside_a_bridge(sender: &str, there: &str) -> RoomPowers {
        let bot = "@examplechatbot:beeper.local";
        let bridge = state_by(
            sender,
            "m.bridge",
            "net.example.chat",
            json!({"protocol": {"id": "examplechat"}, "bridgebot": bot}),
        );
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_string();
        let events = vec![
            state_by(
                &me,
                "m.room.create",
                "",
                json!({"room_version": "11", "creator": me}),
            ),
            state_by(
                &me,
                "m.room.power_levels",
                "",
                json!({"users": {me.clone(): 100, bot: 50}}),
            ),
            member(&me, "Me", "join"),
            member(bot, "examplechat bridge bot", there),
            bridge,
        ];
        Mock::given(method("GET"))
            .and(path_regex("/members$"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({"chunk": events})))
            .mount(server.server())
            .await;
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({
                    "next_batch": "s1",
                    "account_data": {"events": [{
                        "type": "com.beeper.bridge_state",
                        "content": {"bridges": {"examplechat": {"bridgeState": {}}}},
                    }]},
                    "rooms": {"join": {ROOM: {"state": {"events": events}}}},
                }),
            )
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        let loom = LoomClient::new(client.clone(), std::env::temp_dir());
        let powers = loom.room_powers(ROOM).await.unwrap();
        assert_eq!(powers.native, powers.can_set_history);
        assert_eq!(powers.native, powers.can_unban);
        powers
    }

    #[tokio::test]
    async fn an_address_is_registered_then_set() {
        let (server, _, loom) = room(100, vec![]).await;
        let bodies = writes(&server).await;
        server
            .mock_room_directory_resolve_alias()
            .not_found()
            .mount()
            .await;
        assert!(loom.set_room_alias(ROOM, Some("the den")).await.is_err());
        let set = loom.set_room_alias(ROOM, Some(" den ")).await.unwrap();
        let server_name = loom.client.user_id().unwrap().server_name().to_string();
        let alias = format!("#den:{server_name}");
        assert_eq!(set.as_deref(), Some(alias.as_str()));
        let sent = sent(&bodies);
        assert_eq!(sent.len(), 2);
        assert!(sent[0].0.contains("/directory/room/"));
        assert_eq!(sent[0].1, json!({"room_id": ROOM}));
        assert!(sent[1].0.contains("/state/m.room.canonical_alias"));
        assert_eq!(sent[1].1["alias"], alias);
    }

    #[tokio::test]
    async fn another_rooms_address_is_refused() {
        let (server, _, loom) = room(100, vec![]).await;
        let bodies = writes(&server).await;
        server
            .mock_room_directory_resolve_alias()
            .ok("!elsewhere:loom.test", vec![])
            .mount()
            .await;
        assert!(loom.set_room_alias(ROOM, Some("den")).await.is_err());
        assert_eq!(sent(&bodies), vec![]);
    }

    #[tokio::test]
    async fn a_bridged_room_has_no_settings() {
        let bridge = state(
            "m.bridge",
            "net.example.chat",
            json!({"protocol": {"id": "examplechat"}, "bridgebot": "@chatbot:loom.test"}),
        );
        let (server, _, loom) = room(50, vec![bridge]).await;
        let bodies = writes(&server).await;
        let powers = loom.room_powers(ROOM).await.unwrap();
        assert!(!powers.native);
        assert!(powers.join_rule_choices.is_empty());
        assert!(!powers.can_set_history && !powers.can_set_alias);
        assert!(!powers.can_delete_others && !powers.can_unban);
        assert!(powers.can_edit && powers.can_delete_own);
        assert!(loom.moderated_people(ROOM).await.is_err());
        assert!(loom.set_join_rule(ROOM, "public", &[]).await.is_err());
        assert!(loom.kick(ROOM, CLEO, None).await.is_err());
        assert!(loom.ban(ROOM, CLEO, None).await.is_err());
        assert!(loom.set_role(ROOM, CLEO, "admin").await.is_err());
        assert_eq!(sent(&bodies), vec![]);
    }

    /// A room this account is in besides the one under test.
    fn other_room(events: Vec<Value>) -> Value {
        json!({"state": {"events": events}})
    }

    #[tokio::test]
    async fn a_members_profile_cannot_make_a_room_look_bridged() {
        // Anyone writes their own member event, whatever their power.
        let ghost = state_by(
            "@eve:loom.test",
            "m.room.member",
            "@eve:loom.test",
            json!({
                "membership": "join", "displayname": "Eve",
                "com.beeper.bridge.service": "examplechat",
                "com.beeper.bridge.is_bridge_bot": true,
            }),
        );
        let (server, _, loom) = room(100, vec![ghost]).await;
        let bodies = writes(&server).await;
        let powers = loom.room_powers(ROOM).await.unwrap();
        assert!(powers.native);
        assert!(powers.can_unban && powers.can_delete_others);
        loom.ban(ROOM, "@eve:loom.test", None).await.unwrap();
        assert_eq!(sent(&bodies).len(), 1);
    }

    #[tokio::test]
    async fn bridge_state_from_someone_this_account_outranks_hides_nothing() {
        // Bram is a moderator: he may send state, and names himself a bot.
        for sender in [BRAM, CLEO] {
            let bridge = state_by(
                sender,
                "m.bridge",
                "net.example.chat",
                json!({"protocol": {"id": "examplechat"}, "bridgebot": sender}),
            );
            let (server, _, loom) = room(100, vec![bridge]).await;
            let bodies = writes(&server).await;
            let powers = loom.room_powers(ROOM).await.unwrap();
            assert!(powers.native, "{sender}");
            assert!(powers.can_unban && powers.can_set_history, "{sender}");
            loom.ban(ROOM, sender, None).await.unwrap();
            assert_eq!(sent(&bodies).len(), 1, "{sender}");
        }
    }

    #[tokio::test]
    async fn an_equal_or_a_rooms_id_cannot_make_it_look_bridged() {
        // Ada is an admin as this account is, and names herself a bot.
        let bridge = state(
            "m.bridge",
            "net.example.chat",
            json!({"protocol": {"id": "examplechat"}, "bridgebot": ADA}),
        );
        let (_server, _, loom) = room(100, vec![bridge]).await;
        assert!(loom.room_powers(ROOM).await.unwrap().native);

        // Whoever makes a room picks its ID.
        const SHAPED: &str = "!den:ba_ab12.local-examplechat.localhost";
        let made = state(
            "m.room.create",
            "",
            json!({"room_version": "11", "creator": ADA}),
        );
        let (_server, _, loom) = rooms(100, vec![], vec![(SHAPED, other_room(vec![made]))]).await;
        assert!(loom.room_powers(SHAPED).await.unwrap().native);
    }

    #[tokio::test]
    async fn a_role_is_only_given_to_someone_in_the_room() {
        const GONE: &str = "@gone:loom.test";
        let left = state_by(GONE, "m.room.member", GONE, json!({"membership": "leave"}));
        let (server, _, loom) = room(100, vec![left]).await;
        let bodies = writes(&server).await;
        for them in [GONE, DOV, "@never:loom.test"] {
            assert!(
                loom.set_role(ROOM, them, "moderator").await.is_err(),
                "{them}"
            );
        }
        assert_eq!(sent(&bodies), vec![]);
        // One left behind can be taken away.
        let left = state_by(BRAM, "m.room.member", BRAM, json!({"membership": "leave"}));
        let (server, _, loom) = room(100, vec![left]).await;
        let bodies = writes(&server).await;
        loom.set_role(ROOM, BRAM, "member").await.unwrap();
        assert_eq!(sent(&bodies).len(), 1);
    }

    #[tokio::test]
    async fn bridge_state_without_a_sender_who_could_send_it_is_ignored() {
        // Cleo has no power to send state and is not on the bot's server.
        let bridge = state_by(
            CLEO,
            "m.bridge",
            "net.example.chat",
            json!({"protocol": {"id": "examplechat"}, "bridgebot": "@chatbot:far.test"}),
        );
        let (_server, _, loom) = room(0, vec![bridge]).await;
        assert!(loom.room_powers(ROOM).await.unwrap().native);
    }

    #[tokio::test]
    async fn a_parent_nobody_vouches_for_is_not_a_space_to_restrict_to() {
        // Bram names a space this room is not in: one this account doesn't
        // know, and one that neither lists this room nor gives Bram the
        // power to list it.
        let (server, _, loom) = rooms(
            100,
            vec![
                claim(BRAM, "!unknown:far.test"),
                claim(BRAM, "!club:loom.test"),
            ],
            vec![("!club:loom.test", space("Club", vec![]))],
        )
        .await;
        let bodies = writes(&server).await;
        let powers = loom.room_powers(ROOM).await.unwrap();
        assert!(!powers.join_rule_choices.contains(&"restricted".to_owned()));
        assert_eq!(powers.restricted_spaces, []);
        for space in ["!unknown:far.test", "!club:loom.test"] {
            assert!(
                loom.set_join_rule(ROOM, "restricted", &[space.into()])
                    .await
                    .is_err()
            );
        }
        assert_eq!(sent(&bodies), vec![]);
    }

    #[tokio::test]
    async fn removing_and_unbanning_follow_membership() {
        let (server, _, loom) = room(100, vec![]).await;
        let bodies = writes(&server).await;
        // A kick is a leave: on a banned person it would lift the ban.
        assert!(loom.kick(ROOM, DOV, None).await.is_err());
        // Nobody who isn't banned is "unbanned" out of the room.
        assert!(loom.unban(ROOM, CLEO).await.is_err());
        assert!(loom.kick(ROOM, "@nobody:loom.test", None).await.is_err());
        assert!(loom.unban(ROOM, "@nobody:loom.test").await.is_err());
        assert_eq!(sent(&bodies), vec![]);
    }

    #[tokio::test]
    async fn a_reason_is_plain_and_short() {
        let (server, _, loom) = room(100, vec![]).await;
        let bodies = writes(&server).await;
        let long = "x".repeat(501);
        assert!(loom.ban(ROOM, CLEO, Some(&long)).await.is_err());
        assert!(loom.kick(ROOM, CLEO, Some(&long)).await.is_err());
        assert_eq!(sent(&bodies), vec![]);
        loom.kick(ROOM, CLEO, Some("spam\n\u{202e}again\u{0}"))
            .await
            .unwrap();
        assert_eq!(sent(&bodies)[0].1["reason"], "spam again");
    }

    #[tokio::test]
    async fn an_address_is_on_this_server_and_plainly_spelled() {
        let (server, _, loom) = room(100, vec![]).await;
        let bodies = writes(&server).await;
        server
            .mock_room_directory_resolve_alias()
            .not_found()
            .mount()
            .await;
        for bad in [
            "den:elsewhere.test",
            "Den",
            "d\u{435}n",
            "de\u{202e}n",
            "den!",
            "#",
            &"d".repeat(120),
        ] {
            assert!(loom.set_room_alias(ROOM, Some(bad)).await.is_err(), "{bad}");
        }
        assert_eq!(sent(&bodies), vec![]);
        let server_name = loom.client.user_id().unwrap().server_name().to_string();
        let full = format!("#the-den_2.0:{server_name}");
        let set = loom.set_room_alias(ROOM, Some(&full)).await.unwrap();
        assert_eq!(set.as_deref(), Some(full.as_str()));
    }

    #[tokio::test]
    async fn an_address_given_up_is_no_longer_named_by_the_room() {
        let old = state(
            "m.room.canonical_alias",
            "",
            json!({"alias": "#lobby:localhost",
                   "alt_aliases": ["#lobby:localhost", "#hall:far.test"]}),
        );
        let (server, _, loom) = room(100, vec![old]).await;
        let bodies = writes(&server).await;
        Mock::given(method("GET"))
            .and(path_regex("/directory/room/%23lobby"))
            .respond_with(
                ResponseTemplate::new(200).set_body_json(json!({"room_id": ROOM, "servers": []})),
            )
            .mount(server.server())
            .await;
        server
            .mock_room_directory_resolve_alias()
            .not_found()
            .mount()
            .await;
        loom.set_room_alias(ROOM, Some("den")).await.unwrap();
        let sent = sent(&bodies);
        let (_server, named) = sent
            .iter()
            .find(|(path, _)| path.contains("/state/m.room.canonical_alias"))
            .unwrap();
        assert_eq!(named["alias"], "#den:localhost");
        assert_eq!(named["alt_aliases"], json!(["#hall:far.test"]));
    }

    #[tokio::test]
    async fn an_old_address_that_leads_elsewhere_is_left_alone() {
        // The room's state names an address on this server that is another
        // room's: giving it up would take it from that room.
        let server_name = "localhost";
        let old = state(
            "m.room.canonical_alias",
            "",
            json!({"alias": format!("#lobby:{server_name}")}),
        );
        let (server, _, loom) = room(100, vec![old]).await;
        assert_eq!(
            loom.client.user_id().unwrap().server_name().as_str(),
            server_name
        );
        let bodies = writes(&server).await;
        Mock::given(method("GET"))
            .and(path_regex("/directory/room/%23lobby"))
            .respond_with(
                ResponseTemplate::new(200)
                    .set_body_json(json!({"room_id": "!elsewhere:loom.test", "servers": []})),
            )
            .mount(server.server())
            .await;
        server
            .mock_room_directory_resolve_alias()
            .not_found()
            .mount()
            .await;
        loom.set_room_alias(ROOM, Some("den")).await.unwrap();
        let sent = sent(&bodies);
        assert!(
            sent.iter().all(|(path, _)| !path.contains("lobby")),
            "{sent:?}"
        );
        assert_eq!(sent.len(), 2);
    }

    #[tokio::test]
    async fn a_photo_that_is_not_matrix_media_is_not_offered() {
        let eve = state_by(
            "@eve:loom.test",
            "m.room.member",
            "@eve:loom.test",
            json!({
                "membership": "join", "displayname": "Eve",
                "avatar_url": "https://tracker.example/eve.png",
            }),
        );
        let (_server, _, loom) = room(0, vec![eve]).await;
        let people = loom.moderated_people(ROOM).await.unwrap();
        assert_eq!(person(&people, "@eve:loom.test").avatar, None);
    }

    /// A version 12 room: Ada created it, so she is in no `users` list.
    fn v12(me: &str, my_level: i64) -> Vec<Value> {
        vec![
            state("m.room.create", "", json!({"room_version": "12"})),
            state(
                "m.room.power_levels",
                "",
                json!({
                    "users": {BRAM: 50, me: my_level},
                    "users_default": 0, "events_default": 0, "state_default": 50,
                    "ban": 50, "kick": 50, "redact": 50, "invite": 0,
                    "events": {"m.room.power_levels": 100},
                }),
            ),
        ]
    }

    #[tokio::test]
    async fn a_version_12_creator_is_the_owner_and_out_of_reach() {
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_string();
        let mut events = v12(&me, 100);
        events.extend([
            member(ADA, "Not the owner", "join"),
            member(BRAM, "Owner", "join"),
            member(&me, "Me", "join"),
        ]);
        let (server, loom) = synced(server, client, events, vec![]).await;
        let bodies = writes(&server).await;
        let people = loom.moderated_people(ROOM).await.unwrap();
        // The role is the room's, whatever anyone calls themselves.
        let ada = person(&people, ADA);
        assert_eq!(ada.role, "owner");
        assert_eq!(people[0].user_id, ADA);
        assert!(!ada.can_kick && !ada.can_ban && ada.roles.is_empty());
        assert_eq!(person(&people, BRAM).role, "moderator");
        assert!(loom.kick(ROOM, ADA, None).await.is_err());
        assert!(loom.ban(ROOM, ADA, None).await.is_err());
        assert!(loom.set_role(ROOM, ADA, "member").await.is_err());
        assert_eq!(sent(&bodies), vec![]);
    }

    #[tokio::test]
    async fn a_creator_without_a_power_level_entry_still_runs_the_room() {
        // No power levels event at all: before version 12 the creator has
        // 100, and everyone else nothing.
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_string();
        let events = vec![
            state_by(
                &me,
                "m.room.create",
                "",
                json!({"room_version": "11", "creator": me}),
            ),
            member(CLEO, "Cleo", "join"),
            member(&me, "Me", "join"),
        ];
        let (_server, loom) = synced(server, client, events, vec![]).await;
        let people = loom.moderated_people(ROOM).await.unwrap();
        assert_eq!(person(&people, &me).role, "admin");
        assert_eq!(person(&people, CLEO).role, "member");
        assert!(person(&people, CLEO).can_kick);
    }

    #[tokio::test]
    async fn an_invite_offers_nothing_whatever_its_state_claims() {
        // An invite's state comes from the inviter's server, unchecked.
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_string();
        let stripped = |kind: &str, key: &str, content: Value| json!({"type": kind, "state_key": key, "content": content, "sender": ADA});
        let events = vec![
            stripped(
                "m.room.create",
                "",
                json!({"room_version": "11", "creator": ADA}),
            ),
            stripped(
                "m.room.power_levels",
                "",
                json!({"users": {me.clone(): 100}}),
            ),
            stripped("m.room.member", &me, json!({"membership": "invite"})),
        ];
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({
                    "next_batch": "s1",
                    "rooms": {"invite": {ROOM: {"invite_state": {"events": events}}}},
                }),
            )
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        let loom = LoomClient::new(client.clone(), std::env::temp_dir());
        let bodies = writes(&server).await;
        let powers = loom.room_powers(ROOM).await.unwrap();
        assert!(powers.join_rule_choices.is_empty());
        assert!(!powers.can_set_history && !powers.can_set_alias);
        assert!(!powers.can_unban && !powers.can_delete_others);
        assert!(loom.set_join_rule(ROOM, "public", &[]).await.is_err());
        assert!(loom.ban(ROOM, CLEO, None).await.is_err());
        assert_eq!(sent(&bodies), vec![]);
    }
}
