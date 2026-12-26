//! The Matrix bots that bridges are set up and signed in to by messaging
//! them (#437), for Settings > Bridges.
//!
//! What is typed to such a bot can be a sign-in code for another network, so
//! nothing here rests on what a room member says of itself. A bot is offered
//! only when its ID follows from this account's own bridge state, or when the
//! person named it. Who is in the chat is asked of the server each time
//! something is sent there.

use std::time::Duration;

use anyhow::{Result, bail, ensure};
use matrix_sdk::{
    Room, RoomState,
    ruma::{
        UserId,
        events::{StateEventType, room::message::RoomMessageEventContent},
    },
};
use matrix_sdk_common::timeout::timeout;
use serde_json::Value;

use crate::{
    LoomClient, Roster, SdkResult, bot_protocol, bridge_accounts, bridge_host_in, bridge_info,
    rooms::{full_user_id, only_with},
};

/// The longest command sent, in bytes.
const COMMAND_MAX: usize = 4096;

/// How long the server has to say who can read what is sent. After that a
/// command is given up, not sent late: a sign-in code would go out when
/// nobody expects it any more.
const CHECK_PATIENCE: Duration = Duration::from_secs(if cfg!(test) { 3 } else { 10 });

/// How long a command may take to send. The members it was checked against
/// are only as good as they are recent.
const SEND_PATIENCE: Duration = Duration::from_secs(if cfg!(test) { 5 } else { 30 });

/// The bot of one of this account's own bridges.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct OwnBridgeBot {
    pub user_id: String,
    /// The bridge's protocol ID, as in `RoomSummary::network`.
    pub network: String,
    /// Who runs it, as in `RoomSummary::bridge_host`.
    pub host: String,
}

/// What became of a command for a bridge's bot.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BotCommand {
    /// The server has it.
    Sent,
    /// The chat is not between this account and the bot alone, so nothing
    /// was sent.
    NotAlone,
    /// The chat was shown as encrypted and is not, so nothing was sent.
    NotEncrypted,
    /// The chat is not encrypted, and people outside it can come in or read
    /// it, or the server does not say that they can't. Nothing was sent.
    Open,
    /// The server did not say in time who can read the chat, so nothing was
    /// sent, and nothing will be.
    NotChecked,
}

/// The one other member of a chat this account has joined, joined or
/// invited, by the membership events' state keys: who a bot's chat is with.
/// None when anyone else is there, and in a bridge's portal, where a command
/// would act on the bridged chat; `bot` says the room is known to be a
/// bridge bot's own chat whatever bridge event it holds.
///
/// It is what the synced state says, for showing. Before anything is sent the
/// server is asked ([`only_with`]).
pub(crate) async fn lone_member(
    room: &Room,
    roster: &Roster,
    bot: bool,
    portal: bool,
) -> Option<String> {
    if room.state() != RoomState::Joined || (portal && !bot) {
        return None;
    }
    // Loom does not ask for members to be left out of a sync, so without a
    // count from the server the ones known here are everyone.
    let count = room.joined_members_count() + room.invited_members_count();
    if !matches!(count, 0 | 2) {
        return None;
    }
    let me = room.own_user_id().as_str();
    let mut others = Vec::new();
    let mut own = false;
    for member in roster.members(room).await {
        if !matches!(
            member["content"]["membership"].as_str(),
            Some("join" | "invite")
        ) {
            continue;
        }
        match member["state_key"].as_str()? {
            user if user == me => own = true,
            user => others.push(user),
        }
    }
    match others[..] {
        [other] if own => Some(other.to_owned()),
        _ => None,
    }
}

/// Whether `command` is one line that shows as what it is: no line break of
/// any kind, which could start a second command, and no control character.
fn one_line(command: &str) -> bool {
    !command.trim().is_empty()
        && command.len() <= COMMAND_MAX
        && !command
            .chars()
            .any(|c| c.is_control() || matches!(c, '\u{2028}' | '\u{2029}'))
}

fn user(user_id: &str) -> Result<matrix_sdk::ruma::OwnedUserId> {
    match full_user_id(user_id) {
        Some(id) => Ok(id),
        None => bail!("not a Matrix ID"),
    }
}

/// The bots `accounts`, this account's own bridge state, names: one for each
/// bridge on `beeper.local` whose host it says. An on-device bridge's server
/// is not known from its name, and its chats are on another device (#146).
fn own_bots(accounts: &Value) -> Vec<OwnBridgeBot> {
    let Some(bridges) = accounts["bridges"].as_object() else {
        return Vec::new();
    };
    bridges
        .iter()
        .filter(|(name, _)| !name.starts_with("local-"))
        .filter_map(|(name, bridge)| {
            let user_id = format!("@{name}bot:beeper.local");
            full_user_id(&user_id)?;
            let host = bridge_host_in(accounts, &user_id, None)?;
            let network = bridge["bridgeState"]["bridgeType"]
                .as_str()
                .filter(|t| !t.is_empty())
                .map(str::to_owned)
                .or_else(|| bot_protocol(&user_id))?;
            Some(OwnBridgeBot {
                user_id,
                network,
                host: host.to_owned(),
            })
        })
        .collect()
}

impl LoomClient {
    /// The bots of this account's own bridges, with a chat or without.
    pub async fn own_bridge_bots(&self) -> Vec<OwnBridgeBot> {
        own_bots(&bridge_accounts(&self.client).await)
    }

    /// Whether the server has nobody but this account and `user_id` in the
    /// room, invited people included. Fails when it does not say.
    pub async fn only_bot_in(&self, room_id: &str, user_id: &str) -> Result<bool> {
        let (room, user) = (self.room(room_id)?, user(user_id)?);
        Ok(room.state() == RoomState::Joined && alone_with(&room, &user).await?)
    }

    /// The chat with the bot `user_id` alone: the one this account has, an
    /// encrypted one before any other, or else a new encrypted one the bot is
    /// invited to. A bot that left its chat, or turned it down, is invited to
    /// that one again. An unencrypted chat that people outside it could come
    /// to read is passed over.
    /// Unlike [`Self::start_direct_chat`] it takes up an unencrypted chat,
    /// since many bridges have no encryption and a second chat would get no
    /// answer; whoever shows it says that it is not encrypted.
    pub async fn bot_chat(&self, user_id: &str) -> Result<String> {
        let user = user(user_id)?;
        let accounts = bridge_accounts(&self.client).await;
        let mut fitting = Vec::new();
        for room in self.client.joined_rooms() {
            if room.is_tombstoned() {
                continue;
            }
            let listed = room.direct_targets().iter().any(|t| *t == user);
            let roster = Roster::default();
            // Cheap first: most rooms are not with this bot.
            if !listed
                && lone_member(&room, &roster, true, false).await.as_deref() != Some(user.as_str())
            {
                continue;
            }
            let bridge = bridge_info(&room, &accounts, &roster).await;
            if bridge.bot || !bridge.portal {
                let encrypted = room.latest_encryption_state().await.sdk()?.is_encrypted();
                fitting.push((!encrypted, room));
            }
        }
        fitting.sort_by_key(|(plain, _)| *plain);
        for (plain, room) in fitting {
            if alone_with(&room, &user).await? && !(plain && self.open_to_others(&room).await?) {
                return Ok(room.room_id().to_string());
            }
        }
        let id = self.direct_chat(user_id, true).await?;
        ensure!(
            self.only_bot_in(&id, user_id).await?,
            "the bot is not in the chat, or not alone in it; try again"
        );
        Ok(id)
    }

    /// Sends `command` to the bot `user_id`, exactly as it stands, in a chat
    /// the server says holds nobody else at this moment. `encrypted` is
    /// whether the person was shown the chat as encrypted.
    ///
    /// An unencrypted chat must also be one that nobody outside it can come
    /// into or read: whoever made it could have left, to come back for what
    /// was typed there.
    ///
    /// It goes straight to the server and not through the send queue, which
    /// would hold it while there is no connection and send it later, to
    /// whoever is in the chat by then.
    pub async fn send_bot_command(
        &self,
        room_id: &str,
        user_id: &str,
        command: &str,
        encrypted: bool,
    ) -> Result<BotCommand> {
        // Never says what it was: it may be a sign-in code.
        ensure!(one_line(command), "a command is one line of text");
        let (room, user) = (self.room(room_id)?, user(user_id)?);
        match timeout(self.refused(&room, &user, encrypted), CHECK_PATIENCE).await {
            Ok(Ok(None)) => {}
            Ok(Ok(Some(why))) => return Ok(why),
            Ok(Err(_)) | Err(_) => return Ok(BotCommand::NotChecked),
        }
        // Plain text: what the bot reads is what was shown.
        let message = RoomMessageEventContent::text_plain(command);
        let send = async { room.send(message).await.sdk().map(|_| ()) };
        match timeout(send, SEND_PATIENCE).await {
            Ok(sent) => sent?,
            Err(_) => bail!("the server took too long"),
        }
        Ok(BotCommand::Sent)
    }

    /// Why nothing may be sent to `user` in `room` now, by what the server says.
    /// Who is there is asked last, so that it is the newest answer.
    async fn refused(
        &self,
        room: &Room,
        user: &UserId,
        encrypted: bool,
    ) -> Result<Option<BotCommand>> {
        let state = room.latest_encryption_state().await.sdk()?;
        ensure!(!state.is_unknown(), "couldn't tell if it is encrypted");
        if !state.is_encrypted() {
            if encrypted {
                return Ok(Some(BotCommand::NotEncrypted));
            }
            if self.open_to_others(room).await? {
                return Ok(Some(BotCommand::Open));
            }
        }
        let alone = room.state() == RoomState::Joined && alone_with(room, user).await?;
        Ok((!alone).then_some(BotCommand::NotAlone))
    }

    /// Whether someone who is not in `room`, and whom nobody in it lets in,
    /// can come to read what is sent there unencrypted: anyone at all, or the
    /// members of another room. True as well for a rule Loom does not know.
    /// A room without the rule has the Matrix spec's default, which is not
    /// open. Only the server can say that there is none: to the SDK it is the
    /// same as one that sync has not brought. Fails when it does not say.
    pub(crate) async fn open_to_others(&self, room: &Room) -> Result<bool> {
        for (kind, key, default, closed) in [
            (
                StateEventType::RoomJoinRules,
                "join_rule",
                "invite",
                &["invite", "knock", "private"][..],
            ),
            (
                StateEventType::RoomHistoryVisibility,
                "history_visibility",
                "shared",
                &["shared", "invited", "joined"][..],
            ),
        ] {
            let content = self.server_state(room, kind, "").await?;
            let rule = if content.is_null() {
                Some(default)
            } else {
                content[key].as_str()
            };
            if !rule.is_some_and(|v| closed.contains(&v)) {
                return Ok(true);
            }
        }
        Ok(false)
    }
}

/// [`only_with`], with nobody exempt: another bridge's bot of this account's
/// would read what is meant for this one.
async fn alone_with(room: &Room, user: &UserId) -> Result<bool> {
    only_with(room, user, &Value::Null).await
}

#[cfg(all(test, not(target_family = "wasm")))]
mod tests {
    use std::sync::{Arc, Mutex};

    use matrix_sdk::{
        Client,
        ruma::{device_id, user_id},
        test_utils::mocks::MatrixMockServer,
    };
    use serde_json::json;
    use wiremock::{
        Mock, Request, ResponseTemplate,
        matchers::{method, path_regex},
    };

    use super::*;

    const BOT: &str = "@signalbot:bridges.test";
    const ROOM: &str = "!bot:loom.test";

    type Bodies = Arc<Mutex<Vec<Value>>>;

    fn member(user: &str, membership: &str) -> Value {
        json!({
            "type": "m.room.member", "state_key": user, "sender": user, "room_id": ROOM,
            "event_id": format!("$member-{user}"), "origin_server_ts": 1,
            "content": {"membership": membership},
        })
    }

    fn encryption() -> Value {
        json!({
            "type": "m.room.encryption", "state_key": "", "sender": BOT,
            "event_id": "$encryption", "origin_server_ts": 1,
            "content": {"algorithm": "m.megolm.v1.aes-sha2"},
        })
    }

    fn portal() -> Value {
        json!({
            "type": "m.bridge", "state_key": "signal", "sender": BOT,
            "event_id": "$bridge", "origin_server_ts": 1,
            "content": {"bridgebot": BOT, "protocol": {"id": "signal"},
                "channel": {"id": "tea"}},
        })
    }

    /// An account that has joined [`ROOM`], as synced with `state`, where
    /// the server now has `there` as well as this account.
    async fn account(
        server: &MatrixMockServer,
        state: Vec<Value>,
        there: &[Value],
        account_data: Vec<Value>,
    ) -> (Client, LoomClient) {
        let client = server.client_builder().build().await;
        joined(client, server, state, there, account_data).await
    }

    /// [`account`], for `client`.
    async fn joined(
        client: Client,
        server: &MatrixMockServer,
        state: Vec<Value>,
        there: &[Value],
        account_data: Vec<Value>,
    ) -> (Client, LoomClient) {
        with_rooms(client, server, vec![(ROOM, state)], there, account_data).await
    }

    /// [`joined`], in each of `rooms`, which all hold `there`.
    async fn with_rooms(
        client: Client,
        server: &MatrixMockServer,
        rooms: Vec<(&str, Vec<Value>)>,
        there: &[Value],
        account_data: Vec<Value>,
    ) -> (Client, LoomClient) {
        let loom = LoomClient::new(client.clone(), std::env::temp_dir());
        let mine = member(client.user_id().unwrap().as_str(), "join");
        let mut join = json!({});
        for (room, mut state) in rooms {
            state.push(mine.clone());
            join[room] = json!({"state": {"events": state}});
        }
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({
                    "next_batch": "one",
                    "account_data": {"events": account_data},
                    "rooms": {"join": join},
                }),
            )
            .mount()
            .await;
        let chunk: Vec<_> = there.iter().cloned().chain([mine]).collect();
        Mock::given(method("GET"))
            .and(path_regex(r"/rooms/[^/]+/members$"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({"chunk": chunk})))
            .mount(server.server())
            .await;
        client.sync_once(Default::default()).await.unwrap();
        (client, loom)
    }

    /// A room this account only asks to join is no bot's chat, even one that
    /// `m.direct` lists with the bot: nothing is sent there, and starting a
    /// chat with the bot does not take it up (#242).
    #[tokio::test]
    async fn a_room_asked_to_join_is_no_bots_chat() {
        const ASKED: &str = "!asked:loom.test";
        let server = crate::tests::own_server().await;
        let direct = json!({"type": "m.direct", "content": {BOT: [ASKED, ROOM]}});
        let state = vec![member(BOT, "join"), encryption()];
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_string();
        let knocked = json!({"knock": {ASKED: {"knock_state": {"events": [
            {"type": "m.room.member", "state_key": BOT, "sender": BOT,
             "content": {"membership": "join"}},
            {"type": "m.room.member", "state_key": me, "sender": me,
             "content": {"membership": "knock"}},
        ]}}}});
        crate::room_details::tests::sync(&server, &client, knocked).await;
        let (client, loom) =
            joined(client, &server, state, &[member(BOT, "join")], vec![direct]).await;
        let asked = client
            .get_room(matrix_sdk::ruma::room_id!("!asked:loom.test"))
            .unwrap();
        assert_eq!(asked.state(), RoomState::Knocked);
        let row = crate::summarize(&asked, &Value::Null).await;
        assert!(row.asked && !row.is_bridge_bot);
        assert_eq!(row.lone_member, None);
        assert_eq!(loom.bot_chat(BOT).await.unwrap(), ROOM);
        assert_eq!(loom.start_direct_chat(BOT).await.unwrap(), ROOM);
        assert!(!loom.only_bot_in(ASKED, BOT).await.unwrap());
        assert!(!matches!(
            loom.send_bot_command(ASKED, BOT, "login", true).await,
            Ok(BotCommand::Sent)
        ));
    }

    /// Has the server say who may join any room and read its history. None
    /// is an answer that there is no such state.
    async fn access(server: &MatrixMockServer, rule: Option<&str>, history: Option<&str>) {
        for (kind, answer) in [
            ("join_rules", rule.map(|v| json!({"join_rule": v}))),
            (
                "history_visibility",
                history.map(|v| json!({"history_visibility": v})),
            ),
        ] {
            let answer = match answer {
                Some(content) => ResponseTemplate::new(200).set_body_json(content),
                None => ResponseTemplate::new(404)
                    .set_body_json(json!({"errcode": "M_NOT_FOUND", "error": "none"})),
            };
            Mock::given(method("GET"))
                .and(path_regex(format!("/state/m.room.{kind}/?$")))
                .respond_with(answer)
                .mount(server.server())
                .await;
        }
    }

    /// Takes every message sent, and keeps it.
    async fn sends(server: &MatrixMockServer) -> Bodies {
        let bodies = Bodies::default();
        let seen = bodies.clone();
        Mock::given(method("PUT"))
            .and(path_regex(r"/rooms/[^/]+/send/"))
            .respond_with(move |req: &Request| {
                seen.lock().unwrap().push(req.body_json().unwrap());
                ResponseTemplate::new(200).set_body_json(json!({"event_id": "$sent"}))
            })
            .mount(server.server())
            .await;
        bodies
    }

    /// Takes every room created, and keeps what was asked for.
    async fn creates(server: &MatrixMockServer) -> Bodies {
        let bodies = Bodies::default();
        let seen = bodies.clone();
        server
            .mock_create_room()
            .respond_with(move |req: &Request| {
                seen.lock().unwrap().push(req.body_json().unwrap());
                ResponseTemplate::new(200).set_body_json(json!({"room_id": "!new:loom.test"}))
            })
            .mount()
            .await;
        bodies
    }

    async fn lone(client: &Client) -> Option<String> {
        let room = client.get_room(ROOM.try_into().unwrap()).unwrap();
        crate::summarize(&room, &Value::Null).await.lone_member
    }

    #[test]
    fn only_bridges_whose_bot_is_certain_are_offered() {
        let bots = own_bots(&json!({"bridges": {
            "whatsapp": {"bridgeState": {"bridgeType": "whatsapp"}},
            "sh-signal": {"bridgeState": {"bridgeType": "signal", "isSelfHosted": true}},
            // Who runs it is not said.
            "sh-plain": {},
            // On a device: its server is not known from here.
            "local-gvoice": {"remoteState": {"ba_ab12": {}}},
            // Not something a bot's ID can hold.
            "evil:far.test x": {}, "\u{202e}lla": {},
        }}));
        let mut ids: Vec<_> = bots
            .iter()
            .map(|b| (b.user_id.as_str(), b.network.as_str(), b.host.as_str()))
            .collect();
        ids.sort_unstable();
        assert_eq!(
            ids,
            [
                ("@sh-signalbot:beeper.local", "signal", "self"),
                ("@whatsappbot:beeper.local", "whatsapp", "beeper"),
            ]
        );
        assert!(own_bots(&Value::Null).is_empty());
    }

    #[tokio::test]
    async fn a_bot_chat_is_with_the_bot_alone() {
        for (state, expected) in [
            // It need not say that it is a bridge bot.
            (vec![member(BOT, "join")], Some(BOT)),
            (vec![member(BOT, "invite")], Some(BOT)),
            (vec![member(BOT, "leave")], None),
            (
                vec![member(BOT, "join"), member("@mallory:far.test", "join")],
                None,
            ),
            (
                vec![member(BOT, "join"), member("@mallory:far.test", "invite")],
                None,
            ),
            // A bridged chat everyone else has left.
            (vec![member(BOT, "join"), portal()], None),
        ] {
            let server = MatrixMockServer::new().await;
            let (client, _) = account(&server, state.clone(), &[], vec![]).await;
            assert_eq!(lone(&client).await.as_deref(), expected, "{state:?}");
        }
    }

    #[tokio::test]
    async fn a_command_is_sent_exactly_as_shown() {
        let server = MatrixMockServer::new().await;
        server.mock_room_state_encryption().plain().mount().await;
        access(&server, Some("invite"), Some("shared")).await;
        let there = [member(BOT, "join")];
        let (_, loom) = account(&server, there.to_vec(), &there, vec![]).await;
        let sent = sends(&server).await;
        // Markdown and a mention link would read differently once sent.
        let command = "start-chat *[Tomas](https://matrix.to/#/@tomas:loom.test)*";

        let result = loom.send_bot_command(ROOM, BOT, command, false).await;

        assert_eq!(result.unwrap(), BotCommand::Sent);
        assert_eq!(
            *sent.lock().unwrap(),
            [json!({"msgtype": "m.text", "body": command})]
        );
    }

    #[tokio::test]
    async fn a_command_is_not_sent_once_someone_else_is_there() {
        for other in ["join", "invite"] {
            let server = MatrixMockServer::new().await;
            server.mock_room_state_encryption().plain().mount().await;
            access(&server, Some("invite"), Some("shared")).await;
            let (client, loom) = account(
                &server,
                vec![member(BOT, "join")],
                // They came in, and no sync has said so.
                &[member(BOT, "join"), member("@mallory:far.test", other)],
                vec![],
            )
            .await;
            let sent = sends(&server).await;
            assert_eq!(lone(&client).await.as_deref(), Some(BOT));

            let result = loom.send_bot_command(ROOM, BOT, "login", false).await;

            assert_eq!(result.unwrap(), BotCommand::NotAlone);
            assert!(!loom.only_bot_in(ROOM, BOT).await.unwrap());
            assert!(sent.lock().unwrap().is_empty());
        }
    }

    #[tokio::test]
    async fn a_command_is_not_sent_to_another_bot_or_in_the_clear_unsaid() {
        let server = MatrixMockServer::new().await;
        server.mock_room_state_encryption().plain().mount().await;
        access(&server, Some("invite"), Some("shared")).await;
        let there = [member(BOT, "join")];
        let (_, loom) = account(&server, there.to_vec(), &there, vec![]).await;
        let sent = sends(&server).await;

        let other = loom.send_bot_command(ROOM, "@signalbot:far.test", "login", false);
        assert_eq!(other.await.unwrap(), BotCommand::NotAlone);
        let shown_encrypted = loom.send_bot_command(ROOM, BOT, "login", true).await;
        assert_eq!(shown_encrypted.unwrap(), BotCommand::NotEncrypted);
        assert!(sent.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn a_chat_others_can_read_gets_no_command_in_the_clear() {
        for (rule, history) in [
            // Whoever made the room can leave, and come back to read it.
            (Some("public"), Some("shared")),
            (Some("restricted"), Some("shared")),
            (Some("invite"), Some("world_readable")),
            // Without the one rule, the other still counts.
            (None, Some("world_readable")),
            (Some("public"), None),
            // Not known to be safe.
            (Some("test.new"), Some("shared")),
            (Some("invite"), Some("test.new")),
        ] {
            let server = MatrixMockServer::new().await;
            server.mock_room_state_encryption().plain().mount().await;
            access(&server, rule, history).await;
            let there = [member(BOT, "join")];
            let (_, loom) = account(&server, there.to_vec(), &there, vec![]).await;
            let sent = sends(&server).await;
            let created = creates(&server).await;

            let result = loom.send_bot_command(ROOM, BOT, "login", false).await;

            assert_eq!(result.unwrap(), BotCommand::Open, "{rule:?} {history:?}");
            assert!(sent.lock().unwrap().is_empty());
            // Nor is it the chat to use.
            let _ = loom.bot_chat(BOT).await;
            assert_eq!(created.lock().unwrap().len(), 1, "{rule:?} {history:?}");
        }
    }

    #[tokio::test]
    async fn a_rule_the_room_does_not_have_is_the_specs_default() {
        // Without them a room is invite-only, and its history its members'.
        for (rule, history) in [(None, Some("shared")), (Some("invite"), None), (None, None)] {
            let server = MatrixMockServer::new().await;
            server.mock_room_state_encryption().plain().mount().await;
            access(&server, rule, history).await;
            let there = [member(BOT, "join")];
            let (_, loom) = account(&server, there.to_vec(), &there, vec![]).await;
            let sent = sends(&server).await;

            let result = loom.send_bot_command(ROOM, BOT, "login", false).await;

            assert_eq!(result.unwrap(), BotCommand::Sent, "{rule:?} {history:?}");
            assert_eq!(sent.lock().unwrap().len(), 1);
            assert_eq!(loom.bot_chat(BOT).await.unwrap(), ROOM);
        }
    }

    #[tokio::test]
    async fn a_rule_that_cannot_be_found_out_is_no_missing_rule() {
        for answer in [
            // Neither a server that has no such call nor something in
            // between says that the room has no such rule.
            ResponseTemplate::new(404)
                .set_body_json(json!({"errcode": "M_UNRECOGNIZED", "error": "no"})),
            ResponseTemplate::new(404).set_body_string("not found"),
            ResponseTemplate::new(403)
                .set_body_json(json!({"errcode": "M_FORBIDDEN", "error": "no"})),
        ] {
            let server = MatrixMockServer::new().await;
            server.mock_room_state_encryption().plain().mount().await;
            Mock::given(method("GET"))
                .and(path_regex(
                    "/state/m.room.(join_rules|history_visibility)/?$",
                ))
                .respond_with(answer)
                .mount(server.server())
                .await;
            let there = [member(BOT, "join")];
            let (_, loom) = account(&server, there.to_vec(), &there, vec![]).await;
            let sent = sends(&server).await;

            let result = loom.send_bot_command(ROOM, BOT, "login", false).await;

            assert_eq!(result.unwrap(), BotCommand::NotChecked);
            assert!(sent.lock().unwrap().is_empty());
        }
    }

    #[tokio::test]
    async fn an_open_chat_with_an_own_bridges_bot_is_not_taken_up_after_all() {
        // Starting a chat with someone on `beeper.local` opens an old
        // unencrypted one again.
        const OWN: &str = "@sh-signalbot:beeper.local";
        for (rule, history) in [("public", "shared"), ("invite", "world_readable")] {
            let server = MatrixMockServer::new().await;
            server.mock_room_state_encryption().plain().mount().await;
            access(&server, Some(rule), Some(history)).await;
            let there = [member(OWN, "join")];
            let direct = json!({"type": "m.direct", "content": {OWN: [ROOM]}});
            let (_, loom) = account(&server, there.to_vec(), &there, vec![direct]).await;
            let created = creates(&server).await;

            let found = loom.bot_chat(OWN).await;

            assert_ne!(found.ok().as_deref(), Some(ROOM));
            let created = created.lock().unwrap();
            assert_eq!(created.len(), 1);
            assert_eq!(created[0]["invite"], json!([OWN]));
        }
    }

    #[tokio::test]
    async fn a_check_without_an_answer_in_time_sends_nothing_later() {
        for answer in [
            ResponseTemplate::new(200)
                .set_body_json(json!({"chunk": [member(BOT, "join")]}))
                .set_delay(Duration::from_secs(5)),
            ResponseTemplate::new(403)
                .set_body_json(json!({"errcode": "M_FORBIDDEN", "error": "no"})),
        ] {
            let server = MatrixMockServer::new().await;
            server.mock_room_state_encryption().plain().mount().await;
            access(&server, Some("invite"), Some("shared")).await;
            Mock::given(method("GET"))
                .and(path_regex(r"/rooms/[^/]+/members$"))
                .respond_with(answer)
                .with_priority(1)
                .mount(server.server())
                .await;
            let there = [member(BOT, "join")];
            let (_, loom) = account(&server, there.to_vec(), &there, vec![]).await;
            let sent = sends(&server).await;

            let result = loom.send_bot_command(ROOM, BOT, "login", false).await;

            assert_eq!(result.unwrap(), BotCommand::NotChecked);
            tokio::time::sleep(Duration::from_secs(3)).await;
            assert!(sent.lock().unwrap().is_empty(), "sent after all");
        }
    }

    #[tokio::test]
    async fn an_encrypted_chat_with_the_bot_is_used_before_another() {
        // Whichever order the rooms come in.
        for (locked, plain) in [
            ("!a:loom.test", "!b:loom.test"),
            ("!b:loom.test", "!a:loom.test"),
        ] {
            let server = MatrixMockServer::new().await;
            server.mock_room_state_encryption().plain().mount().await;
            access(&server, Some("invite"), Some("shared")).await;
            let client = server.client_builder().build().await;
            let there = [member(BOT, "join")];
            let rooms = vec![
                (locked, vec![member(BOT, "join"), encryption()]),
                (plain, there.to_vec()),
            ];
            let (_, loom) = with_rooms(client, &server, rooms, &there, vec![]).await;

            assert_eq!(loom.bot_chat(BOT).await.unwrap(), locked);
        }
    }

    #[tokio::test]
    async fn a_command_in_an_encrypted_chat_goes_out_encrypted() {
        // One no other test's client can still reach: a stray request breaks
        // its key server.
        let server = wiremock::MockServer::builder().start().await;
        let server = MatrixMockServer::from_server(server);
        server.mock_crypto_endpoints_preset().await;
        let client = server
            .client_builder_for_crypto_end_to_end(
                user_id!("@mina:loom.test"),
                device_id!("MINAPHONE"),
            )
            .build()
            .await;
        let there = [member(BOT, "join")];
        let mut state = there.to_vec();
        state.push(encryption());
        let (client, loom) = joined(client, &server, state, &there, vec![]).await;
        Mock::given(method("PUT"))
            .and(path_regex("/sendToDevice/"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({})))
            .mount(server.server())
            .await;
        // The bot's device puts its keys on the server, and they are asked
        // for.
        let bot = server
            .client_builder_for_crypto_end_to_end(
                user_id!("@signalbot:bridges.test"),
                device_id!("BRIDGE"),
            )
            .build()
            .await;
        bot.sync_once(Default::default()).await.unwrap();
        client.sync_once(Default::default()).await.unwrap();
        let sent = sends(&server).await;

        let result = loom.send_bot_command(ROOM, BOT, "login 424242", true).await;

        assert_eq!(result.unwrap(), BotCommand::Sent);
        let sent = sent.lock().unwrap();
        assert_eq!(sent.len(), 1);
        assert_eq!(sent[0]["algorithm"], "m.megolm.v1.aes-sha2");
        assert!(!sent[0].to_string().contains("424242"));
    }

    #[tokio::test]
    async fn a_second_command_cannot_ride_along_and_no_error_repeats_it() {
        let server = MatrixMockServer::new().await;
        server.mock_room_state_encryption().plain().mount().await;
        access(&server, Some("invite"), Some("shared")).await;
        let there = [member(BOT, "join")];
        let (_, loom) = account(&server, there.to_vec(), &there, vec![]).await;
        let sent = sends(&server).await;
        for gap in ["\n", "\r", "\u{85}", "\u{b}", "\u{2028}", "\u{2029}", "\0"] {
            let command = format!("login 424242{gap}logout");
            let failed = loom.send_bot_command(ROOM, BOT, &command, false).await;
            let said = format!("{:?}", failed.unwrap_err());
            assert!(!said.contains("424242"), "{said}");
        }
        assert!(loom.send_bot_command(ROOM, BOT, " ", false).await.is_err());
        assert!(sent.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn an_existing_bot_chat_is_used_encrypted_or_not() {
        for encrypted in [true, false] {
            let server = MatrixMockServer::new().await;
            if !encrypted {
                server.mock_room_state_encryption().plain().mount().await;
                access(&server, Some("invite"), Some("shared")).await;
            }
            let there = [member(BOT, "join")];
            let mut state = there.to_vec();
            state.extend(encrypted.then(encryption));
            // `m.direct` does not list it: the bot made the room.
            let (_, loom) = account(&server, state, &there, vec![]).await;
            let created = creates(&server).await;

            assert_eq!(loom.bot_chat(BOT).await.unwrap(), ROOM);
            assert!(created.lock().unwrap().is_empty(), "no second room");
        }
    }

    /// Takes every invitation to a room, and keeps it by room. Whoever is
    /// invited turns it down at once.
    async fn invites(server: &MatrixMockServer) -> Arc<Mutex<Vec<(String, Value)>>> {
        let bodies = Arc::<Mutex<Vec<(String, Value)>>>::default();
        let seen = bodies.clone();
        Mock::given(method("POST"))
            .and(path_regex(r"/rooms/[^/]+/invite$"))
            .respond_with(move |req: &Request| {
                let room = req.url.path().split('/').rev().nth(1).unwrap().to_owned();
                seen.lock().unwrap().push((
                    room.replace("%21", "!").replace("%3A", ":"),
                    req.body_json().unwrap(),
                ));
                ResponseTemplate::new(200).set_body_json(json!({}))
            })
            .mount(server.server())
            .await;
        bodies
    }

    /// The bot turned the invitation down, or left later: it is asked back
    /// to the chat there is, however often that is tried.
    #[tokio::test]
    async fn a_bot_that_left_is_invited_again_and_gets_no_second_chat() {
        for encrypted in [true, false] {
            let server = MatrixMockServer::new().await;
            if !encrypted {
                server.mock_room_state_encryption().plain().mount().await;
                access(&server, Some("invite"), Some("shared")).await;
            }
            let direct = json!({"type": "m.direct", "content": {BOT: [ROOM]}});
            let mut state = vec![member(BOT, "leave")];
            state.extend(encrypted.then(encryption));
            let gone = [member(BOT, "leave")];
            let (_, loom) = account(&server, state, &gone, vec![direct]).await;
            let created = creates(&server).await;
            let invited = invites(&server).await;

            for tap in 1..=2 {
                // It is not in the chat yet, so there is none to open.
                assert!(loom.bot_chat(BOT).await.is_err());
                assert_eq!(invited.lock().unwrap().len(), tap);
            }
            assert!(created.lock().unwrap().is_empty(), "no second room");
            for (room, body) in invited.lock().unwrap().iter() {
                assert_eq!(room, ROOM);
                assert_eq!(body["user_id"], BOT);
            }

            // This time it stays.
            Mock::given(method("GET"))
                .and(path_regex(r"/rooms/[^/]+/members$"))
                .and(move |_: &Request| invited.lock().unwrap().len() > 2)
                .respond_with(ResponseTemplate::new(200).set_body_json(json!({"chunk": [
                    member(BOT, "invite"), member("@example:localhost", "join"),
                ]})))
                .with_priority(1)
                .mount(server.server())
                .await;
            assert_eq!(loom.bot_chat(BOT).await.unwrap(), ROOM);
            assert!(created.lock().unwrap().is_empty(), "no second room");
        }
    }

    /// A chat the bot is not asked back to: someone else is in it, people
    /// outside it could read it, or the server does not let this account.
    #[tokio::test]
    async fn a_bot_is_not_invited_to_a_chat_that_is_not_its_own() {
        let third = member("@mallory:far.test", "join");
        for (there, rule, refused) in [
            (vec![member(BOT, "leave"), third], "invite", false),
            (vec![member(BOT, "leave")], "public", false),
            (vec![member(BOT, "leave")], "invite", true),
        ] {
            let server = MatrixMockServer::new().await;
            server.mock_room_state_encryption().plain().mount().await;
            access(&server, Some(rule), Some("shared")).await;
            let direct = json!({"type": "m.direct", "content": {BOT: [ROOM]}});
            let (_, loom) = account(&server, there.clone(), &there, vec![direct]).await;
            let created = creates(&server).await;
            if refused {
                Mock::given(method("POST"))
                    .and(path_regex(r"/rooms/[^/]+/invite$"))
                    .respond_with(
                        ResponseTemplate::new(403)
                            .set_body_json(json!({"errcode": "M_FORBIDDEN", "error": "no"})),
                    )
                    .mount(server.server())
                    .await;
            }
            let invited = invites(&server).await;

            let _ = loom.bot_chat(BOT).await;

            assert!(invited.lock().unwrap().is_empty(), "{rule} {refused}");
            assert_eq!(created.lock().unwrap().len(), 1, "{rule} {refused}");
        }
    }

    #[tokio::test]
    async fn a_chat_the_bot_shares_or_a_bridged_one_is_not_its_chat() {
        let own = "@whatsappbot:beeper.local";
        for (state, there) in [
            // The bot of another bridge of this account's own would read it.
            (
                vec![member(BOT, "join"), member(own, "join")],
                vec![member(BOT, "join"), member(own, "join")],
            ),
            (
                vec![member(BOT, "join"), portal()],
                vec![member(BOT, "join")],
            ),
        ] {
            let server = MatrixMockServer::new().await;
            let bridges = json!({"type": "com.beeper.bridge_state",
                "content": {"bridges": {"whatsapp": {"bridgeState": {}}}}});
            let (_, loom) = account(&server, state, &there, vec![bridges]).await;
            let created = creates(&server).await;

            // The new room's own members are not mocked, so what it comes to
            // does not matter here: only that a new, encrypted one is made.
            let _ = loom.bot_chat(BOT).await;

            let created = created.lock().unwrap();
            assert_eq!(created.len(), 1);
            assert_eq!(created[0]["invite"], json!([BOT]));
            let encrypts = created[0]["initial_state"].as_array().unwrap();
            assert!(encrypts.iter().any(|e| e["type"] == "m.room.encryption"));
        }
    }
}
