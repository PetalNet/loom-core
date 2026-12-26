//! Upgraded rooms (#246): a room that was replaced by a new one
//! (`m.room.tombstone`), and the new room that names it (`predecessor` in
//! `m.room.create`).
//!
//! Both are room state, which other people write, so neither is taken on
//! its own word:
//!
//! - A tombstone counts only when whoever sent it has the power to send one
//!   in that room.
//! - The two rooms count as one chat's old and new room ([`RoomMove::linked`])
//!   only once this account is in the new room and the new room's
//!   `m.room.create` names the old one back. A tombstone that points at some
//!   other room this account is in links nothing, and neither does a room
//!   that claims to replace one.
//! - Nothing here takes a room out of the room list. The old room keeps its
//!   row, so its history can still be opened and anything still sent there
//!   is seen; it says where it went in a banner. Its mute and Ghost Mode
//!   stay its own: the new room is another chat with its own. Only a choice
//!   of Chats or Channels made by hand goes along, once the two are linked
//!   and unless the new room has one: the app's address book carries it.
//! - Nothing here joins a room by itself. [`LoomClient::join_successor`]
//!   runs when the user asks, and joins the one room the user agreed to,
//!   if that is still the one the tombstone names.
use crate::{LoomClient, SdkResult, Stale, SubscriptionStop, raw_state};
use anyhow::{Context, Result, ensure};
use matrix_sdk::{
    RoomState,
    ruma::{
        OwnedRoomId, OwnedRoomOrAliasId, OwnedServerName, OwnedUserId, RoomId, UserId,
        events::StateEventType,
    },
};
use matrix_sdk_common::{SendOutsideWasm, SyncOutsideWasm};

/// How many rooms on from a new room are checked for a chain of upgrades
/// that leads back to the old one.
const CHAIN_LIMIT: usize = 16;

/// Where a chat went when its room was upgraded.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RoomMove {
    /// The room that replaced this one.
    pub successor: String,
    /// This account is in that room.
    pub joined: bool,
    /// That room names this one back as the room it replaced, and this
    /// account is in it: the upgrade is confirmed from both sides. False
    /// for a tombstone that points at a room which does not say so.
    pub linked: bool,
}

/// How [`LoomClient::join_successor`] ended.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum SuccessorJoin {
    /// This account is in the new room, whose ID this is.
    Joined(String),
    /// The chat now leads to another room than the one that was confirmed,
    /// and nothing was joined: this is where it leads now, to ask again.
    Changed(RoomMove),
}

/// A tombstone that counts: see [`tombstone`].
struct Tombstone {
    successor: OwnedRoomId,
    sender: OwnedUserId,
}

/// The room's tombstone, when this account is in the room and the event's
/// sender has the power to send one there. A homeserver only accepts the
/// event from such a sender; this does not rest on that.
async fn tombstone(room: &matrix_sdk::Room) -> Option<Tombstone> {
    // In memory: all but a few rooms stop here, without a read of the store.
    if room.state() != RoomState::Joined || !room.is_tombstoned() {
        return None;
    }
    let event = raw_state(room, "m.room.tombstone")
        .await
        .into_iter()
        .find(|e| e["state_key"] == "")?;
    let sender = UserId::parse(event["sender"].as_str()?).ok()?;
    let successor = RoomId::parse(event["content"]["replacement_room"].as_str()?).ok()?;
    // The ID is shown to the user to agree to, so one that could read as
    // another is not an ID to follow. Servers make them of visible ASCII.
    if successor == room.room_id() || !successor.as_str().chars().all(|c| c.is_ascii_graphic()) {
        return None;
    }
    room.power_levels_or_default()
        .await
        .user_can_send_state(&sender, StateEventType::RoomTombstone)
        .then_some(Tombstone { successor, sender })
}

/// Whether `successor` is confirmed as the room that replaced `room`: this
/// account is in it, and it names `room` as the room it replaced. Rooms
/// that name each other in a ring confirm nothing.
fn linked(room: &matrix_sdk::Room, successor: &RoomId) -> bool {
    let client = room.client();
    let Some(next) = client.get_room(successor) else {
        return false;
    };
    if next.state() != RoomState::Joined
        || next
            .predecessor_room()
            .is_none_or(|p| p.room_id != room.room_id())
    {
        return false;
    }
    // Rooms that name each other in a ring are not an upgrade.
    let mut at = next;
    for _ in 0..CHAIN_LIMIT {
        let Some(on) = at.successor_room() else {
            return true;
        };
        if on.room_id == room.room_id() {
            return false;
        }
        match client.get_room(&on.room_id) {
            Some(room) => at = room,
            None => return true,
        }
    }
    false
}

async fn move_of(room: &matrix_sdk::Room) -> Option<RoomMove> {
    let Tombstone { successor, .. } = tombstone(room).await?;
    Some(moved_to(room, successor))
}

fn moved_to(room: &matrix_sdk::Room, successor: OwnedRoomId) -> RoomMove {
    let joined = room
        .client()
        .get_room(&successor)
        .is_some_and(|next| next.state() == RoomState::Joined);
    RoomMove {
        linked: linked(room, &successor),
        successor: successor.into(),
        joined,
    }
}

impl LoomClient {
    /// Where this chat moved to, or None for a room that was not upgraded.
    pub async fn room_move(&self, room_id: &str) -> Result<Option<RoomMove>> {
        Ok(move_of(&self.room(room_id)?).await)
    }

    /// Calls `on_move` with where this chat moved to (None while it has not)
    /// now and whenever that changes: the room is upgraded, or this account
    /// joins or leaves the new room. Runs until `on_move` returns false or
    /// `stop` is cancelled.
    pub async fn subscribe_room_move_until(
        &self,
        room_id: &str,
        stop: SubscriptionStop,
        on_move: impl Fn(Option<RoomMove>) -> bool + SendOutsideWasm + SyncOutsideWasm + 'static,
    ) -> Result<()> {
        let room = self.room(room_id)?;
        // The tombstone and the power levels are this room's state. Joining
        // the new room is news of another room, which the sync loop reports.
        let mut info = room.subscribe_info();
        let mut changes = self.changes.subscribe();
        self.spawn_subscription(stop, async move {
            use tokio::sync::broadcast::error::RecvError;
            let mut sent = None;
            loop {
                let now = move_of(&room).await;
                if sent.as_ref() != Some(&now) {
                    if !on_move(now.clone()) {
                        return;
                    }
                    sent = Some(now);
                }
                tokio::select! {
                    changed = info.next() => if changed.is_none() { return },
                    update = changes.recv() => match update {
                        Ok(_) | Err(RecvError::Lagged(_)) => {}
                        Err(RecvError::Closed) => return,
                    },
                }
            }
        });
        Ok(())
    }

    /// Joins the room that replaced this one. For the user's own request
    /// only: nothing calls this on a room's say-so.
    ///
    /// `confirmed` is the ID of the room the user was shown and agreed to.
    /// Whoever has the power in the old room can point it somewhere else at
    /// any time, so the tombstone is read again here, and one that names any
    /// other room joins nothing: [`SuccessorJoin::Changed`] says which.
    ///
    /// The server is told which homeservers to ask: the one in the ID the
    /// user agreed to, then the tombstone sender's, which is in the new
    /// room, as the ID alone may not say where it is, then the old room's.
    pub async fn join_successor(&self, room_id: &str, confirmed: &str) -> Result<SuccessorJoin> {
        let room = self.room(room_id)?;
        let Tombstone { successor, sender } =
            tombstone(&room).await.context("This chat has not moved")?;
        if successor != confirmed {
            return Ok(SuccessorJoin::Changed(moved_to(&room, successor)));
        }
        let mut via: Vec<OwnedServerName> = Vec::new();
        for server in [
            successor.server_name(),
            Some(sender.server_name()),
            room.room_id().server_name(),
        ]
        .into_iter()
        .flatten()
        {
            if !via.iter().any(|s| s == server) {
                via.push(server.to_owned());
            }
        }
        let joined = self
            .client
            .join_room_by_id_or_alias(&OwnedRoomOrAliasId::from(successor.clone()), &via)
            .await
            .sdk()?;
        ensure!(
            joined.room_id() == successor,
            "The server joined a different room"
        );
        crate::room_details::joined(&self.client, [&successor]).await;
        let _ = self.changes.send(Stale {
            all: false,
            rooms: [room.room_id().to_owned(), successor.clone()].into(),
            ..Default::default()
        });
        Ok(SuccessorJoin::Joined(successor.into()))
    }
}

#[cfg(all(test, not(target_family = "wasm")))]
mod tests {
    use super::{RoomMove, SuccessorJoin};
    use crate::{
        LoomClient,
        room_details::tests::{ROOM, sync},
    };
    use matrix_sdk::test_utils::mocks::MatrixMockServer;
    use serde_json::{Value, json};
    use wiremock::{
        Mock, Request, ResponseTemplate,
        matchers::{method, path_regex},
    };

    const NEW: &str = "!walks2:loom.test";
    const FAMILY: &str = "!family:loom.test";

    /// A room's state: made by Noor, this account in it, and `more`.
    fn state(me: &str, predecessor: Option<&str>, more: Vec<Value>) -> Value {
        let mut create = json!({"room_version": "10", "creator": "@noor:loom.test"});
        if let Some(old) = predecessor {
            create["predecessor"] = json!({"room_id": old, "event_id": "$last"});
        }
        let mut events = vec![
            json!({"type": "m.room.create", "state_key": "", "content": create}),
            json!({"type": "m.room.member", "state_key": me, "sender": me,
                "content": {"membership": "join"}}),
            json!({"type": "m.room.power_levels", "state_key": "",
                "content": {"users": {"@noor:loom.test": 100, "@mallory:loom.test": 0},
                    "state_default": 50, "events": {"m.room.tombstone": 100}}}),
        ];
        events.extend(more);
        for (i, e) in events.iter_mut().enumerate() {
            e["event_id"] = json!(format!("$state{i}"));
            e["origin_server_ts"] = json!(100 + i);
            if e.get("sender").is_none() {
                e["sender"] = json!("@noor:loom.test");
            }
        }
        json!({"state": {"events": events}})
    }

    fn tombstone(sender: &str, to: &str) -> Value {
        json!({"type": "m.room.tombstone", "state_key": "", "sender": sender,
            "content": {"body": "This room has been replaced", "replacement_room": to}})
    }

    async fn client() -> (MatrixMockServer, matrix_sdk::Client, LoomClient, String) {
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = LoomClient::new(client.clone(), std::env::temp_dir());
        let me = client.user_id().unwrap().to_string();
        (server, client, loom, me)
    }

    /// The IDs of the rooms the room list shows, in order of ID.
    async fn listed(loom: &LoomClient) -> Vec<String> {
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        let stop = crate::SubscriptionStop::default();
        loom.subscribe_rooms_until(stop.clone(), move |rooms| tx.send(rooms).is_ok())
            .await
            .unwrap();
        let rows = tokio::time::timeout(std::time::Duration::from_secs(10), rx.recv())
            .await
            .unwrap()
            .unwrap();
        stop.cancel();
        let mut ids: Vec<_> = rows.into_iter().map(|r| r.id).collect();
        ids.sort();
        ids
    }

    /// Counts the joins the server is asked for.
    async fn count_joins(
        server: &MatrixMockServer,
    ) -> std::sync::Arc<std::sync::Mutex<Vec<String>>> {
        let asked = std::sync::Arc::new(std::sync::Mutex::new(Vec::<String>::new()));
        let seen = asked.clone();
        Mock::given(method("POST"))
            .and(path_regex(r".*/join/.*"))
            .respond_with(move |req: &Request| {
                seen.lock().unwrap().push(req.url.to_string());
                ResponseTemplate::new(200).set_body_json(json!({"room_id": NEW}))
            })
            .mount(server.server())
            .await;
        asked
    }

    #[tokio::test]
    async fn an_upgrade_is_confirmed_once_this_account_is_in_the_room_that_names_it_and_hides_nothing()
     {
        let (server, client, loom, me) = client().await;
        let joins = count_joins(&server).await;
        sync(
            &server,
            &client,
            json!({"join": {ROOM: state(&me, None, vec![tombstone("@noor:loom.test", NEW)])}}),
        )
        .await;
        // Upgraded, and this account has not followed: the old room stays,
        // and says where it went.
        assert_eq!(listed(&loom).await, [ROOM]);
        assert_eq!(
            loom.room_move(ROOM).await.unwrap(),
            Some(RoomMove {
                successor: NEW.into(),
                joined: false,
                linked: false,
            })
        );
        sync(
            &server,
            &client,
            json!({"join": {NEW: state(&me, Some(ROOM), vec![])}}),
        )
        .await;
        // The old room keeps its row: its history stays within reach, and
        // whatever is still sent there is seen.
        assert_eq!(listed(&loom).await, [NEW, ROOM]);
        assert_eq!(
            loom.room_move(ROOM).await.unwrap(),
            Some(RoomMove {
                successor: NEW.into(),
                joined: true,
                linked: true,
            })
        );
        assert_eq!(loom.room_move(NEW).await.unwrap(), None);
        // Nothing above joined anything.
        assert!(joins.lock().unwrap().is_empty());
    }

    /// The server would refuse this event. If one arrives anyway, such as
    /// from a server that does not check, it moves nothing.
    #[tokio::test]
    async fn a_tombstone_from_someone_without_the_power_to_send_it_is_not_followed() {
        let (server, client, loom, me) = client().await;
        let joins = count_joins(&server).await;
        sync(
            &server,
            &client,
            json!({"join": {
                ROOM: state(&me, None, vec![tombstone("@mallory:loom.test", NEW)]),
                NEW: state(&me, Some(ROOM), vec![]),
            }}),
        )
        .await;
        assert_eq!(listed(&loom).await, [NEW, ROOM]);
        assert_eq!(loom.room_move(ROOM).await.unwrap(), None);
        assert!(loom.join_successor(ROOM, NEW).await.is_err());
        assert!(joins.lock().unwrap().is_empty());
    }

    /// Whoever may send a tombstone can point it at any room. A room this
    /// account is in for other reasons is not confirmed as its new room, and
    /// neither is a room for claiming to replace another.
    #[tokio::test]
    async fn a_tombstone_and_a_predecessor_each_confirm_nothing_alone() {
        let (server, client, loom, me) = client().await;
        sync(
            &server,
            &client,
            json!({"join": {
                ROOM: state(&me, None, vec![tombstone("@noor:loom.test", FAMILY)]),
                FAMILY: state(&me, None, vec![]),
                NEW: state(&me, Some(FAMILY), vec![]),
            }}),
        )
        .await;
        assert_eq!(listed(&loom).await, [FAMILY, NEW, ROOM]);
        // The old room still says where its tombstone points.
        assert_eq!(
            loom.room_move(ROOM).await.unwrap(),
            Some(RoomMove {
                successor: FAMILY.into(),
                joined: true,
                linked: false,
            })
        );
        assert_eq!(loom.room_move(FAMILY).await.unwrap(), None);
    }

    #[tokio::test]
    async fn rooms_that_replace_each_other_in_a_ring_all_stay_listed() {
        let (server, client, loom, me) = client().await;
        sync(
            &server,
            &client,
            json!({"join": {
                ROOM: state(&me, Some(NEW), vec![tombstone("@noor:loom.test", NEW)]),
                NEW: state(&me, Some(ROOM), vec![tombstone("@noor:loom.test", ROOM)]),
            }}),
        )
        .await;
        assert_eq!(listed(&loom).await, [NEW, ROOM]);
        // The SDK drops a tombstone that closes a ring, so which of the two
        // still says it moved depends on the order they came in. Neither is
        // ever confirmed.
        for old in [ROOM, NEW] {
            let to = loom.room_move(old).await.unwrap();
            assert!(to.is_none_or(|to| to.joined && !to.linked), "{old}");
        }
        // A room cannot replace itself.
        let (server, client, loom, me) = self::client().await;
        sync(
            &server,
            &client,
            json!({"join": {ROOM: state(&me, Some(ROOM), vec![tombstone("@noor:loom.test", ROOM)])}}),
        )
        .await;
        assert_eq!(listed(&loom).await, [ROOM]);
        assert_eq!(loom.room_move(ROOM).await.unwrap(), None);
    }

    #[tokio::test]
    async fn joining_is_asked_for_and_joins_the_one_room_the_tombstone_names() {
        let (server, client, loom, me) = client().await;
        let joins = count_joins(&server).await;
        sync(
            &server,
            &client,
            json!({"join": {ROOM: state(&me, None, vec![])}}),
        )
        .await;
        // Not upgraded: there is nowhere to go.
        assert!(loom.join_successor(ROOM, NEW).await.is_err());

        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_room_move_until(ROOM, Default::default(), move |m| tx.send(m).is_ok())
            .await
            .unwrap();
        let mut next = async || {
            tokio::time::timeout(std::time::Duration::from_secs(10), rx.recv())
                .await
                .expect("nothing reported")
                .expect("subscription ended")
        };
        assert_eq!(next().await, None);
        let mut moved = tombstone("@noor:loom.test", NEW);
        moved["event_id"] = json!("$moved");
        moved["origin_server_ts"] = json!(900);
        sync(
            &server,
            &client,
            json!({"join": {ROOM: {"timeline": {"events": [moved]}}}}),
        )
        .await;
        assert_eq!(
            next().await,
            Some(RoomMove {
                successor: NEW.into(),
                joined: false,
                linked: false,
            })
        );
        assert!(joins.lock().unwrap().is_empty());

        assert_eq!(
            loom.join_successor(ROOM, NEW).await.unwrap(),
            SuccessorJoin::Joined(NEW.into())
        );
        let asked = joins.lock().unwrap().clone();
        assert_eq!(asked.len(), 1, "{asked:?}");
        assert!(asked[0].contains("walks2"), "{asked:?}");
        // By way of the server of whoever moved the chat.
        assert!(asked[0].contains("loom.test"), "{asked:?}");
        assert_eq!(
            next().await,
            Some(RoomMove {
                successor: NEW.into(),
                joined: true,
                linked: false,
            })
        );
    }

    /// The user agrees to one room, and whoever has the power in the old one
    /// points it at another before the join: the one agreed to is not joined
    /// on the old word, and the other is not joined at all.
    #[tokio::test]
    async fn a_room_other_than_the_one_agreed_to_is_never_joined() {
        let (server, client, loom, me) = client().await;
        let joins = count_joins(&server).await;
        let point_at = async |to: &str, id: &str, ts: u64| {
            let mut moved = tombstone("@noor:loom.test", to);
            moved["event_id"] = json!(id);
            moved["origin_server_ts"] = json!(ts);
            sync(
                &server,
                &client,
                json!({"join": {ROOM: {"timeline": {"events": [moved]}}}}),
            )
            .await;
        };
        sync(
            &server,
            &client,
            json!({"join": {
                ROOM: state(&me, None, vec![tombstone("@noor:loom.test", NEW)]),
                FAMILY: state(&me, Some(ROOM), vec![]),
            }}),
        )
        .await;
        let agreed = loom.room_move(ROOM).await.unwrap().unwrap().successor;
        assert_eq!(agreed, NEW);

        // To a room this account is not in.
        let other = "!elsewhere:mallory.test";
        point_at(other, "$again", 900).await;
        assert_eq!(
            loom.join_successor(ROOM, &agreed).await.unwrap(),
            SuccessorJoin::Changed(RoomMove {
                successor: other.into(),
                joined: false,
                linked: false,
            })
        );
        // To one it is in and that names the old room back: still not the
        // one agreed to.
        point_at(FAMILY, "$family", 901).await;
        assert_eq!(
            loom.join_successor(ROOM, &agreed).await.unwrap(),
            SuccessorJoin::Changed(RoomMove {
                successor: FAMILY.into(),
                joined: true,
                linked: true,
            })
        );
        // Nearly the same ID is another room.
        point_at(NEW, "$back", 902).await;
        for near in ["!Walks2:loom.test", "!walks2:loom.test ", "!walks2", ""] {
            assert!(
                matches!(
                    loom.join_successor(ROOM, near).await.unwrap(),
                    SuccessorJoin::Changed(to) if to.successor == NEW
                ),
                "{near:?}"
            );
        }
        assert!(joins.lock().unwrap().is_empty());
        // Asked again and agreed to again, it is joined.
        assert_eq!(
            loom.join_successor(ROOM, NEW).await.unwrap(),
            SuccessorJoin::Joined(NEW.into())
        );
        assert_eq!(joins.lock().unwrap().len(), 1);
    }

    /// The ID is what the user goes by, so it must read as what it is.
    #[tokio::test]
    async fn a_room_id_that_could_read_as_another_is_not_followed() {
        for id in [
            "!walks\u{202e}2:loom.test",
            "!walks2\u{200b}:loom.test",
            "!w\u{430}lks2:loom.test",
            "!walks2 :loom.test",
            "!walks2\n:loom.test",
        ] {
            let (server, client, loom, me) = client().await;
            sync(
                &server,
                &client,
                json!({"join": {ROOM: state(&me, None, vec![tombstone("@noor:loom.test", id)])}}),
            )
            .await;
            assert_eq!(loom.room_move(ROOM).await.unwrap(), None, "{id:?}");
        }
    }

    /// The server in the ID the user agreed to is asked before the one of
    /// whoever wrote the tombstone last, who need not be who wrote the one
    /// that was shown.
    #[tokio::test]
    async fn the_new_rooms_own_server_is_asked_first() {
        let (server, client, loom, me) = client().await;
        let joins = count_joins(&server).await;
        let old = "!walks:old.test";
        sync(
            &server,
            &client,
            json!({"join": {old: state(&me, None, vec![
                json!({"type": "m.room.power_levels", "state_key": "",
                    "content": {"users": {"@sam:sams.test": 100}}}),
                tombstone("@sam:sams.test", NEW),
            ])}}),
        )
        .await;
        loom.join_successor(old, NEW).await.unwrap();
        let asked = joins.lock().unwrap()[0].clone();
        let at = |s: &str| {
            asked
                .split_once('?')
                .unwrap()
                .1
                .find(s)
                .unwrap_or_else(|| panic!("{s} in {asked}"))
        };
        assert!(at("loom.test") < at("sams.test"), "{asked}");
        assert!(at("sams.test") < at("old.test"), "{asked}");
    }

    /// A chat upgraded more than once: each step is confirmed on its own,
    /// and a run of upgrades longer than is ever followed still ends.
    #[tokio::test]
    async fn a_chain_of_upgrades_is_followed_one_step_at_a_time_and_ends() {
        let (server, client, loom, me) = client().await;
        let id = |i: usize| format!("!walks{i}:loom.test");
        let mut rooms = serde_json::Map::new();
        let last = super::CHAIN_LIMIT + 4;
        for i in 0..=last {
            let before = (i > 0).then(|| id(i - 1));
            let more = if i < last {
                vec![tombstone("@noor:loom.test", &id(i + 1))]
            } else {
                vec![]
            };
            rooms.insert(id(i), state(&me, before.as_deref(), more));
        }
        sync(&server, &client, json!({"join": rooms})).await;
        let moved = |i: usize| {
            let loom = &loom;
            async move { loom.room_move(&id(i)).await.unwrap() }
        };
        // The newest step but one: confirmed.
        assert_eq!(
            moved(last - 1).await,
            Some(RoomMove {
                successor: id(last),
                joined: true,
                linked: true,
            })
        );
        // The oldest has more upgrades after it than are walked: it still
        // says where its own tombstone points, and the walk stops.
        let first = tokio::time::timeout(std::time::Duration::from_secs(10), moved(0))
            .await
            .unwrap()
            .unwrap();
        assert_eq!(first.successor, id(1));
        assert!(first.joined && !first.linked);
        assert_eq!(moved(last).await, None);
        assert_eq!(listed(&loom).await.len(), last + 1);
    }
}
