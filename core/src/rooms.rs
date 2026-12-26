//! Starting chats: a direct chat with one Matrix user, a new group, and the
//! people search both pick from (#243).
//!
//! Who someone is, is their Matrix ID and nothing else: it is taken only
//! when strictly written, and a name or photo that a directory or a profile
//! gives for it is shown as plain text and Matrix media, never trusted to
//! say who they are.

use std::{collections::HashSet, time::Duration};

use anyhow::{Result, bail, ensure};
use matrix_sdk::{
    Room, RoomState,
    ruma::{
        OwnedMxcUri, OwnedRoomId, OwnedUserId, RoomId, UserId,
        api::{
            client::room::create_room::v3::{Request, RoomPreset},
            error::ErrorKind,
        },
        events::{
            InitialStateEvent,
            direct::{DirectEventContent, DirectUserIdentifier},
            room::{avatar::RoomAvatarEventContent, encryption::RoomEncryptionEventContent},
        },
    },
};

use matrix_sdk_common::timeout::timeout;

use crate::{
    Instant, LoomClient, SdkResult, avatar_source, bridge_accounts, own_bridge_bot,
    pins::{clean_line, name_beside_id},
};

/// The longest name given to a group, in characters.
const GROUP_NAME_MAX: usize = 255;

/// How often, and for how long in all, a new chat is tried to be listed as
/// a direct chat before the person is told it isn't.
const DIRECT_TRIES: u64 = 3;
const DIRECT_PATIENCE: Duration = Duration::from_secs(if cfg!(test) { 6 } else { 15 });

/// How often the SDK, while it creates a chat, is looked in on for a room
/// that is there already.
const CREATE_CHECK: Duration = Duration::from_millis(if cfg!(test) { 500 } else { 3000 });

const NOT_LISTED: &str = "the chat was created but could not be saved as a direct chat; try again";

/// Someone a chat can be started with: a homeserver directory result, or
/// the owner of a Matrix ID typed in full.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DirectoryUser {
    pub user_id: String,
    /// What they call themselves, as one plain line; never something
    /// written as another Matrix ID.
    pub name: Option<String>,
    /// A source for `media_bytes`: Matrix media only.
    pub avatar: Option<String>,
}

/// A server name as the spec writes one: a hostname or an IPv4 address
/// (letters, digits, `-` and `.`), or an IPv6 address in brackets, and an
/// optional port.
pub(crate) fn server_name(text: &str) -> bool {
    let (host, port) = match text.strip_prefix('[') {
        Some(rest) => match rest.split_once(']') {
            Some((address, after)) => {
                let plain = !address.is_empty()
                    && address.len() <= 45
                    && address
                        .bytes()
                        .all(|b| b.is_ascii_hexdigit() || matches!(b, b':' | b'.'));
                if !plain {
                    return false;
                }
                match after.strip_prefix(':') {
                    Some(port) => (address, Some(port)),
                    None if after.is_empty() => (address, None),
                    None => return false,
                }
            }
            None => return false,
        },
        None => match text.split_once(':') {
            Some((host, port)) => (host, Some(port)),
            None => (text, None),
        },
    };
    let named = text.starts_with('[')
        || (!host.is_empty()
            && host
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'.')));
    named
        && port.is_none_or(|p| (1..=5).contains(&p.len()) && p.bytes().all(|b| b.is_ascii_digit()))
}

/// A Matrix ID typed in full (`@name:server`), or None for anything else.
/// Strictly: at most 255 bytes, a name of visible ASCII (the characters
/// any ID has ever been allowed, so no spaces, no control or invisible
/// characters and no look-alike letters), and a well-formed server name.
/// Ruma alone takes much more.
pub(crate) fn full_user_id(text: &str) -> Option<OwnedUserId> {
    let (name, server) = text.strip_prefix('@')?.split_once(':')?;
    let strict = text.len() <= 255
        && !name.is_empty()
        && name.bytes().all(|b| matches!(b, 0x21..=0x39 | 0x3b..=0x7e))
        && server_name(server);
    UserId::parse(text).ok().filter(|_| strict)
}

/// The same, for an ID a chat is about to be started with.
fn strict_user_id(text: &str) -> Result<OwnedUserId> {
    let text = text.trim();
    match full_user_id(text) {
        Some(id) => Ok(id),
        None => bail!("{text:?} is not a Matrix ID"),
    }
}

/// A profile's photo as a `media_bytes` source, when it is Matrix media.
/// Anything else a profile points at is never fetched.
fn shown_avatar(url: Option<&str>) -> Option<String> {
    let url = OwnedMxcUri::from(url?);
    url.is_valid().then(|| avatar_source(&url)).flatten()
}

/// Whether `room` is this account's chat with `user` and nobody else:
/// `user` is in it or invited, by the room's member state, and no one
/// besides the two is. The one exception is the bot of one of this
/// account's own bridges, named in its own `accounts` data and living on
/// a server only that bridge host has. What the room says of its members
/// (its "service members") exempts nobody: whoever may send state there
/// can list themselves. Fails when the members can't be asked for: opening the
/// room could send to people who aren't `user`, and making another could
/// leave two chats with them.
pub(crate) async fn only_with(
    room: &Room,
    user: &UserId,
    accounts: &serde_json::Value,
) -> Result<bool> {
    // Asked of the server: the SDK's own list leaves out, without a word,
    // whoever's member event it can't read.
    let Ok(here) = crate::members::on_server(room).await else {
        bail!("couldn't check who is in your chat with {user}; try again");
    };
    let me = room.own_user_id().as_str();
    let others = here.people.iter().map(|(id, _)| id.as_str());
    let mut found = false;
    for id in others.chain(here.unreadable.iter().map(String::as_str)) {
        if id == user.as_str() {
            found = true;
        } else if id != me && !own_bridge_bot(accounts, id, None) {
            return Ok(false);
        }
    }
    Ok(found)
}

impl LoomClient {
    /// Stops a chat that was just created from being used unless it is
    /// encrypted. Encryption is asked for in the creation itself, and the SDK
    /// then holds the room encrypted whatever the server answers; should that
    /// ever not be so, the room is left and the failure said, so nothing is
    /// sent to it in the clear.
    async fn encrypted(&self, room: Room) -> Result<String> {
        if !room.encryption_state().is_encrypted() {
            let _ = self.leave_room(room.room_id().as_str()).await;
            bail!("the chat was created without encryption, so it was left and nothing was sent");
        }
        Ok(room.room_id().to_string())
    }

    /// Whether an old direct chat with `user` is one to open again: a chat
    /// started here is encrypted, so one that is not is passed over for a
    /// new one. The exception is someone on a bridge's own server, which
    /// has no other chat to offer. Fails when it can't be told, for the
    /// same reasons as [`only_with`]. That exception is not made for a
    /// `guarded` chat that people outside it could come to read.
    async fn reopens(&self, room: &Room, user: &UserId, guarded: bool) -> Result<bool> {
        let server = user.server_name().as_str();
        if server == "beeper.local" || server.ends_with(".localhost") {
            return Ok(!guarded
                || room.latest_encryption_state().await.sdk()?.is_encrypted()
                || !self.open_to_others(room).await?);
        }
        match room.latest_encryption_state().await {
            Ok(state) if state.is_encrypted() => Ok(true),
            Ok(state) if !state.is_unknown() => Ok(false),
            _ => bail!("couldn't check that your chat with {user} is encrypted; try again"),
        }
    }

    /// Invites `user` to a chat this account had with them and is now alone
    /// in, an encrypted one before any other, and returns it. None when there
    /// is no such chat, or none this account may invite them to. An
    /// unencrypted one that people outside it could come to read is none.
    async fn invited_back(
        &self,
        user: &UserId,
        started: &[OwnedRoomId],
    ) -> Result<Option<OwnedRoomId>> {
        let listed = self.client.get_dm_rooms(user);
        let rooms = listed.chain(started.iter().filter_map(|id| self.client.get_room(id)));
        let mut left = Vec::new();
        for room in rooms {
            if room.state() != RoomState::Joined || room.is_tombstoned() {
                continue;
            }
            let Ok(here) = crate::members::on_server(&room).await else {
                bail!("couldn't check who is in your chat with {user}; try again");
            };
            let me = room.own_user_id();
            if !here.unreadable.is_empty() || here.people.iter().any(|(id, _)| id != me) {
                continue;
            }
            let encryption = room.latest_encryption_state().await.sdk()?;
            ensure!(
                !encryption.is_unknown(),
                "couldn't check that your chat with {user} is encrypted; try again"
            );
            let plain = !encryption.is_encrypted();
            if !(plain && self.open_to_others(&room).await?) {
                left.push((plain, room));
            }
        }
        left.sort_by_key(|(plain, _)| *plain);
        for (_, room) in left {
            match room.invite_user_by_id(user).await {
                Ok(()) => return Ok(Some(room.room_id().to_owned())),
                // They are banned from it, or this account may not invite.
                Err(e) if matches!(e.client_api_error_kind(), Some(ErrorKind::Forbidden)) => {}
                Err(e) => return Err(e).sdk(),
            }
        }
        Ok(None)
    }

    /// Has the account's `m.direct` list `room` as a chat with `user`,
    /// which the SDK tries once as it creates the room, and says nothing of
    /// when it fails. The server is asked before each write: writing again
    /// what it already took would list the room twice. Gives up `within` that
    /// long: the SDK would go on for many minutes with a server that answers
    /// with an error of its own.
    async fn listed_direct(&self, room: &RoomId, user: &UserId, within: Duration) -> Result<()> {
        let account = self.client.account();
        let list = async {
            for tried in 0..DIRECT_TRIES {
                if tried > 0 {
                    crate::sleep(Duration::from_millis(500 * tried)).await;
                }
                // Neither no answer nor one that can't be read is an empty
                // list, which would be written over the account's own.
                let listed = match account
                    .fetch_account_data_static::<DirectEventContent>()
                    .await
                {
                    Ok(None) => false,
                    Ok(Some(raw)) => match raw.deserialize() {
                        Ok(direct) => direct
                            .get(<&DirectUserIdentifier>::from(user))
                            .is_some_and(|rooms| rooms.iter().any(|r| r == room)),
                        Err(_) => return false,
                    },
                    Err(_) => continue,
                };
                if listed || account.mark_as_dm(room, &[user.to_owned()]).await.is_ok() {
                    return true;
                }
            }
            false
        };
        ensure!(timeout(list, within).await.unwrap_or(false), NOT_LISTED);
        Ok(())
    }

    /// Creates the encrypted chat with `user`, and returns it with the time
    /// left to list it in `m.direct`.
    ///
    /// The SDK lists the room itself before it hands it over, and while the
    /// server answers that with an error it goes on trying for up to 15
    /// minutes. So a room that turns up meanwhile is taken without waiting
    /// for that, once the server says it is a chat with them alone: sync may
    /// bring others. `started` has every room it could be from the moment it
    /// is there, for a next try to pick from the same way.
    async fn created_direct(
        &self,
        user: &UserId,
        accounts: &serde_json::Value,
        started: &mut Vec<OwnedRoomId>,
    ) -> Result<(Room, Duration)> {
        let rooms = self.client.rooms();
        let before: HashSet<_> = rooms.iter().map(|r| r.room_id().to_owned()).collect();
        // Asks for encryption and marks the room in `m.direct`.
        let mut creating = std::pin::pin!(self.client.create_dm(user));
        let mut others = HashSet::new();
        let mut seen = None;
        loop {
            if let Ok(room) = timeout(&mut creating, CREATE_CHECK).await {
                return Ok((room.sdk()?, DIRECT_PATIENCE));
            }
            let mut new = self.client.joined_rooms();
            new.retain(|room| {
                let id = room.room_id();
                !before.contains(id)
                    && !others.contains(id)
                    && room.encryption_state().is_encrypted()
            });
            *started = new.iter().map(|r| r.room_id().to_owned()).collect();
            if new.is_empty() {
                seen = None;
                continue;
            }
            let Some(since) = seen else {
                // Just made, most likely: the SDK gets a while to list it.
                seen = Some(Instant::now());
                continue;
            };
            for room in new {
                match timeout(only_with(&room, user, accounts), CREATE_CHECK).await {
                    Ok(Ok(true)) => {
                        return Ok((room, DIRECT_PATIENCE.saturating_sub(since.elapsed())));
                    }
                    Ok(Ok(false)) => _ = others.insert(room.room_id().to_owned()),
                    // The server doesn't say.
                    _ => {}
                }
            }
            ensure!(since.elapsed() < DIRECT_PATIENCE, NOT_LISTED);
        }
    }

    /// The people `term` finds: the owner of a Matrix ID typed in full
    /// first, then the homeserver's user directory. This account is never
    /// listed. A typed ID is offered even when its server won't share the
    /// profile, as other clients do. A directory entry whose ID is not
    /// strictly written is left out.
    pub async fn find_people(&self, term: &str, limit: u64) -> Result<Vec<DirectoryUser>> {
        let term = term.trim();
        if term.is_empty() {
            return Ok(Vec::new());
        }
        let me = self.client.user_id();
        let mut found = Vec::new();
        if let Some(id) = full_user_id(term).filter(|id| Some(&**id) != me) {
            let profile = self.client.account().fetch_user_profile_of(&id).await.ok();
            let field = |name: &str| {
                profile
                    .as_ref()
                    .and_then(|p| p.get(name)?.as_str().map(str::to_owned))
            };
            found.push(DirectoryUser {
                name: field("displayname").and_then(|n| name_beside_id(&n, &id)),
                avatar: shown_avatar(field("avatar_url").as_deref()),
                user_id: id.to_string(),
            });
        }
        match self.client.search_users(term, limit).await {
            Ok(page) => {
                for user in page.results {
                    if Some(&*user.user_id) == me
                        || full_user_id(user.user_id.as_str()).is_none()
                        || found.iter().any(|f| f.user_id == user.user_id.as_str())
                    {
                        continue;
                    }
                    found.push(DirectoryUser {
                        name: user
                            .display_name
                            .and_then(|n| name_beside_id(&n, &user.user_id)),
                        avatar: shown_avatar(user.avatar_url.as_ref().map(|u| u.as_str())),
                        user_id: user.user_id.to_string(),
                    });
                }
            }
            // A server with its directory off still starts a chat by ID.
            Err(_) if !found.is_empty() => {}
            Err(e) => return Err(e).sdk(),
        }
        Ok(found)
    }

    /// The direct chat with `user_id`: one this account already has with
    /// them alone, or a new encrypted one they are invited to. A new room
    /// is created `is_direct` and added to `m.direct`, so every client
    /// lists it as a direct chat. Returns the room ID.
    ///
    /// An existing chat is one this account's own `m.direct` lists under
    /// their ID (the only thing the SDK's direct chats come from: a room
    /// that merely says it is direct is not one), that they are in or
    /// invited to by the room's member state, with nobody else in it. So is
    /// one this client started moments ago, which `m.direct` as synced does
    /// not list yet.
    ///
    /// Fails when the new chat can't be added to `m.direct`. It exists all
    /// the same, and trying again takes it up instead of making another.
    pub async fn start_direct_chat(&self, user_id: &str) -> Result<String> {
        self.direct_chat(user_id, false).await
    }

    /// [`Self::start_direct_chat`]; `guarded` passes over an unencrypted chat
    /// that people outside it could come to read, and invites `user` back to
    /// one they left or turned down before it makes another.
    pub(crate) async fn direct_chat(&self, user_id: &str, guarded: bool) -> Result<String> {
        let user = strict_user_id(user_id)?;
        ensure!(
            self.client.user_id() != Some(&*user),
            "that is this account"
        );
        // One at a time for each person: a second tap waits, and finds what
        // the first made.
        let started = self
            .started_chats
            .lock()
            .unwrap()
            .entry(user.clone())
            .or_default()
            .clone();
        let mut started = started.lock().await;
        // `m.direct` also keeps a room they have left or never joined, and
        // one others have since joined. Opening either would send to the
        // wrong people.
        let accounts = bridge_accounts(&self.client).await;
        for room in self.client.get_dm_rooms(&user) {
            // Sync lists it now, so it is a chat like any other.
            started.retain(|id| id != room.room_id());
            if only_with(&room, &user, &accounts).await?
                && self.reopens(&room, &user, guarded).await?
            {
                return Ok(room.room_id().to_string());
            }
        }
        for id in started.iter() {
            if let Some(room) = self.client.get_room(id)
                && room.state() == RoomState::Joined
                && only_with(&room, &user, &accounts).await?
                && self.reopens(&room, &user, guarded).await?
            {
                self.listed_direct(id, &user, DIRECT_PATIENCE).await?;
                return Ok(id.to_string());
            }
        }
        if guarded && let Some(id) = self.invited_back(&user, &started).await? {
            return Ok(id.to_string());
        }
        let (room, left) = self.created_direct(&user, &accounts, &mut started).await?;
        let id = room.room_id().to_owned();
        self.encrypted(room).await?;
        // Before anything else can fail.
        *started = vec![id.clone()];
        self.listed_direct(&id, &user, left).await?;
        Ok(id.to_string())
    }

    /// Creates an encrypted private group named `name`, invites `invite`
    /// (each a strictly written Matrix ID, once) and, given a PNG or JPEG
    /// `avatar`, sets it as the room's photo, without the metadata the
    /// file carried. Returns the room ID.
    pub async fn create_group(
        &self,
        name: &str,
        avatar: Option<Vec<u8>>,
        invite: &[String],
    ) -> Result<String> {
        let name = clean_line(name, usize::MAX);
        ensure!(!name.is_empty(), "a group needs a name");
        ensure!(
            name.chars().count() <= GROUP_NAME_MAX,
            "a group's name is at most {GROUP_NAME_MAX} characters"
        );
        let me = self.client.user_id();
        let mut people = Vec::<OwnedUserId>::new();
        for id in invite {
            let user = strict_user_id(id)?;
            if Some(&*user) != me && !people.contains(&user) {
                people.push(user);
            }
        }
        // Before anything is uploaded or created.
        let photo = avatar
            .map(|bytes| crate::photo::without_metadata(&bytes))
            .transpose()?;
        let mut initial_state = vec![
            InitialStateEvent::with_empty_state_key(
                RoomEncryptionEventContent::with_recommended_defaults(),
            )
            .to_raw_any(),
        ];
        if let Some((image_type, bytes)) = photo {
            let uploaded = self
                .client
                .media()
                .upload(&image_type, bytes, None)
                .await
                .sdk()?;
            let mut photo = RoomAvatarEventContent::new();
            photo.url = Some(uploaded.content_uri);
            initial_state.push(InitialStateEvent::with_empty_state_key(photo).to_raw_any());
        }
        let mut req = Request::new();
        req.name = Some(name);
        req.preset = Some(RoomPreset::PrivateChat);
        req.invite = people;
        req.initial_state = initial_state;
        self.encrypted(self.client.create_room(req).await.sdk()?)
            .await
    }
}

#[cfg(all(test, not(target_family = "wasm")))]
mod tests {
    use std::sync::{
        Arc, Mutex,
        atomic::{AtomicBool, AtomicU64, Ordering::SeqCst},
    };

    use matrix_sdk::{
        Client,
        ruma::{events::GlobalAccountDataEventType, mxc_uri},
        test_utils::mocks::MatrixMockServer,
    };
    use serde_json::{Value, json};
    use wiremock::{
        Mock, Request, ResponseTemplate,
        matchers::{method, path, path_regex},
    };

    use super::*;

    type Bodies = Arc<Mutex<Vec<Value>>>;

    async fn account(server: &MatrixMockServer) -> (Client, LoomClient) {
        let client = server.client_builder().build().await;
        let loom = LoomClient::new(client.clone(), std::env::temp_dir());
        (client, loom)
    }

    /// Answers `/createRoom` with `room` and keeps what was asked for.
    async fn created_rooms(server: &MatrixMockServer, room: &str) -> Bodies {
        let bodies = Bodies::default();
        let seen = bodies.clone();
        let room = room.to_owned();
        server
            .mock_create_room()
            .respond_with(move |req: &Request| {
                seen.lock().unwrap().push(req.body_json().unwrap());
                ResponseTemplate::new(200).set_body_json(json!({"room_id": room}))
            })
            .mount()
            .await;
        bodies
    }

    /// Keeps `m.direct` as a server does, starting as `before`, and returns
    /// each thing it is replaced with.
    async fn direct_list(server: &MatrixMockServer, client: &Client, before: Value) -> Bodies {
        let me = client.user_id().unwrap();
        let kind = GlobalAccountDataEventType::Direct;
        let bodies = Bodies::default();
        let (seen, kept) = (bodies.clone(), bodies.clone());
        server
            .mock_get_global_account_data(me, &kind)
            .respond_with(move |_: &Request| {
                let now = kept.lock().unwrap().last().cloned();
                ResponseTemplate::new(200).set_body_json(now.unwrap_or_else(|| before.clone()))
            })
            .mount()
            .await;
        server
            .mock_set_global_account_data(me, &kind)
            .respond_with(move |req: &Request| {
                seen.lock().unwrap().push(req.body_json().unwrap());
                ResponseTemplate::new(200).set_body_json(json!({}))
            })
            .mount()
            .await;
        bodies
    }

    /// Answers every user directory search the same way.
    async fn directory(server: &MatrixMockServer, code: u16, body: Value) {
        Mock::given(method("POST"))
            .and(path("/_matrix/client/v3/user_directory/search"))
            .respond_with(ResponseTemplate::new(code).set_body_json(body))
            .mount(server.server())
            .await;
    }

    fn state<'a>(body: &'a Value, kind: &str) -> Option<&'a Value> {
        body["initial_state"]
            .as_array()?
            .iter()
            .find(|e| e["type"] == kind)
    }

    #[tokio::test]
    async fn a_new_direct_chat_is_encrypted_invites_them_and_joins_m_direct() {
        let server = MatrixMockServer::new().await;
        let (client, loom) = account(&server).await;
        let asked = created_rooms(&server, "!new:loom.test").await;
        let direct = direct_list(
            &server,
            &client,
            json!({"@ines:loom.test": ["!older:loom.test"]}),
        )
        .await;

        let room = loom.start_direct_chat(" @tomas:loom.test ").await.unwrap();

        assert_eq!(room, "!new:loom.test");
        let asked = asked.lock().unwrap();
        assert_eq!(asked.len(), 1);
        assert_eq!(asked[0]["is_direct"], true);
        assert_eq!(asked[0]["invite"], json!(["@tomas:loom.test"]));
        assert_eq!(asked[0]["preset"], "trusted_private_chat");
        assert_eq!(
            state(&asked[0], "m.room.encryption").unwrap()["content"]["algorithm"],
            "m.megolm.v1.aes-sha2"
        );
        // The list keeps the chats it had and gains this one.
        assert_eq!(
            *direct.lock().unwrap(),
            [json!({
                "@ines:loom.test": ["!older:loom.test"],
                "@tomas:loom.test": ["!new:loom.test"],
            })]
        );
        assert!(
            client
                .get_room(matrix_sdk::ruma::room_id!("!new:loom.test"))
                .unwrap()
                .encryption_state()
                .is_encrypted()
        );
    }

    /// Refuses requests of this method for `m.direct`, as many as the count
    /// returned says.
    async fn direct_refused(server: &MatrixMockServer, verb: &str, times: u64) -> Arc<AtomicU64> {
        let left = Arc::new(AtomicU64::new(times));
        let more = left.clone();
        Mock::given(method(verb))
            .and(path_regex("/account_data/m\\.direct$"))
            .and(move |_: &Request| {
                more.try_update(SeqCst, SeqCst, |n| n.checked_sub(1))
                    .is_ok()
            })
            .respond_with(
                ResponseTemplate::new(403)
                    .set_body_json(json!({"errcode": "M_FORBIDDEN", "error": "not now"})),
            )
            .with_priority(1)
            .mount(server.server())
            .await;
        left
    }

    /// Who the server says is in `room`: this account and, by `theirs`,
    /// Tomas.
    async fn members_of(
        server: &MatrixMockServer,
        client: &Client,
        room: &str,
        theirs: &str,
    ) -> wiremock::MockGuard {
        let member = |user: &str, membership: &str| {
            json!({
                "type": "m.room.member", "state_key": user, "sender": user, "room_id": room,
                "event_id": format!("$member-{user}"), "origin_server_ts": 1,
                "content": {"membership": membership},
            })
        };
        let me = client.user_id().unwrap().as_str();
        Mock::given(method("GET"))
            .and(path(format!("/_matrix/client/v3/rooms/{room}/members")))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({"chunk": [
                member(me, "join"), member("@tomas:loom.test", theirs),
            ]})))
            .mount_as_scoped(server.server())
            .await
    }

    /// The SDK marks a new room in `m.direct` once and drops the failure.
    /// Unmarked it is no direct chat on any device, and the next try would
    /// make another.
    #[tokio::test]
    async fn a_new_direct_chat_is_listed_once_though_the_first_try_failed() {
        for verb in ["PUT", "GET"] {
            let server = crate::tests::own_server().await;
            let (client, loom) = account(&server).await;
            let asked = created_rooms(&server, "!new:loom.test").await;
            let before = json!({"@ines:loom.test": ["!older:loom.test"]});
            let direct = direct_list(&server, &client, before).await;
            direct_refused(&server, verb, 1).await;

            let room = loom.start_direct_chat("@tomas:loom.test").await.unwrap();

            assert_eq!(room, "!new:loom.test");
            assert_eq!(asked.lock().unwrap().len(), 1);
            assert_eq!(
                *direct.lock().unwrap(),
                [json!({
                    "@ines:loom.test": ["!older:loom.test"],
                    "@tomas:loom.test": ["!new:loom.test"],
                })],
                "{verb}"
            );
        }
    }

    #[tokio::test]
    async fn a_new_direct_chat_that_cannot_be_listed_is_said_so_and_taken_up_again() {
        let server = crate::tests::own_server().await;
        let (client, loom) = account(&server).await;
        let asked = created_rooms(&server, "!new:loom.test").await;
        let direct = direct_list(&server, &client, json!({})).await;
        let _members = members_of(&server, &client, "!new:loom.test", "invite").await;
        let refused = direct_refused(&server, "PUT", u64::MAX).await;

        for _ in 0..2 {
            let failed = loom.start_direct_chat("@tomas:loom.test").await;
            assert!(failed.unwrap_err().to_string().contains("was created"));
            assert_eq!(asked.lock().unwrap().len(), 1, "no second room");
        }
        refused.store(0, SeqCst);
        let room = loom.start_direct_chat("@tomas:loom.test").await.unwrap();

        assert_eq!(room, "!new:loom.test");
        assert_eq!(asked.lock().unwrap().len(), 1);
        assert_eq!(
            *direct.lock().unwrap(),
            [json!({"@tomas:loom.test": ["!new:loom.test"]})]
        );
    }

    /// An account whose requests are tried again after an error that may
    /// pass, as Loom's are: the mock's own client never does.
    async fn patient_account(server: &MatrixMockServer) -> (Client, LoomClient) {
        let config = matrix_sdk::config::RequestConfig::new();
        let builder = server.client_builder();
        let builder = builder.on_builder(|b| b.request_config(config));
        let client = builder.build().await;
        let loom = LoomClient::new(client.clone(), std::env::temp_dir());
        (client, loom)
    }

    /// Answers 503 to these requests for as long as what it returns says so.
    async fn in_trouble(server: &MatrixMockServer, verb: &str, call: &str) -> Arc<AtomicBool> {
        let down = Arc::new(AtomicBool::new(true));
        let still = down.clone();
        Mock::given(method(verb))
            .and(path_regex(call))
            .and(move |_: &Request| still.load(SeqCst))
            .respond_with(ResponseTemplate::new(503))
            .with_priority(1)
            .mount(server.server())
            .await;
        down
    }

    /// An error that may pass is one the SDK tries again after, for up to 15
    /// minutes, before it says there is a room.
    #[tokio::test]
    async fn a_server_in_trouble_after_the_room_is_made_holds_up_nobody() {
        for verb in ["PUT", "GET"] {
            let server = crate::tests::own_server().await;
            let (client, loom) = patient_account(&server).await;
            let asked = Bodies::default();
            let seen = asked.clone();
            server
                .mock_create_room()
                .respond_with(move |req: &Request| {
                    let body: Value = req.body_json().unwrap();
                    let whom = body["invite"][0].as_str().unwrap();
                    let room = whom.replace('@', "!");
                    seen.lock().unwrap().push(body);
                    ResponseTemplate::new(200).set_body_json(json!({"room_id": room}))
                })
                .mount()
                .await;
            let direct = direct_list(&server, &client, json!({})).await;
            let _members = members_of(&server, &client, "!tomas:loom.test", "invite").await;
            let down = in_trouble(&server, verb, "/account_data/m\\.direct$").await;

            let tomas = async {
                let start = Instant::now();
                let failed = loom.start_direct_chat("@tomas:loom.test").await;
                assert!(failed.unwrap_err().to_string().contains("was created"));
                assert!(start.elapsed() < DIRECT_PATIENCE + 2 * CREATE_CHECK);
            };
            // Someone else's chat is opened while his is waited for.
            let ines = async {
                crate::sleep(CREATE_CHECK / 2).await;
                let held = loom.started_chats.lock().unwrap().values().next().cloned();
                assert!(held.unwrap().try_lock().is_err(), "his is under way");
                let found = loom.start_direct_chat("@ines:loom.test");
                assert!(timeout(found, CREATE_CHECK).await.is_err());
                let asked = asked.lock().unwrap();
                assert_eq!(asked.len(), 2, "hers was asked for at once");
                assert_eq!(asked[1]["invite"][0], "@ines:loom.test");
            };
            tokio::join!(tomas, ines);

            down.store(false, SeqCst);
            let room = loom.start_direct_chat("@tomas:loom.test").await.unwrap();
            assert_eq!(room, "!tomas:loom.test");
            assert_eq!(asked.lock().unwrap().len(), 2, "no second room for him");
            assert_eq!(
                *direct.lock().unwrap(),
                [json!({"@tomas:loom.test": ["!tomas:loom.test"]})],
                "{verb}"
            );
        }
    }

    /// Neither listed nor known for the chat with him: the next try finds it
    /// out, and makes no other.
    #[tokio::test]
    async fn a_new_chat_the_server_then_says_nothing_of_is_remembered() {
        let server = crate::tests::own_server().await;
        let (client, loom) = patient_account(&server).await;
        let asked = created_rooms(&server, "!new:loom.test").await;
        let direct = direct_list(&server, &client, json!({})).await;
        let _members = members_of(&server, &client, "!new:loom.test", "invite").await;
        let down = in_trouble(&server, "GET", "/account_data/m\\.direct$|/members$").await;
        let failed = loom.start_direct_chat("@tomas:loom.test").await;
        assert!(failed.unwrap_err().to_string().contains("was created"));

        down.store(false, SeqCst);
        let room = loom.start_direct_chat("@tomas:loom.test").await.unwrap();
        assert_eq!(room, "!new:loom.test");
        assert_eq!(asked.lock().unwrap().len(), 1);
        assert_eq!(
            *direct.lock().unwrap(),
            [json!({"@tomas:loom.test": ["!new:loom.test"]})]
        );
    }

    #[tokio::test]
    async fn starting_a_chat_again_before_a_sync_opens_the_same_one() {
        let server = crate::tests::own_server().await;
        let (client, loom) = account(&server).await;
        let asked = created_rooms(&server, "!new:loom.test").await;
        let direct = direct_list(&server, &client, json!({})).await;
        let members = members_of(&server, &client, "!new:loom.test", "invite").await;

        // Two taps at once, then another.
        let (one, two) = tokio::join!(
            loom.start_direct_chat("@tomas:loom.test"),
            loom.start_direct_chat("@tomas:loom.test"),
        );
        let three = loom.start_direct_chat("@tomas:loom.test").await;
        for room in [one, two, three] {
            assert_eq!(room.unwrap(), "!new:loom.test");
        }
        assert_eq!(asked.lock().unwrap().len(), 1);
        assert_eq!(direct.lock().unwrap().len(), 1);

        // Whether Tomas is still in it can't be told: neither opened nor
        // doubled.
        drop(members);
        assert!(loom.start_direct_chat("@tomas:loom.test").await.is_err());
        assert_eq!(asked.lock().unwrap().len(), 1);
        // He turned it down, so there is nobody in it to write to.
        let _members = members_of(&server, &client, "!new:loom.test", "leave").await;
        loom.start_direct_chat("@tomas:loom.test").await.unwrap();
        assert_eq!(asked.lock().unwrap().len(), 2);
    }

    /// The state event that makes a room encrypted.
    fn encryption() -> Value {
        json!({
            "type": "m.room.encryption", "state_key": "", "sender": "@tomas:loom.test",
            "event_id": "$encryption", "origin_server_ts": 1,
            "content": {"algorithm": "m.megolm.v1.aes-sha2"},
        })
    }

    /// Syncs one joined room listed in `m.direct` as the chat with Tomas,
    /// whose membership in it is `theirs` (None: no member event at all).
    async fn direct_chat_with_tomas(
        server: &MatrixMockServer,
        client: &Client,
        theirs: Option<&str>,
        encrypted: bool,
    ) {
        let me = client.user_id().unwrap().to_string();
        let member = |user: &str, membership: &str| {
            json!({
                "type": "m.room.member", "state_key": user, "sender": user,
                "event_id": format!("$member-{user}"), "origin_server_ts": 1,
                "content": {"membership": membership},
            })
        };
        let mut members = vec![member(&me, "join")];
        members.extend(theirs.map(|m| member("@tomas:loom.test", m)));
        let mut state = members.clone();
        if encrypted {
            state.push(encryption());
        }
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({
                    "next_batch": "one",
                    "account_data": {"events": [{"type": "m.direct", "content": {
                        "@tomas:loom.test": ["!dm:loom.test"],
                    }}]},
                    "rooms": {"join": {"!dm:loom.test": {"state": {"events": state}}}},
                }),
            )
            .mount()
            .await;
        // The room's full member list says the same as its synced state.
        Mock::given(method("GET"))
            .and(path("/_matrix/client/v3/rooms/!dm:loom.test/members"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({"chunk": members})))
            .mount(server.server())
            .await;
        client.sync_once(Default::default()).await.unwrap();
    }

    #[tokio::test]
    async fn starting_a_chat_with_someone_you_already_have_one_with_opens_it() {
        for theirs in ["join", "invite"] {
            let server = MatrixMockServer::new().await;
            let (client, loom) = account(&server).await;
            direct_chat_with_tomas(&server, &client, Some(theirs), true).await;
            let asked = created_rooms(&server, "!second:loom.test").await;

            let room = loom.start_direct_chat("@tomas:loom.test").await.unwrap();

            assert_eq!(room, "!dm:loom.test", "{theirs}");
            assert!(asked.lock().unwrap().is_empty(), "no duplicate room");
        }
    }

    #[tokio::test]
    async fn a_direct_chat_they_left_or_were_never_in_is_replaced_by_a_new_one() {
        for theirs in [Some("leave"), Some("ban"), None] {
            let server = MatrixMockServer::new().await;
            let (client, loom) = account(&server).await;
            direct_chat_with_tomas(&server, &client, theirs, true).await;
            let asked = created_rooms(&server, "!fresh:loom.test").await;
            let direct = direct_list(
                &server,
                &client,
                json!({"@tomas:loom.test": ["!dm:loom.test"]}),
            )
            .await;

            let room = loom.start_direct_chat("@tomas:loom.test").await.unwrap();

            assert_eq!(room, "!fresh:loom.test", "{theirs:?}");
            let asked = asked.lock().unwrap();
            assert_eq!(asked.len(), 1);
            assert_eq!(asked[0]["invite"], json!(["@tomas:loom.test"]));
            // The old room stays listed; the new one joins it.
            assert_eq!(
                *direct.lock().unwrap(),
                [json!({"@tomas:loom.test": ["!dm:loom.test", "!fresh:loom.test"]})]
            );
        }
    }

    #[tokio::test]
    async fn an_old_direct_chat_that_is_not_encrypted_is_not_opened_as_a_new_one() {
        let server = MatrixMockServer::new().await;
        let (client, loom) = account(&server).await;
        direct_chat_with_tomas(&server, &client, Some("join"), false).await;
        let asked = created_rooms(&server, "!fresh:loom.test").await;
        direct_list(
            &server,
            &client,
            json!({"@tomas:loom.test": ["!dm:loom.test"]}),
        )
        .await;

        // The server won't say yet: neither opened nor doubled.
        assert!(loom.start_direct_chat("@tomas:loom.test").await.is_err());
        assert!(asked.lock().unwrap().is_empty());

        server.mock_room_state_encryption().plain().mount().await;
        let room = loom.start_direct_chat("@tomas:loom.test").await.unwrap();
        assert_eq!(room, "!fresh:loom.test");
        assert_eq!(asked.lock().unwrap().len(), 1);
    }

    #[tokio::test]
    async fn a_direct_chat_whose_members_cannot_be_read_is_neither_opened_nor_doubled() {
        let server = MatrixMockServer::new().await;
        let (client, loom) = account(&server).await;
        direct_chat_with_tomas(&server, &client, None, true).await;
        server.server().reset().await;
        let asked = created_rooms(&server, "!second:loom.test").await;

        // Whether Tomas is in it can't be told: opening it could send to a
        // room he isn't in, and a new one could be a second chat with him.
        assert!(loom.start_direct_chat("@tomas:loom.test").await.is_err());
        assert!(asked.lock().unwrap().is_empty(), "no duplicate room");
    }

    #[tokio::test]
    async fn a_chat_with_yourself_or_a_malformed_id_creates_nothing() {
        let server = MatrixMockServer::new().await;
        let (client, loom) = account(&server).await;
        let asked = created_rooms(&server, "!new:loom.test").await;
        let me = client.user_id().unwrap().to_string();
        assert!(loom.start_direct_chat(&me).await.is_err());
        assert!(loom.start_direct_chat("tomas").await.is_err());
        assert!(asked.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn a_new_group_is_encrypted_private_named_and_invites_each_person_once() {
        let server = MatrixMockServer::new().await;
        let (client, loom) = account(&server).await;
        let me = client.user_id().unwrap().to_string();
        let asked = created_rooms(&server, "!group:loom.test").await;
        let photo = crate::photo::tests::png_with_metadata();
        let (uploaded, upload) = server
            .mock_upload()
            .expect_mime_type("image/png")
            .ok_with_capture(mxc_uri!("mxc://loom.test/photo"));
        upload.mount().await;
        server
            .mock_authenticated_media_config()
            .ok_default()
            .mount()
            .await;

        let room = loom
            .create_group(
                " Allotment crew ",
                Some(photo.clone()),
                &[
                    "@ines:loom.test".into(),
                    "@tomas:loom.test".into(),
                    "@ines:loom.test".into(),
                    me,
                ],
            )
            .await
            .unwrap();

        assert_eq!(room, "!group:loom.test");
        let sent = uploaded.await.unwrap();
        assert!(sent.len() < photo.len() && !sent.windows(7).any(|w| w == b"made-up"));
        let asked = asked.lock().unwrap();
        assert_eq!(asked[0]["name"], "Allotment crew");
        assert_eq!(asked[0]["preset"], "private_chat");
        assert_eq!(
            asked[0]["invite"],
            json!(["@ines:loom.test", "@tomas:loom.test"])
        );
        assert!(asked[0].get("is_direct").is_none_or(|v| v == false));
        assert!(state(&asked[0], "m.room.encryption").is_some());
        assert_eq!(
            state(&asked[0], "m.room.avatar").unwrap()["content"]["url"],
            "mxc://loom.test/photo"
        );
    }

    #[tokio::test]
    async fn a_group_without_a_photo_uploads_nothing_and_a_nameless_one_is_refused() {
        let server = MatrixMockServer::new().await;
        let (_, loom) = account(&server).await;
        let asked = created_rooms(&server, "!group:loom.test").await;
        assert!(loom.create_group("  ", None, &[]).await.is_err());
        assert!(asked.lock().unwrap().is_empty());
        loom.create_group("Quiz night", None, &["@ines:loom.test".into()])
            .await
            .unwrap();
        let asked = asked.lock().unwrap();
        assert!(state(&asked[0], "m.room.avatar").is_none());
        assert!(state(&asked[0], "m.room.encryption").is_some());
    }

    #[tokio::test]
    async fn people_search_lists_a_typed_id_first_and_never_this_account() {
        let server = MatrixMockServer::new().await;
        let (client, loom) = account(&server).await;
        let me = client.user_id().unwrap().to_string();
        server
            .mock_get_profile(matrix_sdk::ruma::user_id!("@tomas:far.test"))
            .ok_json(json!({"displayname": "Tomas", "avatar_url": "mxc://far.test/face"}))
            .mount()
            .await;
        directory(
            &server,
            200,
            json!({"limited": false, "results": [
                {"user_id": me},
                {"user_id": "@tomas:far.test", "display_name": "Tomas"},
                {"user_id": "@tomasz:loom.test", "display_name": "", "avatar_url": "mxc://loom.test/t"},
            ]}),
        )
        .await;

        let found = loom.find_people(" @tomas:far.test ", 20).await.unwrap();

        assert_eq!(
            found
                .iter()
                .map(|f| (f.user_id.as_str(), f.name.as_deref(), f.avatar.is_some()))
                .collect::<Vec<_>>(),
            [
                ("@tomas:far.test", Some("Tomas"), true),
                ("@tomasz:loom.test", None, true),
            ]
        );
        assert!(loom.find_people("   ", 20).await.unwrap().is_empty());
    }

    #[tokio::test]
    async fn a_typed_id_is_offered_when_the_profile_and_directory_are_closed() {
        let server = MatrixMockServer::new().await;
        let (_, loom) = account(&server).await;
        directory(
            &server,
            403,
            json!({"errcode": "M_FORBIDDEN", "error": "directory is off"}),
        )
        .await;
        let found = loom.find_people("@noor:closed.test", 20).await.unwrap();
        assert_eq!(
            found,
            [DirectoryUser {
                user_id: "@noor:closed.test".into(),
                name: None,
                avatar: None
            }]
        );
        // A name alone has nobody to offer, so the failure shows.
        assert!(loom.find_people("noor", 20).await.is_err());
    }

    /// IDs that are not one person's, written to look like one.
    const BAD_IDS: [&str; 10] = [
        "@to mas:loom.test",
        "@tomas:loom.test\u{202e}",
        "@tomas\u{200b}:loom.test",
        "@tom\u{e1}s:loom.test",
        "@tomas:loom_test",
        "@tomas:loom.test:port",
        "@tomas:loom.test/x",
        "@:loom.test",
        "@tomas:",
        "@tomas:loom.test\n@ines:loom.test",
    ];

    #[tokio::test]
    async fn a_chat_or_group_takes_only_a_strictly_written_id() {
        let server = MatrixMockServer::new().await;
        let (_, loom) = account(&server).await;
        let asked = created_rooms(&server, "!new:loom.test").await;
        for id in BAD_IDS {
            assert!(loom.start_direct_chat(id).await.is_err(), "{id:?}");
            assert!(
                loom.create_group("Quiz night", None, &[id.to_owned()])
                    .await
                    .is_err(),
                "{id:?}"
            );
        }
        let long = format!("@{}:loom.test", "t".repeat(250));
        assert!(loom.start_direct_chat(&long).await.is_err());
        assert!(asked.lock().unwrap().is_empty());
        // Another server, a port and an address are all fine.
        for id in [
            "@Tomas=1/2:far.test:8448",
            "@tomas:[2001:db8::1]",
            "@tomas:10.0.0.7",
        ] {
            assert_eq!(full_user_id(id).unwrap().as_str(), id);
        }
    }

    #[tokio::test]
    async fn a_group_name_is_one_short_line() {
        let server = MatrixMockServer::new().await;
        let (_, loom) = account(&server).await;
        let asked = created_rooms(&server, "!group:loom.test").await;
        assert!(
            loom.create_group(&"n".repeat(256), None, &[])
                .await
                .is_err()
        );
        assert!(asked.lock().unwrap().is_empty());
        loom.create_group("Quiz\u{202e}\nnight", None, &[])
            .await
            .unwrap();
        assert_eq!(asked.lock().unwrap()[0]["name"], "Quiz night");
    }

    #[tokio::test]
    async fn what_the_directory_says_about_someone_is_not_taken_at_its_word() {
        let server = MatrixMockServer::new().await;
        let (_, loom) = account(&server).await;
        server
            .mock_get_profile(matrix_sdk::ruma::user_id!("@noor:far.test"))
            .ok_json(json!({
                "displayname": "No\u{202e}or\n",
                "avatar_url": "https://tracker.example/noor.png",
            }))
            .mount()
            .await;
        directory(
            &server,
            200,
            json!({"limited": false, "results": [
                // A name written as someone else's ID.
                {"user_id": "@mallory:far.test", "display_name": " @ines:loom.test "},
                {"user_id": "@ines:loom.test", "display_name": "Ines", "avatar_url": "http://far.test/i.png"},
                {"user_id": "@otto:loom.test", "display_name": "o".repeat(300), "avatar_url": "mxc://loom.test/o"},
            ]}),
        )
        .await;

        let found = loom.find_people("@noor:far.test", 20).await.unwrap();

        assert_eq!(
            found
                .iter()
                .map(|f| (f.user_id.as_str(), f.name.as_deref(), f.avatar.is_some()))
                .collect::<Vec<_>>(),
            [
                ("@noor:far.test", Some("Noor"), false),
                ("@mallory:far.test", None, false),
                ("@ines:loom.test", Some("Ines"), false),
                (
                    "@otto:loom.test",
                    Some(format!("{}\u{2026}", "o".repeat(60)).as_str()),
                    true
                ),
            ]
        );
        // An ID that isn't strictly one is searched for as a name, never
        // offered as a person.
        let found = loom
            .find_people("@noor\u{200b}:far.test", 20)
            .await
            .unwrap();
        assert!(found.iter().all(|f| f.user_id != "@noor\u{200b}:far.test"));
    }

    #[tokio::test]
    async fn a_direct_chat_with_others_in_it_is_not_the_chat_with_them() {
        // `m.direct` lists the room under Tomas, and Tomas is in it: so is
        // someone else, who would read what is sent to "Tomas".
        let server = MatrixMockServer::new().await;
        let (client, loom) = account(&server).await;
        let me = client.user_id().unwrap().to_string();
        let member = |user: &str| {
            json!({
                "type": "m.room.member", "state_key": user, "sender": user,
                "event_id": format!("$member-{user}"), "origin_server_ts": 1,
                "content": {"membership": "join"},
            })
        };
        let members = vec![
            member(&me),
            member("@tomas:loom.test"),
            member("@mallory:far.test"),
        ];
        let mut state = members.clone();
        state.push(encryption());
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({
                    "next_batch": "one",
                    "account_data": {"events": [{"type": "m.direct", "content": {
                        "@tomas:loom.test": ["!dm:loom.test"],
                    }}]},
                    "rooms": {"join": {"!dm:loom.test": {"state": {"events": state}}}},
                }),
            )
            .mount()
            .await;
        Mock::given(method("GET"))
            .and(path("/_matrix/client/v3/rooms/!dm:loom.test/members"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({"chunk": members})))
            .mount(server.server())
            .await;
        client.sync_once(Default::default()).await.unwrap();
        let asked = created_rooms(&server, "!fresh:loom.test").await;
        direct_list(
            &server,
            &client,
            json!({"@tomas:loom.test": ["!dm:loom.test"]}),
        )
        .await;

        let room = loom.start_direct_chat("@tomas:loom.test").await.unwrap();

        assert_eq!(room, "!fresh:loom.test");
        assert_eq!(asked.lock().unwrap().len(), 1);
    }

    #[tokio::test]
    async fn a_group_photo_is_uploaded_without_its_metadata() {
        let server = MatrixMockServer::new().await;
        let (_, loom) = account(&server).await;
        created_rooms(&server, "!group:loom.test").await;
        let (uploaded, upload) = server
            .mock_upload()
            .expect_mime_type("image/jpeg")
            .ok_with_capture(mxc_uri!("mxc://loom.test/photo"));
        upload.mount().await;
        server
            .mock_authenticated_media_config()
            .ok_default()
            .mount()
            .await;
        let photo = crate::photo::tests::jpeg_with_metadata(6);

        loom.create_group("Allotment crew", Some(photo.clone()), &[])
            .await
            .unwrap();

        let sent = uploaded.await.unwrap();
        assert!(sent.len() < photo.len());
        for gone in ["GPS", "made-up", "xmpmeta", "Photoshop"] {
            assert!(
                !sent.windows(gone.len()).any(|w| w == gone.as_bytes()),
                "{gone}"
            );
        }
        assert!(sent.starts_with(&[0xff, 0xd8]) && sent.ends_with(&[0xff, 0xd9]));
    }

    #[tokio::test]
    async fn a_photo_that_cannot_be_cleaned_creates_no_group() {
        let server = MatrixMockServer::new().await;
        let (_, loom) = account(&server).await;
        let asked = created_rooms(&server, "!group:loom.test").await;
        let cut = b"\x89PNG\r\n\x1a\nmade-up".to_vec();
        assert!(
            loom.create_group("Allotment crew", Some(cut), &[])
                .await
                .is_err()
        );
        assert!(asked.lock().unwrap().is_empty());
    }

    /// Syncs the chat `m.direct` lists under Tomas, with `extra` state and
    /// account data, and returns the rooms a start then asks to create.
    async fn direct_chat_also_holding(
        server: &MatrixMockServer,
        client: &Client,
        third: &str,
        extra: Vec<Value>,
        account_data: Vec<Value>,
    ) -> Bodies {
        let me = client.user_id().unwrap().to_string();
        let member = |user: &str| {
            json!({
                "type": "m.room.member", "state_key": user, "sender": user,
                "event_id": format!("$member-{user}"), "origin_server_ts": 1,
                "content": {"membership": "join"},
            })
        };
        let members = vec![member(&me), member("@tomas:loom.test"), member(third)];
        let mut state = members.clone();
        state.push(encryption());
        state.extend(extra);
        let mut data = vec![json!({"type": "m.direct", "content": {
            "@tomas:loom.test": ["!dm:loom.test"],
        }})];
        data.extend(account_data);
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({
                    "next_batch": "one",
                    "account_data": {"events": data},
                    "rooms": {"join": {"!dm:loom.test": {"state": {"events": state}}}},
                }),
            )
            .mount()
            .await;
        Mock::given(method("GET"))
            .and(path("/_matrix/client/v3/rooms/!dm:loom.test/members"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({"chunk": members})))
            .mount(server.server())
            .await;
        client.sync_once(Default::default()).await.unwrap();
        let asked = created_rooms(server, "!fresh:loom.test").await;
        direct_list(
            server,
            client,
            json!({"@tomas:loom.test": ["!dm:loom.test"]}),
        )
        .await;
        asked
    }

    #[tokio::test]
    async fn someone_the_room_calls_a_service_is_still_someone_in_it() {
        // Whoever may send state can list themselves as a service member.
        let server = MatrixMockServer::new().await;
        let (client, loom) = account(&server).await;
        let hints = |kind: &str| {
            json!({
                "type": kind, "state_key": "", "sender": "@mallory:far.test",
                "event_id": format!("${kind}"), "origin_server_ts": 2,
                "content": {"service_members": ["@mallory:far.test"]},
            })
        };
        let asked = direct_chat_also_holding(
            &server,
            &client,
            "@mallory:far.test",
            vec![
                hints("io.element.functional_members"),
                hints("m.member_hints"),
            ],
            vec![],
        )
        .await;
        let dm = client
            .get_room(matrix_sdk::ruma::room_id!("!dm:loom.test"))
            .unwrap();
        assert!(
            dm.service_members()
                .is_some_and(|s| s.iter().any(|id| id == "@mallory:far.test")),
            "the room does list them"
        );

        let room = loom.start_direct_chat("@tomas:loom.test").await.unwrap();

        assert_eq!(room, "!fresh:loom.test");
        assert_eq!(asked.lock().unwrap().len(), 1);
    }

    #[tokio::test]
    async fn the_bot_of_this_accounts_own_bridge_is_not_a_third_person() {
        let server = MatrixMockServer::new().await;
        let (client, loom) = account(&server).await;
        let asked = direct_chat_also_holding(
            &server,
            &client,
            "@examplechatbot:beeper.local",
            vec![],
            vec![json!({
                "type": "com.beeper.bridge_state",
                "content": {"bridges": {"examplechat": {"bridgeState": {}}}},
            })],
        )
        .await;

        let room = loom.start_direct_chat("@tomas:loom.test").await.unwrap();

        assert_eq!(room, "!dm:loom.test");
        assert!(asked.lock().unwrap().is_empty());
        // The same name on a server anyone can run vouches for nothing.
        let server = MatrixMockServer::new().await;
        let (client, loom) = account(&server).await;
        direct_chat_also_holding(
            &server,
            &client,
            "@examplechatbot:far.test",
            vec![],
            vec![json!({
                "type": "com.beeper.bridge_state",
                "content": {"bridges": {"examplechat": {"bridgeState": {}}}},
            })],
        )
        .await;
        let room = loom.start_direct_chat("@tomas:loom.test").await.unwrap();
        assert_eq!(room, "!fresh:loom.test");
    }

    #[tokio::test]
    async fn a_contact_on_this_accounts_own_phone_bridge_is_a_third_person() {
        for (third, opened) in [
            (
                "@examplechatbot:ba_ab12.local-examplechat.localhost",
                "!dm:loom.test",
            ),
            (
                "@examplechat_7:ba_ab12.local-examplechat.localhost",
                "!fresh:loom.test",
            ),
        ] {
            let server = MatrixMockServer::new().await;
            let (client, loom) = account(&server).await;
            direct_chat_also_holding(
                &server,
                &client,
                third,
                vec![],
                vec![json!({
                    "type": "com.beeper.bridge_state",
                    "content": {"bridges": {"local-examplechat_ba_ab12": {"bridgeState": {}}}},
                })],
            )
            .await;
            let room = loom.start_direct_chat("@tomas:loom.test").await.unwrap();
            assert_eq!(room, opened, "{third}");
        }
    }
}
