//! A room's details page (#244): its topic, what this account may change in
//! it, and renaming it, setting its topic or photo, turning on encryption,
//! inviting someone and leaving.
//!
//! Everything read here is room state, which other people write. The topic
//! is cleaned before it leaves the core, and nothing in a room's state is
//! followed anywhere: leaving a room leaves that room and no other.
use crate::{
    LoomClient, SdkResult, Stale, SubscriptionStop,
    moderation::{BridgeSigns, bridge_signs, never_bridged},
    raw_state,
};
use anyhow::{Context, Result, ensure};
use matrix_sdk::{
    Room, RoomState,
    ruma::{
        api::{
            client::membership::{forget_room, leave_room},
            error::ErrorKind,
        },
        events::{StateEventType, room::member::SyncRoomMemberEvent},
    },
};
use matrix_sdk_base::RoomInfoNotableUpdateReasons;
use matrix_sdk_common::{SendOutsideWasm, SyncOutsideWasm, sleep::sleep};

/// The longest topic the details page is given, in characters. A topic is
/// free text from whoever may set it and can run to the event size limit.
const TOPIC_LIMIT: usize = 1000;

/// The longest topic Loom sends, in bytes. An event may be 64 KiB, and the
/// topic is in it twice.
const TOPIC_MAX: usize = 16 * 1024;

/// How long a page is left to read a room again before it is told of the
/// next change, so a crowd joining is a few reads and not hundreds.
const CHANGES_APART: std::time::Duration = std::time::Duration::from_millis(250);

/// The longest room name Loom sends or shows, in characters.
pub(crate) const NAME_LIMIT: usize = 255;

/// How long leaving waits for this device to see that it left, so the chat
/// is gone from the list when the call returns.
const LEFT_WAIT: std::time::Duration = std::time::Duration::from_secs(3);

/// What the details page shows about a room beyond its summary row.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct RoomDetails {
    /// `m.room.topic`, cleaned by [`clean_topic`]; None when there is none.
    pub topic: Option<String>,
    /// All of the topic, cleaned the same way but not cut, for editing it:
    /// a change made to the cut one would lose the rest. Only given with
    /// the power to change it.
    pub topic_text: Option<String>,
    /// This account's power level lets it send `m.room.name`.
    pub can_rename: bool,
    /// This account's power level lets it send `m.room.avatar`.
    pub can_set_avatar: bool,
    /// This account's power level lets it invite.
    pub can_invite: bool,
    /// This account's power level lets it send `m.room.topic`. Never in a
    /// bridged room.
    pub can_set_topic: bool,
    /// The room is not encrypted, and this account's power level lets it
    /// change that for good. Never in a room anything calls bridged, or
    /// while it is not known whether the room is encrypted.
    pub can_encrypt: bool,
    /// Who keeps `can_encrypt` from being true, when that is only because
    /// their ID looks like a bridge's bot. As [`shown_id`](crate::pins::shown_id)
    /// writes it.
    pub bridge_bot: Option<String>,
}

/// A topic as plain text that is safe to draw: [`clean_text`], at most
/// [`TOPIC_LIMIT`] characters long.
pub fn clean_topic(raw: &str) -> Option<String> {
    clean_text(raw, TOPIC_LIMIT)
}

/// Text from someone else as plain text that is safe to draw: no control
/// characters other than line breaks, none of the characters that reorder
/// or hide the text around them, runs of blank lines closed up, and at most
/// `limit` characters. None when nothing is left.
pub(crate) fn clean_text(raw: &str, limit: usize) -> Option<String> {
    let mut out = String::new();
    let mut blank = 0;
    for line in raw.lines() {
        let line: String = drawable(line).filter(|c| !c.is_control()).collect();
        let line = line.trim();
        if !line.chars().any(shows) {
            blank += 1;
            continue;
        }
        if !out.is_empty() {
            out.push_str(if blank > 0 { "\n\n" } else { "\n" });
        }
        blank = 0;
        out.push_str(line);
    }
    if out.chars().count() > limit {
        out = out.chars().take(limit).collect::<String>();
        out.truncate(out.trim_end().len());
        out.push('\u{2026}');
    }
    (!out.is_empty()).then_some(out)
}

/// The characters of `raw` that are safe to draw, control characters
/// aside: without those that reorder or hide the text around them, and with
/// a space for each letter that is drawn as one. Tags stay only where they
/// spell a flag, such as Scotland's: elsewhere nothing shows them.
pub(crate) fn drawable(raw: &str) -> impl Iterator<Item = char> + '_ {
    let mut flag = false;
    raw.chars()
        .filter(move |c| {
            let tag = matches!(c, '\u{e0020}'..='\u{e007f}');
            flag = *c == '\u{1f3f4}' || (flag && tag);
            flag || blank(*c) || joins(*c) || !unseen(*c)
        })
        .map(|c| if blank(c) { ' ' } else { c })
}

/// Whether Unicode has nothing drawn for a character by itself
/// (`Default_Ignorable_Code_Point`, or a format character such as a
/// bidirectional override): text using them can read as something other
/// than what was typed. The few format characters that do show are signs
/// written before a number, such as Arabic's end of verse.
fn unseen(c: char) -> bool {
    use icu_properties::{
        CodePointMapData, CodePointSetData,
        props::{DefaultIgnorableCodePoint, GeneralCategory, PrependedConcatenationMark},
    };
    CodePointSetData::new::<DefaultIgnorableCodePoint>().contains(c)
        || (CodePointMapData::<GeneralCategory>::new().get(c) == GeneralCategory::Format
            && !CodePointSetData::new::<PrependedConcatenationMark>().contains(c))
}

/// The two joiners and the variation selectors, which show nothing but pick
/// how the characters beside them are drawn: Persian and Indic words,
/// family emoji and some Japanese names are written with them.
fn joins(c: char) -> bool {
    use icu_properties::{CodePointSetData, props::VariationSelector};
    matches!(c, '\u{200c}' | '\u{200d}') || CodePointSetData::new::<VariationSelector>().contains(c)
}

/// Letters and symbols drawn as a gap, which Unicode does not count as
/// white space: the Hangul fillers, and the empty Braille pattern and note
/// head, for which it has no property.
fn blank(c: char) -> bool {
    matches!(
        c,
        '\u{115f}' | '\u{1160}' | '\u{2800}' | '\u{3164}' | '\u{ffa0}' | '\u{1d159}'
    )
}

/// Whether there is something to see in a character.
pub(crate) fn shows(c: char) -> bool {
    !(c.is_whitespace() || c.is_control() || blank(c) || unseen(c))
}

/// The Matrix ID typed into the invite box, or an error for anything that
/// is not exactly one: `@name:server` in visible ASCII, with nothing
/// around it and no character that could make it read as another ID.
pub fn invitee(typed: &str) -> Result<matrix_sdk::ruma::OwnedUserId> {
    crate::rooms::full_user_id(typed).context("Not a Matrix user ID")
}

impl LoomClient {
    /// The room's topic and what this account may change in it. Only a
    /// joined room can be changed; a failure to read the power levels allows
    /// nothing, so the page offers no control that would be refused.
    pub async fn room_details(&self, room_id: &str) -> Result<RoomDetails> {
        let (room, native) = self.room_kind(room_id).await?;
        let raw = room.topic();
        let mut details = RoomDetails {
            topic: raw.as_deref().and_then(clean_topic),
            ..Default::default()
        };
        if room.state() != RoomState::Joined {
            return Ok(details);
        }
        let Ok(levels) = room.power_levels().await else {
            return Ok(details);
        };
        let me = room.own_user_id();
        let may = |kind| levels.user_can_send_state(me, kind);
        details.can_rename = may(StateEventType::RoomName);
        details.can_set_avatar = may(StateEventType::RoomAvatar);
        details.can_invite = levels.user_can_invite(me);
        details.can_set_topic = native && may(StateEventType::RoomTopic);
        if details.can_set_topic {
            details.topic_text = raw.as_deref().and_then(|t| clean_text(t, usize::MAX));
        }
        if !native || !may(StateEventType::RoomEncryption) {
            return Ok(details);
        }
        let encryption = room.encryption_state();
        if encryption.is_encrypted() {
            return Ok(details);
        }
        if encryption.is_unknown() || !room.are_members_synced() {
            // Sync says nothing of encryption in a room without it, and not
            // of everyone in it, any of whom may be a bridge's bot, so the
            // server is asked. Nothing here waits for that: the answers are
            // changes to the room, which `subscribe_room_changes_until`
            // tells of.
            self.spawn(async move {
                if let Err(e) = room.request_encryption_state().await {
                    tracing::debug!("not known whether a room is encrypted: {e}");
                } else if !room.encryption_state().is_encrypted()
                    && let Err(e) = room.sync_members().await
                {
                    tracing::debug!("not known who is in a room: {e}");
                }
            });
        } else {
            match bridge_signs(&room).await {
                Ok(BridgeSigns::None) => details.can_encrypt = true,
                Ok(BridgeSigns::Name(id)) => details.bridge_bot = Some(crate::pins::shown_id(&id)),
                Ok(BridgeSigns::Claim) | Err(_) => {}
            }
        }
        Ok(details)
    }

    /// Calls `on_change` once it is listening, then whenever the room's
    /// people, power levels, topic, encryption or bridge change, until it
    /// returns false or `stop` is cancelled: what [`Self::room_details`] and
    /// [`Self::moderated_people`] say may have changed. Someone asking to
    /// join, giving up or being answered from elsewhere is such a change.
    pub async fn subscribe_room_changes_until(
        &self,
        room_id: &str,
        stop: SubscriptionStop,
        on_change: impl Fn() -> bool + SendOutsideWasm + SyncOutsideWasm + 'static,
    ) -> Result<()> {
        let room = self.room(room_id)?;
        let moved = std::sync::Arc::new(tokio::sync::Notify::new());
        let handler = self.client.add_room_event_handler(room.room_id(), {
            let moved = moved.clone();
            move |_: SyncRoomMemberEvent| {
                // One stored permit: a sync full of joins is one change.
                moved.notify_one();
                async {}
            }
        });
        let handler = self.client.event_handler_drop_guard(handler);
        // The rest is told by the room's info, which also changes with every
        // message. A gap in the timeline shows as members to be read again.
        let read = async |room: &Room| {
            let encryption = room.encryption_state();
            (
                (
                    room.are_members_synced(),
                    room.joined_members_count(),
                    room.invited_members_count(),
                ),
                room.topic(),
                (encryption.is_encrypted(), encryption.is_unknown()),
                raw_state(room, "m.room.power_levels").await,
                // What a bridge says of itself, which takes controls away.
                (
                    raw_state(room, "m.bridge").await,
                    raw_state(room, "uk.half-shot.bridge").await,
                    raw_state(room, "com.beeper.bridge").await,
                ),
            )
        };
        let mut info = room.subscribe_info();
        self.spawn_subscription(stop, async move {
            let _handler = handler;
            let mut known = read(&room).await;
            while on_change() {
                sleep(CHANGES_APART).await;
                loop {
                    tokio::select! {
                        () = moved.notified() => break,
                        changed = info.next() => if changed.is_none() { return },
                    }
                    let now = read(&room).await;
                    if now != known {
                        known = now;
                        break;
                    }
                }
            }
        });
        Ok(())
    }

    /// Sets the room's topic for everyone in it (`m.room.topic`), or takes
    /// it away with an empty one. It is sent as plain text, cleaned as a
    /// topic is shown. Only in a Matrix room, with the power as it is now.
    ///
    /// `was` is the topic it was typed over. When the server has another by
    /// now, nothing is sent and that one is returned (empty when it was taken
    /// away), so nobody's change is lost unseen.
    pub async fn set_room_topic(
        &self,
        room_id: &str,
        topic: &str,
        was: &str,
    ) -> Result<Option<String>> {
        let (room, levels) = self.moderated(room_id).await?;
        ensure!(
            levels.user_can_send_state(room.own_user_id(), StateEventType::RoomTopic),
            "You can't change this chat's topic"
        );
        let clean = clean_text(topic, usize::MAX).unwrap_or_default();
        // Something was typed, so taking the topic away was not asked for.
        ensure!(
            !clean.is_empty() || topic.trim().is_empty(),
            "There is nothing to see in that topic"
        );
        ensure!(clean.len() <= TOPIC_MAX, "That topic is too long");
        let now = self
            .server_state(&room, StateEventType::RoomTopic, "")
            .await?;
        let now = clean_text(now["topic"].as_str().unwrap_or(""), usize::MAX).unwrap_or_default();
        if now == clean {
            return Ok(None);
        }
        if now != clean_text(was, usize::MAX).unwrap_or_default() {
            return Ok(Some(now));
        }
        room.set_room_topic(&clean).await.sdk()?;
        Ok(None)
    }

    /// Turns on end-to-end encryption in a Matrix room, for everyone and
    /// for good: Matrix has no way back. Only for the user's own yes. Does
    /// nothing in a room the server says is encrypted already, so what
    /// another admin just set is not replaced.
    ///
    /// The room is encrypted once sync says so, which can be a little after
    /// this returns.
    pub async fn enable_encryption(&self, room_id: &str) -> Result<()> {
        let (room, levels) = self.moderated(room_id).await?;
        ensure!(
            levels.user_can_send_state(room.own_user_id(), StateEventType::RoomEncryption),
            "You can't turn on encryption in this chat"
        );
        // Everyone here, to know that no one is a bridge's bot. It can end
        // well without them all, which `never_bridged` then refuses.
        room.sync_members().await.sdk()?;
        ensure!(
            never_bridged(&room).await?,
            "A bridge could not read this chat if it were encrypted"
        );
        let now = self
            .server_state(&room, StateEventType::RoomEncryption, "")
            .await?;
        if now["algorithm"].is_string() {
            return Ok(());
        }
        room.enable_encryption().await.sdk()
    }

    /// Renames the room for everyone in it (`m.room.name`). `was` is the name
    /// it was typed over, as shown: when the server has another by now, nothing
    /// is sent and that one is returned. A room without a name is shown by who
    /// is in it, and has none to lose.
    pub async fn set_room_name(
        &self,
        room_id: &str,
        name: &str,
        was: &str,
    ) -> Result<Option<String>> {
        // Too long is refused below rather than cut.
        let name = crate::pins::clean_line(name, usize::MAX);
        ensure!(!name.is_empty(), "Empty chat name");
        ensure!(name.chars().count() <= NAME_LIMIT, "That name is too long");
        let room = self.room(room_id)?;
        let now = self
            .server_state(&room, StateEventType::RoomName, "")
            .await?;
        let now = crate::pins::clean_line(now["name"].as_str().unwrap_or(""), NAME_LIMIT);
        if now == name {
            return Ok(None);
        }
        let was = crate::pins::clean_line(was, NAME_LIMIT);
        if now != was {
            // This device still has a name that is gone from the server.
            if !now.is_empty() || room.name().is_some_and(|n| !n.trim().is_empty()) {
                return Ok(Some(now));
            }
            // Never a name: what was shown says who is here, and nobody
            // typed it.
            if name == was {
                return Ok(None);
            }
        }
        room.set_name(name).await.sdk()?;
        Ok(None)
    }

    /// Uploads a PNG or JPEG and makes it the room's photo for everyone
    /// (`m.room.avatar`). The file's metadata is taken out first: a room's
    /// photo is kept by every member's server.
    pub async fn set_room_avatar(&self, room_id: &str, bytes: Vec<u8>) -> Result<()> {
        // Without where it was taken, on what, and any notes in the file.
        let (image_type, bytes) = crate::photo::without_metadata(&bytes)?;
        self.room(room_id)?
            .upload_avatar(&image_type, bytes, None)
            .await
            .sdk()?;
        Ok(())
    }

    /// Invites a Matrix account to the room. The ID is taken only as a
    /// whole, plain Matrix ID, and this account's power to invite is read
    /// again here, whatever the page showed.
    pub async fn invite_to_room(&self, room_id: &str, user_id: &str) -> Result<()> {
        let user = invitee(user_id)?;
        let room = self.room(room_id)?;
        ensure!(
            room.state() == RoomState::Joined,
            "You are not in this chat"
        );
        ensure!(room.own_user_id() != user, "You are already in this chat");
        ensure!(
            room.power_levels()
                .await
                .is_ok_and(|levels| levels.user_can_invite(room.own_user_id())),
            "You can't invite people to this chat"
        );
        room.invite_user_by_id(&user).await.sdk()
    }

    /// Leaves this room, and only this room.
    ///
    /// The SDK's own `Room::leave` also leaves the room named as this one's
    /// predecessor in `m.room.create`. That event is written by whoever made
    /// the room, so it could name any other room this account is in and
    /// take the account out of it. The request here names one room.
    pub async fn leave_room(&self, room_id: &str) -> Result<()> {
        let room = self.room(room_id)?;
        ensure!(
            room.state() == RoomState::Joined,
            "You are not in this chat"
        );
        self.send_leave(&room).await.sdk()?;
        // The room list drops the chat when sync reports the leave, which
        // the server sends at once. A slow sync only delays that.
        let mut info = room.subscribe_info();
        let left = async {
            while room.state() == RoomState::Joined {
                if info.next().await.is_none() {
                    break;
                }
            }
        };
        let _ = matrix_sdk_common::timeout::timeout(left, LEFT_WAIT).await;
        self.room_changed(&room);
        Ok(())
    }

    /// Asks the server to take this account out of `room` and no other: the
    /// one request every way out of a room is made with.
    async fn send_leave(&self, room: &Room) -> matrix_sdk::HttpResult<()> {
        let leave = leave_room::v3::Request::new(room.room_id().to_owned());
        self.client.send(leave).await.map(drop)
    }

    /// Takes back this account's part in a room it is not in yet: declines
    /// an invite, or withdraws a request to join. Leaves that room and no
    /// other, as [`Self::leave_room`] does, then forgets it so the server
    /// stops listing it. A forget that fails is still a room left.
    ///
    /// A server that refuses because there is nothing left to leave (the
    /// invite was taken back, say) counts as left; any other failure is
    /// returned, and the room stays as it was.
    pub(crate) async fn withdraw(&self, room: &Room) -> Result<()> {
        ensure!(
            matches!(room.state(), RoomState::Invited | RoomState::Knocked),
            "You have no open invite to this chat"
        );
        if let Err(e) = self.send_leave(room).await
            && !matches!(e.client_api_error_kind(), Some(ErrorKind::Forbidden))
        {
            return Err(e).sdk();
        }
        self.declined(room).await;
        // Waiting for sync to say it is left could be for ever: once this is
        // forgotten, also by another device, the server need not mention the
        // room again.
        room.update_and_save_room_info(|mut info| {
            info.mark_as_left();
            info.mark_state_partially_synced();
            info.mark_members_missing();
            info.set_latest_event(Default::default());
            (info, RoomInfoNotableUpdateReasons::MEMBERSHIP)
        })
        .await?;
        // The SDK dates an invite only where it has no other in memory: a
        // later one would keep this one's time.
        if let Some(latest) = self.client.latest_events().await {
            latest.forget_room(room.room_id()).await;
            let _ = latest.listen_to_room(room.room_id()).await;
        }
        self.room_changed(room);
        let _ = matrix_sdk_common::timeout::timeout(self.forget(room), crate::GOODBYE).await;
        self.room_changed(room);
        Ok(())
    }

    /// Notes that a room was declined, so that [`remove_declined`] takes it
    /// off the device. A note that cannot be kept is a room that stays, out
    /// of sight.
    pub(crate) async fn declined(&self, room: &Room) {
        let _one = NOTING.lock().await;
        let mut rooms = declined_rooms(&self.client).await;
        if !rooms.iter().any(|id| id == room.room_id()) {
            rooms.push(room.room_id().to_owned());
            note_declined(&self.client, &rooms).await;
        }
    }

    /// Has the server forget a room, which stays here as one that was left
    /// until the next start (see [`remove_declined`]). The SDK's own
    /// `forget` drops it here too, but not all of it: if the sync that says
    /// it is left came first, that room and every sync that has it fail
    /// until a restart (#242).
    async fn forget(&self, room: &Room) -> Result<()> {
        let request = forget_room::v3::Request::new(room.room_id().to_owned());
        self.client.send(request).await.sdk()?;
        if !room.direct_targets().is_empty() {
            room.set_is_direct(false).await.sdk()?;
        }
        Ok(())
    }

    /// Has the room list read this room again.
    pub(crate) fn room_changed(&self, room: &Room) {
        let _ = self.changes.send(Stale {
            all: false,
            rooms: [room.room_id().to_owned()].into(),
            ..Default::default()
        });
    }
}

/// The state store's note of the rooms [`LoomClient::declined`].
const DECLINED: &[u8] = b"loom.declined";
/// Held while that note is read and written.
static NOTING: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

/// Takes rooms this account has joined, here or on another device, off the
/// note: they were not declined in the end, and leaving one later is no
/// reason to remove its messages.
pub(crate) async fn joined(
    client: &matrix_sdk::Client,
    rooms: impl IntoIterator<Item = impl std::borrow::Borrow<matrix_sdk::ruma::OwnedRoomId>>,
) {
    let mut rooms = rooms.into_iter().peekable();
    if rooms.peek().is_none() {
        return;
    }
    let _one = NOTING.lock().await;
    let mut declined = declined_rooms(client).await;
    if declined.is_empty() {
        return;
    }
    let all = declined.len();
    for room in rooms {
        declined.retain(|id| id != room.borrow());
    }
    if declined.len() < all {
        note_declined(client, &declined).await;
    }
}

async fn note_declined(client: &matrix_sdk::Client, rooms: &[matrix_sdk::ruma::OwnedRoomId]) {
    let store = client.state_store();
    let _ = if rooms.is_empty() {
        store.remove_custom_value(DECLINED).await.map(drop)
    } else {
        let note = serde_json::to_vec(rooms).unwrap_or_default();
        store.set_custom_value_no_read(DECLINED, note).await
    };
}

async fn declined_rooms(client: &matrix_sdk::Client) -> Vec<matrix_sdk::ruma::OwnedRoomId> {
    let note = client.state_store().get_custom_value(DECLINED).await;
    note.ok()
        .flatten()
        .and_then(|note| serde_json::from_slice(&note).ok())
        .unwrap_or_default()
}

/// Takes the rooms that were declined off this device: their names, topics,
/// people and messages (#242). Only for a client whose session is not
/// restored yet: from then on the SDK has rooms in memory, and cannot drop
/// one whole. A room this account is in, or invited to again, stays.
pub(crate) async fn remove_declined(client: &matrix_sdk::Client) {
    use matrix_sdk_base::store::RoomLoadSettings;
    use matrix_sdk_common::cross_process_lock::MappedCrossProcessLockState as Lock;
    let rooms = declined_rooms(client).await;
    if rooms.is_empty() {
        return;
    }
    let store = client.state_store();
    let remove = async |id: &matrix_sdk::ruma::OwnedRoomId| -> anyhow::Result<()> {
        let (Lock::Clean(events) | Lock::Dirty(events)) = client
            .event_cache_store()
            .lock()
            .await
            .map_err(|e| anyhow::anyhow!("{e}"))?;
        // Only now: another tab may have joined it during the wait.
        let one = RoomLoadSettings::One(id.clone());
        let known = store.get_room_infos(&one).await?;
        if known.iter().any(|room| {
            room.room_id() == id && !matches!(room.state(), RoomState::Left | RoomState::Banned)
        }) {
            return Ok(());
        }
        // The messages first: the room says they are here.
        events.clear_all_events(Some(id)).await?;
        store.remove_room(id).await?;
        Ok(())
    };
    let mut left = Vec::new();
    for id in rooms {
        if remove(&id).await.is_err() {
            left.push(id);
        }
    }
    // What could not be removed is tried again at the next start.
    if !left.is_empty() {
        tracing::warn!(rooms = left.len(), "declined rooms could not be removed");
    }
    note_declined(client, &left).await;
}

#[cfg(test)]
mod topic_tests {
    use super::clean_topic;

    #[test]
    fn a_topic_keeps_its_words_and_line_breaks() {
        assert_eq!(
            clean_topic("  Saturday loops\nBring water  ").as_deref(),
            Some("Saturday loops\nBring water")
        );
        assert_eq!(clean_topic(" \n\t "), None);
        assert_eq!(clean_topic(""), None);
    }

    #[test]
    fn a_topic_cannot_reorder_or_hide_text() {
        // A right-to-left override would draw "txt.exe" as "exe.txt".
        assert_eq!(
            clean_topic("notes\u{202e}txt.exe\u{202c}").as_deref(),
            Some("notestxt.exe")
        );
        assert_eq!(
            clean_topic("a\u{0}b\u{7}c\u{200b}d\u{2066}e\u{feff}").as_deref(),
            Some("abcde")
        );
        // Joiners are part of how these are written.
        for kept in [
            "\u{645}\u{6cc}\u{200c}\u{62e}\u{648}\u{627}\u{647}\u{645}",
            "\u{1f468}\u{200d}\u{1f467}",
        ] {
            assert_eq!(clean_topic(kept).as_deref(), Some(kept));
        }
    }

    #[test]
    fn a_topic_cannot_push_the_page_away_with_blank_lines() {
        assert_eq!(
            clean_topic("one\n\n\n\n\n\ntwo\r\nthree").as_deref(),
            Some("one\n\ntwo\nthree")
        );
    }

    #[test]
    fn a_long_topic_is_cut() {
        let cut = clean_topic(&"word ".repeat(1000)).unwrap();
        assert_eq!(cut.chars().count(), 1000);
        assert!(cut.ends_with("word\u{2026}"));
    }
}

#[cfg(all(test, not(target_family = "wasm")))]
pub(crate) mod tests {
    use super::RoomDetails;
    use crate::LoomClient;
    use matrix_sdk::{RoomState, test_utils::mocks::MatrixMockServer};
    use serde_json::{Value, json};
    use wiremock::{
        Mock, Request, ResponseTemplate,
        matchers::{body_json, method, path_regex},
    };

    pub(crate) const ROOM: &str = "!walks:loom.test";

    /// A client that has synced `ROOM` with this state.
    pub(crate) async fn joined(
        state: Vec<Value>,
    ) -> (MatrixMockServer, matrix_sdk::Client, LoomClient) {
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = LoomClient::new(client.clone(), std::env::temp_dir());
        let me = client.user_id().unwrap().to_string();
        let mut events = vec![
            json!({"type": "m.room.create", "state_key": "", "sender": "@noor:loom.test",
                "content": {"room_version": "10", "creator": "@noor:loom.test"}}),
            json!({"type": "m.room.member", "state_key": me, "sender": me,
                "content": {"membership": "join"}}),
        ];
        events.extend(state);
        for (i, e) in events.iter_mut().enumerate() {
            e["event_id"] = json!(format!("$state{i}"));
            e["origin_server_ts"] = json!(100 + i);
            if e.get("sender").is_none() {
                e["sender"] = json!("@noor:loom.test");
            }
        }
        sync(
            &server,
            &client,
            json!({"join": {ROOM: {"state": {"events": events}}}}),
        )
        .await;
        (server, client, loom)
    }

    pub(crate) async fn sync(server: &MatrixMockServer, client: &matrix_sdk::Client, rooms: Value) {
        // The SDK takes a response whose token it already holds for a repeat
        // and skips it.
        static BATCH: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
        let batch = BATCH.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        let _scope = server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch": format!("s{batch}"), "rooms": rooms}),
            )
            .mount_as_scoped()
            .await;
        client.sync_once(Default::default()).await.unwrap();
    }

    fn holds(bytes: &[u8], text: &str) -> bool {
        bytes.windows(text.len()).any(|w| w == text.as_bytes())
    }

    fn levels(me: &str, mine: i64, state_default: i64, invite: i64) -> Value {
        json!({"type": "m.room.power_levels", "state_key": "",
            "content": {"users": {"@noor:loom.test": 100, me: mine},
                "state_default": state_default, "invite": invite,
                "events": {"m.room.avatar": 100}}})
    }

    #[tokio::test]
    async fn details_give_the_cleaned_topic_and_only_what_the_power_levels_allow() {
        let server = MatrixMockServer::new().await;
        let me = server
            .client_builder()
            .build()
            .await
            .user_id()
            .unwrap()
            .to_string();
        drop(server);
        // A moderator: may rename and invite, but the photo needs an admin.
        let (_server, _client, loom) = joined(vec![
            levels(&me, 50, 50, 50),
            json!({"type": "m.room.topic", "state_key": "",
                "content": {"topic": "Saturday loops\u{202e}\n\n\n\nBring water"}}),
        ])
        .await;
        assert_eq!(
            loom.room_details(ROOM).await.unwrap(),
            RoomDetails {
                topic: Some("Saturday loops\n\nBring water".into()),
                topic_text: Some("Saturday loops\n\nBring water".into()),
                can_rename: true,
                can_set_avatar: false,
                can_invite: true,
                can_set_topic: true,
                // The server has not said that it isn't on already.
                can_encrypt: false,
                bridge_bot: None,
            }
        );
        // An ordinary member of a room that keeps all three for moderators.
        let (_server, _client, loom) = joined(vec![levels(&me, 0, 50, 50)]).await;
        assert_eq!(
            loom.room_details(ROOM).await.unwrap(),
            RoomDetails::default()
        );
        assert!(loom.room_details("!nowhere:loom.test").await.is_err());
    }

    /// The mock server's account.
    const ME: &str = "@example:localhost";

    fn topic(text: &str) -> Value {
        json!({"type": "m.room.topic", "state_key": "", "content": {"topic": text}})
    }

    fn encryption() -> Value {
        json!({"type": "m.room.encryption", "state_key": "",
            "content": {"algorithm": "m.megolm.v1.aes-sha2"}})
    }

    /// Bridge state from Noor, who runs the room.
    fn bridge() -> Value {
        json!({"type": "m.bridge", "state_key": "net.example.chat",
            "content": {"protocol": {"id": "examplechat"},
                "bridgebot": "@chatbot:loom.test"}})
    }

    /// Keeps what is sent as the room's `kind` state.
    async fn state_sent(
        server: &MatrixMockServer,
        kind: &str,
    ) -> std::sync::Arc<std::sync::Mutex<Vec<Value>>> {
        let sent = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let seen = sent.clone();
        Mock::given(method("PUT"))
            .and(path_regex(format!(r".*/rooms/.*/state/{kind}/.*")))
            .respond_with(move |req: &Request| {
                seen.lock().unwrap().push(req.body_json().unwrap());
                ResponseTemplate::new(200).set_body_json(json!({"event_id": "$sent"}))
            })
            .mount(server.server())
            .await;
        sent
    }

    /// The server's own `m.room.<kind>` of the room.
    async fn server_has(server: &MatrixMockServer, kind: &str, content: Value) {
        Mock::given(method("GET"))
            .and(path_regex(format!(r".*/state/m\.room\.{kind}.*")))
            .respond_with(ResponseTemplate::new(200).set_body_json(content))
            .mount(server.server())
            .await;
    }

    /// [`known_plain`], from a server that says so.
    async fn known_plain_from(server: &MatrixMockServer, client: &matrix_sdk::Client) {
        Mock::given(method("GET"))
            .and(path_regex(r".*/state/m\.room\.encryption.*"))
            .respond_with(
                ResponseTemplate::new(404)
                    .set_body_json(json!({"errcode": "M_NOT_FOUND", "error": "none"})),
            )
            .mount(server.server())
            .await;
        known_plain(client).await;
    }

    /// Has the device know that the room is not encrypted.
    async fn known_plain(client: &matrix_sdk::Client) {
        let room = client.get_room(ROOM.try_into().unwrap()).unwrap();
        let state = room.latest_encryption_state().await.unwrap();
        assert!(!state.is_encrypted() && !state.is_unknown());
    }

    /// The server's list of members, and whether it has the room encrypted.
    async fn asked_before_encrypting(server: &MatrixMockServer, encrypted: bool) {
        Mock::given(method("GET"))
            .and(path_regex(r".*/members$"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({"chunk": []})))
            .mount(server.server())
            .await;
        let answer = if encrypted {
            ResponseTemplate::new(200).set_body_json(encryption()["content"].clone())
        } else {
            ResponseTemplate::new(404)
                .set_body_json(json!({"errcode": "M_NOT_FOUND", "error": "none"}))
        };
        Mock::given(method("GET"))
            .and(path_regex(r".*/state/m\.room\.encryption.*"))
            .respond_with(answer)
            .mount(server.server())
            .await;
    }

    #[tokio::test]
    async fn a_topic_is_set_as_plain_text_and_taken_away_with_an_empty_one() {
        let (server, _client, loom) = joined(vec![levels(ME, 50, 50, 50), topic("Old")]).await;
        let sent = state_sent(&server, r"m\.room\.topic").await;
        server_has(&server, "topic", json!({"topic": "Old"})).await;
        let typed = "  Saturday\u{202e} loops\n\n\nBring water ";
        let set = async |topic: &str| loom.set_room_topic(ROOM, topic, "Old").await;
        assert_eq!(set(typed).await.unwrap(), None);
        assert_eq!(set(" \n ").await.unwrap(), None);
        // Something that shows nothing is not a wish for no topic.
        assert!(set("\u{200b}").await.is_err());
        assert!(set(&"t".repeat(super::TOPIC_MAX + 1)).await.is_err());
        let sent = sent.lock().unwrap().clone();
        assert_eq!(sent.len(), 2, "{sent:?}");
        assert_eq!(sent[0]["topic"], "Saturday loops\n\nBring water");
        assert_eq!(sent[1]["topic"], "");
    }

    #[tokio::test]
    async fn a_long_topic_is_given_whole_to_whoever_may_edit_it() {
        let long = "word ".repeat(400).trim_end().to_owned();
        let (_server, _client, loom) = joined(vec![levels(ME, 50, 50, 50), topic(&long)]).await;
        let details = loom.room_details(ROOM).await.unwrap();
        assert_eq!(details.topic_text.as_deref(), Some(long.as_str()));
        assert!(details.topic.unwrap().chars().count() < long.chars().count());
        // Anyone else reads it, and is given nothing to edit.
        let (_server, _client, loom) = joined(vec![levels(ME, 0, 50, 50), topic(&long)]).await;
        let details = loom.room_details(ROOM).await.unwrap();
        assert!(details.topic.is_some());
        assert_eq!((details.topic_text, details.can_set_topic), (None, false));
    }

    #[tokio::test]
    async fn encryption_is_turned_on_once_and_the_lock_follows_the_synced_event() {
        let (server, client, loom) = joined(vec![levels(ME, 50, 50, 50)]).await;
        asked_before_encrypting(&server, false).await;
        let sent = state_sent(&server, r"m\.room\.encryption").await;
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_rooms_until(Default::default(), move |rooms| tx.send(rooms).is_ok())
            .await
            .unwrap();
        let wait = std::time::Duration::from_secs(10);
        let first = tokio::time::timeout(wait, rx.recv()).await.unwrap();
        assert!(!first.unwrap()[0].encrypted);
        // Sync did not say, so it is only offered once the server has: a
        // page that is told of changes reads it again then.
        let (changed, mut changes) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_room_changes_until(ROOM, Default::default(), move || {
            changed.send(()).is_ok()
        })
        .await
        .unwrap();
        tokio::time::timeout(wait, async {
            while !loom.room_details(ROOM).await.unwrap().can_encrypt {
                changes.recv().await.unwrap();
            }
        })
        .await
        .unwrap();

        let (result, ()) = tokio::join!(loom.enable_encryption(ROOM), async {
            while sent.lock().unwrap().is_empty() {
                tokio::time::sleep(std::time::Duration::from_millis(10)).await;
            }
            let mut event = encryption();
            event["sender"] = json!(ME);
            event["event_id"] = json!("$encrypted");
            event["origin_server_ts"] = json!(500);
            sync(
                &server,
                &client,
                json!({"join": {ROOM: {"timeline": {"events": [event]}}}}),
            )
            .await;
        });
        result.unwrap();
        assert_eq!(
            sent.lock().unwrap().clone(),
            [json!({"algorithm": "m.megolm.v1.aes-sha2"})]
        );
        tokio::time::timeout(wait, async {
            while !rx.recv().await.unwrap()[0].encrypted {}
        })
        .await
        .unwrap();
        // Nothing is left to turn on.
        assert!(!loom.room_details(ROOM).await.unwrap().can_encrypt);
    }

    #[tokio::test]
    async fn encryption_someone_else_just_turned_on_is_not_replaced() {
        let (server, _client, loom) = joined(vec![levels(ME, 50, 50, 50)]).await;
        asked_before_encrypting(&server, true).await;
        let sent = state_sent(&server, r"m\.room\.encryption").await;
        loom.enable_encryption(ROOM).await.unwrap();
        assert!(sent.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn topic_and_encryption_are_refused_without_the_power_and_in_a_bridged_room() {
        for state in [
            vec![levels(ME, 0, 50, 50)],
            // Noor outranks this account, so her word on a bridge counts.
            vec![levels(ME, 50, 50, 50), bridge()],
        ] {
            let (server, client, loom) = joined(state).await;
            asked_before_encrypting(&server, false).await;
            known_plain(&client).await;
            let topics = state_sent(&server, r"m\.room\.topic").await;
            let encryptions = state_sent(&server, r"m\.room\.encryption").await;
            let details = loom.room_details(ROOM).await.unwrap();
            assert!(!details.can_set_topic && !details.can_encrypt);
            assert!(loom.set_room_topic(ROOM, "Mine now", "").await.is_err());
            assert!(loom.enable_encryption(ROOM).await.is_err());
            assert!(topics.lock().unwrap().is_empty());
            assert!(encryptions.lock().unwrap().is_empty());
        }
    }

    /// An admin at a bridge's own level could encrypt its room for good,
    /// and the server would let them. A claim nobody has to believe is
    /// enough to leave that alone; a topic can be changed back.
    #[tokio::test]
    async fn a_room_that_may_be_bridged_is_not_offered_encryption() {
        let (server, client, loom) = joined(vec![levels(ME, 100, 50, 50), bridge()]).await;
        asked_before_encrypting(&server, false).await;
        known_plain(&client).await;
        let sent = state_sent(&server, r"m\.room\.encryption").await;
        let details = loom.room_details(ROOM).await.unwrap();
        assert!(details.can_set_topic && !details.can_encrypt);
        assert!(loom.enable_encryption(ROOM).await.is_err());
        assert!(sent.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn a_room_reports_who_asks_to_join_and_what_changes_about_it() {
        let (server, client, loom) = joined(vec![levels(ME, 50, 50, 50)]).await;
        Mock::given(method("GET"))
            .and(path_regex(r".*/members$"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({"chunk": []})))
            .mount(server.server())
            .await;
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        let stop = crate::SubscriptionStop::default();
        loom.subscribe_room_changes_until(ROOM, stop.clone(), move || tx.send(()).is_ok())
            .await
            .unwrap();
        let wait = std::time::Duration::from_secs(10);
        let quiet = super::CHANGES_APART * 3;
        // Once for listening.
        tokio::time::timeout(wait, rx.recv())
            .await
            .unwrap()
            .unwrap();
        let fern = |membership: &str| {
            json!({"type": "m.room.member", "state_key": "@fern:far.test",
                "sender": "@fern:far.test", "content": {"membership": membership}})
        };
        let mut n = 0;
        let mut says = async |room: &str, mut event: Value| {
            n += 1;
            event["event_id"] = json!(format!("$change{n}"));
            event["origin_server_ts"] = json!(1000 + n);
            if event.get("sender").is_none() {
                event["sender"] = json!("@noor:loom.test");
            }
            sync(
                &server,
                &client,
                json!({"join": {room: {"timeline": {"events": [event]}}}}),
            )
            .await;
        };
        let asking = async || {
            loom.moderated_people(ROOM)
                .await
                .unwrap()
                .iter()
                .any(|p| p.membership == "knock")
        };
        for (event, listed) in [
            (fern("knock"), true),
            // Withdrawn, asked again, then let in from another client.
            (fern("leave"), false),
            (fern("knock"), true),
            (fern("invite"), false),
            (levels(ME, 0, 50, 50), false),
            (topic("New"), false),
            (encryption(), false),
        ] {
            says(ROOM, event.clone()).await;
            let told = tokio::time::timeout(wait, rx.recv()).await;
            assert!(matches!(told, Ok(Some(()))), "{event}");
            assert_eq!(asking().await, listed, "{event}");
            // One change may be told twice, never lost.
            while tokio::time::timeout(quiet, rx.recv()).await.is_ok() {}
        }
        // A message, and someone asking to join another room, are not
        // changes to this one.
        says(
            ROOM,
            json!({"type": "m.room.message",
                "content": {"msgtype": "m.text", "body": "hi"}}),
        )
        .await;
        says("!other:loom.test", fern("knock")).await;
        assert!(tokio::time::timeout(quiet, rx.recv()).await.is_err());
        stop.cancel();
        let ended = tokio::time::timeout(wait, rx.recv()).await;
        assert!(matches!(ended, Ok(None)));
    }

    /// Whoever may name the room could make the name turn the words after
    /// it around, in the list, the header or "Leave ...?".
    #[tokio::test]
    async fn a_rooms_name_cannot_reorder_or_hide_text() {
        let (_server, _client, loom) = joined(vec![json!({"type": "m.room.name",
            "state_key": "", "content": {"name": "Walks\u{202e}gpj.exe\u{0}\u{200b}"}})])
        .await;
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_rooms_until(Default::default(), move |rooms| tx.send(rooms).is_ok())
            .await
            .unwrap();
        let rooms = tokio::time::timeout(std::time::Duration::from_secs(10), rx.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(rooms[0].name, "Walksgpj.exe");
    }

    #[tokio::test]
    async fn rename_sends_the_trimmed_name_and_refuses_an_empty_one() {
        let (server, _client, loom) = joined(vec![]).await;
        Mock::given(method("PUT"))
            .and(path_regex(r".*/rooms/.*/state/m\.room\.name/.*"))
            .and(body_json(json!({"name": "Weekend walks"})))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({"event_id": "$name"})))
            .expect(1)
            .mount(server.server())
            .await;
        assert!(loom.set_room_name(ROOM, "  \n ", "").await.is_err());
        assert!(
            loom.set_room_name(ROOM, &"n".repeat(300), "")
                .await
                .is_err()
        );
        // Without a name the room is shown by who is in it: nothing is lost.
        server_has(&server, "name", json!({})).await;
        let name = "  Weekend\u{0}\u{202e} walks\n";
        let was = "Noor and Fern";
        assert_eq!(loom.set_room_name(ROOM, name, was).await.unwrap(), None);
        // Who is in it, left as it was, is not made its name.
        assert_eq!(loom.set_room_name(ROOM, was, was).await.unwrap(), None);
    }

    #[tokio::test]
    async fn a_name_someone_else_just_took_away_is_said_to_be_gone() {
        let named = json!({"type": "m.room.name", "state_key": "",
            "content": {"name": "Walks"}});
        let (server, _client, loom) = joined(vec![named]).await;
        let sent = state_sent(&server, r"m\.room\.name").await;
        server_has(&server, "name", json!({})).await;
        let set = async |was: &str| loom.set_room_name(ROOM, "Walks", was).await.unwrap();
        assert_eq!(set("Walks").await.as_deref(), Some(""));
        assert!(sent.lock().unwrap().is_empty());
        assert_eq!(set("").await, None);
        assert_eq!(*sent.lock().unwrap(), [json!({"name": "Walks"})]);
    }

    #[tokio::test]
    async fn a_name_someone_else_just_gave_is_not_replaced_unseen() {
        let (server, _client, loom) = joined(vec![]).await;
        let sent = state_sent(&server, r"m\.room\.name").await;
        server_has(&server, "name", json!({"name": "Night\u{202e} walks"})).await;
        let set = async |name: &str, was: &str| loom.set_room_name(ROOM, name, was).await;
        let now = Some("Night walks".to_owned());
        assert_eq!(set("Day walks", "Walks").await.unwrap(), now);
        // Nor does leaving it as it was pass for having it.
        assert_eq!(set("Walks", "Walks").await.unwrap(), now);
        assert_eq!(sent.lock().unwrap().len(), 0);
        assert_eq!(set("Day walks", "Night walks").await.unwrap(), None);
        // The one it has already is not sent again.
        assert_eq!(set("Night walks", "Night walks").await.unwrap(), None);
        assert_eq!(*sent.lock().unwrap(), [json!({"name": "Day walks"})]);
    }

    #[tokio::test]
    async fn a_topic_someone_else_just_set_is_not_replaced_unseen() {
        for (theirs, now) in [("New\u{202e} loops", "New loops"), ("", "")] {
            let (server, _client, loom) = joined(vec![levels(ME, 50, 50, 50), topic("Old")]).await;
            let sent = state_sent(&server, r"m\.room\.topic").await;
            server_has(&server, "topic", json!({"topic": theirs})).await;
            let set = async |topic: &str, was: &str| loom.set_room_topic(ROOM, topic, was).await;
            // Nothing changed here is no reason to say it was saved.
            for mine in ["Mine", "Old"] {
                assert_eq!(set(mine, "Old").await.unwrap().as_deref(), Some(now));
            }
            assert_eq!(sent.lock().unwrap().len(), 0);
            // Said over the one it has now, it is meant.
            assert_eq!(set("Mine", now).await.unwrap(), None);
            assert_eq!(set(now, now).await.unwrap(), None);
            let sent = sent.lock().unwrap().clone();
            assert_eq!(sent.len(), 1, "{sent:?}");
            assert_eq!(sent[0]["topic"], "Mine");
        }
    }

    /// A proxy in front of the server says 404 for its own reasons.
    #[tokio::test]
    async fn a_404_that_is_not_the_servers_word_is_not_taken_for_nothing_there() {
        let (server, client, loom) = joined(vec![levels(ME, 50, 50, 50), topic("Old")]).await;
        asked_before_encrypting(&server, false).await;
        known_plain(&client).await;
        let room = client.get_room(ROOM.try_into().unwrap()).unwrap();
        room.sync_members().await.unwrap();
        assert!(loom.room_details(ROOM).await.unwrap().can_encrypt);
        for answer in [
            ResponseTemplate::new(404).set_body_string("<h1>Not here</h1>"),
            ResponseTemplate::new(404)
                .set_body_json(json!({"errcode": "M_UNRECOGNIZED", "error": "what?"})),
        ] {
            let _proxy = Mock::given(method("GET"))
                .and(path_regex(r".*/state/m\.room\..*"))
                .respond_with(answer)
                .with_priority(1)
                .mount_as_scoped(server.server())
                .await;
            let topics = state_sent(&server, r"m\.room\.topic").await;
            let encryptions = state_sent(&server, r"m\.room\.encryption").await;
            assert!(loom.set_room_topic(ROOM, "Mine", "Old").await.is_err());
            assert!(loom.enable_encryption(ROOM).await.is_err());
            assert!(topics.lock().unwrap().is_empty());
            assert!(encryptions.lock().unwrap().is_empty());
        }
    }

    #[tokio::test]
    async fn a_bridge_coming_to_a_room_is_a_change_to_it() {
        let (server, client, loom) = joined(vec![levels(ME, 100, 50, 50)]).await;
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_room_changes_until(ROOM, Default::default(), move || tx.send(()).is_ok())
            .await
            .unwrap();
        let wait = std::time::Duration::from_secs(5);
        let told = tokio::time::timeout(wait, rx.recv()).await;
        assert!(matches!(told, Ok(Some(()))));
        let mut event = bridge();
        event["sender"] = json!("@noor:loom.test");
        event["event_id"] = json!("$bridge");
        event["origin_server_ts"] = json!(900);
        sync(
            &server,
            &client,
            json!({"join": {ROOM: {"timeline": {"events": [event]}}}}),
        )
        .await;
        let told = tokio::time::timeout(wait, rx.recv()).await;
        assert!(matches!(told, Ok(Some(()))));
    }

    #[tokio::test]
    async fn a_topic_that_cannot_be_compared_is_not_sent() {
        let (server, _client, loom) = joined(vec![levels(ME, 50, 50, 50), topic("Old")]).await;
        let sent = state_sent(&server, r"m\.room\.topic").await;
        Mock::given(method("GET"))
            .and(path_regex(r".*/state/m\.room\.topic.*"))
            .respond_with(
                ResponseTemplate::new(403)
                    .set_body_json(json!({"errcode": "M_FORBIDDEN", "error": "no"})),
            )
            .mount(server.server())
            .await;
        assert!(loom.set_room_topic(ROOM, "Mine", "Old").await.is_err());
        assert!(sent.lock().unwrap().is_empty());
    }

    /// Someone in the room, as their own member event has them.
    fn with(user: &str, membership: &str, extra: Value) -> Value {
        let mut event = json!({"type": "m.room.member", "state_key": user, "sender": user,
            "content": {"membership": membership, "displayname": "Helper"}});
        for (key, value) in extra.as_object().unwrap() {
            event["content"][key] = value.clone();
        }
        event
    }

    /// Whether encryption is offered in a room with `people` once everything
    /// that could be asked was, and that turning it on goes by the same.
    async fn can_be_encrypted(people: Vec<Value>) -> bool {
        let mut state = vec![levels(ME, 50, 50, 50)];
        state.extend(people);
        let (server, client, loom) = joined(state).await;
        asked_before_encrypting(&server, false).await;
        known_plain(&client).await;
        let room = client.get_room(ROOM.try_into().unwrap()).unwrap();
        room.sync_members().await.unwrap();
        let sent = state_sent(&server, r"m\.room\.encryption").await;
        let offered = loom.room_details(ROOM).await.unwrap().can_encrypt;
        if !offered {
            assert!(loom.enable_encryption(ROOM).await.is_err());
        } else {
            // Nothing syncs back here, so how it ends is not the point.
            let _ = tokio::time::timeout(
                std::time::Duration::from_secs(2),
                loom.enable_encryption(ROOM),
            )
            .await;
        }
        assert_eq!(sent.lock().unwrap().len(), usize::from(offered));
        offered
    }

    /// None of these has a bridge event, and encrypting any would cut its
    /// bridge off for good.
    #[tokio::test]
    async fn a_chat_with_a_bridges_bot_is_never_offered_encryption() {
        let fern = || with("@fern:far.test", "join", json!({}));
        let plain = |user: &str| with(user, "join", json!({}));
        for people in [
            // The bot of a bridge someone runs themselves.
            vec![plain("@whatsappbot:example.org")],
            vec![plain("@sh-whatsappbot:example.org"), fern()],
            vec![plain("@_discord_bot:example.org")],
            vec![plain("@Telegram-Bot2:example.org")],
            vec![plain("@mautrixsignalbot:example.org")],
            vec![plain("@whatsapp-bridge:example.org")],
            vec![plain("@appservice-irc:example.org")],
            vec![plain("@heisenbridge:example.org")],
            // Of a bridge to many networks, or that says no network.
            vec![plain("@matterbridge:example.org")],
            vec![plain("@matterbridge-bot:example.org")],
            vec![plain("@bridgebot:example.org")],
            vec![plain("@sh-bridge-bot:example.org")],
            vec![plain("@_slackpuppet_bot:example.org")],
            vec![plain("@_skypepuppet_bot:example.org")],
            vec![plain("@slackpuppet:example.org")],
            vec![plain("@slackbridgebot:example.org")],
            vec![plain("@ircbridgebot:example.org")],
            vec![plain("@bridge:example.org")],
            vec![plain("@_bridge:example.org")],
            vec![plain("@hookshot:example.org")],
            vec![plain("@_bifrost_bot:example.org")],
            // One of Beeper's, or of an on-device bridge, with someone else.
            vec![plain("@examplechatbot:beeper.local"), fern()],
            vec![plain("@examplechat_1:beeper.local"), fern()],
            vec![
                plain("@examplechatbot:ba_ab12.local-examplechat.localhost"),
                fern(),
            ],
            // Only invited so far.
            vec![with("@slackbot:example.org", "invite", json!({}))],
            // Whoever says they are a bridge's, under any name.
            vec![
                with(
                    "@helper:example.org",
                    "join",
                    json!({"com.beeper.bridge.is_bridge_bot": true}),
                ),
                fern(),
            ],
            vec![with(
                "@helper:example.org",
                "invite",
                json!({"com.beeper.bridge.service": "examplechat"}),
            )],
        ] {
            let who = format!("{people:?}");
            assert!(!can_be_encrypted(people).await, "{who}");
        }
    }

    /// Who the details name as the reason encryption is not offered.
    async fn blamed(people: Vec<Value>, level: i64) -> Option<String> {
        let mut state = vec![levels(ME, level, 50, 50)];
        state.extend(people);
        let (server, client, loom) = joined(state).await;
        asked_before_encrypting(&server, false).await;
        known_plain(&client).await;
        let room = client.get_room(ROOM.try_into().unwrap()).unwrap();
        room.sync_members().await.unwrap();
        let details = loom.room_details(ROOM).await.unwrap();
        assert!(details.bridge_bot.is_none() || !details.can_encrypt);
        details.bridge_bot
    }

    /// Only a guess is explained, and only to whom encryption would have been
    /// offered: a real bridge is said elsewhere.
    #[tokio::test]
    async fn a_name_that_keeps_encryption_from_being_offered_is_told() {
        let plain = |user: &str| with(user, "join", json!({}));
        let bot = || plain("@bridge:example.org");
        let fern = || plain("@fern:far.test");
        let told = |id: &str| Some(id.to_owned());
        assert_eq!(
            blamed(vec![fern(), bot()], 50).await,
            told("@bridge:example.org")
        );
        assert_eq!(blamed(vec![fern()], 50).await, None);
        assert_eq!(blamed(vec![bot()], 0).await, None);
        let claims = with(
            "@helper:example.org",
            "join",
            json!({"com.beeper.bridge.is_bridge_bot": true}),
        );
        assert_eq!(blamed(vec![bot(), claims], 50).await, None);
        // Nothing in it can hide or turn round the rest.
        assert_eq!(
            blamed(
                vec![with("@\u{202e}\\_bridgebot:example.org", "join", json!({}))],
                50
            )
            .await
            .as_deref(),
            // The backslash too: else another ID could be spelled like it.
            Some("@\\u{202e}\\u{5c}_bridgebot:example.org")
        );
    }

    #[tokio::test]
    async fn an_ordinary_bot_or_name_does_not_keep_a_chat_from_encryption() {
        assert!(
            can_be_encrypted(vec![
                with("@weatherbot:example.org", "join", json!({})),
                with("@onlinebot:example.org", "join", json!({})),
                with("@abbot:example.org", "join", json!({})),
                with("@puppetbot:example.org", "join", json!({})),
                with("@weatherpuppet:example.org", "join", json!({})),
                with("@cambridgebot:example.org", "join", json!({})),
                with("@signal.fern:example.org", "join", json!({})),
                with("@cambridge:example.org", "join", json!({})),
                with("@golden-gate-bridge:example.org", "join", json!({})),
                with("@bifrost:example.org", "join", json!({})),
                with(
                    "@fern:far.test",
                    "join",
                    json!({"com.beeper.bridge.is_bridge_bot": false}),
                ),
                // Gone, so there is nothing left to cut off.
                with("@whatsappbot:example.org", "leave", json!({})),
            ])
            .await
        );
    }

    #[tokio::test]
    async fn encryption_waits_for_everyone_in_the_chat_to_be_known() {
        for bot in [true, false] {
            let (server, client, loom) = joined(vec![levels(ME, 50, 50, 50)]).await;
            known_plain_from(&server, &client).await;
            let sent = state_sent(&server, r"m\.room\.encryption").await;
            // The bot is only in the server's own list, or the list is refused.
            let mut hidden = with("@whatsappbot:example.org", "join", json!({}));
            hidden["event_id"] = json!("$bot");
            hidden["origin_server_ts"] = json!(5);
            hidden["room_id"] = json!(ROOM);
            Mock::given(method("GET"))
                .and(path_regex(r".*/members$"))
                .respond_with(if bot {
                    ResponseTemplate::new(200).set_body_json(json!({"chunk": [hidden]}))
                } else {
                    ResponseTemplate::new(403)
                        .set_body_json(json!({"errcode": "M_FORBIDDEN", "error": "no"}))
                })
                .mount(server.server())
                .await;
            assert!(!loom.room_details(ROOM).await.unwrap().can_encrypt);
            assert!(loom.enable_encryption(ROOM).await.is_err());
            assert!(!loom.room_details(ROOM).await.unwrap().can_encrypt);
            assert!(sent.lock().unwrap().is_empty());
        }
    }

    #[tokio::test]
    async fn a_room_photo_is_uploaded_then_set_and_must_be_a_png_or_jpeg() {
        let (server, _client, loom) = joined(vec![]).await;
        Mock::given(method("GET"))
            .and(path_regex(r".*/media/config$"))
            .respond_with(
                ResponseTemplate::new(200).set_body_json(json!({"m.upload.size": 10_000_000})),
            )
            .mount(server.server())
            .await;
        // What reaches the server, which every member's server then keeps.
        let sent = std::sync::Arc::new(std::sync::Mutex::new(Vec::<Vec<u8>>::new()));
        let seen = sent.clone();
        Mock::given(method("POST"))
            .and(path_regex(r".*/media/v3/upload$"))
            .respond_with(move |req: &Request| {
                seen.lock().unwrap().push(req.body.clone());
                ResponseTemplate::new(200)
                    .set_body_json(json!({"content_uri": "mxc://loom.test/photo"}))
            })
            .expect(2)
            .mount(server.server())
            .await;
        Mock::given(method("PUT"))
            .and(path_regex(r".*/rooms/.*/state/m\.room\.avatar/.*"))
            .respond_with(|req: &Request| {
                let body: Value = req.body_json().unwrap();
                assert_eq!(body["url"], "mxc://loom.test/photo");
                assert!(
                    body["info"]["mimetype"]
                        .as_str()
                        .unwrap()
                        .starts_with("image/")
                );
                ResponseTemplate::new(200).set_body_json(json!({"event_id": "$photo"}))
            })
            .expect(2)
            .mount(server.server())
            .await;
        assert!(
            loom.set_room_avatar(ROOM, b"GIF89a not allowed".to_vec())
                .await
                .is_err()
        );
        // A file that only starts like a PNG can't be cleaned, so it is
        // not sent.
        assert!(
            loom.set_room_avatar(ROOM, b"\x89PNG\r\n\x1a\nrest".to_vec())
                .await
                .is_err()
        );
        // The picker's file carries where it was taken, on what, and notes.
        let png = crate::photo::tests::png_with_metadata();
        let jpeg = crate::photo::tests::jpeg_with_metadata(6);
        assert!(holds(&png, "tEXt") && holds(&jpeg, "GPS"));
        loom.set_room_avatar(ROOM, png).await.unwrap();
        loom.set_room_avatar(ROOM, jpeg).await.unwrap();
        let sent = sent.lock().unwrap().clone();
        assert_eq!(sent.len(), 2);
        assert!(sent[0].starts_with(b"\x89PNG") && sent[1].starts_with(&[0xff, 0xd8]));
        for upload in &sent {
            for gone in [
                "GPS", "Cam", "made-up", "tEXt", "iTXt", "zTXt", "eXIf", "xmpmeta",
            ] {
                assert!(!holds(upload, gone), "{gone}");
            }
        }
    }

    #[tokio::test]
    async fn invite_names_one_matrix_account() {
        // Anyone may invite here.
        let (server, client, loom) = joined(vec![levels("@theo:loom.test", 0, 50, 0)]).await;
        Mock::given(method("POST"))
            .and(path_regex(r".*/rooms/.*/invite$"))
            .and(body_json(json!({"user_id": "@theo:loom.test"})))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({})))
            .expect(1)
            .mount(server.server())
            .await;
        let me = client.user_id().unwrap().to_string();
        assert!(loom.invite_to_room(ROOM, &me).await.is_err());
        // Only a whole, plain Matrix ID names someone: nothing around it,
        // nothing invisible in it, no second ID after it.
        for wrong in [
            "theo",
            "@theo",
            "theo:loom.test",
            "@:loom.test",
            " @theo:loom.test",
            "@theo:loom.test\n",
            "@theo:loom.test @mallory:evil.test",
            "@theo\u{202e}:loom.test",
            "@the\u{200b}o:loom.test",
            "@th\u{435}o:loom.test",
            "@theo:loom.test\u{0}",
            "@theo:loom.test/../x",
            "#walks:loom.test",
            "!walks:loom.test",
        ] {
            assert!(loom.invite_to_room(ROOM, wrong).await.is_err(), "{wrong:?}");
        }
        assert!(super::invitee(&format!("@{}:loom.test", "a".repeat(250))).is_err());
        loom.invite_to_room(ROOM, "@theo:loom.test").await.unwrap();
    }

    /// The page offers Invite only with the power to; the core reads the
    /// power levels again when asked, so a stale page invites nobody.
    #[tokio::test]
    async fn invite_is_refused_without_the_power_to_invite() {
        let server = MatrixMockServer::new().await;
        let me = server
            .client_builder()
            .build()
            .await
            .user_id()
            .unwrap()
            .to_string();
        drop(server);
        let (server, _client, loom) = joined(vec![levels(&me, 0, 50, 50)]).await;
        Mock::given(method("POST"))
            .and(path_regex(r".*/rooms/.*/invite$"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({})))
            .expect(0)
            .mount(server.server())
            .await;
        assert!(loom.invite_to_room(ROOM, "@theo:loom.test").await.is_err());
    }

    /// The room's creator writes `m.room.create`, so a predecessor named
    /// there is their claim. Leaving their room must not leave the room
    /// they named.
    #[tokio::test]
    async fn leaving_leaves_only_this_room_whatever_its_create_event_names() {
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = LoomClient::new(client.clone(), std::env::temp_dir());
        let me = client.user_id().unwrap().to_string();
        let member = json!({"type": "m.room.member", "state_key": me, "sender": me,
            "event_id": "$join", "origin_server_ts": 1, "content": {"membership": "join"}});
        sync(
            &server,
            &client,
            json!({"join": {
                "!family:loom.test": {"state": {"events": [member]}},
                ROOM: {"state": {"events": [member,
                    {"type": "m.room.create", "state_key": "", "sender": "@mallory:loom.test",
                     "event_id": "$create", "origin_server_ts": 1,
                     "content": {"room_version": "10", "creator": "@mallory:loom.test",
                        "predecessor": {"room_id": "!family:loom.test",
                            "event_id": "$last"}}}]}},
            }}),
        )
        .await;
        let left = std::sync::Arc::new(std::sync::Mutex::new(Vec::<String>::new()));
        let seen = left.clone();
        Mock::given(method("POST"))
            .and(path_regex(r".*/rooms/.*/leave$"))
            .respond_with(move |req: &Request| {
                seen.lock().unwrap().push(req.url.path().to_owned());
                ResponseTemplate::new(200).set_body_json(json!({}))
            })
            .mount(server.server())
            .await;
        let started = std::time::Instant::now();
        let (result, ()) = tokio::join!(loom.leave_room(ROOM), async {
            tokio::time::sleep(std::time::Duration::from_millis(50)).await;
            let gone = json!({"type": "m.room.member", "state_key": me, "sender": me,
                "event_id": "$gone", "origin_server_ts": 2,
                "content": {"membership": "leave"}});
            sync(
                &server,
                &client,
                json!({"leave": {ROOM: {"timeline": {"events": [gone]}}}}),
            )
            .await;
        });
        result.unwrap();
        // Returned on the sync's news, not on the wait running out.
        assert!(started.elapsed() < super::LEFT_WAIT);
        let left = left.lock().unwrap().clone();
        assert_eq!(left.len(), 1, "{left:?}");
        assert!(left[0].contains("walks"), "{left:?}");
        let state = |id: &str| {
            client
                .get_room(<&matrix_sdk::ruma::RoomId>::try_from(id).unwrap())
                .unwrap()
                .state()
        };
        assert_eq!(state(ROOM), RoomState::Left);
        assert_eq!(state("!family:loom.test"), RoomState::Joined);
        // A room already left has nothing to leave.
        assert!(loom.leave_room(ROOM).await.is_err());
    }

    /// Invites (or, with `kind` "knock", asks to join) `!party:else.test`
    /// by a stripped state that names `predecessor` as the room before it,
    /// for an account that is in `!family:loom.test`.
    async fn with_an_open(
        kind: &str,
        predecessor: &str,
    ) -> (MatrixMockServer, matrix_sdk::Client, LoomClient) {
        let server = crate::tests::own_server().await;
        let client = server.client_builder().build().await;
        let loom = LoomClient::new(client.clone(), std::env::temp_dir());
        let me = client.user_id().unwrap().to_string();
        let events = json!({"events": [
            {"type": "m.room.create", "state_key": "", "sender": "@mallory:else.test",
             "content": {"room_version": "10", "creator": "@mallory:else.test",
                "predecessor": {"room_id": predecessor, "event_id": "$last"}}},
            {"type": "m.room.member", "state_key": me, "sender": "@mallory:else.test",
             "content": {"membership": kind}},
        ]});
        sync(
            &server,
            &client,
            json!({
                "join": {"!family:loom.test": {"state": {"events": [
                    {"type": "m.room.member", "state_key": me, "sender": me,
                     "event_id": "$join", "origin_server_ts": 1,
                     "content": {"membership": "join"}}]}}},
                kind: {PARTY: {format!("{kind}_state"): events}},
            }),
        )
        .await;
        assert!(
            client
                .get_room(party())
                .unwrap()
                .predecessor_room()
                .is_some()
        );
        (server, client, loom)
    }

    const PARTY: &str = "!party:else.test";

    fn party() -> &'static matrix_sdk::ruma::RoomId {
        PARTY.try_into().unwrap()
    }

    /// Answers `/{call}` for every room with `code`.
    async fn answers(server: &MatrixMockServer, call: &str, code: u16) {
        let body = match code {
            200 => json!({}),
            403 => json!({"errcode": "M_FORBIDDEN", "error": "not in the room"}),
            _ => json!({"errcode": "M_UNKNOWN", "error": "no"}),
        };
        Mock::given(method("POST"))
            .and(path_regex(format!(r".*/rooms/[^/]+/{call}$")))
            .respond_with(ResponseTemplate::new(code).set_body_json(body))
            .mount(server.server())
            .await;
    }

    /// The rooms the server was asked to `/{call}`, by request path.
    async fn asked(server: &MatrixMockServer, call: &str) -> Vec<String> {
        let all = server.server().received_requests().await.unwrap();
        all.iter()
            .map(|r| r.url.path().replace("%21", "!").replace("%3A", ":"))
            .filter(|p| p.ends_with(&format!("/{call}")))
            .collect()
    }

    /// What an invite says of the room before it is the inviter's claim.
    /// Declining must not leave the room they named, nor go round for ever
    /// when they named the invite's own.
    #[tokio::test]
    async fn declining_leaves_only_the_invite_whatever_its_create_event_names() {
        for predecessor in ["!family:loom.test", PARTY] {
            let (server, client, loom) = with_an_open("invite", predecessor).await;
            answers(&server, "leave", 200).await;
            answers(&server, "forget", 200).await;
            tokio::time::timeout(
                std::time::Duration::from_secs(5),
                loom.decline_invite(PARTY),
            )
            .await
            .expect("declining came to an end")
            .unwrap();
            for call in ["leave", "forget"] {
                let asked = asked(&server, call).await;
                assert_eq!(asked.len(), 1, "{asked:?}");
                assert!(asked[0].contains(PARTY), "{asked:?}");
            }
            assert!(client.invited_rooms().is_empty());
            let family = client.get_room("!family:loom.test".try_into().unwrap());
            assert_eq!(family.unwrap().state(), RoomState::Joined);
        }
    }

    #[tokio::test]
    async fn an_invite_whose_forget_fails_or_that_was_taken_back_is_declined() {
        for (leave, forget) in [(200, 400), (403, 200)] {
            let (server, client, loom) = with_an_open("invite", PARTY).await;
            answers(&server, "leave", leave).await;
            answers(&server, "forget", forget).await;
            let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
            loom.subscribe_rooms_until(Default::default(), move |rooms| tx.send(rooms).is_ok())
                .await
                .unwrap();
            let listed = |rooms: Vec<crate::RoomSummary>| rooms.iter().any(|r| r.id == PARTY);
            let wait = std::time::Duration::from_secs(10);
            let first = tokio::time::timeout(wait, rx.recv()).await.unwrap();
            assert!(listed(first.unwrap()));
            loom.decline_invite(PARTY).await.unwrap();
            assert!(client.invited_rooms().is_empty());
            // Gone from the list without a sync to say so.
            tokio::time::timeout(wait, async { while listed(rx.recv().await.unwrap()) {} })
                .await
                .unwrap();
        }
    }

    /// The sync that says the invite is declined has other chats' messages
    /// too, and a later invite to the same room can be used.
    #[tokio::test]
    async fn the_sync_after_a_declined_invite_is_taken_whole() {
        let (server, client, loom) = with_an_open("invite", PARTY).await;
        answers(&server, "leave", 200).await;
        // The sync overtakes it, as on a real server.
        Mock::given(method("POST"))
            .and(path_regex(r".*/forget$"))
            .respond_with(
                ResponseTemplate::new(200)
                    .set_body_json(json!({}))
                    .set_delay(std::time::Duration::from_millis(500)),
            )
            .mount(server.server())
            .await;
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_rooms_until(Default::default(), move |rooms| tx.send(rooms).is_ok())
            .await
            .unwrap();
        let wait = std::time::Duration::from_secs(10);
        let listed = async { while !rx.recv().await.unwrap().iter().any(|r| r.id == PARTY) {} };
        tokio::time::timeout(wait, listed).await.unwrap();
        let me = client.user_id().unwrap().to_string();
        let gone = json!({"type": "m.room.member", "state_key": me, "sender": me,
            "event_id": "$gone", "origin_server_ts": 2, "content": {"membership": "leave"}});
        let hello = json!({"type": "m.room.message", "sender": "@dad:loom.test",
            "event_id": "$hello", "origin_server_ts": 3,
            "content": {"msgtype": "m.text", "body": "Dinner at six"}});
        let news = async {
            while asked(&server, "forget").await.is_empty() {
                tokio::time::sleep(std::time::Duration::from_millis(5)).await;
            }
            sync(
                &server,
                &client,
                json!({"leave": {PARTY: {"timeline": {"events": [gone]}}},
                   "join": {"!family:loom.test": {"timeline": {"events": [hello]}}}}),
            )
            .await;
        };
        let (declined, ()) = tokio::join!(loom.decline_invite(PARTY), news);
        declined.unwrap();
        let caches = client.event_cache().unwrap();
        let (family, _keep) = caches
            .room("!family:loom.test".try_into().unwrap())
            .await
            .unwrap();
        let events = family.events().await.unwrap();
        assert!(
            events
                .iter()
                .any(|e| e.event_id().is_some_and(|id| id == "$hello"))
        );
        // Invited again, and accepted.
        let back = json!({"type": "m.room.member", "state_key": me, "sender": me,
            "event_id": "$back", "origin_server_ts": 4, "content": {"membership": "join"}});
        let rooms = json!({"join": {PARTY: {"timeline": {"events": [back]}}}});
        sync(&server, &client, rooms).await;
        let (party, _keep) = caches.room(party()).await.unwrap();
        assert!(!party.events().await.unwrap().is_empty());
    }

    /// A later invite to a room that was declined is as new as any other: it
    /// has the time it came at, and not the first one's.
    #[tokio::test]
    async fn a_second_invite_has_a_time_of_its_own() {
        let (server, client, loom) = with_an_open("invite", PARTY).await;
        answers(&server, "leave", 200).await;
        answers(&server, "forget", 200).await;
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_rooms_until(Default::default(), move |rooms| tx.send(rooms).is_ok())
            .await
            .unwrap();
        let mut dated = async |id: &str, since: u64| {
            let wait = std::time::Duration::from_secs(10);
            tokio::time::timeout(wait, async {
                loop {
                    let rooms = rx.recv().await.unwrap();
                    let party = rooms.iter().find(|r| r.id == id);
                    if party.is_some_and(|r| r.last_ts.is_some_and(|ts| ts >= since)) {
                        break;
                    }
                }
            })
            .await
            .expect("the invite has no time of its own");
        };
        let me = client.user_id().unwrap().to_string();
        let invited = |id: &str| {
            json!({"invite": {id: {"invite_state": {"events": [
            {"type": "m.room.member", "state_key": me, "sender": "@mallory:else.test",
             "content": {"membership": "invite"}}]}}}})
        };
        sync(&server, &client, invited(PARTY)).await;
        dated(PARTY, 1).await;
        loom.decline_invite(PARTY).await.unwrap();
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
        let then = crate::now_ms();
        sync(&server, &client, invited(PARTY)).await;
        dated(PARTY, then).await;
        // The first invite to a room comes before the SDK listens to it.
        const NEW: &str = "!new:else.test";
        sync(&server, &client, invited(NEW)).await;
        let id = matrix_sdk::ruma::RoomId::parse(NEW).unwrap();
        loom.room_changed(&client.get_room(&id).unwrap());
        dated(NEW, then).await;
        loom.stop().await;
    }

    /// Accepting a later invite, here or on another device, is the end of
    /// having declined: the room's messages stay when it is left again.
    #[tokio::test]
    async fn a_room_joined_after_it_was_declined_is_not_removed() {
        for here in [true, false] {
            let (server, client, loom) = with_an_open("invite", PARTY).await;
            answers(&server, "leave", 200).await;
            answers(&server, "forget", 200).await;
            Mock::given(method("POST"))
                .and(path_regex(r".*/join/?.*$"))
                .respond_with(ResponseTemplate::new(200).set_body_json(json!({ "room_id": PARTY })))
                .mount(server.server())
                .await;
            loom.decline_invite(PARTY).await.unwrap();
            assert_eq!(super::declined_rooms(&client).await, [party()]);
            let me = client.user_id().unwrap().to_string();
            let mine = |membership: &str, ts: u64| {
                json!({"type": "m.room.member", "state_key": me, "sender": me,
                    "event_id": format!("$own{ts}"), "origin_server_ts": ts,
                    "content": {"membership": membership}})
            };
            let invite = json!({"type": "m.room.member", "state_key": me,
                "sender": "@mallory:else.test", "content": {"membership": "invite"}});
            let again = json!({"invite": {PARTY: {"invite_state": {"events": [invite]}}}});
            sync(&server, &client, again).await;
            if here {
                loom.accept_invite(PARTY).await.unwrap();
            } else {
                let body = json!({"next_batch": "elsewhere", "rooms": {"join": {PARTY:
                    {"timeline": {"events": [mine("join", 5)]}}}}});
                let _scope = server
                    .mock_sync()
                    .respond_with_code_and_json(200, body)
                    .mount_as_scoped()
                    .await;
                loom.sync_now().await;
            }
            assert!(super::declined_rooms(&client).await.is_empty(), "{here}");
        }
    }

    /// The SDK's half of a sync goes on while the note is seen to. Left
    /// alone, it could keep a lock on the store that the note waits for.
    #[tokio::test]
    async fn a_sync_goes_on_while_the_note_of_declined_rooms_waits() {
        let (server, client, loom) = with_an_open("invite", PARTY).await;
        answers(&server, "leave", 200).await;
        answers(&server, "forget", 200).await;
        loom.decline_invite(PARTY).await.unwrap();
        use matrix_sdk::ruma::events::room::member::OriginalSyncRoomMemberEvent;
        use std::time::Duration;
        // Something of the SDK's that needs the sync to go on to its end.
        let (done, mut handled) = tokio::sync::watch::channel(false);
        client.add_event_handler(async move |_: OriginalSyncRoomMemberEvent| {
            tokio::time::sleep(Duration::from_millis(20)).await;
            done.send_replace(true);
        });
        let me = client.user_id().unwrap().to_string();
        let body = json!({"next_batch": "elsewhere",
            "rooms": {"join": {PARTY: {"timeline": {"events": [
                {"type": "m.room.member", "state_key": me, "sender": me,
                 "event_id": "$own", "origin_server_ts": 5,
                 "content": {"membership": "join"}}]}}}}});
        server
            .mock_sync()
            .respond_with_code_and_json(200, body)
            .mount()
            .await;
        let held = super::NOTING.lock().await;
        let watched = async {
            let wait = Duration::from_secs(5);
            let went_on = tokio::time::timeout(wait, handled.wait_for(|done| *done))
                .await
                .is_ok();
            drop(held);
            went_on
        };
        let ((), went_on) = tokio::join!(loom.sync_now(), watched);
        assert!(went_on, "the sync stood still");
        assert!(super::declined_rooms(&client).await.is_empty());
    }

    /// Another tab can join the room while this one waits for the store.
    #[tokio::test]
    async fn a_room_joined_while_the_store_is_waited_for_is_not_removed() {
        use matrix_sdk_common::cross_process_lock::CrossProcessLockConfig;
        let dir = std::env::temp_dir().join(format!(
            "loom-tabs-{}",
            matrix_sdk::ruma::TransactionId::new()
        ));
        let server = crate::tests::own_server().await;
        let tab = async |name: &str| {
            let builder = server.client_builder().on_builder(|b| {
                b.sqlite_store(&dir, None)
                    .cross_process_store_config(CrossProcessLockConfig::multi_process(name))
            });
            builder.build().await
        };
        let first = tab("first").await;
        let own = |membership: &str| {
            json!({"timeline": {"events": [{"type": "m.room.member",
                "state_key": "@example:localhost", "sender": "@example:localhost",
                "event_id": format!("${membership}"), "origin_server_ts": 1,
                "content": {"membership": membership}}]}})
        };
        sync(&server, &first, json!({"leave": {PARTY: own("leave")}})).await;
        let note = serde_json::to_vec(&[party()]).unwrap();
        let store = first.state_store();
        store.set_custom_value(super::DECLINED, note).await.unwrap();
        let second = tab("second").await;
        let held = first.event_cache_store().lock().await.unwrap();
        let joins = async {
            tokio::time::sleep(std::time::Duration::from_millis(300)).await;
            sync(&server, &first, json!({"join": {PARTY: own("join")}})).await;
            drop(held);
        };
        tokio::join!(super::remove_declined(&second), joins);
        use matrix_sdk_base::store::RoomLoadSettings;
        let one = RoomLoadSettings::One(party().to_owned());
        let kept = second.state_store().get_room_infos(&one).await.unwrap();
        assert_eq!(kept.len(), 1, "the room was removed");
        assert_eq!(kept[0].state(), RoomState::Joined);
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// A declined room's name, people and messages are off the device at the
    /// next start. One that has invited this account again since is not
    /// touched, and neither is any other.
    #[tokio::test]
    async fn a_declined_room_is_gone_from_the_device_at_the_next_start() {
        const AGAIN: &str = "!again:else.test";
        const FAMILY: &str = "!family:loom.test";
        let id = |room: &str| matrix_sdk::ruma::RoomId::parse(room).unwrap();
        let dir = std::env::temp_dir().join(format!(
            "loom-declined-{}",
            matrix_sdk::ruma::TransactionId::new()
        ));
        let server = crate::tests::own_server().await;
        server.mock_versions().ok().mount().await;
        answers(&server, "leave", 200).await;
        answers(&server, "forget", 200).await;
        let start = async || {
            let record = json!({
                "homeserver": server.uri(), "user_id": "@example:localhost",
                "device_id": "MYD3V1C31D", "access_token": "1234", "store": "store",
            });
            LoomClient::restore(&dir, &record.to_string())
                .await
                .unwrap()
        };
        let stop = async |loom: LoomClient| {
            loom.stop().await;
            drop(loom);
        };
        let me = "@example:localhost";
        let message = |id: &str| {
            json!({"type": "m.room.message", "sender": "@mallory:else.test",
                "event_id": id, "origin_server_ts": 3,
                "content": {"msgtype": "m.text", "body": "come over"}})
        };
        let member = |membership: &str| {
            json!({"type": "m.room.member", "state_key": me, "sender": me,
                "event_id": format!("$me-{membership}"), "origin_server_ts": 1,
                "content": {"membership": membership}})
        };
        let invited = json!({"invite_state": {"events": [
            {"type": "m.room.name", "state_key": "", "sender": "@mallory:else.test",
             "content": {"name": "Surprise party"}},
            member("invite")]}});
        // It was joined once, and left, so it has messages here.
        let was = |event: &str| {
            json!({"timeline": {"events": [
            member("join"), message(event), member("leave")]}})
        };

        let loom = start().await;
        loom.client().event_cache().unwrap();
        let family = json!({"timeline": {"events": [member("join"), message("$f")]}});
        sync(
            &server,
            loom.client(),
            json!({"join": {FAMILY: family},
                "leave": {PARTY: was("$p"), AGAIN: was("$a")}}),
        )
        .await;
        let both = json!({"invite": {PARTY: invited, AGAIN: invited}});
        sync(&server, loom.client(), both).await;
        loom.decline_invite(PARTY).await.unwrap();
        loom.decline_invite(AGAIN).await.unwrap();
        sync(&server, loom.client(), json!({"invite": {AGAIN: invited}})).await;
        stop(loom).await;

        let kept = async |loom: &LoomClient, room: &str| {
            let caches = loom.client().event_cache().unwrap();
            let (cache, _keep) = caches.room(&id(room)).await.unwrap();
            !cache.events().await.unwrap().is_empty()
        };
        let loom = start().await;
        let client = loom.client();
        assert!(client.get_room(&id(PARTY)).is_none(), "it is still here");
        let store = client.state_store();
        use matrix_sdk::ruma::events::StateEventType;
        let state = store
            .get_state_events(&id(PARTY), StateEventType::RoomMember)
            .await;
        assert!(state.unwrap().is_empty(), "its people are still here");
        assert_eq!(
            client.get_room(&id(AGAIN)).unwrap().state(),
            RoomState::Invited
        );
        assert!(kept(&loom, FAMILY).await);
        // Invited once more, it is a room like any other.
        sync(&server, client, json!({"invite": {PARTY: invited}})).await;
        assert_eq!(
            client.get_room(&id(PARTY)).unwrap().state(),
            RoomState::Invited
        );
        let joined = json!({"timeline": {"events": [member("join"), message("$new")]}});
        sync(&server, client, json!({"join": {PARTY: joined}})).await;
        let caches = client.event_cache().unwrap();
        let (cache, _keep) = caches.room(&id(PARTY)).await.unwrap();
        let events = cache.events().await.unwrap();
        let ids: Vec<_> = events.iter().filter_map(|e| e.event_id()).collect();
        assert!(ids.iter().any(|e| *e == "$new"), "{ids:?}");
        assert!(!ids.iter().any(|e| *e == "$p"), "{ids:?}");
        stop(loom).await;
        // It was joined since, so a later start leaves it alone.
        let loom = start().await;
        assert!(kept(&loom, PARTY).await);
        stop(loom).await;
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// Its screen stays open when sync takes the invite away, and has to be
    /// answerable: there is nothing left to ask the server for.
    #[tokio::test]
    async fn an_invite_sync_already_took_away_is_declined() {
        for membership in ["leave", "ban"] {
            let (server, client, loom) = with_an_open("invite", PARTY).await;
            let me = client.user_id().unwrap().to_string();
            let gone = json!({"type": "m.room.member", "state_key": me,
                "sender": "@mallory:else.test", "event_id": "$gone", "origin_server_ts": 2,
                "content": {"membership": membership}});
            sync(
                &server,
                &client,
                json!({"leave": {PARTY: {"timeline": {"events": [gone]}}}}),
            )
            .await;
            let state = client.get_room(party()).unwrap().state();
            assert!(matches!(state, RoomState::Left | RoomState::Banned));
            loom.decline_invite(PARTY).await.unwrap();
            loom.decline_invite(PARTY).await.unwrap();
            assert!(asked(&server, "leave").await.is_empty());
        }
    }

    #[tokio::test]
    async fn an_invite_the_server_would_not_decline_stays() {
        let (server, client, loom) = with_an_open("invite", PARTY).await;
        answers(&server, "leave", 400).await;
        answers(&server, "forget", 200).await;
        assert!(loom.decline_invite(PARTY).await.is_err());
        assert_eq!(
            client.get_room(party()).unwrap().state(),
            RoomState::Invited
        );
        assert!(asked(&server, "forget").await.is_empty());
    }

    #[tokio::test]
    async fn only_an_open_invite_is_declined_and_a_knock_is_withdrawn_the_same_way() {
        let (server, client, loom) = with_an_open("knock", "!family:loom.test").await;
        answers(&server, "leave", 200).await;
        answers(&server, "forget", 200).await;
        // A room this account is in is never left by declining, and neither
        // is one it only asked to join.
        for not_an_invite in ["!family:loom.test", PARTY] {
            assert!(loom.decline_invite(not_an_invite).await.is_err());
        }
        assert!(asked(&server, "leave").await.is_empty());
        let knocked = client.get_room(party()).unwrap();
        assert_eq!(knocked.state(), RoomState::Knocked);
        loom.withdraw(&knocked).await.unwrap();
        let left = asked(&server, "leave").await;
        assert!(left.len() == 1 && left[0].contains(PARTY), "{left:?}");
        assert_eq!(client.get_room(party()).unwrap().state(), RoomState::Left);
        let family = client.get_room("!family:loom.test".try_into().unwrap());
        assert_eq!(family.unwrap().state(), RoomState::Joined);
    }
}
