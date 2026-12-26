//! Joining a room by its address (#260), and asking to join one that lets
//! people in on request (#242).
//!
//! Every call here is for the person's own tap: Loom neither joins nor asks
//! by itself. An address is taken only when strictly written, so that what
//! the person was shown and agreed to is all there is of it. What a room is
//! called and about is the word of whoever runs it.

use std::time::Duration;

use anyhow::{Context, Result, bail, ensure};
use matrix_sdk::{
    RoomState,
    ruma::{
        OwnedRoomAliasId, OwnedRoomId, OwnedRoomOrAliasId, OwnedServerName, RoomAliasId, RoomId,
        ServerName,
        api::{
            client::room::get_summary,
            error::{Error as ApiError, ErrorKind},
        },
        room::{JoinRuleSummary, RoomType},
    },
};
use matrix_sdk_common::timeout::timeout;

use crate::{
    LoomClient, SdkResult,
    moderation::given,
    pins::clean_line,
    room_details::{NAME_LIMIT, clean_text},
    rooms::server_name,
};

/// The most servers of one link that are asked for its room. Who wrote the
/// link chose them; the spec has three in one.
const VIA_MAX: usize = 3;

/// The most characters of a topic beside a room nobody here is in yet.
const TOPIC_LIMIT: usize = 300;

/// How long the server gets to say where an address leads, and then what
/// the room says of itself, before the person is told or asked without it.
const LOOKUP: Duration = Duration::from_secs(20);
const SUMMARY: Duration = Duration::from_secs(10);

/// How long joining or asking may take. A server may take a while to get
/// into a large room; the SDK on its own would go on for many minutes.
const ANSWER: Duration = Duration::from_secs(120);

/// How a room lets this account in, by its join rule.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Entry {
    /// Joining may work: anyone can, or it is not known that they can't.
    Join,
    /// Only by asking someone in it.
    Ask,
    /// Only by an invite.
    InviteOnly,
}

/// The room an address leads to, before anything is joined.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct FoundRoom {
    pub room_id: String,
    /// The servers to ask for it, to be handed back with the answer.
    pub via: Vec<String>,
    /// What the room calls itself and says it is about, safe to draw. None
    /// when it does not say, or not to this account.
    pub name: Option<String>,
    pub topic: Option<String>,
    pub is_space: bool,
    pub entry: Entry,
}

/// Why there was nothing to join, or the server did not let this account in.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Refusal {
    /// No room has this address, or no server asked knows the room.
    NotFound,
    /// The room does not let this account in.
    Forbidden,
    /// Too many tries; the server wants a pause.
    TooMany,
    /// This account's server can't take part in this kind of room.
    Unsupported,
}

/// A room's ID, strictly written: `!name:server` in visible ASCII, or the
/// newer kind, which is `!` and 43 letters of a hash.
pub fn full_room_id(text: &str) -> Option<OwnedRoomId> {
    let rest = text.strip_prefix('!')?;
    let strict = text.len() <= 255
        && match rest.split_once(':') {
            Some((name, server)) => local(name) && server_name(server),
            None => {
                rest.len() == 43
                    && rest
                        .bytes()
                        .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'))
            }
        };
    RoomId::parse(text).ok().filter(|_| strict)
}

/// A room's alias, `#name:server`, written as strictly. An alias may hold
/// other letters, but those could read as another room's.
pub fn full_alias(text: &str) -> Option<OwnedRoomAliasId> {
    let (name, server) = text.strip_prefix('#')?.split_once(':')?;
    let strict = text.len() <= 255 && local(name) && server_name(server);
    RoomAliasId::parse(text).ok().filter(|_| strict)
}

fn local(name: &str) -> bool {
    !name.is_empty() && name.bytes().all(|b| matches!(b, 0x21..=0x39 | 0x3b..=0x7e))
}

/// The servers to ask for a room: the one its address names, those that said
/// they know it, then the link's own, each once. The last two are cut short.
fn servers<'a>(
    own: Option<&ServerName>,
    known: impl IntoIterator<Item = &'a str>,
    link: &'a [String],
) -> Vec<OwnedServerName> {
    fn strict<'a>(all: impl IntoIterator<Item = &'a str>) -> impl Iterator<Item = OwnedServerName> {
        all.into_iter()
            .filter(|s| s.len() <= 255 && server_name(s))
            .filter_map(|s| ServerName::parse(s).ok())
            .take(VIA_MAX)
            .collect::<Vec<_>>()
            .into_iter()
    }
    let mut via: Vec<OwnedServerName> = Vec::new();
    for server in own
        .map(ToOwned::to_owned)
        .into_iter()
        .chain(strict(known))
        .chain(strict(link.iter().map(String::as_str)))
    {
        if !via.contains(&server) {
            via.push(server);
        }
    }
    via
}

/// What the server's refusal means, or None for a failure that says nothing
/// of the room: no connection, or a server in trouble.
fn refusal(error: Option<&ApiError>) -> Option<Refusal> {
    let error = error?;
    Some(match error.error_kind() {
        Some(ErrorKind::NotFound) => Refusal::NotFound,
        Some(ErrorKind::Forbidden) => Refusal::Forbidden,
        Some(ErrorKind::LimitExceeded(_)) => Refusal::TooMany,
        Some(ErrorKind::UnsupportedRoomVersion | ErrorKind::IncompatibleRoomVersion(_)) => {
            Refusal::Unsupported
        }
        // Not a word on the room, from a server that lacks the call.
        Some(ErrorKind::Unrecognized) => return None,
        // Servers that know of no server in the room word it each their way.
        _ if error.status_code.as_u16() == 404 => Refusal::NotFound,
        _ if error.status_code.as_u16() == 403 => Refusal::Forbidden,
        _ => return None,
    })
}

impl LoomClient {
    /// The room `address` leads to. Asks this account's own server only,
    /// which asks the servers named, and joins nothing. `via` is the link's.
    pub async fn find_room(
        &self,
        address: &str,
        via: &[String],
    ) -> Result<std::result::Result<FoundRoom, Refusal>> {
        let (room_id, via) = if let Some(alias) = full_alias(address) {
            let asked = timeout(self.client.resolve_room_alias(&alias), LOOKUP);
            let found = match asked.await.context("the server did not answer")? {
                Ok(found) => found,
                Err(e) => {
                    return match refusal(e.as_client_api_error()) {
                        Some(why) => Ok(Err(why)),
                        None => Err(e).sdk(),
                    };
                }
            };
            // The person will be asked about the alias, but a server that
            // answers with something else than a room is not believed.
            let Some(id) = full_room_id(found.room_id.as_str()) else {
                return Ok(Err(Refusal::NotFound));
            };
            let known = found.servers.iter().map(|s| s.as_str());
            (id, servers(Some(alias.server_name()), known, via))
        } else {
            let id = full_room_id(address).context("not a room's address")?;
            let via = servers(id.server_name(), [], via);
            (id, via)
        };
        let mut found = FoundRoom {
            room_id: room_id.to_string(),
            via: via.iter().map(ToString::to_string).collect(),
            name: None,
            topic: None,
            is_space: false,
            entry: Entry::Join,
        };
        let request = get_summary::v1::Request::new(OwnedRoomOrAliasId::from(room_id.clone()), via);
        // Not every server has this call or tells of a room this account is
        // not in. The person can still try.
        let Ok(Ok(response)) = timeout(self.client.send(request).into_future(), SUMMARY).await
        else {
            return Ok(Ok(found));
        };
        let summary = response.summary;
        if summary.room_id != room_id {
            return Ok(Ok(found));
        }
        let state = self.client.get_room(&room_id).map(|r| r.state());
        found.name = summary
            .name
            .map(|n| clean_line(&n, NAME_LIMIT))
            .filter(|n| !n.is_empty());
        found.topic = summary.topic.and_then(|t| clean_text(&t, TOPIC_LIMIT));
        found.is_space = summary.room_type == Some(RoomType::Space);
        found.entry = match &summary.join_rule {
            // An invite lets in whatever the rule.
            _ if state == Some(RoomState::Invited) => Entry::Join,
            JoinRuleSummary::Invite | JoinRuleSummary::Private => Entry::InviteOnly,
            JoinRuleSummary::Knock => Entry::Ask,
            JoinRuleSummary::KnockRestricted(rule)
                if !rule.allowed_room_ids.iter().any(|id| {
                    self.client
                        .get_room(id)
                        .is_some_and(|r| r.state() == RoomState::Joined)
                }) =>
            {
                Entry::Ask
            }
            _ => Entry::Join,
        };
        Ok(Ok(found))
    }

    /// One answer at a time for a room: a second tap waits, and finds what
    /// the first came to.
    async fn answering(&self, room: &OwnedRoomId) -> tokio::sync::OwnedMutexGuard<()> {
        let one = self
            .joining
            .lock()
            .unwrap()
            .entry(room.clone())
            .or_default()
            .clone();
        one.lock_owned().await
    }

    /// Joins the room `room_id`, for the person's own yes to its address.
    /// Asks nothing of the server when this account is in it already.
    pub async fn join_room(
        &self,
        room_id: &str,
        via: &[String],
    ) -> Result<std::result::Result<(), Refusal>> {
        let id = full_room_id(room_id).context("not a room's ID")?;
        let _one = self.answering(&id).await;
        let state = || self.client.get_room(&id).map(|r| r.state());
        if state() == Some(RoomState::Joined) {
            return Ok(Ok(()));
        }
        let via = joined_via(&id, via);
        let asked = OwnedRoomOrAliasId::from(id.clone());
        let join = self.client.join_room_by_id_or_alias(&asked, &via);
        match timeout(join, ANSWER).await {
            Ok(Ok(room)) => {
                ensure!(room.room_id() == id, "The server joined a different room");
                crate::room_details::joined(&self.client, [&id]).await;
                self.room_changed(&room);
                Ok(Ok(()))
            }
            // The answer was lost, but sync has told since.
            _ if state() == Some(RoomState::Joined) => Ok(Ok(())),
            Ok(Err(e)) => match refusal(e.as_client_api_error()) {
                Some(why) => Ok(Err(why)),
                None => Err(e).sdk(),
            },
            Err(_) => bail!("the server did not answer"),
        }
    }

    /// Asks to be let into the room `room_id`, for the person's own tap.
    /// Everyone in the room can read `reason`. Sends nothing when this
    /// account is in the room, invited to it or asking already.
    pub async fn ask_to_join(
        &self,
        room_id: &str,
        via: &[String],
        reason: Option<&str>,
    ) -> Result<std::result::Result<(), Refusal>> {
        let id = full_room_id(room_id).context("not a room's ID")?;
        let reason = given(reason)?;
        let _one = self.answering(&id).await;
        let settled = || {
            self.client.get_room(&id).is_some_and(|r| {
                matches!(
                    r.state(),
                    RoomState::Joined | RoomState::Invited | RoomState::Knocked
                )
            })
        };
        if settled() {
            return Ok(Ok(()));
        }
        let via = joined_via(&id, via);
        let knock = self.client.knock(id.clone().into(), reason, via);
        match timeout(knock, ANSWER).await {
            Ok(Ok(room)) => {
                ensure!(room.room_id() == id, "The server asked a different room");
                self.room_changed(&room);
                Ok(Ok(()))
            }
            _ if settled() => Ok(Ok(())),
            Ok(Err(e)) => match refusal(e.as_client_api_error()) {
                Some(why) => Ok(Err(why)),
                None => Err(e).sdk(),
            },
            Err(_) => bail!("the server did not answer"),
        }
    }

    /// Takes back this account's request to join, and only that: see
    /// [`Self::withdraw`]. One that was turned down meanwhile is gone
    /// already. One that was accepted is an invite now, and is not declined
    /// by a tap that was not about it.
    pub async fn withdraw_request(&self, room_id: &str) -> Result<()> {
        let room = self.room(room_id)?;
        let _one = self.answering(&room.room_id().to_owned()).await;
        match room.state() {
            RoomState::Left | RoomState::Banned => {
                self.room_changed(&room);
                Ok(())
            }
            RoomState::Knocked => self.withdraw(&room).await,
            _ => bail!("You are not asking to join this chat"),
        }
    }

    /// Whether this account has an invite to the room that the list leaves
    /// out, because someone it ignores sent it (#252). A request to join that
    /// such a person accepted is gone from the list, but was not turned down.
    pub async fn hidden_invite(&self, room_id: &str) -> Result<bool> {
        self.load_ignored().await?;
        let room = self.room(room_id)?;
        if room.state() != RoomState::Invited {
            return Ok(false);
        }
        let by = crate::inviter(&room).await;
        Ok(by.is_some_and(|by| self.ignored.borrow().contains(&by)))
    }
}

/// The servers a found room came with, checked again: they went through the
/// app. The room ID's own is first, as [`LoomClient::find_room`] has it.
fn joined_via(id: &RoomId, via: &[String]) -> Vec<OwnedServerName> {
    let mut all: Vec<OwnedServerName> = id
        .server_name()
        .map(ToOwned::to_owned)
        .into_iter()
        .collect();
    for server in via.iter().take(2 * VIA_MAX + 1) {
        if server.len() <= 255
            && server_name(server)
            && let Ok(server) = ServerName::parse(server)
            && !all.contains(&server)
        {
            all.push(server);
        }
    }
    all
}

#[cfg(all(test, not(target_family = "wasm")))]
mod tests {
    use super::{Entry, FoundRoom, Refusal, full_alias, full_room_id, servers};
    use crate::{LoomClient, RoomSummary, room_details::tests::sync};
    use matrix_sdk::{RoomState, test_utils::mocks::MatrixMockServer};
    use serde_json::{Value, json};
    use std::time::Duration;
    use wiremock::{
        Mock, ResponseTemplate,
        matchers::{method, path_regex},
    };

    const CLUB: &str = "!club:else.test";
    const ALIAS: &str = "#allotment:else.test";

    async fn account() -> (MatrixMockServer, matrix_sdk::Client, LoomClient) {
        let server = crate::tests::own_server().await;
        let client = server.client_builder().build().await;
        let loom = LoomClient::new(client.clone(), std::env::temp_dir());
        (server, client, loom)
    }

    /// Answers every `verb` call whose path matches with `code` and `body`.
    async fn answers(server: &MatrixMockServer, verb: &str, path: &str, code: u16, body: Value) {
        Mock::given(method(verb))
            .and(path_regex(path))
            .respond_with(ResponseTemplate::new(code).set_body_json(body))
            .mount(server.server())
            .await;
    }

    const JOIN: &str = "/join/";
    const KNOCK: &str = "/knock/";
    const LEAVE: &str = "/leave$";

    fn error(code: &str) -> Value {
        json!({"errcode": code, "error": "no"})
    }

    async fn alias_leads_to(server: &MatrixMockServer, room: &str) {
        let body = json!({"room_id": room, "servers": ["else.test", "third.test"]});
        answers(server, "GET", "/directory/room/", 200, body).await;
    }

    async fn says_of_itself(server: &MatrixMockServer, more: Value) {
        let mut body = json!({"room_id": CLUB, "num_joined_members": 12, "world_readable": false,
            "guest_can_join": false, "join_rule": "public"});
        for (k, v) in more.as_object().unwrap() {
            body[k] = v.clone();
        }
        answers(server, "GET", "/summary|/room_summary/", 200, body).await;
    }

    /// Each request to a path that holds `part`: its path, its query and
    /// its body.
    async fn asked(server: &MatrixMockServer, part: &str) -> Vec<(String, String, Value)> {
        let all = server.server().received_requests().await.unwrap();
        all.iter()
            .filter(|r| r.url.path().contains(part))
            .map(|r| {
                let decoded = r.url.path().replace("%21", "!").replace("%3A", ":");
                let query = r.url.query().unwrap_or_default().to_owned();
                (decoded, query, r.body_json().unwrap_or_default())
            })
            .collect()
    }

    async fn rows(loom: &LoomClient) -> Vec<RoomSummary> {
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        let stop = crate::SubscriptionStop::default();
        loom.subscribe_rooms_until(stop.clone(), move |rooms| tx.send(rooms).is_ok())
            .await
            .unwrap();
        let rows = tokio::time::timeout(Duration::from_secs(10), rx.recv()).await;
        stop.cancel();
        rows.unwrap().unwrap()
    }

    fn state_of(client: &matrix_sdk::Client) -> Option<RoomState> {
        let id = matrix_sdk::ruma::RoomId::parse(CLUB).unwrap();
        client.get_room(&id).map(|r| r.state())
    }

    #[test]
    fn an_address_is_taken_only_when_strictly_written() {
        for ok in [
            "#allotment:else.test",
            "#a/b?c:[2001:db8::1]:8448",
            "#a:10.0.0.1",
        ] {
            assert!(full_alias(ok).is_some(), "{ok}");
        }
        let hash = format!("!{}", "aZ0-_".repeat(9).split_at(43).0);
        for ok in [CLUB, hash.as_str()] {
            assert!(full_room_id(ok).is_some(), "{ok}");
        }
        let long = format!("{}:else.test", "a".repeat(250));
        for bad in [
            "",
            "allotment",
            ":else.test",
            "a:",
            "a: else.test",
            "a b:else.test",
            "a:else.test ",
            "a:else.test/x",
            "a:else.test:port",
            "a:else.test:8448:1",
            "a:els\u{435}.test",
            "\u{430}llotment:else.test",
            "a\u{202e}:else.test",
            "a\u{200b}:else.test",
            "a:else.test\n",
            "a:else_test",
            "a:[else.test]",
            "a:else.test?via=x",
            long.as_str(),
        ] {
            assert!(full_alias(&format!("#{bad}")).is_none(), "{bad:?}");
            assert!(full_room_id(&format!("!{bad}")).is_none(), "{bad:?}");
        }
        // A user, a room of the other kind, and a hash of another length.
        assert!(full_alias(CLUB).is_none() && full_room_id(ALIAS).is_none());
        assert!(full_alias("@a:else.test").is_none() && full_room_id("@a:else.test").is_none());
        assert!(full_room_id(&hash[..43]).is_none() && full_alias("#allotment").is_none());
    }

    #[test]
    fn a_link_cannot_crowd_out_the_address_own_server() {
        let link: Vec<String> = [
            "else.test",
            "bad host",
            "a.test",
            "b.test/x",
            "c.test",
            "d.test",
        ]
        .map(String::from)
        .to_vec();
        let own = matrix_sdk::ruma::server_name!("else.test");
        assert_eq!(
            servers(Some(own), ["k.test"], &link),
            ["else.test", "k.test", "a.test", "c.test"]
        );
    }

    #[tokio::test]
    async fn an_alias_is_looked_up_and_nothing_is_joined() {
        let (server, client, loom) = account().await;
        alias_leads_to(&server, CLUB).await;
        says_of_itself(
            &server,
            json!({"name": "Allot\u{202e}ment\nrota", "topic": "Water\u{0} on\nMondays",
                "avatar_url": "mxc://else.test/face"}),
        )
        .await;
        let found = loom.find_room(ALIAS, &["link.test".into()]).await.unwrap();
        assert_eq!(
            found.unwrap(),
            FoundRoom {
                room_id: CLUB.into(),
                via: ["else.test", "third.test", "link.test"]
                    .map(String::from)
                    .into(),
                name: Some("Allotment rota".into()),
                topic: Some("Water on\nMondays".into()),
                is_space: false,
                entry: Entry::Join,
            }
        );
        assert!(asked(&server, JOIN).await.is_empty() && asked(&server, KNOCK).await.is_empty());
        assert_eq!(state_of(&client), None);
    }

    #[tokio::test]
    async fn the_join_rule_says_whether_to_join_or_ask() {
        for (rule, entry) in [
            (json!({"join_rule": "public"}), Entry::Join),
            (json!({"join_rule": "knock"}), Entry::Ask),
            (json!({"join_rule": "invite"}), Entry::InviteOnly),
            (json!({"join_rule": "test.new"}), Entry::Join),
            (
                json!({"join_rule": "restricted", "allowed_room_ids": ["!s:else.test"]}),
                Entry::Join,
            ),
            (
                json!({"join_rule": "knock_restricted", "allowed_room_ids": ["!s:else.test"]}),
                Entry::Ask,
            ),
            // In one of the spaces it lets in.
            (
                json!({"join_rule": "knock_restricted", "allowed_room_ids": ["!mine:else.test"]}),
                Entry::Join,
            ),
            // The words of another room are not this one's.
            (
                json!({"room_id": "!other:else.test", "join_rule": "knock"}),
                Entry::Join,
            ),
        ] {
            let (server, client, loom) = account().await;
            sync(&server, &client, json!({"join": {"!mine:else.test": {}}})).await;
            says_of_itself(&server, rule.clone()).await;
            let found = loom.find_room(CLUB, &[]).await.unwrap().unwrap();
            assert_eq!(found.entry, entry, "{rule}");
        }
        // Nothing said: joining can still be tried.
        let (server, _, loom) = account().await;
        answers(&server, "GET", "summary", 404, error("M_UNRECOGNIZED")).await;
        let found = loom.find_room(CLUB, &[]).await.unwrap().unwrap();
        assert_eq!((found.entry, found.name), (Entry::Join, None));
    }

    #[tokio::test]
    async fn an_alias_nobody_has_or_that_leads_to_no_room_is_not_found() {
        let (server, _, loom) = account().await;
        answers(
            &server,
            "GET",
            "/directory/room/",
            404,
            error("M_NOT_FOUND"),
        )
        .await;
        let found = loom.find_room(ALIAS, &[]).await.unwrap();
        assert_eq!(found.unwrap_err(), Refusal::NotFound);

        let (server, _, loom) = account().await;
        alias_leads_to(&server, "!club\u{202e}:else.test").await;
        let found = loom.find_room(ALIAS, &[]).await.unwrap();
        assert_eq!(found.unwrap_err(), Refusal::NotFound);

        // Not an address: nothing is asked.
        let (server, _, loom) = account().await;
        for bad in ["@ann:else.test", "allotment", "#a b:else.test"] {
            assert!(loom.find_room(bad, &[]).await.is_err());
            assert!(loom.join_room(bad, &[]).await.is_err());
            assert!(loom.ask_to_join(bad, &[], None).await.is_err());
        }
        assert!(
            server
                .server()
                .received_requests()
                .await
                .unwrap()
                .is_empty()
        );
    }

    #[tokio::test]
    async fn two_taps_join_a_room_once_through_the_servers_it_was_found_with() {
        let (server, client, loom) = account().await;
        Mock::given(method("POST"))
            .and(path_regex(JOIN))
            .respond_with(
                ResponseTemplate::new(200)
                    .set_body_json(json!({"room_id": CLUB}))
                    .set_delay(Duration::from_millis(200)),
            )
            .mount(server.server())
            .await;
        let via = ["third.test".to_owned(), "bad host".into()];
        let (a, b) = tokio::join!(loom.join_room(CLUB, &via), loom.join_room(CLUB, &via));
        a.unwrap().unwrap();
        b.unwrap().unwrap();
        assert_eq!(state_of(&client), Some(RoomState::Joined));
        // In it already.
        loom.join_room(CLUB, &[]).await.unwrap().unwrap();
        loom.ask_to_join(CLUB, &[], None).await.unwrap().unwrap();
        let joins = asked(&server, JOIN).await;
        assert_eq!(joins.len(), 1);
        assert!(joins[0].0.ends_with(CLUB), "{joins:?}");
        assert!(joins[0].1.contains("else.test") && joins[0].1.contains("third.test"));
        assert!(!joins[0].1.contains("bad"));
        assert!(asked(&server, KNOCK).await.is_empty());
    }

    #[tokio::test]
    async fn a_refused_join_says_why() {
        for (code, kind, why) in [
            (404, "M_NOT_FOUND", Some(Refusal::NotFound)),
            (404, "M_UNKNOWN", Some(Refusal::NotFound)),
            (403, "M_FORBIDDEN", Some(Refusal::Forbidden)),
            (
                400,
                "M_UNSUPPORTED_ROOM_VERSION",
                Some(Refusal::Unsupported),
            ),
            (400, "M_UNKNOWN", None),
        ] {
            let (server, client, loom) = account().await;
            answers(&server, "POST", JOIN, code, error(kind)).await;
            let joined = loom.join_room(CLUB, &[]).await;
            assert_eq!(joined.ok().map(|r| r.unwrap_err()), why, "{code} {kind}");
            assert_eq!(state_of(&client), None);
        }
    }

    #[tokio::test]
    async fn asking_sends_one_knock_with_its_reason_and_waits() {
        let (server, client, loom) = account().await;
        answers(&server, "POST", KNOCK, 200, json!({"room_id": CLUB})).await;
        assert!(
            loom.ask_to_join(CLUB, &[], Some(&"a".repeat(501)))
                .await
                .is_err()
        );
        assert!(asked(&server, KNOCK).await.is_empty());
        for _ in 0..2 {
            loom.ask_to_join(CLUB, &["third.test".into()], Some(" I dig\u{202e}\n too "))
                .await
                .unwrap()
                .unwrap();
        }
        let knocks = asked(&server, KNOCK).await;
        assert_eq!(knocks.len(), 1);
        assert!(knocks[0].0.ends_with(CLUB) && knocks[0].1.contains("third.test"));
        assert_eq!(knocks[0].2, json!({"reason": "I dig too"}));
        assert_eq!(state_of(&client), Some(RoomState::Knocked));
        // Without one, none is sent.
        let (server, _, loom) = account().await;
        answers(&server, "POST", KNOCK, 200, json!({"room_id": CLUB})).await;
        loom.ask_to_join(CLUB, &[], Some("  "))
            .await
            .unwrap()
            .unwrap();
        assert_eq!(asked(&server, KNOCK).await[0].2, json!({}));
        // Refused.
        let (server, client, loom) = account().await;
        answers(&server, "POST", KNOCK, 403, error("M_FORBIDDEN")).await;
        let refused = loom.ask_to_join(CLUB, &[], None).await.unwrap();
        assert_eq!(refused.unwrap_err(), Refusal::Forbidden);
        assert_eq!(state_of(&client), None);
    }

    /// The room as it is told of to someone who asked to join it, by a
    /// server that has it name another room as its predecessor.
    fn knocked(me: &str) -> Value {
        json!({"knock": {CLUB: {"knock_state": {"events": [
            {"type": "m.room.create", "state_key": "", "sender": "@mallory:else.test",
             "content": {"room_version": "10", "creator": "@mallory:else.test",
                "predecessor": {"room_id": "!family:loom.test", "event_id": "$last"}}},
            {"type": "m.room.name", "state_key": "", "sender": "@mallory:else.test",
             "content": {"name": "Allotment rota"}},
            {"type": "m.room.avatar", "state_key": "", "sender": "@mallory:else.test",
             "content": {"url": "mxc://else.test/face"}},
            {"type": "m.room.member", "state_key": me, "sender": me,
             "content": {"membership": "knock"}},
        ]}}}})
    }

    #[tokio::test]
    async fn a_request_waits_across_a_restart_and_is_withdrawn_alone() {
        let dir = std::env::temp_dir().join(format!(
            "loom-knock-{}",
            matrix_sdk::ruma::TransactionId::new()
        ));
        let server = crate::tests::own_server().await;
        let open = async || {
            let builder = server.client_builder();
            let client = builder
                .on_builder(|b| b.sqlite_store(&dir, None))
                .build()
                .await;
            (client.clone(), LoomClient::new(client, dir.clone()))
        };
        {
            let (client, loom) = open().await;
            let me = client.user_id().unwrap().to_string();
            sync(
                &server,
                &client,
                json!({"join": {"!family:loom.test": {"state": {"events": [
                {"type": "m.room.member", "state_key": me, "sender": me, "event_id": "$join",
                 "origin_server_ts": 1, "content": {"membership": "join"}}]}}}}),
            )
            .await;
            sync(&server, &client, knocked(&me)).await;
            loom.stop().await;
        }
        let (client, loom) = open().await;
        let row = rows(&loom)
            .await
            .into_iter()
            .find(|r| r.id == CLUB)
            .unwrap();
        assert!(row.invite && row.asked);
        assert_eq!(
            (row.name.as_str(), row.inviter, row.avatar),
            ("Allotment rota", None, None)
        );
        // Nothing of the room is loaded, and a push from it says nothing.
        loom.fill_preview(CLUB).await.unwrap();
        server.mock_sync().ok(|_| {}).mount().await;
        assert!(matches!(
            loom.notification(CLUB, "$x").await.unwrap(),
            crate::actions::PushResult::Filtered
        ));

        // A server that fails keeps it waiting.
        let refused = Mock::given(method("POST"))
            .and(path_regex(LEAVE))
            .respond_with(ResponseTemplate::new(400).set_body_json(error("M_UNKNOWN")))
            .mount_as_scoped(server.server())
            .await;
        assert!(loom.withdraw_request(CLUB).await.is_err());
        assert_eq!(state_of(&client), Some(RoomState::Knocked));
        drop(refused);

        let before = asked(&server, "/leave").await.len();
        answers(&server, "POST", LEAVE, 200, json!({})).await;
        answers(&server, "POST", "/forget$", 200, json!({})).await;
        loom.withdraw_request(CLUB).await.unwrap();
        let left = asked(&server, "/leave").await;
        assert_eq!(left.len(), before + 1);
        assert!(
            left.iter().all(|(path, ..)| path.contains(CLUB)),
            "{left:?}"
        );
        assert_eq!(asked(&server, "/forget").await.len(), 1);
        assert!(!rows(&loom).await.iter().any(|r| r.id == CLUB));
        let family = client.get_room(matrix_sdk::ruma::room_id!("!family:loom.test"));
        assert_eq!(family.unwrap().state(), RoomState::Joined);
        // Only ever a request: a chat is not left by it.
        assert!(loom.withdraw_request("!family:loom.test").await.is_err());
        loom.stop().await;
        let _ = std::fs::remove_dir_all(dir);
    }

    /// A space's room goes to Channels by itself (#42), but not one this
    /// account is only asking to join, whatever its space says.
    #[tokio::test]
    async fn a_spaces_room_asked_to_join_is_no_channel_until_it_is_joined() {
        let (server, client, loom) = account().await;
        let me = client.user_id().unwrap().to_string();
        let state = |kind: &str, key: &str, content: Value| {
            json!({"type": kind, "state_key": key, "sender": "@noor:loom.test",
                "event_id": format!("${kind}{}", key.len()), "origin_server_ts": 1,
                "content": content})
        };
        let mine = |key: &str| state("m.room.member", key, json!({"membership": "join"}));
        let hub = json!({"join": {"!hub:else.test": {
            "summary": {"m.joined_member_count": 5}, "state": {"events": [
            state("m.room.create", "", json!({"room_version": "10", "type": "m.space",
                "creator": "@noor:loom.test"})),
            state("m.room.name", "", json!({"name": "Allotments"})),
            state("m.space.child", CLUB, json!({"via": ["else.test"]})),
            mine(&me),
        ]}}}});
        sync(&server, &client, hub).await;
        sync(&server, &client, knocked(&me)).await;
        let club = async || rows(&loom).await.into_iter().find(|r| r.id == CLUB);
        let row = club().await.unwrap();
        assert!(row.asked && !row.is_channel);
        assert_eq!(row.server, None);
        let joined = json!({"join": {CLUB: {
        "summary": {"m.joined_member_count": 9},
        "state": {"events": [
            state("m.room.create", "", json!({"room_version": "10",
                "creator": "@noor:loom.test"})),
            state("m.room.name", "", json!({"name": "Allotment rota"})),
            mine("@noor:loom.test"),
            mine(&me),
        ]}}}});
        sync(&server, &client, joined).await;
        let row = club().await.unwrap();
        assert!(!row.asked && row.is_channel);
    }

    #[tokio::test]
    async fn an_accepted_request_is_an_invite_to_answer_and_a_denied_one_is_gone() {
        let (server, client, loom) = account().await;
        let me = client.user_id().unwrap().to_string();
        sync(&server, &client, knocked(&me)).await;
        sync(
            &server,
            &client,
            json!({"invite": {CLUB: {"invite_state": {"events": [
                {"type": "m.room.member", "state_key": me, "sender": "@fern:else.test",
                 "content": {"membership": "invite"}}]}}}}),
        )
        .await;
        let row = rows(&loom)
            .await
            .into_iter()
            .find(|r| r.id == CLUB)
            .unwrap();
        assert!(row.invite && !row.asked);
        assert_eq!(row.inviter.as_deref(), Some("@fern:else.test"));
        assert!(!loom.hidden_invite(CLUB).await.unwrap());
        // Accepted by someone this account ignores, it is not shown, and that
        // is all that tells it from one that was turned down.
        LoomClient::replace_ignored(
            &loom.ignored,
            &json!({"ignored_users": {"@fern:else.test": {}}}),
        );
        assert!(rows(&loom).await.is_empty());
        assert!(loom.hidden_invite(CLUB).await.unwrap());
        // A tap on Cancel request that comes late declines nothing.
        assert!(loom.withdraw_request(CLUB).await.is_err());
        assert!(asked(&server, JOIN).await.is_empty() && asked(&server, "/leave").await.is_empty());

        let (server, client, loom) = account().await;
        let me = client.user_id().unwrap().to_string();
        sync(&server, &client, knocked(&me)).await;
        assert!(rows(&loom).await.iter().any(|r| r.asked));
        let denied = json!({"type": "m.room.member", "state_key": me, "sender": "@fern:else.test",
            "event_id": "$no", "origin_server_ts": 2, "content": {"membership": "leave"}});
        sync(
            &server,
            &client,
            json!({"leave": {CLUB: {"timeline": {"events": [denied]}}}}),
        )
        .await;
        assert!(rows(&loom).await.is_empty());
        LoomClient::replace_ignored(
            &loom.ignored,
            &json!({"ignored_users": {"@fern:else.test": {}}}),
        );
        assert!(!loom.hidden_invite(CLUB).await.unwrap());
        loom.withdraw_request(CLUB).await.unwrap();
        assert!(asked(&server, "/leave").await.is_empty());
    }
}
