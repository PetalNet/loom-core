//! Unsent drafts, synced through Matrix room account data so they follow the
//! account to its other devices and survive signing out (#413).
//!
//! Matrix has no draft event of its own. The format is Loom's proposal for
//! one, `docs/draft-sync-msc.md`, under its unstable names; sources checked on
//! 2026-12-26:
//! - MSC4146 "Shared Message Drafts", which kept drafts in a room of their
//!   own. Closed without being accepted.
//! - MSC4483 "Encrypted Account Data", open. Its key is in secret storage, so
//!   a device verified by emoji may not have it.
//! - mautrix-go's `event/type.go`, which lists the event types in use and has
//!   none for drafts.
//!
//! Account data is not encrypted by the server, so each draft is sealed with
//! a key only devices holding this account's verified identity can derive. The
//! homeserver sees that a room has a draft entry, roughly how long it is and
//! when it changed, never its text. A cleared draft is sealed too, so another
//! device can tell "sent or deleted since" from "never written".
//!
//! Builds before 2027 wrote `dev.petalnet.loom.draft.v1`, sealed with the
//! contact book's key. [`merged`] still reads it and [`LoomClient::write_draft`]
//! clears it; `docs/drafts.md` says how the two get along and until when.
use super::{LoomClient, ReplyQuote, SdkResult, SubscriptionStop};
use crate::contacts::{BookKey, Sealed};
use anyhow::{Result, anyhow, ensure};
use base64::{Engine, engine::general_purpose::STANDARD_NO_PAD};
use chacha20poly1305::{
    KeyInit, XChaCha20Poly1305, XNonce,
    aead::{Aead, Payload},
};
use hkdf::Hkdf;
use matrix_sdk::ruma::{
    EventId, OwnedRoomId, UserId,
    api::{client::config::get_room_account_data, error::ErrorKind},
    events::AnyRoomAccountDataEvent,
    serde::Raw,
};
use matrix_sdk_common::{SendOutsideWasm, SyncOutsideWasm};
use rand::RngCore;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::Sha256;
use tokio::sync::broadcast::{Sender, error::RecvError};
use zeroize::Zeroizing;

pub(crate) const DRAFT: &str = "dev.petalnet.draft";
const ALGORITHM: &str = "dev.petalnet.draft.v1.xchacha20-poly1305";

/// What builds before the proposal wrote.
const OLD: &str = "dev.petalnet.loom.draft.v1";

// A draft's text and what it replies to; far below the event size limit.
const MAX_BYTES: usize = 32 * 1024;

/// Drafts are padded to a multiple of this, so an entry's length doesn't
/// follow every key typed.
const BLOCK: usize = 256;

/// The latest time a draft can have: the last one JavaScript can tell.
const LAST: i64 = 8_640_000_000_000_000;

/// How far ahead of this device's clock a draft's time may be: 36500 days,
/// about a century. A clock that fell back to 1970 still reads today's drafts,
/// and there is room for later ones. One from later still is none.
const AHEAD: i64 = 36_500 * 24 * 60 * 60 * 1000;

/// Beside the proposal's fields: the time of the old entry last taken over.
/// There is one old entry per room, so one with any other time is new.
const TAKEN: &str = "dev.petalnet.loom.old";

/// Beside them too: the times of the drafts this one was joined with and still
/// ends with, each on lines of its own. A device that has just sent one of
/// those takes it out again.
const JOINED: &str = "dev.petalnet.loom.joined";

/// The rooms whose synced draft a sync changed, or None where any may have:
/// this device can read them only now, or a sync's own word was missed.
pub(crate) type Changes = Sender<Option<OwnedRoomId>>;

/// Whether a room's account data from a sync has its draft in it.
pub(crate) fn among(data: &[Raw<AnyRoomAccountDataEvent>]) -> bool {
    data.iter()
        .any(|event| matches!(event.get_field::<String>("type"), Ok(Some(kind)) if kind == DRAFT || kind == OLD))
}

/// A sealed draft as the server has it.
#[derive(Serialize, Deserialize)]
struct Envelope {
    algorithm: String,
    key_id: String,
    nonce: String,
    ciphertext: String,
}

/// The key of this account's drafts, derived from the self-signing key every
/// verified device holds and named by its public half.
struct DraftKey {
    cipher: XChaCha20Poly1305,
    id: String,
}

impl DraftKey {
    fn derive(public: &str, seed: &str) -> Result<Self> {
        let seed = Zeroizing::new(
            STANDARD_NO_PAD
                .decode(seed.trim_end_matches('='))
                .map_err(|_| anyhow!("Invalid self-signing seed"))?,
        );
        ensure!(seed.len() == 32, "Invalid self-signing seed");
        let mut key = Zeroizing::new([0u8; 32]);
        Hkdf::<Sha256>::new(Some(DRAFT.as_bytes()), &seed)
            .expand(ALGORITHM.as_bytes(), &mut *key)
            .map_err(|_| anyhow!("Draft key derivation failed"))?;
        Ok(Self {
            cipher: XChaCha20Poly1305::new(&(*key).into()),
            id: public.to_owned(),
        })
    }

    /// Binds a draft to its account and room, so the server cannot move one
    /// elsewhere. The room's ID is last, as the one part of these the server
    /// chooses.
    fn aad(&self, user: &UserId, room_id: &str) -> Vec<u8> {
        [DRAFT, ALGORITHM, &self.id, user.as_str(), room_id]
            .join("\n")
            .into_bytes()
    }

    fn seal(&self, user: &UserId, room_id: &str, data: &str) -> Result<Envelope> {
        let mut nonce = [0u8; 24];
        rand::thread_rng().fill_bytes(&mut nonce);
        self.seal_with(nonce, user, room_id, data)
    }

    /// Only [`Self::seal`] and the test vector call this: a nonce must never
    /// be used twice.
    fn seal_with(
        &self,
        nonce: [u8; 24],
        user: &UserId,
        room_id: &str,
        data: &str,
    ) -> Result<Envelope> {
        let length = data.len().next_multiple_of(BLOCK);
        ensure!(length <= MAX_BYTES, "Draft too large to sync");
        let mut padded = Zeroizing::new(data.as_bytes().to_vec());
        // JSON may have spaces after it.
        padded.resize(length, b' ');
        let ciphertext = self
            .cipher
            .encrypt(
                &XNonce::from(nonce),
                Payload {
                    msg: &padded,
                    aad: &self.aad(user, room_id),
                },
            )
            .map_err(|_| anyhow!("Draft encryption failed"))?;
        Ok(Envelope {
            algorithm: ALGORITHM.to_owned(),
            key_id: self.id.clone(),
            nonce: STANDARD_NO_PAD.encode(nonce),
            ciphertext: STANDARD_NO_PAD.encode(ciphertext),
        })
    }

    /// `None` for no entry, a deleted one (`{}`), or one this device has no
    /// way to read: of another algorithm, or sealed under an identity this
    /// account has since replaced.
    fn open(&self, user: &UserId, room_id: &str, content: &Value) -> Result<Option<Value>> {
        let Ok(sealed) = Envelope::deserialize(content) else {
            return Ok(None);
        };
        if sealed.algorithm != ALGORITHM || sealed.key_id != self.id {
            return Ok(None);
        }
        let nonce: [u8; 24] = STANDARD_NO_PAD
            .decode(&sealed.nonce)?
            .try_into()
            .map_err(|_| anyhow!("Invalid draft nonce"))?;
        let plain = self
            .cipher
            .decrypt(
                &XNonce::from(nonce),
                Payload {
                    msg: &STANDARD_NO_PAD.decode(&sealed.ciphertext)?,
                    aad: &self.aad(user, room_id),
                },
            )
            .map_err(|_| anyhow!("Draft decryption failed"))?;
        let draft: Value = serde_json::from_slice(&plain)?;
        ensure!(
            draft["body"].is_string() && time(&draft).is_some(),
            "Invalid synced draft"
        );
        Ok(Some(draft))
    }
}

/// Whether an entry is sealed in a way only a newer build knows.
fn too_new(content: &Value) -> bool {
    content["algorithm"]
        .as_str()
        .is_some_and(|a| a != ALGORITHM)
}

/// Whether an entry was sealed under another identity than this device's.
fn foreign(key: &DraftKey, content: &Value) -> bool {
    content["key_id"].as_str().is_some_and(|id| id != key.id)
}

fn time(draft: &Value) -> Option<i64> {
    draft["ts"].as_i64().filter(|ts| (0..=LAST).contains(ts))
}

fn replies_to(draft: &Value) -> Option<&str> {
    draft["m.relates_to"]["m.in_reply_to"]["event_id"].as_str()
}

fn empty(draft: &Value) -> bool {
    draft["body"] == "" && replies_to(draft).is_none()
}

fn draft(body: &str, reply: Option<&str>, replaces: i64, ts: i64) -> Value {
    let mut draft = json!({"body": body, "replaces": replaces, "ts": ts});
    if let Some(id) = reply {
        draft["m.relates_to"] = json!({"m.in_reply_to": {"event_id": id}});
    }
    draft
}

/// The name an old draft was sealed under.
fn old_name(room_id: &str) -> String {
    format!("{OLD}\n{room_id}")
}

/// An old build's draft in today's form, or `None` for none and for one that
/// was moved to a new entry. It was written without knowing of any new entry.
fn open_old(key: &BookKey, room_id: &str, content: &Value) -> Result<Option<Value>> {
    let Ok(sealed) = Sealed::deserialize(content) else {
        return Ok(None);
    };
    if sealed.key_id != key.key_id {
        return Ok(None);
    }
    let old: Value = serde_json::from_str(&key.open(&old_name(room_id), &sealed)?)?;
    if old["moved"] == true {
        return Ok(None);
    }
    let (Some(text), Some(ts)) = (old["text"].as_str(), time(&old)) else {
        return Ok(None);
    };
    Ok(Some(draft(text, old["reply"]["eid"].as_str(), 0, ts)))
}

/// What a new build puts in an old entry whose draft it has taken over. An
/// old build reads a cleared draft newer than its copy.
fn moved(ts: i64) -> String {
    json!({"text": "", "reply": null, "ts": ts + 1, "moved": true}).to_string()
}

/// The room's draft, of the entry new builds write and the one of old builds.
/// An old build never saw the new entry, whatever the times say: what it typed
/// is put before that draft, unless that has it already as lines of its own or
/// goes on from it. The result is later than the new entry, so
/// that every device takes it, but `replaces` no more than that did: a device
/// whose own draft neither had read is to keep it.
///
/// What an old build cleared was only its own. A device may still show that, so
/// the draft without it is made later in the same way, once.
///
/// Only the last old entry is known by its time, so a homeserver that keeps
/// several can serve them in turn and each is new again. A draft that still has
/// their text doesn't grow by that, and reading writes nothing. After it was
/// sent or cleared the text can show again. That is accepted: it is the user's
/// own, from old entries only, nothing is sent or removed, and it ends when
/// this is no longer read. Telling them all apart would take a list without
/// end, or one that takes some draft nobody has read for a known one.
fn merged(new: Option<Value>, old: Option<Value>) -> Option<Value> {
    let (new, old) = match (new, old) {
        (Some(new), Some(old)) => (new, old),
        (None, Some(mut old)) => {
            old[TAKEN] = old["ts"].clone();
            return Some(old);
        }
        (new, None) => return new,
    };
    let (was, ts) = (time(&new)?, time(&old)?);
    if new[TAKEN].as_i64() == Some(ts) {
        return Some(new);
    }
    let mut next = new.clone();
    next["ts"] = ts.max(was + 1).into();
    next[TAKEN] = ts.into();
    let (mine, theirs) = (old["body"].as_str()?, new["body"].as_str()?);
    // Whether the new entry's draft is what this one ends with.
    let mut ends = !theirs.is_empty();
    if !empty(&old) {
        next["body"] = if holds(mine, theirs) {
            ends = false;
            mine.into()
        } else if holds(theirs, mine) {
            theirs.into()
        } else {
            format!("{mine}\n{theirs}").into()
        };
        // One brought back must not take the reply from this one.
        if replies_to(&new).is_none() && replies_to(&old).is_some() {
            next["m.relates_to"] = old["m.relates_to"].clone();
        }
    }
    let mut joined = Vec::new();
    if ends {
        joined.extend(new[JOINED].as_array().into_iter().flatten().cloned());
        joined.push(was.into());
    }
    next[JOINED] = joined.into();
    Some(next)
}

/// Whether `whole` goes on from `part`, or has it on lines of its own. The
/// app joins two drafts by the same rule.
fn holds(whole: &str, part: &str) -> bool {
    whole.starts_with(part) || format!("\n{whole}\n").contains(&format!("\n{part}\n"))
}

struct Keys {
    draft: DraftKey,
    old: BookKey,
}

impl Keys {
    /// An entry that can't be opened is lost to every device; the next draft
    /// replaces it.
    fn read(&self, user: &UserId, room_id: &str, new: &Value, old: &Value) -> Option<Value> {
        let now = i64::try_from(crate::now_ms()).unwrap_or(LAST);
        let sane = |draft: &Value| time(draft).is_some_and(|ts| ts <= now.saturating_add(AHEAD));
        let unreadable = |e| {
            tracing::warn!("synced draft of {room_id}: {e}");
            None
        };
        merged(
            self.draft
                .open(user, room_id, new)
                .unwrap_or_else(unreadable)
                .filter(sane),
            open_old(&self.old, room_id, old)
                .unwrap_or_else(unreadable)
                .filter(sane),
        )
    }
}

impl LoomClient {
    async fn draft_keys(&self) -> Result<Keys> {
        let (public, seed) = self
            .self_signing_key()
            .await?
            .ok_or_else(|| anyhow!("Device verification required"))?;
        Ok(Keys {
            draft: DraftKey::derive(&public, &seed)?,
            old: BookKey::derive(&public, &seed)?,
        })
    }

    /// An entry of the room as last received from the server; null for none.
    async fn stored_draft(&self, room_id: &str, kind: &str) -> Result<Value> {
        let Some(raw) = self.room(room_id)?.account_data(kind.into()).await.sdk()? else {
            return Ok(Value::Null);
        };
        let mut event: Value = serde_json::from_str(raw.json().get())?;
        Ok(event["content"].take())
    }

    /// An entry of the room as the server has it now; null for none.
    async fn asked_draft(&self, room_id: &str, kind: &str) -> Result<Value> {
        let room = self.room(room_id)?;
        let request = get_room_account_data::v3::Request::new(
            room.own_user_id().to_owned(),
            room.room_id().to_owned(),
            kind.into(),
        );
        match self.client.send(request).await {
            Ok(response) => Ok(serde_json::from_str(response.account_data.json().get())?),
            Err(e) if e.client_api_error_kind() == Some(&ErrorKind::NotFound) => Ok(Value::Null),
            Err(e) => Err(e).sdk(),
        }
    }

    /// The room's synced draft as last received from the server, or `None`.
    /// Reads the local store only, so it is safe to call on opening a chat.
    pub async fn read_draft(&self, room_id: &str) -> Result<Option<String>> {
        let new = self.stored_draft(room_id, DRAFT).await?;
        let old = self.stored_draft(room_id, OLD).await?;
        if new.is_null() && old.is_null() {
            return Ok(None);
        }
        let room = self.room(room_id)?;
        let keys = self.draft_keys().await?;
        Ok(keys
            .read(room.own_user_id(), room_id, &new, &old)
            .map(|draft| draft.to_string()))
    }

    /// The same, asked of the server: another device may have written one that
    /// no sync has brought here yet. Call it before [`Self::write_draft`],
    /// which replaces whatever is there. Fails where this device must not
    /// replace the draft: a newer build wrote it, or the account has moved on
    /// to another identity.
    pub async fn fetch_draft(&self, room_id: &str) -> Result<Option<String>> {
        let room = self.room(room_id)?;
        let keys = self.draft_keys().await?;
        let (new, old) = futures_util::try_join!(
            self.asked_draft(room_id, DRAFT),
            self.asked_draft(room_id, OLD),
        )?;
        ensure!(!too_new(&new), "Draft of a newer version");
        ensure!(
            !foreign(&keys.draft, &new) || self.identity_is_published().await?,
            "This device's identity was replaced"
        );
        Ok(keys
            .read(room.own_user_id(), room_id, &new, &old)
            .map(|draft| draft.to_string()))
    }

    /// Calls `on_change` with a room whenever a sync brought a new draft for
    /// it, in the sync loop or for a push, and with None when any room's may
    /// be new or readable only now.
    pub async fn subscribe_drafts_until(
        &self,
        stop: SubscriptionStop,
        on_change: impl Fn(Option<String>) -> bool + SendOutsideWasm + SyncOutsideWasm + 'static,
    ) -> Result<()> {
        let mut changes = self.drafts.subscribe();
        self.spawn_subscription(stop, async move {
            loop {
                let room = match changes.recv().await {
                    Ok(room) => room.map(|id| id.to_string()),
                    Err(RecvError::Lagged(_)) => None,
                    Err(RecvError::Closed) => break,
                };
                if !on_change(room) {
                    break;
                }
            }
        });
        Ok(())
    }

    /// Replaces the room's synced draft. Fails on a device that has not been
    /// verified, which leaves the draft on that device only.
    pub async fn write_draft(&self, room_id: &str, data: &str) -> Result<()> {
        let room = self.room(room_id)?;
        let keys = self.draft_keys().await?;
        let draft: Value = serde_json::from_str(data)?;
        ensure!(time(&draft).is_some(), "Invalid draft");
        let sealed = keys.draft.seal(room.own_user_id(), room_id, data)?;
        self.put_draft(room_id, DRAFT, &sealed).await?;
        // The old entry goes only once the new one is there, which says that it
        // has it. Left behind it isn't read again, and the next write clears it.
        if let Err(e) = self
            .clear_old_draft(&keys.old, room_id, draft[TAKEN].as_i64())
            .await
        {
            tracing::warn!("old draft of {room_id} not cleared: {e}");
        }
        Ok(())
    }

    async fn put_draft(&self, room_id: &str, kind: &str, sealed: &impl Serialize) -> Result<()> {
        self.room(room_id)?
            .set_account_data_raw(kind.into(), Raw::new(sealed)?.cast_unchecked())
            .await
            .sdk()?;
        Ok(())
    }

    /// Clears the draft an old build left, if it is the one of `taken`: nobody
    /// has read any other here.
    async fn clear_old_draft(
        &self,
        key: &BookKey,
        room_id: &str,
        taken: Option<i64>,
    ) -> Result<()> {
        if taken.is_none() {
            return Ok(());
        }
        // An old build's next draft arrives by sync, so most rooms need no
        // request for this.
        let live = |content: &Value| {
            open_old(key, room_id, content).map(|old| old.filter(|old| !empty(old)))
        };
        if live(&self.stored_draft(room_id, OLD).await?)?.is_none() {
            return Ok(());
        }
        let Some(old) = live(&self.asked_draft(room_id, OLD).await?)? else {
            return Ok(());
        };
        match time(&old) {
            Some(was) if taken == Some(was) => {
                let cleared = key.seal(&old_name(room_id), &moved(was))?;
                self.put_draft(room_id, OLD, &cleared).await
            }
            _ => Ok(()),
        }
    }

    /// Who wrote a message and what it says, for a draft that has only the ID
    /// of what it replies to. `None` where the message can't be shown.
    pub async fn quoted_message(
        &self,
        room_id: &str,
        event_id: &str,
    ) -> Result<Option<ReplyQuote>> {
        let id = EventId::parse(event_id)?;
        let event = self
            .room(room_id)?
            .load_or_fetch_event(&id, None)
            .await
            .sdk()?;
        let timeline = self.timeline(room_id).await?;
        let Some(quoted) = timeline.make_replied_to(event).await.sdk()? else {
            return Ok(None);
        };
        self.show_ignored().await;
        if self.ignored.borrow().contains(quoted.sender.as_str()) {
            return Ok(None);
        }
        Ok(Some(ReplyQuote {
            event_id: event_id.to_owned(),
            sender: Some(quoted.sender.to_string()),
            sender_name: crate::sender_name(&quoted.sender_profile, &quoted.sender),
            body: Some(
                crate::strip_reply_fallback(&crate::preview_text(&quoted.content)).to_owned(),
            ),
            media: crate::media_info(&quoted.content),
        }))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use base64::{Engine, engine::general_purpose::STANDARD_NO_PAD};

    const ROOM: &str = "!lobby:example.org";

    fn alice() -> &'static UserId {
        matrix_sdk::ruma::user_id!("@alice:example.org")
    }

    fn key(seed: u8, public: &str) -> DraftKey {
        DraftKey::derive(public, &STANDARD_NO_PAD.encode([seed; 32])).unwrap()
    }

    fn sealed(key: &DraftKey, user: &UserId, room: &str, data: &str) -> Value {
        serde_json::to_value(key.seal(user, room, data).unwrap()).unwrap()
    }

    #[test]
    fn another_verified_device_reads_the_draft_and_the_server_cannot() {
        let data = r#"{"body":"Running ten minutes late","replaces":0,"ts":7}"#;
        let content = sealed(&key(1, "pub"), alice(), ROOM, data);
        // With a space, which sealed text has nowhere by chance.
        assert!(!content.to_string().contains("minutes late"));
        // The same identity on a second device derives the same key.
        let read = key(1, "pub").open(alice(), ROOM, &content).unwrap();
        assert_eq!(read.unwrap()["body"], "Running ten minutes late");
    }

    #[test]
    fn a_draft_cannot_be_moved_to_another_room_or_account() {
        let k = key(1, "pub");
        let content = sealed(&k, alice(), "!a:example.org", r#"{"body":"","ts":7}"#);
        assert!(k.open(alice(), "!b:example.org", &content).is_err());
        let bob = matrix_sdk::ruma::user_id!("@bob:example.org");
        assert!(k.open(bob, "!a:example.org", &content).is_err());
        // Nor passed off as sealed under another name of the key.
        let mut renamed = content;
        renamed["key_id"] = "other".into();
        let other = key(1, "other");
        assert!(other.open(alice(), "!a:example.org", &renamed).is_err());
    }

    #[test]
    fn missing_deleted_and_replaced_identity_drafts_read_as_none() {
        let k = key(1, "pub");
        assert_eq!(k.open(alice(), ROOM, &Value::Null).unwrap(), None);
        assert_eq!(k.open(alice(), ROOM, &json!({})).unwrap(), None);
        let old = sealed(&key(2, "old"), alice(), ROOM, r#"{"body":"","ts":7}"#);
        assert_eq!(k.open(alice(), ROOM, &old).unwrap(), None);
        assert!(foreign(&k, &old));
        // Of a build to come.
        let mut later = sealed(&k, alice(), ROOM, r#"{"body":"","ts":7}"#);
        later["algorithm"] = "dev.petalnet.draft.v2".into();
        assert_eq!(k.open(alice(), ROOM, &later).unwrap(), None);
        assert!(too_new(&later) && !too_new(&json!({})) && !too_new(&Value::Null));
    }

    #[test]
    fn an_oversized_draft_is_refused() {
        let k = key(1, "pub");
        assert!(k.seal(alice(), ROOM, &"x".repeat(MAX_BYTES)).is_ok());
        assert!(k.seal(alice(), ROOM, &"x".repeat(MAX_BYTES + 1)).is_err());
    }

    #[test]
    fn the_length_shows_only_in_steps() {
        let k = key(1, "pub");
        let length = |body: &str| {
            let data = draft(body, None, 0, 7).to_string();
            k.seal(alice(), ROOM, &data).unwrap().ciphertext.len()
        };
        assert_eq!(length(""), length("Running ten minutes late"));
        // Counted in bytes, not characters.
        assert_eq!(length(""), length("Ça ira, à bientôt"));
        assert!(length("") < length(&"x".repeat(BLOCK)));
    }

    #[test]
    fn the_key_is_not_the_contact_books() {
        let seed = STANDARD_NO_PAD.encode([1; 32]);
        let book = serde_json::to_value(
            BookKey::derive("pub", &seed)
                .unwrap()
                .seal("name", "Running ten minutes late")
                .unwrap(),
        )
        .unwrap();
        let bytes = |field: &str| {
            STANDARD_NO_PAD
                .decode(book[field].as_str().unwrap())
                .unwrap()
        };
        let nonce: [u8; 24] = bytes("nonce").try_into().unwrap();
        // The same key and nonce would give the same bytes before the tag.
        let mine = key(1, "pub")
            .cipher
            .encrypt(&XNonce::from(nonce), b"Running ten minutes late".as_slice())
            .unwrap();
        assert_ne!(mine[..24], bytes("ciphertext")[..24]);
    }

    /// The one in docs/draft-sync-msc.md, made with PyNaCl and Python's
    /// `cryptography`.
    #[test]
    fn the_documents_test_vector_opens_and_seals_to_the_same() {
        let doc = include_str!("../../docs/draft-sync-msc.md");
        let part = |name: &str| {
            let from = doc.find(&format!("<!-- {name} -->")).unwrap();
            let block = doc[from..].split("```").nth(1).unwrap();
            block.split_once('\n').unwrap().1.trim_end()
        };
        let input: Value = serde_json::from_str(part("vector input")).unwrap();
        let content: Value = serde_json::from_str(part("vector event")).unwrap();
        let text = part("vector plaintext");
        let field = |name: &str| input[name].as_str().unwrap();
        let user = UserId::parse(field("user_id")).unwrap();
        let k = DraftKey::derive(
            field("self_signing_public_key"),
            field("self_signing_private_key"),
        )
        .unwrap();
        let plain: Value = serde_json::from_str(text).unwrap();
        assert_eq!(
            k.open(&user, field("room_id"), &content).unwrap(),
            Some(plain.clone())
        );
        let nonce = STANDARD_NO_PAD.decode(content["nonce"].as_str().unwrap());
        let again = k
            .seal_with(
                nonce.unwrap().try_into().unwrap(),
                &user,
                field("room_id"),
                text,
            )
            .unwrap();
        assert_eq!(serde_json::to_value(again).unwrap(), content);
        assert_eq!(replies_to(&plain), Some("$original:example.org"));
    }

    fn old(key: &BookKey, room: &str, data: &str) -> Value {
        serde_json::to_value(key.seal(&old_name(room), data).unwrap()).unwrap()
    }

    /// As a build before the new entry wrote it, its reply being that build's
    /// cached copy of the message.
    fn typed(text: &str, reply: Option<&str>, ts: i64) -> String {
        let reply = reply.map(|id| json!({"id": "item", "eid": id, "body": "Dinner at 7?"}));
        json!({"text": text, "reply": reply, "ts": ts}).to_string()
    }

    #[test]
    fn an_old_builds_draft_opens_with_its_text_and_reply() {
        let k = BookKey::derive("pub", &STANDARD_NO_PAD.encode([1; 32])).unwrap();
        let content = old(&k, ROOM, &typed("On my way", Some("$dinner"), 7));
        assert_eq!(
            open_old(&k, ROOM, &content).unwrap(),
            Some(draft("On my way", Some("$dinner"), 0, 7))
        );
        // One a new build took over is none.
        assert_eq!(open_old(&k, ROOM, &old(&k, ROOM, &moved(7))).unwrap(), None);
        assert!(open_old(&k, "!other:example.org", &content).is_err());
    }

    fn with(mut draft: Value, taken: i64) -> Value {
        draft[TAKEN] = taken.into();
        draft
    }

    fn joined(mut draft: Value, times: &[i64]) -> Value {
        draft[JOINED] = times.into();
        draft
    }

    #[test]
    fn an_old_draft_is_taken_in_once_whatever_its_time() {
        let new = draft("Bring chairs", Some("$dinner"), 3, 10);
        let both = |ts| draft("On my way\nBring chairs", Some("$dinner"), 3, ts);
        assert_eq!(merged(None, None), None);
        assert_eq!(merged(Some(new.clone()), None), Some(new.clone()));
        // Typed offline before the new entry, and uploaded after it.
        for (typed_at, read_at) in [(7, 11), (10, 11), (20, 20)] {
            let old = draft("On my way", None, 0, typed_at);
            let read = merged(Some(new.clone()), Some(old.clone())).unwrap();
            assert_eq!(read, joined(with(both(read_at), typed_at), &[10]));
            // Once that is written it is known, cleared or not.
            assert_eq!(merged(Some(read.clone()), Some(old)), Some(read));
        }
        let alone = draft("On my way", None, 0, 7);
        assert_eq!(merged(None, Some(alone.clone())), Some(with(alone, 7)));
    }

    /// An old build with a fast clock doesn't hide what the others type.
    #[test]
    fn an_old_draft_is_new_after_one_with_a_later_time() {
        let sent = with(draft("", None, 0, 900), 800);
        let old = draft("On my way", None, 0, 20);
        let read = with(draft("On my way", None, 0, 901), 20);
        assert_eq!(merged(Some(sent), Some(old)), Some(joined(read, &[])));
    }

    /// The device that wrote the draft sent since still holds it, and must not
    /// take it for one the clear hadn't seen.
    #[test]
    fn after_a_clear_an_old_draft_says_what_the_clear_had_read() {
        let sent = draft("", None, 10, 14);
        let old = draft("On my way", Some("$dinner"), 0, 20);
        let read = draft("On my way", Some("$dinner"), 10, 20);
        assert_eq!(
            merged(Some(sent), Some(old)),
            Some(joined(with(read, 20), &[]))
        );
    }

    /// A device that showed what the old build then sent has it with the time
    /// it was typed, and must take the draft without it.
    #[test]
    fn what_an_old_build_clears_is_only_its_own_and_goes_everywhere() {
        let sent = |ts| Some(draft("", None, 0, ts));
        let new = draft("Bring chairs", Some("$dinner"), 3, 10);
        // By a clock that is behind, too.
        for (sent_at, read_at) in [(12, 12), (7, 11)] {
            let later = draft("Bring chairs", Some("$dinner"), 3, read_at);
            let later = joined(with(later, sent_at), &[10]);
            let read = merged(Some(new.clone()), sent(sent_at));
            assert_eq!(read, Some(later.clone()));
            assert_eq!(merged(read, sent(sent_at)), Some(later));
        }
        let cleared = joined(with(draft("", None, 0, 9), 9), &[]);
        assert_eq!(merged(sent(5), sent(9)), Some(cleared));
        let alone = with(draft("", None, 0, 7), 7);
        assert_eq!(merged(None, sent(7)), Some(alone));
    }

    /// The homeserver keeps two old entries and serves them in turn, to devices
    /// that write what they read or don't.
    #[test]
    fn old_entries_served_in_turn_do_not_make_a_draft_grow() {
        let olds = [
            draft("On my way", Some("$other"), 0, 5),
            draft("Running late\nSorry", None, 0, 30),
        ];
        let new = draft("Bring chairs", Some("$dinner"), 3, 10);
        let all = "Running late\nSorry\nOn my way\nBring chairs";
        let mut entry = new.clone();
        for turn in 0..50 {
            let old = &olds[turn % 2];
            let read = merged(Some(new.clone()), Some(old.clone())).unwrap();
            let body = old["body"].as_str().unwrap();
            assert_eq!(read["body"], format!("{body}\nBring chairs"));
            entry = merged(Some(entry), Some(old.clone())).unwrap();
            if turn > 0 {
                assert_eq!(entry["body"], all);
            }
            assert_eq!(replies_to(&entry), Some("$dinner"));
        }
        // One nobody has read, from before them all, is still taken in.
        let late = draft("Hello", None, 0, 1);
        let read = merged(Some(entry), Some(late)).unwrap();
        assert_eq!(read["body"], format!("Hello\n{all}"));
    }

    /// One that already ends with another's still does.
    #[test]
    fn a_draft_joined_twice_names_both() {
        let new = joined(draft("Hello\nBring chairs", None, 3, 10), &[4]);
        let read = |old: &str| merged(Some(new.clone()), Some(draft(old, None, 0, 7))).unwrap();
        assert_eq!(read("On my way")[JOINED], json!([4, 10]));
        assert_eq!(read("Hello")["body"], new["body"]);
        assert_eq!(read("Hello")[JOINED], json!([4, 10]));
        // What went on from it isn't it.
        assert_eq!(read("Hello\nBring chairs, please")[JOINED], json!([]));
    }

    #[test]
    fn a_draft_from_far_in_the_future_is_none() {
        let seed = STANDARD_NO_PAD.encode([1; 32]);
        let keys = Keys {
            draft: DraftKey::derive("pub", &seed).unwrap(),
            old: BookKey::derive("pub", &seed).unwrap(),
        };
        let now = i64::try_from(crate::now_ms()).unwrap();
        let day = 24 * 60 * 60 * 1000;
        for (ts, reads) in [
            (now, true),
            // As a clock that fell back by decades sees today's.
            (now + AHEAD - day, true),
            (now + AHEAD + day, false),
            (LAST, false),
        ] {
            let data = draft("On my way", None, 0, ts).to_string();
            let new = sealed(&keys.draft, alice(), ROOM, &data);
            let read = keys.read(alice(), ROOM, &new, &Value::Null);
            assert_eq!(read.is_some(), reads, "{ts}");
            let left = old(&keys.old, ROOM, &typed("On my way", None, ts));
            let read = keys.read(alice(), ROOM, &Value::Null, &left);
            assert_eq!(read.is_some(), reads, "{ts}");
        }
    }

    /// The app's own tests go by the same file.
    #[test]
    fn both_formats_read_as_the_app_expects() {
        let cases: Vec<Value> =
            serde_json::from_str(include_str!("../testdata/draft_both_formats.json")).unwrap();
        let seed = STANDARD_NO_PAD.encode([1; 32]);
        let keys = Keys {
            draft: DraftKey::derive("pub", &seed).unwrap(),
            old: BookKey::derive("pub", &seed).unwrap(),
        };
        assert!(!cases.is_empty());
        for case in cases {
            let new = match &case["new"] {
                Value::Null => Value::Null,
                new => sealed(&keys.draft, alice(), ROOM, &new.to_string()),
            };
            let left = old(&keys.old, ROOM, &case["old"].to_string());
            assert_eq!(
                keys.read(alice(), ROOM, &new, &left),
                Some(case["read"].clone()),
                "{}",
                case["what"]
            );
        }
    }

    #[cfg(not(target_family = "wasm"))]
    mod syncing {
        use super::*;
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use serde_json::{Value, json};
        use tokio::sync::mpsc::UnboundedReceiver;

        async fn sync(server: &MatrixMockServer, loom: &LoomClient, body: Value) {
            let _sync = server
                .mock_sync()
                .respond_with_code_and_json(200, body)
                .mount_as_scoped()
                .await;
            loom.catch_up().await.unwrap();
        }

        async fn listening(loom: &LoomClient) -> UnboundedReceiver<Option<String>> {
            let (tx, rx) = tokio::sync::mpsc::unbounded_channel();
            loom.subscribe_drafts_until(Default::default(), move |room| tx.send(room).is_ok())
                .await
                .unwrap();
            rx
        }

        async fn told(rx: &mut UnboundedReceiver<Option<String>>) -> Option<String> {
            let wait = std::time::Duration::from_secs(5);
            tokio::time::timeout(wait, rx.recv())
                .await
                .expect("told of a draft")
                .unwrap()
        }

        #[tokio::test]
        async fn the_message_a_draft_replies_to_is_looked_up_by_its_id() {
            use matrix_sdk::{
                deserialized_responses::TimelineEvent,
                ruma::{room_id, user_id},
            };
            let server = crate::tests::own_server().await;
            let client = server.client_builder().build().await;
            let room = room_id!("!lobby:loom.test");
            server.sync_joined_room(&client, room).await;
            let loom = LoomClient::new(client, std::env::temp_dir());
            let theo = user_id!("@theo:loom.test");
            let raw = Raw::new(&json!({
                "type": "m.room.message", "event_id": "$dinner", "room_id": room,
                "sender": theo, "origin_server_ts": 7,
                "content": {"msgtype": "m.text", "body": "Dinner at 7?"},
            }));
            let event = TimelineEvent::from_plaintext(raw.unwrap().cast_unchecked());
            server.mock_room_event().ok(event).mount().await;
            let quoted = loom.quoted_message(room.as_str(), "$dinner").await;
            let quoted = quoted.unwrap().unwrap();
            assert_eq!(quoted.event_id, "$dinner");
            assert_eq!(quoted.sender.as_deref(), Some(theo.as_str()));
            assert_eq!(quoted.body.as_deref(), Some("Dinner at 7?"));
            assert!(loom.quoted_message(room.as_str(), "dinner").await.is_err());
            // Nothing somebody ignored wrote is shown.
            LoomClient::replace_ignored(
                &loom.ignored,
                &json!({"ignored_users": {theo.as_str(): {}}}),
            );
            let quoted = loom.quoted_message(room.as_str(), "$dinner").await;
            assert_eq!(quoted.unwrap(), None);
            loom.stop().await;
        }

        /// A push's short sync is the only one to see its response (#453).
        #[tokio::test]
        async fn a_sync_names_the_rooms_whose_draft_changed_and_no_others() {
            let server = crate::tests::own_server().await;
            let client = server.client_builder().build().await;
            let loom = LoomClient::new(client, std::env::temp_dir());
            let mut rx = listening(&loom).await;
            let data = |kind: &str| {
                json!({"account_data": {"events": [
                    {"type": kind, "content": {"event_id": "$a"}},
                ]}})
            };
            sync(
                &server,
                &loom,
                json!({"next_batch": "one", "rooms": {"join": {
                    "!read:loom.test": data("m.fully_read"),
                    "!drafted:loom.test": data(DRAFT),
                }}}),
            )
            .await;
            assert_eq!(told(&mut rx).await.as_deref(), Some("!drafted:loom.test"));
            sync(
                &server,
                &loom,
                json!({"next_batch": "two", "rooms": {"join": {
                    "!drafted:loom.test": data("m.fully_read"),
                }}}),
            )
            .await;
            assert!(rx.try_recv().is_err(), "no draft in that one");
            // One of an old build counts too.
            sync(
                &server,
                &loom,
                json!({"next_batch": "three", "rooms": {"join": {
                    "!old:loom.test": data(OLD),
                }}}),
            )
            .await;
            assert_eq!(told(&mut rx).await.as_deref(), Some("!old:loom.test"));
            loom.stop().await;
        }

        #[tokio::test]
        async fn a_verified_device_looks_at_every_draft_again() {
            let server = crate::tests::own_server().await;
            let client = server.client_builder().build().await;
            let loom = LoomClient::new(client, std::env::temp_dir());
            let mut rx = listening(&loom).await;
            loom.notify_contacts_changed();
            assert_eq!(told(&mut rx).await, None);
            loom.stop().await;
        }
    }

    #[cfg(not(target_family = "wasm"))]
    mod accounts {
        use super::*;
        use crate::contacts::tests::integration::{
            TempDir, make_device, verify_with_cross_signing,
        };
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use std::{
            collections::HashMap,
            sync::{Arc, Mutex},
        };
        use wiremock::{
            Mock, Request, ResponseTemplate,
            matchers::{method, path_regex},
        };

        const HERE: &str = "!lobby:loom.test";
        const PATH: &str = r"/user/[^/]+/rooms/[^/]+/account_data/";

        type Entries = Arc<Mutex<HashMap<String, Value>>>;

        fn kind(req: &Request) -> String {
            req.url.path().rsplit_once('/').unwrap().1.to_owned()
        }

        /// A homeserver keeping one room's account data by its type.
        async fn homeserver() -> (MatrixMockServer, Entries) {
            let server = crate::tests::own_server().await;
            server.mock_versions().ok().mount().await;
            let entries = Entries::default();
            let kept = entries.clone();
            Mock::given(method("GET"))
                .and(path_regex(PATH))
                .respond_with(
                    move |req: &Request| match kept.lock().unwrap().get(&kind(req)) {
                        Some(content) => ResponseTemplate::new(200).set_body_json(content),
                        None => ResponseTemplate::new(404)
                            .set_body_json(json!({"errcode": "M_NOT_FOUND", "error": "None"})),
                    },
                )
                .mount(server.server())
                .await;
            let kept = entries.clone();
            Mock::given(method("PUT"))
                .and(path_regex(PATH))
                .respond_with(move |req: &Request| {
                    let content = serde_json::from_slice(&req.body).unwrap();
                    kept.lock().unwrap().insert(kind(req), content);
                    ResponseTemplate::new(200).set_body_json(json!({}))
                })
                .mount(server.server())
                .await;
            (server, entries)
        }

        async fn device(server: &MatrixMockServer, tmp: &TempDir, name: &str) -> LoomClient {
            let (loom, _) = make_device(server, tmp.path(), name).await;
            synced(server, &loom, &Entries::default()).await;
            loom
        }

        /// A sync brings what the homeserver has.
        async fn synced(server: &MatrixMockServer, loom: &LoomClient, entries: &Entries) {
            let events: Vec<Value> = entries
                .lock()
                .unwrap()
                .iter()
                .map(|(kind, content)| json!({"type": kind, "content": content}))
                .collect();
            // The SDK takes each only once.
            let batch = matrix_sdk::ruma::TransactionId::new();
            let _sync = server
                .mock_sync()
                .expect_any_access_token()
                .respond_with_code_and_json(
                    200,
                    json!({"next_batch": batch, "rooms": {"join": {
                        HERE: {"account_data": {"events": events}},
                    }}}),
                )
                .mount_as_scoped()
                .await;
            loom.client().sync_once(Default::default()).await.unwrap();
        }

        fn body(read: Option<String>) -> Option<String> {
            let draft: Value = serde_json::from_str(&read?).unwrap();
            Some(draft["body"].as_str().unwrap().to_owned())
        }

        /// Verified by emoji, a device gets the identity's keys from another
        /// device and never sees the recovery key.
        #[tokio::test]
        async fn a_device_verified_without_the_recovery_key_reads_and_writes() {
            let (server, entries) = homeserver().await;
            let tmp = TempDir::new();
            let phone = device(&server, &tmp, "PHONE").await;
            let tablet = device(&server, &tmp, "TABLET").await;
            let data = draft("On my way", None, 0, 7).to_string();
            assert!(phone.write_draft(HERE, &data).await.is_err());
            assert!(entries.lock().unwrap().is_empty());

            let identity = verify_with_cross_signing(phone.client(), None).await;
            verify_with_cross_signing(tablet.client(), Some(&identity)).await;
            assert_eq!(phone.fetch_draft(HERE).await.unwrap(), None);
            phone.write_draft(HERE, &data).await.unwrap();
            assert_eq!(
                body(tablet.fetch_draft(HERE).await.unwrap()).as_deref(),
                Some("On my way")
            );
            tablet
                .write_draft(HERE, &draft("Nearly there", None, 7, 9).to_string())
                .await
                .unwrap();
            synced(&server, &phone, &entries).await;
            assert_eq!(
                body(phone.read_draft(HERE).await.unwrap()).as_deref(),
                Some("Nearly there")
            );
            // The only entry is the new one.
            assert_eq!(entries.lock().unwrap().keys().collect::<Vec<_>>(), [DRAFT]);
        }

        #[tokio::test]
        async fn an_old_draft_moves_with_the_next_write_and_cannot_come_back() {
            let (server, entries) = homeserver().await;
            let tmp = TempDir::new();
            let phone = device(&server, &tmp, "PHONE").await;
            verify_with_cross_signing(phone.client(), None).await;
            let book = phone.draft_keys().await.unwrap().old;
            let leave = |text: &str, ts| {
                entries.lock().unwrap().insert(
                    OLD.into(),
                    old(&book, HERE, &typed(text, Some("$dinner"), ts)),
                )
            };
            leave("On my way", 7);
            synced(&server, &phone, &entries).await;
            let read = phone.read_draft(HERE).await.unwrap().unwrap();
            let read: Value = serde_json::from_str(&read).unwrap();
            assert_eq!(read, with(draft("On my way", Some("$dinner"), 0, 7), 7));
            // Reading writes nothing.
            assert!(!entries.lock().unwrap().contains_key(DRAFT));

            phone
                .write_draft(
                    HERE,
                    &with(draft("On my way!", Some("$dinner"), 7, 9), 7).to_string(),
                )
                .await
                .unwrap();
            // What the old build finds: a cleared draft, newer than its copy.
            let sealed = Sealed::deserialize(&entries.lock().unwrap()[OLD]).unwrap();
            let left: Value =
                serde_json::from_str(&book.open(&old_name(HERE), &sealed).unwrap()).unwrap();
            assert_eq!(
                left,
                json!({"text": "", "reply": null, "ts": 8, "moved": true})
            );
            assert_eq!(
                body(phone.fetch_draft(HERE).await.unwrap()).as_deref(),
                Some("On my way!")
            );

            // Sent; were the old entry back as it was, it stays sent.
            phone
                .write_draft(HERE, &with(draft("", None, 9, 11), 7).to_string())
                .await
                .unwrap();
            assert_eq!(
                body(phone.fetch_draft(HERE).await.unwrap()).as_deref(),
                Some("")
            );
            leave("On my way", 7);
            assert_eq!(
                body(phone.fetch_draft(HERE).await.unwrap()).as_deref(),
                Some("")
            );

            // One typed offline before all that and uploaded only now stays,
            // also when a write that hasn't read it comes first.
            leave("Running late", 3);
            synced(&server, &phone, &entries).await;
            phone
                .write_draft(HERE, &with(draft("Hello", None, 11, 15), 7).to_string())
                .await
                .unwrap();
            let read = phone.fetch_draft(HERE).await.unwrap().unwrap();
            let read: Value = serde_json::from_str(&read).unwrap();
            assert_eq!(read["body"], "Running late\nHello");
            assert_eq!(read[TAKEN], 3);
            // Once it has been read, the old entry goes.
            phone
                .write_draft(HERE, &with(draft("", None, 16, 18), 3).to_string())
                .await
                .unwrap();
            let book = phone.draft_keys().await.unwrap().old;
            let left = entries.lock().unwrap()[OLD].clone();
            assert_eq!(open_old(&book, HERE, &left).unwrap(), None);
        }

        #[tokio::test]
        async fn a_draft_of_a_newer_algorithm_is_not_written_over() {
            let (server, entries) = homeserver().await;
            let tmp = TempDir::new();
            let phone = device(&server, &tmp, "PHONE").await;
            verify_with_cross_signing(phone.client(), None).await;
            phone
                .write_draft(HERE, &draft("On my way", None, 0, 7).to_string())
                .await
                .unwrap();
            entries.lock().unwrap().get_mut(DRAFT).unwrap()["algorithm"] =
                "dev.petalnet.draft.v2".into();
            // The app asks before each write, and doesn't write if this fails.
            assert!(phone.fetch_draft(HERE).await.is_err());
        }

        /// A later draft gets through, a clear too.
        #[tokio::test]
        async fn a_draft_of_the_last_moment_does_not_block_the_room() {
            let (server, _) = homeserver().await;
            let tmp = TempDir::new();
            let phone = device(&server, &tmp, "PHONE").await;
            verify_with_cross_signing(phone.client(), None).await;
            phone
                .write_draft(HERE, &draft("On my way", None, 0, LAST).to_string())
                .await
                .unwrap();
            assert_eq!(phone.fetch_draft(HERE).await.unwrap(), None);
            phone
                .write_draft(HERE, &draft("", None, 0, 7).to_string())
                .await
                .unwrap();
            let read = phone.fetch_draft(HERE).await.unwrap();
            assert_eq!(body(read).as_deref(), Some(""));
        }

        #[tokio::test]
        async fn a_replaced_identity_cannot_write_over_the_new_ones_draft() {
            let (server, _) = homeserver().await;
            let tmp = TempDir::new();
            let phone = device(&server, &tmp, "PHONE").await;
            verify_with_cross_signing(phone.client(), None).await;
            phone
                .write_draft(HERE, &draft("Before", None, 0, 7).to_string())
                .await
                .unwrap();

            let laptop = device(&server, &tmp, "LAPTOP").await;
            let reset = verify_with_cross_signing(laptop.client(), None).await;
            let user = "@petra:loom.test";
            Mock::given(method("POST"))
                .and(path_regex(r"/keys/query$"))
                .respond_with(ResponseTemplate::new(200).set_body_json(json!({
                    "device_keys": {},
                    "master_keys": {user: reset.master_pub},
                    "self_signing_keys": {user: reset.ssk_pub},
                    "user_signing_keys": {user: reset.usk_pub},
                })))
                .with_priority(1)
                .mount(server.server())
                .await;
            // Nobody can read the one from before, so the new identity's
            // replaces it, and the old identity's device keeps its own.
            assert_eq!(laptop.fetch_draft(HERE).await.unwrap(), None);
            // What signing out asks: until the new one writes, the old one
            // still opens its own entry.
            assert!(phone.fetch_draft(HERE).await.unwrap().is_some());
            assert!(!phone.identity_is_published().await.unwrap());
            assert!(laptop.identity_is_published().await.unwrap());
            laptop
                .write_draft(HERE, &draft("After", None, 0, 9).to_string())
                .await
                .unwrap();
            assert!(phone.fetch_draft(HERE).await.is_err());
        }
    }
}
