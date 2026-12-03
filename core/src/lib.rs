//! Loom core: a thin, UI-agnostic layer over matrix-rust-sdk.
//!
//! Everything the UI needs is exposed as plain data (`RoomSummary`,
//! `TimelineEntry`) plus callbacks that receive full snapshots. The FFI crate
//! (`app/rust`) turns the callbacks into Dart streams.

pub mod beeper;
pub mod actions;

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
    encryption::{BackupDownloadStrategy, EncryptionSettings},
    ruma::{OwnedRoomId, events::room::message::RoomMessageEventContent},
    sliding_sync::VersionBuilder,
};
use matrix_sdk_ui::{
    room_list_service::filters::new_filter_non_left,
    sync_service::{State as SyncState, SyncService},
    timeline::{
        LatestEventValue, MsgLikeKind, Profile, RoomExt, Timeline, TimelineDetails, TimelineItem,
        TimelineItemContent,
    },
};
use serde::{Deserialize, Serialize};
use matrix_sdk_common::{SendOutsideWasm, SyncOutsideWasm, executor::JoinHandle};
use tracing::{info, warn};
use web_time::Instant;

/// Mozilla's roots, bundled. reqwest 0.13's default rustls verifier is
/// rustls-platform-verifier, which on Android needs a JNI init with a Context;
/// trusting only these roots skips that (Phase 1: do the JNI init instead).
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

fn default_store() -> String {
    "store".to_owned()
}

#[derive(Clone, Debug)]
pub struct RoomSummary {
    pub id: String,
    pub name: String,
    pub last_sender: Option<String>,
    pub last_message: Option<String>,
    pub last_ts: Option<u64>,
    pub unread: u64,
    pub encrypted: bool,
}

#[derive(Clone, Debug)]
pub struct TimelineEntry {
    pub id: String,
    pub sender: String,
    pub sender_name: Option<String>,
    pub body: String,
    pub ts: u64,
    pub is_own: bool,
    /// "text", "utd" (unable to decrypt), "state", "other", "virtual".
    pub kind: String,
    /// None for remote events; "sending", "failed" or "sent" for local echoes.
    pub send_state: Option<String>,
    pub event_id: Option<String>,
    pub reply_to: Option<String>,
    pub edited: bool,
    pub reactions: HashMap<String, u32>,
    pub read_by: Vec<String>,
}

#[derive(Clone, Debug)]
pub struct E2eeStatus {
    pub device_id: String,
    pub recovery: String,
    pub backup: String,
    pub cross_signing_complete: bool,
    pub device_verified: bool,
}

pub struct LoomClient {
    client: Client,
    data_dir: PathBuf,
    sync: tokio::sync::OnceCell<Arc<SyncService>>,
    notifications: tokio::sync::OnceCell<matrix_sdk_ui::notification_client::NotificationClient>,
    timelines: Mutex<HashMap<OwnedRoomId, Arc<Timeline>>>,
    tasks: Mutex<Vec<JoinHandle<()>>>,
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
        storage().ok()?.get_item(&format!("{}/session.json", dir.display())).ok().flatten()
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
        .await.sdk()?)
}

impl LoomClient {
    fn new(client: Client, data_dir: PathBuf) -> Self {
        Self {
            client,
            data_dir,
            sync: Default::default(),
            notifications: Default::default(),
            timelines: Mutex::new(HashMap::new()),
            tasks: Mutex::new(Vec::new()),
        }
    }

    /// Restores the session this app saved earlier, if any.
    pub async fn restore(data_dir: impl AsRef<Path>) -> Result<Option<Self>> {
        let data_dir = data_dir.as_ref().to_path_buf();
        let Some(raw) = disk::read(&data_dir) else { return Ok(None) };
        let s: StoredSession = serde_json::from_str(&raw)?;
        let client = build_client(&data_dir, &s.store, &s.homeserver).await?;
        client
            .restore_session(MatrixSession {
                meta: SessionMeta { user_id: s.user_id.parse()?, device_id: s.device_id.into() },
                tokens: SessionTokens { access_token: s.access_token, refresh_token: None },
            })
            .await.sdk()?;
        info!(user = %s.user_id, "restored session");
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
        self.client.user_id().map(|u| u.to_string()).unwrap_or_default()
    }

    pub fn data_dir(&self) -> &Path {
        &self.data_dir
    }

    pub fn client(&self) -> &Client {
        &self.client
    }

    /// Starts SyncService (MSC4186 room list + encryption sync).
    pub async fn start_sync(&self, on_state: impl Fn(String) + SendOutsideWasm + SyncOutsideWasm + 'static) -> Result<()> {
        let svc = self.sync.get_or_try_init(|| async {
            SyncService::builder(self.client.clone()).build().await.map(Arc::new)
        }).await.sdk()?;
        let mut states = svc.state();
        svc.start().await;
        self.spawn(async move {
            let mut state = Some(states.next_now());
            while let Some(s) = state {
                let s = match s {
                    SyncState::Idle => "idle".to_owned(),
                    SyncState::Running => "running".to_owned(),
                    SyncState::Terminated => "terminated".to_owned(),
                    SyncState::Error(e) => format!("error: {e}"),
                    SyncState::Offline => "offline".to_owned(),
                };
                info!(state = %s, "sync state");
                on_state(s);
                state = states.next().await;
            }
        });
        Ok(())
    }

    fn sync_service(&self) -> Result<Arc<SyncService>> {
        self.sync.get().cloned().ok_or_else(|| anyhow!("sync not started"))
    }

    fn spawn(&self, fut: impl Future<Output = ()> + SendOutsideWasm + 'static) {
        #[cfg(not(target_family = "wasm"))]
        let task = runtime().spawn(fut);
        #[cfg(target_family = "wasm")]
        let task = matrix_sdk_common::executor::spawn(fut);
        self.tasks.lock().unwrap().push(task);
    }

    /// Calls `on_rooms` with the full, sorted room list on every change.
    pub async fn subscribe_rooms(
        &self,
        on_rooms: impl Fn(Vec<RoomSummary>) + SendOutsideWasm + SyncOutsideWasm + 'static,
    ) -> Result<()> {
        let rls = self.sync_service()?.room_list_service();
        let list = rls.all_rooms().await.sdk()?;
        let client = self.client.clone();
        self.spawn(async move {
            let started = Instant::now();
            let mut first = true;
            let (stream, controller) = list.entries_with_dynamic_adapters(200);
            controller.set_filter(Box::new(new_filter_non_left()));
            futures_util::pin_mut!(stream);
            let mut items = Vector::new();
            let latest = client.latest_events().await;
            while let Some(diffs) = stream.next().await {
                for d in diffs {
                    d.apply(&mut items);
                }
                let mut out = Vec::with_capacity(items.len());
                for item in items.iter() {
                    let room: &matrix_sdk::Room = item;
                    if let Some(latest) = latest {
                        let _ = latest.listen_to_room(room.room_id()).await;
                    }
                    out.push(summarize(room).await);
                }
                if first && !out.is_empty() {
                    first = false;
                    info!(rooms = out.len(), ms = started.elapsed().as_millis() as u64, "first room list");
                }
                on_rooms(out);
            }
        });
        Ok(())
    }

    fn room(&self, room_id: &str) -> Result<matrix_sdk::Room> {
        let id: OwnedRoomId = room_id.parse()?;
        self.client.get_room(&id).ok_or_else(|| anyhow!("unknown room {room_id}"))
    }

    async fn timeline(&self, room_id: &str) -> Result<Arc<Timeline>> {
        let room = self.room(room_id)?;
        if let Some(t) = self.timelines.lock().unwrap().get(room.room_id()) {
            return Ok(t.clone());
        }
        let t = Arc::new(room.timeline().await.sdk()?);
        self.timelines.lock().unwrap().insert(room.room_id().to_owned(), t.clone());
        Ok(t)
    }

    /// Calls `on_items` with the full timeline (oldest first) on every change.
    pub async fn subscribe_timeline(
        &self,
        room_id: &str,
        on_items: impl Fn(Vec<TimelineEntry>) + SendOutsideWasm + SyncOutsideWasm + 'static,
    ) -> Result<()> {
        let tl = self.timeline(room_id).await?;
        if let Ok(rls) = self.sync_service().map(|s| s.room_list_service()) {
            rls.set_room_subscriptions(&[self.room(room_id)?.room_id()]).await;
        }
        let (mut items, stream) = tl.subscribe().await;
        on_items(items.iter().filter_map(|i| entry(i)).collect());
        self.spawn(async move {
            futures_util::pin_mut!(stream);
            while let Some(diffs) = stream.next().await {
                for d in diffs {
                    d.apply(&mut items);
                }
                on_items(items.iter().filter_map(|i| entry(i)).collect());
            }
        });
        Ok(())
    }

    /// Back-paginates; returns true when the start of the room is reached.
    pub async fn paginate_back(&self, room_id: &str, count: u16) -> Result<bool> {
        Ok(self.timeline(room_id).await?.paginate_backwards(count).await.sdk()?)
    }

    pub async fn send_text(&self, room_id: &str, body: &str) -> Result<()> {
        self.timeline(room_id)
            .await?
            .send(RoomMessageEventContent::text_markdown(body).into())
            .await.sdk()?;
        Ok(())
    }

    /// Unlocks secret storage with the recovery key: imports cross-signing
    /// keys and the key backup, so history from other devices decrypts.
    pub async fn recover(&self, recovery_key: &str) -> Result<()> {
        self.client.encryption().wait_for_e2ee_initialization_tasks().await;
        // Beeper displays recovery keys as dash-separated groups.
        let key = recovery_key.trim().replace('-', " ");
        self.client.encryption().recovery().recover(&key).await.sdk()?;
        Ok(())
    }

    pub async fn e2ee_status(&self) -> Result<E2eeStatus> {
        let enc = self.client.encryption();
        let cs = enc.cross_signing_status().await;
        let dev = enc.get_own_device().await?;
        Ok(E2eeStatus {
            device_id: self.client.device_id().map(|d| d.to_string()).unwrap_or_default(),
            recovery: format!("{:?}", enc.recovery().state()),
            backup: format!("{:?}", enc.backups().state()),
            cross_signing_complete: cs.map(|c| c.is_complete()).unwrap_or(false),
            device_verified: dev.map(|d| d.is_verified()).unwrap_or(false),
        })
    }

    /// Creates an encrypted private room only this account is in.
    pub async fn create_test_room(&self, name: &str) -> Result<String> {
        use matrix_sdk::ruma::{
            api::client::room::create_room::v3::Request, events::room::encryption::RoomEncryptionEventContent,
            events::InitialStateEvent,
        };
        let mut req = Request::new();
        req.name = Some(name.to_owned());
        req.initial_state =
            vec![InitialStateEvent::with_empty_state_key(RoomEncryptionEventContent::with_recommended_defaults()).to_raw_any()];
        let room = self.client.create_room(req).await.sdk()?;
        Ok(room.room_id().to_string())
    }

    pub async fn stop(&self) {
        if let Ok(s) = self.sync_service() {
            s.stop().await;
        }
        for t in self.tasks.lock().unwrap().drain(..) {
            t.abort();
        }
    }
}

fn profile_name(p: &TimelineDetails<Profile>) -> Option<String> {
    match p {
        TimelineDetails::Ready(p) => p.display_name.clone(),
        _ => None,
    }
}

fn content_text(c: &TimelineItemContent) -> (String, String) {
    match c {
        TimelineItemContent::MsgLike(m) => match &m.kind {
            MsgLikeKind::Message(msg) => ("text".into(), msg.body().to_owned()),
            MsgLikeKind::UnableToDecrypt(_) => ("utd".into(), "🔒 Unable to decrypt".into()),
            MsgLikeKind::Redacted => ("other".into(), "(deleted)".into()),
            MsgLikeKind::Sticker(_) => ("other".into(), "(sticker)".into()),
            MsgLikeKind::Poll(_) => ("other".into(), "(poll)".into()),
            _ => ("other".into(), "(unsupported message)".into()),
        },
        TimelineItemContent::MembershipChange(m) => (
            "state".into(),
            format!("{} {:?}", m.display_name().unwrap_or_else(|| m.user_id().to_string()), m.change()),
        ),
        TimelineItemContent::ProfileChange(_) => ("state".into(), "profile changed".into()),
        TimelineItemContent::OtherState(s) => ("state".into(), format!("{:?}", s.content().event_type())),
        _ => ("other".into(), "(unsupported event)".into()),
    }
}

fn entry(item: &Arc<TimelineItem>) -> Option<TimelineEntry> {
    let ev = item.as_event()?;
    let (kind, body) = content_text(ev.content());
    let send_state = ev.send_state().map(|s| {
        use matrix_sdk_ui::timeline::EventSendState::*;
        match s {
            NotSentYet { .. } => "sending",
            SendingFailed { .. } => "failed",
            Sent { .. } => "sent",
        }
        .to_owned()
    });
    Some(TimelineEntry {
        id: item.unique_id().0.clone(),
        sender: ev.sender().to_string(),
        sender_name: profile_name(ev.sender_profile()),
        body,
        ts: ev.timestamp().0.into(),
        is_own: ev.is_own(),
        kind,
        send_state,
        event_id: ev.event_id().map(ToString::to_string),
        reply_to: ev.content().in_reply_to().map(|r| r.event_id.to_string()),
        edited: ev.content().as_message().is_some_and(|m| m.is_edited()),
        reactions: ev.reactions().iter().map(|(k, senders)| (k.clone(), senders.len() as u32)).collect(),
        read_by: ev.read_receipts().keys().map(ToString::to_string).collect(),
    })
}

async fn summarize(room: &matrix_sdk::Room) -> RoomSummary {
    let name = match room.cached_display_name() {
        Some(n) => n.to_string(),
        None => room.display_name().await.map(|n| n.to_string()).unwrap_or_else(|e| {
            warn!("display name: {e}");
            room.room_id().to_string()
        }),
    };
    let (last_sender, last_message, last_ts) = match RoomExt::latest_event(room).await {
        LatestEventValue::Remote { timestamp, sender, profile, content, .. }
        | LatestEventValue::Local { timestamp, sender, profile, content, .. } => (
            Some(profile_name(&profile).unwrap_or_else(|| sender.to_string())),
            Some(content_text(&content).1),
            Some(timestamp.0.into()),
        ),
        LatestEventValue::RemoteInvite { timestamp, .. } => {
            (None, Some("Invite".into()), Some(timestamp.0.into()))
        }
        LatestEventValue::None => (None, None, room.latest_event_timestamp().map(|t| t.0.into())),
    };
    RoomSummary {
        id: room.room_id().to_string(),
        name,
        last_sender,
        last_message,
        last_ts,
        unread: room.num_unread_messages(),
        encrypted: room.encryption_state().is_encrypted(),
    }
}
