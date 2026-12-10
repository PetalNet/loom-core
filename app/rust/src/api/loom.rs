//! The FFI surface Dart sees. Thin: every call hops onto the core's tokio
//! runtime and converts core types into plain records.

use std::sync::Arc;

use anyhow::Result;
use flutter_rust_bridge::frb;
use loom_core::{LoomClient, beeper};
use tokio::sync::Notify;

use crate::frb_generated::StreamSink;

pub struct RoomSummary {
    pub id: String,
    pub name: String,
    /// The user ID of whoever sent `last_message`.
    pub last_sender: Option<String>,
    pub last_message: Option<String>,
    pub last_ts: Option<u64>,
    /// Done looking for `last_message`: false only while a room without
    /// one is still being filled (#330).
    pub preview_settled: bool,
    /// Someone else has read `last_message`, which is this account's own.
    pub last_read: bool,
    pub unread: u64,
    pub encrypted: bool,
    /// `m.bridge` protocol ID (gvoice, instagramgo, googlechat, …) or "matrix".
    pub network: String,
    /// The bridged DM person's handles: `tel:+1…`, `mailto:…`, `instagram:…`.
    pub dm_identifiers: Vec<String>,
    pub is_direct: bool,
    pub marked_unread: bool,
    pub invite: bool,
    /// A space, not a chat; the inbox hides these.
    pub is_space: bool,
    /// A bridged community channel (Discord guild or Slack workspace
    /// channel): Channels tab.
    pub is_channel: bool,
    /// The Discord server or Slack workspace of a channel.
    pub server: Option<String>,
    /// A bridge bot's management chat; kept out of Chats.
    pub is_bridge_bot: bool,
    /// Tagged `m.favourite` (pinned).
    pub favourite: bool,
    /// Beeper's pin order (`m.favourite` tag `order`), lowest first.
    pub pin_order: Option<f64>,
    /// Tagged `m.lowpriority`.
    pub low_priority: bool,
    pub muted: bool,
    /// Archived in Beeper, with no activity since.
    pub archived: bool,
    /// A Beeper on-device bridge's network: its messages are on another device.
    pub local_bridge: Option<String>,
    /// The room's (or DM partner's) avatar, a source for `media_bytes`.
    pub avatar: Option<String>,
    /// A group without an avatar: up to two of its people, most recently
    /// active first, for a stacked-faces avatar.
    pub faces: Vec<Typer>,
    /// The network takes reactions (`com.beeper.room_features`).
    pub reactions: bool,
}

/// Someone typing; `avatar` is a media source for `LoomSession.mediaBytes`.
pub struct Typer {
    pub user_id: String,
    pub name: String,
    pub avatar: Option<String>,
}

/// `source` is opaque JSON: hand it back to `LoomSession.mediaBytes`.
pub struct MediaInfo {
    pub source: String,
    pub thumbnail: Option<String>,
    pub filename: String,
    pub mimetype: Option<String>,
    pub width: Option<u32>,
    pub height: Option<u32>,
    pub size: Option<u64>,
    pub caption: Option<String>,
    pub duration_ms: Option<u64>,
}

/// A bridge's latest com.beeper.message_send_status for one event.
pub struct BridgeStatus {
    /// SUCCESS, PENDING, FAIL_RETRIABLE or FAIL_PERMANENT.
    pub status: String,
    pub reason: Option<String>,
    pub message: Option<String>,
}

fn bridge(b: loom_core::BridgeStatus) -> BridgeStatus {
    BridgeStatus {
        status: b.status,
        reason: b.reason,
        message: b.message,
    }
}

fn media(m: loom_core::MediaInfo) -> MediaInfo {
    MediaInfo {
        source: m.source,
        thumbnail: m.thumbnail,
        filename: m.filename,
        mimetype: m.mimetype,
        width: m.width,
        height: m.height,
        size: m.size,
        caption: m.caption,
        duration_ms: m.duration_ms,
    }
}

/// Tapback receipt step for one of this account's reactions (mock #5).
pub struct Tapback {
    /// "sending", "sent", "delivered", "seen" or "failed".
    pub step: String,
    /// Why it failed, or why Retry is offered.
    pub reason: Option<String>,
    /// Bridge FAIL_RETRIABLE: stays "sent"; offer an explicit Retry.
    pub retry: bool,
}

pub struct ReadReceipt {
    pub user_id: String,
    pub ts: Option<u64>,
}

/// `body` and `sender` are None until the SDK has fetched the replied-to event.
pub struct ReplyQuote {
    pub event_id: String,
    pub sender: Option<String>,
    pub sender_name: Option<String>,
    pub body: Option<String>,
    /// The original's photo, video or file, for a thumbnail in the quote.
    pub media: Option<MediaInfo>,
}

pub struct TimelineEntry {
    pub id: String,
    pub sender: String,
    pub sender_name: Option<String>,
    /// The sender's avatar, a media source for `LoomSession.mediaBytes`.
    pub sender_avatar: Option<String>,
    pub body: String,
    pub ts: u64,
    pub is_own: bool,
    pub kind: String,
    pub send_state: Option<String>,
    pub event_id: Option<String>,
    pub reply_to: Option<String>,
    pub edited: bool,
    /// Who reacted with each key, oldest reaction first.
    pub reactions: std::collections::HashMap<String, Vec<String>>,
    pub my_reactions: Vec<String>,
    /// This account's reactions by key; same values as `delivery`.
    pub reaction_states: std::collections::HashMap<String, String>,
    pub reaction_bridge: std::collections::HashMap<String, BridgeStatus>,
    /// This account's reactions by key, as tapback receipt steps.
    pub tapbacks: std::collections::HashMap<String, Tapback>,
    /// Own events: "sending", "sent", "delivered" (bridge SUCCESS), "failed"
    /// (retry) or "failed_permanent" (show `bridge_status`, no retry).
    pub delivery: Option<String>,
    pub bridge_status: Option<BridgeStatus>,
    pub edit_status: Option<BridgeStatus>,
    pub redaction_status: Option<BridgeStatus>,
    pub read_by: Vec<String>,
    /// Each reader whose receipt sits on this event, with the receipt time.
    pub read_receipts: Vec<ReadReceipt>,
    pub media: Option<MediaInfo>,
    pub reply: Option<ReplyQuote>,
    pub thread_root: Option<String>,
    /// m.location only: the `geo:` URI.
    pub geo_uri: Option<String>,
    /// The message's sanitized HTML `formatted_body`, if it has one.
    pub html: Option<String>,
}

/// Room list preview fill: rooms done and to fill, ms since it started, and
/// rooms pending past 10 s or given up on (shown with `?debug=1`).
pub struct FillProgress {
    pub done: u32,
    pub total: u32,
    pub ms: u64,
    pub stale: Vec<String>,
    pub timed_out: Vec<String>,
}

pub struct E2eeStatus {
    pub device_id: String,
    pub recovery: String,
    pub backup: String,
    pub cross_signing_complete: bool,
    pub device_verified: bool,
}

/// Runs `fut` on the core runtime (matrix-sdk needs tokio).
#[cfg(not(target_family = "wasm"))]
async fn on_rt<T: Send + 'static>(
    fut: impl Future<Output = Result<T>> + Send + 'static,
) -> Result<T> {
    loom_core::runtime().spawn(fut).await?
}

/// The browser has one thread: FRB already polls this on its event loop.
#[cfg(target_family = "wasm")]
async fn on_rt<T>(fut: impl Future<Output = Result<T>>) -> Result<T> {
    fut.await
}

/// One media request's cancellation signal, including cancellation before it starts.
#[frb(opaque)]
pub struct MediaCancellation(Arc<Notify>);

impl MediaCancellation {
    #[frb(sync)]
    pub fn create() -> Self {
        Self(Arc::new(Notify::new()))
    }

    #[frb(sync)]
    pub fn cancel(&self) {
        self.0.notify_one();
    }
}

#[frb(opaque)]
pub struct LoomSession {
    inner: Arc<Shared>,
}

#[cfg(not(target_family = "wasm"))]
type Shared = LoomClient;

#[cfg(all(target_family = "wasm", target_feature = "atomics"))]
compile_error!("The Loom session bridge requires single-threaded wasm without atomics");

/// On the web, matrix-sdk's client is not `Send`/`Sync`, but FRB opaques must
/// be. Every call into it is an `async fn` (polled by FRB with `spawn_local`
/// on the page's event loop) or a `#[frb(sync)]` call from that same thread,
/// and Dart releases the handle there too, so it never crosses a thread.
#[cfg(target_family = "wasm")]
struct Shared(LoomClient);

#[cfg(target_family = "wasm")]
unsafe impl Send for Shared {}
#[cfg(target_family = "wasm")]
unsafe impl Sync for Shared {}

#[cfg(target_family = "wasm")]
impl std::ops::Deref for Shared {
    type Target = LoomClient;
    fn deref(&self) -> &LoomClient {
        &self.0
    }
}

/// One client per process. A push handler that starts while the app is open
/// (or the app opening after one) reuses it instead of opening the SQLite
/// store twice.
static CURRENT: std::sync::Mutex<Option<(String, Arc<Shared>)>> = std::sync::Mutex::new(None);

fn session(data_dir: &str, c: LoomClient) -> LoomSession {
    #[cfg(not(target_family = "wasm"))]
    let shared = c;
    #[cfg(target_family = "wasm")]
    let shared = Shared(c);
    let inner = Arc::new(shared);
    *CURRENT.lock().unwrap() = Some((data_dir.to_owned(), inner.clone()));
    LoomSession { inner }
}

fn current(data_dir: &str) -> Option<LoomSession> {
    match &*CURRENT.lock().unwrap() {
        Some((dir, inner)) if dir == data_dir => Some(LoomSession {
            inner: inner.clone(),
        }),
        _ => None,
    }
}

pub async fn beeper_request_code(email: String) -> Result<String> {
    on_rt(async move { beeper::request_email_code(&email).await }).await
}

pub async fn beeper_login(
    data_dir: String,
    request: String,
    code: String,
    device_name: String,
) -> Result<LoomSession> {
    on_rt(async move {
        let jwt = beeper::submit_code(&request, &code).await?;
        let c = LoomClient::login_jwt(&data_dir, beeper::HOMESERVER, &jwt, &device_name).await?;
        Ok(session(&data_dir, c))
    })
    .await
}

/// Where a sign-in goes. See `loom_core::discover_login`.
pub struct LoginServer {
    pub homeserver: String,
    pub password: bool,
    pub beeper: bool,
}

pub async fn discover_login(user: String, homeserver: String) -> Result<LoginServer> {
    on_rt(async move {
        let s = loom_core::discover_login(&user, &homeserver).await?;
        Ok(LoginServer {
            homeserver: s.homeserver,
            password: s.password,
            beeper: s.beeper,
        })
    })
    .await
}

/// Matrix password login (m.login.password) against any homeserver URL.
pub async fn password_login(
    data_dir: String,
    homeserver: String,
    user: String,
    password: String,
    device_name: String,
) -> Result<LoomSession> {
    on_rt(async move {
        let c = LoomClient::login_password(&data_dir, &homeserver, &user, &password, &device_name)
            .await?;
        Ok(session(&data_dir, c))
    })
    .await
}

pub async fn restore_session(data_dir: String) -> Result<Option<LoomSession>> {
    if let Some(s) = current(&data_dir) {
        return Ok(Some(s));
    }
    // One restore at a time: a burst of pushes must not open the crypto
    // store twice.
    static RESTORE: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());
    on_rt(async move {
        let _g = RESTORE.lock().await;
        if let Some(s) = current(&data_dir) {
            return Ok(Some(s));
        }
        Ok(LoomClient::restore(&data_dir)
            .await?
            .map(|c| session(&data_dir, c)))
    })
    .await
}

impl LoomSession {
    #[frb(sync)]
    pub fn user_id(&self) -> String {
        self.inner.user_id()
    }

    pub async fn start_sync(&self, sink: StreamSink<String>) -> Result<()> {
        let c = self.inner.clone();
        on_rt(async move {
            c.start_sync(move |s| {
                let _ = sink.add(s);
            })
            .await
        })
        .await
    }

    pub async fn rooms(&self, sink: StreamSink<Vec<RoomSummary>>) -> Result<()> {
        let c = self.inner.clone();
        on_rt(async move {
            c.subscribe_rooms(move |rooms| {
                let _ = sink.add(
                    rooms
                        .into_iter()
                        .map(|r| RoomSummary {
                            id: r.id,
                            name: r.name,
                            last_sender: r.last_sender,
                            last_message: r.last_message,
                            last_ts: r.last_ts,
                            preview_settled: r.preview_settled,
                            last_read: r.last_read,
                            unread: r.unread,
                            encrypted: r.encrypted,
                            network: r.network,
                            dm_identifiers: r.dm_identifiers,
                            is_direct: r.is_direct,
                            marked_unread: r.marked_unread,
                            invite: r.invite,
                            is_space: r.is_space,
                            is_channel: r.is_channel,
                            server: r.server,
                            is_bridge_bot: r.is_bridge_bot,
                            favourite: r.favourite,
                            pin_order: r.pin_order,
                            low_priority: r.low_priority,
                            muted: r.muted,
                            archived: r.archived,
                            local_bridge: r.local_bridge,
                            avatar: r.avatar,
                            faces: r
                                .faces
                                .into_iter()
                                .map(|t| Typer {
                                    user_id: t.user_id,
                                    name: t.name,
                                    avatar: t.avatar,
                                })
                                .collect(),
                            reactions: r.reactions,
                        })
                        .collect(),
                );
            })
            .await
        })
        .await
    }

    pub async fn timeline(
        &self,
        room_id: String,
        sink: StreamSink<Vec<TimelineEntry>>,
    ) -> Result<()> {
        let c = self.inner.clone();
        on_rt(async move {
            c.subscribe_timeline(&room_id, move |items| {
                let _ = sink.add(
                    items
                        .into_iter()
                        .map(|i| TimelineEntry {
                            id: i.id,
                            sender: i.sender,
                            sender_name: i.sender_name,
                            sender_avatar: i.sender_avatar,
                            body: i.body,
                            ts: i.ts,
                            is_own: i.is_own,
                            kind: i.kind,
                            send_state: i.send_state,
                            event_id: i.event_id,
                            reply_to: i.reply_to,
                            edited: i.edited,
                            reactions: i.reactions,
                            my_reactions: i.my_reactions,
                            reaction_states: i.reaction_states,
                            reaction_bridge: i
                                .reaction_bridge
                                .into_iter()
                                .map(|(k, b)| (k, bridge(b)))
                                .collect(),
                            tapbacks: i
                                .tapbacks
                                .into_iter()
                                .map(|(k, t)| {
                                    (
                                        k,
                                        Tapback {
                                            step: t.step,
                                            reason: t.reason,
                                            retry: t.retry,
                                        },
                                    )
                                })
                                .collect(),
                            delivery: i.delivery,
                            bridge_status: i.bridge_status.map(bridge),
                            edit_status: i.edit_status.map(bridge),
                            redaction_status: i.redaction_status.map(bridge),
                            read_by: i.read_by,
                            read_receipts: i
                                .read_receipts
                                .into_iter()
                                .map(|r| ReadReceipt {
                                    user_id: r.user_id,
                                    ts: r.ts,
                                })
                                .collect(),
                            media: i.media.map(media),
                            reply: i.reply.map(|r| ReplyQuote {
                                event_id: r.event_id,
                                sender: r.sender,
                                sender_name: r.sender_name,
                                body: r.body,
                                media: r.media.map(media),
                            }),
                            thread_root: i.thread_root,
                            geo_uri: i.geo_uri,
                            html: i.html,
                        })
                        .collect(),
                );
            })
            .await
        })
        .await
    }

    pub async fn paginate_back(&self, room_id: String, count: u16) -> Result<bool> {
        let c = self.inner.clone();
        on_rt(async move { c.paginate_back(&room_id, count).await }).await
    }

    /// Fetches the newest events of a room the list has no preview for.
    pub async fn fill_preview(&self, room_id: String) -> Result<()> {
        let c = self.inner.clone();
        on_rt(async move { c.fill_preview(&room_id).await }).await
    }

    pub async fn send_text(&self, room_id: String, body: String) -> Result<()> {
        let c = self.inner.clone();
        on_rt(async move { c.send_text(&room_id, &body).await }).await
    }

    /// People who can be @mentioned in a room, sorted by name.
    pub async fn mention_candidates(&self, room_id: String) -> Result<Vec<Typer>> {
        let c = self.inner.clone();
        on_rt(async move {
            Ok(c.mention_candidates(&room_id)
                .await?
                .into_iter()
                .map(|t| Typer {
                    user_id: t.user_id,
                    name: t.name,
                    avatar: t.avatar,
                })
                .collect())
        })
        .await
    }

    /// Sends an m.location message with a `geo:` URI (RFC 5870).
    pub async fn send_location(
        &self,
        room_id: String,
        body: String,
        geo_uri: String,
    ) -> Result<()> {
        let c = self.inner.clone();
        on_rt(async move { c.send_location(&room_id, &body, &geo_uri).await }).await
    }

    /// Use `TimelineEntry.id` from this room's snapshot. For a reaction the result
    /// means added vs removed; receipt and retry return whether any work was needed.
    pub async fn timeline_action(
        &self,
        room_id: String,
        item_id: String,
        action: TimelineAction,
    ) -> Result<bool> {
        use loom_core::actions::ItemAction as A;
        let action = match action {
            TimelineAction::Edit { body } => A::Edit(body),
            TimelineAction::Reply { body } => A::Reply(body),
            TimelineAction::Reaction { key } => A::React(key),
            TimelineAction::Read { private } => A::Read { private },
            TimelineAction::Retry => A::Retry,
            TimelineAction::Cancel => A::Cancel,
            TimelineAction::RetryReaction { key } => A::RetryReaction(key),
            TimelineAction::RetryEdit => A::RetryEdit,
            TimelineAction::RetryRedaction => A::RetryRedaction,
            TimelineAction::Redact { reason } => A::Redact { reason },
        };
        let c = self.inner.clone();
        on_rt(async move { c.item_action(&room_id, &item_id, action).await }).await
    }

    pub async fn resolve_notification(
        &self,
        room_id: String,
        event_id: String,
    ) -> Result<PushPreview> {
        let c = self.inner.clone();
        Ok(preview(
            on_rt(async move { c.notification(&room_id, &event_id).await }).await?,
        ))
    }

    /// New messages the account's push rules say should notify, while the
    /// app is open (web notifications, #95). Subscribe once per session.
    pub async fn notifications(&self, sink: StreamSink<InAppNotice>) -> Result<()> {
        let c = self.inner.clone();
        on_rt(async move {
            c.subscribe_notifications(move |room_id, event_id, r| {
                let _ = sink.add(InAppNotice {
                    room_id,
                    event_id,
                    preview: preview(r),
                });
            })
            .await;
            Ok(())
        })
        .await
    }

    /// Pin (`m.favourite`), Low (`m.lowpriority`), Mute and Mark unread
    /// from the chat-row long-press.
    pub async fn set_favourite(&self, room_id: String, on: bool) -> Result<()> {
        let c = self.inner.clone();
        on_rt(async move { c.set_favourite(&room_id, on).await }).await
    }

    /// Beeper's Archive (`com.beeper.inbox.done`); new activity brings it back.
    pub async fn set_archived(&self, room_id: String, on: bool) -> Result<()> {
        let c = self.inner.clone();
        on_rt(async move { c.set_archived(&room_id, on).await }).await
    }

    /// Names of the people typing in the room, now and on every change. The
    /// SDK handler goes away once Dart cancels the stream.
    pub async fn typing(&self, room_id: String, sink: StreamSink<Vec<Typer>>) -> Result<()> {
        let c = self.inner.clone();
        on_rt(async move {
            c.subscribe_typing(&room_id, move |typers| {
                sink.add(
                    typers
                        .into_iter()
                        .map(|t| Typer {
                            user_id: t.user_id,
                            name: t.name,
                            avatar: t.avatar,
                        })
                        .collect(),
                )
                .is_ok()
            })
            .await
        })
        .await
    }

    pub async fn set_low_priority(&self, room_id: String, on: bool) -> Result<()> {
        let c = self.inner.clone();
        on_rt(async move { c.set_low_priority(&room_id, on).await }).await
    }

    pub async fn set_muted(&self, room_id: String, on: bool) -> Result<()> {
        let c = self.inner.clone();
        on_rt(async move { c.set_muted(&room_id, on).await }).await
    }

    pub async fn mark_unread(&self, room_id: String) -> Result<()> {
        let c = self.inner.clone();
        on_rt(async move { c.mark_unread(&room_id).await }).await
    }

    /// Fully-read marker and read receipt (private when `private`) on the
    /// newest event, plus clearing "marked unread".
    pub async fn mark_read(&self, room_id: String, private: bool) -> Result<bool> {
        let c = self.inner.clone();
        on_rt(async move { c.mark_read(&room_id, private).await }).await
    }

    /// Starts or stops this account's typing notice in the room (#249).
    pub async fn send_typing(&self, room_id: String, typing: bool) -> Result<()> {
        let c = self.inner.clone();
        on_rt(async move { c.send_typing(&room_id, typing).await }).await
    }

    /// Sends a photo or file through the SDK send queue; `width`/`height` for images.
    pub async fn send_media(
        &self,
        room_id: String,
        bytes: Vec<u8>,
        filename: String,
        mimetype: String,
        caption: Option<String>,
        width: Option<u32>,
        height: Option<u32>,
        duration_ms: Option<u64>,
    ) -> Result<()> {
        let c = self.inner.clone();
        on_rt(async move {
            c.send_media(
                &room_id,
                bytes,
                &filename,
                &mimetype,
                caption,
                width,
                height,
                duration_ms,
            )
            .await
        })
        .await
    }

    /// Downloads and decrypts `MediaInfo.source` (or `.thumbnail`). A size asks
    /// the server for a thumbnail when the source is unencrypted.
    pub async fn media_bytes(
        &self,
        source: String,
        width: Option<u32>,
        height: Option<u32>,
        cancellation: &MediaCancellation,
    ) -> Result<Vec<u8>> {
        let c = self.inner.clone();
        let thumb = width.zip(height);
        let signal = cancellation.0.clone();
        on_rt(async move {
            // Race on the core's runtime so cancellation drops the SDK
            // download itself, even when on_rt spawned a native task.
            tokio::select! {
                biased;
                _ = signal.notified() => anyhow::bail!("media load cancelled"),
                result = c.media_bytes(&source, thumb) => result,
            }
        })
        .await
    }

    /// "Delete for me": hides a message on this account's devices only.
    pub async fn hide_for_me(&self, room_id: String, item_id: String) -> Result<()> {
        let c = self.inner.clone();
        on_rt(async move { c.hide_for_me(&room_id, &item_id).await }).await
    }

    /// Contacts combined or split by hand, as account-data JSON (#111).
    pub async fn people_links(&self) -> Result<String> {
        let c = self.inner.clone();
        on_rt(async move { c.people_links().await }).await
    }

    /// Replaces the account's manual contact links.
    pub async fn set_people_links(&self, json: String) -> Result<()> {
        let c = self.inner.clone();
        on_rt(async move { c.set_people_links(&json).await }).await
    }

    /// Registers this device's pusher; `gateway` None removes it.
    pub async fn set_pusher(
        &self,
        app_id: String,
        pushkey: String,
        gateway: Option<String>,
        device_name: String,
    ) -> Result<()> {
        let c = self.inner.clone();
        on_rt(async move {
            c.set_pusher(&app_id, &pushkey, gateway.as_deref(), &device_name)
                .await
        })
        .await
    }

    pub async fn request_device_verification(&self, device_id: String) -> Result<String> {
        let c = self.inner.clone();
        on_rt(async move { c.request_sas(&device_id).await }).await
    }

    /// This account's avatar, a source for `media_bytes`.
    pub async fn own_avatar(&self) -> Result<Option<String>> {
        let c = self.inner.clone();
        Ok(on_rt(async move { Ok::<_, anyhow::Error>(c.own_avatar().await) }).await?)
    }

    /// Fills the preview of every room without one, eight at a time, each
    /// given up after 15 s.
    pub async fn fill_previews(&self) {
        let c = self.inner.clone();
        on_rt(async move {
            c.fill_previews().await;
            anyhow::Ok(())
        })
        .await
        .ok();
    }

    #[frb(sync)]
    pub fn fill_progress(&self) -> FillProgress {
        let p = self.inner.fill_progress();
        FillProgress {
            done: p.done,
            total: p.total,
            ms: p.ms,
            stale: p.stale,
            timed_out: p.timed_out,
        }
    }

    /// Chats done and total while recovery decrypts history; empty when idle.
    #[frb(sync)]
    pub fn history_progress(&self) -> Vec<u32> {
        self.inner
            .history_progress()
            .map(|(d, t)| vec![d, t])
            .unwrap_or_default()
    }

    /// Asks every other device of this account; the first to accept wins.
    pub async fn request_self_verification(&self) -> Result<String> {
        let c = self.inner.clone();
        on_rt(async move { c.request_self_verification().await }).await
    }

    /// A pending request from another of this account's devices.
    pub async fn incoming_verification(&self) -> Result<Option<String>> {
        let c = self.inner.clone();
        Ok(on_rt(async move { Ok::<_, anyhow::Error>(c.incoming_verification().await) }).await?)
    }

    pub async fn verification_state(&self, flow_id: String) -> Result<VerificationSnapshot> {
        let c = self.inner.clone();
        let (state, numbers, emoji) = on_rt(async move { c.sas_state(&flow_id).await }).await?;
        Ok(VerificationSnapshot {
            state: state.into(),
            decimals: numbers.map(|(a, b, c)| vec![a, b, c]),
            emoji: emoji.iter().map(|(s, _)| s.clone()).collect(),
            emoji_names: emoji.into_iter().map(|(_, d)| d).collect(),
        })
    }

    /// ConfirmMatch must come from a person comparing all three numbers, never a timer.
    pub async fn verification_action(
        &self,
        flow_id: String,
        action: VerificationAction,
    ) -> Result<()> {
        use loom_core::actions::SasAction as A;
        let action = match action {
            VerificationAction::AcceptRequest => A::AcceptRequest,
            VerificationAction::Start => A::Start,
            VerificationAction::AcceptSas => A::AcceptSas,
            VerificationAction::ConfirmMatch => A::ConfirmMatch,
            VerificationAction::Cancel => A::Cancel,
        };
        let c = self.inner.clone();
        on_rt(async move { c.advance_sas(&flow_id, action).await }).await
    }

    pub async fn recover(&self, recovery_key: String) -> Result<()> {
        let c = self.inner.clone();
        on_rt(async move { c.recover(&recovery_key).await }).await
    }

    pub async fn e2ee_status(&self) -> Result<E2eeStatus> {
        let c = self.inner.clone();
        on_rt(async move {
            let s = c.e2ee_status().await?;
            Ok(E2eeStatus {
                device_id: s.device_id,
                recovery: s.recovery,
                backup: s.backup,
                cross_signing_complete: s.cross_signing_complete,
                device_verified: s.device_verified,
            })
        })
        .await
    }
}

pub enum TimelineAction {
    Edit {
        body: String,
    },
    Reply {
        body: String,
    },
    Reaction {
        key: String,
    },
    Read {
        private: bool,
    },
    /// Re-sends a failed message with its original transaction ID.
    Retry,
    /// Drops a message that has not been sent.
    Cancel,
    /// Re-sends this account's failed reaction (same transaction ID).
    RetryReaction {
        key: String,
    },
    /// Re-sends this account's failed edit or redaction of the item.
    RetryEdit,
    RetryRedaction,
    Redact {
        reason: Option<String>,
    },
}
fn preview(r: loom_core::actions::PushResult) -> PushPreview {
    use loom_core::actions::PushResult as P;
    match r {
        P::Message {
            room,
            sender,
            sender_id,
            sender_avatar,
            room_avatar,
            body,
            image,
            is_direct,
            ts,
        } => PushPreview::Message {
            room,
            sender,
            sender_id,
            sender_avatar,
            room_avatar,
            body,
            image,
            is_direct,
            ts,
        },
        P::Filtered => PushPreview::Filtered,
        P::Redacted => PushPreview::Redacted,
        P::NotFound => PushPreview::NotFound,
    }
}

/// A message to notify about in the open app, from `notifications`.
pub struct InAppNotice {
    pub room_id: String,
    /// Tags the browser notification, so a repeat of the event replaces it.
    pub event_id: String,
    pub preview: PushPreview,
}

pub enum PushPreview {
    Message {
        room: String,
        sender: String,
        sender_id: String,
        /// `MediaSource` JSON for `media_bytes`.
        sender_avatar: Option<String>,
        room_avatar: Option<String>,
        /// A photo's caption, or "📷 Photo" when it has none.
        body: Option<String>,
        /// A photo's thumbnail as `MediaSource` JSON for `media_bytes`.
        image: Option<String>,
        is_direct: bool,
        ts: u64,
    },
    Filtered,
    Redacted,
    NotFound,
}
pub enum VerificationAction {
    AcceptRequest,
    Start,
    AcceptSas,
    ConfirmMatch,
    Cancel,
}
pub struct VerificationSnapshot {
    pub state: String,
    pub decimals: Option<Vec<u16>>,
    /// The seven SAS emoji and their spec names, once both sides have keys.
    pub emoji: Vec<String>,
    pub emoji_names: Vec<String>,
}

/// Sync: it only installs logging, and the web build has no FRB worker pool.
#[frb(init, sync)]
pub fn init_app() {
    #[cfg(target_family = "wasm")]
    crate::web_logging::init();
    #[cfg(not(target_family = "wasm"))]
    init_native_logging();
}

#[cfg(not(target_family = "wasm"))]
fn init_native_logging() {
    flutter_rust_bridge::setup_default_user_utils();
    use tracing_subscriber::{EnvFilter, filter::filter_fn, prelude::*};
    let filter = EnvFilter::new("loom_core=info,matrix_sdk::sliding_sync=info,warn");
    let noise = filter_fn(|m| !crate::known_sdk_noise(m));
    #[cfg(target_os = "android")]
    let _ = tracing_subscriber::registry()
        .with(paranoid_android::layer("loom").with_filter(noise))
        .with(filter)
        .try_init();
    #[cfg(not(target_os = "android"))]
    let _ = tracing_subscriber::registry()
        .with(tracing_subscriber::fmt::layer().with_filter(noise))
        .with(filter)
        .try_init();
}
