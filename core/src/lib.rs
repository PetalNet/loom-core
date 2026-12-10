//! Loom core: a thin, UI-agnostic layer over matrix-rust-sdk.
//!
//! Everything the UI needs is exposed as plain data (`RoomSummary`,
//! `TimelineEntry`) plus callbacks that receive full snapshots. The FFI crate
//! (`app/rust`) turns the callbacks into Dart streams.

pub mod actions;
pub mod beeper;
pub mod bridged;

pub use bridged::{BridgeStatus, Tapback};
use bridged::{Bridged, delivery};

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
    ruma::{
        OwnedRoomId,
        events::room::message::{RoomMessageEventContent, RoomMessageEventContentWithoutRelation},
    },
    sliding_sync::VersionBuilder,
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
    let builder = reqwest::Client::builder();
    #[cfg(not(target_family = "wasm"))]
    let builder = builder.tls_certs_only(root_certs());
    Ok(builder.build()?)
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
    /// SQLite directory name (native) or IndexedDB name (web).
    #[serde(default = "default_store")]
    store: String,
}

/// Beeper's Archive, as room account data (see `set_archived`).
pub(crate) const INBOX_DONE: &str = "com.beeper.inbox.done";

fn default_store() -> String {
    "store".to_owned()
}

#[derive(Clone, Debug, Default)]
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
    /// The bridged person's handles (`tel:+1555…`, `mailto:…`) from the DM
    /// ghost's `com.beeper.bridge.identifiers`; empty for groups and Matrix.
    pub dm_identifiers: Vec<String>,
    pub is_direct: bool,
    /// The user flagged the room unread (`m.marked_unread`).
    pub marked_unread: bool,
    pub invite: bool,
    /// A space (`m.room.create` type `m.space`), such as Beeper's
    /// per-account bridge spaces; not a chat.
    pub is_space: bool,
    /// A bridged community channel (a Discord guild or Slack workspace
    /// channel): Channels, not Chats.
    pub is_channel: bool,
    /// The Discord server or Slack workspace a channel belongs to.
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
    /// A Beeper on-device bridge's network (`gvoice`): the messages live on
    /// another device and the server serves no timeline (#146).
    pub local_bridge: Option<String>,
    /// Archived in Beeper (`com.beeper.inbox.done`) with no activity since,
    /// or everyone else left and nothing happened for [`ALONE_ARCHIVE`].
    pub archived: bool,
    /// The network takes reactions: no `com.beeper.room_features` (plain
    /// Matrix), or one whose `reaction` level is partial or full (#35).
    pub reactions: bool,
}

/// An image, video, audio clip or file. `source` is the SDK's `MediaSource`
/// as JSON (plain mxc or encrypted file); pass it back to `media_bytes`.
#[derive(Clone, Debug)]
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
}

#[derive(Clone, Debug)]
pub struct ReadReceipt {
    pub user_id: String,
    pub ts: Option<u64>,
}

/// The event a message replies to, as far as the timeline knows it.
#[derive(Clone, Debug)]
pub struct ReplyQuote {
    pub event_id: String,
    pub sender: Option<String>,
    pub sender_name: Option<String>,
    /// None while the SDK is still fetching it.
    pub body: Option<String>,
    /// The original's photo, video or file, for a thumbnail in the quote.
    pub media: Option<MediaInfo>,
}

#[derive(Clone, Debug)]
pub struct TimelineEntry {
    pub id: String,
    pub sender: String,
    pub sender_name: Option<String>,
    /// The sender's avatar as `MediaSource` JSON for `media_bytes`.
    pub sender_avatar: Option<String>,
    pub body: String,
    pub ts: u64,
    pub is_own: bool,
    /// "text", "notice", "emote", "image", "video", "audio", "file",
    /// "sticker", "utd" (unable to decrypt), "redacted", "state", "other".
    pub kind: String,
    /// None for remote events; "sending", "failed" or "sent" for local echoes.
    /// "failed" is final until `Retry` (same transaction ID) or `Cancel`.
    pub send_state: Option<String>,
    pub event_id: Option<String>,
    pub reply_to: Option<String>,
    pub edited: bool,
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
    pub thread_root: Option<String>,
    /// m.location only: the RFC 5870 `geo:` URI.
    pub geo_uri: Option<String>,
    /// Text, notice and emote messages sent with an HTML `formatted_body`:
    /// that HTML, already sanitized and without its reply fallback.
    pub html: Option<String>,
}

#[derive(Clone, Debug)]
pub struct E2eeStatus {
    pub device_id: String,
    pub recovery: String,
    pub backup: String,
    pub cross_signing_complete: bool,
    pub device_verified: bool,
}

/// Rows the room list must summarize again: rooms a sync or fill touched,
/// or every room.
#[derive(Default)]
struct Stale {
    all: bool,
    rooms: std::collections::HashSet<OwnedRoomId>,
}

/// How often the room list summarizes every room even when nothing marked
/// them, for rules that depend on the clock.
const FULL_REFRESH: std::time::Duration = std::time::Duration::from_secs(300);

pub struct LoomClient {
    client: Client,
    data_dir: PathBuf,
    /// Bumped after every sync response; room list subscribers recompute.
    changes: tokio::sync::watch::Sender<u64>,
    /// The rooms whose row needs summarizing again; see [`Stale`].
    stale: Arc<Mutex<Stale>>,
    syncing: std::sync::atomic::AtomicBool,
    /// Held around every /sync so the loop and push catch-ups never overlap
    /// (overlapping responses decrypt to-device events twice).
    sync_lock: Arc<tokio::sync::Mutex<()>>,
    timelines: Mutex<HashMap<OwnedRoomId, Arc<Timeline>>>,
    /// "room|session" pairs `rescue_utds` already fetched from backup.
    rescued: Arc<Mutex<std::collections::HashSet<String>>>,
    /// "Delete for me": event IDs hidden on this account's devices only.
    pub(crate) hidden: Arc<Mutex<std::collections::HashSet<String>>>,
    /// Events whose bridge failure this process already re-sent, so a second
    /// tap never sends a second copy.
    pub(crate) resent: Mutex<std::collections::HashSet<String>>,
    tasks: Mutex<Vec<JoinHandle<()>>>,
    /// The newest verification request another of this account's devices
    /// sent us, by flow ID.
    pub(crate) incoming_verification: Arc<Mutex<Option<String>>>,
    /// Chats done and total while history is decrypted from the backup
    /// after recovery; None when idle.
    history: Arc<Mutex<Option<(u32, u32)>>>,
    fill: Arc<Mutex<FillState>>,
}

/// Session record and SDK store. Native keeps both under the app's private
/// directory; the browser keeps the record in localStorage and the SDK store
/// in IndexedDB.
mod disk {
    use std::path::Path;

    #[cfg(not(target_family = "wasm"))]
    pub fn read(dir: &Path) -> Option<String> {
        std::fs::read_to_string(dir.join("session.json")).ok()
    }

    #[cfg(not(target_family = "wasm"))]
    pub fn write(dir: &Path, raw: &str) -> anyhow::Result<()> {
        std::fs::create_dir_all(dir)?;
        Ok(std::fs::write(dir.join("session.json"), raw)?)
    }

    #[cfg(target_family = "wasm")]
    fn storage() -> anyhow::Result<web_sys::Storage> {
        web_sys::window()
            .and_then(|w| w.local_storage().ok().flatten())
            .ok_or_else(|| anyhow::anyhow!("localStorage unavailable"))
    }

    #[cfg(target_family = "wasm")]
    pub fn read(dir: &Path) -> Option<String> {
        storage()
            .ok()?
            .get_item(&format!("{}/session.json", dir.display()))
            .ok()
            .flatten()
    }

    #[cfg(target_family = "wasm")]
    pub fn write(dir: &Path, raw: &str) -> anyhow::Result<()> {
        storage()?
            .set_item(&format!("{}/session.json", dir.display()), raw)
            .map_err(|e| anyhow::anyhow!("localStorage: {e:?}"))
    }

    /// A new device must not reuse another device's crypto store. Native
    /// deletes it; the browser gives each login its own IndexedDB name.
    pub fn fresh_store(dir: &Path) -> String {
        #[cfg(not(target_family = "wasm"))]
        {
            let _ = std::fs::remove_dir_all(dir.join("store"));
            "store".to_owned()
        }
        #[cfg(target_family = "wasm")]
        {
            let ms: u64 = matrix_sdk::ruma::MilliSecondsSinceUnixEpoch::now().0.into();
            format!("{}-{ms}", dir.display())
        }
    }
}

async fn build_client(data_dir: &Path, store: &str, homeserver: &str) -> Result<Client> {
    let builder = Client::builder().homeserver_url(homeserver);
    #[cfg(not(target_family = "wasm"))]
    let builder = {
        std::fs::create_dir_all(data_dir)?;
        builder
            .disable_built_in_root_certificates()
            .add_root_certificates(root_certs())
            .sqlite_store(data_dir.join(store), None)
    };
    #[cfg(target_family = "wasm")]
    let builder = {
        let _ = data_dir;
        builder.indexeddb_store(store, None)
    };
    // Beeper (hungryserv) serves MSC4186 at
    // /_matrix/client/unstable/org.matrix.simplified_msc3575/sync but does not
    // advertise it in /versions, so discovery would fail: force it.
    Ok(builder
        .sliding_sync_version_builder(VersionBuilder::Unstable)
        .with_encryption_settings(EncryptionSettings {
            auto_enable_cross_signing: false,
            backup_download_strategy: BackupDownloadStrategy::AfterDecryptionFailure,
            auto_enable_backups: false,
        })
        .handle_refresh_tokens()
        .build()
        .await
        .sdk()?)
}

/// Where an account signs in, found before asking for a password.
pub struct LoginServer {
    /// The homeserver's client URL.
    pub homeserver: String,
    /// It offers `m.login.password`.
    pub password: bool,
    /// It is Beeper's, whose clients sign in with an emailed code.
    pub beeper: bool,
}

/// Resolves the homeserver for a sign-in: a full Matrix ID's server name
/// wins over the typed homeserver, and either may be a server name (looked up
/// through `.well-known/matrix/client`) or a URL. Then reads its login flows.
pub async fn discover_login(user: &str, homeserver: &str) -> Result<LoginServer> {
    let user = user.trim();
    let server = match user.strip_prefix('@').and_then(|u| u.split_once(':')) {
        Some((_, server)) if !server.is_empty() => server.to_owned(),
        _ => homeserver.trim().trim_end_matches('/').to_owned(),
    };
    if server.is_empty() {
        anyhow::bail!("no homeserver");
    }
    let builder = Client::builder().server_name_or_homeserver_url(&server);
    #[cfg(not(target_family = "wasm"))]
    let builder = builder
        .disable_built_in_root_certificates()
        .add_root_certificates(root_certs());
    let client = builder.build().await.sdk().context("discovery")?;
    let flows = client
        .matrix_auth()
        .get_login_types()
        .await
        .sdk()
        .context("login flows")?;
    use matrix_sdk::ruma::api::client::session::get_login_types::v3::LoginType;
    let homeserver = client.homeserver().to_string();
    Ok(LoginServer {
        beeper: client.homeserver().host_str() == Some("matrix.beeper.com"),
        password: flows
            .flows
            .iter()
            .any(|f| matches!(f, LoginType::Password(_))),
        homeserver,
    })
}

impl LoomClient {
    fn new(client: Client, data_dir: PathBuf) -> Self {
        let incoming: Arc<Mutex<Option<String>>> = Default::default();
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
        Self {
            client,
            data_dir,
            changes: tokio::sync::watch::channel(0).0,
            stale: Default::default(),
            syncing: Default::default(),
            sync_lock: Default::default(),
            timelines: Mutex::new(HashMap::new()),
            rescued: Default::default(),
            hidden: Default::default(),
            incoming_verification: incoming,
            history: Default::default(),
            fill: Default::default(),
            resent: Default::default(),
            tasks: Mutex::new(Vec::new()),
        }
    }

    /// Restores the session this app saved earlier, if any.
    pub async fn restore(data_dir: impl AsRef<Path>) -> Result<Option<Self>> {
        let data_dir = data_dir.as_ref().to_path_buf();
        let Some(raw) = disk::read(&data_dir) else {
            return Ok(None);
        };
        let s: StoredSession = serde_json::from_str(&raw)?;
        let start = Instant::now();
        let client = build_client(&data_dir, &s.store, &s.homeserver).await?;
        let opened = Instant::now();
        client
            .restore_session(MatrixSession {
                meta: SessionMeta {
                    user_id: s.user_id.parse()?,
                    device_id: s.device_id.into(),
                },
                tokens: SessionTokens {
                    access_token: s.access_token,
                    refresh_token: None,
                },
            })
            .await
            .sdk()?;
        info!(
            store_client_ms = (opened - start).as_millis() as u64,
            restore_crypto_ms = opened.elapsed().as_millis() as u64,
            "restored session"
        );
        Ok(Some(Self::new(client, data_dir)))
    }

    /// Logs in with a JWT (Beeper's `org.matrix.login.jwt`) as a new device.
    pub async fn login_jwt(
        data_dir: impl AsRef<Path>,
        homeserver: &str,
        jwt: &str,
        device_name: &str,
    ) -> Result<Self> {
        let mut data = serde_json::Map::new();
        data.insert("token".into(), jwt.into());
        Self::login(data_dir.as_ref(), homeserver, |c| async move {
            Ok(c.matrix_auth()
                .login_custom("org.matrix.login.jwt", data)?
                .initial_device_display_name(device_name)
                .send()
                .await
                .sdk()
                .context("org.matrix.login.jwt")?)
        })
        .await
    }

    /// Logs in with a Matrix ID or localpart and password as a new device.
    pub async fn login_password(
        data_dir: impl AsRef<Path>,
        homeserver: &str,
        user: &str,
        password: &str,
        device_name: &str,
    ) -> Result<Self> {
        Self::login(data_dir.as_ref(), homeserver, |c| async move {
            Ok(c.matrix_auth()
                .login_username(user, password)
                .initial_device_display_name(device_name)
                .send()
                .await
                .sdk()
                .context("m.login.password")?)
        })
        .await
    }

    async fn login<F, Fut>(data_dir: &Path, homeserver: &str, send: F) -> Result<Self>
    where
        F: FnOnce(Client) -> Fut,
        Fut: Future<Output = Result<matrix_sdk::ruma::api::client::session::login::v3::Response>>,
    {
        let store = disk::fresh_store(data_dir);
        let client = build_client(data_dir, &store, homeserver).await?;
        let resp = send(client.clone()).await?;
        let stored = StoredSession {
            homeserver: client.homeserver().to_string(),
            user_id: resp.user_id.to_string(),
            device_id: resp.device_id.to_string(),
            access_token: resp.access_token.clone(),
            store,
        };
        // Spike only: plaintext token in the app's private storage. Phase 1
        // should wrap it with Android Keystore (and WebCrypto on the web).
        disk::write(data_dir, &serde_json::to_string(&stored)?)?;
        info!(user = %stored.user_id, device = %stored.device_id, "logged in");
        Ok(Self::new(client, data_dir.to_path_buf()))
    }

    pub fn user_id(&self) -> String {
        self.client
            .user_id()
            .map(|u| u.to_string())
            .unwrap_or_default()
    }

    /// This account's avatar as a `media_bytes` source: the cached one,
    /// else the server's.
    pub async fn own_avatar(&self) -> Option<String> {
        let account = self.client.account();
        let url = match account.get_cached_avatar_url().await {
            Ok(Some(u)) => Some(u),
            _ => account.get_avatar_url().await.ok().flatten(),
        };
        url.and_then(|u| avatar_source(&u))
    }

    pub fn data_dir(&self) -> &Path {
        &self.data_dir
    }

    pub fn client(&self) -> &Client {
        &self.client
    }

    /// Starts the classic `/v3/sync` loop. Beeper's sliding sync only returns
    /// its Synapse rooms, not the bridged `beeper.local` ones, so Loom uses
    /// v3 everywhere. Reports "running" at once (the store already holds the
    /// rooms from the last run), "synced" once the first response is in,
    /// then "error: …"/"running" as requests fail and recover.
    pub async fn start_sync(
        &self,
        on_state: impl Fn(String) + SendOutsideWasm + SyncOutsideWasm + 'static,
    ) -> Result<()> {
        use std::sync::atomic::Ordering;
        if self.syncing.swap(true, Ordering::SeqCst) {
            on_state("running".to_owned());
            return Ok(());
        }
        let client = self.client.clone();
        let changes = self.changes.clone();
        let stale = self.stale.clone();
        let lock = self.sync_lock.clone();
        on_state("running".to_owned());
        self.spawn(async move {
            let settings = SyncSettings::default().timeout(std::time::Duration::from_secs(30));
            let mut failing = false;
            let mut synced = false;
            let mut backoff = 1;
            loop {
                let res = {
                    let _g = lock.lock().await;
                    client.sync_once(settings.clone()).await
                };
                match res {
                    Ok(res) => {
                        {
                            let mut s = stale.lock().unwrap();
                            let r = &res.rooms;
                            s.rooms.extend(
                                r.joined
                                    .keys()
                                    .chain(r.left.keys())
                                    .chain(r.invited.keys())
                                    .chain(r.knocked.keys())
                                    .cloned(),
                            );
                            // Global account data (m.direct, pin order,
                            // bridge state) can change any row.
                            s.all |= !res.account_data.is_empty();
                        }
                        // A network error disables only that room's queue;
                        // the server is reachable again, so resume it (same
                        // transaction IDs, so nothing is sent twice).
                        if !client.send_queue().is_enabled() {
                            client.send_queue().set_enabled(true).await;
                        }
                        for room in client.joined_rooms() {
                            let q = room.send_queue();
                            if !q.is_enabled() {
                                q.set_enabled(true);
                            }
                        }
                        if failing {
                            failing = false;
                            on_state("running".to_owned());
                        }
                        backoff = 1;
                        changes.send_modify(|n| *n += 1);
                        if !synced {
                            synced = true;
                            on_state("synced".to_owned());
                        }
                    }
                    Err(e) => {
                        warn!("sync: {e}");
                        if !failing {
                            failing = true;
                            on_state(format!("error: {e}"));
                        }
                        sleep(std::time::Duration::from_secs(backoff)).await;
                        backoff = (backoff * 2).min(30);
                    }
                }
            }
        });
        Ok(())
    }

    /// Runs one short sync when no sync loop is running, such as when a push
    /// arrives while the app is closed, so room keys and the event are known.
    pub async fn catch_up(&self) -> Result<()> {
        if self.syncing.load(std::sync::atomic::Ordering::SeqCst) {
            return Ok(());
        }
        // When another sync holds the lock, waiting for it is enough: it
        // fetches the same events.
        let Ok(_g) = self.sync_lock.try_lock() else {
            drop(self.sync_lock.lock().await);
            return Ok(());
        };
        self.client
            .sync_once(SyncSettings::default().timeout(std::time::Duration::ZERO))
            .await
            .sdk()?;
        Ok(())
    }

    fn spawn(&self, fut: impl Future<Output = ()> + SendOutsideWasm + 'static) {
        #[cfg(not(target_family = "wasm"))]
        let task = runtime().spawn(fut);
        #[cfg(target_family = "wasm")]
        let task = matrix_sdk_common::executor::spawn(fut);
        self.tasks.lock().unwrap().push(task);
    }

    /// Calls `on_rooms` with every joined and invited room, newest activity
    /// first, now and after every sync response.
    pub async fn subscribe_rooms(
        &self,
        on_rooms: impl Fn(Vec<RoomSummary>) + SendOutsideWasm + SyncOutsideWasm + 'static,
    ) -> Result<()> {
        let client = self.client.clone();
        let mut changes = self.changes.subscribe();
        let mut notable = client.room_info_notable_update_receiver();
        let stale = self.stale.clone();
        let fill = self.fill.clone();
        self.spawn(async move {
            use matrix_sdk_base::RoomInfoNotableUpdateReasons as R;
            let started = Instant::now();
            let mut first = true;
            let mut listening = std::collections::HashSet::new();
            // Summarizing a room reads its state, tags, m.direct and members
            // from the store: dozens of IndexedDB round trips on the web,
            // each through the page's only thread. Redoing every room on
            // every sync pinned the page for seconds when a backlog of syncs
            // arrived, such as on returning to a background tab (#100). Only
            // rooms a change touched are summarized again; a full pass runs
            // first, on global account data, and every few minutes so
            // time-based rules (archiving quiet rooms) catch up.
            let mut rows: HashMap<OwnedRoomId, RoomSummary> = HashMap::new();
            let mut full_at = started;
            loop {
                changes.mark_unchanged();
                let (all, touched) = {
                    let mut s = stale.lock().unwrap();
                    let all = std::mem::take(&mut s.all)
                        || rows.is_empty()
                        || full_at.elapsed() > FULL_REFRESH;
                    (all, std::mem::take(&mut s.rooms))
                };
                if all {
                    full_at = Instant::now();
                }
                let latest = client.latest_events().await;
                let accounts = client
                    .account()
                    .account_data_raw("com.beeper.bridge_state".into())
                    .await
                    .ok()
                    .flatten()
                    .and_then(|raw| raw.deserialize_as::<serde_json::Value>().ok())
                    .unwrap_or_default();
                let mut out = Vec::new();
                for room in client
                    .joined_rooms()
                    .into_iter()
                    .chain(client.invited_rooms())
                {
                    if let Some(latest) = latest
                        && !listening.contains(room.room_id())
                        && matches!(latest.listen_to_room(room.room_id()).await, Ok(true))
                    {
                        listening.insert(room.room_id().to_owned());
                    }
                    let id = room.room_id();
                    let mut row = match rows.get(id) {
                        Some(row) if !all && !touched.contains(id) => row.clone(),
                        _ => {
                            let row = summarize(&room, &accounts).await;
                            rows.insert(id.to_owned(), row.clone());
                            row
                        }
                    };
                    // A fill that failed or timed out touches no room, so
                    // this is read on every pass, not cached with the row.
                    row.preview_settled |= fill.lock().unwrap().tried(id);
                    out.push(row);
                }
                rows.retain(|id, _| out.iter().any(|r| r.id == id.as_str()));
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
                on_rooms(out);
                // After a sync, or when a room's latest event changes (it is
                // computed in the background, and `fill_preview` fetches it).
                let mark = |u: &matrix_sdk_base::RoomInfoNotableUpdate| {
                    stale.lock().unwrap().rooms.insert(u.room_id.clone());
                };
                let latest_changed = async {
                    loop {
                        match notable.recv().await {
                            Ok(u) => {
                                mark(&u);
                                if u.reasons.contains(R::LATEST_EVENT) {
                                    return true;
                                }
                            }
                            Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => {
                                stale.lock().unwrap().all = true;
                                return true;
                            }
                            Err(_) => return false,
                        }
                    }
                };
                tokio::select! {
                    r = changes.changed() => if r.is_err() { break },
                    open = latest_changed => {
                        if !open { break }
                        // Coalesce a burst of updates into one rebuild.
                        sleep(std::time::Duration::from_millis(300)).await;
                        while let Ok(u) = notable.try_recv() {
                            mark(&u);
                        }
                    }
                }
            }
        });
        Ok(())
    }

    /// For a room with no previewable latest event, fetches its newest
    /// events once so the room list gets a preview and time without the
    /// room being opened. Gives up after [`FILL_TIMEOUT`]: the room then
    /// keeps an empty preview and counts as done, so one stuck room never
    /// holds up the rest.
    pub async fn fill_preview(&self, room_id: &str) -> Result<()> {
        let room = self.room(room_id)?;
        // Lazy loading skips the member events that name who left.
        if is_alone(&room) && !room.are_members_synced() && room.sync_members().await.is_ok() {
            self.stale
                .lock()
                .unwrap()
                .rooms
                .insert(room.room_id().to_owned());
            self.changes.send_modify(|n| *n += 1);
        }
        // A latest event timestamp alone is not a preview: rooms whose newest
        // events are state, membership, receipts or unknown types have one and
        // no text.
        if local_bridge(room.room_id()).is_some() || has_preview(&room).await {
            return Ok(());
        }
        {
            let mut fill = self.fill.lock().unwrap();
            if !fill.can_fetch(room.room_id()) {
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
                if seen.iter().find_map(fallback).is_some() {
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
                fill.completed.insert(room.room_id().to_owned());
                fill.failed_at.remove(room.room_id());
            } else {
                fill.failed_at
                    .insert(room.room_id().to_owned(), Instant::now());
            }
        }
        if !matches!(&res, Ok(Ok(_))) {
            // The room list stops showing this room as loading (#330).
            self.changes.send_modify(|n| *n += 1);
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
        self.stale
            .lock()
            .unwrap()
            .rooms
            .insert(room.room_id().to_owned());
        self.changes.send_modify(|n| *n += 1);
        rescue_utds(&self.client, &self.rescued, room.room_id(), &events).await;
        Ok(())
    }

    /// Fills the preview of every joined room that has none,
    /// [`FILL_CONCURRENCY`] rooms at a time, including rooms that arrive
    /// while it runs. Progress is a hint for the room list: the list is
    /// usable throughout.
    pub async fn fill_previews(&self) {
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
        loop {
            let mut todo = Vec::new();
            for room in self.client.joined_rooms() {
                // A local bridge's room has no timeline to fetch, but its
                // members still name it.
                if !room.is_space()
                    && self.fill.lock().unwrap().can_fetch(room.room_id())
                    && (local_bridge(room.room_id()).is_none() && !has_preview(&room).await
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
        let room = self.room(room_id)?;
        if let Some(t) = self.timelines.lock().unwrap().get(room.room_id()) {
            return Ok(t.clone());
        }
        let t = Arc::new(room.timeline().await.sdk()?);
        self.timelines
            .lock()
            .unwrap()
            .insert(room.room_id().to_owned(), t.clone());
        Ok(t)
    }

    /// Calls `on_items` with the full timeline (oldest first) on every change.
    pub async fn subscribe_timeline(
        &self,
        room_id: &str,
        on_items: impl Fn(Vec<TimelineEntry>) + SendOutsideWasm + SyncOutsideWasm + 'static,
    ) -> Result<()> {
        let tl = self.timeline(room_id).await?;
        let room = self.room(room_id)?;
        let (mut items, stream) = tl.subscribe().await;
        let mut fetched = std::collections::HashSet::new();
        let me = self.client.user_id().map(ToOwned::to_owned);
        fetch_replies(&tl, &items, &mut fetched);
        self.load_hidden().await;
        let hidden = self.hidden.clone();
        let visible = move |e: &TimelineEntry| {
            e.event_id
                .as_ref()
                .is_none_or(|id| !hidden.lock().unwrap().contains(id))
        };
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
        let me_str = me.as_ref().map(|m| m.to_string()).unwrap_or_default();
        let bridged = Bridged::new(&me_str, &bots, &events)
            .with_receipts(author_receipts(&room, &items, me.as_deref()).await);
        on_items(
            items
                .iter()
                .filter_map(|i| entry(i, me.as_deref(), &bridged))
                .filter(&visible)
                .collect(),
        );
        rescue_utds(&self.client, &self.rescued, room.room_id(), &events).await;
        let (client, rescued, room_id) = (
            self.client.clone(),
            self.rescued.clone(),
            room.room_id().to_owned(),
        );
        self.spawn(async move {
            let _keep = cache.1;
            futures_util::pin_mut!(stream);
            let mut cache_open = true;
            let mut ended = false;
            while !ended {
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
                        }
                        () = quiet => break,
                    }
                    window.get_or_insert_with(|| {
                        Box::pin(sleep(std::time::Duration::from_millis(30)))
                    });
                }
                if ended && window.is_none() {
                    break;
                }
                fetch_replies(&tl, &items, &mut fetched);
                let events = cache.0.events().await.unwrap_or_default();
                let bridged = Bridged::new(&me_str, &bots, &events)
                    .with_receipts(author_receipts(&room, &items, me.as_deref()).await);
                on_items(
                    items
                        .iter()
                        .filter_map(|i| entry(i, me.as_deref(), &bridged))
                        .filter(&visible)
                        .collect(),
                );
                rescue_utds(&client, &rescued, &room_id, &events).await;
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
        self.spawn(async move {
            let _guard = guard;
            loop {
                let ids = match rx.recv().await {
                    Ok(ids) => ids,
                    Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => continue,
                    Err(_) => break,
                };
                let mut typers = Vec::new();
                for id in ids {
                    let member = room.get_member_no_sync(&id).await.ok().flatten();
                    typers.push(Typer {
                        user_id: id.to_string(),
                        name: member
                            .as_ref()
                            .map_or_else(|| id.localpart().to_owned(), |m| m.name().to_owned()),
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

    /// Back-paginates; returns true when the start of the room is reached.
    pub async fn paginate_back(&self, room_id: &str, count: u16) -> Result<bool> {
        Ok(self
            .timeline(room_id)
            .await?
            .paginate_backwards(count)
            .await
            .sdk()?)
    }

    pub async fn send_text(&self, room_id: &str, body: &str) -> Result<()> {
        self.timeline(room_id)
            .await?
            .send(markdown_message(body).with_relation(None).into())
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
        let accounts = self
            .client
            .account()
            .account_data_raw("com.beeper.bridge_state".into())
            .await
            .ok()
            .flatten()
            .and_then(|raw| raw.deserialize_as::<serde_json::Value>().ok())
            .unwrap_or_default();
        let mut people = joined_people(&room, &bridge_info(&room, &accounts).await.excluded).await;
        people.sort_by_key(|p| p.name.to_lowercase());
        Ok(people)
    }

    /// Sends an m.location message; `geo_uri` is an RFC 5870 `geo:` URI.
    pub async fn send_location(&self, room_id: &str, body: &str, geo_uri: &str) -> Result<()> {
        use matrix_sdk::ruma::events::room::message::{LocationMessageEventContent, MessageType};
        let content = LocationMessageEventContent::new(body.to_owned(), geo_uri.to_owned());
        self.timeline(room_id)
            .await?
            .send(RoomMessageEventContent::new(MessageType::Location(content)).into())
            .await
            .sdk()?;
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

    pub async fn e2ee_status(&self) -> Result<E2eeStatus> {
        let enc = self.client.encryption();
        let cs = enc.cross_signing_status().await;
        let dev = enc.get_own_device().await?;
        Ok(E2eeStatus {
            device_id: self
                .client
                .device_id()
                .map(|d| d.to_string())
                .unwrap_or_default(),
            recovery: format!("{:?}", enc.recovery().state()),
            backup: format!("{:?}", enc.backups().state()),
            cross_signing_complete: cs.map(|c| c.is_complete()).unwrap_or(false),
            // The SDK always trusts its own device locally, so
            // `Device::is_verified` is true for every fresh session. Ask
            // whether our identity cross-signed it (after recovery or
            // interactive verification), from the store, as the SDK does:
            // its `verification_state()` is still Unknown until a startup
            // task runs, and the unlock step asks before the first sync.
            device_verified: dev.is_some_and(|d| d.is_cross_signed_by_owner()),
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
fn avatar_source(url: &matrix_sdk::ruma::MxcUri) -> Option<String> {
    serde_json::to_string(&matrix_sdk::ruma::events::room::MediaSource::Plain(
        url.to_owned(),
    ))
    .ok()
}

/// Someone typing in a room: their user ID, display name and avatar.
#[derive(Clone, Debug)]
pub struct Typer {
    pub user_id: String,
    pub name: String,
    pub avatar: Option<String>,
}

fn profile_name(p: &TimelineDetails<Profile>) -> Option<String> {
    match p {
        TimelineDetails::Ready(p) => p.display_name.clone(),
        _ => None,
    }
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

/// Markdown text whose matrix.to user links are mentions (#140): they go in
/// `m.mentions`, so those people are notified, and the plain body shows each
/// link's label instead of the link.
pub(crate) fn markdown_message(body: &str) -> RoomMessageEventContentWithoutRelation {
    use matrix_sdk::ruma::{OwnedUserId, events::Mentions};
    let content = RoomMessageEventContentWithoutRelation::text_markdown(body);
    let links = mention_links(body);
    let users: std::collections::BTreeSet<OwnedUserId> = links
        .iter()
        .filter_map(|(_, _, user)| OwnedUserId::try_from(*user).ok())
        .collect();
    if users.is_empty() {
        return content;
    }
    let mut plain = body.to_owned();
    for (range, label, _) in links.iter().rev() {
        plain.replace_range(range.clone(), label);
    }
    let mut content = content.add_mentions(Mentions::with_user_ids(users));
    if let MessageType::Text(t) = &mut content.msgtype {
        t.body = plain;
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
    fn walk(node: NodeRef, pre: bool, out: &mut String) {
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
            walk(child, pre || name == "pre", out);
        }
        if block && !out.ends_with('\n') {
            out.push('\n');
        }
    }
    let mut out = String::new();
    for node in Html::parse(html).children() {
        walk(node, false, &mut out);
    }
    out.lines()
        .map(str::trim)
        .filter(|l| !l.is_empty())
        .collect::<Vec<_>>()
        .join("\n")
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
            MsgLikeKind::UnableToDecrypt(_) => ("utd".into(), "🔒 Unable to decrypt".into()),
            MsgLikeKind::Redacted => ("redacted".into(), "(deleted)".into()),
            MsgLikeKind::Sticker(s) => ("sticker".into(), s.content().body.clone()),
            MsgLikeKind::Poll(_) => ("other".into(), "(poll)".into()),
            _ => ("other".into(), "(unsupported message)".into()),
        },
        TimelineItemContent::MembershipChange(m) => ("state".into(), {
            use matrix_sdk_ui::timeline::MembershipChange as C;
            let who = m.display_name().unwrap_or_else(|| m.user_id().to_string());
            let what = match m.change() {
                Some(C::Joined | C::InvitationAccepted | C::KnockAccepted) => "joined",
                Some(C::Left) => "left",
                Some(C::Invited) => "was invited",
                Some(C::Kicked | C::KickedAndBanned) => "was removed",
                Some(C::Banned) => "was banned",
                Some(C::InvitationRejected | C::InvitationRevoked) => "declined",
                _ => "updated membership",
            };
            format!("{who} {what}")
        }),
        TimelineItemContent::ProfileChange(_) => ("state".into(), "profile changed".into()),
        TimelineItemContent::OtherState(s) => {
            ("state".into(), format!("{:?}", s.content().event_type()))
        }
        _ => ("other".into(), "(unsupported event)".into()),
    }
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

/// Room list previews read "📷 Photo" rather than a bridge's file name.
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
        "image" => "📷 Photo".into(),
        "video" => "🎥 Video".into(),
        "audio" => "🎤 Audio".into(),
        "file" => format!("📎 {body}"),
        "sticker" => "Sticker".into(),
        "redacted" => "Message deleted".into(),
        // Bridges sometimes send a message with no text (Google Voice MMS).
        _ if body.trim().is_empty() => "Message".into(),
        _ => body,
    }
}

fn media_info(c: &TimelineItemContent) -> Option<MediaInfo> {
    use matrix_sdk::ruma::events::room::MediaSource;
    let src = |s: &MediaSource| serde_json::to_string(s).ok();
    let msg = c.as_message()?;
    let n = |v: Option<matrix_sdk::ruma::UInt>| v.map(|v| u64::from(v));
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
    })
}

/// Asks the SDK once for each replied-to event the timeline doesn't have.
fn fetch_replies(
    tl: &Arc<Timeline>,
    items: &Vector<Arc<TimelineItem>>,
    fetched: &mut std::collections::HashSet<String>,
) {
    for item in items.iter() {
        let Some(ev) = item.as_event() else { continue };
        let Some(reply) = ev.content().in_reply_to() else {
            continue;
        };
        if !matches!(reply.event, TimelineDetails::Unavailable) {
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
        #[cfg(not(target_family = "wasm"))]
        runtime().spawn(fut);
        #[cfg(target_family = "wasm")]
        matrix_sdk_common::executor::spawn(fut);
    }
}

/// Latest read receipt of each author whose message carries one of our
/// reactions, for the tapback "seen" step.
async fn author_receipts(
    room: &matrix_sdk::Room,
    items: &eyeball_im::Vector<Arc<TimelineItem>>,
    me: Option<&matrix_sdk::ruma::UserId>,
) -> HashMap<String, (String, Option<u64>)> {
    use matrix_sdk::ruma::events::receipt::{ReceiptThread, ReceiptType};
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
        let mut best: Option<(String, Option<u64>)> = None;
        for thread in [ReceiptThread::Unthreaded, ReceiptThread::Main] {
            if let Ok(Some((id, r))) = room.load_user_receipt(ReceiptType::Read, &thread, &a).await
            {
                let ts = r.ts.map(|t| t.0.into());
                if best.as_ref().is_none_or(|(_, b)| ts > *b) {
                    best = Some((id.to_string(), ts));
                }
            }
        }
        if let Some(b) = best {
            out.insert(a.to_string(), b);
        }
    }
    out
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
        SendingFailed { .. } => "failed",
        Sent { .. } => "sent",
    }
    .to_owned()
}

fn entry(
    item: &Arc<TimelineItem>,
    me: Option<&matrix_sdk::ruma::UserId>,
    bridged: &Bridged,
) -> Option<TimelineEntry> {
    let ev = item.as_event()?;
    let (kind, body) = content_text(ev.content());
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
    let reply = ev.content().in_reply_to().map(|r| {
        let (sender, sender_name, body, media) = match &r.event {
            TimelineDetails::Ready(e) => (
                Some(e.sender.to_string()),
                profile_name(&e.sender_profile),
                // The SDK leaves `in_reply_to` empty on embedded events, so a
                // quoted reply's own fallback survives `content_text`.
                Some(strip_reply_fallback(&preview_text(&e.content)).to_owned()),
                media_info(&e.content),
            ),
            _ => (None, None, None, None),
        };
        ReplyQuote {
            event_id: r.event_id.to_string(),
            sender,
            sender_name,
            body,
            media,
        }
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
        sender_name: profile_name(ev.sender_profile()),
        sender_avatar: match ev.sender_profile() {
            TimelineDetails::Ready(p) => p.avatar_url.as_ref().and_then(|u| avatar_source(u)),
            _ => None,
        },
        body,
        ts: ev.timestamp().0.into(),
        is_own: ev.is_own(),
        kind,
        event_id: ev.event_id().map(ToString::to_string),
        reply_to: reply.as_ref().map(|r| r.event_id.clone()),
        edited: ev.content().as_message().is_some_and(|m| m.is_edited()),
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
        send_state,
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
        thread_root: ev.content().thread_root().map(|e| e.to_string()),
        geo_uri: ev.content().as_message().and_then(|m| match m.msgtype() {
            MessageType::Location(l) => Some(l.geo_uri.clone()),
            _ => None,
        }),
        html: ev
            .content()
            .as_message()
            .and_then(|m| html_body(m.msgtype())),
    })
}

/// Reads a state event's raw content without a typed schema, since bridge
/// metadata uses unstable keys.
async fn raw_state(room: &matrix_sdk::Room, kind: &str) -> Vec<serde_json::Value> {
    use matrix_sdk::deserialized_responses::RawAnySyncOrStrippedState as R;
    room.get_state_events(StateEventType::from(kind))
        .await
        .unwrap_or_default()
        .into_iter()
        .filter_map(|e| match e {
            R::Sync(raw) => raw.deserialize_as::<serde_json::Value>().ok(),
            R::Stripped(raw) => raw.deserialize_as::<serde_json::Value>().ok(),
        })
        .collect()
}

/// The bridge bots allowed to report delivery status in this room.
pub(crate) async fn bridge_bots(room: &matrix_sdk::Room) -> std::collections::HashSet<String> {
    let mut bots = std::collections::HashSet::new();
    for kind in ["m.bridge", "uk.half-shot.bridge"] {
        for e in raw_state(room, kind).await {
            // mautrix sends m.bridge as the bot or, in DMs, as the ghost; both
            // live on the bridge's server. A member elsewhere can't name a bot.
            let server = |u: &str| u.split_once(':').map(|(_, s)| s.to_owned());
            if let Some(b) = e["content"]["bridgebot"].as_str()
                && server(b).is_some()
                && server(b) == e["sender"].as_str().and_then(server)
            {
                bots.insert(b.to_owned());
            }
        }
    }
    bots
}

/// Bridge metadata from room state: the network (`m.bridge` protocol ID),
/// whether the bridge calls the room a DM, and the DM ghost's handles.
struct Bridge {
    network: String,
    direct: Option<bool>,
    name: Option<String>,
    peer: Option<matrix_sdk_base::RoomHero>,
    excluded: std::collections::HashSet<String>,
    /// A guild or workspace channel, not a DM or group DM: Discord and Slack
    /// set the guild or workspace as `network` and mark DMs and group DMs as
    /// room_type dm (bridgev2 Slack also gives its DMs the workspace).
    channel: bool,
    server: Option<String>,
    /// Every other member is a bridge bot: a bridge's management chat.
    bot: bool,
    identifiers: Vec<String>,
}

async fn bridge_info(room: &matrix_sdk::Room, accounts: &serde_json::Value) -> Bridge {
    let mut network = None;
    let mut dm = false;
    let mut channel = false;
    let mut server = None;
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
    for kind in ["m.bridge", "uk.half-shot.bridge", "com.beeper.bridge"] {
        for e in raw_state(room, kind).await {
            let c = &e["content"];
            if c.as_object().is_none_or(|c| c.is_empty()) {
                continue;
            }
            bridged = true;
            legacy_dm |= c["com.beeper.room_type"] == "dm";
            if kind != "com.beeper.bridge" {
                dm |= c["com.beeper.room_type"] == "dm";
                if c["protocol"]["id"]
                    .as_str()
                    .is_some_and(|p| p.contains("discord") || p.starts_with("slack"))
                    && c["network"]["id"].as_str().is_some_and(|g| !g.is_empty())
                    && c["com.beeper.room_type"] != "dm"
                    && !matches!(
                        c["com.beeper.room_type.v2"].as_str(),
                        Some("dm" | "group_dm" | "space")
                    )
                {
                    channel = true;
                    server = server.or_else(|| {
                        c["network"]["displayname"]
                            .as_str()
                            .filter(|n| !n.is_empty())
                            .map(ToOwned::to_owned)
                    });
                }
            }
            if let Some(t) = c["com.beeper.room_type.v2"].as_str() {
                direct = Some(t == "dm");
            }
            let account = c["com.beeper.bridge_name"]
                .as_str()
                .and_then(|k| accounts["bridges"].get(k));
            // Beeper's per-account rooms carry a bridge UUID, not a protocol.
            let id = c["protocol"]["id"]
                .as_str()
                .filter(|id| !id.is_empty() && !(id.len() == 36 && id.matches('-').count() == 4));
            if network.is_none() {
                network = id
                    .or_else(|| account?["bridgeState"]["bridgeType"].as_str())
                    .map(str::to_owned);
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
                if bot_network.is_none() && !name.is_empty() {
                    bot_network = Some(name.to_owned());
                }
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
    let mut identifiers = Vec::new();
    let mut peers = Vec::new();
    let (mut others, mut bots) = (0, 0);
    let mut own_join = false;
    let joined = room.joined_members_count();
    // Server/management classification keeps its original bounded scan.
    let classify_roster = dm || joined <= 4;
    if classify_roster || (bridged && (direct == Some(true) || room.name().is_none())) {
        for m in raw_state(room, "m.room.member").await {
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
                            .filter(|s| !s.is_empty())
                            .unwrap_or(id.localpart())
                            .to_owned(),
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
    // A bot may be the only *known* peer in a lazy-loaded room. Only move
    // the room out of Chats when its joined roster accounts for the summary.
    let bot = classify_roster
        && !dm
        && !channel
        && room.state() == matrix_sdk::RoomState::Joined
        && room.is_state_fully_synced()
        && own_join
        && others > 0
        && bots == others
        && others + 1 == joined
        && room.invited_members_count() == 0;
    let complete = own_join && others + 1 == joined && room.invited_members_count() == 0;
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
        network: network
            .or(bot_network)
            .unwrap_or_else(|| if bridged { "bridge" } else { "matrix" }.to_owned()),
        direct,
        name,
        peer,
        excluded,
        channel: channel && !dm,
        server: server.filter(|_| channel && !dm),
        bot,
        identifiers,
    }
}

const FILL_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(15);
const FILL_STALE: std::time::Duration = std::time::Duration::from_secs(10);
const FILL_CONCURRENCY: usize = 8;

#[derive(Default)]
struct FillState {
    running: bool,
    again: bool,
    total: u32,
    done: u32,
    started: Option<Instant>,
    pending: HashMap<OwnedRoomId, Instant>,
    completed: std::collections::HashSet<OwnedRoomId>,
    failed_at: HashMap<OwnedRoomId, Instant>,
    timed_out: Vec<String>,
}

impl FillState {
    /// A fill of this room has finished at least once, found a message or
    /// not, or failed.
    fn tried(&self, id: &matrix_sdk::ruma::RoomId) -> bool {
        self.completed.contains(id) || self.failed_at.contains_key(id)
    }

    fn can_fetch(&self, id: &matrix_sdk::ruma::RoomId) -> bool {
        !self.pending.contains_key(id)
            && !self.completed.contains(id)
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

/// Preview of a cached event. Callers scan newest first.
fn fallback(
    e: &matrix_sdk::deserialized_responses::TimelineEvent,
) -> Option<(Option<String>, String, Option<u64>, Option<u64>)> {
    let v = e.raw().deserialize_as::<serde_json::Value>().ok()?;
    if v.get("state_key").is_some() {
        return None;
    }
    let c = &v["content"];
    let text = match v["type"].as_str().unwrap_or_default() {
        "m.room.encrypted" => "Encrypted message".to_owned(),
        "m.room.message" => match c["msgtype"].as_str().unwrap_or_default() {
            "m.image" => "📷 Photo".into(),
            "m.video" => "🎥 Video".into(),
            "m.audio" => "🎤 Audio".into(),
            "m.file" => "📎 File".into(),
            _ => match (
                c["format"].as_str(),
                c["formatted_body"].as_str(),
                c["body"].as_str(),
            ) {
                (Some("org.matrix.custom.html"), Some(h), _) if !html_text(h).is_empty() => {
                    html_text(h)
                }
                (_, _, Some(b)) if !b.is_empty() => b.to_owned(),
                _ => "Message".into(),
            },
        },
        "m.sticker" => "Sticker".into(),
        "m.reaction" => format!(
            "Reacted {}",
            c["m.relates_to"]["key"].as_str().unwrap_or_default()
        ),
        "m.room.redaction" => "Message deleted".into(),
        t if t.starts_with("m.call.")
            || t.ends_with("call.notify")
            || t == "m.rtc.notification" =>
        {
            "Call".into()
        }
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
        .filter_map(|e| {
            let v = e.raw().deserialize_as::<serde_json::Value>().ok()?;
            (v["type"] == "m.room.encrypted")
                .then(|| v["content"]["session_id"].as_str().map(ToOwned::to_owned))?
        })
        .filter(|s| tried.lock().unwrap().insert(format!("{room_id}|{s}")))
        .collect();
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
            utd_session_ids: sessions.into_iter().map(Into::into).collect(),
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

/// Whether the room list already has a real (non-state) latest event.
async fn has_preview(room: &matrix_sdk::Room) -> bool {
    match RoomExt::latest_event(room).await {
        LatestEventValue::Remote { content, .. } | LatestEventValue::Local { content, .. } => {
            !is_state(&content)
        }
        LatestEventValue::RemoteInvite { .. } => true,
        LatestEventValue::None => false,
    }
}

async fn summarize(room: &matrix_sdk::Room, accounts: &serde_json::Value) -> RoomSummary {
    let name = match room.cached_display_name() {
        Some(n) => n.to_string(),
        None => room
            .display_name()
            .await
            .map(|n| n.to_string())
            .unwrap_or_else(|e| {
                warn!("display name: {e}");
                room.room_id().to_string()
            }),
    };
    let raw_latest = (**room).latest_event();
    let (mut last_sender, mut last_message, mut last_ts) = match RoomExt::latest_event(room).await {
        // Membership and other state neither preview nor bump the room, as in
        // Beeper; `fill_preview` finds the newest real event instead.
        LatestEventValue::Remote { content, .. } | LatestEventValue::Local { content, .. }
            if is_state(&content) =>
        {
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
        } => (
            Some(sender.to_string()),
            Some(preview_text(&content)),
            Some(timestamp.0.into()),
        ),
        LatestEventValue::RemoteInvite { timestamp, .. } => {
            (None, Some("Invite".into()), Some(timestamp.0.into()))
        }
        LatestEventValue::None => (None, None, None),
    };
    let mut order = match raw_latest {
        matrix_sdk::latest_events::LatestEventValue::Remote(e)
            if last_ts.is_some()
                && e.event_id().is_some()
                && e.event_id() == (**room).latest_event().event_id().as_deref()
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
        && let Ok(Some((sender, text, ts, seq))) =
            cache.rfind_map_event_in_memory_by(fallback).await
    {
        (last_sender, last_message, last_ts, order) = (sender, Some(text), ts, seq);
    }
    let bridge = bridge_info(room, accounts).await;
    let present = if is_alone(room) {
        present_name(room, &bridge.excluded).await
    } else {
        None
    };
    let alone = is_alone(room) && present.is_none();
    let is_channel = bridge.channel;
    let is_direct = match bridge.direct {
        Some(value) => value,
        None => {
            room.is_direct().await.unwrap_or(false)
                && !has_other_people(room, &bridge.excluded).await
        }
    };
    let local_bridge = local_bridge(room.room_id()).map(ToOwned::to_owned);
    let network = match &local_bridge {
        Some(local) if bridge.network == "matrix" || bridge.network == "bridge" => local.clone(),
        _ => bridge.network,
    };
    let dm_identifiers = if is_direct {
        bridge.identifiers
    } else {
        Vec::new()
    };
    let avatar = match room.avatar_url() {
        Some(u) => Some(u),
        None if is_direct => match &bridge.peer {
            Some(p) if p.avatar_url.is_some() => p.avatar_url.clone(),
            peer => {
                dm_avatar(
                    room,
                    &bridge.excluded,
                    peer.as_ref().map(|p| p.user_id.as_str()),
                )
                .await
            }
        },
        // A two-person room that isn't a DM (Beeper's "PetalCat", outside
        // m.direct) shows the other person's photo, as Element does (#118).
        None => sole_other_avatar(room, &bridge.excluded).await,
    };
    let last_read = match ((**room).latest_event().event_id(), room.client().user_id()) {
        (Some(id), Some(me)) if last_sender.as_deref() == Some(me.as_str()) => {
            read_by_others(room, &id, me, &bridge.excluded).await
        }
        _ => false,
    };
    let former = if alone {
        former_members(room, &bridge.excluded).await
    } else {
        None
    };
    // Only you, and nobody known to have left: Beeper's "Notes to self".
    // Rooms everyone left keep their former members' names (#114).
    let solo = bridge.name.is_none()
        && former.is_none()
        && present.is_none()
        && local_bridge.is_none()
        && room.state() == matrix_sdk::RoomState::Joined
        && room.joined_members_count() == 1
        && room.invited_members_count() == 0;
    RoomSummary {
        id: room.room_id().to_string(),
        name: match bridge.name {
            Some(name) => name,
            None if solo => NOTES_TO_SELF.to_owned(),
            None => present.or(former).unwrap_or(name),
        },
        preview_settled: last_message.is_some() || local_bridge.is_some(),
        last_sender,
        last_message,
        last_ts,
        last_read,
        order,
        unread: room.num_unread_messages(),
        encrypted: room.encryption_state().is_encrypted(),
        network,
        dm_identifiers,
        is_direct,
        marked_unread: room.is_marked_unread(),
        invite: room.state() == matrix_sdk::RoomState::Invited,
        is_space: room.is_space(),
        is_channel,
        server: bridge.server,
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
                && local_bridge.is_none()
                && !room.is_favourite()
                && last_ts.is_none_or(|t| {
                    u64::from(matrix_sdk::ruma::MilliSecondsSinceUnixEpoch::now().0)
                        .saturating_sub(t)
                        > ALONE_ARCHIVE
                }),
        faces: if avatar.is_none() && !is_direct && !is_channel {
            group_faces(room, &bridge.excluded).await
        } else {
            Vec::new()
        },
        avatar: avatar.and_then(|u| avatar_source(&u)),
        local_bridge,
        reactions: reactions(room).await,
    }
}

/// Whether the room takes reactions. Bridges state what the network supports
/// in `com.beeper.room_features` (mautrix `RoomFeatures`), where an omitted
/// level means unsupported; a room without it is plain Matrix.
async fn reactions(room: &matrix_sdk::Room) -> bool {
    raw_state(room, "com.beeper.room_features")
        .await
        .iter()
        .map(|e| &e["content"])
        .find(|c| c.as_object().is_some_and(|c| !c.is_empty()))
        .is_none_or(|c| c["reaction"].as_i64().unwrap_or(0) >= 1)
}

/// The network of a room from a Beeper on-device (local) bridge, such as
/// `gvoice`. Its messages stay on the device running the bridge; the server
/// has the room but no timeline. Room IDs are opaque by spec, so this relies
/// on Beeper's local-bridge naming as seen on 2026-12-05:
/// `!<opaque>:ba_<account>.local-<network>.localhost`.
fn local_bridge(room_id: &matrix_sdk::ruma::RoomId) -> Option<&str> {
    // Not `server_name()`: `_` is not valid in a server name, so ruma
    // returns None for these.
    let (_, server) = room_id.as_str().split_once(':')?;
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
    .then_some(network)
}

/// Whether two or more real people besides this account have joined. A
/// room `m.direct` lists can grow into a group (a DM someone added people
/// to); Beeper then shows it as a group, so Loom does too. Bridge bots,
/// the bridge's own users (`excluded`) and service members never count, so
/// a bridged DM with its bot or a relay user stays a DM.
async fn has_other_people(
    room: &matrix_sdk::Room,
    excluded: &std::collections::HashSet<String>,
) -> bool {
    if room.joined_members_count() <= 2 {
        return false;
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
    let people = raw_state(room, "m.room.member")
        .await
        .into_iter()
        .filter(|m| {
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

/// The avatar of the only other joined person in a room without its own
/// avatar, leaving out this account, the bridge's users and its bots.
async fn sole_other_avatar(
    room: &matrix_sdk::Room,
    excluded: &std::collections::HashSet<String>,
) -> Option<matrix_sdk::ruma::OwnedMxcUri> {
    let me = room.own_user_id().as_str();
    let mut others = raw_state(room, "m.room.member")
        .await
        .into_iter()
        .filter(|m| {
            m["content"]["membership"] == "join"
                && m["state_key"]
                    .as_str()
                    .is_some_and(|u| u != me && !excluded.contains(u))
                && m["content"]["com.beeper.bridge.is_bridge_bot"] != true
        });
    let only = others.next()?;
    if others.next().is_some() {
        return None;
    }
    only["content"]["avatar_url"]
        .as_str()
        .and_then(|u| u.try_into().ok())
}

/// Joined people other than this account and the bridge's bots and users.
async fn joined_people(
    room: &matrix_sdk::Room,
    excluded: &std::collections::HashSet<String>,
) -> Vec<Typer> {
    let me = room.own_user_id().as_str();
    raw_state(room, "m.room.member")
        .await
        .into_iter()
        .filter_map(|m| {
            let user = m["state_key"].as_str()?;
            let c = &m["content"];
            (c["membership"] == "join"
                && user != me
                && !excluded.contains(user)
                && c["com.beeper.bridge.is_bridge_bot"] != true)
                .then(|| Typer {
                    user_id: user.to_owned(),
                    name: c["displayname"]
                        .as_str()
                        .filter(|s| !s.is_empty())
                        .map_or_else(
                            || {
                                user.trim_start_matches('@')
                                    .split(':')
                                    .next()
                                    .unwrap_or(user)
                                    .to_owned()
                            },
                            ToOwned::to_owned,
                        ),
                    avatar: c["avatar_url"]
                        .as_str()
                        .and_then(|u| avatar_source(<&matrix_sdk::ruma::MxcUri>::from(u))),
                })
        })
        .collect()
}

/// [`RoomSummary::faces`]: joined people other than this account and the
/// bridge's bots and users, recent message senders first (from the events
/// already in memory), then the rest of the roster.
async fn group_faces(
    room: &matrix_sdk::Room,
    excluded: &std::collections::HashSet<String>,
) -> Vec<Typer> {
    const FACES: usize = 2;
    let people = joined_people(room, excluded).await;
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

/// Whether anyone but `me` and the bridge's bots has read up to `event_id`.
/// Networks without read receipts never send one, so their rows stay sent.
async fn read_by_others(
    room: &matrix_sdk::Room,
    event_id: &matrix_sdk::ruma::EventId,
    me: &matrix_sdk::ruma::UserId,
    excluded: &std::collections::HashSet<String>,
) -> bool {
    use matrix_sdk::ruma::events::receipt::{ReceiptThread, ReceiptType};
    for thread in [ReceiptThread::Unthreaded, ReceiptThread::Main] {
        if let Ok(readers) = room
            .load_event_receipts(ReceiptType::Read, &thread, event_id)
            .await
            && readers
                .iter()
                .any(|(who, _)| who != me && !excluded.contains(who.as_str()))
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
    let mut heroes: Vec<matrix_sdk::RoomHero> = raw_state(room, "m.room.member")
        .await
        .into_iter()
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
                .filter(|s| !s.is_empty())
                .map_or_else(
                    || {
                        user.trim_start_matches('@')
                            .split(':')
                            .next()
                            .unwrap_or(user)
                            .to_owned()
                    },
                    ToOwned::to_owned,
                );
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

/// The people a room was with before they left, by their last display names.
/// A leave event usually drops the name, so read the one it replaced.
async fn former_members(
    room: &matrix_sdk::Room,
    excluded: &std::collections::HashSet<String>,
) -> Option<String> {
    let mut names: Vec<String> = raw_state(room, "m.room.member")
        .await
        .into_iter()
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
                .filter(|s| !s.is_empty());
            Some(name.map_or_else(
                || {
                    user.trim_start_matches('@')
                        .split(':')
                        .next()
                        .unwrap_or(user)
                        .to_owned()
                },
                ToOwned::to_owned,
            ))
        })
        .collect();
    names.sort();
    names.truncate(5);
    (!names.is_empty()).then(|| names.join(", "))
}

/// A DM's partner's avatar: from the room's heroes, else their member
/// event in the store (bridged DMs often send only that).
async fn dm_avatar(
    room: &matrix_sdk::Room,
    excluded: &std::collections::HashSet<String>,
    peer: Option<&str>,
) -> Option<matrix_sdk::ruma::OwnedMxcUri> {
    let mut heroes = room.heroes().await;
    heroes.retain(|h| match peer {
        Some(id) => h.user_id.as_str() == id,
        None => !excluded.contains(h.user_id.as_str()),
    });
    if let Some(u) = heroes.iter().find_map(|h| h.avatar_url.clone()) {
        return Some(u);
    }
    for h in &heroes {
        if let Ok(Some(m)) = room.get_member_no_sync(&h.user_id).await {
            if let Some(u) = m.avatar_url() {
                return Some(u.to_owned());
            }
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
            joined.insert(format!("!{id}:loom.test"), json!({"state": {"events": [own]},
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
        assert_eq!((never.name.as_str(), never.archived), ("Empty Room", true));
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
    /// gives every portal, DMs included, the workspace as `network`.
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
        // (room, protocol, server, room_type, room_type.v2, is a channel)
        let cases = [
            (
                "discord-channel",
                "discordgo",
                Some("Multirotor"),
                None,
                None,
                true,
            ),
            (
                "discord-dm",
                "discordgo",
                None,
                Some("dm"),
                Some("dm"),
                false,
            ),
            (
                "discord-group",
                "discordgo",
                None,
                Some("dm"),
                Some("group_dm"),
                false,
            ),
            (
                "slack-channel",
                "slackgo",
                Some("Petal Lab"),
                None,
                Some(""),
                true,
            ),
            (
                "slack-dm",
                "slackgo",
                Some("Petal Lab"),
                Some("dm"),
                Some("dm"),
                false,
            ),
            (
                "slack-group",
                "slackgo",
                Some("Petal Lab"),
                Some("dm"),
                Some("group_dm"),
                false,
            ),
            // WhatsApp community groups also have a parent; they stay chats.
            (
                "whatsapp-community",
                "whatsapp",
                Some("Neighbours"),
                None,
                Some(""),
                false,
            ),
        ];
        let mut rooms = serde_json::Map::new();
        for (id, protocol, guild, kind, kind2, _) in cases {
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
        for (id, _, guild, _, _, channel) in cases {
            let room = client
                .get_room(&RoomId::parse(format!("!{id}:loom.test")).unwrap())
                .unwrap();
            let row = super::summarize(&room, &serde_json::Value::Null).await;
            assert_eq!(
                (row.is_channel, row.server.as_deref()),
                (channel, guild.filter(|_| channel)),
                "{id}"
            );
        }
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
            .respond_with_code_and_json(200, json!({"next_batch": "s1", "rooms": {"join": rooms}}))
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        for p in protocols {
            let room_id = RoomId::parse(format!("!{p}:loom.test")).unwrap();
            let row = super::summarize(&client.get_room(&room_id).unwrap(), &accounts).await;
            assert_eq!(row.network, p);
            if p == "gmessages-rcs" {
                assert!(!row.is_direct && row.dm_identifiers.is_empty() && row.avatar.is_none());
                assert_eq!(row.name, "Remote, Second");
            } else {
                assert!(row.is_direct, "{p}");
                assert_eq!(row.name, "Remote", "{p}");
                assert_eq!(row.dm_identifiers, ["mailto:Remote@example.org"], "{p}");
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
        let pin = json!({"events": [{"type": "m.tag", "content": {"tags": {"m.favourite": {"order": 0.25}}}}]});
        server.mock_sync().respond_with_code_and_json(200, json!({"next_batch": "s1", "rooms": {"join": {
            "!x:ba_test.local-gvoice.localhost": {"state": {"events": [own]}},
            "!pinned:ba_test.local-gvoice.localhost": {"state": {"events": [own]}, "account_data": pin},
            "!pinned:loom.test": {"state": {"events": [own]}, "account_data": pin},
            "!junk:loom.test": {"state": {"events": [own]}},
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
            (r.local_bridge.as_deref(), r.favourite, r.archived)
        };
        assert_eq!(rows.len(), 4);
        assert_eq!(
            row("!x:ba_test.local-gvoice.localhost"),
            (Some("gvoice"), false, false)
        );
        assert_eq!(
            row("!pinned:ba_test.local-gvoice.localhost"),
            (Some("gvoice"), true, false)
        );
        assert_eq!(row("!pinned:loom.test"), (None, true, false));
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
        assert_eq!(row("!junk:loom.test"), (None, false, true));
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
                        msg("$old", "@eli:loom.test", now - 60_000),
                        msg("$mine", &me, now + 1000),
                        msg("$new", "@eli:loom.test", now + 2000),
                    ]}},
                    "!muted:loom.test": {"state": {"events": [own]}, "timeline": {"events": [
                        msg("$quiet", "@eli:loom.test", now + 3000),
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
    /// Beeper shows it (Parker's "Janet" room); a bridged DM whose extra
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
            member("@janet:mx.test", json!({})),
            member("@eli:mx.test", json!({})),
            member("@parker:mx.test", json!({})),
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
                    "@janet:mx.test": ["!janet:mx.test"],
                    "@whatsapp_123:beeper.local": ["!wa:beeper.local"],
                    "@ines:mx.test": ["!ines:mx.test"]}}]},
                "rooms": {"join": {
                    "!janet:mx.test": room(group),
                    "!wa:beeper.local": room(bridged),
                    "!ines:mx.test": room(pair),
                }}}),
            )
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        let mut direct = std::collections::HashMap::new();
        for id in ["!janet:mx.test", "!wa:beeper.local", "!ines:mx.test"] {
            direct.insert(
                id,
                super::summarize(&loom.room(id).unwrap(), &serde_json::Value::Null)
                    .await
                    .is_direct,
            );
        }
        assert!(!direct["!janet:mx.test"], "three other people: a group");
        assert!(
            direct["!wa:beeper.local"],
            "only a bot and a relay besides the peer: still a DM"
        );
        assert!(direct["!ines:mx.test"], "a plain DM stays a DM");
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
                    "@parker:mx.test",
                    json!({"displayname": "Parker", "avatar_url": "mxc://mx.test/parker"}),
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
        // Oldest to newest: Parker, the bot, Ines, then me; Aaron never speaks.
        let timeline = vec![
            msg("$1", "@parker:mx.test", 10),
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
            ["@ines:mx.test", "@parker:mx.test"]
        );
        assert_eq!(
            (got[0].name.as_str(), got[1].name.as_str()),
            ("ines", "Parker")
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
            "!aB3x:mx.petalcat.dev",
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
                row("!SuTttEVQceZrHCCAnl:mx.petalcat.dev", true, Some(0.1)),
                row("!wzghhFnoUrExHPpHuz:beeper.com", true, None),
                row("!new:beeper.local", true, Some(0.05)), // pinned, not listed yet
                row("!plain:beeper.local", false, Some(0.3)),
            ]
        };
        let order = json!({"Inbox": ["!wzghhFnoUrExHPpHuz:beeper.com", "!left:beeper.local", gv,
            "!2zKE:beeper.local", "!SuTttEVQceZrHCCAnl:mx.petalcat.dev", "!gone:mx.petalcat.dev",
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
                (Some(4.0), "!SuTttEVQceZrHCCAnl:mx.petalcat.dev"),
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
    fn mention_links_notify_and_read_as_names() {
        use matrix_sdk::ruma::events::room::message::MessageType;
        let sent = super::markdown_message(
            "hi [Alice](https://matrix.to/#/@alice:x.org), [Bob B](https://matrix.to/#/@bob:y.net) and [a site](https://x.org)",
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
        let plain = super::markdown_message("**hi** [a site](https://x.org)");
        assert!(plain.mentions.is_none());
        let MessageType::Text(t) = &plain.msgtype else {
            panic!("not text")
        };
        assert_eq!(t.body, "**hi** [a site](https://x.org)");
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
    }
}
