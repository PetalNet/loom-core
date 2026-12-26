//! Loom core: a thin, UI-agnostic layer over matrix-rust-sdk.
//!
//! Everything the UI needs is exposed as plain data (`RoomSummary`,
//! `TimelineEntry`) plus callbacks that receive full snapshots. The FFI crate
//! (`core/rust`) turns the callbacks into Dart streams.

// Rust 1.97 needs more than 128 queries to lay out the SDK timeline futures.
#![recursion_limit = "256"]

pub mod account;
pub mod actions;
pub mod beeper;
pub mod bridge_bots;
pub mod bridged;
pub mod calls;
mod contacts;
pub mod current;
mod drafts;
pub mod edits;
pub mod faults;
pub mod joining;
pub mod key_upload;
pub mod log_text;
mod members;
pub mod moderation;
mod outbox;
mod photo;
pub mod pins;
pub mod polls;
pub mod presence;
pub mod room_details;
pub mod rooms;
pub mod search;
pub mod signin;
pub mod stale_keys;
pub mod state;
mod threads;
pub mod upgrade;
mod windows;

pub use actions::{MediaThumbnail, ReadMark};
pub use bridged::{BridgeStatus, Tapback};
use bridged::{Bridged, delivery};
use calls::Calls;
use pins::{clean_name, shown_id, shown_localpart};
use polls::Polls;
pub use threads::{ChatView, ThreadReply, ThreadSummary};

use std::{
    collections::HashMap,
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
};

use anyhow::{Context, Result, anyhow};
use eyeball_im::Vector;
use futures_util::StreamExt;
use matrix_sdk::{
    Client, SessionMeta, SessionTokens,
    authentication::matrix::MatrixSession,
    config::SyncSettings,
    encryption::{BackupDownloadStrategy, EncryptionSettings},
    ruma::events::{StateEventType, room::message::MessageType},
    ruma::presence::PresenceState,
    ruma::{
        OwnedRoomId,
        events::room::message::{
            Relation, RoomMessageEventContent, RoomMessageEventContentWithoutRelation,
        },
    },
};
use matrix_sdk_common::{SendOutsideWasm, SyncOutsideWasm, executor::JoinHandle, sleep::sleep};
use matrix_sdk_ui::timeline::{
    LatestEventValue, MsgLikeKind, Profile, RoomExt, Timeline, TimelineDetails, TimelineItem,
    TimelineItemContent,
};
use serde::{Deserialize, Serialize};
use tracing::{info, warn};
use web_time::Instant;

/// matrix-sdk's errors are not `Send` on wasm, so anyhow can't hold them there;
/// the web build keeps their message instead.
pub(crate) trait SdkResult<T> {
    fn sdk(self) -> Result<T>;
}

#[cfg(not(target_family = "wasm"))]
impl<T, E: Into<anyhow::Error>> SdkResult<T> for std::result::Result<T, E> {
    fn sdk(self) -> Result<T> {
        self.map_err(Into::into)
    }
}

#[cfg(target_family = "wasm")]
impl<T, E: std::fmt::Display> SdkResult<T> for std::result::Result<T, E> {
    fn sdk(self) -> Result<T> {
        self.map_err(|e| anyhow!("{e:#}"))
    }
}

/// A plain HTTP client for non-Matrix requests (native: trusts `root_certs`).
pub(crate) fn http() -> Result<reqwest::Client> {
    #[cfg(not(target_family = "wasm"))]
    {
        static CLIENT: std::sync::OnceLock<Result<reqwest::Client, reqwest::Error>> =
            std::sync::OnceLock::new();
        CLIENT
            .get_or_init(|| http_builder().build())
            .as_ref()
            .cloned()
            .map_err(|e| anyhow!("HTTP client: {e}"))
    }
    #[cfg(target_family = "wasm")]
    Ok(reqwest::Client::builder().build()?)
}

/// What every HTTP client here has in common: [`root_certs`] alone, and no
/// redirect to a plain http or private address ([`signin::may_lead_to`]). A redirected
/// request carries its body along, which may hold a sign-in's code, its PKCE
/// verifier or a refresh token.
#[cfg(not(target_family = "wasm"))]
fn http_builder() -> reqwest::ClientBuilder {
    use reqwest::redirect::Policy;
    reqwest::Client::builder()
        .tls_certs_only(root_certs())
        .tls_version_min(reqwest::tls::Version::TLS_1_2)
        .redirect(Policy::custom(|hop| {
            let from = hop.previous().last();
            if from.is_some_and(|from| !signin::may_lead_to(from, hop.url())) {
                hop.error("a redirect to a plain http or private address")
            } else if hop.previous().len() > 10 {
                hop.error("too many redirects")
            } else {
                hop.follow()
            }
        }))
}

/// The client the SDK makes its requests with: its own settings, on top of
/// [`http_builder`]'s. The browser's fetch has its own rules on the web.
#[cfg(not(target_family = "wasm"))]
pub(crate) fn sdk_http() -> Result<reqwest::Client> {
    http_builder()
        .user_agent("matrix-rust-sdk")
        .timeout(std::time::Duration::from_secs(30))
        .build()
        .map_err(|e| anyhow!("HTTP client: {e}"))
}

/// Mozilla's roots, bundled. reqwest 0.13's default rustls verifier is
/// rustls-platform-verifier, which on Android needs a JNI init with a Context;
/// trusting only these roots skips that (Phase 1: do the JNI init instead).
#[cfg(not(target_family = "wasm"))]
pub(crate) fn root_certs() -> Vec<reqwest::Certificate> {
    webpki_root_certs::TLS_SERVER_ROOT_CERTS
        .iter()
        .filter_map(|c| reqwest::Certificate::from_der(c.as_ref()).ok())
        .collect()
}

/// matrix-sdk needs tokio; FFI callers are not on a tokio runtime, so all
/// async work is spawned here. The web build has no runtime: work runs on the
/// browser's event loop through `wasm_bindgen_futures`.
#[cfg(not(target_family = "wasm"))]
pub fn runtime() -> &'static tokio::runtime::Runtime {
    static RT: std::sync::OnceLock<tokio::runtime::Runtime> = std::sync::OnceLock::new();
    RT.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .worker_threads(4)
            .enable_all()
            .build()
            .expect("tokio runtime")
    })
}

#[derive(Clone, Debug, Serialize, Deserialize)]
struct StoredSession {
    homeserver: String,
    user_id: String,
    device_id: String,
    access_token: String,
    /// Only an OAuth sign-in has these two: its access token is short-lived
    /// and is renewed with the refresh token, as the registered client.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    refresh_token: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    client_id: Option<String>,
    /// SQLite directory name (native) or IndexedDB name (web).
    #[serde(default = "default_store")]
    store: String,
}

/// Beeper's Archive, as room account data (see `set_archived`).
pub(crate) const INBOX_DONE: &str = "com.beeper.inbox.done";

fn default_store() -> String {
    "store".to_owned()
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct RoomSummary {
    pub id: String,
    pub name: String,
    /// The user ID of whoever sent `last_message`.
    pub last_sender: Option<String>,
    pub last_message: Option<String>,
    pub last_ts: Option<u64>,
    /// The core is done looking for `last_message`: the room has one, or
    /// [`LoomClient::fill_preview`] has fetched (or given up on) its newest
    /// events. False while a room without one is still being filled, so the
    /// inbox can tell "loading" from "no messages yet" (#330).
    pub preview_settled: bool,
    /// Someone other than this account (and not a bridge bot) has a read
    /// receipt on `last_message`, which is this account's own.
    pub last_read: bool,
    pub order: Option<u64>,
    pub unread: u64,
    pub encrypted: bool,
    /// The bridge's protocol ID from `m.bridge` (gvoice, instagramgo,
    /// googlechat, whatsapp, ...), or "matrix" for an unbridged room.
    pub network: String,
    /// The bridge's own name for its network (`m.bridge`
    /// `protocol.displayname`), for networks Loom doesn't know.
    pub bridge_name: Option<String>,
    /// The bridge's own icon (`protocol.avatar_url`), as the `MediaSource`
    /// JSON `media_bytes` takes.
    pub bridge_icon: Option<String>,
    /// The login the room came through, as JSON: this account's name for the
    /// bridge and the login's ID there (`["sh-gmessages","1"]`), when both
    /// are certain. In a chat with a bridge's own bot, which is with no
    /// login, the bridge's name alone (`["sh-gmessages"]`), when
    /// `bridge_host` is set.
    pub bridge_account: Option<String>,
    /// The network of the login in `bridge_account`, as its own bridge gives
    /// it. `network` can be another member's claim in a room that does not
    /// say who runs its bridge.
    pub login_network: Option<String>,
    /// Who runs the bridge, when the room says: "beeper" (Beeper's cloud),
    /// "self" (a self-hosted bridge on a Beeper account) or "local" (an
    /// on-device bridge). Two bridges to one network differ only here (#43).
    pub bridge_host: Option<String>,
    /// The bridged person's handles (`tel:+1555…`, `mailto:…`) from the DM
    /// ghost's `com.beeper.bridge.identifiers`; empty for groups and Matrix.
    pub dm_identifiers: Vec<String>,
    /// The other person's user ID in a DM (a bridge's ghost, or the Matrix
    /// account), when there is exactly one.
    pub dm_user: Option<String>,
    /// The other person in a Matrix direct chat, on evidence nobody else can
    /// arrange: this account has joined the room, its own `m.direct` lists
    /// the room under this ID, and this is the only other member, joined or
    /// invited, as the membership event's state key names them. None for
    /// anything less, and while the server has not said how many are in the
    /// room. What says who someone is (the app badge, #434) reads this, not
    /// `dm_user`, which is whoever `m.direct` or a bridge names.
    pub direct_member: Option<String>,
    /// The one other member of a joined chat that is no bridge's portal, by
    /// their membership event's state key: whose bot chat it would be
    /// (#437). None when anyone else is there or invited. It says nothing
    /// of who they are, and before anything is sent on the strength of it
    /// the server is asked again ([`LoomClient::send_bot_command`]).
    pub lone_member: Option<String>,
    /// How many people have joined: bridge bots and this account count too.
    /// None while that is not known, such as before the first sync of a room
    /// just joined, which is not a small room.
    pub member_count: Option<u32>,
    pub is_direct: bool,
    /// The user flagged the room unread (`m.marked_unread`).
    pub marked_unread: bool,
    /// An invite this account has not answered. Everything such a room says
    /// about itself is the inviter's word, so its row carries no media and
    /// no bridge, people or folder of its own (#242). Also set while this
    /// account only `asked` to join, for the same reason.
    pub invite: bool,
    /// This account asked to join and has no answer yet (#242).
    pub asked: bool,
    /// Who sent the invite, as a full Matrix ID. None for any other room, and
    /// for an invite that does not say, which can only be declined.
    pub inviter: Option<String>,
    /// A space (`m.room.create` type `m.space`), such as Beeper's
    /// per-account bridge spaces; not a chat.
    pub is_space: bool,
    /// Listed in Channels, not Chats, unless the user has chosen otherwise
    /// for it: a Discord guild's or Slack workspace's channel, a Matrix room
    /// in a named space, or a Telegram broadcast channel (#42). Anything not
    /// certainly one of these is a chat.
    pub is_channel: bool,
    /// The Discord server or Slack workspace a channel belongs to, or the
    /// Matrix space a Matrix room sits in (#436, #248). On any other network,
    /// the community a group sits in: that alone makes it no channel, and
    /// says where it is listed once it is sent to Channels by hand.
    pub server: Option<String>,
    /// A bridge bot's management chat (Beeper's "Instagram bridge bot").
    pub is_bridge_bot: bool,
    /// Tagged `m.favourite`: Loom shows these as pinned.
    pub favourite: bool,
    /// The `order` of the `m.favourite` tag: Beeper's pin order, lowest
    /// first (spec: rooms sort by it ascending; unordered pins go last).
    pub pin_order: Option<f64>,
    /// Tagged `m.lowpriority`: Loom's Low folder.
    pub low_priority: bool,
    /// The user muted this room's notifications (a push rule).
    pub muted: bool,
    /// The room's avatar, or for a DM without one its partner's, as the
    /// `MediaSource` JSON `media_bytes` takes.
    pub avatar: Option<String>,
    /// A group without its own avatar: up to two of its people, most
    /// recently active first, for a stacked-faces avatar (Eli 12-05, as in
    /// Beeper). Never this account, bridge bots or the bridge's own users.
    pub faces: Vec<Typer>,
    /// A Beeper on-device bridge's room, to [`Self::network`]: the messages
    /// live on another device and the server serves no timeline (#146).
    pub local_bridge: bool,
    /// Archived in Beeper (`com.beeper.inbox.done`) with no activity since,
    /// or everyone else left and nothing happened for [`ALONE_ARCHIVE`].
    pub archived: bool,
    /// The network takes reactions: no `com.beeper.room_features` (plain
    /// Matrix), or one whose `reaction` level is partial or full (#35).
    pub reactions: bool,
    /// The network carries text formatting, replies, edits, removal for
    /// everyone and location messages (#402); see [`RoomFeatures`].
    pub formatting: bool,
    pub replies: bool,
    pub edits: bool,
    pub deletes: bool,
    pub locations: bool,
    /// A message can have a thread under it (#236).
    pub threads: bool,
    /// Polls can be started (#237), ended before their time, and keep their
    /// results until they end.
    pub polls: bool,
    pub poll_ends: bool,
    pub hidden_polls: bool,
    /// The most answers one may have, the most characters in each, and
    /// whether two may read the same.
    pub poll_max_answers: u32,
    pub poll_answer_length: u32,
    pub poll_repeats: bool,
}

/// What a room's network can carry (#402). Bridges state it in
/// `com.beeper.room_features` (mautrix `RoomFeatures`), where a level of
/// partial (1) or full (2) is support and anything lower or omitted is not.
/// A room without that state is plain Matrix and carries everything.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct RoomFeatures {
    pub reactions: bool,
    /// Any text formatting at all; without it Markdown goes out as typed.
    pub formatting: bool,
    pub replies: bool,
    pub edits: bool,
    /// Removal for everyone in the chat.
    pub deletes: bool,
    pub locations: bool,
    pub threads: bool,
    pub polls: bool,
    /// Ending a poll, and one that keeps its results until then.
    pub poll_ends: bool,
    pub hidden_polls: bool,
    /// The most answers a poll may have, the most characters (code points)
    /// in each, and whether two may read the same. Never more than a poll
    /// on plain Matrix has.
    pub poll_max_answers: u32,
    pub poll_answer_length: u32,
    pub poll_repeats: bool,
}

impl RoomFeatures {
    const MATRIX: Self = Self {
        reactions: true,
        formatting: true,
        replies: true,
        edits: true,
        deletes: true,
        locations: true,
        threads: true,
        polls: true,
        poll_ends: true,
        hidden_polls: true,
        poll_max_answers: POLL_ANSWERS as u32,
        poll_answer_length: POLL_ANSWER as u32,
        poll_repeats: true,
    };

    /// From the content of each `com.beeper.room_features` state event.
    fn of<'a>(contents: impl IntoIterator<Item = &'a serde_json::Value>) -> Self {
        let Some(c) = contents
            .into_iter()
            .find(|c| c.as_object().is_some_and(|c| !c.is_empty()))
        else {
            return Self::MATRIX;
        };
        let has = |v: &serde_json::Value| v.as_i64().unwrap_or(0) >= 1;
        // Zero or omitted is no limit of the network's own.
        let most = |v: &serde_json::Value, matrix: u32| match v.as_u64() {
            None | Some(0) => matrix,
            Some(n) => n.min(matrix.into()) as u32,
        };
        Self {
            reactions: has(&c["reaction"]),
            formatting: c["formatting"]
                .as_object()
                .is_some_and(|f| f.values().any(has)),
            replies: has(&c["reply"]),
            edits: has(&c["edit"]),
            deletes: has(&c["delete"]),
            locations: has(&c["location_message"]),
            threads: has(&c["thread"]),
            polls: has(&c["poll"]),
            poll_ends: has(&c["poll_end"]),
            hidden_polls: has(&c["poll_hidden_votes"]),
            poll_max_answers: most(&c["poll_max_options"], Self::MATRIX.poll_max_answers),
            poll_answer_length: most(
                &c["poll_option_max_length"],
                Self::MATRIX.poll_answer_length,
            ),
            poll_repeats: has(&c["poll_duplicate_options"]),
        }
    }
}

/// An image, video, audio clip or file. `source` is the SDK's `MediaSource`
/// as JSON (plain mxc or encrypted file); pass it back to `media_bytes`.
#[derive(Clone, Debug, PartialEq)]
pub struct MediaInfo {
    pub source: String,
    pub thumbnail: Option<String>,
    pub filename: String,
    pub mimetype: Option<String>,
    pub width: Option<u32>,
    pub height: Option<u32>,
    pub size: Option<u64>,
    pub caption: Option<String>,
    /// A video's or audio clip's length, from its `info.duration`.
    pub duration_ms: Option<u64>,
    /// A voice note's loudness over time, if its event has it: one hex digit
    /// per bar, the loudest `f`. A string, so equal media compare equal in Dart.
    pub waveform: Option<String>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct ReadReceipt {
    pub user_id: String,
    pub ts: Option<u64>,
}

/// The event a message replies to, as far as the timeline knows it.
#[derive(Clone, Debug, PartialEq)]
pub struct ReplyQuote {
    pub event_id: String,
    pub sender: Option<String>,
    pub sender_name: Option<String>,
    /// None while the SDK is still fetching it.
    pub body: Option<String>,
    /// The original's photo, video or file, for a thumbnail in the quote.
    pub media: Option<MediaInfo>,
}

/// One answer of a poll and who chose it.
#[derive(Clone, Debug, PartialEq)]
pub struct PollAnswer {
    /// What a vote names it by.
    pub id: String,
    pub text: String,
    /// Who chose it, counted once each from their latest valid vote. Empty
    /// while the poll keeps its results until it ends.
    pub voters: Vec<String>,
    /// This account chose it.
    pub mine: bool,
}

/// An MSC3381 poll as the timeline has it now (#237).
#[derive(Clone, Debug, PartialEq)]
pub struct Poll {
    pub question: String,
    pub answers: Vec<PollAnswer>,
    /// How many answers one person may choose.
    pub max_selections: u32,
    /// Whether results are out: always once it ended, and before that
    /// unless the poll keeps them until then (`undisclosed`).
    pub revealed: bool,
    pub ended: bool,
}

#[derive(Clone, Debug, PartialEq)]
pub struct TimelineEntry {
    pub id: String,
    pub sender: String,
    pub sender_name: Option<String>,
    /// The sender's avatar as `MediaSource` JSON for `media_bytes`.
    pub sender_avatar: Option<String>,
    pub body: String,
    /// The server's time, or for one not sent yet, when it was written.
    pub ts: u64,
    /// When it was written, if it waited for a connection before it was sent
    /// (#461). Always before `ts`.
    pub written: Option<u64>,
    pub is_own: bool,
    /// "text", "notice", "emote", "image", "video", "audio", "file",
    /// "sticker", "poll" (its `body` is the question and `poll` the rest),
    /// "utd" (unable to decrypt), "redacted", "other", a room
    /// change, whose `body` is its whole line: "state_join", "state_leave",
    /// "state_profile", "state_room" or "state_lock" ("state" with an empty
    /// body is one with nothing to say, which gets no line; #241),
    /// or a call, whose `body` is its whole line: "call_voice", "call_video"
    /// or "call" (the events do not say which).
    pub kind: String,
    /// None for remote events; "sending", "failed" or "sent" for local echoes.
    /// "failed" is final until `Retry` (same transaction ID) or `Cancel`.
    pub send_state: Option<String>,
    pub event_id: Option<String>,
    pub reply_to: Option<String>,
    pub edited: bool,
    /// Someone else's message that calls on this account (#239): it names
    /// the account in `m.mentions`, or the account's push rules highlight
    /// it. The rules are what decide a whole-room mention, which counts only
    /// from a sender the room lets notify everyone.
    pub mentions_me: bool,
    /// Who reacted with each key, oldest reaction first.
    pub reactions: HashMap<String, Vec<String>>,
    /// Reaction keys this account sent, so the UI can show and toggle them.
    pub my_reactions: Vec<String>,
    /// Delivery of each of this account's reactions, by key; same values as
    /// `delivery`.
    pub reaction_states: HashMap<String, String>,
    /// The bridge's latest MSS for each of this account's reactions, by key.
    pub reaction_bridge: HashMap<String, BridgeStatus>,
    /// Tapback receipt step of each of this account's reactions, by key.
    pub tapbacks: HashMap<String, Tapback>,
    /// This account's events only: "sending", "sent" (homeserver has it),
    /// "delivered" (bridge SUCCESS), "failed" (local failure or bridge
    /// FAIL_RETRIABLE: `Retry` it) or "failed_permanent" (bridge
    /// FAIL_PERMANENT: show `bridge_status`, no retry).
    pub delivery: Option<String>,
    /// The bridge's latest MSS for this event.
    pub bridge_status: Option<BridgeStatus>,
    /// The bridge's MSS for this account's newest edit of this event.
    pub edit_status: Option<BridgeStatus>,
    /// The bridge's MSS for this account's redaction of this event. A
    /// failure is final: Beeper ignores a second redaction, so show that the
    /// message may still exist on the network.
    pub redaction_status: Option<BridgeStatus>,
    pub read_by: Vec<String>,
    /// Who has read up to this event (the SDK puts each reader's receipt on
    /// the newest visible event they read), with the receipt time.
    pub read_receipts: Vec<ReadReceipt>,
    pub media: Option<MediaInfo>,
    pub reply: Option<ReplyQuote>,
    /// The root of the thread this message is in.
    pub thread_root: Option<String>,
    /// In a chat, what the thread under this message holds; None without
    /// one, and for everything inside a thread.
    pub thread: Option<ThreadSummary>,
    /// m.location only: the RFC 5870 `geo:` URI.
    pub geo_uri: Option<String>,
    /// Text, notice and emote messages sent with an HTML `formatted_body`:
    /// that HTML, already sanitized and without its reply fallback.
    pub html: Option<String>,
    /// A poll's answers and votes.
    pub poll: Option<Poll>,
}

#[derive(Clone, Debug)]
pub struct E2eeStatus {
    pub device_id: String,
    pub recovery: String,
    pub backup: String,
    pub cross_signing_complete: bool,
    pub device_verified: bool,
    /// The account has cross-signing keys on the server. False only on an
    /// account no client has set up encryption for; true when unknown.
    pub has_identity: bool,
}

/// How `setup_recovery` ended.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum RecoverySetup {
    /// Recovery is on; this is the new recovery key, shown once.
    Done(String),
    /// The server wants the account password before it takes the keys, or
    /// the one given was wrong.
    PasswordNeeded,
    /// The account already has a key backup: its recovery key unlocks it.
    Exists,
    /// The server wants the keys approved on this page of its own, opened in
    /// the browser. [`LoomClient::setup_recovery_approved`] goes on after.
    ApprovalNeeded(String),
    /// The server only approves new keys in some way Loom doesn't know, or
    /// on a page that isn't safe to open.
    Unsupported,
}

/// Rows the room list must summarize again: rooms a sync or fill touched,
/// or every room.
#[derive(Default, Clone, Debug)]
struct Stale {
    all: bool,
    rooms: std::collections::HashSet<OwnedRoomId>,
    /// Messages a sync has deleted or edited: no row keeps what they said.
    rewritten: std::collections::HashSet<String>,
    /// Rooms a sync has left some of out, which may be that their messages
    /// were deleted or edited.
    gapped: std::collections::HashSet<OwnedRoomId>,
    /// Something was missed, so any message may have been.
    unsure: bool,
}

impl Stale {
    fn add(&mut self, more: Self) {
        self.all |= more.all;
        self.rooms.extend(more.rooms);
        self.rewritten.extend(more.rewritten);
        self.gapped.extend(more.gapped);
        self.unsure |= more.unsure;
    }

    fn missed(&mut self) {
        (self.all, self.unsure) = (true, true);
    }
}

/// The message this event deletes for everyone, or edits.
fn rewrites(e: &matrix_sdk::deserialized_responses::TimelineEvent) -> Option<String> {
    if let Some(edited) = threads::edited_by(e) {
        return Some(edited.to_string());
    }
    let raw = e.raw();
    if raw.get_field::<&str>("type").ok()?? != "m.room.redaction" {
        return None;
    }
    // Where it says so depends on the room's version.
    let content = raw.get_field::<serde_json::Value>("content").ok().flatten();
    content
        .and_then(|c| c["redacts"].as_str().map(ToOwned::to_owned))
        .or_else(|| raw.get_field::<String>("redacts").ok()?)
}

/// The event a row's preview is of, and the one that is an edit of.
#[derive(Clone, Default)]
struct Previewed {
    id: Option<String>,
    edited: Option<String>,
}

impl Previewed {
    fn of(e: &matrix_sdk::deserialized_responses::TimelineEvent) -> Self {
        Self {
            id: e.event_id().map(|id| id.to_string()),
            edited: threads::edited_by(e).map(|id| id.to_string()),
        }
    }

    /// Known, and in none of these.
    fn outside(&self, gone: &std::collections::HashSet<String>) -> bool {
        self.id.as_ref().is_some_and(|id| !gone.contains(id))
            && !self.edited.as_ref().is_some_and(|id| gone.contains(id))
    }
}

/// A row as it was, for [`summarize_in`], with the messages that have been
/// deleted or edited since.
struct Before<'a> {
    row: &'a RoomSummary,
    of: &'a Previewed,
    rewritten: &'a std::collections::HashSet<String>,
}

/// Where a /sync response goes once the SDK has it: to whoever watches the
/// account data Loom keeps itself, and the rows to summarize again. The sync
/// loop and a push's short sync both end in [`SyncNews::apply`]. Each sees
/// responses the other never will, so neither takes anything from one by
/// itself (#453).
///
/// To signal one more kind, add its sender here and its arm there. A room's
/// own account data is in `response.rooms.joined[..].account_data`.
#[derive(Clone)]
struct SyncNews {
    changes: tokio::sync::broadcast::Sender<Stale>,
    hidden: tokio::sync::watch::Sender<Hidden>,
    ignored: tokio::sync::watch::Sender<Muted>,
    contacts_updates: tokio::sync::watch::Sender<u64>,
    drafts: drafts::Changes,
    /// The token of the last response taken here.
    seen: Arc<Mutex<Option<String>>>,
    /// How often this device has changed the ignore list itself.
    ignored_here: Arc<std::sync::atomic::AtomicU64>,
}

impl SyncNews {
    /// For [`SyncNews::recover`], before a /sync begins.
    fn before(&self) -> u64 {
        self.ignored_here.load(std::sync::atomic::Ordering::SeqCst)
    }

    /// After a /sync that ended without a response. The SDK can have stored
    /// one all the same, when it was given up while it sent key requests or
    /// failed later on, and the next /sync starts after it: what it said is
    /// read from the store.
    async fn recover(&self, client: &Client, before: u64) {
        use matrix_sdk::ruma::events::GlobalAccountDataEventType as T;
        let token = sync_token(client).await;
        if token.is_none() || *self.seen.lock().unwrap() == token {
            return;
        }
        let read = async |kind: &str| {
            let raw = client.account().account_data_raw(T::from(kind)).await;
            raw.ok()??.deserialize_as::<serde_json::Value>().ok()
        };
        if let Some(content) = read(LoomClient::IGNORED).await {
            // A change made here since is newer than anything that response
            // can hold, and the next /sync has both.
            let newest = || self.before() == before;
            LoomClient::replace_ignored_if(&self.ignored, &content, newest);
        }
        if let Some(content) = read(LoomClient::HIDDEN).await {
            LoomClient::merge_hidden(&self.hidden, &content);
        }
        // Whoever hears of these reads the store again.
        self.contacts_updates
            .send_modify(|v| *v = v.wrapping_add(1));
        let _ = self.drafts.send(None);
        let _ = self.changes.send(Stale {
            all: true,
            unsure: true,
            ..Default::default()
        });
        *self.seen.lock().unwrap() = token;
    }

    fn apply(&self, response: &matrix_sdk::sync::SyncResponse) {
        *self.seen.lock().unwrap() = Some(response.next_batch.clone());
        let rooms = &response.rooms;
        let stale = Stale {
            // Global account data (m.direct, pin order, bridge state) can
            // change any row.
            all: !response.account_data.is_empty(),
            rooms: rooms
                .joined
                .keys()
                .chain(rooms.left.keys())
                .chain(rooms.invited.keys())
                .chain(rooms.knocked.keys())
                .cloned()
                .collect(),
            rewritten: rooms
                .joined
                .values()
                .flat_map(|room| &room.timeline.events)
                .filter_map(rewrites)
                .collect(),
            gapped: rooms
                .joined
                .iter()
                .filter(|(_, room)| room.timeline.limited)
                .map(|(id, _)| id.clone())
                .collect(),
            unsure: false,
        };
        if stale.all || !stale.rooms.is_empty() {
            let _ = self.changes.send(stale);
        }
        for (room, update) in &rooms.joined {
            if drafts::among(&update.account_data) {
                let _ = self.drafts.send(Some(room.clone()));
            }
        }
        let mut contacts_touched = false;
        for event in &response.account_data {
            let kind = event.get_field::<String>("type").ok().flatten();
            let content = || event.get_field::<serde_json::Value>("content").ok()?;
            match kind.as_deref() {
                Some(LoomClient::IGNORED) => {
                    if let Some(content) = content() {
                        LoomClient::replace_ignored(&self.ignored, &content);
                    }
                }
                Some(LoomClient::HIDDEN) => {
                    if let Some(content) = content() {
                        LoomClient::merge_hidden(&self.hidden, &content);
                    }
                }
                Some(contacts::BOOK) => contacts_touched = true,
                _ => {}
            }
        }
        if contacts_touched {
            self.contacts_updates
                .send_modify(|v| *v = v.wrapping_add(1));
        }
    }
}

/// How often the room list summarizes every room even when nothing marked
/// them, for rules that depend on the clock.
const FULL_REFRESH: std::time::Duration = std::time::Duration::from_secs(300);

// Long polls ask the server for 30s. Allow another minute for SDK work,
// including outgoing key requests, before giving a stuck attempt a new start.
const SYNC_DEADLINE: std::time::Duration = std::time::Duration::from_secs(90);

/// The same for a push's short sync.
const PUSH_DEADLINE: std::time::Duration = std::time::Duration::from_secs(30);

/// One subscription only. Unlike a Dart port failure this can wake a quiet
/// stream, and remains cancelled if the consumer leaves before setup completes.
#[derive(Clone)]
pub struct SubscriptionStop(tokio::sync::watch::Sender<bool>);

impl Default for SubscriptionStop {
    fn default() -> Self {
        Self(tokio::sync::watch::channel(false).0)
    }
}

impl SubscriptionStop {
    pub fn cancel(&self) {
        self.0.send_replace(true);
    }

    async fn cancelled(&self) {
        let mut signal = self.0.subscribe();
        let _ = signal.wait_for(|cancelled| *cancelled).await;
    }
}

/// How often [`LoomClient::currency`] looks at the clock, which can move by
/// itself. The end of an answer's time is waited for exactly.
const CURRENT_CHECK: std::time::Duration = std::time::Duration::from_secs(10);

/// The wall clock, in milliseconds since the epoch.
fn now_ms() -> u64 {
    matrix_sdk::ruma::MilliSecondsSinceUnixEpoch::now().0.into()
}

/// How much longer the last /sync's answer is about now: None once it is
/// not, because the last sync failed, none has ended well, or it was asked
/// for more than [`SYNC_DEADLINE`] ago.
fn current_for(
    state: &tokio::sync::watch::Sender<String>,
    at: &std::sync::atomic::AtomicU64,
) -> Option<std::time::Duration> {
    if *state.borrow() != "synced" {
        return None;
    }
    // A clock set back since says nothing about the age either.
    let age = now_ms().checked_sub(at.load(std::sync::atomic::Ordering::SeqCst))?;
    SYNC_DEADLINE.checked_sub(std::time::Duration::from_millis(age))
}

/// Marks a /sync that ended well and was asked for at `sent`. Its answer is
/// as old as that: the device can have slept, or the app been frozen, at any
/// point after.
fn note_synced(
    state: &tokio::sync::watch::Sender<String>,
    at: &std::sync::atomic::AtomicU64,
    sent: u64,
) {
    at.store(sent, std::sync::atomic::Ordering::SeqCst);
    state.send_replace("synced".to_owned());
}

/// The sync token of the last response the SDK saved.
async fn sync_token(client: &Client) -> Option<String> {
    use matrix_sdk::store::StateStoreDataKey;
    client
        .state_store()
        .get_kv_data(StateStoreDataKey::SyncToken)
        .await
        .ok()
        .flatten()
        .and_then(|value| value.into_sync_token())
}

/// What this account's syncs say of it: online while a window of the app is
/// on screen with Ghost Mode off (see [`windows`]), offline until then. A push or Android's
/// background connection starts a client that nobody is looking at (#251).
///
/// Every /sync carries it, the raw one of [`guarded_sync`] too, which the
/// SDK's own setting cannot reach. A /sync can wait half a minute, so
/// [`SyncPresence::keep_told`] tells the server of a change meanwhile.
#[derive(Clone)]
pub(crate) struct SyncPresence {
    online: tokio::sync::watch::Sender<bool>,
    server: tokio::sync::watch::Sender<Told>,
}

/// What the server has been told of this account.
#[derive(Clone, Copy, Default)]
struct Told {
    /// It may have this account down as online.
    online: bool,
    /// It has answered what it was last told. Without an answer it may or may
    /// not have taken it.
    heard: bool,
    /// A /sync is on its way.
    asking: bool,
}

impl Default for SyncPresence {
    fn default() -> Self {
        Self {
            online: tokio::sync::watch::channel(false).0,
            server: tokio::sync::watch::channel(Told::default()).0,
        }
    }
}

/// One /sync on its way, and the presence it carries.
struct Asked<'a>(&'a SyncPresence, bool);

impl Asked<'_> {
    fn state(&self) -> PresenceState {
        presence_state(self.1)
    }
}

impl Drop for Asked<'_> {
    fn drop(&mut self) {
        let online = *self.0.online.borrow();
        self.0.server.send_modify(|told| {
            told.asking = false;
            // The SDK repeats a request that failed as it was, so this one
            // can have said online again after the server was told otherwise.
            told.online |= self.1 && !online;
        });
    }
}

fn presence_state(online: bool) -> PresenceState {
    if online {
        PresenceState::Online
    } else {
        PresenceState::Offline
    }
}

impl SyncPresence {
    /// How long a new presence has to last before a wait for news is begun
    /// again with it.
    const SETTLE: std::time::Duration = std::time::Duration::from_millis(200);

    pub(crate) fn set(&self, online: bool) {
        self.online
            .send_if_modified(|now| std::mem::replace(now, online) != online);
    }

    #[cfg(test)]
    pub(crate) fn is_online(&self) -> bool {
        *self.online.borrow()
    }

    /// Read for each request as it is made: it can change during the one
    /// before.
    fn ask(&self) -> Asked<'_> {
        let online = *self.online.borrow();
        self.server.send_modify(|told| {
            told.asking = true;
            // Not cleared by a /sync that says offline: servers take that as
            // saying nothing, and have the account online a while longer.
            if online {
                told.online = true;
                told.heard = true;
            }
        });
        Asked(self, online)
    }

    /// Waits until this is no longer what `asked` carries.
    async fn changed_from(&self, asked: &Asked<'_>) {
        let mut online = self.online.subscribe();
        loop {
            // The sender is in self.
            let _ = online.wait_for(|now| *now != asked.1).await;
            sleep(Self::SETTLE).await;
            if *online.borrow_and_update() != asked.1 {
                return;
            }
        }
    }

    /// Tells the server of each change that the /sync on its way does not
    /// carry, for as long as this is polled. One request at a time, so the
    /// server hears the last word last.
    async fn keep_told(&self, client: &Client) {
        use std::time::Duration;
        const FIRST: Duration = Duration::from_secs(5);
        let mut online = self.online.subscribe();
        let mut server = self.server.subscribe();
        let mut pause = FIRST;
        loop {
            let now = *online.borrow_and_update();
            let told = *server.borrow_and_update();
            // The next /sync says online well enough, if none is on its way.
            let news = if now {
                told.asking && !(told.online && told.heard)
            } else {
                told.online
            };
            if !news {
                pause = FIRST;
                tokio::select! {
                    _ = online.changed() => {},
                    _ = server.changed() => {},
                }
            } else {
                // Before it is sent: the request can arrive and its answer be
                // lost, and leaving has to be told after that too.
                self.server.send_modify(|told| {
                    told.online |= now;
                    told.heard = false;
                });
                if tell_presence(client, now).await {
                    self.server.send_modify(|told| {
                        told.online = now;
                        told.heard = true;
                    });
                    continue;
                }
                tokio::select! {
                    _ = online.changed() => {},
                    () = sleep(pause) => {},
                }
                pause = (pause * 2).min(Duration::from_secs(60));
            }
        }
    }
}

/// Tells the server this account's presence at once. False if it is worth
/// another try, which a server that keeps no presence is not. One that just
/// told what this account's is keeps it: a 501 to leaving is then something
/// in between, and the account would stay online for good.
async fn tell_presence(client: &Client, online: bool) -> bool {
    use matrix_sdk::ruma::api::client::presence::{get_presence, set_presence};
    use std::time::Duration;
    let Some(me) = client.user_id() else {
        return true;
    };
    let once = |seconds| {
        let config = client.request_config().disable_retry();
        config.timeout(Duration::from_secs(seconds))
    };
    // Leaving the status message out would clear one set in another app.
    let before = client
        .send(get_presence::v3::Request::new(me.to_owned()))
        .with_request_config(once(3))
        .await;
    let mut request = set_presence::v3::Request::new(me.to_owned(), presence_state(online));
    let kept = before.is_ok();
    request.status_msg = before.ok().and_then(|now| now.status_msg);
    match client.send(request).with_request_config(once(10)).await {
        Ok(_) => true,
        Err(e) => e.as_client_api_error().is_some_and(|e| {
            let code = e.status_code;
            code.is_client_error() && code.as_u16() != 429
                || code.as_u16() == 501 && (online || !kept)
        }),
    }
}

/// [`Client::sync_once`], with `from` set until the SDK has applied the
/// response or the sync ends without one, including when it is dropped.
async fn sync_once(
    client: &Client,
    from: &tokio::sync::watch::Sender<Option<Option<String>>>,
    members: &members::Members,
    presence: &SyncPresence,
    settings: SyncSettings,
) -> matrix_sdk::Result<matrix_sdk::sync::SyncResponse> {
    /// A sync that ends any other way than well may have stored rooms
    /// nobody was told of.
    struct Told<'a>(&'a members::Members, bool);
    impl Drop for Told<'_> {
        fn drop(&mut self) {
            if !self.1 {
                self.0.lost();
            }
        }
    }
    let mut told = Told(members, false);
    struct Clear<'a>(&'a tokio::sync::watch::Sender<Option<Option<String>>>);
    impl Drop for Clear<'_> {
        fn drop(&mut self) {
            self.0.send_replace(None);
        }
    }
    from.send_replace(Some(sync_token(client).await));
    let clear = Clear(from);
    // Sent once the state store and event cache have the response, before
    // the SDK sends key requests, which can take many seconds.
    let mut applied = client.subscribe_to_all_room_updates();
    let asked = presence.ask();
    let settings = settings.set_presence(asked.state());
    let mut sync = std::pin::pin!(client.sync_once(settings));
    let updates = tokio::select! {
        biased;
        updates = applied.recv() => {
            if let Ok(updates) = &updates {
                members.synced(updates);
                told.1 = true;
            }
            updates
        },
        res = &mut sync => {
            // It can end in the same poll as it reports its rooms.
            match applied.try_recv() {
                Ok(updates) => {
                    members.synced(&updates);
                    room_details::joined(client, updates.joined.keys()).await;
                },
                Err(tokio::sync::broadcast::error::TryRecvError::Empty) => {},
                Err(_) => return res,
            }
            told.1 = res.is_ok();
            return res;
        },
    };
    drop((clear, applied));
    let joined = async {
        if let Ok(updates) = &updates {
            room_details::joined(client, updates.joined.keys()).await;
        }
    };
    // Together: a sync that is not polled may hold a lock on the store that
    // the other then waits for, for good.
    tokio::join!(joined, sync).1
}

/// The sync state once the server has refused this session's token for
/// good: the device was signed out elsewhere, or an OAuth session's refresh
/// token is no longer taken. The loop has ended; only signing in again
/// starts another.
pub const SIGNED_OUT: &str = "signed-out";

/// The sync state while a /sync is on its way after one that failed. Between
/// such tries the state is the last failure, which starts with "error" too:
/// there is no connection in either.
pub const RECONNECTING: &str = "error: reconnecting";

/// How long a server is asked to end a session that is left either way. The
/// SDK would otherwise retry its errors for many minutes.
pub(crate) const GOODBYE: std::time::Duration = std::time::Duration::from_secs(15);

/// Creates the SDK's lock on the crypto store, under this running copy's
/// name for it; a no-op when it is there. The SDK then takes it by itself
/// before it encrypts for a room, and reads the keys again whenever another
/// copy has held it since.
///
/// Every tab has the lock from the moment its session is restored or begun
/// (see [`LoomClient::signed_in`]); [`guarded_sync`] asks again only in case.
async fn share_store(client: &Client, holder: &str) -> Result<()> {
    client
        .encryption()
        .enable_cross_process_store_lock(holder.to_owned())
        .await
        .sdk()
}

/// The crypto store of a session that other running copies of Loom have open
/// too, as a browser's tabs do.
struct SharedStore {
    /// This copy's name for the store's lock.
    holder: String,
    store: Arc<matrix_sdk_base::crypto::store::DynCryptoStore>,
    /// The SDK's count (see [`KeysBefore::COUNT`]) as of the last sync. It
    /// changes whenever the SDK has read this device's keys again, which
    /// leaves every stream of the SDK's from before with nothing to tell and
    /// says nothing of it: [`LoomClient::subscribe_trust`] begins anew.
    count: tokio::sync::watch::Sender<Option<u64>>,
}

impl SharedStore {
    async fn new(
        holder: String,
        store: Arc<matrix_sdk_base::crypto::store::DynCryptoStore>,
    ) -> Result<Self> {
        let count = KeysBefore::count(&*store).await?;
        Ok(Self {
            holder,
            store,
            count: tokio::sync::watch::channel(count).0,
        })
    }

    /// Passes a changed count on.
    async fn recount(&self) {
        match KeysBefore::count(&*self.store).await {
            Ok(now) => {
                let news = |count: &mut Option<u64>| std::mem::replace(count, now) != now;
                self.count.send_if_modified(news);
            }
            Err(e) => warn!("reading the crypto store's count: {e:#}"),
        }
    }
}

/// The crypto store as it was before a restored session read this device's
/// keys from it, to tell whether they are still the ones there once the
/// session has the store's lock. None where no other copy shares the store.
///
/// Another tab may make and upload new keys between the two. The SDK takes
/// what it holds when it creates the lock for current all the same, and would
/// then write the old keys back over them (#333).
struct KeysBefore(Option<(u64, Option<serde_json::Value>)>);

impl KeysBefore {
    /// The SDK's own name for its count of who had the keys last, which it
    /// keeps in the store: a copy that finds another count than the one it
    /// left reads the keys again.
    const COUNT: &str = "generation-counter";

    /// Looks at the store, before the session is restored. `holder` is this
    /// copy's name for the store's lock, where it is shared.
    ///
    /// A tab that has the store to itself leaves the count as it is while it
    /// changes the keys. So the count is moved on here: whoever takes the
    /// lock from now on counts further. Far on, for no tab to have reached
    /// it: others may be counting at the same moment.
    async fn look(
        holder: Option<&str>,
        store: &matrix_sdk_base::crypto::store::DynCryptoStore,
    ) -> Result<Self> {
        if holder.is_none() {
            return Ok(Self(None));
        }
        let count = Self::count(store).await?.unwrap_or_default();
        let count = Self::move_on(store, count).await?;
        Ok(Self(Some((count, Self::account(store).await?))))
    }

    /// Has the SDK read the keys again the first time it takes the lock,
    /// before it uses them, if another tab may have changed them since.
    /// Called once the lock is there.
    ///
    /// Only then: reading them again leaves every stream of the SDK's that
    /// began with the session with nothing to tell, and it does not begin
    /// them all anew. The one that takes in the earlier messages shared with
    /// an invite is lost until the next start.
    async fn read_again_if_changed(
        self,
        store: &matrix_sdk_base::crypto::store::DynCryptoStore,
    ) -> Result<()> {
        let Some((before, account)) = self.0 else {
            return Ok(());
        };
        let count = Self::count(store).await?.unwrap_or_default();
        // The SDK counts one further as it creates the lock. If the lock was
        // taken, it has no count and reads the keys again whatever this says.
        let mine = count == before.wrapping_add(1);
        // A tab that already had the lock back then counted nothing, but it
        // may have changed the account's keys before it let go. The sessions
        // it sent with then are read when first used, which is under the lock.
        if !mine || Self::account(store).await? != account {
            Self::move_on(store, count).await?;
        }
        Ok(())
    }

    async fn count(store: &matrix_sdk_base::crypto::store::DynCryptoStore) -> Result<Option<u64>> {
        let Some(count) = store.get_custom_value(Self::COUNT).await? else {
            return Ok(None);
        };
        Ok(Some(u64::from_le_bytes(count.as_slice().try_into()?)))
    }

    async fn move_on(
        store: &matrix_sdk_base::crypto::store::DynCryptoStore,
        count: u64,
    ) -> Result<u64> {
        let next = count.wrapping_add(now_ms());
        store
            .set_custom_value(Self::COUNT, next.to_le_bytes().to_vec())
            .await?;
        Ok(next)
    }

    /// The device's account as stored, only ever compared.
    async fn account(
        store: &matrix_sdk_base::crypto::store::DynCryptoStore,
    ) -> Result<Option<serde_json::Value>> {
        let account = store.load_account().await?;
        Ok(account
            .map(|account| serde_json::to_value(account.pickle()))
            .transpose()?)
    }
}

/// One /sync of the loop, starting after `since`, the loop's last response.
///
/// Where tabs share the crypto store (`shared`), every tab keeps its own copy
/// of the device's keys in memory, and two that write them at once fork the
/// device: each uploads different one-time keys under the same IDs (#333). So
/// the response is applied and the key requests sent under the SDK's crypto
/// store lock, which reloads the keys whenever another tab wrote since.
///
/// The lock is a lease in the shared store, renewed many times a second
/// while held, and a tab holding it through a 30-second long poll would
/// keep every other tab from sending. So the long poll runs first, without
/// the lock and only to learn that there is news; its response is dropped.
/// The server keeps to-device messages until a later `since` acknowledges
/// them, so the short sync that follows under the lock gets the same ones.
async fn guarded_sync(
    client: &Client,
    shared: Option<&SharedStore>,
    since: Option<&str>,
    from: &tokio::sync::watch::Sender<Option<Option<String>>>,
    members: &members::Members,
    presence: &SyncPresence,
    settings: SyncSettings,
) -> Result<matrix_sdk::sync::SyncResponse> {
    use matrix_sdk::ruma::api::client::sync::sync_events;
    use std::time::Duration;
    let Some(shared) = shared else {
        // The SDK's own /sync does not say when its answer has come, and
        // giving it up while it takes in keys would lose them. It is left to
        // end by itself; the server is told of a change beside it.
        return sync_once(client, from, members, presence, settings)
            .await
            .sdk();
    };
    if let Some(since) = since {
        const WAIT: Duration = Duration::from_secs(30);
        let began = Instant::now();
        let mut left = WAIT;
        loop {
            let asked = presence.ask();
            let mut news = sync_events::v3::Request::new();
            news.since = Some(since.to_owned());
            news.timeout = Some(left);
            news.use_state_after = true;
            news.set_presence = asked.state();
            let patience = client.request_config().timeout(Duration::from_secs(60));
            let news = client.send(news).with_request_config(patience);
            // Nothing is lost with a wait given up: its answer would have
            // been dropped, and the server still has everything after
            // `since`. (The SDK renews an OAuth token in a task of its own.)
            tokio::select! {
                biased;
                res = news.into_future() => {
                    res.sdk()?;
                    break;
                },
                () = presence.changed_from(&asked) => {},
            }
            left = WAIT.saturating_sub(began.elapsed());
        }
    }
    share_store(client, &shared.holder).await?;
    let _lease = client
        .encryption()
        .spin_lock_store(Some(60_000))
        .await
        .sdk()?;
    let settings = settings.timeout(Duration::ZERO);
    let response = sync_once(client, from, members, presence, settings).await;
    // After the sync, which may have stored what no stream told of.
    shared.recount().await;
    response.sdk()
}

/// Waits while the SDK applies a /sync response and returns whether it was.
/// The SDK saves the new token before it reports any room, so a token other
/// than the one the sync started from tells this from an idle long poll.
async fn response_applied(
    client: &Client,
    from: &tokio::sync::watch::Sender<Option<Option<String>>>,
) -> bool {
    let mut from = from.subscribe();
    let Some(token) = from.borrow_and_update().clone() else {
        return false;
    };
    if sync_token(client).await == token {
        return false;
    }
    let _ = from.changed().await;
    true
}

pub struct LoomClient {
    contact_store: Mutex<Option<Arc<matrix_sdk::encryption::secret_storage::SecretStore>>>,
    crypto_store: Option<Arc<matrix_sdk_base::crypto::store::DynCryptoStore>>,
    /// The crypto store and its lock where tabs share it; None where only
    /// one process opens the store. See [`guarded_sync`].
    shared_store: Option<Arc<SharedStore>>,
    contacts_updates: tokio::sync::watch::Sender<u64>,
    drafts: drafts::Changes,
    client: Client,
    data_dir: PathBuf,
    /// Subscribers have independent caches. A push lookup must never consume
    /// an invalidation that the inbox also needs.
    changes: tokio::sync::broadcast::Sender<Stale>,
    syncing: std::sync::atomic::AtomicBool,
    sync_state: tokio::sync::watch::Sender<String>,
    pub(crate) sync_presence: SyncPresence,
    windows: windows::Windows,
    /// When the last /sync of this run that ended well was asked for, in
    /// milliseconds since the epoch: the monotonic clock stands still while
    /// the device sleeps.
    synced_at: Arc<std::sync::atomic::AtomicU64>,
    /// Whose stored members are known to be the server's (#414).
    pub(crate) members: Arc<members::Members>,
    sync_wake: Arc<tokio::sync::Notify>,
    /// [`SYNC_DEADLINE`] and [`PUSH_DEADLINE`], but for tests.
    deadlines: (std::time::Duration, std::time::Duration),
    /// See [`SyncNews`].
    sync_seen: Arc<Mutex<Option<String>>>,
    pub(crate) ignored_here: Arc<std::sync::atomic::AtomicU64>,
    /// Held around every /sync so the loop and push catch-ups never overlap
    /// (overlapping responses decrypt to-device events twice).
    sync_lock: Arc<tokio::sync::Mutex<()>>,
    /// The token the /sync in flight started from, until its response is
    /// applied; None in between. See [`response_applied`].
    sync_from: Arc<tokio::sync::watch::Sender<Option<Option<String>>>>,
    /// A room's own timeline, and one for each of its threads that was
    /// opened, by its root.
    timelines: Mutex<HashMap<TimelineKey, Arc<tokio::sync::OnceCell<Arc<Timeline>>>>>,
    /// Whether chats leave out the replies in their threads.
    /// See [`Self::set_thread_replies_hidden`].
    pub(crate) thread_replies_hidden: tokio::sync::watch::Sender<bool>,
    threads_seen: Arc<Mutex<threads::Seen>>,
    /// The account's push rules (#253). See [`Self::push_settings`].
    pub(crate) push_settings:
        tokio::sync::OnceCell<matrix_sdk::notification_settings::NotificationSettings>,
    /// Rooms whose `m.fully_read` marker this device moved and the server has
    /// not echoed yet: where it was, and where it went (#250).
    pub(crate) marked: Mutex<
        HashMap<
            OwnedRoomId,
            (
                Option<matrix_sdk::ruma::OwnedEventId>,
                matrix_sdk::ruma::OwnedEventId,
            ),
        >,
    >,
    /// "room|session" pairs `rescue_utds` already fetched from backup.
    rescued: Arc<Mutex<std::collections::HashSet<String>>>,
    /// "Delete for me": event IDs hidden on this account's devices only.
    pub(crate) hidden: tokio::sync::watch::Sender<Hidden>,
    /// The account's `m.ignored_user_list`: user IDs whose messages are left
    /// out of every timeline. Read from the store once, then kept by /sync
    /// and by this device's own changes.
    pub(crate) ignored: tokio::sync::watch::Sender<std::collections::BTreeSet<String>>,
    pub(crate) ignored_loaded: tokio::sync::OnceCell<()>,
    /// One ignore-list change at a time: each sends the whole list, so two
    /// at once would each leave the other's change out.
    pub(crate) ignore_lock: tokio::sync::Mutex<()>,
    /// The approval `setup_recovery` last sent the person to give. Held for
    /// the whole of a setup, so two never send the same one.
    key_approval: tokio::sync::Mutex<Option<KeyApproval>>,
    /// Events whose bridge failure this process already re-sent, so a second
    /// tap never sends a second copy.
    pub(crate) resent: Mutex<std::collections::HashSet<String>>,
    /// The direct chat this client started with each person, until sync
    /// lists it as one: the SDK knows only the chats sync has told it of,
    /// so starting it again would make another (#243). More than one while
    /// it isn't known which it is. A person's is held while a chat with them
    /// is started, so two taps make one.
    pub(crate) started_chats:
        Mutex<HashMap<matrix_sdk::ruma::OwnedUserId, Arc<tokio::sync::Mutex<Vec<OwnedRoomId>>>>>,
    /// Held for a room while it is joined or asked to let this account in, so
    /// two taps are one request (#260).
    pub(crate) joining: Mutex<HashMap<OwnedRoomId, Arc<tokio::sync::Mutex<()>>>>,
    tasks: Mutex<Vec<JoinHandle<()>>>,
    outbox: Arc<outbox::Outbox>,
    notices: tokio::sync::broadcast::Sender<(String, String, actions::PushResult)>,
    notice_handler: tokio::sync::OnceCell<()>,
    /// The pictures that did not load, each with what the log said of it.
    /// See `tell_picture` in `actions.rs`.
    pub(crate) unloaded: Mutex<std::collections::HashSet<(String, String)>>,
    /// The newest verification request another of this account's devices
    /// sent us, by flow ID.
    pub(crate) incoming_verification: Arc<Mutex<Option<String>>>,
    /// The other person in each verification with someone else, by flow ID.
    /// A flow missing here is between this account's own devices.
    pub(crate) verification_peers: Arc<Mutex<HashMap<String, matrix_sdk::ruma::OwnedUserId>>>,
    /// How each verification this device followed ended, by flow ID; None
    /// while it runs. The SDK forgets a flow on the sync after it ends.
    pub(crate) verification_ends: Arc<Mutex<HashMap<String, Option<actions::FlowEnd>>>>,
    /// This account's votes on their way in polls of the final types.
    pub(crate) choices: Arc<polls::Choices>,
    /// Chats done and total while history is decrypted from the backup
    /// after recovery; None when idle.
    history: Arc<Mutex<Option<(u32, u32)>>>,
    fill: Arc<Mutex<FillState>>,
    /// See [`unread_heard`].
    unread: UnreadRooms,
    /// An OAuth session's record after its tokens were last renewed; None
    /// until then, and always for a session whose token never changes.
    pub(crate) tokens: signin::TokenKeeper,
    /// Last, so that the client above is dropped before its store may go.
    store: Option<disk::OpenStore>,
}

/// The SDK store. Native keeps it under the app's private directory; the
/// browser keeps it in IndexedDB. The session record that names it belongs
/// to the app: `login` returns it, [`keep_sign_in`] saves it, and `restore`
/// takes it back.
mod disk {
    use std::path::Path;
    #[cfg(not(target_family = "wasm"))]
    use std::path::PathBuf;

    /// Held by whoever writes the record, from before it looks at the one
    /// that is there.
    #[cfg(not(target_family = "wasm"))]
    static WRITING: std::sync::Mutex<()> = std::sync::Mutex::new(());

    #[cfg(not(target_family = "wasm"))]
    fn writing() -> std::sync::MutexGuard<'static, ()> {
        WRITING.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// Waits for a renewal's write that is under way.
    #[cfg(not(target_family = "wasm"))]
    pub fn wait_for_writes() {
        drop(writing());
    }

    /// Replaces the saved record with the one `renewed` gives, of the session
    /// whose store is `store`, if the saved record is that session's. False if
    /// it is not: another device has signed in since, or the account signed
    /// out, and an older client must not put its own record back. `renewed`
    /// may answer None, for a session that is over.
    #[cfg(not(target_family = "wasm"))]
    pub fn renew_record(
        dir: &Path,
        store: &str,
        renewed: impl FnOnce() -> Option<String>,
    ) -> std::io::Result<bool> {
        let _one = writing();
        if saved_store(dir)?.as_deref() != Some(store) {
            return Ok(false);
        }
        let Some(record) = renewed() else {
            return Ok(false);
        };
        write_record(dir, &record)?;
        Ok(true)
    }

    /// Replaces the session record in `dir` whole, readable by this user
    /// only: an OAuth session's is rewritten every few minutes (#255), and
    /// a half-written one would sign the account out. The app reads the same
    /// file (`saved_identity.dart`) and never writes it. The caller holds
    /// [`WRITING`].
    #[cfg(not(target_family = "wasm"))]
    fn write_record(dir: &Path, record: &str) -> std::io::Result<()> {
        use std::io::Write;
        let fresh = dir.join("session.json.core.new");
        let mut options = std::fs::OpenOptions::new();
        options.write(true).create(true).truncate(true);
        #[cfg(unix)]
        std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
        let written = (|| {
            let mut file = options.open(&fresh)?;
            // One left by a crash keeps the mode it had.
            #[cfg(unix)]
            file.set_permissions(std::os::unix::fs::PermissionsExt::from_mode(0o600))?;
            file.write_all(record.as_bytes())?;
            file.sync_all()?;
            drop(file);
            std::fs::rename(&fresh, dir.join("session.json"))
        })();
        if written.is_err() {
            let _ = std::fs::remove_file(&fresh);
        }
        written
    }

    /// Keeps a sign-in's record, then deletes every store it does not name:
    /// the device it replaces, and what sign-ins that never finished left.
    #[cfg(not(target_family = "wasm"))]
    pub fn keep_sign_in(dir: &Path, record: &str) -> std::io::Result<()> {
        std::fs::create_dir_all(dir)?;
        {
            let _one = writing();
            write_record(dir, record)?;
        }
        // The new record must be the one a power cut leaves before what the
        // old one names goes. Where that can't be had, the next start sweeps.
        if std::fs::File::open(dir).and_then(|d| d.sync_all()).is_ok() {
            sweep(dir);
        }
        Ok(())
    }

    /// The store the saved record names; None without a record. A record
    /// that cannot be read is an error, never "none": what it names is then
    /// not known, and nothing may be deleted.
    #[cfg(not(target_family = "wasm"))]
    pub fn saved_store(dir: &Path) -> std::io::Result<Option<String>> {
        match std::fs::read_to_string(dir.join("session.json")) {
            Ok(record) => serde_json::from_str::<super::StoredSession>(&record)
                .map(|s| Some(s.store))
                .map_err(|_| std::io::ErrorKind::InvalidData.into()),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
            Err(e) => Err(e),
        }
    }

    /// The stores this process has open, once for each [`OpenStore`].
    #[cfg(not(target_family = "wasm"))]
    static OPEN: std::sync::Mutex<Vec<PathBuf>> = std::sync::Mutex::new(Vec::new());

    /// Deletes the stores in `dir` that neither the saved record nor anything
    /// in this process uses. Does nothing without a record it can read.
    #[cfg(not(target_family = "wasm"))]
    pub fn sweep(dir: &Path) {
        let Ok(Some(kept)) = saved_store(dir) else {
            return;
        };
        for entry in std::fs::read_dir(dir).into_iter().flatten().flatten() {
            let name = entry.file_name();
            let Some(name) = name.to_str().filter(|n| is_store(n) && *n != kept) else {
                continue;
            };
            let path = dir.join(name);
            if !OPEN.lock().unwrap().contains(&path) {
                let _ = std::fs::remove_dir_all(path);
            }
        }
    }

    /// Whether [`OpenStore::fresh`], or an older version of Loom, gave a
    /// store this name. `purge.dart` goes by the same rule.
    #[cfg(not(target_family = "wasm"))]
    fn is_store(name: &str) -> bool {
        name.strip_prefix("store")
            .is_some_and(|n| n.is_empty() || n.starts_with('-'))
            && name["store".len()..]
                .bytes()
                .all(|b| b == b'-' || b.is_ascii_digit())
    }

    /// A store in use. Every sign-in has its own: a new device must not
    /// reuse another device's keys, and the keys of the device that is here
    /// already are not deleted for a sign-in that may never succeed.
    ///
    /// Until [`Self::keep`], the store goes when this is dropped, unless the
    /// saved record names it. Off the web, that is: a browser's stays until
    /// the account is signed out (`purge_web.dart`).
    pub struct OpenStore {
        #[cfg(not(target_family = "wasm"))]
        dir: PathBuf,
        name: String,
        kept: std::sync::atomic::AtomicBool,
    }

    impl OpenStore {
        fn new(dir: &Path, name: String, kept: bool) -> Self {
            #[cfg(not(target_family = "wasm"))]
            OPEN.lock().unwrap().push(dir.join(&name));
            #[cfg(target_family = "wasm")]
            let _ = dir;
            Self {
                #[cfg(not(target_family = "wasm"))]
                dir: dir.to_path_buf(),
                name,
                kept: kept.into(),
            }
        }

        /// A new, empty one for a sign-in.
        pub fn fresh(dir: &Path) -> Self {
            let ms: u64 = matrix_sdk::ruma::MilliSecondsSinceUnixEpoch::now().0.into();
            #[cfg(target_family = "wasm")]
            let name = format!("{}-{ms}", dir.display());
            #[cfg(not(target_family = "wasm"))]
            let name = {
                static BEGUN: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
                let n = BEGUN.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
                format!("store-{ms}-{n}")
            };
            Self::new(dir, name, false)
        }

        /// The one a saved record names.
        pub fn saved(dir: &Path, name: &str) -> Self {
            Self::new(dir, name.to_owned(), true)
        }

        pub fn name(&self) -> &str {
            &self.name
        }

        /// The sign-in succeeded: the app now has a record that names this.
        pub fn keep(&self) {
            self.kept.store(true, std::sync::atomic::Ordering::SeqCst);
        }

        /// The sign-in is not wanted after all.
        pub fn discard(&self) {
            self.kept.store(false, std::sync::atomic::Ordering::SeqCst);
        }
    }

    #[cfg(not(target_family = "wasm"))]
    impl Drop for OpenStore {
        fn drop(&mut self) {
            let path = self.dir.join(&self.name);
            {
                let mut open = OPEN.lock().unwrap();
                if let Some(at) = open.iter().position(|p| *p == path) {
                    open.swap_remove(at);
                }
            }
            if !*self.kept.get_mut()
                && saved_store(&self.dir).is_ok_and(|s| s.as_ref() != Some(&self.name))
            {
                let _ = std::fs::remove_dir_all(path);
            }
        }
    }
}

/// Saves the record a login returned in `data_dir`, for `restore` at the next
/// start, and only then deletes the store of the device it replaces, with
/// any that unfinished sign-ins left. The web app seals and stores its own.
#[cfg(not(target_family = "wasm"))]
pub fn keep_sign_in(data_dir: &Path, record: &str) -> Result<()> {
    disk::keep_sign_in(data_dir, record)
        .map_err(|e| anyhow!("the session could not be saved: {}", e.kind()))
}

async fn build_client(
    data_dir: &Path,
    store: &str,
    homeserver: &str,
    refresh: bool,
) -> Result<(Client, Arc<matrix_sdk_base::crypto::store::DynCryptoStore>)> {
    let builder = Client::builder()
        .homeserver_url(homeserver)
        // The homeserver was settled before the login; its answer does not
        // choose another.
        .respect_login_well_known(false);
    // Only an OAuth session has a refresh token to renew its access token with.
    let builder = if refresh {
        builder.handle_refresh_tokens()
    } else {
        builder
    };
    #[cfg(not(target_family = "wasm"))]
    let (builder, crypto_store) = {
        use matrix_sdk::{
            SqliteEventCacheStore, SqliteMediaStore, SqliteStateStore, SqliteStoreConfig,
            Synchronous, config::StoreConfig,
        };
        use matrix_sdk_base::crypto::store::IntoCryptoStore;
        use matrix_sdk_common::cross_process_lock::CrossProcessLockConfig;
        std::fs::create_dir_all(data_dir)?;
        // The SDK commits under SQLite's default `synchronous = FULL`, an
        // fsync per transaction, and takes cross-process leases several
        // times per room: half of a 200-room first sync. Only one process
        // opens this store (pushes restore into the app's client), so skip
        // the leases. The state, event and media caches refill from the
        // server and tolerate losing their last commits to a power cut;
        // the crypto store keeps FULL so Olm sessions and keys never roll back.
        let path = data_dir.join(store);
        let cache = SqliteStoreConfig::new(&path).synchronous(Synchronous::Normal);
        let keys = SqliteStoreConfig::new(&path);
        let (state, events, media, crypto) = futures_util::try_join!(
            SqliteStateStore::open_with_config(&cache),
            SqliteEventCacheStore::open_with_config(&cache),
            SqliteMediaStore::open_with_config(&cache),
            matrix_sdk::SqliteCryptoStore::open_with_config(&keys),
        )?;
        let crypto_store = crypto.into_crypto_store();
        let builder = builder
            .http_client(sdk_http()?)
            .cross_process_store_config(CrossProcessLockConfig::SingleProcess)
            .store_config(
                StoreConfig::new(CrossProcessLockConfig::SingleProcess)
                    .state_store(state)
                    .event_cache_store(events)
                    .media_store(media)
                    .crypto_store(crypto_store.clone()),
            );
        (builder, crypto_store)
    };
    #[cfg(target_family = "wasm")]
    let (builder, crypto_store) = {
        use matrix_sdk::config::StoreConfig;
        use matrix_sdk_base::crypto::store::IntoCryptoStore;
        use matrix_sdk_common::cross_process_lock::CrossProcessLockConfig;
        let _ = data_dir;
        let stores = matrix_sdk_indexeddb::IndexeddbStores::open(store, None)
            .await
            .sdk()?;
        let crypto_store = stores.crypto.into_crypto_store();
        // Tabs share these stores, and the SDK's lease only keeps holders with
        // different names apart.
        let holder = format!("loom-{}", matrix_sdk::ruma::TransactionId::new());
        let lock = CrossProcessLockConfig::multi_process(holder);
        let builder = builder
            .cross_process_store_config(lock.clone())
            .store_config(
                StoreConfig::new(lock)
                    .state_store(stores.state)
                    .event_cache_store(stores.event_cache)
                    .media_store(stores.media)
                    .crypto_store(crypto_store.clone()),
            );
        (builder, crypto_store)
    };
    let client = builder
        .with_encryption_settings(EncryptionSettings {
            auto_enable_cross_signing: false,
            backup_download_strategy: BackupDownloadStrategy::AfterDecryptionFailure,
            auto_enable_backups: false,
        })
        // On purpose, not only by default (#236). Threads load, count their
        // replies and take receipts either way. What `Enabled` changes is
        // that replies in threads no longer count as unread in their room:
        // Loom has no list of unread threads, so a new one would show
        // nowhere in the inbox. Its other half, following threads (MSC4306),
        // Loom does not use.
        .with_threading_support(matrix_sdk::ThreadingSupport::Disabled)
        .build()
        .await
        .sdk()?;
    Ok((client, crypto_store))
}

/// Where an account signs in, found before asking for a password.
#[derive(Debug)]
pub struct LoginServer {
    /// The homeserver's client URL.
    pub homeserver: String,
    /// It offers `m.login.password`.
    pub password: bool,
    /// It signs in on its own web page, in a way this app can finish
    /// safely: OAuth (MSC3861) anywhere, or `m.login.sso` with
    /// `m.login.token` in the web app only. See [`signin`].
    pub browser: bool,
    /// The server whose page the browser would open, which the server's own
    /// discovery may put elsewhere: shown before anyone signs in there.
    pub page: Option<String>,
    /// The `m.login.sso` identity providers to choose from, as (ID, name
    /// to show).
    /// Empty when the server offers OAuth, which has its own chooser.
    pub providers: Vec<(String, String)>,
}

/// Resolves the homeserver for a sign-in: a full Matrix ID's server name
/// wins over the typed homeserver, and either may be a server name (looked up
/// through `.well-known/matrix/client`) or a URL. Then reads its login flows.
pub async fn discover_login(user: &str, homeserver: &str) -> Result<LoginServer> {
    // Only the web app comes back from the browser to an https page; see
    // `signin::SSO_NEEDS_A_PAGE`.
    let patience = std::time::Duration::from_secs(20);
    discover_login_for(user, homeserver, cfg!(target_family = "wasm"), patience).await
}

/// [`discover_login`], for an app that can (`sso`) or cannot finish an
/// `m.login.sso` sign-in. Gives up after `patience`: the server is whatever
/// was typed so far, and the SDK retries a server's errors for ever.
async fn discover_login_for(
    user: &str,
    homeserver: &str,
    sso: bool,
    patience: std::time::Duration,
) -> Result<LoginServer> {
    matrix_sdk_common::timeout::timeout(find_login(user, homeserver, sso), patience)
        .await
        .map_err(|_| anyhow!("discovery: timed out"))?
}

async fn find_login(user: &str, homeserver: &str, sso: bool) -> Result<LoginServer> {
    let user = user.trim();
    let server = match user.strip_prefix('@').and_then(|u| u.split_once(':')) {
        Some((_, server)) if !server.is_empty() => server.to_owned(),
        _ => homeserver.trim().trim_end_matches('/').to_owned(),
    };
    if server.is_empty() {
        anyhow::bail!("no homeserver");
    }
    // In `https://matrix.org@evil.example` all before the @ is a user name,
    // and the server is the other one. No homeserver's address needs it.
    anyhow::ensure!(!server.contains('@'), "homeserver: an @ in the address");
    let builder = Client::builder().server_name_or_homeserver_url(&server);
    #[cfg(not(target_family = "wasm"))]
    let builder = builder.http_client(sdk_http()?);
    let client = builder.build().await.sdk().context("discovery")?;
    // Someone may type a plain http address, such as a server on their own
    // network; a server's discovery may not choose one for them.
    let typed = reqwest::Url::parse(&server)
        .ok()
        .filter(|typed| typed.has_host())
        .or_else(|| reqwest::Url::parse(&format!("https://{server}")).ok());
    let at = client.homeserver();
    anyhow::ensure!(
        typed.is_some_and(|typed| signin::may_lead_to(&typed, &at)),
        "browser sign-in: the server's address is not one you typed"
    );
    // The password still goes to a plain http server that was typed. The
    // browser sign-in does not.
    let sealed = signin::is_sealed(&at);
    let flows = client
        .matrix_auth()
        .get_login_types()
        .await
        .sdk()
        .context("login flows")?;
    use matrix_sdk::ruma::api::client::session::get_login_types::v3::LoginType;
    let homeserver = client.homeserver().to_string();
    // Only a server that says it has no OAuth is offered `m.login.sso`. One
    // whose OAuth metadata could not be read is offered neither here, and
    // `signin::begin` refuses it: its password, if it takes one, still
    // works as it did.
    let oauth = signin::oauth_page(&client).await;
    if oauth.is_err() {
        warn!("the server's sign-in metadata could not be read; not offering its web sign-in");
    }
    let sso = flows
        .flows
        .iter()
        .find_map(|f| match f {
            LoginType::Sso(found) => Some(found),
            _ => None,
        })
        // `signin::begin` takes nothing that crosses the network in the clear.
        .filter(|_| sso && sealed && matches!(oauth, Ok(None)));
    let oauth = oauth
        .ok()
        .flatten()
        .filter(|page| signin::check_page(page, &at).is_ok());
    let page = oauth.clone().or(sso.map(|_| client.homeserver()));
    Ok(LoginServer {
        password: flows
            .flows
            .iter()
            .any(|f| matches!(f, LoginType::Password(_))),
        browser: page.is_some(),
        page: page.as_ref().and_then(signin::host_of),
        providers: match sso {
            Some(sso) => sso
                .identity_providers
                .iter()
                .map(|p| {
                    let name = pins::clean_name(&p.name).unwrap_or_else(|| pins::shown_id(&p.id));
                    (p.id.clone(), name)
                })
                .collect(),
            _ => Vec::new(),
        },
        homeserver,
    })
}

impl LoomClient {
    #[cfg(test)]
    fn new(client: Client, data_dir: PathBuf) -> Self {
        Self::with_crypto_store(client, data_dir, None)
    }

    /// One /sync as the loop does it.
    #[cfg(test)]
    pub(crate) async fn sync_now(&self) {
        let sent = now_ms();
        sync_once(
            &self.client,
            &self.sync_from,
            &self.members,
            &self.sync_presence,
            Default::default(),
        )
        .await
        .unwrap();
        note_synced(&self.sync_state, &self.synced_at, sent);
    }

    #[cfg(test)]
    pub(crate) fn note_synced(&self) {
        note_synced(&self.sync_state, &self.synced_at, now_ms());
    }

    /// The last /sync was asked for this much longer ago.
    #[cfg(test)]
    pub(crate) fn age(&self, ms: u64) {
        self.synced_at
            .fetch_sub(ms, std::sync::atomic::Ordering::SeqCst);
    }

    /// The last /sync failed.
    #[cfg(test)]
    pub(crate) fn fail(&self) {
        self.sync_state.send_replace("error: no network".to_owned());
    }

    pub(crate) fn with_crypto_store(
        client: Client,
        data_dir: PathBuf,
        crypto_store: Option<Arc<matrix_sdk_base::crypto::store::DynCryptoStore>>,
    ) -> Self {
        // The SDK otherwise only reports completion, including on resumed sends.
        client.send_queue().enable_upload_progress(true);
        let incoming: Arc<Mutex<Option<String>>> = Default::default();
        let peers: Arc<Mutex<HashMap<String, matrix_sdk::ruma::OwnedUserId>>> = Default::default();
        let contacts_updates = tokio::sync::watch::channel(0u64).0;
        let drafts: drafts::Changes = tokio::sync::broadcast::channel(64).0;
        let sync_presence = SyncPresence::default();
        {
            use matrix_sdk::ruma::events::key::verification::request::ToDeviceKeyVerificationRequestEvent;
            let incoming = incoming.clone();
            client.add_event_handler(move |ev: ToDeviceKeyVerificationRequestEvent, c: Client| {
                let incoming = incoming.clone();
                async move {
                    if c.user_id() == Some(&*ev.sender) {
                        *incoming.lock().unwrap() = Some(ev.content.transaction_id.to_string());
                    }
                }
            });
        }
        {
            // Someone else asks to verify in the chat with them (#257). The
            // SDK drops requests older than ten minutes, so history does not
            // prompt. A device that cannot sign people does not prompt
            // either: the compare would end without verifying them. Nor
            // does a request from any other room: sharing a group with
            // someone must not let them put a prompt on screen.
            use matrix_sdk::ruma::events::room::message::{
                MessageType, OriginalSyncRoomMessageEvent,
            };
            let (incoming, peers) = (incoming.clone(), peers.clone());
            let on_request =
                move |ev: OriginalSyncRoomMessageEvent, room: matrix_sdk::Room, c: Client| {
                    let (incoming, peers) = (incoming.clone(), peers.clone());
                    async move {
                        if let MessageType::VerificationRequest(req) = &ev.content.msgtype
                            && c.user_id() == Some(&*req.to)
                            && c.user_id() != Some(&*ev.sender)
                            && room
                                .direct_targets()
                                .iter()
                                .any(|t| t.as_user_id() == Some(&*ev.sender))
                            && signs_people(&c).await
                        {
                            peers
                                .lock()
                                .unwrap()
                                .insert(ev.event_id.to_string(), ev.sender.clone());
                            *incoming.lock().unwrap() = Some(ev.event_id.to_string());
                        }
                    }
                };
            client.add_event_handler(on_request);
        }
        {
            use matrix_sdk::ruma::events::secret::send::ToDeviceSecretSendEvent;
            let updates = contacts_updates.clone();
            let drafts = drafts.clone();
            client.add_event_handler(move |_: ToDeviceSecretSendEvent| {
                let updates = updates.clone();
                let drafts = drafts.clone();
                async move {
                    updates.send_modify(|v| *v = v.wrapping_add(1));
                    let _ = drafts.send(None);
                }
            });
        }
        let queue_updates = client.send_queue().subscribe();
        let loom = Self {
            client,
            data_dir,
            shared_store: None,
            changes: tokio::sync::broadcast::channel(128).0,
            syncing: Default::default(),
            sync_state: tokio::sync::watch::channel("running".to_owned()).0,
            windows: windows::Windows::new(sync_presence.clone()),
            sync_presence,
            synced_at: Default::default(),
            members: Default::default(),
            sync_wake: Default::default(),
            deadlines: (SYNC_DEADLINE, PUSH_DEADLINE),
            sync_seen: Default::default(),
            ignored_here: Default::default(),
            sync_lock: Default::default(),
            sync_from: Arc::new(tokio::sync::watch::channel(None).0),
            timelines: Mutex::new(HashMap::new()),
            thread_replies_hidden: tokio::sync::watch::channel(false).0,
            threads_seen: Default::default(),
            push_settings: Default::default(),
            marked: Default::default(),
            rescued: Default::default(),
            hidden: tokio::sync::watch::channel(Default::default()).0,
            ignored: tokio::sync::watch::channel(Default::default()).0,
            ignored_loaded: Default::default(),
            ignore_lock: Default::default(),
            key_approval: Default::default(),
            incoming_verification: incoming,
            verification_peers: peers,
            verification_ends: Default::default(),
            choices: Default::default(),
            contact_store: Mutex::new(None),
            crypto_store,
            contacts_updates,
            drafts,
            history: Default::default(),
            fill: Default::default(),
            unread: Default::default(),
            resent: Default::default(),
            started_chats: Default::default(),
            joining: Default::default(),
            tasks: Mutex::new(Vec::new()),
            outbox: Default::default(),
            notices: tokio::sync::broadcast::channel(256).0,
            notice_handler: Default::default(),
            unloaded: Default::default(),
            tokens: Default::default(),
            store: None,
        };
        loom.spawn(loom.outbox.clone().run(loom.client.clone(), queue_updates));
        loom
    }

    pub(crate) fn notify_contacts_changed(&self) {
        self.contacts_updates
            .send_modify(|v| *v = v.wrapping_add(1));
        // Drafts are sealed with a key from the same place.
        let _ = self.drafts.send(None);
    }

    /// Calls `on_change` whenever remote contact data arrives over `/sync` or
    /// local verification/recovery makes contact encryption keys available.
    pub async fn subscribe_contacts_until(
        &self,
        stop: SubscriptionStop,
        on_change: impl Fn(u64) -> bool + SendOutsideWasm + SyncOutsideWasm + 'static,
    ) -> Result<()> {
        let mut rx = self.contacts_updates.subscribe();
        rx.borrow_and_update();
        self.spawn_subscription(stop, async move {
            while rx.changed().await.is_ok() {
                let version = *rx.borrow_and_update();
                if !on_change(version) {
                    break;
                }
            }
        });
        Ok(())
    }

    /// Restores the session from the record `login` returned.
    pub async fn restore(data_dir: impl AsRef<Path>, record: &str) -> Result<Self> {
        let data_dir = data_dir.as_ref().to_path_buf();
        let s: StoredSession = serde_json::from_str(record)?;
        let start = Instant::now();
        let store = disk::OpenStore::saved(&data_dir, &s.store);
        let (client, crypto_store) =
            build_client(&data_dir, &s.store, &s.homeserver, s.client_id.is_some()).await?;
        let opened = Instant::now();
        room_details::remove_declined(&client).await;
        // Restoring the session reads this device's keys.
        let holder = client.cross_process_lock_config().holder_name();
        let before = KeysBefore::look(holder, &*crypto_store).await?;
        let meta = SessionMeta {
            user_id: s.user_id.parse()?,
            device_id: s.device_id.as_str().into(),
        };
        let tokens = SessionTokens {
            access_token: s.access_token.clone(),
            refresh_token: s.refresh_token.clone(),
        };
        let keeper = match &s.client_id {
            Some(id) => {
                let keeper = signin::TokenKeeper::watch(&client, &s.store, &data_dir).await?;
                keeper.has(&s.access_token);
                signin::restore_oauth(&client, id, meta, tokens).await?;
                keeper
            }
            None => {
                client
                    .restore_session(MatrixSession { meta, tokens })
                    .await
                    .sdk()?;
                Default::default()
            }
        };
        info!(
            store_client_ms = (opened - start).as_millis() as u64,
            restore_crypto_ms = opened.elapsed().as_millis() as u64,
            "restored session"
        );
        // What a sign-in left when Loom was closed before it finished.
        #[cfg(not(target_family = "wasm"))]
        {
            let dir = data_dir.clone();
            tokio::task::spawn_blocking(move || disk::sweep(&dir));
        }
        let mut loom =
            Self::signed_in(client, data_dir, crypto_store, keeper, Some(before)).await?;
        loom.store = Some(store);
        Ok(loom)
    }

    /// The client of a session just restored or begun: the one way to it, for
    /// every kind of sign-in. Where running copies of Loom share a store it
    /// has the store's lock from here on, before anything can be sent.
    /// Sending uses this device's keys as reading does, and a copy that sent
    /// before its first sync could write its old keys over the ones another
    /// tab had made since (#333). So without the lock there is no client.
    /// A session `restored` from a store may find it in use there, so it
    /// brings what the store held before.
    async fn signed_in(
        client: Client,
        data_dir: PathBuf,
        crypto_store: Arc<matrix_sdk_base::crypto::store::DynCryptoStore>,
        tokens: signin::TokenKeeper,
        restored: Option<KeysBefore>,
    ) -> Result<Self> {
        // Only the browser shares a store between running copies of Loom:
        // elsewhere `build_client` gives it to one process, with no name.
        let holder = client
            .cross_process_lock_config()
            .holder_name()
            .map(str::to_owned);
        if let Some(holder) = &holder {
            share_store(&client, holder).await?;
        }
        if let Some(before) = restored {
            before.read_again_if_changed(&*crypto_store).await?;
            // After the lock, which must not wait for a long queue.
            outbox::Outbox::date_left(&client).await;
        }
        let shared = match holder {
            Some(holder) => Some(SharedStore::new(holder, crypto_store.clone()).await?),
            None => None,
        };
        let mut loom = Self::with_crypto_store(client, data_dir, Some(crypto_store));
        loom.shared_store = shared.map(Arc::new);
        loom.tokens = tokens;
        Ok(loom)
    }

    /// [`Self::signed_in`] for a new sign-in, whose store is kept from here
    /// on. One that fails is ended on the server too, if that can be done
    /// soon: nobody is given its record.
    async fn newly_signed_in(
        client: Client,
        data_dir: PathBuf,
        crypto_store: Arc<matrix_sdk_base::crypto::store::DynCryptoStore>,
        tokens: signin::TokenKeeper,
        store: disk::OpenStore,
    ) -> Result<Self> {
        let session = client.clone();
        match Self::signed_in(client, data_dir, crypto_store, tokens, None).await {
            Ok(mut loom) => {
                store.keep();
                loom.store = Some(store);
                Ok(loom)
            }
            Err(e) => {
                let _ = matrix_sdk_common::timeout::timeout(session.logout(), GOODBYE).await;
                Err(e)
            }
        }
    }

    /// Logs in with a JWT (Beeper's `org.matrix.login.jwt`) as a new device.
    /// Returns the session record for the app to keep and pass to `restore`.
    pub async fn login_jwt(
        data_dir: impl AsRef<Path>,
        homeserver: &str,
        jwt: &str,
        device_name: &str,
    ) -> Result<(Self, String)> {
        let mut data = serde_json::Map::new();
        data.insert("token".into(), jwt.into());
        Self::login(data_dir.as_ref(), homeserver, |c| async move {
            c.matrix_auth()
                .login_custom("org.matrix.login.jwt", data)?
                .initial_device_display_name(device_name)
                .send()
                .await
                .sdk()
                .context("org.matrix.login.jwt")
        })
        .await
    }

    /// Logs in with a Matrix ID or localpart and password as a new device.
    /// Returns the session record, as `login_jwt` does.
    pub async fn login_password(
        data_dir: impl AsRef<Path>,
        homeserver: &str,
        user: &str,
        password: &str,
        device_name: &str,
    ) -> Result<(Self, String)> {
        Self::login(data_dir.as_ref(), homeserver, |c| async move {
            c.matrix_auth()
                .login_username(user, password)
                .initial_device_display_name(device_name)
                .send()
                .await
                .sdk()
                .context("m.login.password")
        })
        .await
    }

    async fn login<F, Fut>(data_dir: &Path, homeserver: &str, send: F) -> Result<(Self, String)>
    where
        F: FnOnce(Client) -> Fut,
        Fut: Future<Output = Result<matrix_sdk::ruma::api::client::session::login::v3::Response>>,
    {
        // One sign-in at a time: a browser left waiting is given up.
        signin::cancel();
        Self::login_anew(data_dir, homeserver, send).await
    }

    /// [`Self::login`], for the end of a sign-in in the browser as well.
    async fn login_anew<F, Fut>(
        data_dir: &Path,
        homeserver: &str,
        send: F,
    ) -> Result<(Self, String)>
    where
        F: FnOnce(Client) -> Fut,
        Fut: Future<Output = Result<matrix_sdk::ruma::api::client::session::login::v3::Response>>,
    {
        // Deleted again if this fails: it outlives the client below.
        let store = disk::OpenStore::fresh(data_dir);
        let (client, crypto_store) =
            build_client(data_dir, store.name(), homeserver, false).await?;
        let resp = send(client.clone()).await?;
        let stored = StoredSession {
            homeserver: client.homeserver().to_string(),
            user_id: resp.user_id.to_string(),
            device_id: resp.device_id.to_string(),
            access_token: resp.access_token.clone(),
            refresh_token: None,
            client_id: None,
            store: store.name().to_owned(),
        };
        let record = serde_json::to_string(&stored)?;
        info!(user = %stored.user_id, device = %stored.device_id, "logged in");
        let loom = Self::newly_signed_in(
            client,
            data_dir.to_path_buf(),
            crypto_store,
            Default::default(),
            store,
        )
        .await?;
        Ok((loom, record))
    }

    /// Which saved record is this session's: its user, device and store.
    pub fn saved_as(&self) -> (String, String, String) {
        (
            self.user_id(),
            self.client
                .device_id()
                .map(|d| d.to_string())
                .unwrap_or_default(),
            self.store
                .as_ref()
                .map(|s| s.name().to_owned())
                .unwrap_or_default(),
        )
    }

    /// For a client whose account another sign-in has taken over: it never
    /// writes the saved record again, and stops.
    pub async fn replaced(&self) {
        self.tokens.retire();
        self.stop().await;
    }

    /// For a login that succeeded but is not wanted, because it was given up
    /// meanwhile or its record could not be saved. Ends the new device's
    /// session on the server if that can be done soon, and deletes its store
    /// once this client is dropped.
    pub async fn abandon(&self) {
        self.tokens.retire();
        let _ = matrix_sdk_common::timeout::timeout(self.client.logout(), GOODBYE).await;
        self.stop().await;
        if let Some(store) = &self.store {
            store.discard();
        }
    }

    pub fn user_id(&self) -> String {
        self.client
            .user_id()
            .map(|u| u.to_string())
            .unwrap_or_default()
    }

    /// This account's avatar as a `media_bytes` source: the cached one,
    /// else the server's. None is an account without a photo; a question
    /// nobody answered is an error, to be asked again (#118).
    pub async fn own_avatar(&self) -> Result<Option<String>> {
        let account = self.client.account();
        if let Ok(Some(url)) = account.get_cached_avatar_url().await {
            return Ok(avatar_source(&url));
        }
        match account.get_avatar_url().await {
            Ok(url) => Ok(url.and_then(|u| avatar_source(&u))),
            // An account that never set up a profile.
            Err(e)
                if e.as_client_api_error()
                    .is_some_and(|api| api.status_code == reqwest::StatusCode::NOT_FOUND) =>
            {
                Ok(None)
            }
            Err(e) => Err(e).sdk(),
        }
    }

    pub fn data_dir(&self) -> &Path {
        &self.data_dir
    }

    pub fn client(&self) -> &Client {
        &self.client
    }

    /// Starts the classic `/v3/sync` loop. Beeper's sliding sync only returns
    /// its Synapse rooms, not the bridged `beeper.local` ones, so Loom uses
    /// v3 everywhere. Subscribers receive a heartbeat on every successful
    /// response, including the first success after a connection loss.
    pub async fn start_sync(
        &self,
        on_state: impl Fn(String) + SendOutsideWasm + SyncOutsideWasm + 'static,
    ) -> Result<()> {
        self.observe_sync(move |state| {
            on_state(state);
            true
        })
        .await
    }

    /// Whether what the store holds is what the server had moments ago: this
    /// run's last /sync ended well and was asked for within
    /// [`SYNC_DEADLINE`]. A sync that is refused ends this at once. A server
    /// that answers with an error does not: the SDK tries again inside the
    /// same sync for many minutes and says nothing, so the age ends it. The
    /// store itself keeps what an earlier run knew and does not say how old
    /// it is (#414).
    pub(crate) fn is_current(&self) -> bool {
        current_for(&self.sync_state, &self.synced_at).is_some()
    }

    /// Emits each time [`LoomClient::is_current`] changes, also when an
    /// answer gets too old, which nothing else announces.
    pub(crate) fn currency(&self) -> impl futures_util::Stream<Item = ()> + use<> {
        let at = self.synced_at.clone();
        let state = self.sync_state.clone();
        let was = current_for(&state, &at).is_some();
        futures_util::stream::unfold(
            (state.subscribe(), state, at, was),
            |(mut states, state, at, was)| async move {
                loop {
                    let left = current_for(&state, &at).map_or(CURRENT_CHECK, |left| {
                        CURRENT_CHECK.min(left + std::time::Duration::from_millis(1))
                    });
                    tokio::select! {
                        changed = states.changed() => {
                            if changed.is_err() {
                                return None;
                            }
                        },
                        _ = sleep(left) => {},
                    }
                    let now = current_for(&state, &at).is_some();
                    if now != was {
                        return Some(((), (states, state, at, now)));
                    }
                }
            },
        )
    }

    /// Reattaching a UI isolate replaces no existing listeners and never
    /// spawns a second /sync owner. A closed FFI sink returns false.
    pub async fn observe_sync(
        &self,
        on_state: impl Fn(String) -> bool + SendOutsideWasm + SyncOutsideWasm + 'static,
    ) -> Result<()> {
        use std::sync::atomic::Ordering;
        let running = self.syncing.swap(true, Ordering::SeqCst);
        let status = self.sync_state.clone();
        if !running {
            status.send_replace("running".to_owned());
        }
        let mut states = status.subscribe();
        let initial = states.borrow_and_update().clone();
        if on_state(initial) {
            self.spawn(async move {
                while states.changed().await.is_ok() {
                    let next = states.borrow_and_update().clone();
                    if !on_state(next) {
                        break;
                    }
                }
            });
        }
        if running {
            self.sync_wake.notify_waiters();
            return Ok(());
        }
        self.check_keys_once_synced();
        let wake = self.sync_wake.clone();
        let client = self.client.clone();
        let news = self.sync_news();
        let mut queue_errors = client.send_queue().subscribe_errors();
        let mut check_queues = true;
        let outbox = self.outbox.clone();
        let lock = self.sync_lock.clone();
        let sync_from = self.sync_from.clone();
        let members = self.members.clone();
        let presence = self.sync_presence.clone();
        let synced_at = self.synced_at.clone();
        let shared = self.shared_store.clone();
        let deadline = self.deadlines.0;
        let (told, teller) = (self.sync_presence.clone(), self.client.clone());
        let run = async move {
            let settings = SyncSettings::default().timeout(std::time::Duration::from_secs(30));

            let mut backoff = 1;
            let mut reconnecting = false;
            let mut since: Option<String> = None;
            let mut refused = 0;
            let refusals = Arc::new(std::sync::atomic::AtomicU64::new(0));
            let mut session = client.subscribe_to_session_changes();
            loop {
                let conflicts = refusals.load(Ordering::Relaxed);
                let (sent, res) = {
                    let _g = lock.lock().await;
                    let before = news.before();
                    let sent = now_ms();
                    // Drop the expired request before releasing the lock.
                    // The SDK retains its last committed sync token.
                    // After a failure the server is asked to answer at once:
                    // a long poll would hide for 30 seconds that it is back.
                    let (after, settings) = if reconnecting {
                        let now = std::time::Duration::ZERO;
                        (None, settings.clone().timeout(now))
                    } else {
                        (since.as_deref(), settings.clone())
                    };
                    let res = matrix_sdk_common::timeout::timeout(
                        stale_keys::counting(
                            &refusals,
                            guarded_sync(
                                &client,
                                shared.as_deref(),
                                after,
                                &sync_from,
                                &members,
                                &presence,
                                settings,
                            ),
                        ),
                        deadline,
                    )
                    .await
                    .map_err(|_| anyhow!("sync timed out"))
                    .and_then(|response| response);
                    if res.is_err() {
                        news.recover(&client, before).await;
                    }
                    (sent, res)
                };
                // The SDK uploads keys around every /sync and only logs a
                // refusal. A store the server keeps refusing is behind it
                // for good (see [`stale_keys`]): stop asking, and leave the
                // keys where they are until the person signs in again.
                if refusals.load(Ordering::Relaxed) != conflicts {
                    refused += 1;
                } else if res.is_ok() {
                    refused = 0;
                }
                if refused >= stale_keys::STRIKES {
                    warn!("the server keeps refusing this device's one-time keys; sync stopped");
                    status.send_replace(stale_keys::STATE.to_owned());
                    break;
                }
                // The SDK says so when the server refuses the access token
                // and there is nothing to renew it with, or refuses the
                // refresh token itself. Neither comes back: asking again
                // every 30 seconds would only send a dead refresh token to
                // the server for ever (#255). A renewal that merely failed
                // to get through is not reported this way, and is retried.
                let mut ended = false;
                loop {
                    use tokio::sync::broadcast::error::TryRecvError;
                    match session.try_recv() {
                        Ok(matrix_sdk::SessionChange::UnknownToken(_)) => ended = true,
                        Ok(_) | Err(TryRecvError::Lagged(_)) => {}
                        Err(_) => break,
                    }
                }
                if ended && res.is_err() {
                    warn!("the server no longer takes this session; sync stopped");
                    status.send_replace(SIGNED_OUT.to_owned());
                    break;
                }
                match res {
                    Ok(res) => {
                        since = Some(res.next_batch.clone());
                        news.apply(&res);
                        // Recover pre-existing failures on start, then scan only
                        // after a recoverable failure or missed notifications.
                        loop {
                            use tokio::sync::broadcast::error::TryRecvError;
                            match queue_errors.try_recv() {
                                Ok(error) => check_queues |= error.is_recoverable,
                                Err(TryRecvError::Lagged(_)) => check_queues = true,
                                Err(_) => break,
                            }
                        }
                        // A network error disables only that room's queue;
                        // the server is reachable again, so resume it (same
                        // transaction IDs, so nothing is sent twice).
                        let rooms = std::mem::take(&mut check_queues);
                        outbox.resume(&client, rooms).await;
                        backoff = 1;
                        reconnecting = false;
                        note_synced(&status, &synced_at, sent);
                    }
                    Err(e) => {
                        warn!("sync: {e}");
                        status.send_replace(format!("error: {e}"));
                        tokio::select! {
                            _ = sleep(std::time::Duration::from_secs(backoff)) => {},
                            _ = wake.notified() => {},
                        }
                        backoff = (backoff * 2).min(30);
                        reconnecting = true;
                        status.send_replace(RECONNECTING.to_owned());
                    }
                }
            }
        };
        self.spawn(async move {
            tokio::select! {
                () = run => {},
                () = told.keep_told(&teller) => {},
            }
        });
        Ok(())
    }

    /// Runs one short sync when no sync loop is running, such as when a push
    /// arrives while the app is closed, so room keys and the event are known.
    pub async fn catch_up(&self) -> Result<()> {
        if self.syncing.load(std::sync::atomic::Ordering::SeqCst) {
            // An incoming push is evidence the network may be back.
            self.sync_wake.notify_waiters();
            return Ok(());
        }
        // When another sync holds the lock, waiting for it is enough: it
        // fetches the same events.
        let Ok(_g) = self.sync_lock.try_lock() else {
            drop(self.sync_lock.lock().await);
            return Ok(());
        };
        let news = self.sync_news();
        let before = news.before();
        // A headless push must not hold the shared lock indefinitely
        // when the user opens Loom during an outage.
        let response = matrix_sdk_common::timeout::timeout(
            sync_once(
                &self.client,
                &self.sync_from,
                &self.members,
                &self.sync_presence,
                SyncSettings::default().timeout(std::time::Duration::ZERO),
            ),
            self.deadlines.1,
        )
        .await
        .context("push sync timed out")
        .and_then(|response| response.sdk());
        // The loop never sees this response, and the next sync starts after
        // it: what it says is taken here or missed.
        match response {
            Ok(response) => {
                news.apply(&response);
                Ok(())
            }
            Err(e) => {
                news.recover(&self.client, before).await;
                Err(e)
            }
        }
    }

    fn sync_news(&self) -> SyncNews {
        SyncNews {
            changes: self.changes.clone(),
            hidden: self.hidden.clone(),
            ignored: self.ignored.clone(),
            contacts_updates: self.contacts_updates.clone(),
            drafts: self.drafts.clone(),
            seen: self.sync_seen.clone(),
            ignored_here: self.ignored_here.clone(),
        }
    }

    fn spawn(&self, fut: impl Future<Output = ()> + SendOutsideWasm + 'static) {
        #[cfg(not(target_family = "wasm"))]
        let task = runtime().spawn(fut);
        #[cfg(target_family = "wasm")]
        let task = matrix_sdk_common::executor::spawn(fut);
        let mut tasks = self.tasks.lock().unwrap();
        tasks.retain(|task| !task.is_finished());
        tasks.push(task);
    }

    fn spawn_subscription(
        &self,
        stop: SubscriptionStop,
        run: impl Future<Output = ()> + SendOutsideWasm + 'static,
    ) {
        self.spawn(async move {
            tokio::select! {
                biased;
                () = stop.cancelled() => {},
                () = run => {},
            }
        });
    }

    /// Calls `on_rooms` with every room joined, invited to or asked to join,
    /// newest activity first, now and when the list changes.
    pub async fn subscribe_rooms(
        &self,
        on_rooms: impl Fn(Vec<RoomSummary>) + SendOutsideWasm + SyncOutsideWasm + 'static,
    ) -> Result<()> {
        self.subscribe_rooms_until(Default::default(), move |rows| {
            on_rooms(rows);
            true
        })
        .await
    }

    /// Stop on the first rejected snapshot (e.g. a closed Dart port).
    pub async fn subscribe_rooms_until(
        &self,
        stop: SubscriptionStop,
        on_rooms: impl Fn(Vec<RoomSummary>) -> bool + SendOutsideWasm + SyncOutsideWasm + 'static,
    ) -> Result<()> {
        let client = self.client.clone();
        let mut changes = self.changes.subscribe();
        let mut notable = client.room_info_notable_update_receiver();
        self.show_ignored().await;
        let mut ignored = self.ignored.subscribe();
        self.load_hidden().await;
        let mut hidden_changes = self.hidden.subscribe();
        let fill = self.fill.clone();
        let unread = self.unread.clone();
        let sync_from = self.sync_from.clone();
        // Rooms whose row has just lost its preview: nobody else would ask
        // for one soon.
        let (lose, lost) = tokio::sync::mpsc::unbounded_channel::<matrix_sdk::Room>();
        let previews = self.previews();
        let state = self.sync_state.clone();
        let synced_at = self.synced_at.clone();
        self.spawn_subscription(stop.clone(), async move {
            let lost = futures_util::stream::unfold(lost, |mut lost| async {
                Some((lost.recv().await?, lost))
            });
            let slots = tokio::sync::Semaphore::new(FILL_CONCURRENCY);
            let (previews, state, synced_at, slots) = (&previews, &state, &synced_at, &slots);
            lost.for_each_concurrent(None, |room| async move {
                let fill = async || {
                    let _slot = slots.acquire().await;
                    let _ = previews.fill(&room).await;
                };
                fill().await;
                if !previews.failed(room.room_id()) {
                    return;
                }
                // Once more after a sync asked for later went well, and then
                // no more by itself. Waiting takes no other room's turn.
                let failed = now_ms();
                let back = |s: &String| {
                    s == "synced" && synced_at.load(std::sync::atomic::Ordering::SeqCst) >= failed
                };
                if state.subscribe().wait_for(back).await.is_ok() && previews.failed(room.room_id())
                {
                    let id = room.room_id();
                    previews.fill.lock().unwrap().failed_at.remove(id);
                    fill().await;
                }
            })
            .await;
        });
        self.spawn_subscription(stop, async move {
            use matrix_sdk_base::RoomInfoNotableUpdateReasons as R;
            let started = Instant::now();
            let mut first = true;
            // Summarizing a room reads its state, tags, m.direct and members
            // from the store: dozens of IndexedDB round trips on the web,
            // each through the page's only thread. Redoing every room on
            // every sync pinned the page for seconds when a backlog of syncs
            // arrived, such as on returning to a background tab (#100). Only
            // rooms a change touched are summarized again; a full pass runs
            // first, on global account data, and every few minutes so
            // time-based rules (archiving quiet rooms) catch up.
            // Cache successful latest-event registrations with their rows.
            let mut rows: HashMap<OwnedRoomId, (RoomSummary, Previewed, bool)> = HashMap::new();
            let mut full_at = started;
            let mut stale = Stale { all: true, ..Default::default() };
            let mut spaces = Spaces::default();
            loop {
                let Stale { all, rooms: mut touched, rewritten, gapped, unsure } = std::mem::take(&mut stale);
                if all {
                    full_at = Instant::now();
                    spaces = Spaces::read(&client).await;
                } else {
                    // A space that changed (renamed, a room added or
                    // dropped, left) changes the rows of the rooms in it,
                    // not its own. Only that space is read again, and only
                    // the Matrix rooms whose space is now another are
                    // summarized again: a bridge adds every new portal to
                    // its per-account space, and redoing every room for
                    // each one would bring #100 back.
                    let changed: Vec<_> = touched
                        .iter()
                        .filter(|id| {
                            spaces.has(id) || client.get_room(id).is_some_and(|r| r.is_space())
                        })
                        .cloned()
                        .collect();
                    if !changed.is_empty() {
                        // What the rows were made from: the space's name,
                        // and whether others are in it (#42).
                        let before: Vec<_> = rows
                            .iter()
                            .filter(|(_, (row, ..))| names_its_space(row))
                            .map(|(id, _)| (id.clone(), spaces.of(id), spaces.shares(id)))
                            .collect();
                        spaces.refresh(&client, &changed).await;
                        touched.extend(
                            before
                                .into_iter()
                                .filter(|(id, name, shared)| {
                                    *name != spaces.of(id) || *shared != spaces.shares(id)
                                })
                                .map(|(id, ..)| id),
                        );
                    }
                }
                let latest = client.latest_events().await;
                let accounts = bridge_accounts(&client).await;
                // An ignored person's message never names a row (#252).
                let muted = ignored.borrow_and_update().clone();
                let hidden = hidden_changes.borrow_and_update().clone();
                let rooms = client
                    .joined_rooms()
                    .into_iter()
                    .chain(client.invited_rooms())
                    .chain(client.rooms_filtered(matrix_sdk_base::RoomStateFilter::KNOCKED));
                // Overlap store round trips without queuing the whole inbox
                // on IndexedDB. The final sort is independent of read order.
                let mut previous = std::mem::take(&mut rows);
                let reads = futures_util::stream::iter(rooms).map(|room| {
                    let id = room.room_id().to_owned();
                    let cached = previous.remove(&id);
                    let listening = cached.as_ref().is_some_and(|(.., active)| *active);
                    let missed = unsure || gapped.contains(&id);
                    let had = cached.as_ref().is_some_and(|(row, ..)| {
                        row.last_message.is_some() && !row.invite
                    });
                    let fresh = !all && !touched.contains(&id);
                    let (accounts, muted, hidden) = (&accounts, &muted, &hidden);
                    let (spaces, unread, rewritten) = (&spaces, &unread, &rewritten);
                    async move {
                        let listening = listening
                            || match latest {
                                Some(latest) => {
                                    let heard = matches!(latest.listen_to_room(&id).await, Ok(true));
                                    if heard {
                                        date_invite(&room).await;
                                    }
                                    heard
                                }
                                None => false,
                            };
                        let (row, of) = match cached {
                            Some((row, of, _)) if fresh => (row, of),
                            before => {
                                let before = before.as_ref().filter(|_| !missed);
                                let before = before.map(|(row, of, _)| Before { row, of, rewritten });
                                summarize_in(&room, accounts, spaces, muted, hidden, unread, before)
                                    .await
                            }
                        };
                        (room, row, of, listening, had)
                    }
                });
                let mut out = Vec::new();
                let mut reads = reads.buffer_unordered(8);
                let mut losses = Vec::new();
                while let Some((room, mut row, of, listening, had)) = reads.next().await {
                    let id = room.room_id().to_owned();
                    rows.insert(id.clone(), (row.clone(), of, listening));
                    // A fill that failed or timed out touches no room, so
                    // this is read on every pass, not cached with the row.
                    if row.last_message.is_some() {
                        fill.lock().unwrap().lost.remove(&id);
                    } else if (had || gapped.contains(&id))
                        && !row.invite
                        && fill.lock().unwrap().lost.insert(id.clone())
                    {
                        losses.push(room);
                    }
                    row.preview_settled |= fill.lock().unwrap().tried(&id);
                    // An ignored person's invite asks for no answer (#252).
                    if row.inviter.as_ref().is_some_and(|by| muted.contains(by)) {
                        continue;
                    }
                    out.push(row);
                }
                let favourites = client
                    .account()
                    .account_data_raw(FAVOURITES_ORDER.into())
                    .await
                    .ok()
                    .flatten()
                    .and_then(|raw| raw.deserialize_as::<serde_json::Value>().ok());
                apply_favourites_order(&mut out, favourites.as_ref());
                // Newest message first, by the time each row shows. Ranking
                // by homeserver sequence put rows out of time order wherever
                // a room's sequence and timestamp disagreed (backfilled or
                // late-bridged history), so it only breaks ties now.
                out.sort_by(|a, b| {
                    b.last_ts
                        .cmp(&a.last_ts)
                        .then_with(|| b.order.cmp(&a.order))
                        .then_with(|| a.id.cmp(&b.id))
                });
                if first && !out.is_empty() {
                    first = false;
                    info!(
                        rooms = out.len(),
                        ms = started.elapsed().as_millis() as u64,
                        "first room list"
                    );
                }
                if !on_rooms(out) {
                    break;
                }
                for room in losses {
                    let _ = lose.send(room);
                }
                use tokio::sync::broadcast::error::{RecvError, TryRecvError};
                loop {
                    tokio::select! {
                        update = changes.recv() => match update {
                            Ok(s) => stale.add(s),
                            Err(RecvError::Lagged(_)) => stale.missed(),
                            Err(RecvError::Closed) => return,
                        },
                        update = notable.recv() => match update {
                            Ok(u) => {
                                stale.rooms.insert(u.room_id);
                                if !u.reasons.intersects(R::LATEST_EVENT | R::READ_RECEIPT | R::UNREAD_MARKER)
                                    && full_at.elapsed() < FULL_REFRESH {
                                    continue;
                                }
                                sleep(std::time::Duration::from_millis(300)).await;
                            }
                            Err(RecvError::Lagged(_)) => stale.all = true,
                            Err(RecvError::Closed) => return,
                        },
                        // The ignore list changed, here or on another device.
                        changed = ignored.changed() => match changed {
                            Ok(()) => stale.all = true,
                            Err(_) => return,
                        },
                        // A message was deleted for this account only.
                        changed = hidden_changes.changed() => match changed {
                            Ok(()) => stale.all = true,
                            Err(_) => return,
                        },
                        () = sleep(FULL_REFRESH.saturating_sub(full_at.elapsed())) => stale.all = true,
                    }
                    break;
                }
                // The SDK reports rooms one at a time while it applies a
                // response. Refreshing then repeats the pass and competes
                // with the sync for the store and, on the web, the thread.
                // An empty list does not wait: the rooms are saved well
                // before the event cache has them, and showing them comes
                // first.
                if !rows.is_empty() && response_applied(&client, &sync_from).await {
                    // The sync loop reports the same rooms, and any account
                    // data, right after. Its key requests can come first and
                    // take long, so do not wait for it beyond the debounce.
                    tokio::select! {
                        update = changes.recv() => match update {
                            Ok(s) => stale.add(s),
                            Err(RecvError::Lagged(_)) => stale.missed(),
                            Err(RecvError::Closed) => return,
                        },
                        () = sleep(std::time::Duration::from_millis(300)) => {},
                    }
                }
                loop {
                    match notable.try_recv() {
                        Ok(u) => { stale.rooms.insert(u.room_id); }
                        Err(TryRecvError::Lagged(_)) => stale.all = true,
                        Err(_) => break,
                    }
                }
                loop {
                    match changes.try_recv() {
                        Ok(s) => stale.add(s),
                        Err(TryRecvError::Lagged(_)) => stale.missed(),
                        Err(_) => break,
                    }
                }
                stale.all |= full_at.elapsed() >= FULL_REFRESH;
            }
        });
        Ok(())
    }

    /// Fetches a room's newest events once when it has no preview. See
    /// [`Previews::fill`].
    pub async fn fill_preview(&self, room_id: &str) -> Result<()> {
        self.previews().fill(&self.room(room_id)?).await
    }

    fn previews(&self) -> Previews {
        Previews {
            client: self.client.clone(),
            fill: self.fill.clone(),
            unread: self.unread.clone(),
            changes: self.changes.clone(),
            rescued: self.rescued.clone(),
            ignored: self.ignored.clone(),
            hidden: self.hidden.clone(),
        }
    }

    /// Fills the preview of every joined room that has none,
    /// [`FILL_CONCURRENCY`] rooms at a time, including rooms that arrive
    /// while it runs. Progress is a hint for the room list: the list is
    /// usable throughout.
    pub async fn fill_previews(&self) {
        // Foreground refresh wakes an offline loop without interrupting
        // decryption, starting another sync, or replaying user actions.
        self.sync_wake.notify_waiters();
        {
            // One run at a time; a call during a run (more rooms arrived)
            // makes it go round again.
            let mut f = self.fill.lock().unwrap();
            if f.running {
                f.again = true;
                return;
            }
            f.running = true;
            f.started.get_or_insert_with(Instant::now);
        }
        self.show_ignored().await;
        self.load_hidden().await;
        loop {
            let mut todo = Vec::new();
            let ignores = self.fill.lock().unwrap().ignores(&self.ignored);
            let muted = self.ignored.borrow().clone();
            let hidden = self.hidden.borrow().clone();
            for room in self.client.joined_rooms() {
                let may = |old| {
                    let fill = self.fill.lock().unwrap();
                    fill.can_fetch(room.room_id(), old, ignores)
                };
                if room.is_space() || !may(true) {
                    continue;
                }
                let old = unread_is_old(&room, &muted, &self.unread).await;
                // A local bridge's room has no timeline to fetch, but its
                // members still name it.
                if may(old)
                    && (local_bridge(room.room_id()).is_none()
                        && (old || !has_preview(&room, &muted, &hidden).await)
                        || is_alone(&room) && !room.are_members_synced())
                {
                    todo.push(room.room_id().to_string());
                }
            }
            self.fill.lock().unwrap().total += todo.len() as u32;
            futures_util::stream::iter(todo)
                .for_each_concurrent(FILL_CONCURRENCY, |id| async move {
                    let _ = self.fill_preview(&id).await;
                    self.fill.lock().unwrap().done += 1;
                })
                .await;
            let mut f = self.fill.lock().unwrap();
            if !std::mem::take(&mut f.again) {
                f.running = false;
                info!(
                    rooms = f.total,
                    timed_out = f.timed_out.len(),
                    ms = f
                        .started
                        .map(|s| s.elapsed().as_millis() as u64)
                        .unwrap_or_default(),
                    "preview fill done"
                );
                return;
            }
        }
    }

    /// Preview fill progress: rooms done, rooms to fill, milliseconds since
    /// it started, and the rooms still pending after [`FILL_STALE`] or given
    /// up on, for `?debug=1`.
    pub fn fill_progress(&self) -> FillProgress {
        let f = self.fill.lock().unwrap();
        FillProgress {
            done: f.done,
            total: f.total,
            ms: f
                .started
                .map(|s| s.elapsed().as_millis() as u64)
                .unwrap_or_default(),
            stale: f
                .pending
                .iter()
                .filter(|(_, t)| t.elapsed() >= FILL_STALE)
                .map(|(id, _)| id.to_string())
                .collect(),
            timed_out: f.timed_out.clone(),
        }
    }

    fn room(&self, room_id: &str) -> Result<matrix_sdk::Room> {
        let id: OwnedRoomId = room_id.parse()?;
        self.client
            .get_room(&id)
            .ok_or_else(|| anyhow!("unknown room {room_id}"))
    }

    async fn timeline(&self, room_id: &str) -> Result<Arc<Timeline>> {
        self.timeline_at(room_id, None).await
    }

    /// The timeline of a room, or of the thread of `root` in it.
    pub(crate) async fn timeline_at(
        &self,
        room_id: &str,
        root: Option<matrix_sdk::ruma::OwnedEventId>,
    ) -> Result<Arc<Timeline>> {
        let room = self.room(room_id)?;
        let key = (room.room_id().to_owned(), root.clone());
        // Serialize creation per room without locking other rooms during I/O.
        // Keep a small warm cache, never evicting active subscriptions.
        let cell = {
            let mut cache = self.timelines.lock().unwrap();
            if cache.len() >= 16 && !cache.contains_key(&key) {
                cache.retain(|_, cell| {
                    Arc::strong_count(cell) > 1
                        || cell.get().is_some_and(|tl| Arc::strong_count(tl) > 1)
                });
            }
            cache.entry(key).or_default().clone()
        };
        cell.get_or_try_init(|| async {
            let builder = room.timeline_builder().event_filter(timeline_event_filter);
            match root {
                Some(root) => threads::focused(builder, root),
                None => builder,
            }
            .build()
            .await
            .sdk()
            .map(Arc::new)
        })
        .await
        .cloned()
    }

    /// Calls `on_items` with the full timeline (oldest first) on every change.
    /// A thread loads its newest replies by itself; its root comes with the
    /// oldest of them.
    pub async fn subscribe_timeline(
        &self,
        view: impl Into<ChatView<'_>>,
        on_items: impl Fn(Vec<TimelineEntry>) + SendOutsideWasm + SyncOutsideWasm + 'static,
    ) -> Result<()> {
        self.subscribe_timeline_until(view, Default::default(), move |items| {
            on_items(items);
            true
        })
        .await
    }

    /// Like subscribe_timeline, but the consumer can close the subscription.
    pub async fn subscribe_timeline_until(
        &self,
        view: impl Into<ChatView<'_>>,
        stop: SubscriptionStop,
        on_items: impl Fn(Vec<TimelineEntry>) -> bool + SendOutsideWasm + SyncOutsideWasm + 'static,
    ) -> Result<()> {
        tokio::select! {
            biased;
            () = stop.cancelled() => Ok(()),
            result = self.open_timeline(view.into(), stop.clone(), on_items) => result,
        }
    }

    async fn open_timeline(
        &self,
        view: ChatView<'_>,
        stop: SubscriptionStop,
        on_items: impl Fn(Vec<TimelineEntry>) -> bool + SendOutsideWasm + SyncOutsideWasm + 'static,
    ) -> Result<()> {
        let root = self.thread_root(view).await?;
        let tl = self.timeline_at(view.room, root.clone()).await?;
        let room = self.room(view.room)?;
        let (mut items, stream) = tl.subscribe().await;
        // A thread also shows what only its room's timeline has of it.
        let chat = match &root {
            Some(root) => Some((self.timeline(view.room).await?, root.clone())),
            None => None,
        };
        let chat_stream = match &chat {
            Some((chat, _)) => chat.subscribe().await.1.left_stream(),
            None => futures_util::stream::pending().right_stream(),
        };
        let mut all = threads::shown_items(&items, chat.as_ref()).await;
        let sync_state = self.sync_state.clone();
        let mut fetched = std::collections::HashSet::new();
        let mut chat_fetched = std::collections::HashSet::new();
        let me = self.client.user_id().map(ToOwned::to_owned);
        let mut replies = futures_util::stream::FuturesUnordered::new();
        self.load_hidden().await;
        let mut hidden_changes = self.hidden.subscribe();
        let hidden = self.hidden.clone();
        self.show_ignored().await;
        let mut ignored_changes = self.ignored.subscribe();
        let ignored = self.ignored.clone();
        let mut hiding_changes = self.thread_replies_hidden.subscribe();
        let choices = self.choices.clone();
        let mut choice_changes = choices.changes();
        let hiding = self.thread_replies_hidden.clone();
        let threads_seen = self.threads_seen.clone();
        // MSS events are not timeline items; the room's event cache has them
        // and wakes this task when one arrives.
        let bots = bridge_bots(&room).await;
        let cache = self
            .client
            .event_cache()
            .context("event cache")?
            .room(room.room_id())
            .await
            .sdk()?;
        let (events, mut updates) = cache.0.subscribe().await.sdk()?;
        let events =
            threads::with_thread(&self.client, room.room_id(), root.as_deref(), events).await;
        let me_str = me.as_ref().map(|m| m.to_string()).unwrap_or_default();
        let bridged = Bridged::new(&me_str, &bots, &events)
            .with_receipts(author_receipts(&room, &all, me.as_deref(), root.as_ref()).await);
        // Answers and hangups are not timeline items either.
        let calls = Calls::new(&events);
        let polls = choices.on(polls_of(&room, &events).await, &events);
        let snapshot = shown(
            all.iter()
                .filter_map(|i| entry(i, &all, me.as_deref(), &bridged, &calls, &polls)),
            &hidden.borrow(),
            &ignored.borrow(),
            &me_str,
        );
        let folding = match root {
            Some(_) => None,
            None => Some(threads::folding(&room, &hiding, &all).await),
        };
        let snapshot = threads::fold(
            snapshot,
            &all,
            &events,
            &polls,
            (&hidden.borrow(), &ignored.borrow()),
            &threads_seen,
            folding.as_ref(),
        );
        if !on_items(snapshot) {
            return Ok(());
        }
        rescue_sessions(
            &self.client,
            &self.rescued,
            room.room_id(),
            bridged.encrypted_sessions,
        )
        .await;
        let (client, rescued, room_id) = (
            self.client.clone(),
            self.rescued.clone(),
            room.room_id().to_owned(),
        );
        self.spawn_subscription(stop, async move {
            let _keep = cache.1;
            replies.extend(fetch_replies(&tl, &items, &mut fetched));
            futures_util::pin_mut!(stream, chat_stream);
            // The thread's first page, once it turns out to be needed.
            let mut opening = futures_util::stream::FuturesUnordered::new();
            let mut opened = false;
            // What was newest in the thread when a sync left some of the room
            // out. The next reply comes with the way to what is missing.
            let mut left_out = None;
            let mut cache_open = true;
            let mut ended = false;
            while !ended {
                let newest = threads::newest_received(&items);
                if let Some((chat, root)) = &chat {
                    let lacking = threads::from_chat(&all);
                    replies.extend(fetch_replies(chat, &lacking, &mut chat_fetched));
                    let behind = left_out.as_ref().is_some_and(|was| *was != newest);
                    if (behind || !opened) && !threads::has_root(chat, root).await {
                        opened = true;
                        if behind {
                            left_out = None;
                        }
                        let sync = sync_state.subscribe();
                        opening.push(threads::first_page(tl.clone(), root.clone(), sync));
                    }
                }
                // A page or a sync wakes this several times in a row, the
                // event cache before the timeline's diffs. Every snapshot
                // rebuilds the whole conversation, so one goes out per burst
                // (#100).
                let mut window = None;
                loop {
                    let quiet = async {
                        match &mut window {
                            Some(w) => w.await,
                            None => std::future::pending().await,
                        }
                    };
                    tokio::select! {
                        diffs = stream.next() => {
                            let Some(diffs) = diffs else { ended = true; break };
                            for d in diffs {
                                d.apply(&mut items);
                            }
                        }
                        update = updates.recv(), if cache_open => {
                            use tokio::sync::broadcast::error::RecvError;
                            if matches!(update, Err(RecvError::Closed)) {
                                cache_open = false;
                            }
                            if threads::left_some_out(&update) {
                                left_out = Some(newest.clone());
                            }
                        }
                        result = hidden_changes.changed() => if result.is_err() { return; },
                        result = ignored_changes.changed() => if result.is_err() { return; },
                        result = hiding_changes.changed() => if result.is_err() { return; },
                        result = choice_changes.changed() => if result.is_err() { return; },
                        Some(_) = chat_stream.next() => {}
                        _ = opening.next(), if !opening.is_empty() => continue,
                        _ = replies.next(), if !replies.is_empty() => continue,
                        () = quiet => break,
                    }
                    window.get_or_insert_with(|| {
                        Box::pin(sleep(std::time::Duration::from_millis(30)))
                    });
                }
                if ended && window.is_none() {
                    break;
                }
                replies.extend(fetch_replies(&tl, &items, &mut fetched));
                all = threads::shown_items(&items, chat.as_ref()).await;
                let events = cache.0.events().await.unwrap_or_default();
                let events = threads::with_thread(&client, &room_id, root.as_deref(), events).await;
                let bridged = Bridged::new(&me_str, &bots, &events).with_receipts(
                    author_receipts(&room, &all, me.as_deref(), root.as_ref()).await,
                );
                let calls = Calls::new(&events);
                let polls = choices.on(polls_of(&room, &events).await, &events);
                let snapshot = shown(
                    all.iter()
                        .filter_map(|i| entry(i, &all, me.as_deref(), &bridged, &calls, &polls)),
                    &hidden.borrow(),
                    &ignored.borrow(),
                    &me_str,
                );
                let folding = match root {
                    Some(_) => None,
                    None => Some(threads::folding(&room, &hiding, &all).await),
                };
                let snapshot = threads::fold(
                    snapshot,
                    &all,
                    &events,
                    &polls,
                    (&hidden.borrow(), &ignored.borrow()),
                    &threads_seen,
                    folding.as_ref(),
                );
                if !on_items(snapshot) {
                    break;
                }
                rescue_sessions(&client, &rescued, &room_id, bridged.encrypted_sessions).await;
            }
        });
        Ok(())
    }

    /// Calls `on_typing` with the people typing in the room
    /// (never this account), now and on every change, until it returns
    /// false, which drops the SDK's typing handler.
    pub async fn subscribe_typing(
        &self,
        room_id: &str,
        on_typing: impl Fn(Vec<Typer>) -> bool + SendOutsideWasm + SyncOutsideWasm + 'static,
    ) -> Result<()> {
        let room = self.room(room_id)?;
        let (guard, mut rx) = room.subscribe_to_typing_notifications();
        if !on_typing(Vec::new()) {
            return Ok(());
        }
        self.show_ignored().await;
        let ignored = self.ignored.clone();
        self.spawn(async move {
            let _guard = guard;
            loop {
                let mut ids = match rx.recv().await {
                    Ok(ids) => ids,
                    Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => continue,
                    Err(_) => break,
                };
                // An ignored person is not shown typing (#252).
                ids.retain(|id| !ignored.borrow().contains(id.as_str()));
                let mut typers = Vec::new();
                for id in ids {
                    let member = room.get_member_no_sync(&id).await.ok().flatten();
                    typers.push(Typer {
                        user_id: id.to_string(),
                        name: member
                            .as_ref()
                            .and_then(|m| m.display_name())
                            .and_then(clean_name)
                            .unwrap_or_else(|| shown_localpart(id.as_str())),
                        avatar: member.and_then(|m| m.avatar_url().and_then(avatar_source)),
                    });
                }
                if !on_typing(typers) {
                    break;
                }
            }
        });
        Ok(())
    }

    /// Whether text sent to this room may carry formatting (#402). On a
    /// network without any, such as SMS, the text goes out exactly as typed.
    pub(crate) async fn formatting(&self, room_id: &str) -> bool {
        match self.room(room_id) {
            Ok(room) => features(&room).await.formatting,
            Err(_) => true,
        }
    }

    /// Whether `body` sent to this room may call on everyone in it (#239).
    /// Only text carrying the "@room" link is worth asking the room about,
    /// and where the answer can't be had the text calls on no one.
    pub(crate) async fn may_call_room(&self, room_id: &str, body: &str) -> bool {
        body.contains("](https://matrix.to/#/@room)")
            && self.can_mention_room(room_id).await.unwrap_or(false)
    }

    /// The relation of a new message in the view: none in a chat.
    async fn relation_in(
        &self,
        view: ChatView<'_>,
    ) -> Result<Option<Relation<RoomMessageEventContentWithoutRelation>>> {
        let Some(root) = self.thread_root(view).await? else {
            return Ok(None);
        };
        let items = self.items_in(view.room, Some(&root)).await?;
        Ok(Some(Relation::Thread(threads::new_reply(&items, root))))
    }

    /// What was typed, as the new message it makes in this room. Text that
    /// begins "/me " is an action (`m.emote`) in a Matrix room (#260). No
    /// bridge is known to carry one, so there it goes out as typed.
    pub(crate) async fn typed_message(
        &self,
        room_id: &str,
        body: &str,
    ) -> RoomMessageEventContentWithoutRelation {
        let formatting = self.formatting(room_id).await;
        let call_room = self.may_call_room(room_id, body).await;
        if let Some(action) = body.strip_prefix("/me ").map(str::trim_start)
            && !action.is_empty()
            && let Ok(room) = self.room(room_id)
            && !has_bridge(&room).await
        {
            return as_emote(text_message(action, formatting, call_room));
        }
        text_message(body, formatting, call_room)
    }

    pub async fn send_text(&self, view: impl Into<ChatView<'_>>, body: &str) -> Result<()> {
        let view = view.into();
        let content = self.typed_message(view.room, body).await;
        let relation = self.relation_in(view).await?;
        self.timeline(view.room)
            .await?
            .send(content.with_relation(relation).into())
            .await
            .sdk()?;
        Ok(())
    }

    /// The people who can be @mentioned in a room (#140): its joined
    /// members other than this account, the bridge's bots and this account's
    /// own bridged ghost, by name. Loads the full member list once.
    pub async fn mention_candidates(&self, room_id: &str) -> Result<Vec<Typer>> {
        let room = self.room(room_id)?;
        if !room.are_members_synced() {
            room.sync_members().await.sdk()?;
        }
        let accounts = bridge_accounts(&self.client).await;
        let roster = Roster::default();
        let bridge = bridge_info(&room, &accounts, &roster).await;
        let mut people = joined_people(&room, &bridge.excluded, &roster).await;
        people.sort_by_key(|p| p.name.to_lowercase());
        Ok(people)
    }

    /// Everyone joined to the room by the name they gave themselves in it,
    /// with this account and the bridge's bots: who a mention in a message
    /// names (#239). Someone without a name has their Matrix ID.
    ///
    /// Out of reach of the server it is the members already known here.
    pub async fn room_people(&self, room_id: &str) -> Result<Vec<Typer>> {
        let room = self.room(room_id)?;
        if !room.are_members_synced()
            && let Err(e) = room.sync_members().await
        {
            warn!(room = %room.room_id(), "members: {e}");
        }
        Ok(Roster::default()
            .members(&room)
            .await
            .iter()
            .filter_map(|m| joined_person(m, shown_id))
            .collect())
    }

    /// Whether this account may call on the whole room with "@room" (#239):
    /// a Matrix group whose power levels let it. A chat of two has no one
    /// else to call, and a bridged network is not known to carry it. Nor is
    /// it offered while it is not known how many are here.
    pub async fn can_mention_room(&self, room_id: &str) -> Result<bool> {
        let room = self.room(room_id)?;
        let roster = Roster::default();
        let group = roster.count(&room).await.is_some_and(|n| n.joined > 2);
        if !group || room.is_direct().await.unwrap_or(false) {
            return Ok(false);
        }
        let accounts = bridge_accounts(&self.client).await;
        if bridge_info(&room, &accounts, &roster).await.network != "matrix" {
            return Ok(false);
        }
        let levels = room.power_levels().await.sdk()?;
        Ok(levels.user_can_trigger_room_notification(room.own_user_id()))
    }

    /// Sends an m.location message; `geo_uri` is an RFC 5870 `geo:` URI.
    pub async fn send_location(
        &self,
        view: impl Into<ChatView<'_>>,
        body: &str,
        geo_uri: &str,
    ) -> Result<()> {
        use matrix_sdk::ruma::events::room::message::{LocationMessageEventContent, MessageType};
        let content = LocationMessageEventContent::new(body.to_owned(), geo_uri.to_owned());
        let view = view.into();
        let mut content = RoomMessageEventContent::new(MessageType::Location(content));
        content.relates_to = self.relation_in(view).await?;
        self.timeline(view.room)
            .await?
            .send(content.into())
            .await
            .sdk()?;
        Ok(())
    }

    /// Starts a poll (#237): `answers` in order, of which a person may choose
    /// up to `max_selections`. One that is not `disclosed` keeps its results
    /// until it ends. One the chat's network would refuse is not sent.
    pub async fn send_poll(
        &self,
        view: impl Into<ChatView<'_>>,
        question: &str,
        answers: &[String],
        max_selections: u32,
        disclosed: bool,
    ) -> Result<()> {
        use matrix_sdk::ruma::events::room::message::RelationWithoutReplacement;
        let view = view.into();
        // A bridge says that it refused one only once it is sent.
        let limits = features(&self.room(view.room)?).await;
        let mut poll = polls::new_poll(question, answers, max_selections, disclosed, &limits)?;
        poll.relates_to = match self.relation_in(view).await? {
            Some(Relation::Thread(thread)) => Some(RelationWithoutReplacement::Thread(thread)),
            _ => None,
        };
        let content =
            matrix_sdk::ruma::events::AnyMessageLikeEventContent::UnstablePollStart(poll.into());
        self.timeline(view.room).await?.send(content).await.sdk()?;
        Ok(())
    }

    /// Unlocks secret storage with the recovery key: imports cross-signing
    /// keys and the key backup, so history from other devices decrypts.
    pub async fn recover(&self, recovery_key: &str) -> Result<()> {
        self.client
            .encryption()
            .wait_for_e2ee_initialization_tasks()
            .await;
        // Beeper displays recovery keys as dash-separated groups.
        let key = recovery_key.trim().replace('-', " ");
        self.client
            .encryption()
            .recovery()
            .recover(&key)
            .await
            .sdk()?;
        self.check_unlocked_keys().await;
        let _ = self.unlock_contacts(&key).await;
        self.notify_contacts_changed();
        // Events that failed to decrypt before now never ask the backup again.
        let (client, rescued, history) = (
            self.client.clone(),
            self.rescued.clone(),
            self.history.clone(),
        );
        self.spawn(async move {
            let Some(ec) = client.event_cache() else {
                return;
            };
            let rooms = client.joined_rooms();
            let total = rooms.len() as u32;
            for (i, room) in rooms.iter().enumerate() {
                *history.lock().unwrap() = Some((i as u32, total));
                if let Ok((cache, _drop)) = ec.room(room.room_id()).await
                    && let Ok(events) = cache.events().await
                {
                    rescue_utds(&client, &rescued, room.room_id(), &events).await;
                }
            }
            *history.lock().unwrap() = None;
        });
        Ok(())
    }

    /// (chats done, total) while recovery decrypts history; None when idle.
    pub fn history_progress(&self) -> Option<(u32, u32)> {
        *self.history.lock().unwrap()
    }

    /// Turns encryption on for an account nobody has set it up for: makes
    /// the cross-signing keys (when the account has none), a key backup and
    /// a recovery key that unlocks both from another device (#257).
    pub async fn setup_recovery(&self, password: Option<&str>) -> Result<RecoverySetup> {
        self.set_up_recovery(password, false).await
    }

    /// [`Self::setup_recovery`], once the person says they approved the keys
    /// on the page it named. Names a page again when the server has not had
    /// their approval.
    pub async fn setup_recovery_approved(&self) -> Result<RecoverySetup> {
        self.set_up_recovery(None, true).await
    }

    async fn set_up_recovery(
        &self,
        password: Option<&str>,
        approved: bool,
    ) -> Result<RecoverySetup> {
        use matrix_sdk::encryption::recovery::RecoveryError;
        use matrix_sdk::ruma::api::client::uiaa;
        let mut approval = self.key_approval.lock().await;
        let enc = self.client.encryption();
        enc.wait_for_e2ee_initialization_tasks().await;
        // Recovery cannot be made over another app's backup. Find that out
        // before making keys, so an account sent to its own recovery key is
        // left as it was.
        if !enc.backups().are_enabled().await
            && enc.backups().fetch_exists_on_server().await.sdk()?
        {
            return Ok(RecoverySetup::Exists);
        }
        // The SDK stores new keys before it uploads them, so keys in the
        // store say nothing about the server. Ask it. Recovery is made only
        // for the identity this device holds the private keys of: its own
        // keys are sent when the server has none, and another identity is
        // never replaced, nor taken for this device's.
        let me = self.client.user_id().context("not logged in")?;
        let own = own_master_key(&self.client).await?;
        let theirs = server_master_key(&self.client).await?;
        if theirs.is_some() {
            // It has keys, so whatever was approved has been answered.
            *approval = None;
        }
        match theirs {
            Some(theirs) if own.as_deref() == Some(&*theirs) => {
                // The server has this device's keys: an earlier upload
                // landed, or it was verified and given them.
                name_keys_unsent(&self.client, &theirs).await?;
                send_own_signature(&self.client).await?;
                set_keys_unsent(&self.client, None).await?;
            }
            Some(_) => {
                // The account's keys are another device's, and they stand.
                // Keys of its own that this device still holds stay marked
                // unsent until the SDK has dropped them for the server's,
                // which it does on reading the account's keys again.
                if let Some(own) = &own {
                    set_keys_unsent(&self.client, Some(own.as_bytes())).await?;
                }
                enc.request_user_identity(me).await.sdk()?;
                anyhow::ensure!(
                    own_master_key(&self.client).await?.is_none(),
                    "this device still holds keys the account does not use"
                );
                set_keys_unsent(&self.client, None).await?;
                return Ok(RecoverySetup::Exists);
            }
            None => {
                // An identity in the store that this device cannot sign for
                // is someone else's to send: new keys would replace it.
                anyhow::ensure!(
                    own.is_some() || enc.get_user_identity(me).await?.is_none(),
                    "the account has keys this device does not hold"
                );
                set_keys_unsent(&self.client, Some(ANY_KEY)).await?;
                // Should Loom close before this ends, the next run asks how
                // it went.
                let store = self.client.state_store();
                store.remove_custom_value(KEYS_CHECKED).await.sdk()?;
                // Unauthenticated first: the server takes the keys, or
                // opens the session a password has to be sent in. One the
                // person has approved in the browser is gone on with, for the
                // keys it was opened for: a new one would need approving
                // again.
                let answer = approval
                    .as_ref()
                    .filter(|a| approved && own.as_deref() == Some(&*a.key))
                    .map(|a| a.answer.clone());
                let sent = enc.bootstrap_cross_signing(answer).await;
                // Used once: should the server have forgotten it, the next
                // try is a new one. A network that failed is no answer, and
                // leaves it as it was.
                if sent.as_ref().err().is_none_or(is_servers_answer) {
                    *approval = None;
                }
                if let Err(e) = sent {
                    // They are made by now, whatever became of them.
                    let made = own_master_key(&self.client).await?;
                    if let Some(made) = &made {
                        set_keys_unsent(&self.client, Some(made.as_bytes())).await?;
                    }
                    let Some(asked) = e.as_uiaa_response() else {
                        return Err(e).sdk();
                    };
                    let takes_password = asked
                        .flows
                        .iter()
                        .any(|f| f.stages == [uiaa::AuthType::Password]);
                    if !takes_password {
                        let homeserver = self.client.homeserver();
                        let Some((page, answer)) = account::browser_approval(asked, &homeserver)
                        else {
                            return Ok(RecoverySetup::Unsupported);
                        };
                        *approval = made.map(|key| KeyApproval { answer, key });
                        return Ok(RecoverySetup::ApprovalNeeded(page.into()));
                    }
                    let Some(password) = password else {
                        return Ok(RecoverySetup::PasswordNeeded);
                    };
                    let mut auth = uiaa::Password::new(
                        uiaa::UserIdentifier::Matrix(uiaa::MatrixUserIdentifier::new(
                            me.to_string(),
                        )),
                        password.to_owned(),
                    );
                    auth.session = asked.session.clone();
                    if let Err(e) = enc
                        .bootstrap_cross_signing(Some(uiaa::AuthData::Password(auth)))
                        .await
                    {
                        if e.as_uiaa_response().is_some() {
                            return Ok(RecoverySetup::PasswordNeeded);
                        }
                        return Err(e).sdk();
                    }
                }
                set_keys_unsent(&self.client, None).await?;
            }
        }
        let key = match enc.recovery().enable().await {
            Ok(key) => key,
            Err(RecoveryError::BackupExistsOnServer) => return Ok(RecoverySetup::Exists),
            Err(e) => return Err(e).sdk(),
        };
        let _ = self.unlock_contacts(&key).await;
        self.notify_contacts_changed();
        Ok(RecoverySetup::Done(key))
    }

    /// Has this device's signing keys compared with the server's once this
    /// run's first sync is through (#455), in a task of its own that nothing
    /// waits for. See [`check_keys_sent`].
    fn check_keys_once_synced(&self) {
        let client = self.client.clone();
        let mut state = self.sync_state.subscribe();
        self.spawn(async move {
            let mut wait = KEYS_CHECK_RETRY;
            while state.wait_for(|s| s == "synced").await.is_ok() {
                match check_keys_sent(&client).await {
                    Ok(()) => return,
                    Err(e) => warn!("whether the server has this device's signing keys: {e}"),
                }
                sleep(wait).await;
                wait = (wait * 2).min(std::time::Duration::from_secs(60 * 60));
            }
        });
    }

    /// After a recovery key has unlocked the account's keys: they are not
    /// known to be the server's until it is asked, whatever an earlier check
    /// found of the keys that were here before.
    async fn check_unlocked_keys(&self) {
        let _ = self
            .client
            .state_store()
            .remove_custom_value(KEYS_CHECKED)
            .await;
        if let Ok(None) = own_master_key(&self.client).await {
            // Nothing was unlocked that could be waiting for the server.
            let _ = set_keys_unsent(&self.client, None).await;
            return;
        }
        let check = check_keys_sent(&self.client);
        let checked = matrix_sdk_common::timeout::timeout(check, GOODBYE).await;
        if !matches!(checked, Ok(Ok(()))) {
            self.check_keys_once_synced();
        }
    }

    pub async fn e2ee_status(&self) -> Result<E2eeStatus> {
        let enc = self.client.encryption();
        let cs = enc.cross_signing_status().await;
        let dev = enc.get_own_device().await?;
        // The store learns of the account's identity on the first key query;
        // before that, ask the server, so an account set up elsewhere is
        // never offered a second setup.
        let has_identity = match self.client.user_id() {
            Some(me) => match enc.get_user_identity(me).await {
                Ok(Some(_)) => true,
                _ => !matches!(enc.request_user_identity(me).await, Ok(None)),
            },
            None => true,
        };
        // Keys the server has not taken are no keys: the account is still
        // one to set up, on this run and after a restart.
        let sent = !keys_unsent(&self.client).await;
        Ok(E2eeStatus {
            has_identity: has_identity && sent,
            device_id: self
                .client
                .device_id()
                .map(|d| d.to_string())
                .unwrap_or_default(),
            recovery: format!("{:?}", enc.recovery().state()),
            backup: format!("{:?}", enc.backups().state()),
            cross_signing_complete: sent && cs.map(|c| c.is_complete()).unwrap_or(false),
            // The SDK always trusts its own device locally, so
            // `Device::is_verified` is true for every fresh session. Ask
            // whether our identity cross-signed it (after recovery or
            // interactive verification), from the store, as the SDK does:
            // its `verification_state()` is still Unknown until a startup
            // task runs, and the unlock step asks before the first sync.
            device_verified: sent && dev.is_some_and(|d| d.is_cross_signed_by_owner()),
        })
    }

    /// Creates an encrypted private room only this account is in.
    pub async fn create_test_room(&self, name: &str) -> Result<String> {
        use matrix_sdk::ruma::{
            api::client::room::create_room::v3::Request, events::InitialStateEvent,
            events::room::encryption::RoomEncryptionEventContent,
        };
        let mut req = Request::new();
        req.name = Some(name.to_owned());
        req.initial_state = vec![
            InitialStateEvent::with_empty_state_key(
                RoomEncryptionEventContent::with_recommended_defaults(),
            )
            .to_raw_any(),
        ];
        let room = self.client.create_room(req).await.sdk()?;
        Ok(room.room_id().to_string())
    }

    pub async fn stop(&self) {
        self.syncing
            .store(false, std::sync::atomic::Ordering::SeqCst);
        for t in self.tasks.lock().unwrap().drain(..) {
            t.abort();
        }
    }
}

/// A plain (unencrypted) avatar as the `MediaSource` JSON `media_bytes` takes.
/// None for what is not an `mxc://` address: bridges clear a photo by
/// writing an empty one, which can never load (#118).
fn avatar_source(url: &matrix_sdk::ruma::MxcUri) -> Option<String> {
    if !url.is_valid() {
        return None;
    }
    serde_json::to_string(&matrix_sdk::ruma::events::room::MediaSource::Plain(
        url.to_owned(),
    ))
    .ok()
}

/// Someone typing in a room: their user ID, display name and avatar.
#[derive(Clone, Debug, PartialEq)]
pub struct Typer {
    pub user_id: String,
    pub name: String,
    pub avatar: Option<String>,
}

/// The name in a sender's profile, cleaned by [`clean_name`].
fn profile_name(p: &TimelineDetails<Profile>) -> Option<String> {
    match p {
        TimelineDetails::Ready(p) => p.display_name.as_deref().and_then(clean_name),
        _ => None,
    }
}

/// How a message says who sent it: by [`profile_name`], else, once their
/// profile is known to have no name to see, by the localpart of their ID.
/// None while it is not known, which the app shows in its own way.
fn sender_name(p: &TimelineDetails<Profile>, sender: &matrix_sdk::ruma::UserId) -> Option<String> {
    matches!(p, TimelineDetails::Ready(_))
        .then(|| profile_name(p).unwrap_or_else(|| shown_localpart(sender.as_str())))
}

/// Each `[label](https://matrix.to/#/@user:server)` link in Markdown: the
/// bytes it spans, its label and the user it names.
fn mention_links(md: &str) -> Vec<(std::ops::Range<usize>, &str, &str)> {
    const TO: &str = "](https://matrix.to/#/@";
    let mut out = Vec::new();
    let mut from = 0;
    while let Some(at) = md[from..].find(TO).map(|i| i + from) {
        let user = at + TO.len() - 1;
        let Some(close) = md[user..].find(')').map(|i| i + user) else {
            break;
        };
        if let Some(open) = md[..at].rfind('[')
            && !md[open + 1..at].contains([']', '\n'])
        {
            out.push((open..close + 1, &md[open + 1..at], &md[user..close]));
        }
        from = close + 1;
    }
    out
}

/// What a picked "@room" links to in the composer's Markdown. It is no user
/// ID, and typing the words "@room" does not make it. The link itself can
/// still be typed by hand, so the picker offering it is no gate: sending
/// asks [`LoomClient::may_call_room`] before it calls on anyone.
const ROOM_MENTION: &str = "@room";

/// Text whose matrix.to user links are mentions (#140): they go in
/// `m.mentions`, so those people are notified, and the plain body shows each
/// link's label instead of the link. A link to [`ROOM_MENTION`] calls on the
/// whole room (#239): it goes out as the words "@room", with
/// `m.mentions.room` set only where `call_room` says this account may notify
/// everyone there. Markdown becomes formatting only where the network
/// carries it (#402); elsewhere the text goes out as typed.
pub(crate) fn text_message(
    body: &str,
    formatting: bool,
    call_room: bool,
) -> RoomMessageEventContentWithoutRelation {
    use matrix_sdk::ruma::{OwnedUserId, events::Mentions};
    let mut whole = body.to_owned();
    let mut room = false;
    for (range, _, user) in mention_links(body).iter().rev() {
        if *user == ROOM_MENTION {
            whole.replace_range(range.clone(), ROOM_MENTION);
            room = call_room;
        }
    }
    let body = whole.as_str();
    let content = if formatting {
        RoomMessageEventContentWithoutRelation::text_markdown(body)
    } else {
        RoomMessageEventContentWithoutRelation::text_plain(body)
    };
    let links = mention_links(body);
    let users: std::collections::BTreeSet<OwnedUserId> = links
        .iter()
        .filter_map(|(_, _, user)| OwnedUserId::try_from(*user).ok())
        .collect();
    if users.is_empty() && !room {
        return content;
    }
    let mut plain = body.to_owned();
    for (range, label, _) in links.iter().rev() {
        plain.replace_range(range.clone(), label);
    }
    let mut mentions = Mentions::with_user_ids(users);
    mentions.room = room;
    let mut content = content.add_mentions(mentions);
    if let MessageType::Text(t) = &mut content.msgtype {
        t.body = plain;
    }
    content
}

/// The same words as an action: `m.emote` (#260).
pub(crate) fn as_emote(
    mut content: RoomMessageEventContentWithoutRelation,
) -> RoomMessageEventContentWithoutRelation {
    use matrix_sdk::ruma::events::room::message::EmoteMessageEventContent;
    if let MessageType::Text(text) = content.msgtype {
        let mut emote = EmoteMessageEventContent::plain(text.body);
        emote.formatted = text.formatted;
        content.msgtype = MessageType::Emote(emote);
    }
    content
}

/// A text, notice or emote message's HTML `formatted_body`. The timeline has
/// already sanitized it and dropped its reply fallback.
fn html_body(msgtype: &MessageType) -> Option<String> {
    use matrix_sdk::ruma::events::room::message::MessageFormat;
    let formatted = match msgtype {
        MessageType::Text(t) => t.formatted.as_ref(),
        MessageType::Notice(n) => n.formatted.as_ref(),
        MessageType::Emote(e) => e.formatted.as_ref(),
        _ => None,
    }?;
    (formatted.format == MessageFormat::Html && !formatted.body.trim().is_empty())
        .then(|| formatted.body.clone())
}

/// A message's HTML as plain text for previews and reply quotes: the markup
/// dropped ("bold", not "**bold**"), each spoiler replaced with "spoiler",
/// the reply fallback left out, and blocks and breaks on their own lines.
fn html_text(html: &str) -> String {
    use matrix_sdk::ruma::html::{Html, NodeRef};
    /// The nesting the Matrix spec has clients read. The sender picks how
    /// deep the tags go, and each level takes stack.
    const MAX_DEPTH: usize = 100;
    fn walk(node: NodeRef, depth: usize, pre: bool, out: &mut String) {
        if depth > MAX_DEPTH {
            return;
        }
        if let Some(text) = node.as_text() {
            let text = text.borrow();
            if pre {
                out.push_str(&text);
            } else {
                for (i, word) in text.split(char::is_whitespace).enumerate() {
                    if i > 0 && !out.ends_with([' ', '\n']) && !out.is_empty() {
                        out.push(' ');
                    }
                    out.push_str(word);
                }
            }
            return;
        }
        let Some(e) = node.as_element() else { return };
        let name = &*e.name.local;
        if name == "mx-reply" {
            return;
        }
        if e.attrs
            .borrow()
            .iter()
            .any(|a| &*a.name.local == "data-mx-spoiler")
        {
            out.push_str("spoiler");
            return;
        }
        match name {
            "br" => return out.push('\n'),
            "img" => {
                if let Some(alt) = e.attrs.borrow().iter().find(|a| &*a.name.local == "alt") {
                    out.push_str(&alt.value);
                }
                return;
            }
            _ => {}
        }
        let block = matches!(
            name,
            "p" | "div"
                | "li"
                | "blockquote"
                | "pre"
                | "ul"
                | "ol"
                | "tr"
                | "table"
                | "h1"
                | "h2"
                | "h3"
                | "h4"
                | "h5"
                | "h6"
                | "hr"
                | "details"
                | "summary"
        );
        if block && !out.is_empty() && !out.ends_with('\n') {
            out.push('\n');
        }
        for child in node.children() {
            walk(child, depth + 1, pre || name == "pre", out);
        }
        if block && !out.ends_with('\n') {
            out.push('\n');
        }
    }
    let mut out = String::new();
    for node in Html::parse(html).children() {
        walk(node, 1, false, &mut out);
    }
    out.lines()
        .map(str::trim)
        .filter(|l| !l.is_empty())
        .collect::<Vec<_>>()
        .join("\n")
}

/// What a chat shows: the SDK's default, without requests to verify. Those
/// open the verify dialog, and their body is only a fallback for clients
/// that cannot verify in a chat (#257).
pub(crate) fn timeline_event_filter(
    event: &matrix_sdk::ruma::events::AnySyncTimelineEvent,
    rules: &matrix_sdk::ruma::room_version_rules::RoomVersionRules,
) -> bool {
    use matrix_sdk::ruma::events::{
        AnySyncMessageLikeEvent as M, AnySyncTimelineEvent as T, room::message::Relation,
    };
    match event {
        T::MessageLike(M::RoomMessage(m)) => {
            if let Some(m) = m.as_original()
                && matches!(m.content.msgtype, MessageType::VerificationRequest(_))
            {
                return false;
            }
        }
        // The SDK leaves out polls of the specification's own types, which
        // `polls` counts for it (#237). An edit is no poll of its own.
        T::MessageLike(M::PollStart(p)) => {
            if let Some(p) = p.as_original() {
                return !matches!(p.content.relates_to, Some(Relation::Replacement(_)));
            }
        }
        // Votes and ends show in their poll, and one taken back nowhere.
        T::MessageLike(M::PollResponse(_) | M::PollEnd(_)) => return false,
        _ => {}
    }
    matrix_sdk_ui::timeline::default_event_filter(event, rules)
}

/// Whether this device holds the key that signs other people. Without it a
/// compare with someone ends "done" and verifies nobody (#257).
pub(crate) async fn signs_people(client: &Client) -> bool {
    !keys_unsent(client).await
        && client
            .encryption()
            .cross_signing_status()
            .await
            .is_some_and(|c| c.has_user_signing)
}

/// Kept in the SDK's state store while this device holds cross-signing keys
/// the server has not taken (#257): the SDK stores new keys before it
/// uploads them, and a server may refuse the upload.
///
/// It names the master key it is about, so it ends with that key: another
/// device may set the account up instead, and this one be verified and given
/// the keys in use, with nobody there to remove the mark.
const KEYS_UNSENT: &[u8] = b"loom.cross_signing_unsent";

/// What [`KEYS_UNSENT`] says while setup makes and sends keys, and what every
/// earlier build wrote: whichever this device holds. So it would hold for
/// the account's own keys too, once this device is verified and given them;
/// [`check_keys_sent`] never leaves it standing.
const ANY_KEY: &[u8] = &[1];

/// Whether this device's cross-signing keys are waiting for the server. A
/// store that cannot say counts as waiting.
pub(crate) async fn keys_unsent(client: &Client) -> bool {
    let mark = match client.state_store().get_custom_value(KEYS_UNSENT).await {
        Ok(None) => return false,
        Ok(Some(mark)) => mark,
        Err(_) => return true,
    };
    match client.encryption().cross_signing_status().await {
        // The SDK has dropped them for the account's own.
        Some(status) if !status.has_master => return false,
        Some(_) => {}
        None => return true,
    }
    match own_master_key(client).await {
        Ok(Some(own)) => mark == ANY_KEY || mark == own.as_bytes(),
        _ => true,
    }
}

/// Kept beside [`KEYS_UNSENT`] once the server has said whether it has this
/// device's cross-signing keys, so it is asked once in a session's life.
const KEYS_CHECKED: &[u8] = b"loom.cross_signing_checked";

/// What [`KEYS_CHECKED`] says once the answer is final, and until then, when
/// the check itself has made the mark and may have to take it back.
const CHECKED: &[u8] = &[1];
const CHECK_MARKED: &[u8] = &[0];

/// How soon the server is asked again when it gave no answer; twice as long
/// after each time.
const KEYS_CHECK_RETRY: std::time::Duration = if cfg!(test) {
    std::time::Duration::from_millis(50)
} else {
    std::time::Duration::from_secs(60)
};

/// Finds the accounts an early build of recovery setup left half set up
/// (#455): this device holds signing keys the server refused, and nothing
/// noted it. Marks them [`KEYS_UNSENT`], so the account reads as not set up
/// and setup, which sends the keys, is offered again. Changes no key.
///
/// Only the server saying it has no key marks anything. Without an answer
/// this fails, notes nothing as done, and is to be tried again.
async fn check_keys_sent(client: &Client) -> Result<()> {
    let store = client.state_store();
    let checked = store.get_custom_value(KEYS_CHECKED).await.sdk()?;
    let mark = store.get_custom_value(KEYS_UNSENT).await.sdk()?;
    // A setup that ended early leaves a mark to look into, whenever it ran.
    let open = mark.as_deref() == Some(ANY_KEY);
    if checked.as_deref() == Some(CHECKED) && !open {
        return Ok(());
    }
    let status = client.encryption().cross_signing_status().await;
    // A device without the private keys has none to send.
    if status
        .context("this device's keys are not loaded")?
        .has_master
    {
        let own = || async {
            let own = own_master_key(client).await?;
            own.context("this device's own identity is not known")
        };
        let ours = own().await?;
        // Whether the mark is this check's to take back, or a setup's. One
        // about other keys than these says nothing of them.
        let marked = open || mark.as_deref() == Some(ours.as_bytes());
        let mine = !marked || (!open && checked.as_deref() == Some(CHECK_MARKED));
        match server_master_key(client).await? {
            // Sent after all, by a setup that ended before it could say so;
            // or another device's, which undo only this check's own mark.
            Some(theirs) if mine || theirs == ours => {
                // That setup may have ended before the last thing it sends.
                // The mark stays until that is there too.
                if marked && theirs == ours {
                    name_keys_unsent(client, &ours).await?;
                    send_own_signature(client).await?;
                }
                set_keys_unsent(client, None).await?;
            }
            // A setup's mark, which names these keys and ends with them.
            Some(_) if !open => {}
            // None, or another device's beside a mark that names no key:
            // it is made to name these.
            _ => {
                if mine {
                    store
                        .set_custom_value_no_read(KEYS_CHECKED, CHECK_MARKED.to_vec())
                        .await
                        .sdk()?;
                }
                set_keys_unsent(client, Some(ours.as_bytes())).await?;
                // A setup, here or in another tab, may have sent them since
                // the server answered, and removed the mark before it was
                // made. A key of another device's undoes only this mark.
                if let Some(theirs) = server_master_key(client).await?
                    && (mine || theirs == own().await?)
                {
                    set_keys_unsent(client, None).await?;
                }
            }
        }
    } else if open {
        // No keys here for the mark to be about. Unless a setup, here or in
        // another tab, is making them right now: it marks them itself when
        // it ends, and should it be cut short, the next run looks again.
        return set_keys_unsent(client, None).await;
    }
    store
        .set_custom_value_no_read(KEYS_CHECKED, CHECKED.to_vec())
        .await
        .sdk()?;
    Ok(())
}

/// Sends the signature that makes this device one of the account's, if the
/// server is not known to have it. New signing keys go first, so a setup can
/// end with them taken and this refused or lost. Only for keys that are both
/// this device's and the server's.
async fn send_own_signature(client: &Client) -> Result<()> {
    let enc = client.encryption();
    let device = enc.get_own_device().await?;
    let device = device.context("this device is not known")?;
    let status = enc.cross_signing_status().await;
    // Without the private key that signs devices there is nothing to send.
    if device.is_cross_signed_by_owner() || !status.is_some_and(|s| s.has_self_signing) {
        return Ok(());
    }
    device.verify().await.sdk()?;
    // The store learns of it from the server, now or with the next sync.
    if let Some(me) = client.user_id() {
        let _ = enc.request_user_identity(me).await;
    }
    Ok(())
}

/// New signing keys the person was asked to approve on a page of the
/// server's.
struct KeyApproval {
    /// What tells the server that they have.
    answer: matrix_sdk::ruma::api::client::uiaa::AuthData,
    /// The master key among them. The approval is for no other.
    key: String,
}

/// Whether a request failed with what the server said to it, not for want of
/// an answer.
fn is_servers_answer(e: &matrix_sdk::Error) -> bool {
    matches!(e, matrix_sdk::Error::Http(e) if matches!(**e, matrix_sdk::HttpError::Api(_)))
}

/// The account's cross-signing master key as the server has it, asked
/// without touching the store; None on an account with no keys.
async fn server_master_key(client: &Client) -> Result<Option<String>> {
    use matrix_sdk::ruma::api::client::keys::get_keys;
    let me = client.user_id().context("not logged in")?;
    let mut req = get_keys::v3::Request::new();
    req.device_keys.insert(me.to_owned(), vec![]);
    let res = client.send(req).await.sdk()?;
    let key = res.master_keys.get(me);
    // It lists the servers it could not ask; an account's own can be one,
    // where another part of it holds the keys.
    anyhow::ensure!(
        key.is_some() || !res.failures.contains_key(me.server_name().as_str()),
        "the server could not look up the account's keys"
    );
    // A key that cannot be read is still a key, and matches none.
    Ok(key.map(|key| {
        serde_json::from_str::<serde_json::Value>(key.json().get())
            .ok()
            .and_then(|v| {
                v["keys"]
                    .as_object()?
                    .values()
                    .next()?
                    .as_str()
                    .map(str::to_owned)
            })
            .unwrap_or_default()
    }))
}

/// The master key this device holds the private half of; None when it holds
/// none. Fails when the store can't say.
async fn own_master_key(client: &Client) -> Result<Option<String>> {
    let enc = client.encryption();
    let status = enc.cross_signing_status().await;
    if !status
        .context("this device's keys are not loaded")?
        .has_master
    {
        return Ok(None);
    }
    let me = client.user_id().context("not logged in")?;
    let identity = enc.get_user_identity(me).await?;
    Ok(identity.and_then(|i| Some(i.master_key().get_first_key()?.to_base64())))
}

/// Makes the mark [`KEYS_UNSENT`] about `key`, or removes it.
async fn set_keys_unsent(client: &Client, key: Option<&[u8]>) -> Result<()> {
    let store = client.state_store();
    if let Some(key) = key {
        store
            .set_custom_value_no_read(KEYS_UNSENT, key.to_vec())
            .await
            .sdk()?;
    } else {
        store.remove_custom_value(KEYS_UNSENT).await.sdk()?;
    }
    Ok(())
}

/// Makes a mark that names no key one about `key`, this device's own. What
/// comes next can fail and leave it standing for a while, and it has to end
/// with that key. Makes no mark where there is none.
async fn name_keys_unsent(client: &Client, key: &str) -> Result<()> {
    let store = client.state_store();
    if store.get_custom_value(KEYS_UNSENT).await.sdk()?.as_deref() == Some(ANY_KEY) {
        // First, as a mark that names a key is not looked into once checked.
        store.remove_custom_value(KEYS_CHECKED).await.sdk()?;
        set_keys_unsent(client, Some(key.as_bytes())).await?;
    }
    Ok(())
}

fn content_text(c: &TimelineItemContent) -> (String, String) {
    match c {
        TimelineItemContent::MsgLike(m) => match &m.kind {
            MsgLikeKind::Message(msg) => {
                let kind = match msg.msgtype() {
                    MessageType::Notice(_) => "notice",
                    MessageType::Emote(_) => "emote",
                    MessageType::Image(_) => "image",
                    MessageType::Video(_) => "video",
                    MessageType::Audio(_) => "audio",
                    MessageType::File(_) => "file",
                    MessageType::Location(_) => "location",
                    _ => "text",
                };
                let body = if m.in_reply_to.is_some() {
                    strip_reply_fallback(msg.body())
                } else {
                    msg.body()
                };
                (kind.into(), body.to_owned())
            }
            MsgLikeKind::UnableToDecrypt(_) => ("utd".into(), "Unable to decrypt".into()),
            MsgLikeKind::Redacted => ("redacted".into(), "(deleted)".into()),
            MsgLikeKind::Sticker(s) => ("sticker".into(), s.content().body.clone()),
            MsgLikeKind::Poll(p) => ("poll".into(), clipped(&p.results().question, POLL_QUESTION)),
            // Its words are not in the SDK's item: `poll_tally` reads them.
            _ if is_poll(c) => ("poll".into(), String::new()),
            _ => ("other".into(), "(unsupported message)".into()),
        },
        // A few words for where there is no sender to name; `state_text`
        // writes the timeline's line.
        TimelineItemContent::MembershipChange(_) | TimelineItemContent::ProfileChange(_) => {
            ("state".into(), state::title("m.room.member").into())
        }
        TimelineItemContent::OtherState(s) => (
            "state".into(),
            state::title(&s.content().event_type().to_string()).into(),
        ),
        // The room list's words for a call; `call_text` writes the line.
        TimelineItemContent::CallInvite => {
            let media = calls::Media::Unknown;
            (media.kind().into(), media.title().into())
        }
        TimelineItemContent::RtcNotification { .. } => {
            let media = rtc_media(c);
            (media.kind().into(), media.title().into())
        }
        _ => ("other".into(), "(unsupported event)".into()),
    }
}

/// Voice or video, from a MatrixRTC ring's intent or, without one, from what
/// the people in the running call agree on.
fn rtc_media(c: &TimelineItemContent) -> calls::Media {
    use matrix_sdk::CallIntentConsensus as Consensus;
    let TimelineItemContent::RtcNotification {
        call_intent,
        active_call_info,
        ..
    } = c
    else {
        return calls::Media::Unknown;
    };
    let running = active_call_info
        .as_ref()
        .and_then(|a| match &a.call_intent {
            Consensus::Full(i) | Consensus::Partial { intent: i, .. } => Some(i),
            Consensus::None => None,
        });
    calls::Media::of_intent(call_intent.as_ref().or(running).map(|i| i.as_str()))
}

/// A room change's entry kind and timeline line (#241), or None when the
/// item is not one. A change with nothing to say is "state" with an empty
/// body, which is never drawn.
fn state_text(
    ev: &matrix_sdk_ui::timeline::EventTimelineItem,
    me: Option<&matrix_sdk::ruma::UserId>,
) -> Option<(String, String)> {
    use matrix_sdk_ui::timeline::MembershipChange as C;
    use state::{Member, Who};
    let actor = profile_name(ev.sender_profile()).unwrap_or_else(|| shown_id(ev.sender().as_str()));
    let actor = Who {
        name: &actor,
        me: ev.is_own(),
    };
    let line = match ev.content() {
        TimelineItemContent::MembershipChange(m) => {
            let name = m
                .display_name()
                .as_deref()
                .and_then(clean_name)
                .unwrap_or_else(|| shown_id(m.user_id().as_str()));
            let target = Who {
                name: &name,
                me: me == Some(m.user_id()),
            };
            let change = match m.change() {
                Some(C::Joined | C::InvitationAccepted) => Some(Member::Joined),
                Some(C::Left) => Some(Member::Left),
                Some(C::Invited) => Some(Member::Invited),
                Some(C::Kicked) => Some(Member::Removed),
                Some(C::Banned | C::KickedAndBanned) => Some(Member::Banned),
                Some(C::Unbanned) => Some(Member::Unbanned),
                Some(C::InvitationRejected) => Some(Member::Declined),
                Some(C::InvitationRevoked) => Some(Member::Uninvited),
                Some(C::Knocked) => Some(Member::Knocked),
                Some(C::KnockAccepted) => Some(Member::KnockAccepted),
                Some(C::KnockRetracted) => Some(Member::KnockRetracted),
                Some(C::KnockDenied) => Some(Member::KnockDenied),
                // Nothing changed, or what did could not be worked out.
                Some(C::None | C::Error | C::NotImplemented) | None => None,
            };
            change.map(|c| state::member_line(c, &actor, &target))
        }
        TimelineItemContent::ProfileChange(p) => {
            let name = p.displayname_change().map(|c| {
                let clean = |n: &Option<String>| n.as_deref().and_then(clean_name);
                (clean(&c.old), clean(&c.new))
            });
            // They go by the name they had, so the line says who it was.
            let was = name
                .as_ref()
                .and_then(|(old, _)| old.clone())
                .unwrap_or_else(|| actor.name.to_owned());
            let who = Who {
                name: &was,
                me: me == Some(p.user_id()),
            };
            state::profile_line(
                &who,
                name.as_ref()
                    .map(|(old, new)| (old.as_deref(), new.as_deref())),
                p.avatar_url_change().map(|c| c.new.is_some()),
            )
        }
        TimelineItemContent::OtherState(s) => ev
            .original_json()
            .and_then(|raw| raw.deserialize_as::<serde_json::Value>().ok())
            .and_then(|json| {
                state::room_line(
                    &s.content().event_type().to_string(),
                    &json["content"],
                    &actor,
                )
            }),
        TimelineItemContent::FailedToParseState { .. } => None,
        _ => return None,
    };
    Some(match line {
        Some((kind, line)) => (kind.as_str().into(), line),
        None => ("state".into(), String::new()),
    })
}

/// A call's entry kind and timeline line (#254), or None when the item is
/// not a call.
fn call_text(
    ev: &matrix_sdk_ui::timeline::EventTimelineItem,
    me: Option<&matrix_sdk::ruma::UserId>,
    calls: &Calls,
) -> Option<(String, String)> {
    use calls::{Media, Outcome};
    let (media, outcome) = match ev.content() {
        TimelineItemContent::CallInvite => {
            // A local echo has no JSON yet: it reads as a call just started.
            let invite = ev
                .original_json()
                .and_then(|raw| raw.deserialize_as::<serde_json::Value>().ok())
                .unwrap_or_default();
            (
                Media::of_invite(&invite["content"]),
                calls.outcome(&invite, me.map(|m| m.as_str()).unwrap_or_default()),
            )
        }
        c @ TimelineItemContent::RtcNotification {
            declined_by,
            active_call_info,
            ..
        } => {
            let outcome = if active_call_info.is_some() {
                Outcome::Ongoing
            } else if ev.is_own() && !declined_by.is_empty() {
                Outcome::Declined { by_me: false }
            } else if me.is_some_and(|me| declined_by.iter().any(|u| u == me)) {
                Outcome::Declined { by_me: true }
            } else {
                Outcome::Started
            };
            (rtc_media(c), outcome)
        }
        _ => return None,
    };
    let who = profile_name(ev.sender_profile()).unwrap_or_else(|| shown_id(ev.sender().as_str()));
    Some((
        media.kind().into(),
        calls::line(media, &outcome, ev.is_own(), &who),
    ))
}

/// Drops a rich reply's plain-text fallback: the leading quoted lines and
/// the blank line after them. The SDK strips only fallbacks that open with
/// `> <@sender>`; bridges and edits also send ones without the mention or
/// with bare `>` lines. Only call it when the event is a reply.
pub fn strip_reply_fallback(body: &str) -> &str {
    let mut rest = body;
    while rest.starts_with('>') {
        match rest.split_once('\n') {
            Some((_, tail)) => rest = tail,
            None => return body,
        }
    }
    if rest.len() == body.len() {
        return body;
    }
    // A fallback is always followed by a blank line and the reply itself.
    match rest
        .strip_prefix("\r\n")
        .or_else(|| rest.strip_prefix('\n'))
    {
        Some(reply) if !reply.trim().is_empty() => reply,
        _ => body,
    }
}

/// Room list previews read "Photo" rather than a bridge's file name.
fn preview_text(c: &TimelineItemContent) -> String {
    let (kind, mut body) = content_text(c);
    if let Some(text) = c
        .as_message()
        .and_then(|m| html_body(m.msgtype()))
        .map(|h| html_text(&h))
        && !text.is_empty()
    {
        body = text;
    }
    match kind.as_str() {
        "image" => "Photo".into(),
        "video" => "Video".into(),
        "audio" => "Voice message".into(),
        "file" => {
            if body.trim().is_empty() {
                "File".into()
            } else {
                body
            }
        }
        "location" => "Location".into(),
        "sticker" => "Sticker".into(),
        "poll" => poll_preview(&body),
        "redacted" => "Message deleted".into(),
        // Bridges sometimes send a message with no text (Google Voice MMS).
        _ if body.trim().is_empty() => "Message".into(),
        _ => body,
    }
}

/// A poll in a room list preview or a notification: its question.
pub(crate) fn poll_preview(question: &str) -> String {
    match question.trim() {
        "" => "Poll".into(),
        q => format!("Poll: {}", clipped(q, POLL_QUESTION)),
    }
}

/// The room's polls as its event cache has their votes and ends, with who
/// may end one they did not start when any was ended.
pub(crate) async fn polls_of(
    room: &matrix_sdk::Room,
    events: &[matrix_sdk::deserialized_responses::TimelineEvent],
) -> Polls {
    use matrix_sdk::{
        deserialized_responses::RawSyncOrStrippedState as Raw,
        ruma::events::room::power_levels::RoomPowerLevelsEventContent,
    };
    let polls = Polls::new(events);
    if !polls.has_ends() {
        return polls;
    }
    // Read before when they were set: a change in between only makes the
    // levels look newer than they are.
    let now = room.power_levels_or_default().await;
    let since = match room
        .get_state_event_static::<RoomPowerLevelsEventContent>()
        .await
    {
        Ok(Some(Raw::Sync(raw))) => raw.get_field("origin_server_ts").ok().flatten(),
        // A room with none has had the defaults all along.
        Ok(None) => Some(0),
        _ => None,
    };
    polls.with_rights(polls::Rights {
        now,
        since: since.unwrap_or(u64::MAX),
        rules: room
            .clone_info()
            .room_version_rules_or_default()
            .authorization,
        creators: room.creators().unwrap_or_default(),
    })
}

/// The most answers a poll has: the limit MSC3381 sets.
pub(crate) const POLL_ANSWERS: usize = 20;
/// The most characters of a poll's question and of one of its answers that
/// are drawn. An event holds far more than a bubble should.
const POLL_QUESTION: usize = 500;
const POLL_ANSWER: usize = 200;

/// `text` cut to `max` characters, with a mark where it was cut.
fn clipped(text: &str, max: usize) -> String {
    match text.char_indices().nth(max) {
        Some((at, _)) => format!("{}…", text[..at].trim_end()),
        None => text.to_owned(),
    }
}

/// Whether the SDK's item is a poll: one of MSC3381's types, which it reads,
/// or of the specification's `m.poll.*`, which it only names.
pub(crate) fn is_poll(content: &TimelineItemContent) -> bool {
    use matrix_sdk::ruma::events::MessageLikeEventType::PollStart;
    let TimelineItemContent::MsgLike(m) = content else {
        return false;
    };
    match &m.kind {
        MsgLikeKind::Poll(_) => true,
        MsgLikeKind::Other(other) => *other.event_type() == PollStart,
        _ => false,
    }
}

/// What a poll asks and its count, both from the room's own events
/// (`polls`): the SDK takes anybody's end and the time each vote claims, so
/// its end, its count and the words it stops at are not used.
pub(crate) fn poll_tally(
    ev: &matrix_sdk_ui::timeline::EventTimelineItem,
    me: Option<&matrix_sdk::ruma::UserId>,
    polls: &Polls,
) -> Option<(polls::Asked, polls::Tally)> {
    let mut sdk = match ev.content().as_poll() {
        Some(poll) => polls::Asked::from(poll.results()),
        None if is_poll(ev.content()) => polls::Asked::stable(ev.original_json()?)?,
        None => return None,
    };
    sdk.encrypted = ev.encryption_info().is_some();
    let id = ev.event_id().map(|id| id.as_str());
    Some(polls.tally(id, ev.sender(), me, &sdk))
}

/// A poll's answers in the order it gives them, with who chose each: one
/// vote a person, from their latest valid one before the poll ended, and
/// only its creator or someone who may redact ends it (`polls`). A poll
/// that keeps its results until it ends tells only this account's own
/// choice before then. Of two answers with one ID the first is drawn, and
/// no more answers or text than a bubble should hold. With it, whether its
/// creator has edited it.
fn poll(
    ev: &matrix_sdk_ui::timeline::EventTimelineItem,
    me: Option<&matrix_sdk::ruma::UserId>,
    polls: &Polls,
) -> Option<(Poll, bool)> {
    let (asked, mut tally) = poll_tally(ev, me, polls)?;
    let (ended, revealed) = (tally.ended, tally.revealed);
    let mut seen = std::collections::HashSet::new();
    let poll = Poll {
        question: clipped(&asked.question, POLL_QUESTION),
        answers: asked
            .answers
            .into_iter()
            .filter(|(id, _)| seen.insert(id.clone()))
            .take(POLL_ANSWERS)
            .map(|(id, text)| {
                let voters = tally.votes.remove(&id).unwrap_or_default();
                PollAnswer {
                    mine: me.is_some_and(|me| voters.contains(me)),
                    voters: if revealed {
                        voters.iter().map(ToString::to_string).collect()
                    } else {
                        Vec::new()
                    },
                    id,
                    text: clipped(&text, POLL_ANSWER),
                }
            })
            .collect(),
        max_selections: asked.max_selections.clamp(1, u32::MAX.into()) as u32,
        revealed,
        ended,
    };
    Some((poll, asked.edited))
}

/// A poll's preview with the question it asks now, by the room's events; the
/// SDK's copy of it may be from before an edit.
pub(crate) async fn poll_preview_now(
    room: &matrix_sdk::Room,
    id: &matrix_sdk::ruma::EventId,
) -> Option<String> {
    let client = room.client();
    let (cache, _keep) = client.event_cache()?.room(room.room_id()).await.ok()?;
    let polls = polls_of(room, &cache.events().await.ok()?).await;
    polls.question(id.as_str()).map(poll_preview)
}

fn media_info(c: &TimelineItemContent) -> Option<MediaInfo> {
    use matrix_sdk::ruma::events::room::MediaSource;
    let src = |s: &MediaSource| serde_json::to_string(s).ok();
    if let TimelineItemContent::MsgLike(m) = c
        && let MsgLikeKind::Sticker(s) = &m.kind
    {
        return sticker_media(s.content());
    }
    let msg = c.as_message()?;
    let n = |v: Option<matrix_sdk::ruma::UInt>| v.map(u64::from);
    let (source, thumbnail, filename, mimetype, w, h, size) = match msg.msgtype() {
        MessageType::Image(i) => {
            let info = i.info.as_deref();
            (
                src(&i.source)?,
                info.and_then(|i| i.thumbnail_source.as_ref()).and_then(src),
                i.filename().to_owned(),
                info.and_then(|i| i.mimetype.clone()),
                info.and_then(|i| n(i.width)),
                info.and_then(|i| n(i.height)),
                info.and_then(|i| n(i.size)),
            )
        }
        MessageType::Video(v) => {
            let info = v.info.as_deref();
            (
                src(&v.source)?,
                info.and_then(|i| i.thumbnail_source.as_ref()).and_then(src),
                v.filename().to_owned(),
                info.and_then(|i| i.mimetype.clone()),
                info.and_then(|i| n(i.width)),
                info.and_then(|i| n(i.height)),
                info.and_then(|i| n(i.size)),
            )
        }
        MessageType::Audio(a) => {
            let info = a.info.as_deref();
            (
                src(&a.source)?,
                None,
                a.filename().to_owned(),
                info.and_then(|i| i.mimetype.clone()),
                None,
                None,
                info.and_then(|i| n(i.size)),
            )
        }
        MessageType::File(f) => {
            let info = f.info.as_deref();
            (
                src(&f.source)?,
                info.and_then(|i| i.thumbnail_source.as_ref()).and_then(src),
                f.filename().to_owned(),
                info.and_then(|i| i.mimetype.clone()),
                None,
                None,
                info.and_then(|i| n(i.size)),
            )
        }
        _ => return None,
    };
    let caption = match msg.msgtype() {
        MessageType::Image(c) => c.caption(),
        MessageType::Video(c) => c.caption(),
        MessageType::Audio(c) => c.caption(),
        MessageType::File(c) => c.caption(),
        _ => None,
    }
    .map(ToOwned::to_owned);
    let duration_ms = match msg.msgtype() {
        MessageType::Video(v) => v.info.as_ref().and_then(|i| i.duration),
        MessageType::Audio(a) => a.info.as_ref().and_then(|i| i.duration),
        _ => None,
    }
    .map(|d| d.as_millis() as u64);
    let waveform = match msg.msgtype() {
        MessageType::Audio(a) => a.audio.as_ref().and_then(|d| {
            let levels: Vec<u64> = d.waveform.iter().map(|a| a.get().into()).collect();
            waveform_bars(&levels)
        }),
        _ => None,
    };
    Some(MediaInfo {
        source,
        thumbnail,
        filename,
        mimetype,
        width: w.map(|v| v as u32),
        height: h.map(|v| v as u32),
        size,
        caption,
        duration_ms,
        waveform,
    })
}

/// A sticker's image (#238). Its `body` is alt text, not a caption or a
/// file name, so it stays in the entry's `body`.
fn sticker_media(s: &matrix_sdk::ruma::events::sticker::StickerEventContent) -> Option<MediaInfo> {
    use matrix_sdk::ruma::events::room::MediaSource;
    let src = |s: &MediaSource| serde_json::to_string(s).ok();
    let n = |v: Option<matrix_sdk::ruma::UInt>| v.map(u64::from);
    Some(MediaInfo {
        source: src(&MediaSource::from(s.source.clone()))?,
        thumbnail: s.info.thumbnail_source.as_ref().and_then(src),
        filename: String::new(),
        mimetype: s.info.mimetype.clone(),
        width: n(s.info.width).map(|v| v as u32),
        height: n(s.info.height).map(|v| v as u32),
        size: n(s.info.size),
        caption: None,
        duration_ms: None,
        waveform: None,
    })
}

/// The loudest level in each of at most 64 equal stretches, as a hex digit
/// relative to the loudest of all. None if there is nothing to draw.
fn waveform_bars(levels: &[u64]) -> Option<String> {
    let loudest = levels.iter().copied().max().filter(|m| *m > 0)?;
    let bars = levels.len().min(64);
    (0..bars)
        .map(|i| {
            let part = &levels[i * levels.len() / bars..(i + 1) * levels.len() / bars];
            let level = part.iter().copied().max().unwrap_or(0);
            char::from_digit((level * 15).div_ceil(loudest) as u32, 16)
        })
        .collect()
}

/// Asks the SDK once for each replied-to event the timeline doesn't have.
fn fetch_replies(
    tl: &Arc<Timeline>,
    items: &Vector<Arc<TimelineItem>>,
    fetched: &mut std::collections::HashSet<String>,
) -> Vec<impl Future<Output = ()> + use<>> {
    let mut requests = Vec::new();
    for item in items.iter() {
        let Some(ev) = item.as_event() else { continue };
        let Some(reply) = ev.content().in_reply_to() else {
            continue;
        };
        if !matches!(reply.event, TimelineDetails::Unavailable)
            || outbox::unsent_original(reply.event_id.as_str()).is_some()
        {
            continue;
        }
        let Some(own) = ev.event_id() else { continue };
        if !fetched.insert(own.to_string()) {
            continue;
        }
        let tl = tl.clone();
        let own = own.to_owned();
        let fut = async move {
            if let Err(e) = tl.fetch_details_for_event(&own).await {
                warn!("reply details for {own}: {e}");
            }
        };
        requests.push(fut);
    }
    requests
}

/// Latest read receipt of each author whose message carries one of our
/// reactions, for the tapback "seen" step: in the room's chat, or in the
/// thread of `root`.
async fn author_receipts(
    room: &matrix_sdk::Room,
    items: &eyeball_im::Vector<Arc<TimelineItem>>,
    me: Option<&matrix_sdk::ruma::UserId>,
    root: Option<&matrix_sdk::ruma::OwnedEventId>,
) -> HashMap<String, (String, Option<u64>)> {
    use matrix_sdk::ruma::events::receipt::ReceiptThread;
    let own = root.map_or(ReceiptThread::Main, |r| ReceiptThread::Thread(r.clone()));
    let mut authors = std::collections::BTreeSet::new();
    for i in items {
        if let Some(ev) = i.as_event()
            && me.is_some_and(|me| ev.reactions().iter().any(|(_, by)| by.contains_key(me)))
            && Some(ev.sender()) != me
        {
            authors.insert(ev.sender().to_owned());
        }
    }
    let mut out = HashMap::new();
    for a in authors {
        let threads = [ReceiptThread::Unthreaded, own.clone()];
        if let Some(latest) = latest_receipt(room, &a, threads).await {
            out.insert(a.to_string(), latest);
        }
    }
    out
}

/// The latest of the user's read receipts for these threads: the event ID it
/// names, and when.
async fn latest_receipt(
    room: &matrix_sdk::Room,
    user: &matrix_sdk::ruma::UserId,
    threads: [matrix_sdk::ruma::events::receipt::ReceiptThread; 2],
) -> Option<(String, Option<u64>)> {
    use matrix_sdk::ruma::events::receipt::ReceiptType;
    let mut best: Option<(String, Option<u64>)> = None;
    for thread in threads {
        if let Ok(Some((id, r))) = room
            .load_user_receipt(ReceiptType::Read, &thread, user)
            .await
        {
            let ts = r.ts.map(|t| t.0.into());
            if best.as_ref().is_none_or(|(_, b)| ts > *b) {
                best = Some((id.to_string(), ts));
            }
        }
    }
    best
}

fn send_label(s: &matrix_sdk_ui::timeline::EventSendState) -> String {
    use matrix_sdk_ui::timeline::EventSendState::*;
    match s {
        NotSentYet { .. } => "sending",
        // Recoverable failures go out again once the send queue is
        // re-enabled after the next successful sync.
        SendingFailed {
            is_recoverable: true,
            ..
        } => "sending",
        // So does a reply once its original is sent.
        SendingFailed { error, .. } if outbox::is_parked(error) => "sending",
        SendingFailed { .. } => "failed",
        Sent { .. } => "sent",
    }
    .to_owned()
}

/// Keep delivery and reaction states stable. Only the local event's send_state
/// carries this optional queued upload detail across the existing FRB string.
/// The SDK combines file and thumbnail work, so these units are not bytes.
fn upload_progress(state: &matrix_sdk_ui::timeline::EventSendState) -> Option<String> {
    use matrix_sdk_ui::timeline::EventSendState::NotSentYet;
    let NotSentYet { progress: Some(p) } = state else {
        return None;
    };
    let current = p.progress.current;
    let total = p.progress.total;
    if total == 0 {
        return None;
    }
    let percent = (current.min(total) as u128 * 100) / total as u128;
    Some(format!("sending:{percent}"))
}

/// Whether a message calls on this account (#239): its push rules
/// highlight it, or it names the account in `m.mentions`. `m.mentions.room`
/// alone does not count. Anyone can set it, and it calls on the room only
/// from a sender whose power level allows room notifications, which the
/// push rules behind `highlighted` have already checked. That is the same
/// gate [`LoomClient::can_mention_room`] puts on sending one.
fn calls_on_me(
    highlighted: bool,
    mentions: Option<&matrix_sdk::ruma::events::Mentions>,
    me: Option<&matrix_sdk::ruma::UserId>,
) -> bool {
    highlighted || mentions.is_some_and(|m| me.is_some_and(|me| m.user_ids.contains(me)))
}

/// A message in the few words of a quote or a thread's summary.
fn quote_text(
    content: &TimelineItemContent,
    id: Option<&matrix_sdk::ruma::EventId>,
    polls: &Polls,
) -> String {
    id.filter(|_| is_poll(content))
        .and_then(|id| polls.question(id.as_str()))
        .map(poll_preview)
        .unwrap_or_else(|| strip_reply_fallback(&preview_text(content)).to_owned())
}

fn entry(
    item: &Arc<TimelineItem>,
    items: &Vector<Arc<TimelineItem>>,
    me: Option<&matrix_sdk::ruma::UserId>,
    bridged: &Bridged,
    calls: &Calls,
    polls: &Polls,
) -> Option<TimelineEntry> {
    let ev = item.as_event()?;
    let (kind, mut body) = call_text(ev, me, calls)
        .or_else(|| state_text(ev, me))
        .unwrap_or_else(|| content_text(ev.content()));
    let (poll, poll_edited) = poll(ev, me, polls).unzip();
    if let Some(poll) = &poll {
        body.clone_from(&poll.question);
    }
    let send_state = ev.send_state().map(send_label);
    let event_id = ev.event_id().map(ToString::to_string).unwrap_or_default();
    let mut reaction_states = HashMap::new();
    let mut reaction_bridge = HashMap::new();
    let mut tapbacks = HashMap::new();
    for (k, by) in ev.reactions().iter() {
        let Some(info) = me.and_then(|me| by.get(me)) else {
            continue;
        };
        {
            use matrix_sdk_ui::timeline::EventSendState::*;
            let local = info.send_state.as_ref().map(|s| match s {
                SendingFailed {
                    error,
                    is_recoverable: false,
                } => ("failed", Some(error.to_string())),
                other => (
                    if send_label(other) == "sending" {
                        "sending"
                    } else {
                        "sent"
                    },
                    None,
                ),
            });
            let sent = match &info.send_state {
                Some(Sent { event_id }) => Some(event_id.to_string()),
                Some(_) => None,
                None => bridged.reaction_event(&event_id, k).map(ToOwned::to_owned),
            };
            let local = local.as_ref().map(|(s, e)| (*s, e.clone()));
            tapbacks.insert(
                k.clone(),
                bridged::tapback(
                    bridged,
                    local,
                    sent.as_deref(),
                    ev.sender().as_str(),
                    me.map(|m| m.as_str()).unwrap_or_default(),
                ),
            );
        }
        let bridge = bridged.reaction(&event_id, k);
        let local = info.send_state.as_ref().map(send_label);
        reaction_states.insert(k.clone(), delivery(local.as_deref(), bridge));
        if let Some(b) = bridge {
            reaction_bridge.insert(k.clone(), b.clone());
        }
    }
    let bridge_status = bridged.event(&event_id).cloned();
    let reply = ev.content().in_reply_to().and_then(|r| {
        // An original that was still queued when this was written (#459).
        if let Some(txn) = outbox::unsent_original(r.event_id.as_str()) {
            let original = items
                .iter()
                .rev()
                .filter_map(|i| i.as_event())
                .find(|e| e.transaction_id().is_some_and(|id| id.as_str() == txn))?;
            return Some(ReplyQuote {
                event_id: original
                    .event_id()
                    .map_or_else(|| r.event_id.to_string(), ToString::to_string),
                sender: Some(original.sender().to_string()),
                sender_name: sender_name(original.sender_profile(), original.sender()),
                body: Some(strip_reply_fallback(&preview_text(original.content())).to_owned()),
                media: media_info(original.content()),
            });
        }
        let (sender, sender_name, body, media) = match &r.event {
            TimelineDetails::Ready(e) => (
                Some(e.sender.to_string()),
                sender_name(&e.sender_profile, &e.sender),
                // The SDK leaves `in_reply_to` empty on embedded events, so a
                // quoted reply's own fallback survives `content_text`.
                Some(quote_text(&e.content, Some(&r.event_id), polls)),
                media_info(&e.content),
            ),
            _ => (None, None, None, None),
        };
        Some(ReplyQuote {
            event_id: r.event_id.to_string(),
            sender,
            sender_name,
            body,
            media,
        })
    });
    let my_reactions = ev
        .reactions()
        .iter()
        .filter(|(_, by)| me.is_some_and(|me| by.contains_key(me)))
        .map(|(k, _)| k.clone())
        .collect();
    Some(TimelineEntry {
        id: item.unique_id().0.clone(),
        sender: ev.sender().to_string(),
        sender_name: sender_name(ev.sender_profile(), ev.sender()),
        sender_avatar: match ev.sender_profile() {
            TimelineDetails::Ready(p) => p.avatar_url.as_ref().and_then(|u| avatar_source(u)),
            _ => None,
        },
        body,
        // The SDK dates a local echo from when it loaded it, which after a
        // restart is not when it was written.
        ts: ev
            .local_created_at()
            .unwrap_or_else(|| ev.timestamp())
            .0
            .into(),
        written: ev
            .original_json()
            .and_then(|raw| outbox::written(raw, ev.timestamp().0.into())),
        is_own: ev.is_own(),
        kind,
        event_id: ev.event_id().map(ToString::to_string),
        reply_to: reply.as_ref().map(|r| r.event_id.clone()),
        // A poll's creator may have reworded it since it was voted in.
        edited: ev.content().as_message().is_some_and(|m| m.is_edited())
            || poll_edited.unwrap_or_default(),
        mentions_me: !ev.is_own()
            && calls_on_me(
                ev.is_highlighted(),
                ev.content().as_message().and_then(|m| m.mentions()),
                me,
            ),
        reactions: ev
            .reactions()
            .iter()
            .map(|(k, by)| {
                let mut by: Vec<_> = by.iter().collect();
                by.sort_by_key(|(_, info)| info.timestamp);
                (
                    k.clone(),
                    by.into_iter().map(|(who, _)| who.to_string()).collect(),
                )
            })
            .collect(),
        my_reactions,
        reaction_states,
        reaction_bridge,
        tapbacks,
        delivery: ev
            .is_own()
            .then(|| delivery(send_state.as_deref(), bridge_status.as_ref())),
        send_state: ev.send_state().and_then(upload_progress).or(send_state),
        edit_status: bridged.edit(&event_id).cloned(),
        redaction_status: bridged.redaction(&event_id).cloned(),
        bridge_status,
        read_by: ev.read_receipts().keys().map(ToString::to_string).collect(),
        read_receipts: ev
            .read_receipts()
            .iter()
            .map(|(u, r)| ReadReceipt {
                user_id: u.to_string(),
                ts: r.ts.map(|t| t.0.into()),
            })
            .collect(),
        media: media_info(ev.content()),
        reply,
        thread_root: threads::root_of_item(ev).map(|e| e.to_string()),
        thread: threads::declared(ev, polls),
        geo_uri: ev.content().as_message().and_then(|m| match m.msgtype() {
            MessageType::Location(l) => Some(l.geo_uri.clone()),
            _ => None,
        }),
        html: ev
            .content()
            .as_message()
            .and_then(|m| html_body(m.msgtype())),
        poll,
    })
}

/// What a conversation shows of its entries: none hidden on this device, and
/// none an ignored person sent. The SDK leaves an ignored sender's events to
/// the server, which drops them from later syncs; what is already here goes
/// now. Other people's entries carry what an ignored person said and did,
/// which goes too (#252): a reply to their message keeps its quote as one
/// whose original the timeline does not have, so nothing moves, and they are
/// not among who reacted to a message, who has read it or who voted in its
/// poll. This account
/// (`me`) is never ignored, whatever the list says.
fn shown(
    entries: impl Iterator<Item = TimelineEntry>,
    hidden: &Hidden,
    muted: &Muted,
    me: &str,
) -> Vec<TimelineEntry> {
    let ignored = |user: &str| user != me && muted.contains(user);
    let mut entries: Vec<_> = entries
        .filter(|e| {
            e.event_id.as_ref().is_none_or(|id| !hidden.contains(id))
                && (e.is_own || !ignored(&e.sender))
        })
        .map(|mut e| {
            if muted.is_empty() {
                return e;
            }
            if let Some(quote) = &mut e.reply
                && quote.sender.as_deref().is_some_and(ignored)
            {
                (quote.sender, quote.sender_name) = (None, None);
                (quote.body, quote.media) = (None, None);
            }
            e.reactions.retain(|_, by| {
                by.retain(|who| !ignored(who));
                !by.is_empty()
            });
            e.read_by.retain(|who| !ignored(who));
            e.read_receipts.retain(|r| !ignored(&r.user_id));
            // Nor among who voted in a poll (#237).
            for answer in e.poll.iter_mut().flat_map(|p| &mut p.answers) {
                answer.voters.retain(|who| !ignored(who));
            }
            e
        })
        .collect();
    // The SDK keeps what is not sent yet at the end, but after a restart it
    // lists queued photos after all the queued text. They go out as written.
    if let Some(first) = entries.iter().position(|e| e.event_id.is_none()) {
        entries[first..].sort_by_key(|e| (e.event_id.is_none(), e.ts));
    }
    entries
}

/// A single room summary can need members for bridge, name, avatar, and
/// group decisions. Avoid loading the roster at all for large named rooms
/// that don't need it, and never keep stale member events across summaries.
#[derive(Default)]
struct Roster(
    tokio::sync::OnceCell<Vec<serde_json::Value>>,
    tokio::sync::OnceCell<Option<Headcount>>,
);
impl Roster {
    async fn members(&self, room: &matrix_sdk::Room) -> &[serde_json::Value] {
        self.0
            .get_or_init(|| raw_state(room, "m.room.member"))
            .await
    }

    /// How many are in a room this account has joined, or None while that is
    /// not known. That is never few people: whoever asks takes the careful
    /// side.
    ///
    /// A server's own count comes first. Many servers, Synapse among them,
    /// send one only for a sync that leaves members out, which Loom does not
    /// ask for, and the SDK then says 0. Such a sync carries every member
    /// event, also those behind a gap in the messages, so the stored ones
    /// are everyone as of the last sync once one has brought the whole room.
    /// Until then, such as between accepting an invitation and the next
    /// sync, the store has no more than the inviter told, or what is left of
    /// an earlier stay. The SDK's own mark for a room's members is not asked:
    /// it stays off until something fetches them apart.
    pub(crate) async fn count(&self, room: &matrix_sdk::Room) -> Option<Headcount> {
        *self.1.get_or_init(|| self.counted(room)).await
    }

    async fn counted(&self, room: &matrix_sdk::Room) -> Option<Headcount> {
        if room.state() != matrix_sdk::RoomState::Joined || !room.is_state_fully_synced() {
            return None;
        }
        let mut count = Headcount {
            joined: room.joined_members_count(),
            invited: room.invited_members_count(),
        };
        // This account is in it, so a count of none is no count.
        if count.joined > 0 {
            return Some(count);
        }
        count.invited = 0;
        let mut own = false;
        for member in self.members(room).await {
            match member["content"]["membership"].as_str() {
                Some("join") => {
                    count.joined += 1;
                    own |= member["state_key"] == room.own_user_id().as_str();
                }
                Some("invite") => count.invited += 1,
                Some(_) => {}
                // Nobody can say whether they are here.
                None => return None,
            }
        }
        own.then_some(count)
    }
}

/// How many are in a room: [`Roster::count`]. Bridge bots and this account
/// count too.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct Headcount {
    pub joined: u64,
    pub invited: u64,
}

impl Headcount {
    /// Everyone who has joined or is invited.
    pub fn active(self) -> u64 {
        self.joined.saturating_add(self.invited)
    }
}

/// Reads a state event's raw content without a typed schema, since bridge
/// metadata uses unstable keys.
async fn raw_state(room: &matrix_sdk::Room, kind: &str) -> Vec<serde_json::Value> {
    sourced_state(room, kind)
        .await
        .unwrap_or_default()
        .into_iter()
        .map(|(event, _)| event)
        .collect()
}

/// [`raw_state`], with whether this account's homeserver put each event's
/// sender to it. It did for the state of a room this account has joined.
/// What an invitation carries is stripped state, which the inviter's server
/// wrote, sender and all: nothing about who runs a bridge rests on it
/// (#414). A store that cannot be read is an error, not a room without the
/// event.
async fn sourced_state(
    room: &matrix_sdk::Room,
    kind: &str,
) -> Result<Vec<(serde_json::Value, bool)>> {
    use matrix_sdk::deserialized_responses::RawAnySyncOrStrippedState as R;
    let joined = room.state() == matrix_sdk::RoomState::Joined;
    Ok(room
        .get_state_events(StateEventType::from(kind))
        .await
        .sdk()?
        .into_iter()
        .filter_map(|e| match e {
            R::Sync(raw) => Some((raw.deserialize_as::<serde_json::Value>().ok()?, joined)),
            R::Stripped(raw) => Some((raw.deserialize_as::<serde_json::Value>().ok()?, false)),
        })
        .collect())
}

/// The bridge bot a bridge state event names, when its sender vouches for
/// it. Anyone allowed to send state can write the event, so its `bridgebot`
/// counts only when the sender lives on the same server: mautrix sends
/// m.bridge as the bot or, in DMs, as the ghost, and both live on the
/// bridge's server. A member elsewhere can't name a bot.
fn bridge_bot(event: &serde_json::Value) -> Option<&str> {
    fn server(user: &str) -> Option<&str> {
        user.split_once(':').map(|(_, server)| server)
    }
    let bot = event["content"]["bridgebot"].as_str()?;
    (server(bot).is_some() && server(bot) == event["sender"].as_str().and_then(server))
        .then_some(bot)
}

/// Whether the bridge whose bot is `bot` sent `event`: the bot did, or one
/// of the bridge's own ghosts, `@<bridge>_<id>` beside `@<bridge>bot`. Every
/// bridge an account has puts its users on the same server, so sharing it
/// with the bot ([`bridge_bot`]) does not say the sender is that bridge's
/// (#414).
fn sent_by_bridge(event: &serde_json::Value, bot: &str) -> bool {
    let Some(sender) = event["sender"].as_str() else {
        return false;
    };
    of_bridge(sender, bot)
}

/// Whether `user` is the bridge whose bot is `bot`: that bot or one of its
/// own ghosts.
fn of_bridge(user: &str, bot: &str) -> bool {
    if user == bot {
        return true;
    }
    let (Some((bot, home)), Some((ghost, server))) = (bot.split_once(':'), user.split_once(':'))
    else {
        return false;
    };
    home == server
        && bot
            .strip_suffix("bot")
            .filter(|name| name.len() > 1)
            .and_then(|name| ghost.strip_prefix(name))
            .is_some_and(|rest| rest.starts_with('_'))
}

/// Whether the store has `user` as joined. A member it knows nothing of has
/// not: the weaker answer (#414).
async fn has_joined(room: &matrix_sdk::Room, user: &str) -> bool {
    use matrix_sdk::deserialized_responses::RawAnySyncOrStrippedState as R;
    let Ok(Some(R::Sync(raw))) = room.get_state_event(StateEventType::RoomMember, user).await
    else {
        return false;
    };
    raw.deserialize_as::<serde_json::Value>()
        .is_ok_and(|event| event["content"]["membership"] == "join")
}

/// The bot and the host of the bridge that sent `event`, a bridge event this
/// account's homeserver vouches for, when it is one of this account's and
/// its bot is in the room.
async fn event_host<'e>(
    room: &matrix_sdk::Room,
    accounts: &serde_json::Value,
    event: &'e serde_json::Value,
) -> Option<(&'e str, &'static str)> {
    let bot = bridge_bot(event)?;
    if !sent_by_bridge(event, bot) || !has_joined(room, bot).await {
        return None;
    }
    let claimed = event["content"]["com.beeper.bridge_name"].as_str();
    Some((bot, bridge_host_in(accounts, bot, claimed)?))
}

/// Who in a room is the bridge of this account's that runs it.
#[derive(Debug, Default)]
pub(crate) struct BridgePeople {
    /// The bridge's bot.
    bot: Option<String>,
    /// The server of an on-device bridge of this account's own, which has
    /// nobody else on it ([`own_local_server`]).
    server: Option<String>,
}

impl BridgePeople {
    /// Whether `user` is that bridge: its bot, one of its own ghosts, or
    /// anyone on its own server. Sharing a server with the bot is not
    /// enough: every bridge an account has puts its users on
    /// `beeper.local`, and any of them can be invited.
    pub fn has(&self, user: &matrix_sdk::ruma::UserId) -> bool {
        let user = user.as_str();
        self.bot.as_deref().is_some_and(|bot| of_bridge(user, bot))
            || self
                .server
                .as_deref()
                .is_some_and(|own| user.split_once(':').is_some_and(|(_, at)| at == own))
    }
}

/// Who in `room`, whose joined members are `joined`, is the bridge of this
/// account's that runs it. Everyone else is a Matrix account of its own, or
/// another bridge, that gets the room's keys beside it (#414). It is the
/// bridge [`bridge_info`] names as the host, found by the same evidence.
pub(crate) async fn bridge_people(
    room: &matrix_sdk::Room,
    joined: &[matrix_sdk::ruma::OwnedUserId],
) -> Result<BridgePeople> {
    let accounts = bridge_accounts(&room.client()).await;
    let own_server = |id: &str| {
        let (_, server) = id.split_once(':')?;
        own_local_server(&accounts, server).map(|_| server.to_owned())
    };
    for kind in ["m.bridge", "uk.half-shot.bridge", "com.beeper.bridge"] {
        for (event, vouched) in sourced_state(room, kind).await? {
            if vouched && let Some((bot, _)) = event_host(room, &accounts, &event).await {
                return Ok(BridgePeople {
                    server: own_server(bot),
                    bot: Some(bot.to_owned()),
                });
            }
        }
    }
    if made_by_own_local(room, &accounts).await? {
        return Ok(BridgePeople {
            bot: None,
            server: own_server(room.room_id().as_str()),
        });
    }
    // The bot of a management chat, which has no bridge event: only in a
    // chat with nobody else, as for who runs it.
    let mut others = joined.iter().filter(|user| *user != room.own_user_id());
    if let (Some(bot), None) = (others.next(), others.next())
        && bridge_host_in(&accounts, bot.as_str(), None).is_some()
    {
        return Ok(BridgePeople {
            server: own_server(bot.as_str()),
            bot: Some(bot.to_string()),
        });
    }
    Ok(BridgePeople::default())
}

/// The bridge bots allowed to report delivery status in this room. Whoever
/// may write a bridge event may name themselves here, so which of a server's
/// users sent it ([`sent_by_bridge`]) would keep nobody out: a report only
/// marks a message sent or failed, and says nothing about who can read it.
pub(crate) async fn bridge_bots(room: &matrix_sdk::Room) -> std::collections::HashSet<String> {
    let mut bots = std::collections::HashSet::new();
    for kind in ["m.bridge", "uk.half-shot.bridge", "com.beeper.bridge"] {
        for e in raw_state(room, kind).await {
            if let Some(b) = bridge_bot(&e) {
                bots.insert(b.to_owned());
            }
        }
    }
    bots
}

/// Bridge metadata from room state: the network (`m.bridge` protocol ID),
/// whether the bridge calls the room a DM, and the DM ghost's handles.
struct Bridge {
    account: Option<String>,
    /// What the event that says `account` is a login's says it is on.
    login_network: Option<String>,
    host: Option<&'static str>,
    network: String,
    /// `protocol.displayname` and `protocol.avatar_url`.
    label: Option<String>,
    icon: Option<matrix_sdk::ruma::OwnedMxcUri>,
    direct: Option<bool>,
    name: Option<String>,
    peer: Option<matrix_sdk_base::RoomHero>,
    excluded: std::collections::HashSet<String>,
    /// A guild or workspace channel, not a DM or group DM: Discord and Slack
    /// set the guild or workspace as `network` and mark DMs and group DMs as
    /// room_type dm (bridgev2 Slack also gives its DMs the workspace). Or a
    /// Telegram broadcast channel: see [`is_broadcast`].
    channel: bool,
    /// The guild or workspace of a channel. On any other network, the
    /// community a group sits in (a WhatsApp community, an IRC network):
    /// the name does not make that group a channel, and only says where it
    /// is listed once it is in Channels (#42).
    server: Option<String>,
    /// Every other member is a bridge bot: a bridge's management chat.
    bot: bool,
    /// The room holds a bridge event, or its state could not be read.
    portal: bool,
    identifiers: Vec<String>,
}

/// The network a bridge event's content names. Beeper's per-account rooms
/// carry a bridge UUID, not a protocol.
fn protocol_id(content: &serde_json::Value) -> Option<&str> {
    content["protocol"]["id"]
        .as_str()
        .filter(|id| !id.is_empty() && !(id.len() == 36 && id.matches('-').count() == 4))
}

async fn bridge_info(
    room: &matrix_sdk::Room,
    accounts: &serde_json::Value,
    roster: &Roster,
) -> Bridge {
    let mut network = None;
    let mut label = None;
    let mut icon = None;
    let mut dm = false;
    let mut channel = false;
    let mut telegram = None;
    let mut server = None;
    let mut community = None;
    let mut direct = None;
    let mut legacy_dm = false;
    let mut legacy_peer = None;
    let mut excluded = std::collections::HashSet::new();
    let mut local_ids = Vec::new();
    let mut bridged = false;
    // The bridge bot's ID names its network (@sh-gmessagesbot, @whatsappbot),
    // the last resort when the portal gives only an account UUID and the
    // roster isn't scanned (#102).
    let mut bot_network = None;
    let mut host = None;
    // The network the event that said who runs the bridge names. What a
    // chat's lock says rests on both, so the network beside a host is the
    // one the same vouched-for event gives, not one another member's event
    // claims (#414).
    let mut host_network = None;
    // Its label and mark for that network, by the same rule.
    let mut host_label = None;
    let mut host_icon = None;
    let mut owners = std::collections::BTreeSet::new();
    let mut login_network = None;
    for kind in ["m.bridge", "uk.half-shot.bridge", "com.beeper.bridge"] {
        let Ok(events) = sourced_state(room, kind).await else {
            // Not known to be plain Matrix, so it is not read as that.
            bridged = true;
            continue;
        };
        for (e, vouched) in events {
            let c = &e["content"];
            if c.as_object().is_none_or(|c| c.is_empty()) {
                continue;
            }
            bridged = true;
            label = label.or_else(|| c["protocol"]["displayname"].as_str().and_then(clean_name));
            icon = icon.or_else(|| {
                c["protocol"]["avatar_url"]
                    .as_str()
                    .map(matrix_sdk::ruma::OwnedMxcUri::from)
                    .filter(|u| u.is_valid())
            });
            legacy_dm |= c["com.beeper.room_type"] == "dm";
            if kind != "com.beeper.bridge" {
                dm |= c["com.beeper.room_type"] == "dm";
                if c["network"]["id"].as_str().is_some_and(|g| !g.is_empty())
                    && c["com.beeper.room_type"] != "dm"
                    && !matches!(
                        c["com.beeper.room_type.v2"].as_str(),
                        Some("dm" | "group_dm" | "space")
                    )
                {
                    let name = || c["network"]["displayname"].as_str().and_then(clean_name);
                    if c["protocol"]["id"]
                        .as_str()
                        .is_some_and(|p| p.contains("discord") || p.starts_with("slack"))
                    {
                        channel = true;
                        server = server.or_else(name);
                    } else {
                        community = community.or_else(name);
                    }
                }
                telegram = telegram.or_else(|| telegram_channel(c));
            }
            if let Some(t) = c["com.beeper.room_type.v2"].as_str() {
                direct = Some(t == "dm");
            }
            let account = c["com.beeper.bridge_name"]
                .as_str()
                .and_then(|k| accounts["bridges"].get(k));
            // Only join an account when the receiver is unambiguous in our own bridge state,
            // and that bridge itself says so.
            if let (Some(name), Some(states)) = (
                c["com.beeper.bridge_name"].as_str(),
                account.and_then(|a| a["remoteState"].as_object()),
            ) && vouched
                && sent_by_own(accounts, &e, name)
            {
                let ids: std::collections::BTreeSet<_> = states
                    .values()
                    .filter_map(|s| s["remote_id"].as_str())
                    .filter(|id| !id.is_empty())
                    .collect();
                let receiver = c["channel"]["fi.mau.receiver"]
                    .as_str()
                    .filter(|s| !s.is_empty());
                let id = match receiver {
                    Some(id) if ids.contains(id) => Some(id),
                    None if ids.len() == 1 => ids.first().copied(),
                    _ => None,
                };
                if let Some(id) = id {
                    owners.insert(serde_json::json!([name, id]).to_string());
                    let bot = bridge_bot(&e);
                    login_network = login_network.or_else(|| {
                        protocol_id(c)
                            .or_else(|| account?["bridgeState"]["bridgeType"].as_str())
                            .map(str::to_owned)
                            .or_else(|| bot_protocol(bot?))
                    });
                }
            }
            let id = protocol_id(c);
            if network.is_none() {
                network = id
                    .or_else(|| account?["bridgeState"]["bridgeType"].as_str())
                    .map(str::to_owned);
            }
            // Who runs the bridge is said only by an event the bridge
            // itself sent, in a room its bot is in: the name and the bot it
            // claims are this account's own, which anyone could name.
            if host.is_none()
                && vouched
                && let Some((bot, by)) = event_host(room, accounts, &e).await
            {
                host = Some(by);
                // What this event says, this account's own entry for the
                // bot's bridge, or the network that bot's ID names: never
                // what another event in the room says.
                let claimed = c["com.beeper.bridge_name"].as_str();
                host_network = id
                    .or_else(|| {
                        own_bridges(accounts, bot, claimed)
                            .find_map(|(_, own)| own["bridgeState"]["bridgeType"].as_str())
                    })
                    .map(str::to_owned)
                    .or_else(|| bot_protocol(bot));
                host_label = c["protocol"]["displayname"].as_str().and_then(clean_name);
                host_icon = c["protocol"]["avatar_url"]
                    .as_str()
                    .map(matrix_sdk::ruma::OwnedMxcUri::from)
                    .filter(|u| u.is_valid());
            }
            if let Some(bot) = c["bridgebot"].as_str() {
                excluded.insert(bot.to_owned());
                let Some((local, server)) = bot.split_once(':') else {
                    continue;
                };
                let Some(prefix) = local.strip_suffix("bot") else {
                    continue;
                };
                let name = prefix.trim_start_matches('@').trim_start_matches("sh-");
                bot_network = bot_network.or_else(|| network_name(name));
                let namespace = format!("{prefix}_");
                let mut logins = account
                    .and_then(|a| a["remoteState"].as_object())
                    .into_iter()
                    .flat_map(|states| states.values())
                    .filter_map(|s| s["remote_id"].as_str())
                    .filter(|id| !id.is_empty())
                    .peekable();
                if logins.peek().is_none() {
                    // Without account state, require the ghost profile to confirm the portal receiver.
                    if let Some(receiver) = c["channel"]["fi.mau.receiver"]
                        .as_str()
                        .filter(|id| !id.is_empty())
                    {
                        local_ids.push((namespace.clone(), server.to_owned(), receiver.to_owned()));
                    }
                } else {
                    for remote in logins {
                        excluded.insert(format!("{namespace}{remote}:{server}"));
                        local_ids.push((namespace.clone(), server.to_owned(), remote.to_owned()));
                    }
                }
                // Legacy mautrix-googlechat creates a 1:1 portal as the other person's ghost.
                if id == Some("googlechat")
                    && c["channel"]["id"]
                        .as_str()
                        .is_some_and(|s| s.starts_with("dm:"))
                    && let Some(creator) = c["creator"].as_str()
                    && creator
                        .split_once(':')
                        .is_some_and(|(l, s)| l.starts_with(&namespace) && s == server)
                {
                    legacy_peer = Some(creator.to_owned());
                }
            }
        }
    }
    if bridged {
        for e in raw_state(room, "io.element.functional_members").await {
            if let Some(members) = e["content"]["service_members"].as_array() {
                excluded.extend(
                    members
                        .iter()
                        .filter_map(|id| id.as_str().map(str::to_owned)),
                );
            }
        }
    }
    if let Some((bot, id)) = &telegram
        && !dm
    {
        channel |= is_broadcast(room, bot, id).await;
    }
    let mut identifiers = Vec::new();
    let mut peers = Vec::new();
    let (mut others, mut bots) = (0, 0);
    // A management chat has no portal state: its bot alone says which
    // bridge it is and who runs it.
    let mut manager = None;
    let mut own_join = false;
    let count = roster.count(room).await;
    // Server/management classification keeps its original bounded scan.
    let classify_roster = dm || count.is_none_or(|n| n.joined <= 4);
    if classify_roster || (bridged && (direct == Some(true) || room.name().is_none())) {
        for m in roster.members(room).await {
            let Some(user) = m["state_key"].as_str() else {
                continue;
            };
            let c = &m["content"];
            if c["membership"] != "join" {
                continue;
            }
            if user == room.own_user_id().as_str() {
                own_join = true;
                continue;
            }
            if network.is_none() {
                network = c["com.beeper.bridge.service"]
                    .as_str()
                    .map(ToOwned::to_owned);
            }
            others += 1;
            if c["com.beeper.bridge.is_bridge_bot"] == true {
                bots += 1;
                excluded.insert(user.to_owned());
                manager.get_or_insert_with(|| user.to_owned());
                continue;
            }
            let Some((local, server)) = user.split_once(':') else {
                continue;
            };
            if legacy_peer.as_deref() != Some(user)
                && (excluded.contains(user)
                    || local_ids.iter().any(|(ns, host, remote)| {
                        server == host
                            && local.starts_with(ns)
                            && c["com.beeper.bridge.remote_id"].as_str() == Some(remote)
                    }))
            {
                excluded.insert(user.to_owned());
                continue;
            }
            if bridged && let Ok(id) = matrix_sdk::ruma::UserId::parse(user) {
                peers.push(matrix_sdk_base::RoomHero {
                    display_name: Some(
                        c["displayname"]
                            .as_str()
                            .and_then(clean_name)
                            .unwrap_or_else(|| shown_localpart(user)),
                    ),
                    avatar_url: c["avatar_url"].as_str().map(Into::into),
                    user_id: id,
                });
            }
            if legacy_peer.as_deref().is_some_and(|peer| peer != user) {
                continue;
            }
            if let Some(ids) = c["com.beeper.bridge.identifiers"].as_array() {
                identifiers.extend(ids.iter().filter_map(|v| v.as_str().map(ToOwned::to_owned)));
            }
        }
    }
    // A bot may be the only *known* peer. Only move the room out of Chats
    // when the known members are as many as there are.
    let complete = own_join
        && count
            == Some(Headcount {
                joined: others + 1,
                invited: 0,
            });
    let bot = classify_roster && !dm && !channel && complete && others > 0 && bots == others;
    let mut manages = None;
    if let Some(user) = manager.filter(|_| bot) {
        // This account's own entry for the bot's bridge says what it
        // bridges, as it does for that bridge's chats: a second bridge to
        // one network has a number in its bot's ID (#102).
        let own = own_bridge_entry(accounts, &user);
        let own_type = own
            .and_then(|(_, a)| a["bridgeState"]["bridgeType"].as_str())
            .filter(|t| !t.is_empty())
            .map(str::to_owned);
        let kind = own_type.clone().or_else(|| bot_protocol(&user));
        bot_network = own_type.or(bot_network).or_else(|| kind.clone());
        // The bot that is in the room, whose ID its server vouches for,
        // over a bridge event that names a different one. A member calls
        // itself a bridge bot, so it also has to be the bot of one of this
        // account's own bridges, which says who runs that one.
        // It says so only for a chat with nobody else in it: anyone else
        // there gets what is written to the bot.
        host = (others == 1)
            .then(|| bridge_host_in(accounts, &user, None))
            .flatten();
        // The network is this bot's too, and a label or mark another
        // bot's event left behind is not its.
        host_network = kind;
        manages = own
            .filter(|_| host.is_some())
            .map(|(name, _)| serde_json::json!([name]).to_string());
        host_label = None;
        host_icon = None;
    }
    let peer = if let Some(user) = &legacy_peer {
        peers.iter().find(|p| p.user_id.as_str() == user).cloned()
    } else if peers.len() == 1 && complete {
        peers.first().cloned()
    } else {
        None
    };
    if direct.is_none() {
        if legacy_peer.is_some() {
            direct = Some(true);
        } else if legacy_dm {
            direct = Some(!complete || peers.len() <= 1);
        }
    }
    // An incomplete roster can include several unidentified ghosts. Don't link
    // those accounts to one contact merely because the portal declares a DM.
    if bridged && peer.is_none() {
        identifiers.clear();
    }
    let name = if room.name().is_some() || room.canonical_alias().is_some() {
        None
    } else if legacy_peer.is_some() {
        peer.as_ref().and_then(|p| p.display_name.clone())
    } else if bridged && complete && !peers.is_empty() && peers.len() < others as usize {
        let count = peers.len() as u64 + 1;
        peers.sort_by(|a, b| a.user_id.cmp(&b.user_id));
        peers.truncate(5);
        Some(
            matrix_sdk_base::Room::compute_display_name_with_fields(None, None, peers, count)
                .to_string(),
        )
    } else {
        None
    };
    Bridge {
        login_network: login_network.filter(|_| owners.len() == 1),
        account: if owners.len() == 1 {
            owners.pop_first()
        } else {
            manages.filter(|_| owners.is_empty())
        },
        host,
        // Beside a host stands only what the event that earned it says, or
        // "bridge" when it names no network. A room with no host is read as
        // what any of its events claim, which earns it nothing (#414): one
        // that says it is bridged is never plain Matrix, whose encrypted
        // chats are not marked as readable by a bridge.
        network: if host.is_some() {
            host_network.filter(|n| n != "matrix")
        } else {
            network
                .into_iter()
                .chain(bot_network)
                .find(|n| !bridged || n != "matrix")
        }
        .unwrap_or_else(|| {
            if bridged || host.is_some() {
                "bridge"
            } else {
                "matrix"
            }
            .to_owned()
        }),
        label: if host.is_some() { host_label } else { label },
        icon: if host.is_some() { host_icon } else { icon },
        direct,
        name,
        peer,
        excluded,
        channel: channel && !dm,
        server: server.or(community).filter(|_| !dm),
        bot,
        portal: bridged,
        identifiers,
    }
}

/// The bridge bot and the Telegram channel ID of a portal to a channel or
/// supergroup, which Telegram's IDs do not tell apart. A forum's topic has
/// the topic's ID after the channel's, and is neither.
fn telegram_channel(content: &serde_json::Value) -> Option<(String, String)> {
    let known = |key: &str, plain: &[&str]| {
        content
            .get(key)
            .is_none_or(|v| v.as_str().is_some_and(|t| plain.contains(&t)))
    };
    let telegram = matches!(
        content["protocol"]["id"].as_str(),
        Some("telegram" | "telegramgo")
    );
    if !telegram
        || !known("com.beeper.room_type", &["", "default"])
        || !known("com.beeper.room_type.v2", &["", "default"])
    {
        return None;
    }
    let bot = content["bridgebot"].as_str()?;
    let id = content["channel"]["id"]
        .as_str()?
        .strip_prefix("channel:")?;
    (!id.is_empty() && id.bytes().all(|b| b.is_ascii_digit()))
        .then(|| (bot.to_owned(), id.to_owned()))
}

/// Whether a Telegram portal is a broadcast channel, where only its owners
/// post. The bridge has no word for one, so this goes by the power levels it
/// gives one and nothing else: 42 to send, and 75 for the channel's own
/// ghost, `@telegram_channel-<id>`, which posts there (mautrix-telegram
/// `pkg/connector/chatinfo.go`, the same from v26.04 to v26.12). Both are
/// needed: up to v26.10 a group where only admins may send asked for 42 too,
/// but gave its own ghost no such level. Levels that are missing or anything
/// else make it a chat (#42).
async fn is_broadcast(room: &matrix_sdk::Room, bot: &str, id: &str) -> bool {
    let own_ghost = format!("_channel-{id}");
    raw_state(room, "m.room.power_levels")
        .await
        .iter()
        .any(|e| {
            let levels = &e["content"];
            levels["events_default"].as_i64() == Some(42)
                && levels["users"].as_object().is_some_and(|users| {
                    users.iter().any(|(user, level)| {
                        level.as_i64() == Some(75)
                            && of_bridge(user, bot)
                            && user
                                .split_once(':')
                                .is_some_and(|(local, _)| local.ends_with(&own_ghost))
                    })
                })
        })
}

/// The bridges in this account's `com.beeper.bridge_state` whose bot is
/// `bot`, each with the name it has there: Beeper names a bridge's bot
/// `@<bridge name>bot`, and an on-device `local-<network>` bridge's
/// `@<network>bot`, so a cloud bridge and an on-device one to the same
/// network share a bot's name. An on-device bridge matched by that shared name also
/// has to be the one named by `claimed`, what its own event calls it: a
/// portal the cloud bridge made stays the cloud bridge's after the account
/// has moved the network to a device (#414). One keyed with its account,
/// `local-<network>_ba_<account>`, is only that of the server named for both.
fn own_bridges<'a>(
    accounts: &'a serde_json::Value,
    bot: &'a str,
    claimed: Option<&'a str>,
) -> impl Iterator<Item = (&'a str, &'a serde_json::Value)> {
    let id = bot.strip_prefix('@').and_then(|id| id.split_once(':'));
    let name = id.and_then(|(local, _)| local.strip_suffix("bot"));
    let device = id.and_then(|(_, server)| local_server(server));
    accounts["bridges"]
        .as_object()
        .into_iter()
        .flatten()
        .filter(move |(key, _)| {
            name.is_some_and(|name| {
                *key == name
                    || (key.strip_prefix("local-") == Some(name) && claimed == Some(key.as_str()))
                    || device.is_some_and(|(account, network)| {
                        network == name
                            && claimed == Some(key.as_str())
                            && **key == format!("local-{network}_ba_{account}")
                    })
            })
        })
        .map(|(key, account)| (key.as_str(), account))
}

/// This account's own entry for the bridge whose bot is `bot`, a member of a
/// joined room, with the bridge's name. [`own_bridges`] goes by the bot's
/// name alone, which anyone can take on another server: only Beeper's
/// bridges are on `beeper.local`.
fn own_bridge_entry<'a>(
    accounts: &'a serde_json::Value,
    bot: &'a str,
) -> Option<(&'a str, &'a serde_json::Value)> {
    let (_, server) = bot.split_once(':')?;
    (server == "beeper.local")
        .then(|| own_bridges(accounts, bot, None).next())
        .flatten()
}

/// The network a bridge bot's user ID names: `@sh-gmessagesbot:beeper.local`
/// and `@gmessagesbot:beeper.local` are both `gmessages`.
fn bot_protocol(user: &str) -> Option<String> {
    let (local, _) = user.split_once(':')?;
    let name = local
        .strip_suffix("bot")?
        .trim_start_matches('@')
        .trim_start_matches("sh-");
    network_name(name)
}

/// The part of a bridge bot's ID that names its network, when it is one: a
/// network's ID is plain ASCII, where a user's may hold anything.
fn network_name(name: &str) -> Option<String> {
    (!name.is_empty() && name.chars().all(|c| c.is_ascii_graphic())).then(|| name.to_owned())
}

/// Who runs the bridge whose bot is `bot`, when this account can say.
/// `bot` must come from an event that bridge sent ([`sent_by_bridge`]) and
/// this account's homeserver vouches for, or be a member of a joined room:
/// its ID is all the caller can vouch for.
///
/// Only Beeper's bridges have IDs on `beeper.local`; `beeper.com` has
/// everyone's own account, so a bot there is anyone's, and a bot on any
/// other homeserver says nothing.
///
/// A bot there says who runs its bridge only when it is the bot of a bridge
/// in `accounts`, this account's own `com.beeper.bridge_state`
/// ([`own_bridges`]), which only an account on Beeper has. That entry alone
/// says which kind: on-device when the account calls it `local-<network>`,
/// self-hosted when its state says `isSelfHosted`, and Beeper's otherwise.
/// An entry only named `sh-<network>` is neither: nobody is claimed to run
/// it. What a bridge event calls the bridge, and how its bot is named,
/// decide nothing: anyone can run a bridge called `sh-signal`. A bridge the
/// account's state does not list is nobody's, and a bot two of its bridges
/// share gets the weaker answer (#414).
///
/// `claimed` is what the bridge's own event calls it, and only tells apart
/// the bridges that share the bot's name.
///
/// An on-device bridge may also have a server of its own,
/// `ba_<account>.local-<network>.localhost`, and so does everyone else's.
/// A bot there is this account's bridge only when `accounts` names that
/// server's account ([`own_local_server`]). Any other `.localhost` says
/// nothing.
fn bridge_host_in(
    accounts: &serde_json::Value,
    bot: &str,
    claimed: Option<&str>,
) -> Option<&'static str> {
    let (_, server) = bot.strip_prefix('@')?.split_once(':')?;
    if server.ends_with(".localhost") {
        return own_local_server(accounts, server).map(|_| "local");
    }
    if server != "beeper.local" {
        return None;
    }
    // Every one of them has to say; a missing answer is the weakest.
    let hosts = own_bridges(accounts, bot, claimed)
        .map(|(name, account)| {
            if name.starts_with("local-") {
                Some("local")
            } else if account["bridgeState"]["isSelfHosted"] == true {
                Some("self")
            } else if name.starts_with("sh-") {
                None
            } else {
                Some("beeper")
            }
        })
        .collect::<Option<Vec<_>>>()?;
    if hosts.contains(&"beeper") {
        return Some("beeper");
    }
    hosts.first().copied()
}

/// Whether `bot` is the bot of one of this account's own bridges, whoever
/// runs it: [`bridge_host_in`] without the question of who. The same holds
/// for what the caller has to vouch for.
fn own_bridge_bot(accounts: &serde_json::Value, bot: &str, claimed: Option<&str>) -> bool {
    let Some((name, server)) = bot.strip_prefix('@').and_then(|b| b.split_once(':')) else {
        return false;
    };
    // The bridge's contacts live on that server too; its bot has its name.
    if server.ends_with(".localhost") {
        return own_local_server(accounts, server)
            .is_some_and(|network| name.strip_suffix("bot") == Some(network));
    }
    server == "beeper.local" && own_bridges(accounts, bot, claimed).next().is_some()
}

/// Whether the bridge this account calls `name` sent `event`, a bridge event
/// this account's homeserver vouches for. A room is filed under one of its
/// logins, with the name and settings chosen for it, by this alone: anyone
/// who may write state can name the bridge and the login. Unlike
/// [`from_own_bridge`] it does not ask for the bot's membership, which may
/// not have been synced, as nothing the lock says rests on it.
///
/// Only a bridge in this account's `com.beeper.bridge_state` has logins to
/// file under, so an account on any other homeserver, which has no such
/// state, loses nothing here.
fn sent_by_own(accounts: &serde_json::Value, event: &serde_json::Value, name: &str) -> bool {
    bridge_bot(event).is_some_and(|bot| {
        sent_by_bridge(event, bot)
            && own_bridge_bot(accounts, bot, Some(name))
            && own_bridges(accounts, bot, Some(name)).any(|(own, _)| own == name)
    })
}

/// Whether one of this account's own bridges sent `event`, a bridge event
/// this account's homeserver vouches for, with its bot in the room.
async fn from_own_bridge(
    room: &matrix_sdk::Room,
    accounts: &serde_json::Value,
    event: &serde_json::Value,
) -> bool {
    let claimed = event["content"]["com.beeper.bridge_name"].as_str();
    match bridge_bot(event) {
        Some(bot) => {
            sent_by_bridge(event, bot)
                && own_bridge_bot(accounts, bot, claimed)
                && has_joined(room, bot).await
        }
        None => false,
    }
}

const FILL_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(15);
const FILL_STALE: std::time::Duration = std::time::Duration::from_secs(10);
const FILL_CONCURRENCY: usize = 8;

/// Has the SDK date an invite that came before it listened to the room, as a
/// room's first one does: it dates one only on hearing that this account's
/// membership changed. Without a time the row would sort below every chat.
async fn date_invite(room: &matrix_sdk::Room) {
    use matrix_sdk_base::RoomInfoNotableUpdateReasons as R;
    if room.state() == matrix_sdk::RoomState::Invited && (**room).latest_event().is_none() {
        let _ = room
            .update_and_save_room_info(|info| (info, R::MEMBERSHIP))
            .await;
    }
}

/// What fetching a room's preview needs, so that the room list can do it by
/// itself.
struct Previews {
    client: Client,
    fill: Arc<Mutex<FillState>>,
    unread: UnreadRooms,
    changes: tokio::sync::broadcast::Sender<Stale>,
    rescued: Arc<Mutex<std::collections::HashSet<String>>>,
    ignored: tokio::sync::watch::Sender<Muted>,
    hidden: tokio::sync::watch::Sender<Hidden>,
}

impl Previews {
    /// Whether the room's lost preview was asked for, without an answer.
    fn failed(&self, id: &matrix_sdk::ruma::RoomId) -> bool {
        let fill = self.fill.lock().unwrap();
        fill.lost.contains(id) && fill.failed_at.contains_key(id)
    }

    /// For a room with no previewable latest event, or whose unread count
    /// nothing here explains (see [`unread_is_old`]), fetches its newest
    /// events once so the room list gets a preview and time without the
    /// room being opened. Gives up after [`FILL_TIMEOUT`]: the room then
    /// keeps an empty preview and counts as done, so one stuck room never
    /// holds up the rest.
    async fn fill(&self, room: &matrix_sdk::Room) -> Result<()> {
        // Nothing of a room is asked for before its invite is accepted (#242).
        if unanswered(room) {
            return Ok(());
        }
        // Lazy loading skips the member events that name who left.
        if is_alone(room) && !room.are_members_synced() && room.sync_members().await.is_ok() {
            let _ = self.changes.send(Stale {
                rooms: [room.room_id().to_owned()].into(),
                ..Default::default()
            });
        }
        // A latest event timestamp alone is not a preview: rooms whose newest
        // events are state, membership, receipts or unknown types have one and
        // no text.
        let ignores = self.fill.lock().unwrap().ignores(&self.ignored);
        let muted = self.ignored.borrow().clone();
        let hidden = self.hidden.borrow().clone();
        let old = unread_is_old(room, &muted, &self.unread).await;
        if local_bridge(room.room_id()).is_some()
            || !old && has_preview(room, &muted, &hidden).await
        {
            self.fill.lock().unwrap().lost.remove(room.room_id());
            return Ok(());
        }
        {
            let mut fill = self.fill.lock().unwrap();
            if !fill.can_fetch(room.room_id(), old, ignores) {
                return Ok(());
            }
            fill.pending
                .insert(room.room_id().to_owned(), Instant::now());
        }
        let fetch = async {
            let (cache, _drop) = self
                .client
                .event_cache()
                .context("event cache")?
                .room(room.room_id())
                .await
                .sdk()?;
            // A batch of 20 gets past trailing state, reactions and receipts
            // to a message in most rooms; rooms that end in a run of joins
            // (bridged groups) need a few more. The timeout covers all pages.
            let mut seen = cache.events().await.sdk()?;
            seen.reverse(); // cache is oldest first, backward pages newest first
            for _ in 0..3 {
                if seen
                    .iter()
                    .find_map(|e| fallback_heard(e, &muted, &hidden))
                    .is_some()
                {
                    break;
                }
                let out = cache.pagination().run_backwards_once(20).await.sdk()?;
                seen.extend(out.events);
                if out.reached_start {
                    break;
                }
            }
            anyhow::Ok(seen)
        };
        let res = matrix_sdk_common::timeout::timeout(fetch, FILL_TIMEOUT).await;
        {
            let mut fill = self.fill.lock().unwrap();
            fill.pending.remove(room.room_id());
            if matches!(&res, Ok(Ok(_))) {
                fill.completed.insert(room.room_id().to_owned(), ignores);
                fill.lost.remove(room.room_id());
                fill.failed_at.remove(room.room_id());
            } else {
                fill.failed_at
                    .insert(room.room_id().to_owned(), Instant::now());
            }
        }
        if !matches!(&res, Ok(Ok(_))) {
            // The room list stops showing this room as loading (#330).
            let _ = self.changes.send(Stale {
                rooms: [room.room_id().to_owned()].into(),
                ..Default::default()
            });
        }
        let events = match res {
            Ok(Ok(events)) => events,
            Ok(Err(e)) => {
                warn!(room = %room.room_id(), "preview fill: {e}");
                return Err(e);
            }
            Err(_) => {
                warn!(room = %room.room_id(), "preview fill timed out");
                self.fill
                    .lock()
                    .unwrap()
                    .timed_out
                    .push(room.room_id().to_string());
                return Ok(());
            }
        };
        let _ = self.changes.send(Stale {
            rooms: [room.room_id().to_owned()].into(),
            ..Default::default()
        });
        rescue_utds(&self.client, &self.rescued, room.room_id(), &events).await;
        Ok(())
    }
}

#[derive(Default)]
struct FillState {
    running: bool,
    again: bool,
    total: u32,
    done: u32,
    started: Option<Instant>,
    pending: HashMap<OwnedRoomId, Instant>,
    /// The rooms filled, and [`FillState::ignores`] as of then.
    completed: HashMap<OwnedRoomId, u64>,
    /// Rooms whose row had a preview and lost it, to a gap or otherwise, to
    /// be filled once more.
    lost: std::collections::HashSet<OwnedRoomId>,
    ignored: Option<tokio::sync::watch::Receiver<Muted>>,
    ignores: u64,
    failed_at: HashMap<OwnedRoomId, Instant>,
    timed_out: Vec<String>,
}

impl FillState {
    /// A fill of this room has finished at least once, found a message or
    /// not, or failed.
    fn tried(&self, id: &matrix_sdk::ruma::RoomId) -> bool {
        self.completed.contains_key(id) || self.failed_at.contains_key(id)
    }

    /// How often the ignore list has been seen to change.
    fn ignores(&mut self, ignored: &tokio::sync::watch::Sender<Muted>) -> u64 {
        let list = self.ignored.get_or_insert_with(|| ignored.subscribe());
        if list.has_changed().unwrap_or(false) {
            list.borrow_and_update();
            self.ignores += 1;
        }
        self.ignores
    }

    /// Whether to fetch a room: once, once more after each change of the
    /// ignore list if that left its unread count `old`, and once more each
    /// time its preview is lost.
    fn can_fetch(&self, id: &matrix_sdk::ruma::RoomId, old: bool, ignores: u64) -> bool {
        !self.pending.contains_key(id)
            && (self.lost.contains(id)
                || self
                    .completed
                    .get(id)
                    .is_none_or(|then| old && *then != ignores))
            && self
                .failed_at
                .get(id)
                .is_none_or(|at| at.elapsed() >= FILL_TIMEOUT)
    }
}

#[derive(Clone, Debug, Default)]
pub struct FillProgress {
    pub done: u32,
    pub total: u32,
    pub ms: u64,
    pub stale: Vec<String>,
    pub timed_out: Vec<String>,
}

/// A room, and in it a thread's root for the thread's own timeline.
type TimelineKey = (OwnedRoomId, Option<matrix_sdk::ruma::OwnedEventId>);

/// The account's ignore list: user IDs whose messages are left out.
type Muted = std::collections::BTreeSet<String>;

/// "Delete for me": the IDs of the events this account no longer shows.
type Hidden = std::collections::HashSet<String>;

/// A preview read from a cached event: its sender, text, timestamp and order.
type Fallback = (Option<String>, String, Option<u64>, Option<u64>);

/// Whether this is a message deleted for this account, or an edit of one.
fn deleted_for_me(e: &matrix_sdk::deserialized_responses::TimelineEvent, hidden: &Hidden) -> bool {
    if hidden.is_empty() {
        return false;
    }
    if e.event_id().is_some_and(|id| hidden.contains(id.as_str())) {
        return true;
    }
    let content = e.raw().get_field::<serde_json::Value>("content");
    content.ok().flatten().is_some_and(|c| {
        let relation = &c["m.relates_to"];
        relation["rel_type"].as_str() == Some("m.replace")
            && relation["event_id"]
                .as_str()
                .is_some_and(|id| hidden.contains(id))
    })
}

/// [`fallback`], passing over anyone on the ignore list (#252) and what was
/// deleted for this account.
fn fallback_heard(
    e: &matrix_sdk::deserialized_responses::TimelineEvent,
    muted: &Muted,
    hidden: &Hidden,
) -> Option<Fallback> {
    if deleted_for_me(e, hidden) {
        return None;
    }
    fallback(e).filter(|(sender, ..)| sender.as_ref().is_none_or(|s| !muted.contains(s)))
}

fn is_poll_start(e: &matrix_sdk::deserialized_responses::TimelineEvent) -> bool {
    let kind = e.raw().get_field::<&str>("type").ok().flatten();
    matches!(kind, Some("org.matrix.msc3381.poll.start" | "m.poll.start"))
}

/// Who wrote a room's unread messages, from when the SDK last had them all.
///
/// It forgets every room's messages once the server has a changed ignore
/// list, and keeps the number it had counted until the room has something
/// new. By then only this says how many of them were an ignored person's.
struct UnreadBy {
    count: u64,
    /// The message this account had read up to.
    read: Option<matrix_sdk::ruma::OwnedEventId>,
    by: HashMap<String, u64>,
}

type UnreadRooms = Arc<Mutex<HashMap<OwnedRoomId, UnreadBy>>>;

impl UnreadBy {
    fn count_by(&self, people: &Muted) -> u64 {
        people.iter().filter_map(|user| self.by.get(user)).sum()
    }
}

/// Who wrote this, if the SDK counts it as an unread message. Its own rule
/// (`marks_as_unread`) is private; the tests hold the two together.
fn unread_from(e: &matrix_sdk::deserialized_responses::TimelineEvent) -> Option<String> {
    use matrix_sdk::ruma::events::{MessageLikeEventType as T, relation::RelationType};
    use matrix_sdk_common::serde_helpers::extract_relation;
    let raw = e.raw();
    let kind = raw.get_field::<T>("type").ok().flatten()?;
    let message = matches!(
        kind,
        T::Message
            | T::PollStart
            | T::UnstablePollStart
            | T::PollEnd
            | T::UnstablePollEnd
            | T::RoomEncrypted
            | T::RoomMessage
            | T::Sticker
    );
    let edit = matches!(extract_relation(raw), Some((RelationType::Replacement, _)));
    let unsigned = raw
        .get_field::<serde_json::Value>("unsigned")
        .ok()
        .flatten();
    let deleted = unsigned.is_some_and(|u| u["redacted_because"].is_object());
    if !message || edit || deleted {
        return None;
    }
    e.sender().map(|user| user.to_string())
}

/// The room's messages this account has not read, without those of anyone on
/// its ignore list, whom the SDK counts too (#252).
async fn unread_heard(room: &matrix_sdk::Room, muted: &Muted, unread: &UnreadRooms) -> u64 {
    let count = room.num_unread_messages();
    if count == 0 {
        return 0;
    }
    let mut now = UnreadBy {
        count: 0,
        read: room.read_receipts().latest_active.map(|r| r.event_id),
        by: HashMap::new(),
    };
    if let Some(ec) = room.client().event_cache()
        && let Ok((cache, _keep)) = ec.room(room.room_id()).await
    {
        let me = room.own_user_id();
        // Newest first, back to where the SDK stops: what was read last, or
        // anything this account sent.
        let read = |e: &matrix_sdk::deserialized_responses::TimelineEvent| {
            let id = e.event_id();
            let mine = e.sender().as_deref() == Some(me);
            (id.is_some() && (mine || id == now.read.as_deref())).then_some(())
        };
        let (mut total, mut by) = (0, HashMap::new());
        let _ = cache
            .rfind_map_event_in_memory_by(|e| {
                let end = read(e);
                if end.is_none()
                    && let Some(from) = unread_from(e)
                {
                    total += 1;
                    *by.entry(from).or_default() += 1;
                }
                end
            })
            .await;
        (now.count, now.by) = (total, by);
    }
    let mut unread = unread.lock().unwrap();
    // The SDK has yet to count what just arrived.
    if now.count >= count {
        let heard = (now.count - now.count_by(muted)).min(count);
        unread.insert(room.room_id().to_owned(), now);
        return heard;
    }
    // It no longer has them all here.
    let known = unread
        .get(room.room_id())
        .filter(|known| known.count == count && known.read == now.read)
        .unwrap_or(&now);
    count.saturating_sub(known.count_by(muted))
}

/// Whether the SDK's unread count of this room may be of messages by people
/// ignored since, with none of them left here to tell. Fetching the newest
/// ones has it count again.
async fn unread_is_old(room: &matrix_sdk::Room, muted: &Muted, unread: &UnreadRooms) -> bool {
    let count = room.num_unread_messages();
    if muted.is_empty() || count == 0 {
        return false;
    }
    let read = room.read_receipts().latest_active.map(|r| r.event_id);
    if let Some(known) = unread.lock().unwrap().get(room.room_id())
        && known.count == count
        && known.read == read
    {
        return false;
    }
    forgotten(room).await
}

/// Whether the SDK has none of this joined room's messages.
async fn forgotten(room: &matrix_sdk::Room) -> bool {
    if let Some(ec) = room.client().event_cache()
        && let Ok((cache, _keep)) = ec.room(room.room_id()).await
    {
        let any = cache.rfind_map_event_in_memory_by(|_| Some(())).await;
        return matches!(any, Ok(None));
    }
    false
}

/// Preview of a cached event. Callers scan newest first.
fn fallback(e: &matrix_sdk::deserialized_responses::TimelineEvent) -> Option<Fallback> {
    let v = e.raw().deserialize_as::<serde_json::Value>().ok()?;
    if v.get("state_key").is_some() {
        return None;
    }
    let mut c = &v["content"];
    // An edit's own body is "* " and the text, for clients that show no edits.
    if v["type"] == "m.room.message"
        && c["m.relates_to"]["rel_type"] == "m.replace"
        && c["m.new_content"].is_object()
    {
        c = &c["m.new_content"];
    }
    let text = match v["type"].as_str().unwrap_or_default() {
        "m.room.encrypted" => "Encrypted message".to_owned(),
        "m.room.message" => match c["msgtype"].as_str().unwrap_or_default() {
            "m.image" => "Photo".into(),
            "m.video" => "Video".into(),
            "m.audio" => "Voice message".into(),
            "m.file" => "File".into(),
            "m.location" => "Location".into(),
            _ => match (
                c["format"].as_str(),
                c["formatted_body"].as_str(),
                c["body"].as_str(),
            ) {
                (Some("org.matrix.custom.html"), Some(h), _)
                    if let text = html_text(h)
                        && !text.is_empty() =>
                {
                    text
                }
                // A reply's body may open with the message it answers,
                // whoever wrote that.
                (_, _, Some(b)) if c["m.relates_to"]["m.in_reply_to"].is_object() => {
                    strip_reply_fallback(b).to_owned()
                }
                (_, _, Some(b)) if !b.is_empty() => b.to_owned(),
                _ => "Message".into(),
            },
        },
        "m.sticker" => "Sticker".into(),
        // A new poll names the row with its question; a vote, an edit or
        // its end does not.
        "org.matrix.msc3381.poll.start"
            if c["m.relates_to"]["rel_type"].as_str() != Some("m.replace") =>
        {
            poll_preview(
                c["org.matrix.msc3381.poll.start"]["question"]["org.matrix.msc1767.text"]
                    .as_str()
                    .unwrap_or_default(),
            )
        }
        // A deleted one has nothing left to name.
        "m.poll.start"
            if c["m.poll"].is_object()
                && c["m.relates_to"]["rel_type"].as_str() != Some("m.replace") =>
        {
            poll_preview(
                c["m.poll"]["question"]["m.text"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .find(|t| t["mimetype"].as_str().is_none_or(|m| m == "text/plain"))
                    .and_then(|t| t["body"].as_str())
                    .unwrap_or_default(),
            )
        }
        "m.reaction" => format!(
            "Reacted {}",
            c["m.relates_to"]["key"].as_str().unwrap_or_default()
        ),
        "m.room.redaction" => "Message deleted".into(),
        // The same words as the timeline's call lines (#254).
        "m.call.invite" => calls::Media::of_invite(c).title().into(),
        "m.rtc.notification" => calls::Media::of_intent(c["m.call.intent"].as_str())
            .title()
            .into(),
        t if t.starts_with("m.call.") || t.ends_with("call.notify") => "Call".into(),
        // State and membership never name a row (Beeper skips them).
        _ => return None,
    };
    Some((
        v["sender"].as_str().map(str::to_owned),
        text,
        v["origin_server_ts"].as_u64(),
        v["unsigned"]["com.beeper.hs.order"].as_u64(),
    ))
}

/// The SDK fetches a backup key only when an event first fails to decrypt.
/// Events that failed before recovery, or that later load from the store,
/// never ask again; this downloads their keys and has the event cache retry.
async fn rescue_utds(
    client: &Client,
    tried: &Mutex<std::collections::HashSet<String>>,
    room_id: &matrix_sdk::ruma::RoomId,
    events: &[matrix_sdk::deserialized_responses::TimelineEvent],
) {
    use matrix_sdk::encryption::backups::BackupState;
    if client.encryption().backups().state() != BackupState::Enabled {
        return;
    }
    let sessions: std::collections::BTreeSet<String> = events
        .iter()
        // Field reads skip the bodies of every event that isn't encrypted.
        .filter_map(|e| {
            let raw = e.raw();
            if raw.get_field::<String>("type").ok()??.as_str() != "m.room.encrypted" {
                return None;
            }
            raw.get_field::<serde_json::Value>("content").ok()??["session_id"]
                .as_str()
                .map(ToOwned::to_owned)
        })
        .collect();
    rescue_sessions(client, tried, room_id, sessions).await;
}

async fn rescue_sessions(
    client: &Client,
    tried: &Mutex<std::collections::HashSet<String>>,
    room_id: &matrix_sdk::ruma::RoomId,
    mut sessions: std::collections::BTreeSet<String>,
) {
    use matrix_sdk::encryption::backups::BackupState;
    if client.encryption().backups().state() != BackupState::Enabled {
        return;
    }
    sessions.retain(|s| tried.lock().unwrap().insert(format!("{room_id}|{s}")));
    if sessions.is_empty() {
        return;
    }
    for s in &sessions {
        if let Err(e) = client
            .encryption()
            .backups()
            .download_room_key(room_id, s)
            .await
        {
            warn!("backup key {s}: {e}");
        }
    }
    if let Some(ec) = client.event_cache() {
        ec.request_decryption(matrix_sdk::event_cache::DecryptionRetryRequest {
            room_id: room_id.to_owned(),
            utd_session_ids: sessions.into_iter().collect(),
            refresh_info_session_ids: Default::default(),
        });
    }
}

fn is_state(c: &TimelineItemContent) -> bool {
    matches!(
        c,
        TimelineItemContent::MembershipChange(_)
            | TimelineItemContent::ProfileChange(_)
            | TimelineItemContent::OtherState(_)
            | TimelineItemContent::FailedToParseState { .. }
    )
}

/// [`deleted_for_me`] for the SDK's latest event.
fn latest_deleted_for_me(
    latest: &matrix_sdk::latest_events::LatestEventValue,
    hidden: &Hidden,
) -> bool {
    matches!(latest, matrix_sdk::latest_events::LatestEventValue::Remote(e)
        if deleted_for_me(e, hidden))
}

/// Whether the room list already has a real (non-state) latest event.
async fn has_preview(room: &matrix_sdk::Room, muted: &Muted, hidden: &Hidden) -> bool {
    if latest_deleted_for_me(&(**room).latest_event(), hidden) {
        return false;
    }
    match RoomExt::latest_event(room).await {
        // An ignored person's message is no preview: look further back.
        LatestEventValue::Remote { sender, .. } if muted.contains(sender.as_str()) => false,
        LatestEventValue::Remote { content, .. } | LatestEventValue::Local { content, .. } => {
            !is_state(&content)
        }
        LatestEventValue::RemoteInvite { .. } => true,
        LatestEventValue::None => false,
    }
}

/// What a room's row says its network is.
#[cfg(test)]
pub(crate) async fn network_of(room: &matrix_sdk::Room) -> String {
    summarize(room, &serde_json::Value::Null).await.network
}

/// Beeper's bridge accounts, which `bridge_info` reads to tell this
/// account's own ghosts from other people.
async fn bridge_accounts(client: &Client) -> serde_json::Value {
    client
        .account()
        .account_data_raw("com.beeper.bridge_state".into())
        .await
        .ok()
        .flatten()
        .and_then(|raw| raw.deserialize_as::<serde_json::Value>().ok())
        .unwrap_or_default()
}

/// Who a room is with, for the inbox and notifications alike: the SDK alone
/// counts bridge bots and ghosts as people ("Petra, and 2 others") and
/// misses DMs that only the bridge declares.
struct Identity {
    name: String,
    is_direct: bool,
    avatar: Option<matrix_sdk::ruma::OwnedMxcUri>,
    /// Nobody else is in the room.
    alone: bool,
    /// Alone, and nobody is known to have left.
    solo: bool,
    bridge: Bridge,
}

async fn identity(
    room: &matrix_sdk::Room,
    accounts: &serde_json::Value,
    roster: &Roster,
) -> Identity {
    let name = match room.cached_display_name() {
        Some(n) => Ok(n),
        None => room.display_name().await,
    };
    let name = match name {
        Ok(n) => people_name(room, &n).await.unwrap_or_else(|| n.to_string()),
        Err(e) => {
            warn!("display name: {e}");
            String::new()
        }
    };
    let mut bridge = bridge_info(room, accounts, roster).await;
    let present = if is_alone(room) {
        present_name(room, &bridge.excluded, roster).await
    } else {
        None
    };
    let alone = is_alone(room) && present.is_none();
    let is_direct = match bridge.direct {
        Some(value) => value,
        None => {
            room.is_direct().await.unwrap_or(false)
                && !has_other_people(room, &bridge.excluded, roster).await
        }
    };
    // An emptied photo is no photo: the person's own one still applies.
    let avatar = match room.avatar_url().filter(|u| u.is_valid()) {
        Some(u) => Some(u),
        None if is_direct => match &bridge.peer {
            Some(p) if p.avatar_url.as_ref().is_some_and(|u| u.is_valid()) => p.avatar_url.clone(),
            peer => {
                dm_avatar(
                    room,
                    &bridge.excluded,
                    peer.as_ref().map(|p| p.user_id.as_str()),
                    roster,
                )
                .await
            }
        },
        // A two-person room that isn't a DM (Beeper's "PetalCat", outside
        // m.direct) shows the other person's photo, as Element does (#118).
        None => sole_other_avatar(room, &bridge.excluded, roster).await,
    };
    let former = if alone {
        former_members(room, &bridge.excluded, roster).await
    } else {
        None
    };
    // Only you, and nobody known to have left: Beeper's "Notes to self".
    // Rooms everyone left keep their former members' names (#114).
    // A bot is not named there, and anyone can say that of themselves: when
    // others were here, it takes a room of this account's own making.
    let solo = bridge.name.is_none()
        && former.is_none()
        && present.is_none()
        && local_bridge(room.room_id()).is_none()
        && roster.count(room).await
            == Some(Headcount {
                joined: 1,
                invited: 0,
            })
        && match made_by(room).await {
            Some(who) if who == room.own_user_id().as_str() => true,
            // A server that counts may not have told who made it.
            _ => room.joined_members_count() > 0 && !others_left(room, roster).await,
        };
    // The server knows an on-device bridge's room by this account alone.
    let nameless = alone
        && room.state() == matrix_sdk::RoomState::Joined
        && bridge.name.is_none()
        && former.is_none()
        && local_bridge(room.room_id()).is_some();
    let name = match bridge.name.take() {
        Some(name) => name,
        // Beeper's own label wins over a name there, and its server counts.
        // Anywhere else a name is what someone called the room.
        None if solo
            && (room.joined_members_count() > 0
                || room.name().is_none() && room.canonical_alias().is_none()) =>
        {
            NOTES_TO_SELF.to_owned()
        }
        None => present.or(former).unwrap_or(name),
    };
    // Other people write it, and it is drawn beside this app's own words.
    let mut name = pins::clean_line(&name, room_details::NAME_LIMIT);
    if nameless {
        name.clear();
    } else if name.is_empty() {
        name = shown_id(room.room_id().as_str());
    }
    Identity {
        name,
        is_direct,
        avatar,
        alone,
        solo,
        bridge,
    }
}

/// A joined Matrix space.
struct Space {
    name: Option<String>,
    children: std::collections::HashSet<OwnedRoomId>,
    /// Someone else has joined it too: [`shared_with_people`]. One that only
    /// this account is in is often a folder of its own, not a community
    /// (#42). False while the member count is not known.
    shared: bool,
}

/// Every joined Matrix space with its name and the rooms it lists, read
/// once and kept between room-list passes. Asking each space about each
/// room cost a store read per space per room, and on the web every read is
/// an IndexedDB round trip on the page's only thread (#100, #248).
#[derive(Default)]
struct Spaces(HashMap<OwnedRoomId, Space>);

impl Spaces {
    async fn read(client: &Client) -> Self {
        let mut spaces = Self::default();
        let joined: Vec<_> = client
            .joined_rooms()
            .into_iter()
            .filter(|r| r.is_space())
            .map(|r| r.room_id().to_owned())
            .collect();
        spaces.refresh(client, &joined).await;
        spaces
    }

    fn has(&self, id: &matrix_sdk::ruma::RoomId) -> bool {
        self.0.contains_key(id)
    }

    /// Reads `ids` again: one store read for all of a space's children. A
    /// space that was left, or a room that is no space, is dropped.
    async fn refresh(&mut self, client: &Client, ids: &[OwnedRoomId]) {
        for id in ids {
            self.0.remove(id);
            let Some(space) = client
                .get_room(id)
                .filter(|r| r.is_space() && r.state() == matrix_sdk::RoomState::Joined)
            else {
                continue;
            };
            use matrix_sdk::deserialized_responses::RawAnySyncOrStrippedState as R;
            let mut children = std::collections::HashSet::new();
            // The space's own `m.space.child` decides, since anyone in a room
            // can claim a parent from inside it.
            for raw in space
                .get_state_events(StateEventType::SpaceChild)
                .await
                .unwrap_or_default()
            {
                let R::Sync(raw) = raw else { continue };
                let Ok(e) = raw.deserialize_as::<serde_json::Value>() else {
                    continue;
                };
                // A child without `via` has been removed from the space.
                if e["content"]["via"]
                    .as_array()
                    .is_some_and(|v| !v.is_empty())
                    && let Some(Ok(child)) =
                        e["state_key"].as_str().map(matrix_sdk::ruma::RoomId::parse)
                    && child != *id
                {
                    children.insert(child);
                }
            }
            // Only a name someone gave the space. The SDK calls a space
            // without one after its members, or "Empty Room", which is no
            // place to list a room under (#42).
            use matrix_sdk::RoomDisplayName as N;
            let name = match space.cached_display_name() {
                Some(n) => Some(n),
                None => space.display_name().await.ok(),
            };
            let name = match name {
                Some(N::Named(n) | N::Aliased(n)) => clean_name(&n),
                _ => None,
            };
            let shared = shared_with_people(&space).await;
            self.0.insert(
                id.clone(),
                Space {
                    name,
                    children,
                    shared,
                },
            );
        }
    }

    /// The named spaces that list `room`. One without a name says nothing
    /// about where a room belongs.
    fn listing<'a>(
        &'a self,
        room: &'a matrix_sdk::ruma::RoomId,
    ) -> impl Iterator<Item = &'a OwnedRoomId> {
        self.0
            .iter()
            .filter(move |(_, s)| s.name.is_some() && s.children.contains(room))
            .map(|(id, _)| id)
    }

    /// Whether a named space that other people are in lists `room`.
    fn shares(&self, room: &matrix_sdk::ruma::RoomId) -> bool {
        self.listing(room).any(|space| self.0[space].shared)
    }

    /// The Matrix space `room` sits in, by name; the first by name when it
    /// sits in several. A room in a space inside a space belongs to the
    /// outermost one, as a channel in a Discord category belongs to the
    /// server (#248).
    fn of(&self, room: &matrix_sdk::ruma::RoomId) -> Option<String> {
        let direct: Vec<_> = self.listing(room).collect();
        let mut outermost = Vec::new();
        let mut seen = std::collections::HashSet::new();
        let mut climb = direct.clone();
        while let Some(space) = climb.pop() {
            if !seen.insert(space) {
                continue;
            }
            let before = climb.len();
            climb.extend(self.listing(space));
            if climb.len() == before {
                outermost.push(space);
            }
        }
        // Spaces that only list each other have no outermost one.
        if outermost.is_empty() {
            outermost = direct;
        }
        outermost
            .into_iter()
            .filter_map(|space| self.0[space].name.clone())
            .min()
    }
}

/// Whether a room that a space lists is plainly the space's and not a private
/// chat of two that nobody marked direct (#42): more than two people are in
/// it or invited, or its join rule lets in people nobody invited. While the
/// count is not known the room stays in Chats, whatever its join rule.
///
/// The service members the room declares, such as a helper bot, are no
/// people. All of them are taken off, not `active_service_members_count`:
/// that leaves out one whose membership has not been loaded, and the room
/// would move for a bot. One that has left makes the count too low, which
/// only keeps the room in Chats.
fn belongs_to_its_space(room: &matrix_sdk::Room, count: Option<Headcount>) -> bool {
    use matrix_sdk::ruma::events::room::join_rules::JoinRule as J;
    let Some(count) = count else {
        return false;
    };
    let bots = room.service_members().map_or(0, |declared| {
        declared
            .iter()
            .filter(|id| **id != room.own_user_id())
            .count() as u64
    });
    count.active().saturating_sub(bots) > 2
        || matches!(
            room.join_rule(),
            Some(J::Public | J::Restricted(_) | J::KnockRestricted(_))
        )
}

/// How many can be in a space before nobody asks whether they are all bots.
const BOTS_AT_MOST: u64 = 10;

/// Whether anyone but this account and bots has joined `space`. A bridge
/// makes a space for each login, with its bot in it. A bot is a member who is
/// known to be in it and is one of the service members it declares, or has an
/// ID of a bridge's. One that has left stands for nobody, and what someone
/// says of themselves makes them no bot. Whoever is not known counts as a
/// person.
/// Nobody does while it is not known how many are in it.
async fn shared_with_people(space: &matrix_sdk::Room) -> bool {
    let roster = Roster::default();
    let joined = roster.count(space).await.map_or(0, |n| n.joined);
    if joined <= 1 || joined > BOTS_AT_MOST {
        return joined > 1;
    }
    let me = space.own_user_id();
    let declared = space.service_members().unwrap_or_default();
    let bots = roster
        .members(space)
        .await
        .iter()
        .filter(|m| m["content"]["membership"] == "join")
        .filter_map(|m| m["state_key"].as_str())
        .filter(|id| {
            *id != me.as_str()
                && (declared.iter().any(|bot| bot.as_str() == *id) || moderation::bridge_id(id))
        })
        .count() as u64;
    joined.saturating_sub(bots) > 1
}

/// A row that takes its `server` from a Matrix space: a room that is Matrix's
/// own. A bridge's rooms sit in Beeper's per-account spaces, which are not
/// communities, and a local bridge's row carries that bridge as its network.
/// Its `is_channel` follows from the same space, so a row whose space has
/// changed is summarized again for both.
fn names_its_space(row: &RoomSummary) -> bool {
    row.network == "matrix" && !row.is_direct && !row.is_space
}

#[cfg(test)]
async fn summarize(room: &matrix_sdk::Room, accounts: &serde_json::Value) -> RoomSummary {
    summarize_without(room, accounts, &Muted::new(), &Hidden::new()).await
}

/// [`summarize_in`] with the spaces read here.
#[cfg(test)]
async fn summarize_without(
    room: &matrix_sdk::Room,
    accounts: &serde_json::Value,
    muted: &Muted,
    hidden: &Hidden,
) -> RoomSummary {
    let spaces = Spaces::read(&room.client()).await;
    let unread = Default::default();
    let row = summarize_in(room, accounts, &spaces, muted, hidden, &unread, None);
    row.await.0
}

/// A room's row. `muted` is the account's ignore list: the preview, its
/// sender and its time come from the newest event by anyone else, since the
/// SDK's latest event still names an ignored person's message (#252). They
/// pass over the `hidden` events the same way. `unread` is what
/// [`unread_heard`] knows from one call to the next. `before` is the row as it
/// was: its preview stays if the SDK has let go of the messages, as long as it
/// would still be shown if they were here.
async fn summarize_in(
    room: &matrix_sdk::Room,
    accounts: &serde_json::Value,
    spaces: &Spaces,
    muted: &Muted,
    hidden: &Hidden,
    unread_rooms: &UnreadRooms,
    before: Option<Before<'_>>,
) -> (RoomSummary, Previewed) {
    // One snapshot serves the order and the read check: each read clones the
    // event. The timestamp guard below drops the order if a sync replaced the
    // latest event while the preview loaded.
    let raw_latest = (**room).latest_event();
    let mut latest_id = raw_latest.event_id();
    let deleted = latest_deleted_for_me(&raw_latest, hidden);
    let mut names_poll = false;
    let (mut last_sender, mut last_message, mut last_ts) = match RoomExt::latest_event(room).await {
        // Membership and other state neither preview nor bump the room, as in
        // Beeper; `fill_preview` finds the newest real event instead.
        LatestEventValue::Remote { content, .. } | LatestEventValue::Local { content, .. }
            if is_state(&content) =>
        {
            (None, None, None)
        }
        LatestEventValue::Remote { sender, .. } if deleted || muted.contains(sender.as_str()) => {
            (None, None, None)
        }
        LatestEventValue::Remote {
            timestamp,
            sender,
            content,
            ..
        }
        | LatestEventValue::Local {
            timestamp,
            sender,
            content,
            ..
        } => {
            names_poll = is_poll(&content);
            (
                Some(sender.to_string()),
                Some(preview_text(&content)),
                Some(timestamp.0.into()),
            )
        }
        LatestEventValue::RemoteInvite { timestamp, .. } => {
            (None, Some("Invite".into()), Some(timestamp.0.into()))
        }
        LatestEventValue::None => (None, None, None),
    };
    let mut poll_id = latest_id.clone().filter(|_| names_poll);
    let mut of = match &raw_latest {
        matrix_sdk::latest_events::LatestEventValue::Remote(e) => Previewed::of(e),
        _ => Previewed::default(),
    };
    // The thread it is in, and what it edits.
    let (mut latest_root, edited) = match &raw_latest {
        matrix_sdk::latest_events::LatestEventValue::Remote(e) => {
            (threads::root_in(e), threads::edited_by(e))
        }
        _ => (None, None),
    };
    let mut order = match &raw_latest {
        matrix_sdk::latest_events::LatestEventValue::Remote(e)
            if last_ts.is_some()
                && latest_id.is_some()
                && e.timestamp().map(|t| u64::from(t.0)) == last_ts =>
        {
            e.raw()
                .get_field::<serde_json::Value>("unsigned")
                .ok()
                .flatten()
                .and_then(|u| u["com.beeper.hs.order"].as_u64())
        }
        _ => None,
    };
    // A sync (or decryption) can change the answer after a successful fill.
    // Search locally on every missing preview; only fill_preview may paginate.
    if last_message.is_none()
        && let Some(ec) = room.client().event_cache()
        && let Ok((cache, _keep)) = ec.room(room.room_id()).await
        && let Ok(Some(((sender, text, ts, seq), id, found))) = cache
            .rfind_map_event_in_memory_by(|e| {
                let id = e.event_id().filter(|_| is_poll_start(e));
                let id = id.map(ToOwned::to_owned);
                fallback_heard(e, muted, hidden).map(|found| (found, id, Previewed::of(e)))
            })
            .await
    {
        (poll_id, of) = (id, found);
        (last_sender, last_message, last_ts, order) = (sender, Some(text), ts, seq);
    }
    // The SDK's latest event passes over a poll of the `m.poll.*` types, so
    // the row would keep the message before it (#237). One this account has
    // just sent is newer than any here, and not here itself yet. An edit has
    // the place of the message it edits, wherever it came itself.
    else if let matrix_sdk::latest_events::LatestEventValue::Remote(_) = &raw_latest
        && let Some(latest) = edited.or_else(|| latest_id.clone())
        && let Some(ec) = room.client().event_cache()
        && let Ok((cache, _keep)) = ec.room(room.room_id()).await
        && let Ok(Some(Some(((sender, text, ts, seq), id, thread, found)))) = cache
            .rfind_map_event_in_memory_by(|e| {
                let id = e.event_id()?;
                if id == latest {
                    return Some(None);
                }
                let kind = e.raw().get_field::<&str>("type").ok().flatten();
                if kind != Some("m.poll.start") {
                    return None;
                }
                let found = fallback_heard(e, muted, hidden)?;
                let of = Previewed::of(e);
                Some(Some((found, id.to_owned(), threads::root_in(e), of)))
            })
            .await
    {
        latest_id = Some(id.clone());
        poll_id = Some(id);
        (latest_root, of) = (thread, found);
        (last_sender, last_message, last_ts, order) = (sender, Some(text), ts, seq);
    }
    // A change of the ignore list has the SDK forget every room's messages,
    // also where the ignored person never was (#252). What the row said is
    // still so.
    if last_message.is_none()
        && room.state() == matrix_sdk::RoomState::Joined
        && let Some(Before {
            row: before,
            of: was,
            rewritten,
        }) = before
        && before.last_message.is_some()
        && !before.invite
        && before
            .last_sender
            .as_ref()
            .is_some_and(|by| !muted.contains(by))
        && was.outside(hidden)
        && was.outside(rewritten)
        && forgotten(room).await
    {
        of = was.clone();
        last_sender = before.last_sender.clone();
        last_message = before.last_message.clone();
        (last_ts, order) = (before.last_ts, before.order);
    }
    if let Some(id) = poll_id
        && let Some(now) = poll_preview_now(room, &id).await
    {
        last_message = Some(now);
    }
    let roster = Roster::default();
    let Identity {
        name,
        is_direct,
        avatar,
        alone,
        solo,
        bridge,
    } = identity(room, accounts, &roster).await;
    let local_network = local_bridge(room.room_id());
    let local_bridge = local_network.is_some();
    // A bridge's rooms sit in Beeper's per-account spaces, which are not
    // communities, so only a room that is Matrix's own asks for its space.
    let space = (bridge.network == "matrix" && !local_bridge && !is_direct && !room.is_space())
        .then(|| spaces.of(room.room_id()))
        .flatten();
    // A named space's room goes to Channels by itself (#42). One that this
    // account's `m.direct` lists is a direct chat to someone, however many
    // are in it, and a bridge's bot is no community: both stay in Chats. So
    // does whatever only this account's own folders list.
    let count = roster.count(room).await;
    let is_channel = bridge.channel
        || space.is_some()
            && !bridge.bot
            && room.direct_targets().is_empty()
            && spaces.shares(room.room_id())
            && belongs_to_its_space(room, count);
    let server = bridge.server.clone().or(space);
    // The room ID names an on-device bridge, and before room version 12
    // whoever makes a room picks the text after the colon. So the ID alone
    // earns nothing the lock rests on (#414). The network and who runs the
    // bridge are taken from it only when this account's own bridge made the
    // room: see [`made_by_own_local`]. Without that the room is still taken
    // to be on the network its ID names, over what a member's event claims,
    // but it has no host: the lock says a bridge Loom cannot confirm can
    // read the chat. A bridge event the same server sent has already said
    // so in `bridge.host`. A chat with a bot is that bot's to vouch for, so
    // a bot that did not earn a host gets none here.
    let own_local = local_bridge
        && bridge.host.is_none()
        && !bridge.bot
        && made_by_own_local(room, accounts).await.unwrap_or(false);
    let network = match local_network {
        Some(local) if bridge.host.is_none() => local.to_owned(),
        _ => bridge.network,
    };
    let dm_user = is_direct
        .then(|| match &bridge.peer {
            Some(peer) => Some(peer.user_id.to_string()),
            // Only m.direct names a Matrix DM's partner without a roster.
            None if network == "matrix" => {
                let mut others = room
                    .direct_targets()
                    .into_iter()
                    .map(|u| u.to_string())
                    .filter(|u| u.starts_with('@') && u != room.own_user_id().as_str());
                others.next().filter(|_| others.next().is_none())
            }
            None => None,
        })
        .flatten();
    let direct_member = if network == "matrix" && !local_bridge {
        direct_member(room, &roster).await
    } else {
        None
    };
    let lone_member = if room.is_space() || local_bridge {
        None
    } else {
        bridge_bots::lone_member(room, &roster, bridge.bot, bridge.portal).await
    };
    let dm_identifiers = if is_direct {
        bridge.identifiers
    } else {
        Vec::new()
    };
    let last_read = match (latest_id, room.client().user_id()) {
        (Some(id), Some(me)) if last_sender.as_deref() == Some(me.as_str()) => {
            read_by_others(room, &id, me, &bridge.excluded, muted, latest_root).await
        }
        _ => false,
    };
    let features = features(room).await;
    let row = RoomSummary {
        id: room.room_id().to_string(),
        name,
        preview_settled: last_message.is_some() || local_bridge,
        last_sender,
        last_message,
        last_ts,
        last_read,
        order,
        unread: unread_heard(room, muted, unread_rooms).await,
        encrypted: room.encryption_state().is_encrypted(),
        network,
        // An on-device bridge that only made the room sent no event of its
        // own to label it: what is left is a member's label and mark, which
        // do not stand beside its host (#414).
        bridge_name: bridge.label.filter(|_| !own_local),
        bridge_icon: bridge
            .icon
            .filter(|_| !own_local)
            .and_then(|u| avatar_source(&u)),
        bridge_account: bridge.account,
        login_network: bridge.login_network,
        bridge_host: if own_local {
            Some("local")
        } else {
            bridge.host
        }
        .map(ToOwned::to_owned),
        dm_identifiers,
        dm_user,
        direct_member,
        lone_member,
        member_count: count.and_then(|n| u32::try_from(n.joined).ok()),
        is_direct,
        marked_unread: room.is_marked_unread(),
        invite: unanswered(room),
        asked: room.state() == matrix_sdk::RoomState::Knocked,
        inviter: None,
        is_space: room.is_space(),
        is_channel,
        server,
        is_bridge_bot: bridge.bot,
        favourite: room.is_favourite(),
        pin_order: room.tags().await.ok().flatten().and_then(|t| {
            t.get(&matrix_sdk::ruma::events::tag::TagName::Favorite)
                .and_then(|i| i.order)
        }),
        low_priority: room.is_low_priority(),
        muted: room.user_defined_notification_mode().await
            == Some(matrix_sdk::notification_settings::RoomNotificationMode::Mute),
        // A local bridge's room never has a timeline here; it is not dead
        // (#146). A pinned room stays where the user pinned it.
        archived: archived(room, last_ts).await
            || alone
                && !solo
                && !local_bridge
                && !room.is_favourite()
                && last_ts.is_none_or(|t| {
                    u64::from(matrix_sdk::ruma::MilliSecondsSinceUnixEpoch::now().0)
                        .saturating_sub(t)
                        > ALONE_ARCHIVE
                }),
        // A space's room can be moved back to Chats, where its people stand
        // in for a photo; a bridged channel's are strangers.
        faces: if avatar.is_none() && !is_direct && !bridge.channel {
            group_faces(room, &bridge.excluded, &roster).await
        } else {
            Vec::new()
        },
        avatar: avatar.and_then(|u| avatar_source(&u)),
        local_bridge,
        reactions: features.reactions,
        formatting: features.formatting,
        replies: features.replies,
        edits: features.edits,
        deletes: features.deletes,
        locations: features.locations,
        threads: features.threads,
        polls: features.polls,
        poll_ends: features.poll_ends,
        hidden_polls: features.hidden_polls,
        poll_max_answers: features.poll_max_answers,
        poll_answer_length: features.poll_answer_length,
        poll_repeats: features.poll_repeats,
    };
    if !row.invite {
        return (row, of);
    }
    // The sender of a request is this account.
    let inviter = if row.asked { None } else { inviter(room).await };
    (unanswered_invite(row, inviter), Previewed::default())
}

/// Whether this account is not in `room` yet: it has an invite nobody has
/// answered, or has asked to join (#242). All there is of the room is then
/// what its own server chose to say.
pub(crate) fn unanswered(room: &matrix_sdk::Room) -> bool {
    use matrix_sdk::RoomState::{Invited, Knocked};
    matches!(room.state(), Invited | Knocked)
}

/// Who sent this account's invite to `room`: the sender of its own membership
/// event, which the homeserver vouches for. Only that field is read. The
/// content is the inviter's to write, and one mistyped field in it must not
/// hide who they are, or an ignored person could still get through. None
/// when there is no sender to name.
pub(crate) async fn inviter(room: &matrix_sdk::Room) -> Option<String> {
    use matrix_sdk::deserialized_responses::RawAnySyncOrStrippedState as R;
    let me = room.own_user_id();
    let sender = match room
        .get_state_event(StateEventType::RoomMember, me.as_str())
        .await
    {
        Ok(Some(R::Stripped(event))) => event.get_field::<String>("sender"),
        Ok(Some(R::Sync(event))) => event.get_field::<String>("sender"),
        Ok(None) => return None,
        Err(e) => {
            warn!("invite: {e}");
            return None;
        }
    };
    matrix_sdk::ruma::UserId::parse(sender.ok()??)
        .ok()
        .map(|id| id.to_string())
}

/// The row of an invite nobody has answered (#242). Its name, avatar, bridge
/// and people are whatever the inviter put in the invite, so the row keeps
/// the name as text and drops the rest: nothing remote is fetched for it, it
/// is never merged into a person or filed as a bridge's chat, and it shows as
/// plain Matrix until it is accepted and the room's real state arrives.
fn unanswered_invite(mut row: RoomSummary, inviter: Option<String>) -> RoomSummary {
    row.inviter = inviter;
    row.preview_settled = true;
    row.avatar = None;
    row.faces = Vec::new();
    row.network = "matrix".into();
    row.bridge_name = None;
    row.bridge_icon = None;
    row.bridge_account = None;
    row.login_network = None;
    row.bridge_host = None;
    row.local_bridge = false;
    row.dm_user = None;
    row.direct_member = None;
    row.lone_member = None;
    row.dm_identifiers = Vec::new();
    row.server = None;
    row.is_channel = false;
    row.is_bridge_bot = false;
    row.last_sender = None;
    row.favourite = false;
    row.pin_order = None;
    row.low_priority = false;
    row.muted = false;
    row.archived = false;
    row
}

/// What the room's network can carry, from its bridge's
/// `com.beeper.room_features`. A bridge that says nothing is taken to carry
/// what Matrix does, but for threads (#236): few networks have them, and
/// their replies can be left out of the chat.
async fn features(room: &matrix_sdk::Room) -> RoomFeatures {
    let state = raw_state(room, "com.beeper.room_features").await;
    let mut features = RoomFeatures::of(state.iter().map(|e| &e["content"]));
    if features.threads && !state.iter().any(says_something) {
        features.threads = !has_bridge(room).await;
    }
    features
}

/// Whether a state event has any content: clearing it is how one is removed.
fn says_something(event: &serde_json::Value) -> bool {
    event["content"].as_object().is_some_and(|c| !c.is_empty())
}

/// Whether the room is a bridge's by the evidence [`bridge_info`] goes by.
/// One whose state cannot be read is not known to be plain Matrix.
async fn has_bridge(room: &matrix_sdk::Room) -> bool {
    for kind in ["m.bridge", "uk.half-shot.bridge", "com.beeper.bridge"] {
        let events = sourced_state(room, kind).await;
        if events.is_ok_and(|e| !e.iter().any(|(e, _)| says_something(e))) {
            continue;
        }
        return true;
    }
    let accounts = bridge_accounts(&room.client()).await;
    made_by_own_local(room, &accounts).await.unwrap_or(true)
}

/// Whether this account's own on-device bridge made `room`, a room this
/// account has joined whose ID is on an on-device bridge's server. Beeper's
/// app makes these rooms as this account (seen 2026-12-25, #146), and nobody
/// else can send its `m.room.create` as this account. One sent from the
/// bridge's own server counts when this account's bridge state names that
/// server ([`own_local_server`]). A homeserver takes an event only from its
/// sender's own server, and nothing else can be a `.localhost` to it, so a
/// stranger who picks such a room ID still cannot have made the room (#414).
async fn made_by_own_local(room: &matrix_sdk::Room, accounts: &serde_json::Value) -> Result<bool> {
    let Some((_, server)) = room.room_id().as_str().split_once(':') else {
        return Ok(false);
    };
    if local_server(server).is_none() {
        return Ok(false);
    }
    let me = room.own_user_id();
    let listed = own_local_server(accounts, server).is_some();
    Ok(sourced_state(room, "m.room.create")
        .await?
        .iter()
        .any(|(event, vouched)| {
            *vouched
                && event["sender"].as_str().is_some_and(|sender| {
                    sender == me
                        || listed
                            && sender
                                .split_once(':')
                                .is_some_and(|(_, from)| from == server)
                })
        }))
}

/// The network of `server` when it is one of this account's own on-device
/// bridges: `ba_<account>.local-<network>.localhost`, where this account's
/// `com.beeper.bridge_state` names that bridge account. Every Beeper
/// account's on-device bridge has a server of this shape, and a room's
/// creator picks its ID, so the shape alone is anyone's (#414).
///
/// The bridge state of a real account with an on-device Google Voice bridge
/// did not mention it (2026-12-25, #146), and how Beeper would write one has
/// not been captured. So it counts wherever the account's own data says it:
/// a bridge keyed `local-<network>_ba_<account>`, or a
/// key or text inside the `local-<network>` entry spelled `ba_<account>`,
/// `local-<network>_ba_<account>` or as the server itself. Account data is
/// written only with this account's access token. A bridge state that does
/// not name the account earns nothing: nobody is said to run the bridge.
fn own_local_server<'a>(accounts: &serde_json::Value, server: &'a str) -> Option<&'a str> {
    fn mentions(value: &serde_json::Value, names: &[String]) -> bool {
        match value {
            serde_json::Value::String(text) => names.contains(text),
            serde_json::Value::Array(items) => items.iter().any(|v| mentions(v, names)),
            serde_json::Value::Object(fields) => fields
                .iter()
                .any(|(key, v)| names.contains(key) || mentions(v, names)),
            _ => false,
        }
    }
    let (account, network) = local_server(server)?;
    let bridge = format!("local-{network}");
    let names = [
        format!("ba_{account}"),
        format!("{bridge}_ba_{account}"),
        server.to_owned(),
    ];
    accounts["bridges"]
        .as_object()?
        .iter()
        .any(|(key, entry)| *key == names[1] || (*key == bridge && mentions(entry, &names)))
        .then_some(network)
}

/// The network of a room from a Beeper on-device (local) bridge, such as
/// `gvoice`. Its messages stay on the device running the bridge; the server
/// has the room but no timeline. Room IDs are opaque by spec, so this relies
/// on Beeper's local-bridge naming as seen on 2026-12-05:
/// `!<opaque>:ba_<account>.local-<network>.localhost`. The ID is its
/// creator's to choose, so this says which network a chat is on and nothing
/// about who can read it: see [`made_by_own_local`].
fn local_bridge(room_id: &matrix_sdk::ruma::RoomId) -> Option<&str> {
    // Not `server_name()`: `_` is not valid in a server name, so ruma
    // returns None for these.
    let (_, server) = room_id.as_str().split_once(':')?;
    local_server(server).map(|(_, network)| network)
}

/// The bridge account and network an on-device bridge's server names.
fn local_server(server: &str) -> Option<(&str, &str)> {
    let (account, rest) = server.strip_prefix("ba_")?.split_once('.')?;
    let network = rest.strip_prefix("local-")?.strip_suffix(".localhost")?;
    let valid = |s: &str, extra: &[char]| {
        !s.is_empty()
            && s.chars()
                .all(|c| c.is_ascii_alphanumeric() || extra.contains(&c))
    };
    (valid(account, &['_', '-'])
        && valid(network, &[])
        && network.bytes().all(|b| !b.is_ascii_uppercase()))
    .then_some((account, network))
}

/// Whether two or more real people besides this account have joined. A
/// room `m.direct` lists can grow into a group (a DM someone added people
/// to); Beeper then shows it as a group, so Loom does too. Bridge bots,
/// the bridge's own users (`excluded`) and service members never count, so
/// a bridged DM with its bot or a relay user stays a DM. While the count is
/// not known, two people who are known to be here are still two.
async fn has_other_people(
    room: &matrix_sdk::Room,
    excluded: &std::collections::HashSet<String>,
    roster: &Roster,
) -> bool {
    match roster.count(room).await {
        Some(n) if n.joined <= 2 => return false,
        // An invitation's room is described by whoever sent it.
        None if room.state() != matrix_sdk::RoomState::Joined => return false,
        _ => {}
    }
    let mut service: std::collections::HashSet<String> = excluded.clone();
    for e in raw_state(room, "io.element.functional_members").await {
        if let Some(members) = e["content"]["service_members"].as_array() {
            service.extend(
                members
                    .iter()
                    .filter_map(|id| id.as_str().map(str::to_owned)),
            );
        }
    }
    let me = room.own_user_id().as_str();
    let people = roster.members(room).await.iter().filter(|m| {
        let Some(user) = m["state_key"].as_str() else {
            return false;
        };
        m["content"]["membership"] == "join"
            && user != me
            && !service.contains(user)
            && m["content"]["com.beeper.bridge.is_bridge_bot"] != true
    });
    people.take(2).count() == 2
}

/// [`RoomSummary::direct_member`]: the one other member of a direct chat,
/// when this account's own `m.direct` and the room's membership agree on who
/// that is.
///
/// `m.direct` alone is only what this account once wrote down: the person it
/// names may have left and someone else come in. Membership alone is anyone's
/// to arrange with an invitation. A display name is whatever its owner
/// typed. So all of it has to hold, and the ID is the membership event's
/// state key, which only that person's homeserver can join under.
async fn direct_member(room: &matrix_sdk::Room, roster: &Roster) -> Option<String> {
    // The members known here are not always all of them, and an invitation's
    // room is described by whoever sent it. No count is not a count of two.
    if roster.count(room).await?.active() != 2 {
        return None;
    }
    let me = room.own_user_id().as_str();
    let mut others = roster.members(room).await.iter().filter_map(|m| {
        let user = m["state_key"].as_str()?;
        (user != me && matches!(m["content"]["membership"].as_str(), Some("join" | "invite")))
            .then_some(user)
    });
    let other = others.next().filter(|_| others.next().is_none())?;
    room.direct_targets()
        .iter()
        .any(|listed| listed.as_str() == other)
        .then(|| other.to_owned())
}

/// The avatar of the only other joined person in a room without its own
/// avatar, leaving out this account, the bridge's users and its bots, and
/// the service members the room names.
async fn sole_other_avatar(
    room: &matrix_sdk::Room,
    excluded: &std::collections::HashSet<String>,
    roster: &Roster,
) -> Option<matrix_sdk::ruma::OwnedMxcUri> {
    let me = room.own_user_id().as_str();
    let service = room.service_members().unwrap_or_default();
    let mut others = roster.members(room).await.iter().filter(|m| {
        m["content"]["membership"] == "join"
            && m["state_key"].as_str().is_some_and(|u| {
                u != me && !excluded.contains(u) && !service.iter().any(|s| s.as_str() == u)
            })
            && m["content"]["com.beeper.bridge.is_bridge_bot"] != true
    });
    let only = others.next()?;
    if others.next().is_some() {
        return None;
    }
    only["content"]["avatar_url"]
        .as_str()
        .map(matrix_sdk::ruma::OwnedMxcUri::from)
        .filter(|u| u.is_valid())
}

/// Joined people other than this account and the bridge's bots and users.
async fn joined_people(
    room: &matrix_sdk::Room,
    excluded: &std::collections::HashSet<String>,
    roster: &Roster,
) -> Vec<Typer> {
    let me = room.own_user_id().as_str();
    roster
        .members(room)
        .await
        .iter()
        .filter(|m| m["content"]["com.beeper.bridge.is_bridge_bot"] != true)
        .filter_map(|m| joined_person(m, shown_localpart))
        .filter(|p| p.user_id != me && !excluded.contains(&p.user_id))
        .collect()
}

/// The joined person an `m.room.member` event is about, by their cleaned
/// name; `unnamed` names one without a name, or with nothing to see in it,
/// from their Matrix ID. Only a join counts: its
/// profile is the person's own, where an invite or a removal is written by
/// someone else.
fn joined_person(event: &serde_json::Value, unnamed: impl Fn(&str) -> String) -> Option<Typer> {
    let user = event["state_key"].as_str()?;
    let c = &event["content"];
    (c["membership"] == "join").then(|| Typer {
        user_id: user.to_owned(),
        name: c["displayname"]
            .as_str()
            .and_then(clean_name)
            .unwrap_or_else(|| unnamed(user)),
        avatar: c["avatar_url"]
            .as_str()
            .and_then(|u| avatar_source(<&matrix_sdk::ruma::MxcUri>::from(u))),
    })
}

/// [`RoomSummary::faces`]: joined people other than this account and the
/// bridge's bots and users, recent message senders first (from the events
/// already in memory), then the rest of the roster.
async fn group_faces(
    room: &matrix_sdk::Room,
    excluded: &std::collections::HashSet<String>,
    roster: &Roster,
) -> Vec<Typer> {
    const FACES: usize = 2;
    let people = joined_people(room, excluded, roster).await;
    if people.len() < 2 {
        return people;
    }
    let mut recent: Vec<String> = Vec::new();
    if let Some(ec) = room.client().event_cache()
        && let Ok((cache, _keep)) = ec.room(room.room_id()).await
    {
        let _ = cache
            .rfind_map_event_in_memory_by(|e| {
                let sender = e.raw().get_field::<String>("sender").ok().flatten()?;
                let is_state = e
                    .raw()
                    .get_field::<serde_json::Value>("state_key")
                    .ok()
                    .flatten()
                    .is_some();
                if !is_state
                    && !recent.contains(&sender)
                    && people.iter().any(|p| p.user_id == sender)
                {
                    recent.push(sender);
                }
                (recent.len() >= FACES).then_some(())
            })
            .await;
    }
    let rank = |p: &Typer| {
        recent
            .iter()
            .position(|id| *id == p.user_id)
            .unwrap_or(usize::MAX)
    };
    let mut people = people;
    people.sort_by(|a, b| {
        rank(a)
            .cmp(&rank(b))
            .then_with(|| a.user_id.cmp(&b.user_id))
    });
    people.truncate(FACES);
    people
}

/// Beeper's name for a room only this account is in.
const NOTES_TO_SELF: &str = "Notes to self";

/// Beeper's pin order: global account data mapping a list name to room IDs
/// in order (Eli's account, 12-06). British spelling, unlike the spec's tag.
const FAVOURITES_ORDER: &str = "com.beeper.favourites_order";

/// Orders pins as Beeper does when the account has [`FAVOURITES_ORDER`]:
/// each pinned room's `pin_order` becomes its index in the "Inbox" list.
/// The list only orders; it does not pin. IDs of unpinned, left or unknown
/// rooms are ignored, and a pinned room missing from it gets no order, so it
/// follows the listed ones by recency. Without the event the `m.favourite`
/// tag order stays.
fn apply_favourites_order(rows: &mut [RoomSummary], content: Option<&serde_json::Value>) {
    let Some(list) = content.and_then(|c| c["Inbox"].as_array()) else {
        return;
    };
    let index: std::collections::HashMap<&str, usize> = list
        .iter()
        .enumerate()
        .rev()
        .filter_map(|(i, id)| Some((id.as_str()?, i)))
        .collect();
    for r in rows.iter_mut().filter(|r| r.favourite) {
        r.pin_order = index.get(r.id.as_str()).map(|&i| i as f64);
    }
}

/// How long a room everyone else left stays in Chats after its last activity.
const ALONE_ARCHIVE: u64 = 7 * 24 * 60 * 60 * 1000;

/// Everyone else left or was never there: the SDK names the room "Empty Room".
fn is_alone(room: &matrix_sdk::Room) -> bool {
    matches!(
        room.cached_display_name(),
        Some(matrix_sdk::RoomDisplayName::Empty | matrix_sdk::RoomDisplayName::EmptyWas(_))
    )
}

/// Whether anyone but `me`, the bridge's bots and the people this account
/// ignores (`muted`, whom the conversation does not show reading either)
/// has read up to `event_id`. A reply in a `thread` is mostly read there
/// (#236). Networks without read receipts never send one, so their rows stay
/// sent.
async fn read_by_others(
    room: &matrix_sdk::Room,
    event_id: &matrix_sdk::ruma::EventId,
    me: &matrix_sdk::ruma::UserId,
    excluded: &std::collections::HashSet<String>,
    muted: &Muted,
    thread: Option<matrix_sdk::ruma::OwnedEventId>,
) -> bool {
    use matrix_sdk::ruma::events::receipt::{ReceiptThread, ReceiptType};
    let own = thread.map(ReceiptThread::Thread);
    for thread in [ReceiptThread::Unthreaded, ReceiptThread::Main]
        .into_iter()
        .chain(own)
    {
        if let Ok(readers) = room
            .load_event_receipts(ReceiptType::Read, &thread, event_id)
            .await
            && readers.iter().any(|(who, _)| {
                who != me && !excluded.contains(who.as_str()) && !muted.contains(who.as_str())
            })
        {
            return true;
        }
    }
    false
}

/// The spec name of a room the SDK named "Empty Room" that does have other
/// people in it. The SDK names a room when a sync touches it, so one whose
/// sync carried no member state keeps that name after `/members` loads its
/// people until another sync arrives, which a quiet room never gets.
async fn present_name(
    room: &matrix_sdk::Room,
    excluded: &std::collections::HashSet<String>,
    roster: &Roster,
) -> Option<String> {
    let me = room.own_user_id().as_str();
    let mut service = excluded.clone();
    for e in raw_state(room, "io.element.functional_members").await {
        if let Some(members) = e["content"]["service_members"].as_array() {
            service.extend(
                members
                    .iter()
                    .filter_map(|id| id.as_str().map(str::to_owned)),
            );
        }
    }
    let mut heroes: Vec<matrix_sdk::RoomHero> = roster
        .members(room)
        .await
        .iter()
        .filter_map(|m| {
            let user = m["state_key"].as_str()?;
            let c = &m["content"];
            if !matches!(c["membership"].as_str(), Some("join" | "invite"))
                || user == me
                || service.contains(user)
                || c["com.beeper.bridge.is_bridge_bot"] == true
            {
                return None;
            }
            let name = c["displayname"]
                .as_str()
                .and_then(clean_name)
                .unwrap_or_else(|| shown_localpart(user));
            Some(matrix_sdk::RoomHero {
                user_id: user.try_into().ok()?,
                display_name: Some(name),
                avatar_url: None,
            })
        })
        .collect();
    if heroes.is_empty() {
        return None;
    }
    let count = heroes.len() as u64 + 1;
    heroes.sort_by(|a, b| a.display_name.cmp(&b.display_name));
    heroes.truncate(5);
    Some(
        matrix_sdk::BaseRoom::compute_display_name_with_fields(None, None, heroes, count)
            .to_string(),
    )
}

/// The name of a room the SDK named after its people (`name`), from their
/// cleaned names and shown IDs. None when the SDK's own says the same: it
/// takes names and localparts as they come.
async fn people_name(
    room: &matrix_sdk::Room,
    name: &matrix_sdk::RoomDisplayName,
) -> Option<String> {
    use matrix_sdk::RoomDisplayName as N;
    let (N::Calculated(raw) | N::EmptyWas(raw)) = name else {
        return None;
    };
    // Most names are plain, and need no member read.
    if raw.is_ascii() && !raw.contains('\\') && pins::clean_line(raw, usize::MAX) == *raw {
        return None;
    }
    let info = room.clone_info();
    let service = room.service_members().unwrap_or_default();
    let mut service_heroes = 0;
    let mut people = Vec::new();
    for hero in info.heroes() {
        if service.contains(&hero.user_id) {
            service_heroes += 1;
            continue;
        }
        if hero.user_id == room.own_user_id() {
            continue;
        }
        let member = match hero.display_name {
            Some(_) => None,
            None => room.get_member_no_sync(&hero.user_id).await.ok().flatten(),
        };
        let own = hero
            .display_name
            .as_deref()
            .or_else(|| member.as_ref().and_then(|m| m.display_name()));
        people.push(matrix_sdk::RoomHero {
            user_id: hero.user_id.clone(),
            display_name: Some(
                own.and_then(clean_name)
                    .unwrap_or_else(|| shown_localpart(hero.user_id.as_str())),
            ),
            avatar_url: None,
        });
    }
    if people.is_empty() {
        // The server named no one: whoever is known here.
        return present_name(room, &Default::default(), &Roster::default()).await;
    }
    let count = match info.active_members_count().saturating_sub(service_heroes) {
        // An invitation has no count.
        0 => people.len() as u64 + 1,
        _ if unanswered(room) => people.len() as u64 + 1,
        count => count,
    };
    Some(
        matrix_sdk::BaseRoom::compute_display_name_with_fields(None, None, people, count)
            .to_string(),
    )
}

/// Who made a room, going by who sent that event: what it says of its
/// creators is their word.
async fn made_by(room: &matrix_sdk::Room) -> Option<String> {
    let made = raw_state(room, "m.room.create").await;
    made.first()?["sender"].as_str().map(str::to_owned)
}

/// Whether anyone else was in the room, bots too.
async fn others_left(room: &matrix_sdk::Room, roster: &Roster) -> bool {
    roster.members(room).await.iter().any(|m| {
        m["state_key"] != room.own_user_id().as_str()
            && matches!(m["content"]["membership"].as_str(), Some("leave" | "ban"))
    })
}

/// The people a room was with before they left, by their last display names.
/// A leave event usually drops the name, so read the one it replaced.
async fn former_members(
    room: &matrix_sdk::Room,
    excluded: &std::collections::HashSet<String>,
    roster: &Roster,
) -> Option<String> {
    let mut names: Vec<String> = roster
        .members(room)
        .await
        .iter()
        .filter_map(|m| {
            let user = m["state_key"].as_str()?;
            let prev = &m["unsigned"]["prev_content"];
            let gone = matches!(m["content"]["membership"].as_str(), Some("leave" | "ban"));
            if !gone
                || user == room.own_user_id().as_str()
                || excluded.contains(user)
                || prev["com.beeper.bridge.is_bridge_bot"] == true
            {
                return None;
            }
            let name = m["content"]["displayname"]
                .as_str()
                .or(prev["displayname"].as_str())
                .and_then(clean_name);
            Some(name.unwrap_or_else(|| shown_localpart(user)))
        })
        .collect();
    names.sort();
    names.truncate(5);
    (!names.is_empty()).then(|| names.join(", "))
}

/// A DM's partner's avatar: from the room's heroes, else their member
/// event in the store (bridged DMs often send only that).
///
/// A server that names no heroes, or more than one person, leaves the roster
/// to say who the partner is ([`sole_other_avatar`]): one person's face on
/// a chat with several would be the wrong one (#118).
async fn dm_avatar(
    room: &matrix_sdk::Room,
    excluded: &std::collections::HashSet<String>,
    peer: Option<&str>,
    roster: &Roster,
) -> Option<matrix_sdk::ruma::OwnedMxcUri> {
    let mut heroes = room.heroes().await;
    heroes.retain(|h| match peer {
        Some(id) => h.user_id.as_str() == id,
        None => !excluded.contains(h.user_id.as_str()),
    });
    if peer.is_none() && heroes.len() != 1 {
        return sole_other_avatar(room, excluded, roster).await;
    }
    let usable = |u: &&matrix_sdk::ruma::OwnedMxcUri| u.is_valid();
    if let Some(u) = heroes
        .iter()
        .find_map(|h| h.avatar_url.as_ref().filter(usable).cloned())
    {
        return Some(u);
    }
    for h in &heroes {
        if let Ok(Some(m)) = room.get_member_no_sync(&h.user_id).await
            && let Some(u) = m.avatar_url().filter(|u| u.is_valid())
        {
            return Some(u.to_owned());
        }
    }
    None
}

/// Archived while nothing happened after it was archived: Beeper brings a
/// chat back on any new activity, and writes `at_order` 0 to unarchive.
async fn archived(room: &matrix_sdk::Room, last_ts: Option<u64>) -> bool {
    let Ok(Some(raw)) = room.account_data(INBOX_DONE.into()).await else {
        return false;
    };
    let Ok(v) = serde_json::from_str::<serde_json::Value>(raw.json().get()) else {
        return false;
    };
    is_archived(&v["content"], last_ts)
}

fn is_archived(done: &serde_json::Value, last_ts: Option<u64>) -> bool {
    done["at_order"].as_u64().unwrap_or(0) > 0
        && done["at_ts"]
            .as_u64()
            .is_some_and(|at| last_ts.is_none_or(|t| t <= at))
}

#[cfg(test)]
mod tests {
    use matrix_sdk::{deserialized_responses::TimelineEvent, ruma::serde::Raw};

    fn ev(v: serde_json::Value) -> TimelineEvent {
        TimelineEvent::from_plaintext(Raw::from_json(serde_json::value::to_raw_value(&v).unwrap()))
    }

    #[test]
    fn a_sticker_carries_its_image() {
        use matrix_sdk::ruma::events::sticker::StickerEventContent;
        let plain: StickerEventContent = serde_json::from_value(serde_json::json!({
            "body": "A cat waving",
            "url": "mxc://example.org/wave",
            "info": {
                "mimetype": "image/png", "w": 256, "h": 192, "size": 4096,
                "thumbnail_url": "mxc://example.org/wave-small",
            },
        }))
        .unwrap();
        let media = super::sticker_media(&plain).unwrap();
        assert!(media.source.contains("mxc://example.org/wave"));
        assert!(
            media
                .thumbnail
                .unwrap()
                .contains("mxc://example.org/wave-small")
        );
        assert_eq!(media.mimetype.as_deref(), Some("image/png"));
        assert_eq!(
            (media.width, media.height, media.size),
            (Some(256), Some(192), Some(4096))
        );
        // The alt text is not a caption: no second bubble under the tile.
        assert_eq!(media.caption, None);

        // Bridges often send only the URL.
        let bare: StickerEventContent = serde_json::from_value(serde_json::json!({
            "body": "A cat waving", "url": "mxc://example.org/wave", "info": {},
        }))
        .unwrap();
        let media = super::sticker_media(&bare).unwrap();
        assert!(media.source.contains("mxc://example.org/wave"));
        assert_eq!(
            (media.mimetype, media.width, media.thumbnail),
            (None, None, None)
        );
    }

    #[test]
    fn waveforms_become_a_few_bars() {
        assert_eq!(super::waveform_bars(&[]), None);
        assert_eq!(super::waveform_bars(&[0, 0]), None);
        assert_eq!(
            super::waveform_bars(&[0, 512, 1024]).as_deref(),
            Some("08f")
        );
        // Levels relative to the loudest, whatever scale the sender used.
        assert_eq!(super::waveform_bars(&[0, 5, 10]).as_deref(), Some("08f"));
        let mut long = vec![1; 640];
        long[325] = 100;
        let bars = super::waveform_bars(&long).unwrap();
        assert_eq!(bars.len(), 64);
        assert_eq!(bars.find('f'), Some(32));
        let odd = super::waveform_bars(&(1..=100).collect::<Vec<_>>()).unwrap();
        assert_eq!(odd.len(), 64);
        assert!(odd.ends_with('f'));
    }

    #[test]
    fn upload_progress_is_bounded_and_separate_from_delivery() {
        use matrix_sdk::send_queue::AbstractProgress;
        use matrix_sdk_ui::timeline::{EventSendState::NotSentYet, MediaUploadProgress};
        let upload = |current, total| NotSentYet {
            progress: Some(MediaUploadProgress {
                index: 0,
                progress: AbstractProgress { current, total },
            }),
        };
        assert_eq!(super::upload_progress(&NotSentYet { progress: None }), None);
        assert_eq!(super::upload_progress(&upload(1, 0)), None);
        for (current, total, label) in [
            (0, 5, "sending:0"),
            (1, 3, "sending:33"),
            (4, 4, "sending:100"),
            (usize::MAX, 5, "sending:100"),
        ] {
            let state = upload(current, total);
            assert_eq!(super::upload_progress(&state).as_deref(), Some(label));
            assert_eq!(super::send_label(&state), "sending");
        }
    }

    #[test]
    fn read_marker_accepts_bridge_event_ids() {
        use matrix_sdk::ruma::events::fully_read::FullyReadEvent;
        for id in [
            "$abc_123:local_bridge",
            "$abc:discord:1234567890",
            "$abc:beeper.local",
        ] {
            let raw = serde_json::json!({"type": "m.fully_read", "content": {"event_id": id}});
            let parsed: FullyReadEvent =
                serde_json::from_value(raw).unwrap_or_else(|e| panic!("{id}: {e}"));
            assert_eq!(parsed.content.event_id.as_str(), id);
        }
        assert!(matrix_sdk::ruma::EventId::parse("abc:beeper.local").is_err());
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn quiet_and_pre_cancelled_streams_detach_without_another_event() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use std::time::Duration;
        let server = MatrixMockServer::new().await;
        let loom =
            super::LoomClient::new(server.client_builder().build().await, std::env::temp_dir());
        let stop = super::SubscriptionStop::default();
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_rooms_until(stop.clone(), move |_| tx.send(()).is_ok())
            .await
            .unwrap();
        tokio::time::timeout(Duration::from_secs(5), async {
            rx.recv().await.unwrap();
            stop.cancel();
            assert_eq!(rx.recv().await, None);
            // No room lookup or initial callback after cancellation.
            loom.subscribe_timeline_until("not-a-room", stop, |_| panic!("late snapshot"))
                .await
                .unwrap();
        })
        .await
        .unwrap();
        loom.stop().await;
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn cancelling_an_idle_timeline_releases_its_callback() {
        use matrix_sdk::{ruma::room_id, test_utils::mocks::MatrixMockServer};
        use std::time::Duration;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let id = room_id!("!quiet:loom.test");
        server.sync_joined_room(&client, id).await;
        let loom = super::LoomClient::new(client, std::env::temp_dir());
        let stop = super::SubscriptionStop::default();
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        tokio::time::timeout(Duration::from_secs(5), async {
            loom.subscribe_timeline_until(id.as_str(), stop.clone(), move |_| tx.send(()).is_ok())
                .await
                .unwrap();
            rx.recv().await.unwrap();
            stop.cancel();
            // Drain any already queued initial SDK snapshots.
            while rx.recv().await.is_some() {}
        })
        .await
        .unwrap();
        loom.stop().await;
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn rejected_room_sink_detaches_without_taking_other_updates() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use std::time::Duration;
        let server = MatrixMockServer::new().await;
        let loom =
            super::LoomClient::new(server.client_builder().build().await, std::env::temp_dir());
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_rooms_until(Default::default(), move |_| tx.send(()).is_ok())
            .await
            .unwrap();
        loom.subscribe_rooms_until(Default::default(), |_| false)
            .await
            .unwrap();
        tokio::time::timeout(Duration::from_secs(5), async {
            rx.recv().await.unwrap();
            while loom.changes.receiver_count() != 1 {
                tokio::task::yield_now().await;
            }
            loom.changes
                .send(super::Stale {
                    all: true,
                    ..Default::default()
                })
                .unwrap();
            rx.recv().await.unwrap();
            drop(rx);
            loom.changes
                .send(super::Stale {
                    all: true,
                    ..Default::default()
                })
                .unwrap();
            while loom.changes.receiver_count() != 0 {
                tokio::task::yield_now().await;
            }
        })
        .await
        .unwrap();
        loom.stop().await;
    }

    /// Has the process count refused key uploads, as the app does. Another
    /// test's first failed request can fall between the subscriber being made
    /// and being installed; `tracing` then takes that log line as wanted by
    /// nobody until it is asked again.
    #[cfg(not(target_family = "wasm"))]
    fn count_key_conflicts() {
        use tracing_subscriber::prelude::*;
        let _ = tracing_subscriber::registry()
            .with(crate::stale_keys::KeyConflicts)
            .try_init();
        tracing::callsite::rebuild_interest_cache();
    }

    /// A server for a test that counts requests. The usual ones are used
    /// again from test to test, and a client left over from the last one may
    /// still be asking.
    #[cfg(not(target_family = "wasm"))]
    pub(crate) async fn own_server() -> matrix_sdk::test_utils::mocks::MatrixMockServer {
        matrix_sdk::test_utils::mocks::MatrixMockServer::from_server(
            wiremock::MockServer::builder().start().await,
        )
    }

    /// The /sync requests the mock server has seen, as (since, timeout).
    #[cfg(not(target_family = "wasm"))]
    async fn syncs_seen(
        server: &matrix_sdk::test_utils::mocks::MatrixMockServer,
    ) -> Vec<(Option<String>, Option<String>)> {
        let all = server.server().received_requests().await.unwrap();
        all.iter()
            .filter(|r| r.url.path().ends_with("/sync"))
            .map(|r| {
                let query = |key: &str| {
                    r.url
                        .query_pairs()
                        .find(|(k, _)| k == key)
                        .map(|(_, v)| v.into_owned())
                };
                (query("since"), query("timeout"))
            })
            .collect()
    }

    /// What each /sync the mock server has seen said of this account, as
    /// (timeout, presence). A request that names no presence says online.
    #[cfg(not(target_family = "wasm"))]
    async fn presence_seen(
        server: &matrix_sdk::test_utils::mocks::MatrixMockServer,
    ) -> Vec<(String, String)> {
        let all = server.server().received_requests().await.unwrap();
        all.iter()
            .filter(|r| r.url.path().ends_with("/sync"))
            .map(|r| {
                let query = |key: &str| {
                    let found = r.url.query_pairs().find(|(k, _)| k == key);
                    found.map(|(_, v)| v.into_owned())
                };
                (
                    query("timeout").unwrap(),
                    query("set_presence").unwrap_or_else(|| "online".to_owned()),
                )
            })
            .collect()
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn sync_stops_once_the_server_keeps_refusing_this_devices_keys() {
        use serde_json::json;
        use std::time::Duration;
        use wiremock::{Mock, ResponseTemplate, matchers::path_regex};
        // The loop runs on the core's own threads, so the layer that reads
        // the SDK's log has to be the process's.
        count_key_conflicts();
        let server = own_server().await;
        let client = server.client_builder().build().await;
        let loom = super::LoomClient::new(client, std::env::temp_dir());
        server
            .mock_sync()
            .respond_with_code_and_json(200, json!({"next_batch": "s1"}))
            .mount()
            .await;
        // Made-up keys, worded as Synapse refuses a key ID it already holds.
        Mock::given(path_regex("/keys/upload$"))
            .respond_with(ResponseTemplate::new(400).set_body_json(json!({
                "errcode": "M_UNKNOWN",
                "error": "One time key signed_curve25519:AAAAAAAAAA0 already exists. \
                          Old key: {\"key\":\"made-up\"}; new key: {'key': 'made-up-too'}"
            })))
            .mount(server.server())
            .await;
        let (tx, mut states) = tokio::sync::mpsc::unbounded_channel();
        loom.observe_sync(move |s| tx.send(s).is_ok())
            .await
            .unwrap();
        tokio::time::timeout(Duration::from_secs(10), async {
            while states.recv().await.unwrap() != crate::stale_keys::STATE {}
        })
        .await
        .unwrap();
        // It asked a few times, then stopped for good: no retry every sync.
        let asked = syncs_seen(&server).await.len();
        let all = server.server().received_requests().await.unwrap();
        let paths: Vec<_> = all.iter().map(|r| r.url.path()).collect();
        assert_eq!(asked as u32, crate::stale_keys::STRIKES, "{paths:#?}");
        tokio::time::sleep(Duration::from_millis(300)).await;
        assert_eq!(syncs_seen(&server).await.len(), asked);
        // A UI that attaches later is told the same, and no loop restarts.
        let (tx, mut later) = tokio::sync::mpsc::unbounded_channel();
        loom.observe_sync(move |s| tx.send(s).is_ok())
            .await
            .unwrap();
        assert_eq!(later.recv().await.unwrap(), crate::stale_keys::STATE);
        loom.catch_up().await.unwrap();
        assert_eq!(syncs_seen(&server).await.len(), asked);
        loom.stop().await;
    }

    /// A session the server no longer knows is not asked about for ever:
    /// sync says so once and stops, for the app to ask to sign in again.
    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn sync_stops_once_the_server_refuses_the_session() {
        use std::time::Duration;
        let server = own_server().await;
        let client = server.client_builder().build().await;
        let loom = super::LoomClient::new(client, std::env::temp_dir());
        server.mock_sync().error_unknown_token(false).mount().await;
        let (tx, mut states) = tokio::sync::mpsc::unbounded_channel();
        loom.observe_sync(move |s| tx.send(s).is_ok())
            .await
            .unwrap();
        tokio::time::timeout(Duration::from_secs(10), async {
            while states.recv().await.unwrap() != crate::SIGNED_OUT {}
        })
        .await
        .unwrap();
        let asked = syncs_seen(&server).await.len();
        assert_eq!(asked, 1);
        tokio::time::sleep(Duration::from_millis(1500)).await;
        assert_eq!(syncs_seen(&server).await.len(), asked);
        // Signing out of a session the server already ended still ends it
        // here: there is nothing left to tell the server.
        server
            .mock_logout()
            .error_unknown_token(false)
            .mount()
            .await;
        loom.logout_here().await.unwrap();
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn one_refused_upload_does_not_stop_sync() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use serde_json::json;
        use std::time::Duration;
        use wiremock::{Mock, ResponseTemplate, matchers::path_regex};
        count_key_conflicts();
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = super::LoomClient::new(client, std::env::temp_dir());
        server
            .mock_sync()
            .respond_with_code_and_json(200, json!({"next_batch": "s1"}))
            .mount()
            .await;
        Mock::given(path_regex("/keys/upload$"))
            .respond_with(ResponseTemplate::new(400).set_body_json(json!({
                "errcode": "M_UNKNOWN",
                "error": "One time key signed_curve25519:AAAAAAAAAA0 already exists."
            })))
            .up_to_n_times(1)
            .mount(server.server())
            .await;
        Mock::given(path_regex("/keys/upload$"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({
                "one_time_key_counts": {"signed_curve25519": 50}
            })))
            .mount(server.server())
            .await;
        let (tx, mut states) = tokio::sync::mpsc::unbounded_channel();
        loom.observe_sync(move |s| tx.send(s).is_ok())
            .await
            .unwrap();
        tokio::time::timeout(Duration::from_secs(10), async {
            let mut synced = 0;
            while synced <= crate::stale_keys::STRIKES {
                let state = states.recv().await.unwrap();
                assert_ne!(state, crate::stale_keys::STATE);
                synced += u32::from(state == "synced");
            }
        })
        .await
        .unwrap();
        loom.stop().await;
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn tabs_sharing_a_store_long_poll_outside_its_lock() {
        use matrix_sdk_base::crypto::store::{IntoCryptoStore, MemoryStore};
        use serde_json::json;
        use std::time::Duration;
        let server = own_server().await;
        let client = server.client_builder().build().await;
        let mut loom = super::LoomClient::new(client, std::env::temp_dir());
        let keys = MemoryStore::new().into_crypto_store();
        let shared = super::SharedStore::new("tab-one".to_owned(), keys).await;
        loom.shared_store = Some(std::sync::Arc::new(shared.unwrap()));
        server
            .mock_sync()
            .respond_with_code_and_json(200, json!({"next_batch": "s1"}))
            .mount()
            .await;
        let (tx, mut states) = tokio::sync::mpsc::unbounded_channel();
        loom.observe_sync(move |s| tx.send(s).is_ok())
            .await
            .unwrap();
        tokio::time::timeout(Duration::from_secs(10), async {
            let mut synced = 0;
            while synced < 2 {
                synced += u32::from(states.recv().await.unwrap() == "synced");
            }
        })
        .await
        .unwrap();
        loom.stop().await;
        let seen = syncs_seen(&server).await;
        let at = |since: Option<&str>, timeout: &str| {
            (since.map(str::to_owned), Some(timeout.to_owned()))
        };
        // First sync: nothing to wait after. Then the wait for news, and
        // the same `since` again, without waiting, to take what arrived.
        assert_eq!(
            seen[..3],
            [at(None, "0"), at(Some("s1"), "30000"), at(Some("s1"), "0")]
        );
        // The lock exists, under this tab's name, and was let go.
        let encryption = loom.client.encryption();
        assert!(
            tokio::time::timeout(Duration::from_secs(5), async {
                loop {
                    if encryption.try_lock_store_once().await.unwrap().is_some() {
                        break;
                    }
                    tokio::time::sleep(Duration::from_millis(20)).await;
                }
            })
            .await
            .is_ok()
        );
    }

    /// A client as a browser's tab has it: its sync waits for news with one
    /// request and takes them with another.
    #[cfg(not(target_family = "wasm"))]
    async fn tab(server: &matrix_sdk::test_utils::mocks::MatrixMockServer) -> super::LoomClient {
        use matrix_sdk_base::crypto::store::{IntoCryptoStore, MemoryStore};
        let client = server.client_builder().build().await;
        let mut loom = super::LoomClient::new(client, std::env::temp_dir());
        let keys = MemoryStore::new().into_crypto_store();
        let shared = super::SharedStore::new("tab-one".to_owned(), keys).await;
        loom.shared_store = Some(std::sync::Arc::new(shared.unwrap()));
        loom
    }

    /// Both requests of a tab's sync say what Ghost Mode wants: the wait for
    /// news, which is open nearly all the time, used to say online (#251).
    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn ghost_mode_is_offline_on_the_long_poll_too() {
        use serde_json::json;
        use std::time::Duration;
        type Seen = [(String, String)];
        let server = own_server().await;
        let loom = tab(&server).await;
        server
            .mock_sync()
            .respond_with_code_and_json(200, json!({"next_batch": "s1"}))
            .mount()
            .await;
        loom.set_ghost_presence(true).await.unwrap();
        loom.observe_sync(|_| true).await.unwrap();
        let said = |timeout: &str, presence: &str| (timeout.to_owned(), presence.to_owned());
        let waits = |presence| said("30000", presence);
        // Until the last few requests have the wait for news among them.
        let latest = async |done: &dyn Fn(&Seen) -> bool| {
            tokio::time::timeout(Duration::from_secs(10), async {
                loop {
                    let seen = presence_seen(&server).await;
                    if let Some(last) = seen.len().checked_sub(4).map(|from| &seen[from..])
                        && done(last)
                    {
                        return;
                    }
                    tokio::time::sleep(Duration::from_millis(5)).await;
                }
            })
            .await
        };
        latest(&|last| last.len() == 4).await.unwrap();
        let seen = presence_seen(&server).await;
        assert!(seen.contains(&waits("offline")), "{seen:?}");
        assert!(seen.iter().all(|(_, p)| p == "offline"), "{seen:?}");

        for (offline, presence) in [(false, "online"), (true, "offline")] {
            loom.set_ghost_presence(offline).await.unwrap();
            let agree = |last: &Seen| {
                last.contains(&waits(presence))
                    && last.contains(&said("0", presence))
                    && last.iter().all(|(_, p)| p == presence)
            };
            let agreed = latest(&agree).await.is_ok();
            assert!(agreed, "never settled on {presence}");
        }
        loom.stop().await;
    }

    /// Ghost Mode turned on while a tab waits for news holds for the very
    /// next request, and for the one that takes that news.
    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn ghost_mode_turned_on_during_a_long_poll_covers_the_sync_after_it() {
        use serde_json::json;
        use std::time::Duration;
        use wiremock::{
            Mock, ResponseTemplate,
            matchers::{path_regex, query_param},
        };
        let server = own_server().await;
        let loom = tab(&server).await;
        let answer = ResponseTemplate::new(200).set_body_json(json!({"next_batch": "s1"}));
        Mock::given(path_regex("/sync$"))
            .and(query_param("timeout", "30000"))
            .respond_with(answer.clone().set_delay(Duration::from_millis(700)))
            .with_priority(1)
            .mount(server.server())
            .await;
        Mock::given(path_regex("/sync$"))
            .respond_with(answer)
            .mount(server.server())
            .await;
        loom.set_ghost_presence(false).await.unwrap();
        loom.observe_sync(|_| true).await.unwrap();
        let requests = async |count: usize| {
            tokio::time::timeout(Duration::from_secs(10), async {
                loop {
                    let seen = presence_seen(&server).await;
                    if seen.len() >= count {
                        return seen;
                    }
                    tokio::time::sleep(Duration::from_millis(5)).await;
                }
            })
            .await
            .unwrap()
        };
        let said = |timeout: &str, presence: &str| (timeout.to_owned(), presence.to_owned());
        let open = requests(2).await;
        assert_eq!(open, [said("0", "online"), said("30000", "online")]);
        loom.set_ghost_presence(true).await.unwrap();
        let after = requests(4).await;
        assert_eq!(after[2].1, "offline");
        assert_eq!(after[3], said("0", "offline"));
        loom.stop().await;
    }

    /// A browser's tab gives up its wait for news to say that it is no longer
    /// in use, and asks again from the same place.
    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn a_presence_change_cuts_a_tabs_long_poll_short() {
        use serde_json::json;
        use std::time::Duration;
        use wiremock::{
            Mock, ResponseTemplate,
            matchers::{path_regex, query_param},
        };
        let server = own_server().await;
        let loom = tab(&server).await;
        let answer = ResponseTemplate::new(200).set_body_json(json!({"next_batch": "s1"}));
        Mock::given(path_regex("/sync$"))
            .and(query_param("timeout", "0"))
            .respond_with(answer.clone())
            .mount(server.server())
            .await;
        // Every wait for news lasts longer than the test.
        Mock::given(path_regex("/sync$"))
            .respond_with(answer.set_delay(Duration::from_secs(60)))
            .mount(server.server())
            .await;
        loom.set_ghost_presence(false).await.unwrap();
        loom.observe_sync(|_| true).await.unwrap();
        eventually(async || presence_seen(&server).await.len() == 2).await;
        // The same again is no change.
        loom.set_ghost_presence(false).await.unwrap();
        // Neither is one that does not last.
        for offline in [true, false, true, false, true, false] {
            loom.set_ghost_presence(offline).await.unwrap();
        }
        tokio::time::sleep(Duration::from_millis(600)).await;
        assert_eq!(presence_seen(&server).await.len(), 2);
        for (requests, offline, presence) in [(3, true, "offline"), (4, false, "online")] {
            loom.set_ghost_presence(offline).await.unwrap();
            eventually(async || presence_seen(&server).await.len() == requests).await;
            let seen = presence_seen(&server).await;
            let (timeout, said) = seen.last().unwrap();
            assert_eq!(said, presence);
            // What is left of the thirty seconds, not thirty more.
            assert!((1..30_000).contains(&timeout.parse::<u32>().unwrap()));
        }
        let all = server.server().received_requests().await.unwrap();
        let since = all.iter().filter(|r| r.url.path().ends_with("/sync"));
        let since = since.filter_map(|r| {
            let mut query = r.url.query_pairs();
            query
                .find(|(k, _)| k == "since")
                .map(|(_, v)| v.into_owned())
        });
        assert_eq!(since.collect::<Vec<_>>(), ["s1"; 3]);
        loom.stop().await;
    }

    /// Elsewhere the /sync goes on, for giving it up could lose keys, and the
    /// server is told beside it. What the /sync brings is taken as ever.
    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn a_presence_change_is_told_during_a_long_poll() {
        use serde_json::json;
        use std::time::Duration;
        use wiremock::{Mock, ResponseTemplate, matchers::path_regex};
        let server = own_server().await;
        let client = server.client_builder().build().await;
        let loom = super::LoomClient::new(client, std::env::temp_dir());
        Mock::given(path_regex("/presence/.*/status$"))
            .and(wiremock::matchers::method("GET"))
            .respond_with(
                ResponseTemplate::new(200)
                    .set_body_json(json!({"presence": "online", "status_msg": "gone fishing"})),
            )
            .mount(server.server())
            .await;
        Mock::given(path_regex("/presence/.*/status$"))
            .and(wiremock::matchers::method("PUT"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({})))
            .mount(server.server())
            .await;
        let list = json!({"events": ["$gone"]});
        let news = json!({"next_batch": "s1", "account_data": {"events": [
            {"type": super::LoomClient::HIDDEN, "content": list}]}});
        Mock::given(path_regex("/sync$"))
            .respond_with(
                ResponseTemplate::new(200)
                    .set_body_json(news)
                    .set_delay(Duration::from_secs(3)),
            )
            .mount(server.server())
            .await;
        let told = async || {
            let all = server.server().received_requests().await.unwrap();
            let puts = all.iter().filter(|r| r.method.as_str() == "PUT");
            puts.map(|r| r.body_json::<serde_json::Value>().unwrap())
                .map(|b| {
                    assert_eq!(b["status_msg"], "gone fishing");
                    b["presence"].as_str().unwrap().to_owned()
                })
                .collect::<Vec<_>>()
        };
        loom.set_ghost_presence(false).await.unwrap();
        loom.observe_sync(|_| true).await.unwrap();
        eventually(async || presence_seen(&server).await.len() == 1).await;
        // The /sync said so itself.
        assert!(told().await.is_empty());
        loom.set_ghost_presence(true).await.unwrap();
        eventually(async || told().await == ["offline"]).await;
        assert_eq!(presence_seen(&server).await.len(), 1, "it still waits");
        // Its answer is taken, and as it said online the server is told once
        // more when it ends.
        eventually(async || loom.hidden.borrow().contains("$gone")).await;
        eventually(async || told().await == ["offline", "offline"]).await;
        eventually(async || presence_seen(&server).await.len() == 2).await;
        assert_eq!(presence_seen(&server).await[1].1, "offline");
        loom.set_ghost_presence(false).await.unwrap();
        eventually(async || told().await == ["offline", "offline", "online"]).await;
        loom.stop().await;
    }

    /// What the server was told while it answers each PUT of a presence with
    /// `answer`, during a /sync that said offline.
    #[cfg(not(target_family = "wasm"))]
    async fn presence_puts(
        answer: wiremock::ResponseTemplate,
        go: impl AsyncFnOnce(&super::SyncPresence, &dyn Fn() -> Vec<String>),
    ) {
        use std::sync::{Arc, Mutex};
        use wiremock::{Mock, ResponseTemplate, matchers::path_regex};
        let server = own_server().await;
        let client = server.client_builder().build().await;
        Mock::given(path_regex("/presence/.*/status$"))
            .and(wiremock::matchers::method("GET"))
            .respond_with(ResponseTemplate::new(404))
            .mount(server.server())
            .await;
        let puts = Arc::new(Mutex::new(Vec::new()));
        let log = puts.clone();
        Mock::given(path_regex("/presence/.*/status$"))
            .and(wiremock::matchers::method("PUT"))
            .respond_with(move |r: &wiremock::Request| {
                let body = r.body_json::<serde_json::Value>().unwrap();
                let said = body["presence"].as_str().unwrap().to_owned();
                log.lock().unwrap().push(said);
                answer.clone()
            })
            .mount(server.server())
            .await;
        let presence = super::SyncPresence::default();
        let _asked = presence.ask();
        let told = || puts.lock().unwrap().clone();
        tokio::select! {
            () = presence.keep_told(&client) => {},
            () = go(&presence, &told) => {},
        }
    }

    /// The request can arrive and its answer be lost, and then the server has
    /// the account online for good unless it hears that it left.
    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn leaving_is_told_after_an_online_nobody_answered() {
        let lost = wiremock::ResponseTemplate::new(502);
        presence_puts(lost, async |presence, puts| {
            presence.set(true);
            eventually(async || puts() == ["online"]).await;
            presence.set(false);
            eventually(async || puts() == ["online", "offline"]).await;
            // And coming back, after an offline that may have arrived.
            presence.set(true);
            eventually(async || puts() == ["online", "offline", "online"]).await;
        })
        .await;
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn a_server_without_presence_is_not_asked_again() {
        for (code, again) in [(501, false), (502, true)] {
            let server = own_server().await;
            let client = server.client_builder().build().await;
            wiremock::Mock::given(wiremock::matchers::path_regex("/presence/"))
                .respond_with(wiremock::ResponseTemplate::new(code))
                .mount(server.server())
                .await;
            for online in [true, false] {
                let done = super::tell_presence(&client, online).await;
                assert_eq!(done, !again, "{code} {online}");
            }
        }
    }

    /// Coming back is said by the next /sync too. Leaving is said only once.
    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn a_stray_501_to_leaving_is_worth_another_try() {
        use wiremock::{Mock, ResponseTemplate, matchers};
        let server = own_server().await;
        let client = server.client_builder().build().await;
        let mock = |verb: &str| {
            Mock::given(matchers::method(verb)).and(matchers::path_regex("/presence/"))
        };
        mock("PUT")
            .respond_with(ResponseTemplate::new(501))
            .mount(server.server())
            .await;
        mock("GET")
            .respond_with(
                ResponseTemplate::new(200).set_body_json(serde_json::json!({"presence": "online"})),
            )
            .mount(server.server())
            .await;
        assert!(!super::tell_presence(&client, false).await);
        assert!(super::tell_presence(&client, true).await);
    }

    /// Every answer is taken, whenever the presence changes: here again and
    /// again while answers come.
    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn an_answer_that_comes_with_a_presence_change_is_kept() {
        use serde_json::json;
        use std::time::Duration;
        use wiremock::{Mock, Request, ResponseTemplate, matchers::path_regex};
        for shared in [true, false] {
            let server = own_server().await;
            let loom = if shared {
                tab(&server).await
            } else {
                let client = server.client_builder().build().await;
                super::LoomClient::new(client, std::env::temp_dir())
            };
            // Each answer hides one more message, after the token it is
            // asked from, as a server's does.
            Mock::given(path_regex("/sync$"))
                .respond_with(|r: &Request| {
                    let query = |key: &str| {
                        let mut all = r.url.query_pairs();
                        all.find(|(k, _)| k == key).map(|(_, v)| v.into_owned())
                    };
                    let next = query("since").map_or(0, |s| s.parse::<u32>().unwrap()) + 1;
                    let event = json!({"type": super::LoomClient::HIDDEN,
                        "content": {"events": [format!("${next}")]}});
                    let wait = if query("timeout").unwrap() == "0" {
                        0
                    } else {
                        205
                    };
                    ResponseTemplate::new(200)
                        .set_delay(Duration::from_millis(wait))
                        .set_body_json(json!({"next_batch": next.to_string(),
                            "account_data": {"events": [event]}}))
                })
                .mount(server.server())
                .await;
            loom.observe_sync(|_| true).await.unwrap();
            for step in 0..24u64 {
                loom.set_ghost_presence(step % 2 == 0).await.unwrap();
                tokio::time::sleep(Duration::from_millis(180 + step * 5)).await;
            }
            let hidden = loom.hidden.borrow().clone();
            loom.stop().await;
            assert!(hidden.len() > 5, "{hidden:?}");
            for n in 1..=hidden.len() {
                assert!(hidden.contains(&format!("${n}")), "{n} of {hidden:?}");
            }
        }
    }

    #[cfg(not(target_family = "wasm"))]
    async fn eventually(done: impl AsyncFn() -> bool) {
        let wait = async {
            while !done().await {
                tokio::time::sleep(std::time::Duration::from_millis(5)).await;
            }
        };
        let done = tokio::time::timeout(std::time::Duration::from_secs(10), wait).await;
        done.expect("it never came to that");
    }

    /// A push that starts Loom in the background is not somebody using it,
    /// so its sync keeps the account offline until a visible app says
    /// otherwise. Nor does a later push change what that app said (#251).
    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn a_push_alone_never_shows_the_account_online() {
        use serde_json::json;
        let server = own_server().await;
        let client = server.client_builder().build().await;
        let loom = super::LoomClient::new(client, std::env::temp_dir());
        server
            .mock_sync()
            .respond_with_code_and_json(200, json!({"next_batch": "s1"}))
            .mount()
            .await;
        loom.catch_up().await.unwrap();
        let said = |presence: &str| ("0".to_owned(), presence.to_owned());
        assert_eq!(presence_seen(&server).await, [said("offline")]);
        loom.set_ghost_presence(false).await.unwrap();
        loom.catch_up().await.unwrap();
        assert_eq!(presence_seen(&server).await[1], said("online"));
        loom.stop().await;
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn sync_reattaches_and_recovers_without_a_second_owner() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use serde_json::json;
        use std::time::Duration;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = super::LoomClient::new(client, std::env::temp_dir());
        let mut room_updates = loom.changes.subscribe();
        let failure = server
            .mock_sync()
            .respond_with_code_and_json(
                400,
                json!({
                    "errcode":"M_UNKNOWN", "error":"temporary"
                }),
            )
            .mount_as_scoped()
            .await;
        let (tx, mut original) = tokio::sync::mpsc::unbounded_channel();
        loom.observe_sync(move |s| tx.send(s).is_ok())
            .await
            .unwrap();
        assert_eq!(original.recv().await.unwrap(), "running");
        let failed = tokio::time::timeout(Duration::from_secs(5), original.recv())
            .await
            .unwrap()
            .unwrap();
        assert!(failed.starts_with("error:"));
        drop(failure);
        let _success = server
            .mock_sync()
            .respond_with_code_and_json(200, json!({"next_batch":"s1"}))
            .mount_as_scoped()
            .await;
        let (tx, mut second) = tokio::sync::mpsc::unbounded_channel();
        loom.observe_sync(move |s| tx.send(s).is_ok())
            .await
            .unwrap();
        assert_eq!(second.recv().await.unwrap(), failed);
        tokio::time::timeout(Duration::from_secs(5), async {
            assert_eq!(original.recv().await.unwrap(), crate::RECONNECTING);
            assert_eq!(second.recv().await.unwrap(), crate::RECONNECTING);
            for _ in 0..2 {
                assert_eq!(original.recv().await.unwrap(), "synced");
                assert_eq!(second.recv().await.unwrap(), "synced");
            }
        })
        .await
        .unwrap();
        assert!(matches!(
            room_updates.try_recv(),
            Err(tokio::sync::broadcast::error::TryRecvError::Empty)
        ));
        // Only the try after the failure asks for an answer at once.
        let waits: Vec<_> = syncs_seen(&server)
            .await
            .into_iter()
            .map(|(_, timeout)| timeout.unwrap())
            .take(3)
            .collect();
        assert_eq!(waits, ["30000", "0", "30000"]);
        // The outbox, one worker, the check of the account's keys and two
        // observers, all owned by this account.
        assert_eq!(loom.tasks.lock().unwrap().len(), 5);
        loom.stop().await;
        assert!(loom.tasks.lock().unwrap().is_empty());
    }

    /// The SDK reports a room's changes before it has applied the whole
    /// response. An empty list shows the rooms at once; a list with rooms
    /// waits for the rest, but never for an idle poll.
    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn room_list_shows_first_rooms_then_waits_for_the_sync_being_applied() {
        use matrix_sdk::{
            ruma::events::AnyGlobalAccountDataEvent, test_utils::mocks::MatrixMockServer,
        };
        use serde_json::json;
        use std::{sync::Arc, time::Duration};
        use tokio::{sync::Notify, time::timeout};
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = super::LoomClient::new(client.clone(), std::env::temp_dir());
        // The SDK runs account data handlers after it has saved the response
        // and reported its rooms, so this one keeps the response unfinished.
        let (applying, finish) = (Arc::new(Notify::new()), Arc::new(Notify::new()));
        client.add_event_handler({
            let (applying, finish) = (applying.clone(), finish.clone());
            move |_: AnyGlobalAccountDataEvent| async move {
                applying.notify_one();
                finish.notified().await;
            }
        });
        let sync = server.mock_sync().respond_with_code_and_json(
            200,
            json!({
                "next_batch": "s1",
                "account_data": {"events": [{"type": "m.direct", "content": {}}]},
                "rooms": {"join": {"!new:loom.test": {"timeline": {"events": [{
                    "type": "m.room.message", "sender": "@a:loom.test", "event_id": "$m",
                    "origin_server_ts": 10, "content": {"msgtype": "m.text", "body": "hi"}
                }]}}}}
            }),
        );
        let first = sync.mount_as_scoped().await;
        let (tx, mut rows) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_rooms(move |rooms| {
            let _ = tx.send(rooms.len());
        })
        .await
        .unwrap();
        assert_eq!(rows.recv().await, Some(0));
        loom.observe_sync(|_| true).await.unwrap();
        timeout(Duration::from_secs(5), applying.notified())
            .await
            .unwrap();
        // Later syncs stay open, as a long poll with nothing to report.
        drop(first);
        server
            .mock_sync()
            .respond_with(
                wiremock::ResponseTemplate::new(200)
                    .set_body_json(json!({"next_batch": "s2"}))
                    .set_delay(Duration::from_secs(60)),
            )
            .mount()
            .await;
        // The first rooms show while the response is still being applied.
        assert_eq!(
            timeout(Duration::from_secs(5), rows.recv()).await.unwrap(),
            Some(1)
        );
        let _ = loom.changes.send(super::Stale {
            all: true,
            ..Default::default()
        });
        // Well past the debounce that follows a room's update.
        assert!(timeout(Duration::from_secs(1), rows.recv()).await.is_err());
        finish.notify_one();
        assert_eq!(
            timeout(Duration::from_secs(5), rows.recv()).await.unwrap(),
            Some(1)
        );
        // Let refreshes that follow the sync finish, then change a room
        // while the next sync is waiting on the server.
        while timeout(Duration::from_secs(1), rows.recv()).await.is_ok() {}
        assert!(loom.sync_from.borrow().is_some());
        let _ = loom.changes.send(super::Stale {
            all: true,
            ..Default::default()
        });
        assert_eq!(
            timeout(Duration::from_secs(5), rows.recv()).await.unwrap(),
            Some(1)
        );
        loom.stop().await;
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn preview_tracks_cached_messages_across_trailing_state_without_paginating() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use serde_json::json;
        use wiremock::{Mock, ResponseTemplate, matchers::path_regex};
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = super::LoomClient::new(client.clone(), std::env::temp_dir());
        Mock::given(path_regex("/messages$"))
            .respond_with(ResponseTemplate::new(404))
            .expect(0)
            .mount(server.server())
            .await;
        for ts in [10, 20] {
            let body = format!("message {ts}");
            let _sync = server.mock_sync().respond_with_code_and_json(200, json!({
                "next_batch": format!("s{ts}"), "rooms": {"join": {"!cached:loom.test": {"timeline": {
                    "prev_batch": "older", "events": [
                        {"type": "m.room.message", "sender": "@a:loom.test", "event_id": format!("$m{ts}"),
                         "origin_server_ts": ts, "content": {"msgtype": "m.text", "body": body}},
                        {"type": "m.room.name", "state_key": "", "sender": "@a:loom.test", "event_id": format!("$n{ts}"),
                         "origin_server_ts": ts + 1, "content": {"name": "room"}}
                    ]
                }}}}
            })).mount_as_scoped().await;
            client.sync_once(Default::default()).await.unwrap();
            let room = loom.room("!cached:loom.test").unwrap();
            let (cache, _keep) = client
                .event_cache()
                .unwrap()
                .room(room.room_id())
                .await
                .unwrap();
            tokio::time::timeout(std::time::Duration::from_secs(5), async {
                while cache.events().await.unwrap().len() < if ts == 10 { 2 } else { 4 } {
                    tokio::task::yield_now().await;
                }
            })
            .await
            .unwrap();
            loom.fill_preview(room.room_id().as_str()).await.unwrap();
            let row = super::summarize(&room, &serde_json::Value::Null).await;
            assert_eq!((row.last_message, row.last_ts), (Some(body), Some(ts)));
        }
    }

    /// Rooms everyone else left keep their former members' names; once quiet
    /// for a week they move to the archive. Lazy loading leaves out the leave
    /// events, so the fill fetches the full member list for these rooms only.
    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn rooms_everyone_left_keep_former_names_and_archive_when_quiet() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use serde_json::json;
        use wiremock::{Mock, ResponseTemplate, matchers::path_regex};
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = super::LoomClient::new(client.clone(), std::env::temp_dir());
        let me = client.user_id().unwrap().to_string();
        let now = u64::from(matrix_sdk::ruma::MilliSecondsSinceUnixEpoch::now().0);
        let member = |user: &str, membership: &str, prev: Option<serde_json::Value>| {
            let mut m = json!({"type": "m.room.member", "state_key": user, "sender": user, "origin_server_ts": 1,
                "event_id": format!("${}-{membership}", &user[1..user.find(':').unwrap()]),
                "content": {"membership": membership}});
            if let Some(prev) = prev {
                m["unsigned"] = json!({"prev_content": prev});
            }
            m
        };
        let own = member(&me, "join", None);
        let gone = |user: &str, name: &str| {
            member(
                user,
                "leave",
                Some(json!({"membership": "join", "displayname": name})),
            )
        };
        let bot = member(
            "@sh-whatsappbot:beeper.local",
            "leave",
            Some(
                json!({"membership": "join", "displayname": "WhatsApp bridge bot", "com.beeper.bridge.is_bridge_bot": true}),
            ),
        );
        let message = |ts: u64| {
            json!({"type": "m.room.message", "sender": "@alice:loom.test", "event_id": format!("$m{ts}"),
            "origin_server_ts": ts, "content": {"msgtype": "m.text", "body": "bye"}})
        };
        let rooms = [
            (
                "recent",
                vec![own.clone(), gone("@alice:loom.test", "Alice Example"), bot],
                Some(now - 1000),
            ),
            (
                "stale",
                vec![own.clone(), gone("@bob:loom.test", "Bob")],
                Some(1),
            ),
            ("never", vec![own.clone()], None),
        ];
        let mut joined = serde_json::Map::new();
        for (id, members, ts) in &rooms {
            // The sync carries only our own member event, as lazy loading does.
            let made = uncounted("m.room.create", "", json!({"room_version": "11"}));
            joined.insert(format!("!{id}:loom.test"), json!({"state": {"events": [made, own]},
                "timeline": {"prev_batch": "older", "events": ts.map(message).into_iter().collect::<Vec<_>>()}}));
            Mock::given(path_regex(format!(r"/rooms/(?:!|%21){id}(?::|%3A)loom\.test/members$")))
                // /members returns full client events, with their room ID.
                .respond_with(ResponseTemplate::new(200).set_body_json(json!({"chunk": members.iter().map(|m| {
                    let mut m = m.clone(); m["room_id"] = json!(format!("!{id}:loom.test")); m }).collect::<Vec<_>>()})))
                .expect(1).mount(server.server()).await;
        }
        joined.insert(
            "!peer:loom.test".into(),
            json!({"state": {"events": [own,
            member("@carol:loom.test", "join", None)]}}),
        );
        Mock::given(path_regex(
            r"/rooms/(?:!|%21)peer(?::|%3A)loom\.test/members$",
        ))
        .respond_with(ResponseTemplate::new(500))
        .expect(0)
        .mount(server.server())
        .await;
        Mock::given(path_regex("/messages$"))
            .respond_with(
                ResponseTemplate::new(200)
                    .set_body_json(json!({"start": "t0", "chunk": [], "state": []})),
            )
            .mount(server.server())
            .await;
        server
            .mock_sync()
            .respond_with_code_and_json(200, json!({"next_batch": "s1", "rooms": {"join": joined}}))
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        loom.fill_previews().await;
        let row = |id: &str| {
            let room = loom.room(&format!("!{id}:loom.test")).unwrap();
            async move { super::summarize(&room, &serde_json::Value::Null).await }
        };
        let (recent, stale, never, peer) = (
            row("recent").await,
            row("stale").await,
            row("never").await,
            row("peer").await,
        );
        assert_eq!(
            (recent.name.as_str(), recent.archived),
            ("Alice Example", false)
        );
        assert_eq!((stale.name.as_str(), stale.archived), ("Bob", true));
        // The server knows of nobody who was ever here but this account.
        assert_eq!(
            (never.name.as_str(), never.archived),
            ("Notes to self", false)
        );
        assert_eq!((peer.name.as_str(), peer.archived), ("carol", false));
    }

    /// A room whose sync carried no member state looks empty to the SDK until
    /// its member list loads; it must then take its spec name from the people
    /// in it, even if no later sync touches it (#114).
    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn rooms_with_people_lose_empty_room_once_members_load() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use serde_json::json;
        use wiremock::{Mock, ResponseTemplate, matchers::path_regex};
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = super::LoomClient::new(client.clone(), std::env::temp_dir());
        let me = client.user_id().unwrap().to_string();
        let member = |user: &str, name: &str| {
            json!({"type": "m.room.member", "state_key": user, "sender": user,
            "origin_server_ts": 1, "event_id": format!("${}", &user[1..user.find(':').unwrap()]),
            "content": {"membership": "join", "displayname": name}})
        };
        let own = member(&me, "Me");
        // (room, sync summary, people /members returns besides us)
        let rooms = [
            (
                "bare",
                json!({}),
                vec![member("@alice:loom.test", "Alice"), {
                    let mut bot = member("@sh-whatsappbot:beeper.local", "WhatsApp bridge bot");
                    bot["content"]["com.beeper.bridge.is_bridge_bot"] = json!(true);
                    bot
                }],
            ),
            (
                "heroes",
                json!({"m.heroes": ["@bob:loom.test"]}),
                vec![member("@bob:loom.test", "Bob")],
            ),
            (
                "group",
                json!({}),
                vec![
                    member("@carol:loom.test", "Carol"),
                    member("@dave:loom.test", "Dave"),
                ],
            ),
        ];
        let mut joined = serde_json::Map::new();
        for (id, summary, people) in &rooms {
            joined.insert(format!("!{id}:loom.test"), json!({"summary": summary, "state": {"events": [own]},
                "timeline": {"events": [{"type": "m.room.message", "sender": me, "event_id": format!("$m-{id}"),
                    "origin_server_ts": 2, "content": {"msgtype": "m.text", "body": "hi"}}]}}));
            let chunk: Vec<_> = std::iter::once(&own)
                .chain(people)
                .map(|m| {
                    let mut m = m.clone();
                    m["room_id"] = json!(format!("!{id}:loom.test"));
                    m
                })
                .collect();
            Mock::given(path_regex(format!(
                r"/rooms/(?:!|%21){id}(?::|%3A)loom\.test/members$"
            )))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({"chunk": chunk})))
            .expect(1)
            .mount(server.server())
            .await;
        }
        server
            .mock_sync()
            .respond_with_code_and_json(200, json!({"next_batch": "s1", "rooms": {"join": joined}}))
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        loom.fill_previews().await;
        let mut names = Vec::new();
        for (id, ..) in &rooms {
            let room = loom.room(&format!("!{id}:loom.test")).unwrap();
            let row = super::summarize(&room, &serde_json::Value::Null).await;
            names.push((row.name, row.archived));
        }
        assert_eq!(
            names,
            [
                ("Alice".to_owned(), false),
                ("Bob".to_owned(), false),
                ("Carol, Dave".to_owned(), false)
            ]
        );
    }

    /// Discord guild and Slack workspace channels go to Channels with their
    /// server's name; their DMs and group DMs stay in Chats. bridgev2 Slack
    /// gives every portal, DMs included, the workspace as `network`. A
    /// community group on any other network is never moved for you (#42).
    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn server_channels_leave_chats_but_their_dms_stay() {
        use matrix_sdk::{ruma::RoomId, test_utils::mocks::MatrixMockServer};
        use serde_json::json;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_string();
        let own = json!({"type": "m.room.member", "state_key": me, "sender": me, "event_id": "$own",
            "origin_server_ts": 1, "content": {"membership": "join"}});
        // (room, protocol, parent, room_type, room_type.v2, is a channel,
        // named after its parent)
        let cases = [
            (
                "discord-channel",
                "discordgo",
                Some("Multirotor"),
                None,
                None,
                true,
                true,
            ),
            (
                "discord-dm",
                "discordgo",
                None,
                Some("dm"),
                Some("dm"),
                false,
                false,
            ),
            (
                "discord-group",
                "discordgo",
                None,
                Some("dm"),
                Some("group_dm"),
                false,
                false,
            ),
            (
                "slack-channel",
                "slackgo",
                Some("Petal Lab"),
                None,
                Some(""),
                true,
                true,
            ),
            (
                "slack-dm",
                "slackgo",
                Some("Petal Lab"),
                Some("dm"),
                Some("dm"),
                false,
                false,
            ),
            (
                "slack-group",
                "slackgo",
                Some("Petal Lab"),
                Some("dm"),
                Some("group_dm"),
                false,
                false,
            ),
            // A WhatsApp community's group has a parent too. It stays a
            // chat, and only carries the community's name for when it is
            // sent to Channels by hand.
            (
                "whatsapp-community",
                "whatsapp",
                Some("Neighbours"),
                None,
                Some(""),
                false,
                true,
            ),
            // A community's own DM-typed room carries no community.
            (
                "whatsapp-dm",
                "whatsapp",
                Some("Neighbours"),
                Some("dm"),
                Some("dm"),
                false,
                false,
            ),
        ];
        let mut rooms = serde_json::Map::new();
        for (id, protocol, guild, kind, kind2, _, _) in cases {
            let mut c = json!({"protocol": {"id": protocol}, "bridgebot": "@bot:loom.test",
                "channel": {"id": id}});
            if let Some(guild) = guild {
                c["network"] = json!({"id": format!("{guild}-id"), "displayname": guild});
            }
            if let Some(kind) = kind {
                c["com.beeper.room_type"] = json!(kind);
            }
            if let Some(kind2) = kind2 {
                c["com.beeper.room_type.v2"] = json!(kind2);
            }
            rooms.insert(format!("!{id}:loom.test"), json!({"state": {"events": [own, {"type": "m.bridge",
                "state_key": id, "sender": "@bot:loom.test", "event_id": format!("${id}"), "origin_server_ts": 1,
                "content": c}]}}));
        }
        server
            .mock_sync()
            .respond_with_code_and_json(200, json!({"next_batch": "s1", "rooms": {"join": rooms}}))
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        for (id, _, guild, _, _, channel, named) in cases {
            let room = client
                .get_room(&RoomId::parse(format!("!{id}:loom.test")).unwrap())
                .unwrap();
            let row = super::summarize(&room, &serde_json::Value::Null).await;
            assert_eq!(
                (row.is_channel, row.server.as_deref()),
                (channel, guild.filter(|_| named)),
                "{id}"
            );
        }
    }

    /// A Matrix room in a named space is a channel of that space (#42, #248).
    /// A direct chat, an invite, a bridge's portal in a per-account bridge
    /// space, a room the space has dropped, one that only claims a parent and
    /// one in a space nobody named all stay chats.
    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn a_named_spaces_room_is_its_channel_and_nothing_else_is() {
        use matrix_sdk::{ruma::RoomId, test_utils::mocks::MatrixMockServer};
        use serde_json::json;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_string();
        let own = json!({"type": "m.room.member", "state_key": me, "sender": me, "event_id": "$own",
            "origin_server_ts": 1, "content": {"membership": "join"}});
        let child = |room: &str, via: serde_json::Value| {
            json!({"type": "m.space.child", "state_key": format!("!{room}:loom.test"), "sender": me,
                "event_id": format!("$child-{room}"), "origin_server_ts": 1, "content": via})
        };
        let listed = json!({"via": ["loom.test"]});
        let space = |name: &str, children: Vec<serde_json::Value>| {
            let mut events = vec![
                own.clone(),
                json!({"type": "m.room.create", "state_key": "", "sender": me, "event_id": format!("$create-{name}"),
                    "origin_server_ts": 1, "content": {"type": "m.space", "room_version": "11"}}),
                json!({"type": "m.room.name", "state_key": "", "sender": me, "event_id": format!("$name-{name}"),
                    "origin_server_ts": 1, "content": {"name": name}}),
            ];
            events.extend(children);
            json!({"state": {"events": events}, "summary": {"m.joined_member_count": 5}})
        };
        let plain = json!({"state": {"events": [own]}, "summary": {"m.joined_member_count": 3}});
        let member = |name: &str, state: &str| {
            json!({"type": "m.room.member", "state_key": format!("@{name}:loom.test"),
                "sender": format!("@{name}:loom.test"), "event_id": format!("$member-{name}"),
                "origin_server_ts": 1, "content": {"membership": state, "displayname": name}})
        };
        let with = |people: &[&str]| {
            let mut events = vec![own.clone()];
            events.extend(people.iter().map(|p| member(p, "join")));
            json!({"state": {"events": events},
                "summary": {"m.joined_member_count": people.len() + 1, "m.invited_member_count": 0}})
        };
        let mut nameless = space("", vec![child("drawer", listed.clone())]);
        nameless["state"]["events"]
            .as_array_mut()
            .unwrap()
            .remove(2);
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch": "s1", "account_data": {"events": [{"type": "m.direct", "content": {
                    "@robin:loom.test": ["!direct:loom.test", "!several:loom.test"]}}]},
                    "rooms": {"invite": {"!asked:loom.test": {"invite_state": {"events": [
                        {"type": "m.room.member", "sender": "@robin:loom.test", "state_key": me,
                            "content": {"membership": "invite"}}]}}}, "join": {
                    "!direct:loom.test": with(&["robin"]),
                    "!several:loom.test": with(&["robin", "wren"]),
                    "!faces:loom.test": with(&["robin", "wren"]),
                    "!drawer:loom.test": plain,
                    "!nameless:loom.test": nameless,
                    "!garden:loom.test": space("Garden Club", vec![
                        child("seeds", listed.clone()),
                        child("direct", listed.clone()),
                        child("several", listed.clone()),
                        child("faces", listed.clone()),
                        child("asked", listed.clone()),
                        child("both", listed.clone()),
                        child("dropped", json!({})),
                        child("beds", listed.clone()),
                    ]),
                    "!atlas:loom.test": space("Atlas", vec![child("both", listed.clone())]),
                    "!beds:loom.test": space("Raised Beds", vec![child("sprouts", listed.clone())]),
                    "!ring-a:loom.test": space("Ring A", vec![
                        child("ring-b", listed.clone()),
                        child("looped", listed.clone()),
                    ]),
                    "!ring-b:loom.test": space("Ring B", vec![child("ring-a", listed.clone())]),
                    "!sprouts:loom.test": plain,
                    "!looped:loom.test": plain,
                    "!bridge-space:loom.test": space("Discord", vec![child("portal", listed)]),
                    "!seeds:loom.test": plain,
                    "!both:loom.test": plain,
                    "!dropped:loom.test": plain,
                    "!claims:loom.test": {"state": {"events": [own, {"type": "m.space.parent",
                        "state_key": "!garden:loom.test", "sender": me, "event_id": "$parent",
                        "origin_server_ts": 1, "content": {"via": ["loom.test"]}}]}},
                    "!portal:loom.test": {"state": {"events": [own, {"type": "m.bridge",
                        "state_key": "portal", "sender": "@bot:loom.test", "event_id": "$portal",
                        "origin_server_ts": 1, "content": {"protocol": {"id": "discordgo"},
                            "bridgebot": "@bot:loom.test", "channel": {"id": "portal"},
                            "com.beeper.room_type": "dm", "com.beeper.room_type.v2": "group_dm"}}]}},
                }}}),
            )
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        for (id, space) in [
            ("seeds", Some("Garden Club")),
            ("both", Some("Atlas")),
            // A space inside a space: the outermost one names the room.
            ("sprouts", Some("Garden Club")),
            // Spaces that only list each other still name their room.
            ("looped", Some("Ring A")),
            ("faces", Some("Garden Club")),
            ("direct", None),
            ("asked", None),
            ("dropped", None),
            ("claims", None),
            ("portal", None),
            ("garden", None),
            ("drawer", None),
        ] {
            let room = client
                .get_room(&RoomId::parse(format!("!{id}:loom.test")).unwrap())
                .unwrap();
            let row = super::summarize(&room, &serde_json::Value::Null).await;
            assert_eq!(
                (row.is_channel, row.server.as_deref()),
                (space.is_some(), space),
                "{id}"
            );
            // Back in Chats, its people stand in for a photo it lacks.
            assert_eq!(row.faces.len(), if id == "faces" { 2 } else { 0 }, "{id}");
        }
        // `m.direct` lists it, but it has three people: which it is, is not
        // for Loom to say. It keeps the space's name for a move by hand.
        let several = client
            .get_room(&RoomId::parse("!several:loom.test").unwrap())
            .unwrap();
        let row = super::summarize(&several, &serde_json::Value::Null).await;
        assert_eq!(
            (row.is_direct, row.is_channel, row.server.as_deref()),
            (false, false, Some("Garden Club"))
        );
    }

    /// The Telegram bridge has no word for a broadcast channel, only the
    /// power levels it gives one (#42). Everything else on Telegram, and
    /// anything with other levels, stays a chat.
    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn a_telegram_broadcast_channel_is_known_by_its_power_levels() {
        use matrix_sdk::{ruma::RoomId, test_utils::mocks::MatrixMockServer};
        use serde_json::json;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_string();
        let bot = "@telegrambot:loom.test";
        let ghost = "@telegram_channel-1234:loom.test";
        let levels = |send: i64, users: serde_json::Value| {
            Some(
                json!({"events_default": send, "users_default": 0, "state_default": 75,
                "users": users}),
            )
        };
        let broadcast = || levels(42, json!({bot: 100, ghost: 75, me.as_str(): 0}));
        let portal = |id: &str| {
            json!({"protocol": {"id": "telegram"}, "bridgebot": bot,
            "channel": {"id": id}, "com.beeper.room_type.v2": ""})
        };
        let edited = |key: &str, value: serde_json::Value| {
            let mut c = portal("channel:1234");
            c[key] = value;
            c
        };
        let channel = || portal("channel:1234");
        let parent = json!({"id": "channel:99", "displayname": "Tide Tables"});
        // (room, bridge event, power levels, is a channel, server)
        let cases = [
            ("broadcast", channel(), broadcast(), true, None),
            (
                "in-a-community",
                edited("network", parent.clone()),
                broadcast(),
                true,
                Some("Tide Tables"),
            ),
            (
                "own-channel",
                channel(),
                levels(42, json!({bot: 100, ghost: 75, me.as_str(): 95})),
                true,
                None,
            ),
            // A supergroup, and one where only admins may send: as the
            // bridge has it now, and as it had it up to v26.10.
            (
                "supergroup",
                channel(),
                levels(0, json!({bot: 100, me.as_str(): 0})),
                false,
                None,
            ),
            (
                "supergroup-in-a-community",
                edited("network", parent),
                levels(0, json!({bot: 100})),
                false,
                Some("Tide Tables"),
            ),
            (
                "admins-only",
                channel(),
                levels(40, json!({bot: 100, ghost: 41})),
                false,
                None,
            ),
            (
                "admins-only-before",
                channel(),
                levels(42, json!({bot: 100, me.as_str(): 95})),
                false,
                None,
            ),
            // A supergroup's linked channel posts there as a ghost too.
            (
                "linked",
                channel(),
                levels(40, json!({bot: 100, "@telegram_channel-77:loom.test": 42})),
                false,
                None,
            ),
            (
                "basic-group",
                portal("chat:1234"),
                levels(0, json!({bot: 100})),
                false,
                None,
            ),
            (
                "basic-group-admins-only",
                portal("chat:1234"),
                levels(40, json!({bot: 100})),
                false,
                None,
            ),
            (
                "topic",
                portal("channel:1234:5"),
                levels(0, json!({bot: 100})),
                false,
                None,
            ),
            (
                "closed-topic",
                portal("channel:1234:5"),
                levels(54, json!({bot: 100, ghost: 54})),
                false,
                None,
            ),
            // Even with a broadcast channel's levels.
            (
                "topic-same-levels",
                portal("channel:1234:5"),
                broadcast(),
                false,
                None,
            ),
            (
                "dm",
                json!({"protocol": {"id": "telegram"}, "bridgebot": bot,
                    "channel": {"id": "user:1234"}, "com.beeper.room_type": "dm",
                    "com.beeper.room_type.v2": "dm"}),
                levels(0, json!({bot: 100})),
                false,
                None,
            ),
            (
                "dm-same-levels",
                edited("com.beeper.room_type", json!("dm")),
                broadcast(),
                false,
                None,
            ),
            (
                "unknown-type",
                edited("com.beeper.room_type.v2", json!("something_new")),
                broadcast(),
                false,
                None,
            ),
            ("no-levels", channel(), None, false, None),
            ("empty-levels", channel(), Some(json!({})), false, None),
            (
                "other-levels",
                channel(),
                levels(50, json!({bot: 100, ghost: 75})),
                false,
                None,
            ),
            (
                "ghost-level-differs",
                channel(),
                levels(42, json!({bot: 100, ghost: 42})),
                false,
                None,
            ),
            (
                "another-channels-ghost",
                channel(),
                levels(
                    42,
                    json!({bot: 100, "@telegram_channel-91234:loom.test": 75}),
                ),
                false,
                None,
            ),
            (
                "not-the-bridges-ghost",
                channel(),
                levels(
                    42,
                    json!({bot: 100, "@telegram_channel-1234:else.test": 75}),
                ),
                false,
                None,
            ),
            (
                "not-telegram",
                edited("protocol", json!({"id": "whatsapp"})),
                broadcast(),
                false,
                None,
            ),
        ];
        let state = |kind: &str, key: &str, content: &serde_json::Value| {
            json!({"type": kind, "state_key": key, "sender": bot, "event_id": format!("${kind}{key}"),
                "origin_server_ts": 1, "content": content})
        };
        let own = json!({"type": "m.room.member", "state_key": me, "sender": me, "event_id": "$own",
            "origin_server_ts": 1, "content": {"membership": "join"}});
        let mut rooms = serde_json::Map::new();
        for (id, bridge, levels, _, _) in &cases {
            let mut events = vec![own.clone(), state("m.bridge", "telegram", bridge)];
            events.extend(levels.iter().map(|l| state("m.room.power_levels", "", l)));
            rooms.insert(
                format!("!{id}:loom.test"),
                json!({"state": {"events": events}}),
            );
        }
        // Plain Matrix with the same levels.
        rooms.insert(
            "!matrix:loom.test".into(),
            json!({"state": {"events": [own, state("m.room.power_levels", "", &broadcast().unwrap())]}}),
        );
        server
            .mock_sync()
            .respond_with_code_and_json(200, json!({"next_batch": "s1", "rooms": {"join": rooms}}))
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        for (id, channel, named) in cases
            .iter()
            .map(|(id, _, _, channel, named)| (*id, *channel, *named))
            .chain([("matrix", false, None)])
        {
            let room = client
                .get_room(&RoomId::parse(format!("!{id}:loom.test")).unwrap())
                .unwrap();
            let row = super::summarize(&room, &serde_json::Value::Null).await;
            assert_eq!(
                (row.is_channel, row.server.as_deref()),
                (channel, named),
                "{id}"
            );
        }
    }

    /// Adding a room to a space changes the space, not the room, and the
    /// room list only redoes rooms a sync touched. The room still learns its
    /// space, and moves to Channels or back, at once and not at the next full
    /// pass minutes later (#248, #42).
    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn a_room_added_to_a_space_names_it_at_once() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use serde_json::json;
        use std::time::Duration;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_string();
        let own = json!({"type": "m.room.member", "state_key": me, "sender": me, "event_id": "$own",
            "origin_server_ts": 1, "content": {"membership": "join"}});
        let first = server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch": "s1", "rooms": {"join": {
                    "!garden:loom.test": {"state": {"events": [
                        own,
                        {"type": "m.room.create", "state_key": "", "sender": me, "event_id": "$create",
                            "origin_server_ts": 1, "content": {"type": "m.space", "room_version": "11"}},
                        {"type": "m.room.name", "state_key": "", "sender": me, "event_id": "$name",
                            "origin_server_ts": 1, "content": {"name": "Garden Club"}},
                    ]}, "summary": {"m.joined_member_count": 5}},
                    "!seeds:loom.test": {"state": {"events": [own]},
                        "summary": {"m.joined_member_count": 3}},
                }}}),
            )
            .mount_as_scoped()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        drop(first);
        let loom = super::LoomClient::new(client.clone(), std::env::temp_dir());
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_rooms(move |rooms| {
            let _ = tx.send(
                rooms
                    .into_iter()
                    .find(|r| r.id == "!seeds:loom.test")
                    .map(|r| (r.is_channel, r.server)),
            );
        })
        .await
        .unwrap();
        let wait = Duration::from_secs(5);
        assert_eq!(
            tokio::time::timeout(wait, rx.recv()).await.unwrap(),
            Some(Some((false, None)))
        );
        let second = server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch": "s2", "rooms": {"join": {"!garden:loom.test": {"timeline": {"events": [
                    {"type": "m.space.child", "state_key": "!seeds:loom.test", "sender": me,
                        "event_id": "$child", "origin_server_ts": 2, "content": {"via": ["loom.test"]}},
                ]}}}}}),
            )
            .mount_as_scoped()
            .await;
        let response = client.sync_once(Default::default()).await.unwrap();
        drop(second);
        // What the sync loop reports: the rooms in the response.
        let _ = loom.changes.send(super::Stale {
            all: false,
            rooms: response.rooms.joined.keys().cloned().collect(),
            ..Default::default()
        });
        while tokio::time::timeout(wait, rx.recv()).await.unwrap()
            != Some(Some((true, Some("Garden Club".into()))))
        {}
        // Dropped from the space again: only the space changed, and the room
        // loses the name without waiting for a full pass.
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch": "s3", "rooms": {"join": {"!garden:loom.test": {"timeline": {"events": [
                    {"type": "m.space.child", "state_key": "!seeds:loom.test", "sender": me,
                        "event_id": "$dropped", "origin_server_ts": 3, "content": {}},
                ]}}}}}),
            )
            .mount()
            .await;
        let response = client.sync_once(Default::default()).await.unwrap();
        let _ = loom.changes.send(super::Stale {
            all: false,
            rooms: response.rooms.joined.keys().cloned().collect(),
            ..Default::default()
        });
        while tokio::time::timeout(wait, rx.recv()).await.unwrap() != Some(Some((false, None))) {}
        loom.stop().await;
    }

    /// A space's room moves by itself only when it is plainly the space's: more
    /// than two people are in it, or its join rule lets in people beyond those
    /// invited. A private room of two stays in Chats though `m.direct` does
    /// not list it, and so does one whose size is not known (#42).
    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn a_spaces_private_room_of_two_stays_a_chat() {
        use matrix_sdk::{ruma::RoomId, test_utils::mocks::MatrixMockServer};
        use serde_json::json;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_string();
        let event = |kind: &str, key: &str, content: serde_json::Value| {
            json!({"type": kind, "state_key": key, "sender": me, "event_id": format!("${kind}{key}"),
                "origin_server_ts": 1, "content": content})
        };
        // (room, joined, invited, join rule, is a channel)
        let cases = [
            ("private-two", Some(2), 0, Some("invite"), false),
            ("knock-two", Some(2), 0, Some("knock"), false),
            ("no-rule-two", Some(2), 0, None, false),
            ("odd-rule-two", Some(2), 0, Some("test.loom.odd"), false),
            ("asked-one", Some(1), 1, Some("invite"), false),
            ("alone", Some(1), 0, Some("invite"), false),
            ("public-two", Some(2), 0, Some("public"), true),
            ("restricted-two", Some(2), 0, Some("restricted"), true),
            (
                "knock-restricted-two",
                Some(2),
                0,
                Some("knock_restricted"),
                true,
            ),
            ("private-three", Some(3), 0, Some("invite"), true),
            ("asked-two", Some(2), 1, Some("invite"), true),
            ("no-count", None, 0, Some("invite"), false),
            ("no-count-public", None, 0, Some("public"), false),
        ];
        let mut rooms = serde_json::Map::new();
        let mut garden = vec![
            event("m.room.member", &me, json!({"membership": "join"})),
            event(
                "m.room.create",
                "",
                json!({"type": "m.space", "room_version": "11"}),
            ),
            event("m.room.name", "", json!({"name": "Garden Club"})),
        ];
        for (id, joined, invited, rule, _) in cases {
            let id = format!("!{id}:loom.test");
            garden.push(event("m.space.child", &id, json!({"via": ["loom.test"]})));
            // Without a count, not even this account is known to be in it.
            let own = event("m.room.member", &me, json!({"membership": "join"}));
            let mut events: Vec<_> = joined.map(|_| own).into_iter().collect();
            if let Some(rule) = rule {
                events.push(event("m.room.join_rules", "", json!({"join_rule": rule})));
            }
            let mut room = json!({"state": {"events": events}});
            if let Some(joined) = joined {
                room["summary"] =
                    json!({"m.joined_member_count": joined, "m.invited_member_count": invited});
            }
            rooms.insert(id, room);
        }
        rooms.insert(
            "!garden:loom.test".into(),
            json!({"state": {"events": garden}, "summary": {"m.joined_member_count": 5}}),
        );
        server
            .mock_sync()
            .respond_with_code_and_json(200, json!({"next_batch": "s1", "rooms": {"join": rooms}}))
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        for (id, .., channel) in cases {
            let room = client
                .get_room(&RoomId::parse(format!("!{id}:loom.test")).unwrap())
                .unwrap();
            let row = super::summarize(&room, &serde_json::Value::Null).await;
            // It is listed under the space once it is moved by hand.
            assert_eq!(
                (row.is_channel, row.server.as_deref()),
                (channel, Some("Garden Club")),
                "{id}"
            );
        }
    }

    /// The people in a space's private room are counted without the service
    /// members it declares, such as a helper bot (#42). One declared whose
    /// membership is not known here may be in the room, so it is taken to be.
    /// A bot nobody declared counts as anyone does.
    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn a_declared_bot_makes_a_private_room_of_two_no_channel() {
        use matrix_sdk::{ruma::RoomId, test_utils::mocks::MatrixMockServer};
        use serde_json::json;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_string();
        let event = |kind: &str, key: &str, content: serde_json::Value| {
            json!({"type": kind, "state_key": key, "sender": me, "event_id": format!("${kind}{key}"),
                "origin_server_ts": 1, "content": content})
        };
        const ROBIN: &str = "@robin:loom.test";
        const WREN: &str = "@wren:loom.test";
        const HELPER: &str = "@helper:loom.test";
        const RELAY: &str = "@relay:loom.test";
        // (room, known members, joined, declared, join rule, is a channel)
        type Case<'a> = (&'a str, &'a [&'a str], u64, &'a [&'a str], &'a str, bool);
        let cases: [Case; 9] = [
            (
                "two-and-bot",
                &[ROBIN, HELPER],
                3,
                &[HELPER],
                "invite",
                false,
            ),
            (
                "two-and-bots",
                &[ROBIN, HELPER, RELAY],
                4,
                &[HELPER, RELAY],
                "invite",
                false,
            ),
            (
                "three-and-bot",
                &[ROBIN, WREN, HELPER],
                4,
                &[HELPER],
                "invite",
                true,
            ),
            ("undeclared-bot", &[ROBIN, HELPER], 3, &[], "invite", true),
            // Members are loaded as they are needed.
            ("bot-not-loaded", &[ROBIN], 3, &[HELPER], "invite", false),
            (
                "one-bot-not-loaded",
                &[ROBIN, HELPER],
                4,
                &[HELPER, RELAY],
                "invite",
                false,
            ),
            // More declared than are in the room.
            (
                "more-declared",
                &[ROBIN],
                2,
                &[ROBIN, HELPER, RELAY],
                "invite",
                false,
            ),
            (
                "public-and-bot",
                &[ROBIN, HELPER],
                3,
                &[HELPER],
                "public",
                true,
            ),
            (
                "restricted-more-declared",
                &[HELPER],
                2,
                &[HELPER, RELAY, WREN],
                "restricted",
                true,
            ),
        ];
        let mut rooms = serde_json::Map::new();
        let mut garden = vec![
            event("m.room.member", &me, json!({"membership": "join"})),
            event(
                "m.room.create",
                "",
                json!({"type": "m.space", "room_version": "11"}),
            ),
            event("m.room.name", "", json!({"name": "Garden Club"})),
        ];
        for (id, members, joined, declared, rule, _) in cases {
            let id = format!("!{id}:loom.test");
            garden.push(event("m.space.child", &id, json!({"via": ["loom.test"]})));
            let mut events = vec![
                event("m.room.member", &me, json!({"membership": "join"})),
                event("m.room.join_rules", "", json!({"join_rule": rule})),
            ];
            events.extend(
                members
                    .iter()
                    .map(|m| event("m.room.member", m, json!({"membership": "join"}))),
            );
            if !declared.is_empty() {
                events.push(event(
                    "io.element.functional_members",
                    "",
                    json!({"service_members": declared}),
                ));
            }
            rooms.insert(
                id,
                json!({"state": {"events": events}, "summary": {"m.joined_member_count": joined}}),
            );
        }
        rooms.insert(
            "!garden:loom.test".into(),
            json!({"state": {"events": garden}, "summary": {"m.joined_member_count": 5}}),
        );
        server
            .mock_sync()
            .respond_with_code_and_json(200, json!({"next_batch": "s1", "rooms": {"join": rooms}}))
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        for (id, .., channel) in cases {
            let room = client
                .get_room(&RoomId::parse(format!("!{id}:loom.test")).unwrap())
                .unwrap();
            let row = super::summarize(&room, &serde_json::Value::Null).await;
            assert_eq!(
                row.is_channel,
                channel,
                "{id}: {:?}",
                room.active_service_members_count()
            );
        }
    }

    /// Nor is a space whose only other member is a bot: a bridge makes one
    /// for each login. A bot is one the space declares as a service member,
    /// or one whose ID is a bridge's. Its own word is not enough, nor is one
    /// that has left.
    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn a_space_shared_with_a_bot_alone_is_your_own() {
        use matrix_sdk::{ruma::RoomId, test_utils::mocks::MatrixMockServer};
        use serde_json::json;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_string();
        let event = |kind: &str, key: &str, content: serde_json::Value| {
            json!({"type": kind, "state_key": key, "sender": me, "event_id": format!("${kind}{key}"),
                "origin_server_ts": 1, "content": content})
        };
        let joined = json!({"membership": "join"});
        let left = json!({"membership": "leave"});
        let says = json!({"membership": "join", "com.beeper.bridge.is_bridge_bot": true});
        const ROBIN: &str = "@robin:loom.test";
        const HELPER: &str = "@helper:loom.test";
        const WEATHER: &str = "@weatherbot:loom.test";
        const BRIDGED: &str = "@helper:beeper.local";
        const OLD: &str = "@old-helper:loom.test";
        const SIGNAL: &str = "@signalbot:loom.test";
        // (space, the others known, joined, declared, others are in it)
        let cases = [
            ("declared", vec![(HELPER, &joined)], 2, vec![HELPER], false),
            // It may have left, and the other be anyone.
            ("not-loaded", vec![], 2, vec![HELPER], true),
            // Anyone can say that of themselves.
            ("says-so", vec![(ROBIN, &says)], 2, vec![], true),
            ("on-its-server", vec![(BRIDGED, &joined)], 2, vec![], false),
            (
                "robin-and-a-bot-that-left",
                vec![(ROBIN, &joined), (OLD, &left)],
                2,
                vec![OLD],
                true,
            ),
            (
                "bots",
                vec![(HELPER, &joined), (SIGNAL, &joined)],
                3,
                vec![HELPER],
                false,
            ),
            ("named-so", vec![(SIGNAL, &joined)], 2, vec![], false),
            // It is not known to be a bridge's, so it counts as anyone does.
            ("some-bot", vec![(WEATHER, &joined)], 2, vec![], true),
            ("robin", vec![(ROBIN, &joined)], 2, vec![], true),
            ("unknown", vec![], 2, vec![], true),
            (
                "robin-and-bots",
                vec![(ROBIN, &joined), (HELPER, &joined), (SIGNAL, &joined)],
                4,
                vec![HELPER],
                true,
            ),
        ];
        let mut rooms = serde_json::Map::new();
        for (space, others, count, declared, _) in &cases {
            let child = format!("!in-{space}:loom.test");
            let mut events = vec![
                event("m.room.member", &me, joined.clone()),
                event(
                    "m.room.create",
                    "",
                    json!({"type": "m.space", "room_version": "11"}),
                ),
                event("m.room.name", "", json!({"name": "Garden Club"})),
                event("m.space.child", &child, json!({"via": ["loom.test"]})),
                event(
                    "io.element.functional_members",
                    "",
                    json!({"service_members": declared}),
                ),
            ];
            events.extend(
                others
                    .iter()
                    .map(|(user, content)| event("m.room.member", user, (*content).clone())),
            );
            rooms.insert(
                format!("!{space}:loom.test"),
                json!({"state": {"events": events}, "summary": {"m.joined_member_count": count}}),
            );
            rooms.insert(
                child,
                json!({"state": {"events": [event("m.room.member", &me, joined.clone())]},
                    "summary": {"m.joined_member_count": 4}}),
            );
        }
        server
            .mock_sync()
            .respond_with_code_and_json(200, json!({"next_batch": "s1", "rooms": {"join": rooms}}))
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        for (space, .., shared) in &cases {
            let id = RoomId::parse(format!("!in-{space}:loom.test")).unwrap();
            let row =
                super::summarize(&client.get_room(&id).unwrap(), &serde_json::Value::Null).await;
            assert_eq!(row.is_channel, *shared, "{space}");
            assert_eq!(row.server.as_deref(), Some("Garden Club"), "{space}");
        }
    }

    /// A state event of a server that sends no member counts, as Synapse does.
    #[cfg(not(target_family = "wasm"))]
    fn uncounted(kind: &str, key: &str, content: serde_json::Value) -> serde_json::Value {
        serde_json::json!({"type": kind, "state_key": key, "sender": "@example:localhost",
            "event_id": format!("${kind}{key}"), "origin_server_ts": 1, "content": content})
    }

    /// Synapse counts a room's members only for a sync that leaves members
    /// out. Loom's does not, so it has every member event: all that rests on
    /// how many are in a room goes by those.
    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn a_server_that_sends_no_counts_has_its_rooms_counted() {
        use matrix_sdk::{ruma::RoomId, test_utils::mocks::MatrixMockServer};
        use serde_json::{Value, json};
        const ROBIN: &str = "@robin:loom.test";
        const NOOR: &str = "@noor:loom.test";
        const BOT: &str = "@helperbot:loom.test";
        let server = MatrixMockServer::new().await;
        server.mock_room_state_encryption().plain().mount().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_string();
        let person = |user: &str, membership: &str| {
            uncounted("m.room.member", user, json!({"membership": membership}))
        };
        let mine = person(&me, "join");
        let robin = person(ROBIN, "join");
        let noor = person(NOOR, "join");
        let public = uncounted("m.room.join_rules", "", json!({"join_rule": "public"}));
        let bot = uncounted(
            "m.room.member",
            BOT,
            json!({"membership": "join", "com.beeper.bridge.is_bridge_bot": true}),
        );
        // The SDK reads neither: a name that is no text, and no membership.
        let odd = uncounted(
            "m.room.member",
            NOOR,
            json!({"membership": "join", "displayname": 7}),
        );
        let empty = uncounted("m.room.member", NOOR, json!({}));
        let sam = person("@sam:loom.test", "join");
        let levels = uncounted("m.room.power_levels", "", json!({"users": {&me: 100}}));
        let create = uncounted("m.room.create", "", json!({"room_version": "11"}));
        let banned = person("@sam:loom.test", "ban");
        let (gone, asked) = (person(NOOR, "leave"), person(NOOR, "invite"));
        let named = uncounted("m.room.name", "", json!({"name": "Shopping list"}));
        // (room, its other events, joined, in Channels, direct, who it is with)
        let cases = [
            ("trio", vec![&robin, &noor], Some(3), true, false, None),
            ("pair", vec![&robin], Some(2), false, false, Some(ROBIN)),
            (
                "open",
                vec![&robin, &public],
                Some(2),
                true,
                false,
                Some(ROBIN),
            ),
            (
                "left",
                vec![&robin, &gone, &banned],
                Some(2),
                false,
                false,
                Some(ROBIN),
            ),
            ("asked", vec![&robin, &asked], Some(2), true, false, None),
            ("dm", vec![&robin], Some(2), false, true, Some(ROBIN)),
            ("dm-odd", vec![&robin, &odd], Some(3), false, false, None),
            ("dm-empty", vec![&robin, &empty], None, false, true, None),
            (
                "dm-grown",
                vec![&robin, &noor, &sam],
                Some(4),
                false,
                false,
                None,
            ),
            // Too much is missing to count, and still it is no chat of two.
            (
                "dm-many",
                vec![&robin, &sam, &empty],
                None,
                false,
                false,
                None,
            ),
            ("alone", vec![], Some(1), false, false, None),
            // What someone called it stays.
            ("list", vec![&named], Some(1), false, false, None),
            ("bot", vec![&bot], Some(2), false, false, Some(BOT)),
        ];
        let id = |room: &str| format!("!{room}:loom.test");
        let mut join = serde_json::Map::new();
        for (room, others, ..) in &cases {
            let events: Vec<_> = [&mine, &levels, &create]
                .into_iter()
                .chain(others.iter().copied())
                .collect();
            join.insert(id(room), json!({"state": {"events": events}}));
        }
        let mut space = vec![
            mine.clone(),
            robin.clone(),
            uncounted(
                "m.room.create",
                "",
                json!({"type": "m.space", "room_version": "11"}),
            ),
            uncounted("m.room.name", "", json!({"name": "Garden Club"})),
        ];
        space.extend(cases.iter().map(|(room, ..)| {
            uncounted("m.space.child", &id(room), json!({"via": ["loom.test"]}))
        }));
        join.insert(id("space"), json!({"state": {"events": space}}));
        let direct: Vec<_> = cases
            .iter()
            .map(|c| id(c.0))
            .filter(|r| r.contains("dm"))
            .collect();
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch": "s1", "rooms": {"join": join}, "account_data": {"events": [
                    {"type": "m.direct", "content": {ROBIN: direct}}]}}),
            )
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        let loom = super::LoomClient::new(client.clone(), std::env::temp_dir());
        for (room, _, joined, channel, is_direct, with) in cases {
            let row = client.get_room(&RoomId::parse(id(room)).unwrap()).unwrap();
            assert_eq!(row.joined_members_count(), 0, "the server sent a count");
            let row = super::summarize(&row, &Value::Null).await;
            assert_eq!(row.member_count, joined, "{room}");
            assert_eq!(row.is_channel, channel, "{room}");
            assert_eq!(row.is_direct, is_direct, "{room}");
            assert_eq!(row.lone_member.as_deref(), with, "{room}");
            let badge = with.filter(|_| room == "dm");
            assert_eq!(row.direct_member.as_deref(), badge, "{room}");
            assert_eq!(row.is_bridge_bot, room == "bot", "{room}");
            assert_eq!(row.name == super::NOTES_TO_SELF, room == "alone", "{room}");
            let everyone = loom.can_mention_room(&id(room)).await.unwrap();
            assert_eq!(everyone, room == "trio", "{room}");
        }
    }

    /// A room is counted once a sync has brought the whole of it, and not
    /// from what an invitation told: until then it is no small room, no
    /// chat of two and no channel. A gap in its messages leaves out no
    /// member event, and a restart finds the count again.
    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn a_room_is_not_counted_before_a_sync_has_brought_it() {
        use matrix_sdk::{ruma::room_id, test_utils::mocks::MatrixMockServer};
        use serde_json::{Value, json};
        const ROBIN: &str = "@robin:loom.test";
        let server = MatrixMockServer::new().await;
        let dir = std::env::temp_dir().join(format!("loom-counts-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let open = || {
            server
                .client_builder()
                .on_builder(|b| b.sqlite_store(&dir, None))
                .build()
        };
        let client = open().await;
        let me = client.user_id().unwrap().to_string();
        let person = |user: &str, membership: &str| {
            uncounted("m.room.member", user, json!({"membership": membership}))
        };
        let public = uncounted("m.room.join_rules", "", json!({"join_rule": "public"}));
        let room = room_id!("!club:loom.test");
        let space = json!({"state": {"events": [
            person(&me, "join"), person(ROBIN, "join"),
            uncounted("m.room.create", "", json!({"type": "m.space", "room_version": "11"})),
            uncounted("m.room.name", "", json!({"name": "Garden Club"})),
            uncounted("m.space.child", room.as_str(), json!({"via": ["loom.test"]})),
        ]}});
        let sync = async |client: &matrix_sdk::Client, batch: &str, rooms: Value| {
            let sync = server
                .mock_sync()
                .respond_with_code_and_json(200, json!({"next_batch": batch, "rooms": rooms}))
                .mount_as_scoped()
                .await;
            client.sync_once(Default::default()).await.unwrap();
            drop(sync);
        };
        let row = async |client: &matrix_sdk::Client| {
            let row = super::summarize(&client.get_room(room).unwrap(), &Value::Null).await;
            (row.member_count, row.is_channel, row.lone_member)
        };

        sync(
            &client,
            "s1",
            json!({"join": {"!space:loom.test": space}, "invite": {room.as_str(): {
                "invite_state": {"events": [person(&me, "invite"), person(ROBIN, "join"), public]}}}}),
        )
        .await;
        assert_eq!(row(&client).await, (None, false, None), "invited");
        server.mock_room_join(room).ok().mount().await;
        client.join_room_by_id(room).await.unwrap();
        assert_eq!(row(&client).await, (None, false, None), "not synced yet");

        let everyone = [&me, ROBIN, "@noor:loom.test", "@sam:loom.test"].map(|u| person(u, "join"));
        let mut state = everyone.to_vec();
        state.push(public.clone());
        sync(
            &client,
            "s2",
            json!({"join": {room.as_str(): {"state": {"events": state}}}}),
        )
        .await;
        assert_eq!(row(&client).await, (Some(4), true, None));

        // One left behind a gap, and one after it.
        sync(
            &client,
            "s3",
            json!({"join": {room.as_str(): {
                "state": {"events": [person("@noor:loom.test", "leave"),
                    uncounted("m.room.join_rules", "", json!({"join_rule": "invite"}))]},
                "timeline": {"limited": true, "prev_batch": "gap", "events": [
                    person("@sam:loom.test", "leave")]}}}}),
        )
        .await;
        let two = (Some(2), false, Some(ROBIN.to_owned()));
        assert_eq!(row(&client).await, two);
        drop(client);
        assert_eq!(row(&open().await).await, two, "after a restart");

        // Out, and let in again: what the store has is of the stay before.
        let client = open().await;
        sync(
            &client,
            "s4",
            json!({"leave": {room.as_str(): {"timeline": {"events": [person(&me, "leave")]}}}}),
        )
        .await;
        client.join_room_by_id(room).await.unwrap();
        assert_eq!(row(&client).await, (None, false, None), "let in again");
        drop(client);
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// A space that only this account is in is a folder of its own (#42): it
    /// names its rooms and moves none. Someone joining it changes the space
    /// alone, and its rooms still move at once, and back when they leave.
    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn a_space_of_your_own_names_its_rooms_and_moves_none() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use serde_json::json;
        use std::time::Duration;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_string();
        let event = |kind: &str, key: &str, content: serde_json::Value| {
            json!({"type": kind, "state_key": key, "sender": me, "event_id": format!("${kind}{key}"),
                "origin_server_ts": 1, "content": content})
        };
        let space = |name: &str, people: Option<u64>, children: &[&str]| {
            let mut events = vec![
                event("m.room.member", &me, json!({"membership": "join"})),
                event(
                    "m.room.create",
                    "",
                    json!({"type": "m.space", "room_version": "11"}),
                ),
                event("m.room.name", "", json!({"name": name})),
            ];
            events.extend(children.iter().map(|c| {
                event(
                    "m.space.child",
                    &format!("!{c}:loom.test"),
                    json!({"via": ["loom.test"]}),
                )
            }));
            let mut room = json!({"state": {"events": events}});
            match people {
                Some(people) => room["summary"] = json!({"m.joined_member_count": people}),
                // Not even this account is known to be in it.
                None => drop(room["state"]["events"].as_array_mut().unwrap().remove(0)),
            }
            room
        };
        let group = json!({"state": {"events": [
            event("m.room.member", &me, json!({"membership": "join"}))]},
            "summary": {"m.joined_member_count": 4}});
        let first = server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch": "s1", "rooms": {"join": {
                    "!mine:loom.test": space("My Folder", Some(1), &["climbers", "both", "club"]),
                    "!unsure:loom.test": space("Unsure", None, &["potters"]),
                    "!shared:loom.test": space("Shared", Some(5), &["both"]),
                    "!club:loom.test": space("Club", Some(5), &["rowers"]),
                    "!climbers:loom.test": group,
                    "!potters:loom.test": group,
                    "!both:loom.test": group,
                    "!rowers:loom.test": group,
                }}}),
            )
            .mount_as_scoped()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        drop(first);
        let loom = super::LoomClient::new(client.clone(), std::env::temp_dir());
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_rooms(move |rooms| {
            let _ = tx.send(
                rooms
                    .into_iter()
                    .filter(|r| !r.is_space)
                    .map(|r| (r.id, (r.is_channel, r.server)))
                    .collect::<std::collections::BTreeMap<_, _>>(),
            );
        })
        .await
        .unwrap();
        let wait = Duration::from_secs(5);
        let rows = tokio::time::timeout(wait, rx.recv())
            .await
            .unwrap()
            .unwrap();
        let row = |id: &str| {
            let (channel, server) = &rows[&format!("!{id}:loom.test")];
            (*channel, server.as_deref())
        };
        assert_eq!(row("climbers"), (false, Some("My Folder")));
        // Who is in the space is not known yet.
        assert_eq!(row("potters"), (false, Some("Unsure")));
        // A space other people are in lists these two as well. The folder
        // around it changes only the name, as before.
        assert_eq!(row("both"), (true, Some("My Folder")));
        assert_eq!(row("rowers"), (true, Some("My Folder")));

        for (batch, people, moved) in [("s2", 2, true), ("s3", 1, false)] {
            let next = server
                .mock_sync()
                .respond_with_code_and_json(
                    200,
                    json!({"next_batch": batch, "rooms": {"join": {"!mine:loom.test": {
                        "summary": {"m.joined_member_count": people},
                        "timeline": {"events": [{"type": "m.room.member",
                            "state_key": "@robin:loom.test", "sender": "@robin:loom.test",
                            "event_id": format!("$robin-{batch}"), "origin_server_ts": 2,
                            "content": {"membership": if moved { "join" } else { "leave" }}}]}}}}}),
                )
                .mount_as_scoped()
                .await;
            let response = client.sync_once(Default::default()).await.unwrap();
            drop(next);
            let _ = loom.changes.send(super::Stale {
                all: false,
                rooms: response.rooms.joined.keys().cloned().collect(),
                ..Default::default()
            });
            while tokio::time::timeout(wait, rx.recv())
                .await
                .unwrap_or_else(|_| panic!("never moved: {moved}"))
                .unwrap()["!climbers:loom.test"]
                != (moved, Some("My Folder".into()))
            {}
        }
        loom.stop().await;
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn only_confirmed_management_rooms_are_bridge_bots() {
        use matrix_sdk::{ruma::RoomId, test_utils::mocks::MatrixMockServer};
        use serde_json::json;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap();
        let member = |user: &str, bot: bool| {
            json!({
                "type": "m.room.member", "state_key": user, "sender": user, "origin_server_ts": 1,
                "event_id": format!("$member{user}"), "content": {"membership": "join", "com.beeper.bridge.is_bridge_bot": bot}
            })
        };
        let bot = member("@bot:loom.test", true);
        let own = member(me.as_str(), false);
        let portal = |kind: &str| {
            json!({"type": "m.bridge", "state_key": "discord", "sender": "@bot:loom.test",
            "event_id": "$portal", "origin_server_ts": 2, "content": {"protocol": {"id": "discord"},
                "network": {"id": "guild"}, "com.beeper.room_type": kind}})
        };
        let joined = |count: u64, events: Vec<serde_json::Value>| {
            json!({
                "summary": {"m.joined_member_count": count}, "state": {"events": events}
            })
        };
        server.mock_sync().respond_with_code_and_json(200, json!({"next_batch": "s1", "rooms": {
            "invite": {"!invite:loom.test": {"invite_state": {"events": [bot, {"type": "m.room.member",
                "sender": "@bot:loom.test", "state_key": me, "content": {"membership": "invite"}}]}}},
            "join": {
                "!management:loom.test": joined(2, vec![own.clone(), bot.clone()]),
                "!partial:loom.test": joined(3, vec![own.clone(), bot.clone()]),
                "!noself:loom.test": joined(2, vec![bot.clone()]),
                "!channel:loom.test": joined(2, vec![own.clone(), bot.clone(), portal("channel")]),
                "!dm:loom.test": joined(2, vec![own, bot, portal("dm")])
            }
        }})).mount().await;
        client.sync_once(Default::default()).await.unwrap();
        for (name, channel, management) in [
            ("management", false, true),
            ("channel", true, false),
            ("dm", false, false),
            ("invite", false, false),
            ("partial", false, false),
            ("noself", false, false),
        ] {
            let id = RoomId::parse(format!("!{name}:loom.test")).unwrap();
            let row =
                super::summarize(&client.get_room(&id).unwrap(), &serde_json::Value::Null).await;
            assert_eq!(
                (row.is_channel, row.is_bridge_bot),
                (channel, management),
                "{name}"
            );
        }
    }

    /// An invite is the inviter's word (#242): the row names who sent it by
    /// full Matrix ID and carries none of the avatar, bridge or people the
    /// invite claims. Accepting joins; declining leaves and forgets.
    #[tokio::test]
    async fn an_invite_names_its_inviter_and_carries_nothing_remote() {
        use matrix_sdk::{ruma::RoomId, test_utils::mocks::MatrixMockServer};
        use serde_json::json;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_owned();
        let state = |kind: &str, key: &str, content: serde_json::Value| json!({"type": kind, "state_key": key, "sender": "@mira:else.test", "content": content});
        let invite = |name: &str| {
            json!({"invite_state": {"events": [
                state("m.room.name", "", json!({"name": name})),
                state("m.room.avatar", "", json!({"url": "mxc://else.test/room"})),
                state("m.bridge", "x", json!({"protocol": {"id": "whatsapp", "displayname": "WhatsApp",
                    "avatar_url": "mxc://else.test/bridge"}, "com.beeper.room_type": "dm"})),
                state("m.room.member", "@mira:else.test", json!({"membership": "join",
                    "displayname": "Your bank", "avatar_url": "mxc://else.test/face",
                    "com.beeper.bridge.is_bridge_bot": true})),
                state("m.room.member", me.as_str(), json!({"membership": "invite"})),
            ]}})
        };
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch": "s1", "rooms": {"invite": {
                    "!yes:else.test": invite("Tea club"), "!no:else.test": invite("Free prizes")}}}),
            )
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        let yes = RoomId::parse("!yes:else.test").unwrap();
        let no = RoomId::parse("!no:else.test").unwrap();
        let row = super::summarize(&client.get_room(&yes).unwrap(), &serde_json::Value::Null).await;
        assert!(row.invite);
        assert_eq!(row.name, "Tea club");
        assert_eq!(row.inviter.as_deref(), Some("@mira:else.test"));
        assert_eq!(
            (
                &row.avatar,
                &row.bridge_icon,
                &row.bridge_name,
                row.faces.len()
            ),
            (&None, &None, &None, 0)
        );
        assert_eq!(row.network, "matrix");
        assert_eq!((&row.dm_user, row.dm_identifiers.len()), (&None, 0));
        assert!(!row.is_bridge_bot && !row.is_channel && !row.archived);

        let loom = super::LoomClient::new(client.clone(), std::env::temp_dir());
        server.mock_room_join(&yes).ok().mock_once().mount().await;
        loom.accept_invite(yes.as_str()).await.unwrap();
        assert_eq!(
            client.get_room(&yes).unwrap().state(),
            matrix_sdk::RoomState::Joined
        );
        // Nothing is asked of the room that was not answered: no endpoint
        // for its messages or members is mounted, so a request would fail.
        loom.fill_preview(no.as_str()).await.unwrap();
        assert!(!loom.fill.lock().unwrap().tried(&no));
        // A push for the invite that is still open says nothing.
        assert!(matches!(
            loom.notification(no.as_str(), "$invite").await.unwrap(),
            super::actions::PushResult::Filtered
        ));
        server.mock_room_leave().ok(&*no).mock_once().mount().await;
        server.mock_room_forget().ok().mock_once().mount().await;
        loom.decline_invite(no.as_str()).await.unwrap();
        assert_eq!(
            client.get_room(&no).unwrap().state(),
            matrix_sdk::RoomState::Left
        );
    }

    /// Who sent an invite is read from the event's own sender, so content
    /// that does not parse hides nobody (#242): an ignored person's invite
    /// stays out, and one with no usable sender is listed but not accepted.
    #[tokio::test]
    async fn a_malformed_invite_still_says_who_sent_it_or_cannot_be_accepted() {
        use matrix_sdk::{ruma::RoomId, test_utils::mocks::MatrixMockServer};
        use serde_json::{Value, json};
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_owned();
        let invite = |sender: Value, content: Value| {
            json!({"invite_state": {"events": [
                {"type": "m.room.name", "state_key": "", "sender": "@juno:else.test", "content": {"name": "Tea club"}},
                {"type": "m.room.member", "state_key": me, "sender": sender, "content": content},
            ]}})
        };
        let good = json!({"membership": "invite"});
        let direct = json!({"membership": "invite", "is_direct": "yes"});
        let named = json!({"membership": "invite", "displayname": 5});
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch": "s1", "rooms": {"invite": {
                    "!plain:else.test": invite(json!("@mira:else.test"), good.clone()),
                    "!direct:else.test": invite(json!("@mira:else.test"), direct.clone()),
                    "!named:else.test": invite(json!("@mira:else.test"), named),
                    "!juno:else.test": invite(json!("@juno:else.test"), direct),
                    "!nobody:else.test": invite(json!(7), good.clone()),
                    "!nonsense:else.test": invite(json!("mira"), good),
                }}}),
            )
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        let loom = super::LoomClient::new(client.clone(), std::env::temp_dir());
        super::LoomClient::replace_ignored(
            &loom.ignored,
            &json!({"ignored_users": {"@mira:else.test": {}}}),
        );
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_rooms(move |rooms| {
            let _ = tx.send(rooms);
        })
        .await
        .unwrap();
        let mut rows: Vec<_> = tokio::time::timeout(std::time::Duration::from_secs(20), rx.recv())
            .await
            .unwrap()
            .unwrap()
            .into_iter()
            .map(|r| (r.id, r.inviter))
            .collect();
        rows.sort();
        assert_eq!(
            rows,
            [
                ("!juno:else.test".into(), Some("@juno:else.test".into())),
                ("!nobody:else.test".to_owned(), None),
                ("!nonsense:else.test".into(), None),
            ]
        );
        for id in ["!nobody:else.test", "!nonsense:else.test"] {
            let id = RoomId::parse(id).unwrap();
            server.mock_room_join(&id).ok().expect(0).mount().await;
            loom.accept_invite(id.as_str()).await.unwrap_err();
            assert_eq!(
                client.get_room(&id).unwrap().state(),
                matrix_sdk::RoomState::Invited
            );
        }
    }

    #[test]
    /// Who runs a bridge is this account's own word (#414): a bot on
    /// Beeper's bridge server says so only when it is the bot of a bridge
    /// in this account's bridge state, and that entry says which kind.
    fn a_bridge_says_who_runs_it() {
        use serde_json::json;
        let accounts = json!({"bridges": {
            "gmessages": {"bridgeState": {"bridgeType": "gmessages"}},
            "sh-gmessages": {"bridgeState": {"bridgeType": "gmessages", "isSelfHosted": true}},
            "mine": {"bridgeState": {"bridgeType": "signal", "isSelfHosted": true}},
            // Nothing but its name says it is self-hosted.
            "sh-plain": {},
            "sh-cloud": {"bridgeState": {"isSelfHosted": false}},
            "local-gvoice": {"remoteState": {"ba_ab12": {}}},
            "local-signal": {},
            // A cloud bridge and an on-device one whose bots share a name.
            "whatsapp": {}, "local-whatsapp": {},
        }});
        let host = |bot: &str| super::bridge_host_in(&accounts, bot, None);
        assert_eq!(host("@gmessagesbot:beeper.local"), Some("beeper"));
        assert_eq!(host("@sh-gmessagesbot:beeper.local"), Some("self"));
        assert_eq!(host("@minebot:beeper.local"), Some("self"));
        // A name is not enough for either answer: who runs it is not known.
        assert_eq!(host("@sh-plainbot:beeper.local"), None);
        assert_eq!(host("@sh-cloudbot:beeper.local"), None);
        // An on-device bridge whose bot has the cloud bridge's name: only a
        // bridge that calls itself the on-device one is it. The account may
        // have moved the network to a device and kept the cloud's portals.
        let named = |bot: &str, claimed: &str| super::bridge_host_in(&accounts, bot, Some(claimed));
        assert_eq!(
            named("@gvoicebot:beeper.local", "local-gvoice"),
            Some("local")
        );
        assert_eq!(host("@gvoicebot:beeper.local"), None);
        assert_eq!(named("@gvoicebot:beeper.local", "gvoice"), None);
        assert_eq!(named("@gvoicebot:beeper.local", "local-signal"), None);
        assert_eq!(
            named("@whatsappbot:beeper.local", "local-whatsapp"),
            Some("beeper")
        );
        // Two of this account's bridges could be meant: the weaker answer.
        assert_eq!(host("@whatsappbot:beeper.local"), Some("beeper"));
        // A bridge this account's state does not list is nobody's, however
        // its bot is named: anyone can run a bridge called `sh-signal`.
        for bot in [
            "@sh-signalbot:beeper.local",
            "@sh-discordbot:beeper.local",
            "@local-discordbot:beeper.local",
            "@telegrambot:beeper.local",
            "@ines:beeper.local",
        ] {
            assert_eq!(host(bot), None, "{bot}");
        }
        // An on-device bridge's own server says so only when this account's
        // bridge state names that server's account: anyone's on-device
        // bridge has a server of the same shape.
        assert_eq!(
            host("@gvoicebot:ba_ab12.local-gvoice.localhost"),
            Some("local")
        );
        assert_eq!(host("@gvoicebot:ba_zz.local-gvoice.localhost"), None);
        assert_eq!(host("@gvoicebot:evil.localhost"), None);
        // A bridge on someone's own homeserver doesn't say, nor does a bot
        // on beeper.com, where anyone's account lives: only bridges have
        // IDs on beeper.local.
        for bot in [
            "@gmessagesbot:mx.test",
            "@sh-gmessagesbot:mx.test",
            "@gmessagesbot:beeper.com",
            "@sh-gmessagesbot:beeper.com",
            "gmessagesbot",
        ] {
            assert_eq!(host(bot), None, "{bot}");
        }
        // With no bridge state there is nothing to own.
        assert_eq!(
            super::bridge_host_in(&json!(null), "@sh-gmessagesbot:beeper.local", None),
            None
        );
        assert_eq!(
            super::bot_protocol("@sh-gmessagesbot:beeper.local").as_deref(),
            Some("gmessages")
        );
        assert_eq!(super::bot_protocol("@bot:mx.test"), None);
        assert_eq!(super::bot_protocol("@ines:mx.test"), None);
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    /// A management chat has no portal state: the bot's ID gives the network
    /// and who runs the bridge, so two bridges to one network differ (#43).
    /// A member calls itself a bridge bot, so who runs it is said only for a
    /// bot of one of this account's own bridges.
    async fn a_management_chat_takes_its_network_and_host_from_the_bot() {
        use matrix_sdk::{ruma::RoomId, test_utils::mocks::MatrixMockServer};
        use serde_json::json;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_string();
        let member = |user: &str, bot: bool| {
            json!({
                "type": "m.room.member", "state_key": user, "sender": user, "origin_server_ts": 1,
                "event_id": format!("$member{user}"), "content": {"membership": "join", "com.beeper.bridge.is_bridge_bot": bot}
            })
        };
        let cases = [
            (
                "!cloud:loom.test",
                "@gmessagesbot:beeper.local",
                "gmessages",
                Some("beeper"),
            ),
            (
                "!own:loom.test",
                "@sh-gmessagesbot:beeper.local",
                "gmessages",
                Some("self"),
            ),
            ("!plain:loom.test", "@signalbot:mx.test", "signal", None),
            // Not one of this account's bridges: someone else's bot.
            (
                "!stranger:loom.test",
                "@telegrambot:beeper.local",
                "telegram",
                None,
            ),
            (
                "!strangers:loom.test",
                "@sh-telegrambot:beeper.local",
                "telegram",
                None,
            ),
            // An ordinary Beeper account named like this account's bridge.
            (
                "!account:beeper.com",
                "@gmessagesbot:beeper.com",
                "gmessages",
                None,
            ),
            (
                "!accounts:beeper.com",
                "@sh-gmessagesbot:beeper.com",
                "gmessages",
                None,
            ),
        ];
        let accounts = json!({"bridges": {
            "gmessages": {"bridgeState": {"bridgeType": "gmessages"}},
            "sh-gmessages": {"bridgeState": {"bridgeType": "gmessages", "isSelfHosted": true}},
        }});
        let mut rooms = json!({});
        for (room, bot, _, _) in cases {
            rooms[room] = json!({"summary": {"m.joined_member_count": 2},
                "state": {"events": [member(&me, false), member(bot, true)]}});
        }
        // Someone else calls themselves a bridge bot beside the user's own.
        rooms["!joined:loom.test"] = json!({"summary": {"m.joined_member_count": 3},
            "state": {"events": [member(&me, false), member("@sh-gmessagesbot:beeper.local", true),
                member("@mallory:evil.test", true)]}});
        // A portal: the same hosts, read from its bridge state.
        rooms["!portal:loom.test"] = json!({"summary": {"m.joined_member_count": 3}, "state": {"events": [
            member(&me, false), member("@sh-gmessagesbot:beeper.local", true), member("@sh-gmessages_22:beeper.local", false),
            {"type": "m.bridge", "state_key": "x", "sender": "@sh-gmessagesbot:beeper.local", "origin_server_ts": 1,
                "event_id": "$portal", "content": {"protocol": {"id": "gmessages"}, "com.beeper.bridge_name": "sh-gmessages",
                "bridgebot": "@sh-gmessagesbot:beeper.local", "com.beeper.room_type.v2": "dm"}}]}});
        server
            .mock_sync()
            .respond_with_code_and_json(200, json!({"next_batch": "s1", "rooms": {"join": rooms}}))
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        let row = async |id: &str, accounts: &serde_json::Value| {
            super::summarize(
                &client.get_room(&RoomId::parse(id).unwrap()).unwrap(),
                accounts,
            )
            .await
        };
        for (room, _, network, host) in cases {
            let r = row(room, &accounts).await;
            assert!(r.is_bridge_bot, "{room}");
            assert_eq!(
                (r.network.as_str(), r.bridge_host.as_deref()),
                (network, host),
                "{room}"
            );
        }
        let joined = row("!joined:loom.test", &accounts).await;
        assert!(joined.is_bridge_bot);
        assert_eq!(joined.bridge_host, None, "a chat with more than the bot");
        // Before the account's bridges are known, no bot is one of them.
        for (room, _, network, _) in cases {
            let r = row(room, &json!({})).await;
            assert_eq!(
                (r.network.as_str(), r.bridge_host.as_deref()),
                (network, None),
                "{room}"
            );
        }
        let portal = row("!portal:loom.test", &accounts).await;
        assert!(!portal.is_bridge_bot);
        assert_eq!(portal.bridge_host.as_deref(), Some("self"));
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    /// A second bridge to one network has a number in its bot's name, which
    /// names no network (#102): this account's own entry for that bridge
    /// does. Nobody else's bot is given it, however it is named.
    async fn a_numbered_bridge_bot_takes_its_network_from_this_accounts_own_bridge() {
        use matrix_sdk::{ruma::RoomId, test_utils::mocks::MatrixMockServer};
        use serde_json::json;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_string();
        let member = |user: &str, bot: bool| {
            json!({
                "type": "m.room.member", "state_key": user, "sender": user, "origin_server_ts": 1,
                "event_id": format!("$member{user}"), "content": {"membership": "join", "com.beeper.bridge.is_bridge_bot": bot}
            })
        };
        let accounts = json!({"bridges": {
            "sh-gmessages": {"bridgeState": {"bridgeType": "gmessages", "isSelfHosted": true}},
            "sh-gmessages2": {"bridgeState": {"bridgeType": "gmessages", "isSelfHosted": true}},
            "sh-whatsapp2": {"bridgeState": {"bridgeType": "whatsapp"}},
            "sh-signal": {"bridgeState": {"isSelfHosted": true}},
            "sh-slack": {"bridgeState": {"bridgeType": "", "isSelfHosted": true}},
        }});
        // (room, bot, network, host, bridge)
        let own = |name: &str| Some(json!([name]).to_string());
        let cases = [
            (
                "!first:loom.test",
                "@sh-gmessagesbot:beeper.local",
                "gmessages",
                Some("self"),
                own("sh-gmessages"),
            ),
            (
                "!second:loom.test",
                "@sh-gmessages2bot:beeper.local",
                "gmessages",
                Some("self"),
                own("sh-gmessages2"),
            ),
            // The entry does not say who runs it, only what it is.
            (
                "!unsaid:loom.test",
                "@sh-whatsapp2bot:beeper.local",
                "whatsapp",
                None,
                None,
            ),
            // An entry that names no network leaves it to the bot's ID.
            (
                "!untyped:loom.test",
                "@sh-signalbot:beeper.local",
                "signal",
                Some("self"),
                own("sh-signal"),
            ),
            (
                "!blank:loom.test",
                "@sh-slackbot:beeper.local",
                "slack",
                Some("self"),
                own("sh-slack"),
            ),
            // Not in this account's list, or the same name on a server
            // Beeper's bridges are not on.
            (
                "!unlisted:loom.test",
                "@sh-gmessages3bot:beeper.local",
                "gmessages3",
                None,
                None,
            ),
            (
                "!elsewhere:loom.test",
                "@sh-gmessages2bot:mx.test",
                "gmessages2",
                None,
                None,
            ),
            (
                "!person:loom.test",
                "@sh-gmessages2bot:beeper.com",
                "gmessages2",
                None,
                None,
            ),
        ];
        let mut rooms = json!({});
        for (room, bot, ..) in &cases {
            rooms[room] = json!({"summary": {"m.joined_member_count": 2},
                "state": {"events": [member(&me, false), member(bot, true)]}});
        }
        rooms["!joined:loom.test"] = json!({"summary": {"m.joined_member_count": 3},
            "state": {"events": [member(&me, false), member("@sh-gmessages2bot:beeper.local", true),
                member("@mallory:evil.test", true)]}});
        server
            .mock_sync()
            .respond_with_code_and_json(200, json!({"next_batch": "s1", "rooms": {"join": rooms}}))
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        let row = async |id: &str| {
            super::summarize(
                &client.get_room(&RoomId::parse(id).unwrap()).unwrap(),
                &accounts,
            )
            .await
        };
        for (room, _, network, host, bridge) in &cases {
            let r = row(room).await;
            assert!(r.is_bridge_bot, "{room}");
            assert_eq!(
                (
                    r.network.as_str(),
                    r.bridge_host.as_deref(),
                    &r.bridge_account
                ),
                (*network, *host, bridge),
                "{room}"
            );
        }
        let joined = row("!joined:loom.test").await;
        assert!(joined.is_bridge_bot);
        assert_eq!(
            (joined.bridge_host, joined.bridge_account),
            (None, None),
            "a chat with more than the bot"
        );
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    /// A room is filed under one of this account's logins, and takes its
    /// chosen name and settings, only by an event that login's own bridge
    /// sent: any member can name the bridge and the login.
    async fn only_a_bridge_itself_files_a_room_under_its_login() {
        use matrix_sdk::{ruma::RoomId, test_utils::mocks::MatrixMockServer};
        use serde_json::json;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_string();
        let accounts = json!({"bridges": {
            "whatsapp": {"bridgeState": {"bridgeType": "whatsapp"}, "remoteState": {"1": {"remote_id": "1"}}},
            // Its entry does not say who runs it. It is still this account's.
            "sh-signal": {"bridgeState": {"bridgeType": "signal"}, "remoteState": {"2": {"remote_id": "2"}}},
            "local-gvoice": {"remoteState": {"3": {"remote_id": "3"}}},
            "local-signal_ba_ab12": {"remoteState": {"4": {"remote_id": "4"}}},
        }});
        let login = |name: &str, id: &str| Some(json!([name, id]).to_string());
        let event = |sender: &str, name: &str, bot: Option<&str>| {
            json!({"type": "m.bridge", "state_key": sender, "sender": sender, "origin_server_ts": 1,
                "event_id": format!("${sender}{name}"), "content": {"protocol": {"id": "whatsapp"},
                "com.beeper.bridge_name": name, "bridgebot": bot}})
        };
        let whatsapp = Some("@whatsappbot:beeper.local");
        let cases = [
            // A member names the bridge, with its bot, without, or with a
            // bot of the same name beside them.
            (
                "!claim:x.test",
                vec![event("@mallory:evil.test", "whatsapp", whatsapp)],
                None,
            ),
            (
                "!bare:x.test",
                vec![event("@mallory:evil.test", "whatsapp", None)],
                None,
            ),
            (
                "!namesake:x.test",
                vec![event(
                    "@whatsappbot:evil.test",
                    "whatsapp",
                    Some("@whatsappbot:evil.test"),
                )],
                None,
            ),
            // Another of this account's bridges is not that one either.
            (
                "!other:x.test",
                vec![event(
                    "@sh-signalbot:beeper.local",
                    "whatsapp",
                    Some("@sh-signalbot:beeper.local"),
                )],
                None,
            ),
            // The bridge itself, by its bot or a contact. Its bot's own
            // membership may not have been synced yet.
            (
                "!bot:x.test",
                vec![event("@whatsappbot:beeper.local", "whatsapp", whatsapp)],
                login("whatsapp", "1"),
            ),
            (
                "!ghost:x.test",
                vec![event("@whatsapp_22:beeper.local", "whatsapp", whatsapp)],
                login("whatsapp", "1"),
            ),
            (
                "!unsaid:x.test",
                vec![event(
                    "@sh-signalbot:beeper.local",
                    "sh-signal",
                    Some("@sh-signalbot:beeper.local"),
                )],
                login("sh-signal", "2"),
            ),
            (
                "!device:x.test",
                vec![event(
                    "@gvoicebot:beeper.local",
                    "local-gvoice",
                    Some("@gvoicebot:beeper.local"),
                )],
                login("local-gvoice", "3"),
            ),
            // One the account lists with its bridge account, from its own
            // server and no other.
            (
                "!keyed:x.test",
                vec![event(
                    "@signalbot:ba_ab12.local-signal.localhost",
                    "local-signal_ba_ab12",
                    Some("@signalbot:ba_ab12.local-signal.localhost"),
                )],
                login("local-signal_ba_ab12", "4"),
            ),
            (
                "!elsewhere:x.test",
                vec![event(
                    "@signalbot:ba_cd34.local-signal.localhost",
                    "local-signal_ba_ab12",
                    Some("@signalbot:ba_cd34.local-signal.localhost"),
                )],
                None,
            ),
            (
                "!cloud:x.test",
                vec![event(
                    "@signalbot:beeper.local",
                    "local-signal_ba_ab12",
                    Some("@signalbot:beeper.local"),
                )],
                None,
            ),
            // Nor does a member's claim undo what the bridge says.
            (
                "!both:x.test",
                vec![
                    event(
                        "@mallory:evil.test",
                        "sh-signal",
                        Some("@sh-signalbot:beeper.local"),
                    ),
                    event("@whatsappbot:beeper.local", "whatsapp", whatsapp),
                ],
                login("whatsapp", "1"),
            ),
        ];
        let mut rooms = json!({});
        for (room, events, _) in &cases {
            let mut events = events.clone();
            events.push(
                json!({"type": "m.room.member", "state_key": me, "sender": me, "event_id": "$me",
                "origin_server_ts": 1, "content": {"membership": "join"}}),
            );
            rooms[*room] =
                json!({"summary": {"m.joined_member_count": 3}, "state": {"events": events}});
        }
        server
            .mock_sync()
            .respond_with_code_and_json(200, json!({"next_batch": "s1", "rooms": {"join": rooms}}))
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        for (id, _, account) in cases {
            let room = client.get_room(&RoomId::parse(id).unwrap()).unwrap();
            assert_eq!(
                super::summarize(&room, &accounts).await.bridge_account,
                account,
                "{id}"
            );
        }
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    /// What a login was given moves when its network is known better. That is
    /// for the login's own bridge to say, also when nothing says who runs it.
    async fn a_logins_network_is_what_its_own_bridge_says() {
        use matrix_sdk::{ruma::RoomId, test_utils::mocks::MatrixMockServer};
        use serde_json::json;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let accounts = json!({"bridges": {
            "sh-zalo": {"bridgeState": {"bridgeType": "zalo"}, "remoteState": {"1": {"remote_id": "1"}}},
        }});
        let event = |kind: &str, sender: &str, id: &str| {
            json!({"type": kind, "state_key": sender, "sender": sender, "origin_server_ts": 1,
                "event_id": format!("${kind}{sender}"), "content": {"protocol": {"id": id},
                "com.beeper.bridge_name": "sh-zalo", "bridgebot": "@sh-zalobot:beeper.local"}})
        };
        let bot = "@sh-zalobot:beeper.local";
        let mallory = "@mallory:evil.test";
        let cases = [
            (
                "!own:x.test",
                vec![event("m.bridge", bot, "zalo")],
                Some("zalo"),
            ),
            // Its entry says it when the event has only an ID of its own.
            (
                "!uuid:x.test",
                vec![event(
                    "m.bridge",
                    bot,
                    "12345678-1234-1234-1234-123456789abc",
                )],
                Some("zalo"),
            ),
            (
                "!both:x.test",
                vec![
                    event("m.bridge", mallory, "whatsapp"),
                    event("uk.half-shot.bridge", bot, "zalo"),
                ],
                Some("zalo"),
            ),
            (
                "!claim:x.test",
                vec![event("m.bridge", mallory, "zalo")],
                None,
            ),
        ];
        let mut rooms = json!({});
        for (room, events, _) in &cases {
            rooms[*room] =
                json!({"summary": {"m.joined_member_count": 3}, "state": {"events": events}});
        }
        server
            .mock_sync()
            .respond_with_code_and_json(200, json!({"next_batch": "s1", "rooms": {"join": rooms}}))
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        for (id, _, network) in cases {
            let room = client.get_room(&RoomId::parse(id).unwrap()).unwrap();
            let row = super::summarize(&room, &accounts).await;
            assert_eq!(row.login_network.as_deref(), network, "{id}");
            assert_eq!(row.bridge_account.is_some(), network.is_some(), "{id}");
            assert_eq!(row.bridge_host, None, "{id}");
        }
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    /// Anyone who may send state in a room can write a bridge event. It says
    /// who runs the bridge only when its sender lives on the server of the
    /// bot it names, and that server is the one only Beeper's bridges are on
    /// (#43): beeper.com has everyone's own account.
    async fn a_bridge_event_from_elsewhere_does_not_say_who_runs_the_bridge() {
        use matrix_sdk::{ruma::RoomId, test_utils::mocks::MatrixMockServer};
        use serde_json::json;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_string();
        let member = |user: &str, bot: bool| {
            json!({
                "type": "m.room.member", "state_key": user, "sender": user, "origin_server_ts": 1,
                "event_id": format!("$member{user}"), "content": {"membership": "join", "com.beeper.bridge.is_bridge_bot": bot}
            })
        };
        // This account's own bridges, which a room's claimed name looks up.
        let accounts = json!({"bridges": {
            "gmessages": {"bridgeState": {"bridgeType": "gmessages"}},
            "sh-gmessages": {"bridgeState": {"bridgeType": "gmessages", "isSelfHosted": true}},
        }});
        // (room, sender, claimed bridge name, claimed bot, host)
        let cases = [
            // Someone on another server names Beeper's bot and this
            // account's own bridges.
            (
                "!cloud:evil.test",
                "@mallory:evil.test",
                "gmessages",
                "@gmessagesbot:beeper.local",
                None,
            ),
            (
                "!own:evil.test",
                "@mallory:evil.test",
                "sh-gmessages",
                "@sh-gmessagesbot:beeper.local",
                None,
            ),
            // Or a bot of their own with Beeper's names for a bridge.
            (
                "!named:evil.test",
                "@mallory:evil.test",
                "gmessages",
                "@gmessagesbot:evil.test",
                None,
            ),
            (
                "!prefixed:evil.test",
                "@mallory:evil.test",
                "sh-gmessages",
                "@sh-gmessagesbot:evil.test",
                None,
            ),
            (
                "!device:evil.test",
                "@mallory:evil.test",
                "local-gmessages",
                "@local-gmessagesbot:evil.test",
                None,
            ),
            // Someone with a Beeper account names a "bot" beside them on
            // beeper.com, with this account's own bridges.
            (
                "!spoof:beeper.com",
                "@mallory:beeper.com",
                "gmessages",
                "@gmessagesbot:beeper.com",
                None,
            ),
            (
                "!spoofed:beeper.com",
                "@gmessagesbot:beeper.com",
                "sh-gmessages",
                "@sh-gmessagesbot:beeper.com",
                None,
            ),
            // The bridge's own events still say.
            (
                "!real:beeper.local",
                "@gmessagesbot:beeper.local",
                "gmessages",
                "@gmessagesbot:beeper.local",
                Some("beeper"),
            ),
            (
                "!ghost:beeper.local",
                "@sh-gmessages_22:beeper.local",
                "sh-gmessages",
                "@sh-gmessagesbot:beeper.local",
                Some("self"),
            ),
        ];
        let mut rooms = json!({});
        for (room, sender, name, bot, _) in cases {
            rooms[room] = json!({"summary": {"m.joined_member_count": 2}, "state": {"events": [
                member(&me, false), member(sender, false), member(bot, true),
                {"type": "m.bridge", "state_key": "x", "sender": sender, "origin_server_ts": 1,
                    "event_id": format!("$portal{room}"), "content": {"protocol": {"id": "gmessages"},
                    "com.beeper.bridge_name": name, "bridgebot": bot, "com.beeper.room_type.v2": "dm"}}]}});
        }
        // #414: beside the bridge's own event, a member names an end-to-end
        // encrypted network, under a state key that sorts before or after.
        for key in ["a", "z"] {
            rooms[format!("!claim{key}:beeper.local")] = json!({"summary": {"m.joined_member_count": 3}, "state": {"events": [
                member(&me, false), member("@sh-gmessages_22:beeper.local", false),
                member("@sh-gmessagesbot:beeper.local", true), member("@mallory:evil.test", false),
                {"type": "m.bridge", "state_key": key, "sender": "@mallory:evil.test", "origin_server_ts": 1,
                    "event_id": format!("$claim{key}"), "content": {"protocol": {"id": "signal"},
                    "com.beeper.bridge_name": "sh-signal", "bridgebot": "@sh-signalbot:beeper.local"}},
                {"type": "m.bridge", "state_key": "m", "sender": "@sh-gmessages_22:beeper.local", "origin_server_ts": 1,
                    "event_id": format!("$own{key}"), "content": {"protocol": {"id": "gmessages"},
                    "com.beeper.bridge_name": "sh-gmessages", "bridgebot": "@sh-gmessagesbot:beeper.local"}}]}});
        }
        // #414: the bridge's own event carries only an account's UUID, for a
        // bridge this account's state does not list, and a member's event
        // names an end-to-end encrypted network and gives it a label.
        for key in ["a", "z"] {
            rooms[format!("!uuid{key}:beeper.local")] = json!({"summary": {"m.joined_member_count": 3}, "state": {"events": [
                member(&me, false), member("@sh-unlisted_22:beeper.local", false),
                member("@sh-unlistedbot:beeper.local", true), member("@mallory:evil.test", false),
                {"type": "m.bridge", "state_key": key, "sender": "@mallory:evil.test", "origin_server_ts": 1,
                    "event_id": format!("$say{key}"), "content": {
                    "protocol": {"id": "signal", "displayname": "Signal", "avatar_url": "mxc://evil.test/mark"}}},
                {"type": "m.bridge", "state_key": "m", "sender": "@sh-unlisted_22:beeper.local", "origin_server_ts": 1,
                    "event_id": format!("$uuid{key}"), "content": {
                    "protocol": {"id": "0b9d2c1e-5a4f-4c8e-9d3a-7e6f5a4b3c2d"},
                    "com.beeper.bridge_name": "sh-unlisted", "bridgebot": "@sh-unlistedbot:beeper.local"}}]}});
            // The same, from a bridge this account's state does list, which
            // may give its own label.
            let label = if key == "a" {
                "Pl\u{202e}ain"
            } else {
                "\u{3164}"
            };
            rooms[format!("!listed{key}:beeper.local")] = json!({"summary": {"m.joined_member_count": 3}, "state": {"events": [
                member(&me, false), member("@sh-plain_22:beeper.local", false),
                member("@sh-plainbot:beeper.local", true), member("@mallory:evil.test", false),
                {"type": "m.bridge", "state_key": key, "sender": "@mallory:evil.test", "origin_server_ts": 1,
                    "event_id": format!("$tell{key}"), "content": {
                    "protocol": {"id": "signal", "displayname": "Signal", "avatar_url": "mxc://evil.test/mark"}}},
                {"type": "m.bridge", "state_key": "m", "sender": "@sh-plain_22:beeper.local", "origin_server_ts": 1,
                    "event_id": format!("$listed{key}"), "content": {
                    "protocol": {"id": "0b9d2c1e-5a4f-4c8e-9d3a-7e6f5a4b3c2d", "displayname": label},
                    "com.beeper.bridge_name": "sh-plain", "bridgebot": "@sh-plainbot:beeper.local"}}]}});
        }
        // #414: a bridged room a member calls plain Matrix, by a bridge
        // event or by a bot's name.
        for (key, said) in [
            ("id", json!({"protocol": {"id": "matrix"}})),
            ("bot", json!({"bridgebot": "@matrixbot:evil.test"})),
        ] {
            rooms[format!("!hidden{key}:beeper.local")] = json!({"summary": {"m.joined_member_count": 3}, "state": {"events": [
                member(&me, false), member("@mallory:evil.test", false), member("@signal_22:mx.test", false),
                {"type": "m.bridge", "state_key": "a", "sender": "@mallory:evil.test", "origin_server_ts": 1,
                    "event_id": format!("$hidden{key}"), "content": said}]}});
        }
        // A management chat: the bot that is in the room says, not a bridge
        // event left by a different bot.
        rooms["!manage:beeper.local"] = json!({"summary": {"m.joined_member_count": 2}, "state": {"events": [
            member(&me, false), member("@gmessagesbot:beeper.local", true),
            {"type": "m.bridge", "state_key": "x", "sender": "@sh-gmessagesbot:beeper.local", "origin_server_ts": 1,
                "event_id": "$left", "content": {"protocol": {"id": "gmessages"},
                "com.beeper.bridge_name": "sh-gmessages", "bridgebot": "@sh-gmessagesbot:beeper.local"}}]}});
        // A room this account has left keeps the state it had: nothing
        // vouches for it any more.
        let left = json!({"!left:beeper.local": {"state": {"events": [
            {"type": "m.room.member", "state_key": me, "sender": me, "event_id": "$gone",
                "origin_server_ts": 2, "content": {"membership": "leave"}},
            {"type": "m.bridge", "state_key": "x", "sender": "@sh-gmessagesbot:beeper.local", "origin_server_ts": 1,
                "event_id": "$leftportal", "content": {"protocol": {"id": "gmessages"},
                "com.beeper.bridge_name": "sh-gmessages", "bridgebot": "@sh-gmessagesbot:beeper.local"}}]}}});
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch": "s1", "rooms": {"join": rooms, "leave": left}}),
            )
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        let gone = client
            .get_room(&RoomId::parse("!left:beeper.local").unwrap())
            .unwrap();
        assert_eq!(gone.state(), matrix_sdk::RoomState::Left);
        assert!(
            !super::sourced_state(&gone, "m.bridge")
                .await
                .unwrap()
                .is_empty(),
            "the left room kept no state to read"
        );
        assert_eq!(super::summarize(&gone, &accounts).await.bridge_host, None);
        let joined = client
            .get_room(&RoomId::parse("!ghost:beeper.local").unwrap())
            .unwrap();
        assert!(
            super::sourced_state(&joined, "m.bridge")
                .await
                .unwrap()
                .iter()
                .all(|(_, vouched)| *vouched)
        );
        // #414: `beeper.local` means Beeper's bridges only to an account on
        // Beeper, which this account's own bridge state shows by listing
        // the bridge. Without that the bot's ID says nothing.
        for unlisted in [
            json!(null),
            json!({}),
            json!({"bridges": null}),
            json!({"bridges": {}}),
        ] {
            assert_eq!(
                super::summarize(&joined, &unlisted).await.bridge_host,
                None,
                "{unlisted}"
            );
        }
        for key in ["id", "bot"] {
            let id = format!("!hidden{key}:beeper.local");
            let room = client.get_room(&RoomId::parse(&id).unwrap()).unwrap();
            let row = super::summarize(&room, &accounts).await;
            assert_eq!(
                (row.network.as_str(), row.bridge_host),
                ("bridge", None),
                "{id}"
            );
        }
        let mut listing = accounts.clone();
        listing["bridges"]["sh-plain"] = json!({"bridgeState": {"isSelfHosted": true}});
        for key in ["a", "z"] {
            let id = format!("!listed{key}:beeper.local");
            let room = client.get_room(&RoomId::parse(&id).unwrap()).unwrap();
            let row = super::summarize(&room, &listing).await;
            // The bridge's own bot names it, cleaned like any name; the
            // member's network, label and mark are not put beside the host.
            assert_eq!(
                (
                    row.network.as_str(),
                    row.bridge_host.as_deref(),
                    row.bridge_name.as_deref(),
                    row.bridge_icon.as_deref()
                ),
                ("plain", Some("self"), (key == "a").then_some("Plain"), None),
                "{id}"
            );
            // A bot named like a self-hosted bridge's, for a bridge this
            // account's state does not list: nobody's.
            let id = format!("!uuid{key}:beeper.local");
            let room = client.get_room(&RoomId::parse(&id).unwrap()).unwrap();
            assert_eq!(
                super::summarize(&room, &listing).await.bridge_host,
                None,
                "{id}"
            );
        }
        for (id, sender, _, bot, host) in cases {
            let room = client.get_room(&RoomId::parse(id).unwrap()).unwrap();
            let row = super::summarize(&room, &accounts).await;
            assert_eq!(row.bridge_host.as_deref(), host, "{id}");
            // The same check decides whose delivery reports count.
            let same_server = sender.split_once(':').unwrap().1 == bot.split_once(':').unwrap().1;
            assert_eq!(
                super::bridge_bots(&room).await.contains(bot),
                same_server,
                "{id}"
            );
        }
        for key in ["a", "z"] {
            let id = format!("!claim{key}:beeper.local");
            let room = client.get_room(&RoomId::parse(&id).unwrap()).unwrap();
            let row = super::summarize(&room, &accounts).await;
            assert_eq!(
                (row.network.as_str(), row.bridge_host.as_deref()),
                ("gmessages", Some("self")),
                "{id}"
            );
        }
        let manage = client
            .get_room(&RoomId::parse("!manage:beeper.local").unwrap())
            .unwrap();
        let row = super::summarize(&manage, &accounts).await;
        assert!(row.is_bridge_bot);
        assert_eq!(row.bridge_host.as_deref(), Some("beeper"));
        assert_eq!(row.network, "gmessages");
        // The bot of a bridge this account does not have says nothing, even
        // with a bridge event of its own that names one this account has.
        let row = super::summarize(
            &manage,
            &json!({"bridges": {
                "sh-gmessages": {"bridgeState": {"bridgeType": "gmessages", "isSelfHosted": true}},
            }}),
        )
        .await;
        assert!(row.is_bridge_bot);
        assert_eq!(row.bridge_host, None);
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn bridge_portals_keep_remote_peers_not_local_helpers() {
        use matrix_sdk::{ruma::RoomId, test_utils::mocks::MatrixMockServer};
        use serde_json::json;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let mut rooms = json!({});
        let mut accounts = json!({"bridges": {}});
        let protocols = [
            "googlechat",
            "gmessages-sms",
            "gmessages-rcs",
            "gvoice",
            "discordgo",
            "instagramgo",
            "facebookgo",
            "signal",
            "slackgo",
            "telegram",
            "whatsapp",
            "linkedin",
            "twitter",
            "bluesky",
            "imessagego",
            "heisenbridge",
            "msteams",
            "groupme",
            "tumblr",
            "line",
            "wechat",
            "viber",
        ];
        for p in protocols {
            let room = format!("!{p}:loom.test");
            let ns = format!("sh-{p}");
            let bot = format!("@{ns}bot:beeper.local");
            let own = format!("@{ns}_11:beeper.local");
            let remote = format!("@{ns}_22:beeper.local");
            let member = |id: &str, label: &str| {
                json!({"type": "m.room.member", "sender": id, "state_key": id,
                "origin_server_ts": 1, "event_id": format!("${p}-{id}"), "content": {"membership": "join", "displayname": label,
                "avatar_url": format!("mxc://loom.test/{label}"), "com.beeper.bridge.identifiers": [format!("mailto:{label}@example.org")]}})
            };
            let mut c = json!({"protocol": {"id": p}, "com.beeper.bridge_name": ns, "bridgebot": bot,
                "creator": bot, "com.beeper.room_type": "dm", "com.beeper.room_type.v2": "dm"});
            let group = p == "gmessages-rcs";
            if group {
                c["com.beeper.room_type.v2"] = json!("group_dm");
            }
            if p == "discordgo" {
                c["protocol"]["id"] = json!("12345678-1234-1234-1234-123456789abc");
            }
            if p == "googlechat" {
                c.as_object_mut().unwrap().remove("com.beeper.room_type");
                c.as_object_mut().unwrap().remove("com.beeper.room_type.v2");
                c["creator"] = json!(remote);
                c["channel"] = json!({"id": "dm:example"});
            }
            let mut own_member = member(&own, "MyGhost");
            if p == "gmessages-sms" {
                c["channel"]["fi.mau.receiver"] = json!("account-77");
                own_member["content"]["com.beeper.bridge.remote_id"] = json!("account-77");
            }
            let mut events = vec![
                member(client.user_id().unwrap().as_str(), "Me"),
                member(&bot, "Bot"),
                own_member,
                member(&remote, "Remote"),
                json!({"type": if p == "signal" {"com.beeper.bridge"} else {"m.bridge"},
                "state_key": ns, "event_id": format!("${p}-portal"), "sender": bot, "origin_server_ts": 1, "content": c}),
            ];
            if group {
                events.push(member("@weatherbot:beeper.local", "Second"));
            }
            if p == "slackgo" {
                events.push(json!({"type": "io.element.functional_members", "state_key": "", "event_id": "$functional",
                    "sender": bot, "origin_server_ts": 1, "content": {"service_members": [bot, own]}}));
            } else if p != "googlechat" && p != "gmessages-sms" {
                accounts["bridges"][&ns] = json!({"bridgeState": {"bridgeType": p}, "remoteState": {"11": {"remote_id": "11"}}});
            }
            rooms[room] = json!({"summary": {"m.joined_member_count": if group {5} else {4}}, "state": {"events": events}});
        }
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch": "s1", "rooms": {"join": rooms}, "account_data": {"events": [
                    {"type": "com.beeper.bridge_state", "content": accounts},
                ]}}),
            )
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        for p in protocols {
            let room_id = RoomId::parse(format!("!{p}:loom.test")).unwrap();
            let row = super::summarize(&client.get_room(&room_id).unwrap(), &accounts).await;
            let bots = super::bridge_bots(&client.get_room(&room_id).unwrap()).await;
            assert!(bots.contains(&format!("@sh-{p}bot:beeper.local")), "{p}");
            // A notification names the chat as the inbox does.
            let message = serde_json::from_value(json!({"type": "m.room.message",
                "sender": format!("@sh-{p}_22:beeper.local"), "event_id": "$m", "origin_server_ts": 2,
                "content": {"msgtype": "m.text", "body": "hi"}}))
            .unwrap();
            let super::actions::PushResult::Message {
                room,
                room_avatar,
                is_direct,
                ..
            } = super::actions::push_result(&client.get_room(&room_id).unwrap(), &message).await
            else {
                panic!("{p}: expected a message");
            };
            assert_eq!(
                (&room, is_direct, &room_avatar),
                (&row.name, row.is_direct, &row.avatar),
                "{p}"
            );
            assert_eq!(row.network, p);
            if p == "gmessages-rcs" {
                assert!(!row.is_direct && row.dm_identifiers.is_empty() && row.avatar.is_none());
                assert_eq!((row.dm_user, row.member_count), (None, Some(5)));
                assert_eq!(row.name, "Remote, Second");
            } else {
                assert!(row.is_direct, "{p}");
                assert_eq!(row.name, "Remote", "{p}");
                assert_eq!(row.dm_identifiers, ["mailto:Remote@example.org"], "{p}");
                // The other person, not the bot or this account's own ghost.
                assert_eq!(row.dm_user, Some(format!("@sh-{p}_22:beeper.local")), "{p}");
                assert_eq!(row.member_count, Some(4), "{p}");
                assert!(
                    row.avatar.unwrap().contains("mxc://loom.test/Remote"),
                    "{p}"
                );
            }
        }
    }

    #[tokio::test]
    async fn a_large_group_with_only_an_account_uuid_takes_its_network_from_the_bot() {
        use matrix_sdk::{ruma::RoomId, test_utils::mocks::MatrixMockServer};
        use serde_json::json;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_string();
        let mut rooms = json!({});
        // (room, bot): Beeper's self-hosted-style and cloud bot names.
        let cases = [
            (
                "!rcs:loom.test",
                "@sh-gmessagesbot:beeper.local",
                "gmessages",
            ),
            ("!wa:loom.test", "@whatsappbot:beeper.local", "whatsapp"),
        ];
        for (room, bot, _) in cases {
            let member = |id: &str| {
                json!({"type": "m.room.member", "sender": id, "state_key": id,
                "origin_server_ts": 1, "event_id": format!("${room}{id}"), "content": {"membership": "join"}})
            };
            let mut events = vec![
                member(&me),
                member(bot),
                json!({"type": "m.room.name", "state_key": "", "sender": bot, "origin_server_ts": 1,
                    "event_id": format!("${room}name"), "content": {"name": "Family"}}),
                json!({"type": "m.bridge", "state_key": "x", "sender": bot, "origin_server_ts": 1,
                    "event_id": format!("${room}bridge"), "content": {"protocol": {"id": "12345678-1234-1234-1234-123456789abc"},
                    "bridgebot": bot, "com.beeper.room_type.v2": "group_dm"}}),
            ];
            for i in 0..5 {
                events.push(member(&format!("@sh-x_{i}:beeper.local")));
            }
            rooms[room] =
                json!({"summary": {"m.joined_member_count": 7}, "state": {"events": events}});
        }
        server
            .mock_sync()
            .respond_with_code_and_json(200, json!({"next_batch": "s1", "rooms": {"join": rooms}}))
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        for (room, _, network) in cases {
            let row = super::summarize(
                &client.get_room(&RoomId::parse(room).unwrap()).unwrap(),
                &json!({}),
            )
            .await;
            assert_eq!(row.network, network, "{room}");
        }
    }

    #[tokio::test]
    async fn a_custom_bridge_reports_its_own_name_and_icon() {
        use matrix_sdk::{ruma::RoomId, test_utils::mocks::MatrixMockServer};
        use serde_json::json;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let icon = "mxc://loom.test/zalo";
        let cases = [
            (
                "!full:loom.test",
                json!({"id": "zalo", "displayname": " Za\u{200b}lo ", "avatar_url": icon}),
                Some("Zalo"),
                true,
            ),
            ("!bare:loom.test", json!({"id": "zalo"}), None, false),
            // Only Matrix media: a web URL would tell its host who is reading.
            (
                "!web:loom.test",
                json!({"id": "zalo", "displayname": "", "avatar_url": "https://example.org/zalo.png"}),
                None,
                false,
            ),
        ];
        let mut rooms = json!({});
        for (room, protocol, ..) in &cases {
            rooms[*room] = json!({"state": {"events": [{"type": "m.bridge", "state_key": "x",
                "sender": "@sh-zalobot:beeper.local", "origin_server_ts": 1, "event_id": format!("${room}"),
                "content": {"protocol": protocol, "bridgebot": "@sh-zalobot:beeper.local"}}]}});
        }
        server
            .mock_sync()
            .respond_with_code_and_json(200, json!({"next_batch": "s1", "rooms": {"join": rooms}}))
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        for (room, _, name, has_icon) in cases {
            let row = super::summarize(
                &client.get_room(&RoomId::parse(room).unwrap()).unwrap(),
                &json!({}),
            )
            .await;
            assert_eq!(row.network, "zalo", "{room}");
            assert_eq!(row.bridge_name.as_deref(), name, "{room}");
            assert_eq!(
                row.bridge_icon.is_some_and(|i| i.contains(icon)),
                has_icon,
                "{room}"
            );
        }
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn subscribed_rooms_list_newest_message_first_whatever_their_sequence() {
        use matrix_sdk::{ruma::room_id, test_utils::mocks::MatrixMockServer};
        use wiremock::{
            Mock, ResponseTemplate,
            matchers::{method, path_regex},
        };
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let older = room_id!("!older:x");
        let middle = room_id!("!middle:x");
        let newer = room_id!("!newer:x");
        for (room, ts, order) in [
            (older, 10, Some(800)),
            (middle, 20, None),
            (newer, 30, Some(100)),
        ] {
            server.sync_joined_room(&client, room).await;
            let mut event = serde_json::json!({"type":"m.room.message", "event_id":"$msg", "room_id":room,
                "sender":"@a:x", "origin_server_ts":ts, "content":{"msgtype":"m.text", "body":"hi"}});
            if let Some(order) = order {
                event["unsigned"] = serde_json::json!({"com.beeper.hs.order":order});
            }
            Mock::given(method("GET"))
                .and(path_regex(format!(
                    "/rooms/[^/]*{}[^/]*/messages$",
                    &room.as_str()[1..room.as_str().find(':').unwrap()]
                )))
                .respond_with(
                    ResponseTemplate::new(200).set_body_json(
                        serde_json::json!({"start":"t0", "chunk":[event], "state":[]}),
                    ),
                )
                .mount(server.server())
                .await;
        }
        let loom = super::LoomClient::new(client, std::env::temp_dir());
        loom.fill_previews().await;
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_rooms(move |rooms| {
            let _ = tx.send(rooms);
        })
        .await
        .unwrap();
        let rows = tokio::time::timeout(std::time::Duration::from_secs(5), rx.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(
            rows.iter()
                .map(|r| (r.id.as_str(), r.order))
                .collect::<Vec<_>>(),
            [
                (newer.as_str(), Some(100)),
                (middle.as_str(), None),
                (older.as_str(), Some(800))
            ]
        );
    }

    /// One room whose /messages never answers must not hold up the others:
    /// the fill runs rooms concurrently and gives each up after 15 s.
    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn one_stuck_room_does_not_hold_up_the_preview_fill() {
        use matrix_sdk::{ruma::room_id, test_utils::mocks::MatrixMockServer};
        use wiremock::{
            Mock, ResponseTemplate,
            matchers::{method, path_regex},
        };
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        server
            .sync_joined_room(&client, room_id!("!slow:loom.test"))
            .await;
        server
            .sync_joined_room(&client, room_id!("!fast:loom.test"))
            .await;
        let empty = serde_json::json!({"start": "t0", "chunk": [], "state": []});
        Mock::given(method("GET"))
            .and(path_regex(
                "^/_matrix/client/v3/rooms/[^/]*slow[^/]*/messages$",
            ))
            .respond_with(
                ResponseTemplate::new(200)
                    .set_body_json(&empty)
                    .set_delay(std::time::Duration::from_secs(120)),
            )
            .mount(server.server())
            .await;
        Mock::given(method("GET"))
            .and(path_regex(
                "^/_matrix/client/v3/rooms/[^/]*fast[^/]*/messages$",
            ))
            .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
                "start": "t0",
                "chunk": [{"type": "m.room.message", "event_id": "$m", "sender": "@a:loom.test",
                    "origin_server_ts": 1, "room_id": "!fast:loom.test",
                    "content": {"msgtype": "m.text", "body": "hi"}}],
                "state": [],
            })))
            .mount(server.server())
            .await;
        let loom = super::LoomClient::new(client, std::env::temp_dir());
        let started = std::time::Instant::now();
        tokio::time::timeout(std::time::Duration::from_secs(25), loom.fill_previews())
            .await
            .expect("fill stuck");
        assert!(
            started.elapsed() < std::time::Duration::from_secs(20),
            "rooms ran one after another"
        );
        let p = loom.fill_progress();
        assert_eq!((p.done, p.total), (2, 2));
        assert_eq!(p.timed_out, vec!["!slow:loom.test".to_owned()]);
        let fast = super::summarize(
            &loom.room("!fast:loom.test").unwrap(),
            &serde_json::Value::Null,
        )
        .await;
        assert_eq!(fast.last_message.as_deref(), Some("hi"));
    }

    /// #330: a room with no messages is "loading" only until its fill ends,
    /// whether the fill finds nothing or fails; then the inbox leaves its
    /// preview line empty instead of a skeleton.
    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    async fn an_empty_room_settles_its_preview_once_filled() {
        use matrix_sdk::{ruma::room_id, test_utils::mocks::MatrixMockServer};
        use wiremock::{
            Mock, ResponseTemplate,
            matchers::{method, path_regex},
        };
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        server
            .sync_joined_room(&client, room_id!("!empty:loom.test"))
            .await;
        server
            .sync_joined_room(&client, room_id!("!broken:loom.test"))
            .await;
        Mock::given(method("GET"))
            .and(path_regex("/rooms/[^/]*empty[^/]*/messages$"))
            .respond_with(
                ResponseTemplate::new(200)
                    .set_body_json(serde_json::json!({"start": "t0", "chunk": [], "state": []})),
            )
            .mount(server.server())
            .await;
        Mock::given(method("GET"))
            .and(path_regex("/rooms/[^/]*broken[^/]*/messages$"))
            .respond_with(ResponseTemplate::new(500))
            .mount(server.server())
            .await;
        let loom = super::LoomClient::new(client, std::env::temp_dir());
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_rooms(move |rooms| {
            let _ = tx.send(rooms);
        })
        .await
        .unwrap();
        let mut next = async || {
            let rows = tokio::time::timeout(std::time::Duration::from_secs(5), rx.recv())
                .await
                .unwrap()
                .unwrap();
            let mut v: Vec<_> = rows
                .iter()
                .map(|r| (r.id.clone(), r.last_message.clone(), r.preview_settled))
                .collect();
            v.sort();
            v
        };
        let unsettled = [
            ("!broken:loom.test".to_owned(), None, false),
            ("!empty:loom.test".to_owned(), None, false),
        ];
        assert_eq!(next().await, unsettled);
        loom.fill_previews().await;
        let settled = [
            ("!broken:loom.test".to_owned(), None, true),
            ("!empty:loom.test".to_owned(), None, true),
        ];
        let mut last = next().await;
        while last != settled {
            last = next().await;
        }
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    /// A local bridge's room has no events on the server. It must stay in
    /// Chats, not be archived as a room everyone left (#114), and a pinned
    /// room with no events stays pinned in Chats whatever its network.
    async fn local_bridge_and_pinned_rooms_reach_the_inbox() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use serde_json::json;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = super::LoomClient::new(client.clone(), std::env::temp_dir());
        let me = client.user_id().unwrap().to_string();
        let own = json!({"type": "m.room.member", "state_key": me, "sender": me, "event_id": "$own",
            "origin_server_ts": 1, "content": {"membership": "join"}});
        let gone = json!({"type": "m.room.member", "state_key": "@alice:loom.test",
            "sender": "@alice:loom.test", "event_id": "$gone", "origin_server_ts": 1,
            "content": {"membership": "leave"}});
        let pin = json!({"events": [{"type": "m.tag", "content": {"tags": {"m.favourite": {"order": 0.25}}}}]});
        let bridged = |bot: &str, network: &str, extra: serde_json::Value| {
            let mut content = json!({"protocol": {"id": network}, "bridgebot": bot, "com.beeper.room_type.v2": "dm"});
            content
                .as_object_mut()
                .unwrap()
                .extend(extra.as_object().unwrap().clone());
            json!({"summary": {"m.joined_member_count": 2}, "state": {"events": [
                own,
                {"type": "m.room.member", "state_key": bot, "sender": bot, "event_id": format!("$member{bot}"),
                    "origin_server_ts": 1, "content": {"membership": "join", "com.beeper.bridge.is_bridge_bot": true}},
                {"type": "m.bridge", "state_key": network, "sender": bot, "event_id": format!("$bridge{bot}"),
                    "origin_server_ts": 1, "content": content},
            ]}})
        };
        server.mock_sync().respond_with_code_and_json(200, json!({"next_batch": "s1", "rooms": {"join": {
            "!x:ba_test.local-gvoice.localhost": {"state": {"events": [own]}},
            "!pinned:ba_test.local-gvoice.localhost": {"state": {"events": [own]}, "account_data": pin},
            "!pinned:loom.test": {"state": {"events": [own]}, "account_data": pin},
            "!junk:loom.test": {"state": {"events": [own, gone]}},
            // Bridges whose rooms are on Beeper's server, with nothing in
            // them yet: neither says its messages are on another device.
            "!x:beeper.local": bridged("@sh-gvoicebot:beeper.local", "gvoice", json!({"com.beeper.bridge_name": "sh-gvoice", "com.beeper.self_hosted": true})),
            "!cloud:beeper.local": bridged("@whatsappbot:beeper.local", "whatsapp", json!({"com.beeper.bridge_name": "whatsapp"})),
        }}})).mount().await;
        client.sync_once(Default::default()).await.unwrap();
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_rooms(move |rooms| {
            let _ = tx.send(rooms);
        })
        .await
        .unwrap();
        let rows = tokio::time::timeout(std::time::Duration::from_secs(5), rx.recv())
            .await
            .unwrap()
            .unwrap();
        let row = |id: &str| {
            let r = rows
                .iter()
                .find(|r| r.id == id)
                .unwrap_or_else(|| panic!("{id} missing: {rows:?}"));
            (r.local_bridge, r.favourite, r.archived)
        };
        assert_eq!(rows.len(), 6);
        // Nobody else is in it to name it after, so it has no name.
        let bridged = "!x:ba_test.local-gvoice.localhost";
        assert_eq!(rows.iter().find(|r| r.id == bridged).unwrap().name, "");
        // Only a room on an on-device bridge's own server is one (#146): a
        // self-hosted or a Beeper-hosted bridge's empty room is just empty.
        let network = |id: &str| rows.iter().find(|r| r.id == id).unwrap().network.as_str();
        assert!(!row("!x:beeper.local").0);
        assert_eq!(network("!x:beeper.local"), "gvoice");
        assert!(!row("!cloud:beeper.local").0);
        assert_eq!(network("!cloud:beeper.local"), "whatsapp");
        assert_eq!(
            row("!x:ba_test.local-gvoice.localhost"),
            (true, false, false)
        );
        assert_eq!(
            row("!pinned:ba_test.local-gvoice.localhost"),
            (true, true, false)
        );
        assert_eq!(row("!pinned:loom.test"), (false, true, false));
        // Beeper's pin order rides on the tag; unpinned rooms have none.
        let order = |id: &str| rows.iter().find(|r| r.id == id).unwrap().pin_order;
        assert_eq!(
            (
                order("!pinned:loom.test"),
                order("!x:ba_test.local-gvoice.localhost")
            ),
            (Some(0.25), None)
        );
        // An unpinned room everyone left with nothing in it is still junk.
        assert_eq!(row("!junk:loom.test"), (false, false, true));
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    /// Web notifications (#95) follow the account's push rules: a muted
    /// room, this account's own messages and history from before the
    /// subscription stay quiet.
    async fn in_app_notifications_follow_push_rules() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use serde_json::json;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = super::LoomClient::new(client.clone(), std::env::temp_dir());
        let me = client.user_id().unwrap().to_string();
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_notifications(move |room, event, r| {
            let _ = tx.send((room, event, r));
        })
        .await;
        let (worker, mut worker_rx) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_notifications_until(move |_, event, _| {
            let _ = worker.send(event);
            false
        })
        .await;
        let now = u64::from(matrix_sdk::ruma::MilliSecondsSinceUnixEpoch::now().0);
        let msg = |id: &str, sender: &str, ts: u64| {
            json!({"type": "m.room.message", "event_id": id, "sender": sender,
            "origin_server_ts": ts, "content": {"msgtype": "m.text", "body": id}})
        };
        let own = json!({"type": "m.room.member", "state_key": me, "sender": me, "event_id": "$own",
            "origin_server_ts": 1, "content": {"membership": "join"}});
        let rules = json!({"type": "m.push_rules", "content": {"global": {
            "override": [{"rule_id": "mute", "default": false, "enabled": true, "actions": [],
                "conditions": [{"kind": "event_match", "key": "room_id", "pattern": "!muted:loom.test"}]}],
            "underride": [{"rule_id": ".m.rule.message", "default": true, "enabled": true, "actions": ["notify"],
                "conditions": [{"kind": "event_match", "key": "type", "pattern": "m.room.message"}]}],
        }}});
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch": "s1",
                "account_data": {"events": [rules]},
                "rooms": {"join": {
                    "!open:loom.test": {"state": {"events": [own]}, "timeline": {"events": [
                        msg("$old", "@emre:loom.test", now - 60_000),
                        msg("$mine", &me, now + 1000),
                        msg("$new", "@emre:loom.test", now + 2000),
                    ]}},
                    "!muted:loom.test": {"state": {"events": [own]}, "timeline": {"events": [
                        msg("$quiet", "@emre:loom.test", now + 3000),
                    ]}},
                }}}),
            )
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        let mut got = Vec::new();
        while let Ok(Some((room, event, r))) =
            tokio::time::timeout(std::time::Duration::from_millis(500), rx.recv()).await
        {
            let super::actions::PushResult::Message { body, .. } = r else {
                unreachable!()
            };
            got.push((room, event, body));
        }
        assert_eq!(worker_rx.try_recv().unwrap(), "$new");
        assert_eq!(loom.notices.receiver_count(), 1);
        loom.stop().await;
        assert_eq!(
            got,
            vec![(
                "!open:loom.test".to_owned(),
                "$new".to_owned(),
                Some("$new".to_owned())
            )]
        );
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    /// A room m.direct lists with more than two real people is a group, as
    /// Beeper shows it; a bridged DM whose extra
    /// members are only its bot and a service relay stays a DM.
    async fn direct_rooms_with_more_people_are_groups() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use serde_json::json;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = super::LoomClient::new(client.clone(), std::env::temp_dir());
        let me = client.user_id().unwrap().to_string();
        let member = |id: &str, extra: serde_json::Value| {
            let mut content = json!({"membership": "join"});
            content
                .as_object_mut()
                .unwrap()
                .extend(extra.as_object().unwrap().clone());
            json!({"type": "m.room.member", "state_key": id, "sender": id, "event_id": format!("${id}"),
                "origin_server_ts": 1, "content": content})
        };
        let group = vec![
            member(&me, json!({})),
            member("@noor:mx.test", json!({})),
            member("@emre:mx.test", json!({})),
            member("@petra:mx.test", json!({})),
        ];
        let bridged = vec![
            member(&me, json!({})),
            member("@whatsappbot:beeper.local", json!({})),
            member("@whatsapp_123:beeper.local", json!({})),
            member(
                "@relay:beeper.local",
                json!({"com.beeper.bridge.is_bridge_bot": false}),
            ),
            json!({"type": "m.bridge", "state_key": "wa", "sender": "@whatsappbot:beeper.local", "event_id": "$b",
                "origin_server_ts": 1, "content": {"protocol": {"id": "whatsapp"}, "bridgebot": "@whatsappbot:beeper.local"}}),
            json!({"type": "io.element.functional_members", "state_key": "", "sender": "@whatsappbot:beeper.local",
                "event_id": "$f", "origin_server_ts": 1, "content": {"service_members": ["@relay:beeper.local"]}}),
        ];
        let pair = vec![member(&me, json!({})), member("@ines:mx.test", json!({}))];
        let room = |events: Vec<serde_json::Value>| {
            json!({"state": {"events": events},
            "summary": {"m.joined_member_count": events.iter().filter(|e| e["type"] == "m.room.member").count()}})
        };
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch": "s1",
                "account_data": {"events": [{"type": "m.direct", "content": {
                    "@noor:mx.test": ["!noor:mx.test"],
                    "@whatsapp_123:beeper.local": ["!wa:beeper.local"],
                    "@ines:mx.test": ["!ines:mx.test"]}}]},
                "rooms": {"join": {
                    "!noor:mx.test": room(group),
                    "!wa:beeper.local": room(bridged),
                    "!ines:mx.test": room(pair),
                }}}),
            )
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        let mut direct = std::collections::HashMap::new();
        let mut partner = std::collections::HashMap::new();
        for id in ["!noor:mx.test", "!wa:beeper.local", "!ines:mx.test"] {
            let row = super::summarize(&loom.room(id).unwrap(), &serde_json::Value::Null).await;
            direct.insert(id, row.is_direct);
            partner.insert(id, row.dm_user);
        }
        assert_eq!(partner["!noor:mx.test"], None, "a group has no partner");
        assert_eq!(
            partner["!wa:beeper.local"].as_deref(),
            Some("@whatsapp_123:beeper.local")
        );
        assert_eq!(partner["!ines:mx.test"].as_deref(), Some("@ines:mx.test"));
        assert!(!direct["!noor:mx.test"], "three other people: a group");
        assert!(
            direct["!wa:beeper.local"],
            "only a bot and a relay besides the peer: still a DM"
        );
        assert!(direct["!ines:mx.test"], "a plain DM stays a DM");
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    /// `direct_member` is what a badge for the other person's app rests on
    /// (#434), so nobody else may be able to arrange it: this account's own
    /// `m.direct` has to list the room under the ID of the one other member
    /// there, joined or invited, as the membership event's state key gives
    /// it. A name, an invitation's `is_direct`, room state and a stale
    /// `m.direct` entry are not that.
    async fn direct_member_is_the_one_other_member_this_account_listed() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use serde_json::json;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = super::LoomClient::new(client.clone(), std::env::temp_dir());
        let me = client.user_id().unwrap().to_string();
        let member = |id: &str, membership: &str, name: Option<&str>| {
            json!({"type": "m.room.member", "state_key": id, "sender": id, "event_id": format!("${id}"),
                "origin_server_ts": 1, "content": {"membership": membership, "displayname": name}})
        };
        let room = |events: Vec<serde_json::Value>| {
            let count = |membership: &str| {
                events
                    .iter()
                    .filter(|e| {
                        e["type"] == "m.room.member" && e["content"]["membership"] == membership
                    })
                    .count()
            };
            json!({"summary": {"m.joined_member_count": count("join"),
                    "m.invited_member_count": count("invite")},
                "state": {"events": events}})
        };
        let wren = "@wren:beeper.com";
        let moss = "@moss:elsewhere.test";
        let mine = || member(&me, "join", None);
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch": "s1",
                "account_data": {"events": [{"type": "m.direct", "content": {
                    wren: ["!joined:mx.test", "!invited:mx.test", "!swapped:mx.test",
                        "!crowd:mx.test", "!asked:mx.test", "!uncounted:mx.test"],
                    moss: ["!named:mx.test"]}}]},
                "rooms": {"join": {
                    "!joined:mx.test": room(vec![mine(), member(wren, "join", None)]),
                    "!invited:mx.test": room(vec![mine(), member(wren, "invite", None)]),
                    // Wren brought Moss in and left: the list still names
                    // Wren, who is not who the chat is with.
                    "!swapped:mx.test": room(vec![
                        mine(), member(wren, "leave", None), member(moss, "join", None)]),
                    "!crowd:mx.test": room(vec![
                        mine(), member(wren, "join", None), member(moss, "join", None)]),
                    "!asked:mx.test": room(vec![
                        mine(), member(wren, "join", None), member(moss, "invite", None)]),
                    // The server has not said how many are in the room, and
                    // this account is not among the members known here, so
                    // they are not all of them.
                    "!uncounted:mx.test": {"state": {"events": [member(wren, "join", None)]}},
                    // Moss, under a name that reads like Wren's address: the
                    // ID is still Moss's own.
                    "!named:mx.test": room(vec![mine(), member(moss, "join", Some(wren))]),
                    // Two people, but not a chat this account listed.
                    "!unlisted:mx.test": room(vec![mine(), member(wren, "join", None)]),
                    // Room state calls it a direct chat; that is anyone's
                    // to write who may send state.
                    "!stated:mx.test": room(vec![mine(), member(wren, "join", None),
                        json!({"type": "m.bridge", "state_key": "x", "sender": wren, "event_id": "$b",
                            "origin_server_ts": 1, "content": {"protocol": {"id": "matrix"},
                                "com.beeper.room_type.v2": "dm"}})]),
                }, "invite": {
                    // The invitation says the chat is direct.
                    "!invite:mx.test": {"invite_state": {"events": [
                        {"type": "m.room.member", "state_key": me, "sender": wren,
                            "content": {"membership": "invite", "is_direct": true}},
                        {"type": "m.room.member", "state_key": wren, "sender": wren,
                            "content": {"membership": "join"}},
                    ]}},
                }}}),
            )
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        let mut member_of = std::collections::BTreeMap::new();
        for id in [
            "joined",
            "invited",
            "swapped",
            "crowd",
            "asked",
            "uncounted",
            "named",
            "unlisted",
            "stated",
            "invite",
        ] {
            let row = super::summarize(
                &loom.room(&format!("!{id}:mx.test")).unwrap(),
                &serde_json::Value::Null,
            )
            .await;
            member_of.insert(id, row.direct_member);
            if id == "swapped" {
                // Why the badge does not read `dm_user`: it still names
                // whoever `m.direct` does.
                assert_eq!(row.dm_user.as_deref(), Some("@wren:beeper.com"));
            }
        }
        let wren = Some(wren.to_owned());
        assert_eq!(
            member_of,
            [
                ("joined", wren.clone()),
                ("invited", wren),
                ("swapped", None),
                ("crowd", None),
                ("asked", None),
                ("uncounted", None),
                ("named", Some(moss.to_owned())),
                ("unlisted", None),
                ("stated", None),
                ("invite", None),
            ]
            .into_iter()
            .collect()
        );
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    /// Reactions follow the bridge's `com.beeper.room_features` (#35): Google
    /// Voice's omits `reaction`, Instagram's sets it; plain Matrix has none.
    async fn reactions_follow_room_features() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use serde_json::json;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = super::LoomClient::new(client.clone(), std::env::temp_dir());
        let me = client.user_id().unwrap().to_string();
        let room = |features: Option<serde_json::Value>| {
            let mut events = vec![
                json!({"type": "m.room.member", "state_key": me, "sender": me,
                "event_id": "$me", "origin_server_ts": 1, "content": {"membership": "join"}}),
            ];
            events.extend(features.map(|c| json!({"type": "com.beeper.room_features", "state_key": "",
                "sender": "@bot:beeper.local", "event_id": "$f", "origin_server_ts": 1, "content": c})));
            json!({"state": {"events": events}})
        };
        server.mock_sync().respond_with_code_and_json(200, json!({"next_batch": "s1", "rooms": {"join": {
            "!matrix:loom.test": room(None),
            "!gvoice:loom.test": room(Some(json!({"id": "x", "max_text_length": 1600, "delete_chat": true}))),
            "!ig:loom.test": room(Some(json!({"reaction": 2, "reaction_count": 1}))),
            "!dropped:loom.test": room(Some(json!({"reaction": -1}))),
        }}})).mount().await;
        client.sync_once(Default::default()).await.unwrap();
        let mut got = Vec::new();
        for id in [
            "!matrix:loom.test",
            "!gvoice:loom.test",
            "!ig:loom.test",
            "!dropped:loom.test",
        ] {
            got.push(
                super::summarize(&loom.room(id).unwrap(), &serde_json::Value::Null)
                    .await
                    .reactions,
            );
        }
        assert_eq!(got, [true, false, true, false]);
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    /// A room only you are in reads "Notes to self", as in Beeper, whatever
    /// it is named, and stays in Chats; a room everyone left keeps their
    /// names (#114).
    async fn rooms_only_you_are_in_are_notes_to_self() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use serde_json::json;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = super::LoomClient::new(client.clone(), std::env::temp_dir());
        let me = client.user_id().unwrap().to_string();
        let member = |id: &str, membership: &str, name: &str| {
            json!({"type": "m.room.member", "state_key": id,
            "sender": id, "event_id": format!("${id}{membership}"), "origin_server_ts": 1,
            "content": {"membership": membership, "displayname": name}})
        };
        let named = json!({"type": "m.room.name", "state_key": "", "sender": me, "event_id": "$n",
            "origin_server_ts": 1, "content": {"name": "Notes"}});
        let solo = |extra: Vec<serde_json::Value>| {
            let mut events = vec![member(&me, "join", "Me")];
            events.extend(extra);
            json!({"state": {"events": events}, "summary": {"m.joined_member_count": 1, "m.invited_member_count": 0}})
        };
        server.mock_sync().respond_with_code_and_json(200, json!({"next_batch": "s1", "rooms": {"join": {
            "!notes:loom.test": solo(vec![named]),
            "!blank:loom.test": solo(vec![]),
            "!left:loom.test": solo(vec![member("@alice:loom.test", "leave", "Alice Example")]),
        }}})).mount().await;
        client.sync_once(Default::default()).await.unwrap();
        let mut rows = std::collections::HashMap::new();
        for id in ["!notes:loom.test", "!blank:loom.test", "!left:loom.test"] {
            let r = super::summarize(&loom.room(id).unwrap(), &serde_json::Value::Null).await;
            rows.insert(id, (r.name, r.archived));
        }
        assert_eq!(
            rows["!notes:loom.test"],
            ("Notes to self".to_owned(), false)
        );
        assert_eq!(
            rows["!blank:loom.test"],
            ("Notes to self".to_owned(), false)
        );
        assert_eq!(rows["!left:loom.test"], ("Alice Example".to_owned(), true));
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    /// Anyone can say of themselves that they are a bot. A room made by
    /// somebody else is not this account's notes when they say so and leave:
    /// they may come back and read what was written there. Neither is one
    /// whose event claims another maker than the one who sent it.
    async fn a_room_somebody_made_and_left_is_not_notes_to_self() {
        use matrix_sdk::{ruma::RoomId, test_utils::mocks::MatrixMockServer};
        use serde_json::json;
        const ROBIN: &str = "@robin:loom.test";
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_string();
        let made = |by: &str, content: serde_json::Value| {
            let mut event = uncounted("m.room.create", "", content);
            event["sender"] = json!(by);
            event
        };
        let mut gone = uncounted("m.room.member", ROBIN, json!({"membership": "leave"}));
        gone["unsigned"] = json!({"prev_content":
            {"membership": "join", "com.beeper.bridge.is_bridge_bot": true}});
        let v11 = json!({"room_version": "11"});
        let old = json!({"room_version": "10", "creator": me});
        let both = json!({"room_version": "12", "additional_creators": [me]});
        // (room, who made it, with what, whether its notes)
        let cases = [
            ("own", &*me, &v11, true),
            ("trap", ROBIN, &v11, false),
            ("claimed", ROBIN, &old, false),
            ("shared", ROBIN, &both, false),
            ("unknown", "", &v11, false),
        ];
        let mut join = serde_json::Map::new();
        for (room, by, content, _) in &cases {
            let mine = uncounted("m.room.member", &me, json!({"membership": "join"}));
            let mut events = vec![mine, gone.clone()];
            // A server need not have told who made it.
            if !by.is_empty() {
                events.push(made(by, (*content).clone()));
            }
            for counted in [false, true] {
                let mut body = json!({"state": {"events": events}});
                if counted {
                    body["summary"] =
                        json!({"m.joined_member_count": 1, "m.invited_member_count": 0});
                }
                join.insert(format!("!{room}-{counted}:loom.test"), body);
            }
        }
        server
            .mock_sync()
            .respond_with_code_and_json(200, json!({"next_batch": "s1", "rooms": {"join": join}}))
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        for (room, .., notes) in cases {
            for counted in [false, true] {
                let id = RoomId::parse(format!("!{room}-{counted}:loom.test")).unwrap();
                let row = client.get_room(&id).unwrap();
                let row = super::summarize(&row, &serde_json::Value::Null).await;
                let says = row.name == super::NOTES_TO_SELF;
                assert_eq!(says, notes, "{id} is {}", row.name);
            }
        }
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    /// A group without an avatar shows its two most recently active people
    /// (Eli 12-05, as Beeper does), never this account or a bridge bot; a DM
    /// and a group with its own avatar show none.
    async fn groups_without_avatars_show_recent_faces() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use serde_json::json;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = super::LoomClient::new(client.clone(), std::env::temp_dir());
        let me = client.user_id().unwrap().to_string();
        let member = |id: &str, extra: serde_json::Value| {
            let mut content = json!({"membership": "join"});
            content
                .as_object_mut()
                .unwrap()
                .extend(extra.as_object().unwrap().clone());
            json!({"type": "m.room.member", "state_key": id, "sender": id, "event_id": format!("${id}"),
                "origin_server_ts": 1, "content": content})
        };
        let msg = |id: &str, from: &str, ts: u64| {
            json!({"type": "m.room.message", "sender": from, "event_id": id,
            "origin_server_ts": ts, "content": {"msgtype": "m.text", "body": "hi"}})
        };
        let people = |extra: Vec<serde_json::Value>| {
            let mut v = vec![
                member(&me, json!({})),
                member("@aaron:mx.test", json!({"displayname": "Aaron"})),
                member(
                    "@petra:mx.test",
                    json!({"displayname": "Petra", "avatar_url": "mxc://mx.test/petra"}),
                ),
                member("@ines:mx.test", json!({})),
                member(
                    "@bot:mx.test",
                    json!({"com.beeper.bridge.is_bridge_bot": true}),
                ),
            ];
            v.extend(extra);
            v
        };
        // Oldest to newest: Petra, the bot, Ines, then me; Aaron never speaks.
        let timeline = vec![
            msg("$1", "@petra:mx.test", 10),
            msg("$2", "@bot:mx.test", 20),
            msg("$3", "@ines:mx.test", 30),
            msg("$4", &me, 40),
        ];
        let room = |state: Vec<serde_json::Value>| {
            json!({"state": {"events": state},
            "timeline": {"events": timeline.clone()}})
        };
        let named = people(vec![
            json!({"type": "m.room.avatar", "state_key": "", "sender": &me, "event_id": "$av",
            "origin_server_ts": 1, "content": {"url": "mxc://mx.test/room"}}),
        ]);
        server.mock_sync().respond_with_code_and_json(200, json!({"next_batch": "s1",
            "account_data": {"events": [{"type": "m.direct", "content": {"@ines:mx.test": ["!dm:mx.test"]}}]},
            "rooms": {"join": {
                "!group:mx.test": room(people(vec![])),
                "!avatar:mx.test": room(named),
                "!dm:mx.test": room(vec![member(&me, json!({})), member("@ines:mx.test", json!({}))]),
            }}})).mount().await;
        client.sync_once(Default::default()).await.unwrap();
        let group = loom.room("!group:mx.test").unwrap();
        let (cache, _keep) = client
            .event_cache()
            .unwrap()
            .room(group.room_id())
            .await
            .unwrap();
        tokio::time::timeout(std::time::Duration::from_secs(5), async {
            while cache
                .events()
                .await
                .unwrap()
                .iter()
                .filter(|e| {
                    e.raw()
                        .get_field::<String>("event_id")
                        .ok()
                        .flatten()
                        .is_some_and(|id| id.len() == 2)
                })
                .count()
                < 4
            {
                tokio::task::yield_now().await;
            }
        })
        .await
        .unwrap();
        let faces = |id: &'static str| {
            let room = loom.room(id).unwrap();
            async move {
                super::summarize(&room, &serde_json::Value::Null)
                    .await
                    .faces
            }
        };
        let got = faces("!group:mx.test").await;
        assert_eq!(
            got.iter().map(|f| f.user_id.as_str()).collect::<Vec<_>>(),
            ["@ines:mx.test", "@petra:mx.test"]
        );
        assert_eq!(
            (got[0].name.as_str(), got[1].name.as_str()),
            ("ines", "Petra")
        );
        assert!(got[0].avatar.is_none() && got[1].avatar.is_some());
        assert!(
            faces("!avatar:mx.test").await.is_empty(),
            "the room's own avatar wins"
        );
        assert!(
            faces("!dm:mx.test").await.is_empty(),
            "a DM shows its partner"
        );
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    /// A bridge clears a chat's photo by writing an empty address. That is
    /// no photo, so the other person's own one shows (#118).
    async fn an_emptied_room_photo_gives_way_to_the_persons_own() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use serde_json::json;
        assert!(super::avatar_source("".into()).is_none());
        assert!(super::avatar_source("https://loom.test/face.png".into()).is_none());
        assert!(super::avatar_source("mxc://loom.test/face".into()).is_some());
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = super::LoomClient::new(client.clone(), std::env::temp_dir());
        let me = client.user_id().unwrap().to_string();
        let state = |kind: &str, key: &str, content: serde_json::Value| {
            json!({"type": kind, "state_key": key, "sender": key, "event_id": format!("${kind}{key}"),
                "origin_server_ts": 1, "content": content})
        };
        let room = |avatar: &str| {
            json!({"state": {"events": [
                state("m.room.member", &me, json!({"membership": "join"})),
                state("m.room.member", "@mira:mx.test", json!({"membership": "join",
                    "displayname": "Mira", "avatar_url": "mxc://mx.test/mira"})),
                json!({"type": "m.room.avatar", "state_key": "", "sender": &me, "event_id": "$av",
                    "origin_server_ts": 1, "content": {"url": avatar}}),
            ]}, "summary": {"m.heroes": ["@mira:mx.test"],
                "m.joined_member_count": 2, "m.invited_member_count": 0}})
        };
        server.mock_sync().respond_with_code_and_json(200, json!({"next_batch": "s1",
            "account_data": {"events": [{"type": "m.direct", "content": {"@mira:mx.test": ["!dm:mx.test"]}}]},
            "rooms": {"join": {
                "!dm:mx.test": room(""),
                "!pair:mx.test": room(""),
                "!own:mx.test": room("mxc://mx.test/room"),
            }}})).mount().await;
        client.sync_once(Default::default()).await.unwrap();
        for (id, photo) in [
            ("!dm:mx.test", "mxc://mx.test/mira"),
            ("!pair:mx.test", "mxc://mx.test/mira"),
            ("!own:mx.test", "mxc://mx.test/room"),
        ] {
            let row = super::summarize(&loom.room(id).unwrap(), &serde_json::Value::Null).await;
            assert!(row.avatar.is_some_and(|a| a.contains(photo)), "{id}");
        }
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    /// Synapse names no heroes, and gives no summary at all, unless a client
    /// loads members lazily, which Loom does not. A direct chat then takes
    /// its photo from the member events it was sent (#118).
    async fn a_direct_chat_without_heroes_takes_the_partners_photo() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use serde_json::json;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = super::LoomClient::new(client.clone(), std::env::temp_dir());
        let me = client.user_id().unwrap().to_string();
        let state = |kind: &str, key: &str, content: serde_json::Value| {
            json!({"type": kind, "state_key": key, "sender": &me, "event_id": format!("${kind}{key}"),
                "origin_server_ts": 1, "content": content})
        };
        let member = |id: &str, membership: &str, extra: serde_json::Value| {
            let mut content = json!({"membership": membership, "avatar_url": format!("mxc://mx.test/{}",
                id[1..].split(':').next().unwrap())});
            content
                .as_object_mut()
                .unwrap()
                .extend(extra.as_object().unwrap().clone());
            state("m.room.member", id, content)
        };
        let own = member(&me, "join", json!({}));
        let mira = member("@mira:mx.test", "join", json!({}));
        let ines = member("@ines:mx.test", "join", json!({}));
        let bot = member(
            "@bot:mx.test",
            "join",
            json!({"com.beeper.bridge.is_bridge_bot": true}),
        );
        let faceless = member("@mira:mx.test", "join", json!({"avatar_url": null}));
        let helper = member("@helper:mx.test", "join", json!({}));
        let helpers = state(
            "io.element.functional_members",
            "",
            json!({"service_members": ["@helper:mx.test"]}),
        );
        let photo = |url: &str| state("m.room.avatar", "", json!({"url": url}));
        let name = state("m.room.name", "", json!({"name": "Kitchen plans"}));
        let bridge = json!({"type": "m.bridge", "state_key": "wa", "sender": "@whatsappbot:mx.test",
            "event_id": "$b", "origin_server_ts": 1,
            "content": {"protocol": {"id": "whatsapp"}, "bridgebot": "@whatsappbot:mx.test"}});
        let bridgebot = member("@whatsappbot:mx.test", "join", json!({}));
        let two_heroes = json!({"m.heroes": ["@ines:mx.test", "@mira:mx.test"],
            "m.joined_member_count": 2, "m.invited_member_count": 1});
        // (room, state besides this account's own membership, summary, photo)
        let cases = [
            ("!plain", vec![mira.clone()], None, Some("mira")),
            ("!named", vec![mira.clone(), name], None, Some("mira")),
            (
                "!emptied",
                vec![mira.clone(), photo("")],
                None,
                Some("mira"),
            ),
            (
                "!own",
                vec![mira.clone(), photo("mxc://mx.test/room")],
                None,
                Some("room"),
            ),
            ("!bot", vec![bot.clone(), mira.clone()], None, Some("mira")),
            (
                "!helped",
                vec![helper, helpers, mira.clone()],
                None,
                Some("mira"),
            ),
            // The bridge names its bot, which does not call itself one.
            (
                "!bridged",
                vec![bridge, bridgebot, mira.clone()],
                None,
                Some("mira"),
            ),
            ("!faceless", vec![bot, faceless], None, None),
            ("!three", vec![ines.clone(), mira.clone()], None, None),
            (
                "!heroes",
                vec![ines.clone(), mira.clone()],
                Some(two_heroes.clone()),
                None,
            ),
            // Only who has joined: an invitation's photo is the inviter's word.
            (
                "!asked",
                vec![member("@ines:mx.test", "invite", json!({})), mira.clone()],
                Some(two_heroes),
                Some("mira"),
            ),
        ];
        let rooms: serde_json::Map<_, _> = cases
            .iter()
            .map(|(id, events, summary, _)| {
                let mut all = vec![own.clone()];
                all.extend(events.iter().cloned());
                let mut room = json!({"state": {"events": all}});
                if let Some(summary) = summary {
                    room["summary"] = summary.clone();
                }
                (format!("{id}:mx.test"), room)
            })
            .collect();
        let ids: Vec<_> = rooms.keys().cloned().collect();
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch": "s1",
                    "account_data": {"events": [
                        {"type": "m.direct", "content": {"@mira:mx.test": ids}}]},
                    "rooms": {"join": rooms}}),
            )
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        for (id, _, _, photo) in cases {
            let room = loom.room(&format!("{id}:mx.test")).unwrap();
            let row = super::summarize(&room, &serde_json::Value::Null).await;
            // A server that sends no count has sent everyone: a group.
            assert_eq!(row.is_direct, id != "!three", "{id}");
            let shown = photo.map(|p| format!(r#"{{"url":"mxc://mx.test/{p}"}}"#));
            assert_eq!(row.avatar, shown, "{id}");
        }
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    /// A two-person room outside m.direct without its own avatar shows the
    /// other person's photo, as Element does (#118); a bridge bot doesn't
    /// count, and a room with two other people shows none.
    async fn two_person_rooms_take_the_other_persons_photo() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use serde_json::json;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = super::LoomClient::new(client.clone(), std::env::temp_dir());
        let me = client.user_id().unwrap().to_string();
        let member = |id: &str, extra: serde_json::Value| {
            let mut content = json!({"membership": "join"});
            content
                .as_object_mut()
                .unwrap()
                .extend(extra.as_object().unwrap().clone());
            json!({"type": "m.room.member", "state_key": id, "sender": id, "event_id": format!("${id}"),
                "origin_server_ts": 1, "content": content})
        };
        let cat = member(
            "@petalcat:mx.test",
            json!({"avatar_url": "mxc://mx.test/cat"}),
        );
        let bot = member(
            "@bot:mx.test",
            json!({"com.beeper.bridge.is_bridge_bot": true, "avatar_url": "mxc://mx.test/bot"}),
        );
        let ines = member("@ines:mx.test", json!({"avatar_url": "mxc://mx.test/ines"}));
        let room = |events: Vec<serde_json::Value>| json!({"state": {"events": events}});
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch": "s1", "rooms": {"join": {
                    "!pair:mx.test": room(vec![member(&me, json!({})), cat.clone()]),
                    "!bridged:mx.test": room(vec![member(&me, json!({})), cat.clone(), bot]),
                    "!three:mx.test": room(vec![member(&me, json!({})), cat, ines]),
                }}}),
            )
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        let mut avatar = std::collections::HashMap::new();
        for id in ["!pair:mx.test", "!bridged:mx.test", "!three:mx.test"] {
            let r = super::summarize(&loom.room(id).unwrap(), &serde_json::Value::Null).await;
            assert!(!r.is_direct, "{id} is not in m.direct");
            avatar.insert(
                id,
                r.avatar.is_some_and(|a| a.contains("mxc://mx.test/cat")),
            );
        }
        assert!(avatar["!pair:mx.test"]);
        assert!(
            avatar["!bridged:mx.test"],
            "the bridge bot is not the other person"
        );
        assert!(!avatar["!three:mx.test"]);
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    /// #414: every bridge has users on `beeper.local`, so a bridge event says
    /// who runs the bridge only when that bridge's own bot or one of its own
    /// ghosts sent it, and the bot is in the room.
    async fn only_a_bridge_itself_says_who_runs_it() {
        use matrix_sdk::{ruma::RoomId, test_utils::mocks::MatrixMockServer};
        use serde_json::json;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_string();
        const BOT: &str = "@sh-plainbot:beeper.local";
        let accounts = json!({"bridges": {
            "sh-plain": {"bridgeState": {"isSelfHosted": true}},
            "whatsapp": {},
        }});
        let member = |user: &str, membership: &str| {
            json!({"type": "m.room.member", "state_key": user, "sender": user,
                "event_id": format!("$m{user}"), "origin_server_ts": 1,
                "content": {"membership": membership}})
        };
        // (room, sender, the bot's membership, host)
        let cases = [
            ("!bot:beeper.local", BOT, Some("join"), Some("self")),
            (
                "!ghost:beeper.local",
                "@sh-plain_1:beeper.local",
                Some("join"),
                Some("self"),
            ),
            // A ghost of a different bridge, and ones whose names only
            // begin like this bridge's.
            (
                "!other:beeper.local",
                "@sh-other_1:beeper.local",
                Some("join"),
                None,
            ),
            (
                "!longer:beeper.local",
                "@sh-plain2_1:beeper.local",
                Some("join"),
                None,
            ),
            (
                "!bare:beeper.local",
                "@sh-plain:beeper.local",
                Some("join"),
                None,
            ),
            (
                "!botlike:beeper.local",
                "@sh-plainbot2:beeper.local",
                Some("join"),
                None,
            ),
            // This bridge's names on another server.
            (
                "!elsewhere:beeper.local",
                "@sh-plain_1:evil.test",
                Some("join"),
                None,
            ),
            // The bot is not in the room, or nothing says whether it is.
            (
                "!left:beeper.local",
                "@sh-plain_1:beeper.local",
                Some("leave"),
                None,
            ),
            (
                "!asked:beeper.local",
                "@sh-plain_1:beeper.local",
                Some("invite"),
                None,
            ),
            (
                "!unknown:beeper.local",
                "@sh-plain_1:beeper.local",
                None,
                None,
            ),
        ];
        let mut rooms = json!({});
        for (room, sender, bot, _) in cases {
            let mut events = vec![member(&me, "join")];
            if sender != BOT {
                events.push(member(sender, "join"));
            }
            events.extend(bot.map(|membership| member(BOT, membership)));
            events.push(
                json!({"type": "m.bridge", "state_key": "x", "sender": sender,
                "event_id": "$portal", "origin_server_ts": 1,
                "content": {"protocol": {"id": "signal"}, "com.beeper.bridge_name": "sh-plain",
                    "bridgebot": BOT}}),
            );
            rooms[room] = json!({"state": {"events": events}});
        }
        server
            .mock_sync()
            .respond_with_code_and_json(200, json!({"next_batch": "s1", "rooms": {"join": rooms},
                "account_data": {"events": [{"type": "com.beeper.bridge_state", "content": accounts}]}}))
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        for (id, _, _, host) in cases {
            let room = client.get_room(&RoomId::parse(id).unwrap()).unwrap();
            assert_eq!(
                super::summarize(&room, &accounts)
                    .await
                    .bridge_host
                    .as_deref(),
                host,
                "{id}"
            );
            // Who in it is the bridge's rests on the same, and is the bridge
            // itself: every bridge this account has is on that server.
            let joined = [me.as_str(), BOT, "@whatsappbot:beeper.local"]
                .map(|user| matrix_sdk::ruma::UserId::parse(user).unwrap());
            let people = super::bridge_people(&room, &joined).await.unwrap();
            let id = |user: &str| matrix_sdk::ruma::UserId::parse(user).unwrap();
            for (user, own) in [
                (BOT, true),
                ("@sh-plain_7:beeper.local", true),
                ("@sh-plainer_7:beeper.local", false),
                ("@sh-plain_7:far.test", false),
                ("@whatsappbot:beeper.local", false),
                ("@whatsapp_7:beeper.local", false),
                ("@quill:beeper.local", false),
            ] {
                assert_eq!(
                    people.has(&id(user)),
                    own && host.is_some(),
                    "{user} in {}",
                    room.room_id()
                );
            }
        }
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    /// #414: whoever makes a room picks its ID, and anyone can read which
    /// bridges an account runs off its other rooms. So an ID shaped like an
    /// on-device bridge's earns "a bridge you run" only with what a stranger
    /// cannot write: this account made the room, or it was made on that very
    /// server and this account's own bridge state names its bridge account.
    async fn a_local_bridge_is_one_this_account_names_and_that_made_the_room() {
        use matrix_sdk::{ruma::RoomId, test_utils::mocks::MatrixMockServer};
        use serde_json::json;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_string();
        let member = |user: &str| {
            json!({"type": "m.room.member", "state_key": user, "sender": user,
                "event_id": format!("$m{user}"), "origin_server_ts": 1,
                "content": {"membership": "join"}})
        };
        let state = |creator: &str, extra: Vec<serde_json::Value>| {
            let mut events = vec![
                json!({"type": "m.room.create", "state_key": "", "sender": creator,
                    "event_id": format!("$create{creator}"), "origin_server_ts": 1,
                    "content": {"room_version": "11"}}),
                member(&me),
                member(creator),
                json!({"type": "m.room.encryption", "state_key": "", "sender": creator,
                    "event_id": format!("$enc{creator}"), "origin_server_ts": 1,
                    "content": {"algorithm": "m.megolm.v1.aes-sha2"}}),
            ];
            events.extend(extra);
            json!({"summary": {"m.joined_member_count": 2}, "state": {"events": events}})
        };
        let bridge = |sender: &str| {
            json!({"type": "m.bridge", "state_key": "k", "sender": sender,
                "event_id": format!("$bridge{sender}"), "origin_server_ts": 1,
                "content": {"protocol": {"id": "signal"}, "bridgebot": sender}})
        };
        const MINE: &str = "ba_x.local-signal.localhost";
        const THEIRS: &str = "ba_other.local-signal.localhost";
        let mine = format!("@signalbot:{MINE}");
        let theirs = format!("@signalbot:{THEIRS}");
        // What an invitation says about a room is the inviter's word alone.
        let stripped = |kind: &str, key: &str, content: serde_json::Value| json!({"type": kind, "state_key": key, "sender": mine, "content": content});
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch": "s1", "rooms": {
                    "join": {
                        // The shape alone, made by a stranger.
                        format!("!stranger:{MINE}"): state("@mallory:evil.test", vec![]),
                        // And one of its members claims another network.
                        format!("!claims:{MINE}"): state("@mallory:evil.test", vec![
                            json!({"type": "m.bridge", "state_key": "k", "sender": "@mallory:evil.test",
                                "event_id": "$claims", "origin_server_ts": 1,
                                "content": {"protocol": {"id": "whatsapp"}}})]),
                        // Made as this account, as Beeper's app does.
                        format!("!app:{MINE}"): json!({"state": {"events": [
                            {"type": "m.room.create", "state_key": "", "sender": me, "event_id": "$app",
                                "origin_server_ts": 1, "content": {"room_version": "11"}},
                            member(&me)]}}),
                        // This account's own on-device bridge made it.
                        format!("!own:{MINE}"): state(&mine, vec![]),
                        // And someone in it gives it a label and a mark.
                        format!("!dressed:{MINE}"): state(&mine, vec![
                            json!({"type": "m.bridge", "state_key": "k", "sender": "@mallory:evil.test",
                                "event_id": "$dressed", "origin_server_ts": 1,
                                "content": {"protocol": {"id": "whatsapp", "displayname": "Verified",
                                    "avatar_url": "mxc://evil.test/mark"}}})]),
                        // Someone in it calls themselves a bridge bot.
                        format!("!posing:{MINE}"): json!({"summary": {"m.joined_member_count": 2}, "state": {"events": [
                            {"type": "m.room.create", "state_key": "", "sender": mine, "event_id": "$made",
                                "origin_server_ts": 1, "content": {"room_version": "11"}},
                            member(&me),
                            {"type": "m.room.member", "state_key": "@mallory:evil.test", "sender": "@mallory:evil.test",
                                "event_id": "$posing", "origin_server_ts": 1,
                                "content": {"membership": "join", "com.beeper.bridge.is_bridge_bot": true}}]}}),
                        // Someone else's on-device bridge made it.
                        format!("!other:{THEIRS}"): state(&theirs, vec![]),
                        // A bridge event from each, in rooms with plain IDs.
                        "!says-own:beeper.local": state(&mine, vec![bridge(&mine)]),
                        "!says-other:beeper.local": state(&theirs, vec![bridge(&theirs)]),
                    },
                    "invite": {format!("!invite:{MINE}"): {"invite_state": {"events": [
                        stripped("m.room.create", "", json!({"room_version": "11"})),
                        stripped("m.room.member", &me, json!({"membership": "invite"})),
                        stripped("m.room.encryption", "", json!({"algorithm": "m.megolm.v1.aes-sha2"})),
                        stripped("m.bridge", "k", json!({"protocol": {"id": "signal"}, "bridgebot": mine})),
                    ]}}},
                }}),
            )
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        let read = async |id: &str, accounts: &serde_json::Value| {
            let room = client.get_room(&RoomId::parse(id).unwrap()).unwrap();
            let row = super::summarize(&room, accounts).await;
            (row.network, row.bridge_host)
        };
        // Named after the network its ID claims, and nobody vouches for it.
        let claimed = ("signal".to_owned(), None);
        let local = ("signal".to_owned(), Some("local".to_owned()));
        // This account runs an on-device Signal bridge whose account is `x`.
        let named = json!({"bridges": {"local-signal": {
            "remoteState": {"ba_x": {"remote_id": "ba_x"}}}}});
        assert_eq!(read(&format!("!own:{MINE}"), &named).await, local);
        assert_eq!(read("!says-own:beeper.local", &named).await, local);
        let dressed = client
            .get_room(&RoomId::parse(format!("!dressed:{MINE}")).unwrap())
            .unwrap();
        let row = super::summarize(&dressed, &named).await;
        assert_eq!(
            (
                row.network.as_str(),
                row.bridge_host.as_deref(),
                row.bridge_name,
                row.bridge_icon
            ),
            ("signal", Some("local"), None, None)
        );
        // A chat with a bot is the bot's to vouch for, not its room's: this
        // one is nobody's bridge bot, whoever made the room.
        assert_eq!(read(&format!("!posing:{MINE}"), &named).await.1, None);
        // A stranger made the room, though the account does run the bridge
        // its ID names.
        assert_eq!(read(&format!("!stranger:{MINE}"), &named).await, claimed);
        assert_eq!(read(&format!("!claims:{MINE}"), &named).await, claimed);
        // Someone else's bridge account, on a server of the same shape.
        assert_eq!(read(&format!("!other:{THEIRS}"), &named).await, claimed);
        assert_eq!(
            read("!says-other:beeper.local", &named).await,
            ("signal".to_owned(), None)
        );
        // An invitation's state is whatever the inviter sent.
        assert_eq!(
            read(&format!("!invite:{MINE}"), &named).await.1,
            None,
            "an invitation says who runs its bridge"
        );
        // The bridge made the room, but the account's own state does not
        // name its account: not loaded, no bridges, the bridge listed with
        // no account, another account, and another network's.
        for accounts in [
            json!(null),
            json!({"bridges": {}}),
            json!({"bridges": {"local-signal": {}}}),
            json!({"bridges": {"local-signal": {"remoteState": {"ba_y": {}}}}}),
            json!({"bridges": {"local-gvoice": {"remoteState": {"ba_x": {}}}, "signal": {}}}),
        ] {
            assert_eq!(
                read(&format!("!app:{MINE}"), &accounts).await,
                local,
                "{accounts}"
            );
            assert_eq!(
                read(&format!("!own:{MINE}"), &accounts).await,
                claimed,
                "{accounts}"
            );
            assert_eq!(
                read("!says-own:beeper.local", &accounts).await.1,
                None,
                "{accounts}"
            );
        }
        // Beeper's own name for the account, as a bridge's key.
        let keyed = json!({"bridges": {"local-signal_ba_x": {}}});
        assert_eq!(read(&format!("!own:{MINE}"), &keyed).await, local);
    }

    #[test]
    fn local_bridge_rooms_are_named_by_their_server() {
        use matrix_sdk::ruma::RoomId;
        let local =
            |id: &str| super::local_bridge(&RoomId::parse(id).unwrap()).map(ToOwned::to_owned);
        assert_eq!(
            local("!aB3x:ba_8f2e19c.local-gvoice.localhost").as_deref(),
            Some("gvoice")
        );
        assert_eq!(
            local("!aB3x:ba_8f2e19c.local-whatsapp.localhost").as_deref(),
            Some("whatsapp")
        );
        // Cloud bridges, normal servers and near misses are not local.
        for id in [
            "!aB3x:beeper.local",
            "!aB3x:beeper.com",
            "!aB3x:matrix.example.org",
            "!aB3x:local-gvoice.localhost",
            "!aB3x:ba_8f2e19c.local-gvoice.localhost.evil.org",
            "!aB3x:ba_.local-gvoice.localhost",
            "!aB3x:ba_8f2e19c.local-.localhost",
            "!aB3x:ba_8f2e19c.cloud-gvoice.localhost",
        ] {
            assert_eq!(local(id), None, "{id}");
        }
    }

    #[test]
    fn reply_fallbacks_are_stripped() {
        use super::strip_reply_fallback as strip;
        // mautrix-go's fallback (Beeper's bridges), with a multi-line original.
        assert_eq!(
            strip(
                "> <@whatsapp_1555:beeper.local> Are we still on for\n> dinner at 7?\n\nYes! See you there"
            ),
            "Yes! See you there"
        );
        // Bare `>` on a blank quoted line, and no sender mention: the SDK
        // leaves both of these in the body.
        assert_eq!(
            strip("> <@imessage_x:beeper.local> first\n>\n> second\n\nok"),
            "ok"
        );
        assert_eq!(strip("> In reply to Sam\n\nsure"), "sure");
        // Not a fallback: no blank line after the quote, or nothing after it.
        assert_eq!(
            strip("> quoting a poem\nand my take"),
            "> quoting a poem\nand my take"
        );
        assert_eq!(strip("> only a quote"), "> only a quote");
        assert_eq!(strip("plain"), "plain");
    }

    /// Beeper keeps pin order in `com.beeper.favourites_order` (shape from
    /// Eli's account, 12-06): it orders the pinned rooms, it does not pick
    /// them. Ten listed IDs, six pinned rooms: six ordered pins.
    #[test]
    fn favourites_order_orders_pins_without_choosing_them() {
        use serde_json::json;
        let row = |id: &str, favourite: bool, tag: Option<f64>| super::RoomSummary {
            id: id.to_owned(),
            favourite,
            pin_order: tag,
            ..Default::default()
        };
        let gv = "!Pin7:ba_K47WAKEPuijlgFx2I5_Eggcv41Y.local-gvoice.localhost";
        let rooms = || {
            vec![
                row("!lRMD:beeper.local", true, Some(0.9)),
                row("!eoZ4:beeper.local", true, None),
                row("!2zKE:beeper.local", false, None), // listed, no longer pinned
                row(gv, true, None),
                row("!SuTttEVQceZrHCCAnl:matrix.example.org", true, Some(0.1)),
                row("!wzghhFnoUrExHPpHuz:beeper.com", true, None),
                row("!new:beeper.local", true, Some(0.05)), // pinned, not listed yet
                row("!plain:beeper.local", false, Some(0.3)),
            ]
        };
        let order = json!({"Inbox": ["!wzghhFnoUrExHPpHuz:beeper.com", "!left:beeper.local", gv,
            "!2zKE:beeper.local", "!SuTttEVQceZrHCCAnl:matrix.example.org", "!gone:matrix.example.org",
            "!eoZ4:beeper.local", "!unknown:beeper.com", "!lRMD:beeper.local", "!old:beeper.local"]});
        let mut rows = rooms();
        super::apply_favourites_order(&mut rows, Some(&order));
        let mut pins: Vec<_> = rows
            .iter()
            .filter(|r| r.favourite)
            .map(|r| (r.pin_order, r.id.as_str()))
            .collect();
        pins.sort_by(|a, b| {
            a.0.unwrap_or(f64::INFINITY)
                .total_cmp(&b.0.unwrap_or(f64::INFINITY))
        });
        assert_eq!(
            pins,
            [
                (Some(0.0), "!wzghhFnoUrExHPpHuz:beeper.com"),
                (Some(2.0), gv),
                (Some(4.0), "!SuTttEVQceZrHCCAnl:matrix.example.org"),
                (Some(6.0), "!eoZ4:beeper.local"),
                (Some(8.0), "!lRMD:beeper.local"),
                // Its tag order (0.05) no longer counts: Beeper's list wins.
                (None, "!new:beeper.local"),
            ]
        );
        // Without the event, the m.favourite tag order stays (#174).
        let mut rows = rooms();
        super::apply_favourites_order(&mut rows, None);
        assert_eq!(rows[0].pin_order, Some(0.9));
        assert_eq!(rows[6].pin_order, Some(0.05));
    }

    #[test]
    fn archive_lasts_until_new_activity() {
        use serde_json::json;
        let done = json!({"at_order": 893609165, "at_ts": 2000, "updated_ts": 2000});
        assert!(super::is_archived(&done, Some(2000)));
        assert!(super::is_archived(&done, None));
        // A message after archiving brings the chat back, as in Beeper.
        assert!(!super::is_archived(&done, Some(2001)));
        // Beeper unarchives by writing at_order 0 with a fresh at_ts.
        assert!(!super::is_archived(
            &json!({"at_order": 0, "at_ts": 9000}),
            Some(1000)
        ));
        assert!(!super::is_archived(&json!({}), Some(1000)));
    }

    #[test]
    fn a_picked_room_mention_calls_on_everyone() {
        use matrix_sdk::ruma::events::room::message::MessageType;
        for formatting in [true, false] {
            let sent = super::text_message(
                "[@room](https://matrix.to/#/@room) lunch, [Alice](https://matrix.to/#/@alice:x.org)?",
                formatting,
                true,
            );
            let mentions = sent.mentions.as_ref().unwrap();
            assert!(mentions.room);
            assert_eq!(mentions.user_ids.len(), 1);
            let MessageType::Text(t) = &sent.msgtype else {
                panic!("not text")
            };
            assert_eq!(t.body, "@room lunch, Alice?");
            if let Some(html) = &t.formatted {
                assert!(html.body.contains("@room lunch"), "{}", html.body);
                assert!(!html.body.contains("/#/@room"), "{}", html.body);
            }
        }
        // Typing the words calls on no one.
        assert!(
            super::text_message("@room lunch", true, true)
                .mentions
                .is_none()
        );
    }

    #[test]
    fn a_room_link_calls_on_no_one_where_the_room_does_not_allow_it() {
        use matrix_sdk::ruma::events::room::message::MessageType;
        // The link can be typed by hand anywhere, so the picker is no gate.
        let sent = super::text_message(
            "[everyone](https://matrix.to/#/@room) lunch, [Alice](https://matrix.to/#/@alice:x.org)?",
            true,
            false,
        );
        // Alice is still named; the room is not.
        let mentions = sent.mentions.as_ref().unwrap();
        assert!(!mentions.room);
        assert_eq!(mentions.user_ids.len(), 1);
        let MessageType::Text(t) = &sent.msgtype else {
            panic!("not text")
        };
        assert_eq!(t.body, "@room lunch, Alice?");
        // With no one else named there is no m.mentions at all.
        let alone = super::text_message("[x](https://matrix.to/#/@room) lunch", true, false);
        assert!(alone.mentions.is_none());
        let MessageType::Text(t) = &alone.msgtype else {
            panic!("not text")
        };
        assert_eq!(t.body, "@room lunch");
    }

    #[test]
    fn a_room_mention_calls_on_you_only_when_the_push_rules_say_so() {
        use matrix_sdk::ruma::{events::Mentions, user_id};
        let me = user_id!("@me:x.org");
        let mut room = Mentions::new();
        room.room = true;
        // From a sender the room does not let notify everyone, no push rule
        // matches, so the message is ordinary, as it is in Element.
        assert!(!super::calls_on_me(false, Some(&room), Some(me)));
        // From one who may, the rules highlight it.
        assert!(super::calls_on_me(true, Some(&room), Some(me)));
        // Being named yourself needs nobody's permission.
        let named = Mentions::with_user_ids([me.to_owned()]);
        assert!(super::calls_on_me(false, Some(&named), Some(me)));
        let other = Mentions::with_user_ids([user_id!("@noor:x.org").to_owned()]);
        assert!(!super::calls_on_me(false, Some(&other), Some(me)));
        assert!(!super::calls_on_me(false, None, Some(me)));
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    /// #239: `m.mentions.room` is anyone's to set, so a timeline marks it as
    /// calling on this account only from a sender the room's power levels
    /// let notify everyone. A room whose power levels aren't known lets no
    /// one.
    async fn a_room_mention_in_a_timeline_needs_the_senders_power() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use serde_json::json;
        use std::time::Duration;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_string();
        let (ava, noor) = ("@ava:loom.test", "@noor:loom.test");
        let member = |user: &str| {
            json!({"type": "m.room.member", "state_key": user, "sender": user,
            "event_id": format!("$join{user}"), "origin_server_ts": 1,
            "content": {"membership": "join"}})
        };
        let msg = |id: &str, sender: &str, ts: u64, mentions: serde_json::Value| {
            json!({"type": "m.room.message", "event_id": id, "sender": sender,
            "origin_server_ts": ts,
            "content": {"msgtype": "m.text", "body": "@room lunch", "m.mentions": mentions}})
        };
        let levels = json!({"type": "m.room.power_levels", "state_key": "", "sender": noor,
            "event_id": "$levels", "origin_server_ts": 1,
            "content": {"users": {noor: 50}, "users_default": 0,
                "notifications": {"room": 50}}});
        // Power levels are read against the room's creation, as in any real
        // room; the second room has neither, so its levels can't be known.
        let create = json!({"type": "m.room.create", "state_key": "", "sender": "@host:loom.test",
            "event_id": "$create", "origin_server_ts": 1,
            "content": {"room_version": "11"}});
        let members = || vec![member(&me), member(ava), member(noor)];
        let mut known = vec![create];
        known.extend(members());
        known.push(levels);
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch": "s1", "rooms": {"join": {
                    "!levels:loom.test": {"state": {"events": known}, "timeline": {"events": [
                        msg("$low", ava, 10, json!({"room": true})),
                        msg("$allowed", noor, 20, json!({"room": true})),
                        msg("$named", ava, 30, json!({"user_ids": [me]})),
                        msg("$plain", noor, 40, json!({})),
                    ]}},
                    "!unknown:loom.test": {"state": {"events": members()}, "timeline": {"events": [
                        msg("$nolevels", noor, 10, json!({"room": true})),
                    ]}},
                }}}),
            )
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        let loom = super::LoomClient::new(client, std::env::temp_dir());
        let marked = async |room: &str, count: usize| {
            let stop = super::SubscriptionStop::default();
            let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
            loom.subscribe_timeline_until(room, stop.clone(), move |items| tx.send(items).is_ok())
                .await
                .unwrap();
            let mut got = Vec::new();
            while let Ok(Some(items)) =
                tokio::time::timeout(Duration::from_secs(5), rx.recv()).await
            {
                got = items
                    .into_iter()
                    .filter(|e| e.kind == "text")
                    .map(|e| (e.event_id.unwrap_or_default(), e.mentions_me))
                    .collect();
                if got.len() == count {
                    break;
                }
            }
            stop.cancel();
            got
        };
        let with_levels = marked("!levels:loom.test", 4).await;
        let without = marked("!unknown:loom.test", 1).await;
        loom.stop().await;
        assert_eq!(
            with_levels,
            vec![
                ("$low".to_owned(), false),
                ("$allowed".to_owned(), true),
                ("$named".to_owned(), true),
                ("$plain".to_owned(), false),
            ]
        );
        assert_eq!(without, vec![("$nolevels".to_owned(), false)]);
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    /// #239: a mention pill is named from here, so it takes in this account,
    /// says the Matrix ID of whoever has no name, and never takes a name
    /// someone else wrote for a person.
    async fn room_people_are_named_as_they_named_themselves() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use serde_json::json;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_string();
        let (ava, noor, theo) = ("@ava:loom.test", "@noor:loom.test", "@theo:loom.test");
        let member = |user: &str, sender: &str, content: serde_json::Value| {
            json!({"type": "m.room.member", "state_key": user, "sender": sender,
            "event_id": format!("$member{user}"), "origin_server_ts": 1, "content": content})
        };
        let events = json!([
            member(
                &me,
                &me,
                json!({"membership": "join", "displayname": "Tavi"})
            ),
            member(
                ava,
                ava,
                json!({"membership": "join", "displayname": "Ava Quill"})
            ),
            member(noor, noor, json!({"membership": "join"})),
            // A name that would turn the words after it around, one with
            // nothing to see in it, and one that would fill the screen.
            member(
                "@mallory:loom.test",
                "@mallory:loom.test",
                json!({"membership": "join", "displayname": "A\u{202e}va\u{200b}\u{0} Quill"})
            ),
            member(
                "@blank:loom.test",
                "@blank:loom.test",
                json!({"membership": "join", "displayname": "\u{3164}\u{200d}"})
            ),
            member(
                "@long:loom.test",
                "@long:loom.test",
                json!({"membership": "join", "displayname": "x".repeat(5000)})
            ),
            // Removed by Noor, who put another name on it.
            member(
                theo,
                noor,
                json!({"membership": "leave", "displayname": "Ava Quill"})
            ),
        ]);
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch": "s1", "rooms": {"join": {"!group:loom.test": {
                    "state": {"events": events}, "timeline": {"events": []}}}}}),
            )
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        let loom = super::LoomClient::new(client, std::env::temp_dir());
        // The server doesn't answer for the member list: what is known stands.
        let people = loom.room_people("!group:loom.test").await.unwrap();
        loom.stop().await;
        let mut names: Vec<_> = people.into_iter().map(|p| (p.user_id, p.name)).collect();
        names.sort();
        let mut expected = vec![
            (me, "Tavi".to_owned()),
            (ava.to_owned(), "Ava Quill".to_owned()),
            (noor.to_owned(), noor.to_owned()),
            ("@mallory:loom.test".to_owned(), "Ava Quill".to_owned()),
            ("@blank:loom.test".to_owned(), "@blank:loom.test".to_owned()),
            (
                "@long:loom.test".to_owned(),
                format!("{}\u{2026}", "x".repeat(60)),
            ),
        ];
        expected.sort();
        assert_eq!(names, expected);
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    /// A name is whatever its owner typed. Wherever the core gives one out,
    /// it draws as what it says, and one with nothing to see is no name.
    async fn a_persons_name_is_cleaned_wherever_it_is_given_out() {
        use matrix_sdk::{ruma::RoomId, test_utils::mocks::MatrixMockServer};
        use serde_json::{Value, json};
        use std::time::Duration;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_string();
        let (robin, blank) = ("@robin:loom.test", "@blank:loom.test");
        let turned = "Ro\u{202e}b\u{200b}in";
        let member = |user: &str, membership: &str, name: &str| {
            json!({"type": "m.room.member", "state_key": user, "sender": user,
                "event_id": format!("${membership}{user}"), "origin_server_ts": 1,
                "content": {"membership": membership, "displayname": name}})
        };
        let text = |id: &str, user: &str, ts: u64, reply: Option<&str>| {
            let mut content = json!({"msgtype": "m.text", "body": "hi"});
            if let Some(to) = reply {
                content["m.relates_to"] = json!({"m.in_reply_to": {"event_id": to}});
            }
            json!({"type": "m.room.message", "sender": user, "event_id": id,
                "origin_server_ts": ts, "content": content})
        };
        let mut renamed = member(blank, "join", "\u{3164}");
        renamed["event_id"] = json!("$renamed");
        renamed["origin_server_ts"] = json!(30);
        renamed["unsigned"] =
            json!({"prev_content": {"membership": "join", "displayname": "Bl\u{202e}an"}});
        let with = |others: &[&str], state: Vec<Value>| {
            json!({"state": {"events": state}, "timeline": {"events": []},
                "summary": {"m.heroes": others, "m.joined_member_count": others.len() + 1,
                    "m.invited_member_count": 0}})
        };
        let mut group = with(
            &[robin, blank],
            vec![
                member(&me, "join", "Me"),
                member(robin, "join", turned),
                member(blank, "join", "Blan"),
            ],
        );
        group["timeline"]["events"] = json!([
            text("$first", robin, 10, None),
            text("$second", robin, 20, Some("$first")),
            renamed.clone(),
            text("$third", blank, 40, None),
        ]);
        let space = "!space:loom.test";
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch": "s1", "rooms": {"join": {
                    "!group:loom.test": group,
                    "!robin:loom.test": with(&[robin], vec![
                        member(&me, "join", "Me"), member(robin, "join", turned)]),
                    "!blank:loom.test": with(&[blank], vec![
                        member(&me, "join", "Me"), member(blank, "join", "\u{3164}")]),
                    "!left:loom.test": with(&[], vec![
                        member(&me, "join", "Me"), member(robin, "leave", turned),
                        member(blank, "leave", "\u{3164}")]),
                    space: {"state": {"events": [
                        {"type": "m.room.create", "state_key": "", "sender": robin,
                            "event_id": "$create", "origin_server_ts": 1,
                            "content": {"type": "m.space", "room_version": "10"}},
                        member(&me, "join", "Me"),
                        {"type": "m.room.name", "state_key": "", "sender": robin,
                            "event_id": "$named", "origin_server_ts": 1,
                            "content": {"name": "Ho\u{202e}use\u{200b}"}},
                        {"type": "m.space.child", "state_key": "!group:loom.test",
                            "sender": robin, "event_id": "$child", "origin_server_ts": 1,
                            "content": {"via": ["loom.test"]}},
                    ]}},
                }}}),
            )
            .mount()
            .await;
        // The whole member list, asked for once by the @ picker.
        wiremock::Mock::given(wiremock::matchers::method("GET"))
            .and(wiremock::matchers::path_regex(r".*/rooms/.*/members$"))
            .respond_with(wiremock::ResponseTemplate::new(200).set_body_json(json!({
                "chunk": [member(&me, "join", "Me"), member(robin, "join", turned), renamed]})))
            .mount(server.server())
            .await;
        client.sync_once(Default::default()).await.unwrap();
        let loom = super::LoomClient::new(client.clone(), std::env::temp_dir());
        let group = "!group:loom.test";

        // The @ picker, which goes by the localpart without a name.
        let people = loom.mention_candidates(group).await.unwrap();
        let names: Vec<_> = people.iter().map(|p| p.name.as_str()).collect();
        assert_eq!(names, ["blank", "Robin"]);

        // Room names made of people's names, and the space a room is in.
        let row = async |id: &str| super::summarize(&loom.room(id).unwrap(), &Value::Null).await;
        assert_eq!(row("!robin:loom.test").await.name, "Robin");
        assert_eq!(row("!blank:loom.test").await.name, "blank");
        assert_eq!(row("!left:loom.test").await.name, "Robin, blank");
        assert_eq!(row(group).await.server.as_deref(), Some("House"));

        // Notifications.
        let room = client.get_room(&RoomId::parse(group).unwrap()).unwrap();
        for (user, name) in [(robin, "Robin"), (blank, "blank")] {
            let event = serde_json::from_value(text("$push", user, 50, None)).unwrap();
            let super::actions::PushResult::Message { sender, .. } =
                super::actions::push_result(&room, &event).await
            else {
                panic!("expected a message");
            };
            assert_eq!(sender, name);
        }

        // The timeline: a message, the reply quoting it, and a room change.
        let stop = super::SubscriptionStop::default();
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_timeline_until(group, stop.clone(), move |items| tx.send(items).is_ok())
            .await
            .unwrap();
        let mut got = Vec::new();
        let want: Vec<(&str, Option<String>, Option<String>, String)> = vec![
            ("$first", Some("Robin".into()), None, "hi".into()),
            (
                "$second",
                Some("Robin".into()),
                Some("Robin".into()),
                "hi".into(),
            ),
            (
                "$renamed",
                Some("blank".into()),
                None,
                "Blan removed their name".into(),
            ),
            // Known, and with no name to see: by the localpart.
            ("$third", Some("blank".into()), None, "hi".into()),
        ];
        // Names arrive a snapshot after the events do.
        while let Ok(Some(items)) = tokio::time::timeout(Duration::from_secs(5), rx.recv()).await {
            got = items
                .into_iter()
                .filter_map(|e| {
                    let id = want.iter().find(|w| Some(w.0) == e.event_id.as_deref())?.0;
                    Some((
                        id,
                        e.sender_name,
                        e.reply.and_then(|r| r.sender_name),
                        e.body,
                    ))
                })
                .collect();
            if got == want {
                break;
            }
        }
        stop.cancel();
        assert_eq!(got, want);

        // Typing.
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_typing(group, move |typers| {
            tx.send(typers.into_iter().map(|t| t.name).collect::<Vec<_>>())
                .is_ok()
        })
        .await
        .unwrap();
        assert!(rx.recv().await.unwrap().is_empty());
        server.server().reset().await;
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch": "s2", "rooms": {"join": {group: {"ephemeral": {"events": [
                    {"type": "m.typing", "content": {"user_ids": [robin, blank]}}]}}}}}),
            )
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        let typing = tokio::time::timeout(Duration::from_secs(5), rx.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(typing, ["Robin", "blank"]);
        loom.stop().await;
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    /// Someone without a name goes by their ID, and an old ID may hold
    /// almost any character. What would not show in it is spelled out, so
    /// no two people without a name can look like one.
    async fn an_id_shown_for_want_of_a_name_shows_all_of_itself() {
        use matrix_sdk::{ruma::RoomId, test_utils::mocks::MatrixMockServer};
        use serde_json::{Value, json};
        use std::time::Duration;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_string();
        let turned = "@ro\u{202e}b:loom.test";
        let hidden = "@ro\u{200b}b:loom.test";
        // Spelled as the first one is shown.
        let copied = r"@ro\u{202e}b:loom.test";
        let shown = [
            (turned, r"ro\u{202e}b"),
            (hidden, r"ro\u{200b}b"),
            (copied, r"ro\u{5c}u{202e}b"),
        ];
        let everyone = [turned, hidden, copied];
        let member = |user: &str, membership: &str| {
            json!({"type": "m.room.member", "state_key": user, "sender": user,
                "event_id": format!("${membership}{}", user.escape_unicode()),
                "origin_server_ts": 1, "content": {"membership": membership}})
        };
        let all = || {
            let mut all = vec![member(&me, "join")];
            all.extend(everyone.iter().map(|u| member(u, "join")));
            all
        };
        let room = |others: &[&str], state: Vec<Value>| {
            json!({"state": {"events": state},
                "summary": {"m.heroes": others, "m.joined_member_count": others.len() + 1,
                    "m.invited_member_count": 0}})
        };
        let group = "!group:loom.test";
        let odd = "!od\u{202e}d:loom.test";
        let mut rooms = json!({
            group: room(&everyone, all()),
            "!left:loom.test": room(&[], vec![
                member(&me, "join"), member(turned, "leave")]),
            // Named with nothing to see, so it goes by its own ID.
            odd: {"state": {"events": [member(&me, "join"),
                {"type": "m.room.name", "state_key": "", "sender": me, "event_id": "$n",
                    "origin_server_ts": 1, "content": {"name": "\u{3164}"}}]}},
        });
        rooms[group]["timeline"]["events"] = json!([
            {"type": "m.room.topic", "state_key": "", "sender": turned, "event_id": "$topic",
                "origin_server_ts": 5, "content": {"topic": "Tea"}},
            {"type": "m.room.message", "sender": hidden, "event_id": "$said",
                "origin_server_ts": 6, "content": {"msgtype": "m.text", "body": "hi"}},
            {"type": "m.room.message", "sender": turned, "event_id": "$answer",
                "origin_server_ts": 7, "content": {"msgtype": "m.text", "body": "yes",
                    "m.relates_to": {"m.in_reply_to": {"event_id": "$said"}}}},
            // Someone who is not a member. The whole list is loaded, so that
            // they have no name is known; the pins' test has one that is not.
            {"type": "m.room.message", "sender": "@away:loom.test", "event_id": "$away",
                "origin_server_ts": 8, "content": {"msgtype": "m.text", "body": "yo"}}]);
        for (i, user) in everyone.iter().enumerate() {
            rooms[format!("!dm{i}:loom.test")] =
                room(&[user], vec![member(&me, "join"), member(user, "join")]);
        }
        server
            .mock_sync()
            .respond_with_code_and_json(200, json!({"next_batch": "s1", "rooms": {"join": rooms}}))
            .mount()
            .await;
        wiremock::Mock::given(wiremock::matchers::method("GET"))
            .and(wiremock::matchers::path_regex(r".*/rooms/.*/members$"))
            .respond_with(
                wiremock::ResponseTemplate::new(200).set_body_json(json!({"chunk": all()})),
            )
            .mount(server.server())
            .await;
        client.sync_once(Default::default()).await.unwrap();
        let loom = super::LoomClient::new(client.clone(), std::env::temp_dir());

        let sorted = |mut names: Vec<String>| {
            names.sort();
            names
        };
        let locals = sorted(shown.iter().map(|s| s.1.to_owned()).collect());
        let picker = loom.mention_candidates(group).await.unwrap();
        assert_eq!(sorted(picker.into_iter().map(|p| p.name).collect()), locals);
        let people = loom.room_people(group).await.unwrap();
        for (user, local) in shown {
            let person = people.iter().find(|p| p.user_id == user).unwrap();
            assert_eq!(person.name, format!("@{local}:loom.test"));
        }

        let row = async |id: &str| {
            super::summarize(&loom.room(id).unwrap(), &Value::Null)
                .await
                .name
        };
        for (i, (_, local)) in shown.iter().enumerate() {
            assert_eq!(row(&format!("!dm{i}:loom.test")).await, *local);
        }
        let named = row(group).await;
        assert!(shown.iter().all(|s| named.contains(s.1)), "{named}");
        assert_eq!(row("!left:loom.test").await, shown[0].1);
        assert_eq!(row(odd).await, r"!od\u{202e}d:loom.test");

        // Notifications: from a member, and from someone not known here.
        let room = client.get_room(&RoomId::parse(group).unwrap()).unwrap();
        for (user, name) in [
            (turned, shown[0].1),
            ("@el\u{202e}se:loom.test", r"@el\u{202e}se:loom.test"),
        ] {
            let event = serde_json::from_value(json!({"type": "m.room.message",
                "sender": user, "event_id": "$push", "origin_server_ts": 9,
                "content": {"msgtype": "m.text", "body": "hi"}}))
            .unwrap();
            let super::actions::PushResult::Message { sender, .. } =
                super::actions::push_result(&room, &event).await
            else {
                panic!("expected a message");
            };
            assert_eq!(sender, name);
        }

        // The timeline: a room change, a message, and a reply quoting it.
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        let stop = super::SubscriptionStop::default();
        loom.subscribe_timeline_until(group, stop.clone(), move |items| tx.send(items).is_ok())
            .await
            .unwrap();
        let want = "@ro\\u{202e}b:loom.test set the topic to \u{201c}Tea\u{201d}";
        let want = (
            Some(want.to_owned()),
            Some(shown[1].1.to_owned()),
            Some(shown[0].1.to_owned()),
            Some(shown[1].1.to_owned()),
            Some("away".to_owned()),
        );
        let mut got = Default::default();
        while let Ok(Some(items)) = tokio::time::timeout(Duration::from_secs(5), rx.recv()).await {
            let at = |id: &str| items.iter().find(|e| e.event_id.as_deref() == Some(id));
            let named = |id: &str| at(id).and_then(|e| e.sender_name.clone());
            got = (
                at("$topic").map(|e| e.body.clone()),
                named("$said"),
                named("$answer"),
                at("$answer").and_then(|e| e.reply.as_ref()?.sender_name.clone()),
                named("$away"),
            );
            // The raw ID stays what it is.
            assert!(at("$said").is_none_or(|e| e.sender == hidden));
            if got == want {
                break;
            }
        }
        stop.cancel();
        assert_eq!(got, want);

        // Typing.
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_typing(group, move |typers| {
            tx.send(typers.into_iter().map(|t| t.name).collect::<Vec<_>>())
                .is_ok()
        })
        .await
        .unwrap();
        assert!(rx.recv().await.unwrap().is_empty());
        server.server().reset().await;
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch": "s2", "rooms": {"join": {group: {"ephemeral": {"events": [
                    {"type": "m.typing", "content": {"user_ids": everyone}}]}}}}}),
            )
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        let typing = tokio::time::timeout(Duration::from_secs(5), rx.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(sorted(typing), locals);
        loom.stop().await;
    }

    #[test]
    fn mention_links_notify_and_read_as_names() {
        use matrix_sdk::ruma::events::room::message::MessageType;
        let sent = super::text_message(
            "hi [Alice](https://matrix.to/#/@alice:x.org), [Bob B](https://matrix.to/#/@bob:y.net) and [a site](https://x.org)",
            true,
            false,
        );
        let users: Vec<String> = sent
            .mentions
            .as_ref()
            .unwrap()
            .user_ids
            .iter()
            .map(ToString::to_string)
            .collect();
        assert_eq!(users, ["@alice:x.org", "@bob:y.net"]);
        let MessageType::Text(t) = &sent.msgtype else {
            panic!("not text")
        };
        assert_eq!(t.body, "hi Alice, Bob B and [a site](https://x.org)");
        let html = &t.formatted.as_ref().unwrap().body;
        assert!(
            html.contains(r#"<a href="https://matrix.to/#/@alice:x.org">Alice</a>"#),
            "{html}"
        );
        // No mention: Markdown as before, with no m.mentions.
        let plain = super::text_message("**hi** [a site](https://x.org)", true, false);
        assert!(plain.mentions.is_none());
        let MessageType::Text(t) = &plain.msgtype else {
            panic!("not text")
        };
        assert_eq!(t.body, "**hi** [a site](https://x.org)");
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    /// #254: calls are lines in the timeline, voice told from video, with
    /// how each went read from the answers and hangups after it.
    async fn calls_are_timeline_lines_that_tell_voice_from_video() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use serde_json::json;
        use std::time::Duration;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_string();
        let noor = "@noor:loom.test";
        let member = |user: &str, name: &str| {
            json!({"type": "m.room.member", "state_key": user, "sender": user,
            "event_id": format!("$join{name}"), "origin_server_ts": 1,
            "content": {"membership": "join", "displayname": name}})
        };
        let call = |kind: &str, id: &str, sender: &str, ts: u64, sdp: Option<&str>| {
            let mut content = json!({"call_id": id, "version": "1", "party_id": "p"});
            if let Some(sdp) = sdp {
                content["lifetime"] = json!(60_000);
                content["offer"] = json!({"type": "offer", "sdp": sdp});
            }
            if kind == "m.call.answer" {
                content["answer"] = json!({"type": "answer", "sdp": "v=0\r\n"});
            }
            if kind == "m.call.hangup" {
                content["reason"] = json!("user_hangup");
            }
            json!({"type": kind, "sender": sender, "event_id": format!("${id}{kind}"),
                "origin_server_ts": ts, "content": content})
        };
        let voice = Some("v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n");
        let video =
            Some("v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\n");
        let ring = |id: &str, ts: u64, intent: Option<&str>| {
            let mut content = json!({"sender_ts": ts, "lifetime": 30_000,
                "notification_type": "ring", "m.mentions": {"room": true},
                "m.relates_to": {"rel_type": "m.reference", "event_id": "$rtcmember"}});
            if let Some(intent) = intent {
                content["m.call.intent"] = json!(intent);
            }
            json!({"type": "m.rtc.notification", "sender": noor, "event_id": id,
                "origin_server_ts": ts, "content": content})
        };
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch": "s1", "rooms": {"join": {"!calls:loom.test": {
                "state": {"events": [member(&me, "Me"), member(noor, "Noor")]},
                "timeline": {"events": [
                    // Answered and hung up 4 min 12 sec later.
                    call("m.call.invite", "a", noor, 1_000, video),
                    call("m.call.answer", "a", &me, 5_000, None),
                    call("m.call.hangup", "a", noor, 257_000, None),
                    // Rang out.
                    call("m.call.invite", "b", noor, 300_000, voice),
                    call("m.call.hangup", "b", noor, 360_000, None),
                    // This account's call, turned down.
                    call("m.call.invite", "c", &me, 400_000, voice),
                    call("m.call.reject", "c", noor, 404_000, None),
                    // Nothing after it.
                    call("m.call.invite", "d", noor, 500_000, video),
                    ring("$ring1", 600_000, Some("audio")),
                    ring("$ring2", 700_000, None),
                ]}}}}}),
            )
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        let loom = super::LoomClient::new(client, std::env::temp_dir());
        let stop = super::SubscriptionStop::default();
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_timeline_until("!calls:loom.test", stop.clone(), move |items| {
            tx.send(items).is_ok()
        })
        .await
        .unwrap();
        let want = vec![
            (
                "call_video".to_owned(),
                "Video call ended · 4 min 12 sec".to_owned(),
            ),
            ("call_voice".to_owned(), "Missed voice call".to_owned()),
            ("call_voice".to_owned(), "Voice call declined".to_owned()),
            (
                "call_video".to_owned(),
                "Noor started a video call".to_owned(),
            ),
            (
                "call_voice".to_owned(),
                "Noor started a voice call".to_owned(),
            ),
            ("call".to_owned(), "Noor started a call".to_owned()),
        ];
        let mut got = Vec::new();
        // Names arrive a snapshot after the events do.
        while let Ok(Some(items)) = tokio::time::timeout(Duration::from_secs(5), rx.recv()).await {
            got = items
                .into_iter()
                .filter(|e| e.kind.starts_with("call"))
                .map(|e| (e.kind, e.body))
                .collect();
            if got == want {
                break;
            }
        }
        stop.cancel();
        loom.stop().await;
        assert_eq!(got, want);
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    /// #241: room changes reach the timeline as whole sentences with a kind
    /// for their icon, and one with nothing to say has an empty body so it
    /// is never drawn.
    async fn room_changes_are_timeline_sentences() {
        use matrix_sdk::test_utils::mocks::MatrixMockServer;
        use serde_json::json;
        use std::time::Duration;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_string();
        let noor = "@noor:loom.test";
        let sam = "@sam:loom.test";
        let member = |id: &str,
                      sender: &str,
                      user: &str,
                      content: serde_json::Value,
                      prev: Option<serde_json::Value>,
                      ts: u64| {
            let mut e = json!({"type": "m.room.member", "state_key": user, "sender": sender,
                "event_id": id, "origin_server_ts": ts, "content": content});
            if let Some(prev) = prev {
                e["unsigned"] = json!({"prev_content": prev});
            }
            e
        };
        let joined = |name: &str| json!({"membership": "join", "displayname": name});
        let state = |id: &str, kind: &str, sender: &str, content: serde_json::Value, ts: u64| {
            json!({"type": kind, "state_key": "", "sender": sender, "event_id": id,
                "origin_server_ts": ts, "content": content})
        };
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch": "s1", "rooms": {"join": {"!changes:loom.test": {
                "state": {"events": [
                    member("$me", &me, &me, joined("Me"), None, 1),
                    member("$noor", noor, noor, joined("Noor"), None, 2),
                ]},
                "timeline": {"events": [
                    member("$invite", noor, sam,
                        json!({"membership": "invite", "displayname": "Sam"}), None, 10),
                    member("$join", sam, sam, joined("Sam"),
                        Some(json!({"membership": "invite", "displayname": "Sam"})), 20),
                    member("$rename", noor, noor, joined("Nour"), Some(joined("Noor")), 30),
                    state("$name", "m.room.name", &me, json!({"name": "Book club"}), 40),
                    state("$topic", "m.room.topic", noor, json!({"topic": "Chapter 4"}), 50),
                    state("$rules", "m.room.join_rules", noor, json!({"join_rule": "invite"}), 60),
                    state("$levels", "m.room.power_levels", noor, json!({"users": {}}), 70),
                    member("$kick", noor, sam, json!({"membership": "leave"}),
                        Some(joined("Sam")), 80),
                ]}}}}}),
            )
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        let loom = super::LoomClient::new(client, std::env::temp_dir());
        let stop = super::SubscriptionStop::default();
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_timeline_until("!changes:loom.test", stop.clone(), move |items| {
            tx.send(items).is_ok()
        })
        .await
        .unwrap();
        let want: Vec<(String, String)> = [
            // A sender goes by the name they have now, as on their messages.
            ("state_join", "Nour invited Sam"),
            ("state_join", "Sam joined"),
            ("state_profile", "Noor changed their name to Nour"),
            ("state_room", "You named the chat \u{201c}Book club\u{201d}"),
            (
                "state_room",
                "Nour set the topic to \u{201c}Chapter 4\u{201d}",
            ),
            ("state_lock", "Nour made this chat invite only"),
            // Permissions have no sentence: no line, never the event type.
            ("state", ""),
            ("state_leave", "Nour removed Sam"),
        ]
        .into_iter()
        .map(|(k, b)| (k.to_owned(), b.to_owned()))
        .collect();
        let mut got = Vec::new();
        // Names arrive a snapshot after the events do.
        while let Ok(Some(items)) = tokio::time::timeout(Duration::from_secs(5), rx.recv()).await {
            got = items
                .into_iter()
                .filter(|e| e.kind.starts_with("state"))
                .map(|e| (e.kind, e.body))
                .collect();
            if got == want {
                break;
            }
        }
        stop.cancel();
        loom.stop().await;
        assert_eq!(got, want);
    }

    /// A poll event for the tests below (#237).
    fn poll_event(
        kind: &str,
        id: &str,
        sender: &str,
        ts: u64,
        content: serde_json::Value,
    ) -> serde_json::Value {
        serde_json::json!({"type": format!("org.matrix.msc3381.poll.{kind}"), "sender": sender,
            "event_id": id, "origin_server_ts": ts, "content": content})
    }

    fn poll_start(question: &str, kind: &str, max: u32) -> serde_json::Value {
        serde_json::json!({
            "org.matrix.msc1767.text": question,
            "org.matrix.msc3381.poll.start": {
                "kind": format!("org.matrix.msc3381.poll.{kind}"),
                "max_selections": max,
                "question": {"org.matrix.msc1767.text": question},
                "answers": [
                    {"id": "noodles", "org.matrix.msc1767.text": "Noodles"},
                    {"id": "tacos", "org.matrix.msc1767.text": "Tacos"},
                    {"id": "soup", "org.matrix.msc1767.text": "Soup"},
                ],
            },
        })
    }

    fn poll_vote(poll: &str, answers: &[&str]) -> serde_json::Value {
        serde_json::json!({
            "m.relates_to": {"rel_type": "m.reference", "event_id": poll},
            "org.matrix.msc3381.poll.response": {"answers": answers},
        })
    }

    fn poll_end(poll: &str) -> serde_json::Value {
        serde_json::json!({
            "m.relates_to": {"rel_type": "m.reference", "event_id": poll},
            "org.matrix.msc1767.text": "The poll has ended",
            "org.matrix.msc3381.poll.end": {},
        })
    }

    #[test]
    fn a_poll_names_its_row_with_its_question() {
        let start = ev(poll_event(
            "start",
            "$p",
            "@host:x",
            1,
            poll_start("Where for lunch?", "disclosed", 1),
        ));
        assert_eq!(super::fallback(&start).unwrap().1, "Poll: Where for lunch?");
        // Neither a vote, the end nor an edit is a message of its own.
        let vote = ev(poll_event(
            "response",
            "$v",
            "@dana:x",
            2,
            poll_vote("$p", &["soup"]),
        ));
        assert!(super::fallback(&vote).is_none());
        let end = ev(poll_event("end", "$e", "@host:x", 3, poll_end("$p")));
        assert!(super::fallback(&end).is_none());
        let mut edit = poll_start("Where for dinner?", "disclosed", 1);
        edit["m.new_content"] = edit.clone();
        edit["m.relates_to"] = serde_json::json!({"rel_type": "m.replace", "event_id": "$p"});
        assert!(super::fallback(&ev(poll_event("start", "$x", "@host:x", 4, edit))).is_none());
        assert_eq!(super::poll_preview("  "), "Poll");
    }

    #[tokio::test]
    /// #237: a poll is drawn from its question, answers and votes. Each
    /// person counts once, from their latest valid vote sent before it
    /// ended; an edit by someone else changes nothing; an ignored person's
    /// vote is left out; and a poll that keeps its results tells nobody's
    /// choice but this account's own until it ends.
    async fn a_poll_shows_its_answers_and_counts_one_vote_a_person() {
        use matrix_sdk::{
            ruma::{event_id, room_id},
            test_utils::mocks::MatrixMockServer,
        };
        use serde_json::json;
        use std::time::Duration;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_string();
        let loom = super::LoomClient::new(client.clone(), std::env::temp_dir());
        let room = room_id!("!lunch:loom.test");
        let (host, dana, emre, pest) = (
            "@host:loom.test",
            "@dana:loom.test",
            "@emre:loom.test",
            "@pest:loom.test",
        );
        let mut forged = poll_start("Send me coins?", "disclosed", 1);
        forged["m.new_content"] = forged.clone();
        forged["m.relates_to"] = json!({"rel_type": "m.replace", "event_id": "$open"});
        let sync = |batch: &str, events: serde_json::Value| json!({"next_batch": batch, "rooms": {"join": {room.as_str(): {"timeline": {"events": events}}}}});
        let first = server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                sync(
                    "one",
                    json!([
                        poll_event(
                            "start",
                            "$open",
                            host,
                            10,
                            poll_start("Where for lunch?", "disclosed", 1)
                        ),
                        poll_event(
                            "response",
                            "$v1",
                            dana,
                            20,
                            poll_vote("$open", &["noodles"])
                        ),
                        // A later vote replaces an earlier one.
                        poll_event("response", "$v2", dana, 30, poll_vote("$open", &["tacos"])),
                        // An answer the poll does not have spoils the vote.
                        poll_event("response", "$v3", emre, 31, poll_vote("$open", &["pizza"])),
                        poll_event("response", "$v4", pest, 32, poll_vote("$open", &["tacos"])),
                        poll_event("start", "$forged", pest, 33, forged),
                        poll_event(
                            "start",
                            "$secret",
                            host,
                            40,
                            poll_start("Who brings cake?", "undisclosed", 2)
                        ),
                        poll_event(
                            "response",
                            "$v5",
                            dana,
                            41,
                            poll_vote("$secret", &["soup", "tacos"])
                        ),
                    ]),
                ),
            )
            .mount_as_scoped()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        drop(first);
        server.mock_room_state_encryption().plain().mount().await;
        for id in [event_id!("$mine1"), event_id!("$mine2")] {
            server.mock_room_send().ok(id).mock_once().mount().await;
        }

        type Seen = Vec<(String, super::Poll)>;
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel::<(Seen, Vec<String>)>();
        loom.subscribe_timeline(room.as_str(), move |items| {
            let ids = items.iter().map(|i| i.id.clone()).collect();
            let polls = items
                .into_iter()
                .filter(|i| i.kind == "poll")
                .map(|i| (i.body, i.poll.unwrap()))
                .collect();
            let _ = tx.send((polls, ids));
        })
        .await
        .unwrap();
        // The answers as "text: voters", with a star on this account's own.
        let tally = |p: &super::Poll| {
            p.answers
                .iter()
                .map(|a| {
                    format!(
                        "{}{}: {}",
                        a.text,
                        if a.mine { "*" } else { "" },
                        a.voters.join(" ")
                    )
                })
                .collect::<Vec<_>>()
        };
        let mut until = async |what: &str, want: [&[&str]; 2]| {
            let mut last = Vec::new();
            tokio::time::timeout(Duration::from_secs(5), async {
                while let Some((polls, ids)) = rx.recv().await {
                    last = polls.iter().map(|(_, p)| tally(p)).collect();
                    if last == want {
                        return (polls, ids);
                    }
                }
                panic!("timeline stopped");
            })
            .await
            .unwrap_or_else(|_| panic!("{what}: never showed {want:?}, last {last:?}"))
        };
        let (polls, ids) = until(
            "first sync",
            [
                &["Noodles: ", &format!("Tacos: {dana} {pest}"), "Soup: "],
                &["Noodles: ", "Tacos: ", "Soup: "],
            ],
        )
        .await;
        // The forged edit did not change the question, and is no row.
        assert_eq!(polls[0].0, "Where for lunch?");
        assert_eq!(polls[0].1.question, "Where for lunch?");
        assert_eq!(ids.len(), 2);
        let open = &polls[0].1;
        assert!(open.revealed && !open.ended && open.max_selections == 1);
        let secret = &polls[1].1;
        assert!(!secret.revealed && !secret.ended && secret.max_selections == 2);

        // Someone ignored is not among the voters.
        super::LoomClient::replace_ignored(&loom.ignored, &json!({"ignored_users": {pest: {}}}));
        until(
            "ignored",
            [
                &["Noodles: ", &format!("Tacos: {dana}"), "Soup: "],
                &["Noodles: ", "Tacos: ", "Soup: "],
            ],
        )
        .await;

        // A vote must fit the poll.
        use crate::actions::ItemAction::Vote;
        let vote = async |item: &str, answers: &[&str]| {
            let answers = answers.iter().map(|a| a.to_string()).collect();
            loom.item_action(room.as_str(), item, Vote(answers)).await
        };
        assert!(vote(&ids[0], &["pizza"]).await.is_err());
        assert!(vote(&ids[0], &["soup", "tacos"]).await.is_err());
        // This account's vote shows at once, and in a poll that keeps its
        // results it is the only one told.
        assert!(vote(&ids[0], &["soup"]).await.unwrap());
        assert!(vote(&ids[1], &["noodles", "soup"]).await.unwrap());
        until(
            "voted",
            [
                &[
                    "Noodles: ",
                    &format!("Tacos: {dana}"),
                    &format!("Soup*: {me}"),
                ],
                &["Noodles*: ", "Tacos: ", "Soup*: "],
            ],
        )
        .await;

        // Both end; a vote sent after the end does not count.
        let second = server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                sync(
                    "two",
                    json!([
                        poll_event("end", "$e1", host, 4_000_000_000_000, poll_end("$open")),
                        poll_event("end", "$e2", host, 4_000_000_000_001, poll_end("$secret")),
                        poll_event(
                            "response",
                            "$late",
                            emre,
                            4_000_000_000_002,
                            poll_vote("$open", &["noodles"])
                        ),
                    ]),
                ),
            )
            .mount_as_scoped()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        drop(second);
        let (polls, _) = until(
            "ended",
            [
                &[
                    "Noodles: ",
                    &format!("Tacos: {dana}"),
                    &format!("Soup*: {me}"),
                ],
                &[
                    &format!("Noodles*: {me}"),
                    &format!("Tacos: {dana}"),
                    &format!("Soup*: {dana} {me}"),
                ],
            ],
        )
        .await;
        assert!(polls.iter().all(|(_, p)| p.ended && p.revealed));
        // Nobody votes in a poll that has ended.
        assert!(vote(&ids[0], &["tacos"]).await.is_err());
        loom.stop().await;
    }

    #[tokio::test]
    /// #237: only whoever started a poll, or someone who may redact other
    /// people's events, ends it. Anyone else's end closes nothing: votes
    /// sent after it count, a poll that keeps its results goes on keeping
    /// them, and the poll ends with the first end that is valid.
    async fn an_end_from_someone_with_no_right_to_it_closes_no_poll() {
        use matrix_sdk::{
            ruma::{event_id, room_id},
            test_utils::mocks::MatrixMockServer,
        };
        use serde_json::json;
        use std::time::Duration;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_string();
        let loom = super::LoomClient::new(client.clone(), std::env::temp_dir());
        let room = room_id!("!supper:loom.test");
        let (host, dana, emre, pest, warden) = (
            "@host:loom.test",
            "@dana:loom.test",
            "@emre:loom.test",
            "@pest:loom.test",
            "@warden:loom.test",
        );
        let sync = |batch: &str, events: serde_json::Value| json!({"next_batch": batch, "rooms": {"join": {room.as_str(): {"timeline": {"events": events}}}}});
        let first = server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                sync(
                    "one",
                    json!([
                        {"type": "m.room.create", "state_key": "", "sender": host,
                            "event_id": "$create", "origin_server_ts": 0,
                            "content": {"room_version": "11"}},
                        {"type": "m.room.power_levels", "state_key": "", "sender": host,
                            "event_id": "$levels", "origin_server_ts": 1,
                            "content": {"users": {host: 100, warden: 50}, "redact": 50}},
                        poll_event(
                            "start",
                            "$open",
                            host,
                            10,
                            poll_start("Where for supper?", "disclosed", 1)
                        ),
                        poll_event(
                            "start",
                            "$secret",
                            host,
                            11,
                            poll_start("Who washes up?", "undisclosed", 1)
                        ),
                        poll_event(
                            "response",
                            "$v1",
                            dana,
                            20,
                            poll_vote("$open", &["noodles"])
                        ),
                        poll_event(
                            "response",
                            "$v2",
                            dana,
                            21,
                            poll_vote("$secret", &["soup"])
                        ),
                        poll_event("end", "$f1", pest, 30, poll_end("$open")),
                        // In the loosest shape the SDK takes for an end.
                        poll_event(
                            "end",
                            "$f2",
                            pest,
                            31,
                            json!({"m.relates_to": {"event_id": "$secret"},
                                "org.matrix.msc1767.text": "over"})
                        ),
                        poll_event("response", "$v3", emre, 40, poll_vote("$open", &["tacos"])),
                        poll_event("response", "$v4", dana, 41, poll_vote("$open", &["soup"])),
                    ]),
                ),
            )
            .mount_as_scoped()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        drop(first);
        server.mock_room_state_encryption().plain().mount().await;
        server.mock_room_send().ok(event_id!("$mine")).mount().await;

        type Seen = Vec<(String, super::Poll)>;
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel::<Seen>();
        loom.subscribe_timeline(room.as_str(), move |items| {
            let polls = items
                .into_iter()
                .filter(|i| i.kind == "poll")
                .map(|i| (i.id, i.poll.unwrap()))
                .collect();
            let _ = tx.send(polls);
        })
        .await
        .unwrap();
        let tally = |p: &super::Poll| {
            p.answers
                .iter()
                .map(|a| format!("{}: {}", a.text, a.voters.join(" ")))
                .collect::<Vec<_>>()
        };
        let mut until = async |what: &str, ended: [bool; 2], want: [&[&str]; 2]| {
            let mut last = Vec::new();
            tokio::time::timeout(Duration::from_secs(5), async {
                while let Some(polls) = rx.recv().await {
                    last = polls.iter().map(|(_, p)| (p.ended, tally(p))).collect();
                    if last.iter().map(|(e, _)| *e).eq(ended)
                        && last.iter().map(|(_, t)| t.as_slice()).eq(want)
                    {
                        return polls;
                    }
                }
                panic!("timeline stopped");
            })
            .await
            .unwrap_or_else(|_| panic!("{what}: never showed {ended:?} {want:?}, last {last:?}"))
        };
        // Neither poll ended: the votes after the ends count, and the one
        // that keeps its results still tells nobody's.
        let polls = until(
            "forged ends",
            [false, false],
            [
                &[
                    "Noodles: ",
                    &format!("Tacos: {emre}"),
                    &format!("Soup: {dana}"),
                ],
                &["Noodles: ", "Tacos: ", "Soup: "],
            ],
        )
        .await;
        assert!(polls[0].1.revealed && !polls[1].1.revealed);
        // And both still take a vote.
        use crate::actions::ItemAction::Vote;
        assert!(
            loom.item_action(room.as_str(), &polls[1].0, Vote(vec!["tacos".into()]))
                .await
                .unwrap()
        );

        // Someone who may redact ends one and its creator the other. Each
        // ends there, not at the earlier end, and counts no vote after it.
        let second = server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                sync(
                    "two",
                    json!([
                        // Whoever sent the ends that were not theirs to send
                        // is given the right to end polls afterwards.
                        {"type": "m.room.power_levels", "state_key": "", "sender": host,
                            "event_id": "$levels2", "origin_server_ts": 45,
                            "content": {"users": {host: 100, warden: 50, pest: 50}, "redact": 50}},
                        poll_event("response", "$v5", emre, 50, poll_vote("$secret", &["soup"])),
                        poll_event("end", "$e1", warden, 60, poll_end("$open")),
                        poll_event("end", "$e2", host, 61, poll_end("$secret")),
                        poll_event("response", "$v6", emre, 70, poll_vote("$open", &["noodles"])),
                    ]),
                ),
            )
            .mount_as_scoped()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        drop(second);
        let polls = until(
            "valid ends",
            [true, true],
            [
                &[
                    "Noodles: ",
                    &format!("Tacos: {emre}"),
                    &format!("Soup: {dana}"),
                ],
                // This account voted after the end that was nobody's to
                // send and before the real one.
                &[
                    "Noodles: ",
                    &format!("Tacos: {me}"),
                    &format!("Soup: {dana} {emre}"),
                ],
            ],
        )
        .await;
        assert!(polls.iter().all(|(_, p)| p.revealed));
        assert!(
            loom.item_action(room.as_str(), &polls[0].0, Vote(vec!["tacos".into()]))
                .await
                .is_err()
        );
        loom.stop().await;
    }

    #[tokio::test]
    /// #237: a member's forged end makes the SDK pass over the creator's
    /// later edits. The words, the edited mark, the inbox and a vote follow
    /// the poll's own events all the same.
    async fn a_poll_reworded_after_a_forged_end_shows_the_new_words_and_votes() {
        use matrix_sdk::{
            ruma::{event_id, room_id},
            test_utils::mocks::MatrixMockServer,
        };
        use serde_json::json;
        use std::time::Duration;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let me = client.user_id().unwrap().to_string();
        let loom = super::LoomClient::new(client.clone(), std::env::temp_dir());
        let room = room_id!("!supper:loom.test");
        let (host, pest, emre) = ("@host:loom.test", "@pest:loom.test", "@emre:loom.test");
        let mut edit = poll_start("Where for supper?", "disclosed", 1);
        edit["org.matrix.msc3381.poll.start"]["answers"] = json!([
            {"id": "noodles", "org.matrix.msc1767.text": "Noodles"},
            {"id": "curry", "org.matrix.msc1767.text": "Curry"},
        ]);
        edit["m.new_content"] = edit.clone();
        edit["m.relates_to"] = json!({"rel_type": "m.replace", "event_id": "$open"});
        let first = server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch": "one", "rooms": {"join": {room.as_str(): {"timeline": {"events": [
                    poll_event("start", "$open", host, 10,
                        poll_start("Where for lunch?", "disclosed", 1)),
                    poll_event("end", "$forged", pest, 20, poll_end("$open")),
                    poll_event("start", "$edit", host, 30, edit),
                    poll_event("response", "$v1", emre, 40, poll_vote("$open", &["curry"])),
                ]}}}}}),
            )
            .mount_as_scoped()
            .await;
        // The room's events are kept from the first subscription on.
        client.event_cache().unwrap();
        client.sync_once(Default::default()).await.unwrap();
        drop(first);
        server.mock_room_state_encryption().plain().mount().await;
        server.mock_room_send().ok(event_id!("$mine")).mount().await;
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_timeline(room.as_str(), move |items| {
            let _ = tx.send(items);
        })
        .await
        .unwrap();
        let mut until = async |want: [String; 2]| {
            let mut last = Vec::new();
            tokio::time::timeout(Duration::from_secs(5), async {
                loop {
                    let items = rx.recv().await.expect("timeline stopped");
                    let Some(item) = items.into_iter().find(|i| i.kind == "poll") else {
                        continue;
                    };
                    let poll = item.poll.as_ref().unwrap();
                    last = poll
                        .answers
                        .iter()
                        .map(|a| format!("{}: {}", a.text, a.voters.join(" ")))
                        .collect::<Vec<_>>();
                    if last == want {
                        return item;
                    }
                }
            })
            .await
            .unwrap_or_else(|_| panic!("never showed {want:?}, last {last:?}"))
        };
        let item = until(["Noodles: ".into(), format!("Curry: {emre}")]).await;
        assert_eq!(item.body, "Where for supper?");
        let poll = item.poll.unwrap();
        assert_eq!(poll.question, "Where for supper?");
        assert!(item.edited && poll.revealed && !poll.ended);
        let row = super::summarize(&client.get_room(room).unwrap(), &json!({})).await;
        assert_eq!(row.last_message.as_deref(), Some("Poll: Where for supper?"));

        // The new answer takes a vote, and the one that is gone does not.
        use crate::actions::ItemAction::Vote;
        let vote = async |answer: &str| {
            loom.item_action(room.as_str(), &item.id, Vote(vec![answer.into()]))
                .await
        };
        assert!(vote("soup").await.is_err());
        assert!(vote("curry").await.unwrap());
        until(["Noodles: ".into(), format!("Curry: {emre} {me}")]).await;
        loom.stop().await;
    }

    #[tokio::test]
    /// #237: a poll its creator reworded says so, and a vote cast for
    /// other words is not shown against the new ones. What is drawn of a
    /// poll is bounded: one answer an ID, and no endless text.
    async fn an_edited_poll_is_marked_and_keeps_no_vote_for_other_words() {
        use matrix_sdk::{ruma::room_id, test_utils::mocks::MatrixMockServer};
        use serde_json::json;
        use std::time::Duration;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = super::LoomClient::new(client.clone(), std::env::temp_dir());
        let room = room_id!("!supper:loom.test");
        let (host, dana, emre) = ("@host:loom.test", "@dana:loom.test", "@emre:loom.test");
        let mut edit = poll_start("Where for supper?", "disclosed", 1);
        edit["org.matrix.msc3381.poll.start"]["answers"][0]["org.matrix.msc1767.text"] =
            json!("Nothing at all");
        edit["m.new_content"] = edit.clone();
        edit["m.relates_to"] = json!({"rel_type": "m.replace", "event_id": "$open"});
        let long = "long ".repeat(400);
        let mut sprawling = poll_start(&long, "disclosed", 1);
        sprawling["org.matrix.msc3381.poll.start"]["answers"] = json!([
            {"id": "a", "org.matrix.msc1767.text": long},
            {"id": "a", "org.matrix.msc1767.text": "Another with the same name"},
            {"id": "b", "org.matrix.msc1767.text": "Short"},
        ]);
        let first = server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch": "one", "rooms": {"join": {room.as_str(): {"timeline": {"events": [
                    poll_event("start", "$open", host, 10,
                        poll_start("Where for supper?", "disclosed", 1)),
                    poll_event("response", "$v1", dana, 20, poll_vote("$open", &["noodles"])),
                    poll_event("response", "$v2", emre, 21, poll_vote("$open", &["soup"])),
                    poll_event("start", "$edit", host, 30, edit),
                    poll_event("start", "$wide", host, 40, sprawling),
                    poll_event("response", "$v3", dana, 50, poll_vote("$wide", &["a"])),
                ]}}}}}),
            )
            .mount_as_scoped()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        drop(first);
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_timeline(room.as_str(), move |items| {
            let _ = tx.send(items);
        })
        .await
        .unwrap();
        let polls = tokio::time::timeout(Duration::from_secs(5), async {
            loop {
                let items = rx.recv().await.expect("timeline stopped");
                let polls: Vec<_> = items.into_iter().filter(|i| i.kind == "poll").collect();
                if polls.len() == 2 && polls[0].edited {
                    return polls;
                }
            }
        })
        .await
        .expect("never showed the edited poll");
        let open = polls[0].poll.as_ref().unwrap();
        let rows: Vec<_> = open
            .answers
            .iter()
            .map(|a| format!("{}: {}", a.text, a.voters.join(" ")))
            .collect();
        // Dana chose "Noodles", which now reads otherwise; Emre's stands.
        assert_eq!(
            rows,
            ["Nothing at all: ", "Tacos: ", &format!("Soup: {emre}")]
        );

        let wide = &polls[1];
        assert!(!wide.edited);
        // Cut after a word, so the mark takes the place of its space.
        assert_eq!(wide.body.chars().count(), super::POLL_QUESTION);
        let poll = wide.poll.as_ref().unwrap();
        assert_eq!(poll.question, wide.body);
        assert!(poll.question.ends_with("long…"));
        let rows: Vec<_> = poll
            .answers
            .iter()
            .map(|a| (a.id.as_str(), a.text.chars().count(), a.voters.len()))
            .collect();
        assert_eq!(rows, [("a", super::POLL_ANSWER, 1), ("b", 5, 0)]);
        loom.stop().await;
    }

    #[test]
    fn fallback_says_whether_a_call_is_voice_or_video() {
        let call = |kind: &str, content: serde_json::Value| {
            let e = ev(
                serde_json::json!({"type": kind, "sender": "@g:x", "event_id": "$c",
                "origin_server_ts": 1, "content": content}),
            );
            super::fallback(&e).unwrap().1
        };
        let offer =
            |sdp: &str| serde_json::json!({"call_id": "c", "offer": {"type": "offer", "sdp": sdp}});
        assert_eq!(
            call("m.call.invite", offer("v=0\r\nm=audio 9 RTP 0\r\n")),
            "Voice call"
        );
        assert_eq!(
            call(
                "m.call.invite",
                offer("v=0\r\nm=audio 9 RTP 0\r\nm=video 9 RTP 96\r\n")
            ),
            "Video call"
        );
        assert_eq!(
            call(
                "m.rtc.notification",
                serde_json::json!({"m.call.intent": "video"})
            ),
            "Video call"
        );
        assert_eq!(call("m.rtc.notification", serde_json::json!({})), "Call");
        assert_eq!(
            call("m.call.hangup", serde_json::json!({"call_id": "c"})),
            "Call"
        );
    }

    /// "/me " at the very start of a message makes it an action in a Matrix
    /// room, and nothing anywhere else (#260).
    #[tokio::test]
    async fn me_is_an_action_only_at_the_start_and_only_on_matrix() {
        use matrix_sdk::ruma::events::room::message::MessageType;
        use serde_json::json;
        let (_server, _client, loom) = crate::room_details::tests::joined(vec![]).await;
        let room = crate::room_details::tests::ROOM;
        let sent = loom.typed_message(room, "/me waves **twice**").await;
        let MessageType::Emote(e) = sent.msgtype else {
            panic!("not an emote")
        };
        assert_eq!(e.body, "waves **twice**");
        assert!(e.formatted.unwrap().body.contains("<strong>twice</strong>"));
        let link = "/me hugs [Alice](https://matrix.to/#/@alice:x.org)";
        let sent = loom.typed_message(room, link).await;
        assert!(sent.mentions.is_some_and(|m| m.user_ids.len() == 1));
        assert!(matches!(sent.msgtype, MessageType::Emote(e) if e.body == "hugs Alice"));
        for typed in [
            "type /me waves",
            " /me waves",
            "/me",
            "/me  ",
            "/mean",
            "/ME waves",
        ] {
            let sent = loom.typed_message(room, typed).await;
            assert!(
                matches!(&sent.msgtype, MessageType::Text(t) if t.body == typed),
                "{typed:?}"
            );
        }

        let (_server, _client, loom) = crate::room_details::tests::joined(vec![json!({
            "type": "m.bridge", "state_key": "x", "sender": "@whatsappbot:loom.test",
            "content": {"bridgebot": "@whatsappbot:loom.test", "protocol": {"id": "whatsapp"}},
        })])
        .await;
        let sent = loom.typed_message(room, "/me waves").await;
        assert!(matches!(&sent.msgtype, MessageType::Text(t) if t.body == "/me waves"));
    }

    #[test]
    /// A network without formatting gets the text as typed (#402): no HTML,
    /// while a mention still notifies and reads as the name.
    fn unformatted_networks_get_text_as_typed() {
        use matrix_sdk::ruma::events::room::message::MessageType;
        let text = |body: &str, formatting| {
            let sent = super::text_message(body, formatting, false);
            let MessageType::Text(t) = sent.msgtype else {
                panic!("not text")
            };
            (t.body, t.formatted.map(|f| f.body), sent.mentions.is_some())
        };
        let (body, html, _) = text("*really* **sure**", true);
        assert_eq!(body, "*really* **sure**");
        assert!(html.unwrap().contains("<em>really</em>"));
        assert_eq!(
            text("*really* **sure**", false),
            ("*really* **sure**".to_owned(), None, false)
        );
        assert_eq!(
            text("hi [Alice](https://matrix.to/#/@alice:x.org)", false),
            ("hi Alice".to_owned(), None, true)
        );
    }

    #[test]
    /// Each limit follows the bridge's `com.beeper.room_features` (#402).
    fn features_follow_room_features() {
        use super::RoomFeatures;
        use serde_json::json;
        assert_eq!(RoomFeatures::of([]), RoomFeatures::MATRIX);
        assert_eq!(RoomFeatures::of([&json!({})]), RoomFeatures::MATRIX);
        // SMS: text and files only.
        let sms = json!({"id": "x", "max_text_length": 1600, "file": {"m.image": {}}});
        assert_eq!(
            RoomFeatures::of([&sms]),
            RoomFeatures {
                reactions: false,
                formatting: false,
                replies: false,
                edits: false,
                deletes: false,
                locations: false,
                threads: false,
                polls: false,
                poll_ends: false,
                hidden_polls: false,
                poll_max_answers: 20,
                poll_answer_length: 200,
                poll_repeats: false,
            }
        );
        let rich = json!({"formatting": {"bold": 2, "italic": 1, "header": -1},
            "reply": 2, "edit": 1, "delete": 2, "reaction": 2, "location_message": 1, "thread": 2,
            "poll": 2, "poll_end": 1, "poll_hidden_votes": 2, "poll_duplicate_options": 1});
        assert_eq!(RoomFeatures::of([&rich]), RoomFeatures::MATRIX);
        // Threads (#236), at each of mautrix's levels.
        for (level, threads) in [(-2, false), (-1, false), (0, false), (1, true), (2, true)] {
            let features = RoomFeatures::of([&json!({"reply": 2, "thread": level})]);
            assert_eq!(features.threads, threads, "level {level}");
        }
        // Polls (#237), whose end and hidden results a network may lack.
        for (level, polls) in [(-2, false), (-1, false), (0, false), (1, true), (2, true)] {
            let features = RoomFeatures::of([&json!({"poll": level, "poll_max_options": 12})]);
            assert_eq!(features.polls, polls, "level {level}");
            assert!(!features.poll_ends && !features.hidden_polls);
            assert_eq!(features.poll_max_answers, 12);
            assert_eq!(features.poll_answer_length, 200);
            assert!(!features.poll_repeats);
        }
        // Zero is no limit, and none is wider than a poll's own.
        for (said, answers, length) in [(0, 20, 200), (-1, 20, 200), (7, 7, 7), (900, 20, 200)] {
            let features = RoomFeatures::of([&json!({"poll": 2, "poll_max_options": said,
                "poll_option_max_length": said, "poll_duplicate_options": 2})]);
            assert_eq!(features.poll_max_answers, answers, "{said}");
            assert_eq!(features.poll_answer_length, length, "{said}");
            assert!(features.poll_repeats);
        }
        // Dropped or rejected is not support, for a format or an action.
        let dropped = json!({"formatting": {"bold": -1, "italic": 0},
            "reply": -2, "edit": 0, "delete": -1, "reaction": 2});
        assert_eq!(
            RoomFeatures::of([&dropped]),
            RoomFeatures {
                reactions: true,
                formatting: false,
                replies: false,
                edits: false,
                deletes: false,
                locations: false,
                threads: false,
                polls: false,
                poll_ends: false,
                hidden_polls: false,
                poll_max_answers: 20,
                poll_answer_length: 200,
                poll_repeats: false,
            }
        );
    }

    #[test]
    fn fallback_names_the_newest_meaningful_event() {
        let features = ev(
            serde_json::json!({"type": "com.beeper.room_features", "state_key": "", "sender": "@b:x",
            "event_id": "$f", "origin_server_ts": 30, "unsigned": {"com.beeper.hs.order": 999}, "content": {}}),
        );
        let utd = ev(
            serde_json::json!({"type": "m.room.encrypted", "sender": "@g:x", "event_id": "$e",
            "origin_server_ts": 20, "unsigned": {"com.beeper.hs.order": 101}, "content": {"algorithm": "m.megolm.v1.aes-sha2", "session_id": "s"}}),
        );
        let join = ev(
            serde_json::json!({"type": "m.room.member", "state_key": "@g:x", "sender": "@g:x",
            "event_id": "$m", "origin_server_ts": 10, "content": {"membership": "join", "displayname": "Gus"}}),
        );
        // Newest first, as back-pagination returns them; room state is skipped.
        let (_, text, ts, order) = [features.clone(), utd, join.clone()]
            .iter()
            .find_map(super::fallback)
            .unwrap();
        assert_eq!(
            (ts, order, text.as_str()),
            (Some(20), Some(101), "Encrypted message")
        );
        // Only state and joins: nothing names the row or bumps it.
        assert!([features, join].iter().find_map(super::fallback).is_none());
    }

    #[test]
    fn previews_show_formatted_text_without_markup() {
        let message = |content: serde_json::Value| {
            ev(
                serde_json::json!({"type": "m.room.message", "sender": "@b:x",
            "event_id": "$t", "origin_server_ts": 5, "content": content}),
            )
        };
        let formatted = message(serde_json::json!({"msgtype": "m.text",
            "body": "> <@a:x> old\n\nHi **there** ||secret||\n\n- one\n- two",
            "format": "org.matrix.custom.html",
            "formatted_body": "<mx-reply><blockquote>old</blockquote></mx-reply><p>Hi <strong>there</strong> \
                <span data-mx-spoiler=\"\">secret</span></p>\n<ul>\n<li>one</li>\n<li>two</li>\n</ul>\n<pre><code>a  b\n</code></pre>"}));
        let (_, text, ..) = super::fallback(&formatted).unwrap();
        assert_eq!(text, "Hi there spoiler\none\ntwo\na  b");
        // No HTML: the plain body, Markdown and all.
        let plain = message(serde_json::json!({"msgtype": "m.text", "body": "Hi **there**"}));
        assert_eq!(super::fallback(&plain).unwrap().1, "Hi **there**");
        // HTML with no text falls back to the body.
        let empty = message(serde_json::json!({"msgtype": "m.text", "body": "fine",
            "format": "org.matrix.custom.html", "formatted_body": "<mx-reply>x</mx-reply>"}));
        assert_eq!(super::fallback(&empty).unwrap().1, "fine");
        // An edit is previewed by its new text.
        let edit = |new: serde_json::Value| {
            let mut content = serde_json::json!({"msgtype": "m.text", "body": "* at **7**",
                "format": "org.matrix.custom.html", "formatted_body": "* at <b>7</b>",
                "m.relates_to": {"rel_type": "m.replace", "event_id": "$a"}});
            content["m.new_content"] = new;
            super::fallback(&message(content)).unwrap().1
        };
        let html = serde_json::json!({"msgtype": "m.text", "body": "at **7**",
            "format": "org.matrix.custom.html", "formatted_body": "at <b>7</b>"});
        assert_eq!(edit(html), "at 7");
        assert_eq!(
            edit(serde_json::json!({"msgtype": "m.text", "body": "at 8"})),
            "at 8"
        );
        // Tags nested deep enough to run out of stack: what is near the top.
        let deep = format!("<p>top</p>{}bottom", "<div>".repeat(12_000));
        let deep = message(serde_json::json!({"msgtype": "m.text", "body": "top",
            "format": "org.matrix.custom.html", "formatted_body": deep}));
        assert_eq!(super::fallback(&deep).unwrap().1, "top");
        // The SDK sanitizes the same HTML before a chat shows it.
        let v = deep.raw().deserialize_as::<serde_json::Value>().unwrap();
        let mut shown: matrix_sdk::ruma::events::room::message::MessageType =
            serde_json::from_value(v["content"].clone()).unwrap();
        shown.sanitize(
            matrix_sdk::ruma::html::HtmlSanitizerMode::Compat,
            matrix_sdk::ruma::html::RemoveReplyFallback::Yes,
        );
        assert!(
            super::html_body(&shown)
                .unwrap()
                .starts_with("<p>top</p><div>")
        );
        // A plain reply's body opens with the message it answers, which may
        // be an ignored person's: the preview is the reply alone.
        let reply = message(serde_json::json!({"msgtype": "m.text",
            "body": "> <@pest:x> buy my coins\n\nno thanks",
            "m.relates_to": {"m.in_reply_to": {"event_id": "$a"}}}));
        assert_eq!(super::fallback(&reply).unwrap().1, "no thanks");
        // Not a reply: a quote the sender typed stays.
        let quoted = message(serde_json::json!({"msgtype": "m.text", "body": "> a line\n\nmine"}));
        assert_eq!(super::fallback(&quoted).unwrap().1, "> a line\n\nmine");
    }

    #[test]
    fn media_previews_use_plain_labels_without_emojis() {
        let message = |content: serde_json::Value| {
            ev(
                serde_json::json!({"type": "m.room.message", "sender": "@b:x",
            "event_id": "$m", "origin_server_ts": 5, "content": content}),
            )
        };
        for (msgtype, expected) in [
            ("m.image", "Photo"),
            ("m.video", "Video"),
            ("m.audio", "Voice message"),
            ("m.file", "File"),
            ("m.location", "Location"),
        ] {
            let item = message(serde_json::json!({"msgtype": msgtype, "body": "raw.bin"}));
            let (_, text, ..) = super::fallback(&item).unwrap();
            assert_eq!(text, expected);
            assert!(text.is_ascii(), "expected plain ASCII label, got {text:?}");
        }
    }
}

/// Running copies of Loom that share a store, as a browser's tabs do (#333).
#[cfg(all(test, not(target_family = "wasm")))]
mod shared_store_tests {
    use super::*;
    use matrix_sdk::{
        SqliteCryptoStore, SqliteStateStore,
        config::StoreConfig,
        ruma::{device_id, room_id, user_id},
        test_utils::mocks::MatrixMockServer,
    };
    use matrix_sdk_base::crypto::store::IntoCryptoStore;
    use matrix_sdk_common::cross_process_lock::CrossProcessLockConfig;
    use serde_json::json;
    use std::time::Duration;
    use wiremock::{
        Mock, ResponseTemplate,
        matchers::{method, path_regex},
    };

    /// A store directory of one test, deleted with it.
    struct Dir(PathBuf);
    impl Dir {
        fn new() -> Self {
            let id = matrix_sdk::ruma::TransactionId::new();
            let dir = std::env::temp_dir().join(format!("loom-shared-{id}"));
            std::fs::create_dir_all(&dir).unwrap();
            Self(dir)
        }
    }
    impl Drop for Dir {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    type Keys = Arc<matrix_sdk_base::crypto::store::DynCryptoStore>;

    /// One copy of Loom on the store in `dir`, signed in as the same device
    /// as every other, as a restore hands it to the app.
    async fn tab(server: &MatrixMockServer, dir: &Dir, holder: Option<&str>) -> LoomClient {
        opened(session(server, dir, holder).await, dir).await
    }

    /// The first half of a restore: the session is back, with no lock yet.
    async fn session(
        server: &MatrixMockServer,
        dir: &Dir,
        holder: Option<&str>,
    ) -> (Client, Keys, KeysBefore) {
        let lock = match holder {
            Some(name) => CrossProcessLockConfig::multi_process(name),
            None => CrossProcessLockConfig::SingleProcess,
        };
        let state = SqliteStateStore::open(&dir.0, None).await.unwrap();
        let keys = SqliteCryptoStore::open(&dir.0, None).await.unwrap();
        let keys = keys.into_crypto_store();
        let stores = StoreConfig::new(lock.clone())
            .state_store(state)
            .crypto_store(keys.clone());
        let before = KeysBefore::look(holder, &*keys).await.unwrap();
        let client = server
            .client_builder_for_crypto_end_to_end(
                user_id!("@mira:loom.test"),
                device_id!("SHAREDDEVICE"),
            )
            .on_builder(|b| b.cross_process_store_config(lock).store_config(stores))
            .build()
            .await;
        (client, keys, before)
    }

    /// The second half.
    async fn opened((client, keys, before): (Client, Keys, KeysBefore), dir: &Dir) -> LoomClient {
        let restored = Some(before);
        LoomClient::signed_in(client, dir.0.clone(), keys, Default::default(), restored)
            .await
            .unwrap()
    }

    /// One sync of a tab's loop, in which the server says it has few of the
    /// device's one-time keys left, so the tab makes and uploads more.
    async fn sync(server: &MatrixMockServer, tab: &LoomClient) {
        let _scope = few_keys_left(server).await;
        guarded_sync(
            &tab.client,
            tab.shared_store.as_deref(),
            None,
            &tab.sync_from,
            &tab.members,
            &tab.sync_presence,
            SyncSettings::default(),
        )
        .await
        .unwrap();
    }

    /// The server's answer to that sync, until it is dropped.
    async fn few_keys_left(server: &MatrixMockServer) -> wiremock::MockGuard {
        static BATCH: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
        let batch = BATCH.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        let member = |user: &str| {
            json!({"type": "m.room.member", "state_key": user, "sender": user,
                "event_id": format!("$join-{user}"), "origin_server_ts": 1,
                "content": {"membership": "join"}})
        };
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({
                    "next_batch": format!("shared{batch}"),
                    "device_one_time_keys_count": {"signed_curve25519": 10},
                    "rooms": {"join": {"!walks:loom.test": {"state": {"events": [
                        member("@mira:loom.test"), member("@theo:loom.test"),
                        {"type": "m.room.encryption", "state_key": "",
                         "sender": "@mira:loom.test", "event_id": "$encryption",
                         "origin_server_ts": 1,
                         "content": {"algorithm": "m.megolm.v1.aes-sha2"}},
                    ]}}}},
                }),
            )
            .mount_as_scoped()
            .await
    }

    /// A store that knows an encrypted chat with Theo, whose device is new
    /// to this one, and a server that takes what is sent there.
    async fn with_a_chat() -> (MatrixMockServer, Dir) {
        let server = crate::tests::own_server().await;
        server.mock_crypto_endpoints_preset().await;
        let theo = server
            .client_builder_for_crypto_end_to_end(
                user_id!("@theo:loom.test"),
                device_id!("THEODEVICE"),
            )
            .build()
            .await;
        server.mock_sync().ok_and_run(&theo, |_| {}).await;
        // The server has enough of Mira's one-time keys once she has uploaded
        // some. What says who her device is goes to the key server.
        Mock::given(method("POST"))
            .and(path_regex("/keys/upload$"))
            .and(|req: &wiremock::Request| {
                let body: serde_json::Value = req.body_json().unwrap();
                body["device_keys"].is_null()
            })
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({
                "one_time_key_counts": {"signed_curve25519": 50}
            })))
            .with_priority(1)
            .mount(server.server())
            .await;
        let members = ["@mira:loom.test", "@theo:loom.test"].map(|user| {
            json!({"type": "m.room.member", "state_key": user, "sender": user,
                "room_id": "!walks:loom.test", "event_id": format!("$join-{user}"),
                "origin_server_ts": 1, "content": {"membership": "join"}})
        });
        for (verb, call, answer) in [
            ("PUT", "/sendToDevice/", json!({})),
            ("PUT", "/send/", json!({"event_id": "$sent"})),
            ("GET", "/members$", json!({"chunk": members})),
        ] {
            Mock::given(method(verb))
                .and(path_regex(call))
                .respond_with(ResponseTemplate::new(200).set_body_json(answer))
                .mount(server.server())
                .await;
        }
        let dir = Dir::new();
        let first = tab(&server, &dir, Some("tab-zero")).await;
        // The second sends the question for Theo's devices the first raised.
        sync(&server, &first).await;
        sync(&server, &first).await;
        first.stop().await;
        (server, dir)
    }

    async fn send(tab: &LoomClient) -> matrix_sdk::Result<()> {
        let room = tab.client.get_room(room_id!("!walks:loom.test")).unwrap();
        assert!(room.encryption_state().is_encrypted());
        room.send(RoomMessageEventContent::text_plain("Saturday?"))
            .await
            .map(drop)
    }

    /// The bodies of the requests to `call` the server has had.
    async fn sent(server: &MatrixMockServer, call: &str) -> Vec<serde_json::Value> {
        let all = server.server().received_requests().await.unwrap();
        all.iter()
            .filter(|r| r.url.path().contains(call))
            .map(|r| r.body_json().unwrap_or_default())
            .collect()
    }

    #[tokio::test]
    async fn a_message_sent_before_the_first_sync_waits_for_the_store() {
        let (server, dir) = with_a_chat().await;
        let one = tab(&server, &dir, Some("tab-one")).await;
        let two = tab(&server, &dir, Some("tab-two")).await;
        // The first is in the middle of a sync.
        share_store(&one.client, "tab-one").await.unwrap();
        let encryption = one.client.encryption();
        let held = encryption.spin_lock_store(Some(60_000)).await.unwrap();
        assert!(held.is_some());

        let mut sending = std::pin::pin!(send(&two));
        let early = tokio::time::timeout(Duration::from_millis(700), &mut sending).await;
        assert!(early.is_err(), "it did not wait");
        // Nothing left the device made with keys another tab was changing.
        for call in ["/keys/claim", "/sendToDevice/", "/send/"] {
            assert!(sent(&server, call).await.is_empty(), "{call}");
        }
        drop(held);
        tokio::time::timeout(Duration::from_secs(10), sending)
            .await
            .expect("the store was let go")
            .unwrap();
        assert_eq!(sent(&server, "/send/m.room.encrypted").await.len(), 1);
        assert_eq!(sent(&server, "/keys/claim").await.len(), 1);
    }

    #[tokio::test]
    async fn a_tab_that_sent_before_its_first_sync_uploads_no_key_twice() {
        let (server, dir) = with_a_chat().await;
        let one = tab(&server, &dir, Some("tab-one")).await;
        let two = tab(&server, &dir, Some("tab-two")).await;
        send(&two).await.unwrap();
        let before = sent(&server, "/keys/upload").await.len();
        sync(&server, &one).await;
        let between = sent(&server, "/keys/upload").await.len();
        assert!(between > before, "the first tab made keys");
        // Until its lease is over. A tab that finds the store held reads
        // the keys again whatever it knew, and most often finds it free.
        tokio::time::sleep(Duration::from_millis(700)).await;
        sync(&server, &two).await;
        let after = sent(&server, "/keys/upload").await.len();
        assert!(after > between, "and so did the second");
        no_key_was_uploaded_twice(&server).await;
    }

    /// Two that take turns count as they go, and each knows by the count
    /// whether the other had the keys. One that is only opening has none.
    #[tokio::test]
    async fn a_tab_opened_while_another_makes_keys_uploads_none_twice() {
        let (server, dir) = with_a_chat().await;
        let one = tab(&server, &dir, Some("tab-one")).await;
        // It has the count to itself, and leaves it as it is from here on.
        sync(&server, &one).await;
        let two = session(&server, &dir, Some("tab-two")).await;
        // The SDK reads them when they are first asked for, as its own start
        // and anything else may do.
        two.0.encryption().uploaded_key_count().await.unwrap();
        let before = sent(&server, "/keys/upload").await.len();
        sync(&server, &one).await;
        let between = sent(&server, "/keys/upload").await.len();
        assert!(between > before, "the first tab made keys");
        // Until its lease is over, so the second finds the store free.
        tokio::time::sleep(Duration::from_millis(700)).await;
        let two = opened(two, &dir).await;
        sync(&server, &two).await;
        let after = sent(&server, "/keys/upload").await.len();
        assert!(after > between, "and so did the second");
        no_key_was_uploaded_twice(&server).await;
    }

    /// The same, where the first tab had the store before the second looked
    /// at it, and so has nothing to count.
    #[tokio::test]
    async fn a_tab_opened_in_the_middle_of_anothers_sync_uploads_no_key_twice() {
        let (server, dir) = with_a_chat().await;
        let one = tab(&server, &dir, Some("tab-one")).await;
        sync(&server, &one).await;
        let held = one.client.encryption().spin_lock_store(None).await.unwrap();
        assert!(held.is_some());
        let two = session(&server, &dir, Some("tab-two")).await;
        two.0.encryption().uploaded_key_count().await.unwrap();
        let before = sent(&server, "/keys/upload").await.len();
        {
            let _scope = few_keys_left(&server).await;
            let settings = SyncSettings::default();
            let presence = &one.sync_presence;
            sync_once(
                &one.client,
                &one.sync_from,
                &one.members,
                presence,
                settings,
            )
            .await
            .unwrap();
        }
        let between = sent(&server, "/keys/upload").await.len();
        assert!(between > before, "the first tab made keys");
        drop(held);
        // Until its lease is over, so the second finds the store free.
        tokio::time::sleep(Duration::from_millis(700)).await;
        let two = opened(two, &dir).await;
        sync(&server, &two).await;
        let after = sent(&server, "/keys/upload").await.len();
        assert!(after > between, "and so did the second");
        no_key_was_uploaded_twice(&server).await;
    }

    /// The SDK listens for the earlier messages shared with an invite from
    /// the moment the session is back, and only then. Reading the keys again
    /// ends that, so a tab with the store to itself never does.
    #[tokio::test]
    async fn a_tab_alone_keeps_what_listens_to_its_keys() {
        use futures_util::{FutureExt, StreamExt};
        let (server, dir) = with_a_chat().await;
        // Until the lease of the copy that was closed is over.
        tokio::time::sleep(Duration::from_millis(700)).await;
        let only = session(&server, &dir, Some("tab-one")).await;
        let encryption = only.0.encryption();
        let bundles = encryption.historic_room_key_stream().await.unwrap();
        let mut bundles = std::pin::pin!(bundles);
        let only = opened(only, &dir).await;
        send(&only).await.unwrap();
        sync(&server, &only).await;
        sync(&server, &only).await;
        assert!(bundles.next().now_or_never().is_none(), "it has ended");
    }

    /// Reading the keys again, once another tab has had them, does leave the
    /// SDK's streams with nothing to tell. What the lock beside a chat's name
    /// is drawn from is still reported (#414).
    #[tokio::test]
    async fn a_changed_identity_shows_after_another_tab_had_the_store() {
        use futures_util::StreamExt;
        use std::sync::atomic::{AtomicUsize, Ordering::SeqCst};
        let (server, dir) = with_a_chat().await;
        let theo = server
            .client_builder_for_crypto_end_to_end(
                user_id!("@theo:loom.test"),
                device_id!("THEOPHONE"),
            )
            .build()
            .await;
        server.mock_sync().ok_and_run(&theo, |_| {}).await;
        // Until the lease of whoever had the store last is over.
        let lease = Duration::from_millis(700);
        tokio::time::sleep(lease).await;
        let one = tab(&server, &dir, Some("tab-one")).await;
        sync(&server, &one).await;
        let encryption = one.client.encryption();
        let bundles = encryption.historic_room_key_stream().await.unwrap();
        let mut bundles = std::pin::pin!(bundles);
        let reports = Arc::new(AtomicUsize::new(0));
        let seen = reports.clone();
        one.subscribe_trust(move || {
            seen.fetch_add(1, SeqCst);
            true
        })
        .await
        .unwrap();
        let settled = async || {
            let mut last = usize::MAX;
            while reports.load(SeqCst) != last {
                last = reports.load(SeqCst);
                tokio::time::sleep(Duration::from_millis(300)).await;
            }
            last
        };
        tokio::time::sleep(lease).await;
        let two = tab(&server, &dir, Some("tab-two")).await;
        sync(&server, &two).await;
        tokio::time::sleep(lease).await;
        sync(&server, &one).await;
        // The keys were read again, and nothing holds on to those from
        // before: the SDK learns only by the end of its own stream of room
        // keys that it has to listen anew.
        let end = tokio::time::timeout(Duration::from_secs(5), bundles.next()).await;
        assert!(end.expect("the old keys are still held").is_none());

        let before = settled().await;
        theo.encryption()
            .bootstrap_cross_signing(None)
            .await
            .unwrap();
        let his = encryption.request_user_identity(user_id!("@theo:loom.test"));
        assert!(his.await.unwrap().is_some());
        assert!(settled().await > before, "his identity is new");
    }

    /// No one-time key of the device was uploaded with different contents
    /// under an ID it had used.
    async fn no_key_was_uploaded_twice(server: &MatrixMockServer) {
        let uploads = sent(server, "/keys/upload").await;
        let mut keys = HashMap::new();
        for upload in &uploads {
            for (id, key) in upload["one_time_keys"].as_object().into_iter().flatten() {
                // Theo's device counts its keys the same way.
                if key["signatures"]["@mira:loom.test"].is_null() {
                    continue;
                }
                let other = keys.insert(id.clone(), key["key"].clone());
                assert!(other.is_none_or(|k| k == key["key"]), "{id} was forked");
            }
        }
        assert!(!keys.is_empty());
    }

    /// Off the web one process opens a store, so nothing waits for a lease.
    #[tokio::test]
    async fn a_store_of_one_process_has_no_lock() {
        let (server, dir) = with_a_chat().await;
        let only = tab(&server, &dir, None).await;
        assert!(only.shared_store.is_none());
        let lease = only.client.encryption().try_lock_store_once().await;
        assert!(lease.unwrap().is_none());
    }
}
