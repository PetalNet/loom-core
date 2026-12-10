//! UI actions delegate to the SDK objects that own their state.
use crate::LoomClient;
use crate::SdkResult;
use anyhow::{Context, Result, ensure};
use matrix_sdk::{
    encryption::verification::{VerificationRequest, VerificationRequestState},
    room::edit::EditedContent,
    ruma::{
        EventId, RoomId,
        api::client::receipt::create_receipt::v3::ReceiptType,
        events::{
            key::verification::VerificationMethod,
            room::message::RoomMessageEventContentWithoutRelation as Message,
        },
    },
};
use matrix_sdk_ui::timeline::{
    AttachmentConfig, AttachmentSource, SendTarget, TimelineEventItemId,
};

pub enum ItemAction {
    Edit(String),
    Reply(String),
    React(String),
    Read {
        private: bool,
    },
    /// Re-sends a failed local echo with its original transaction ID.
    Retry,
    /// Same for this account's reaction, edit or redaction of the item.
    RetryReaction(String),
    RetryEdit,
    RetryRedaction,
    /// Drops a local echo that has not gone out.
    Cancel,
    Redact {
        reason: Option<String>,
    },
}

pub enum PushResult {
    Message {
        room: String,
        sender: String,
        sender_id: String,
        /// `MediaSource` JSON for `media_bytes`, like `RoomSummary.avatar`.
        sender_avatar: Option<String>,
        room_avatar: Option<String>,
        /// The caption of a photo or video, or its kind ("📷 Photo") when it
        /// has none.
        body: Option<String>,
        /// A photo's thumbnail (or the photo) as `MediaSource` JSON.
        image: Option<String>,
        is_direct: bool,
        ts: u64,
    },
    Filtered,
    Redacted,
    NotFound,
}

impl LoomClient {
    /// `item_id` comes from a timeline snapshot, not from the homeserver. A
    /// reply also takes the original's event ID, which outlives the snapshot
    /// (a reply draft restored after a reload) and needs no loaded item.
    pub async fn item_action(
        &self,
        room_id: &str,
        item_id: &str,
        action: ItemAction,
    ) -> Result<bool> {
        let tl = self.timeline(room_id).await?;
        if let (ItemAction::Reply(body), Ok(original)) = (&action, EventId::parse(item_id)) {
            tl.send_reply(crate::markdown_message(&body), original)
                .await
                .sdk()?;
            return Ok(true);
        }
        let items = tl.items().await;
        let event = items
            .iter()
            .find(|i| i.unique_id().0 == item_id)
            .and_then(|i| i.as_event())
            .context("item no longer in this timeline")?;
        let id = event.identifier();
        let remote = || match &id {
            TimelineEventItemId::EventId(id) => Ok(id.clone()),
            _ => anyhow::bail!("item has no remote event ID yet"),
        };
        match action {
            ItemAction::Edit(body) => {
                tl.edit(
                    &id,
                    EditedContent::RoomMessage(crate::markdown_message(&body)),
                )
                .await
                .sdk()?;
                Ok(true)
            }
            ItemAction::Reply(body) => {
                tl.send_reply(crate::markdown_message(&body), remote()?)
                    .await
                    .sdk()?;
                Ok(true)
            }
            ItemAction::React(key) => Ok(tl.toggle_reaction(&id, &key).await.sdk()?),
            ItemAction::Read { private } => Ok(tl
                .send_single_receipt(
                    if private {
                        ReceiptType::ReadPrivate
                    } else {
                        ReceiptType::Read
                    },
                    remote()?,
                )
                .await
                .sdk()?),
            // A local send failure re-sends the queued request with its
            // transaction ID. Otherwise the homeserver has the event and the
            // bridge reported FAIL_RETRIABLE, so it goes out again as a new
            // event, once per failed event.
            ItemAction::Retry => {
                if tl.retry_send(&id, SendTarget::Event).await.sdk()? {
                    return Ok(true);
                }
                let target = remote()?;
                ensure!(
                    event.content().as_message().is_some(),
                    "only messages can be re-sent"
                );
                // The copy keeps the original content (reply relation,
                // mentions, media) and carries mautrix's retry marker, so
                // every device and every restart sees it was re-sent.
                let raw = event.original_json().context("no original event")?;
                let mut content: serde_json::Value =
                    raw.get_field("content")?.context("no content")?;
                content[crate::bridged::RETRY] =
                    serde_json::json!({"original_event_id": target.as_str(), "retry_count": 1});
                self.bridge_retry(room_id, target.as_str(), |b| b.event(target.as_str()))
                    .await?;
                self.room(room_id)?
                    .send_queue()
                    .send_raw(
                        matrix_sdk::ruma::serde::Raw::new(&content)?.cast_unchecked(),
                        "m.room.message".to_owned(),
                    )
                    .await
                    .sdk()?;
                // The marker already records the re-send; hiding is cosmetic.
                if let Err(e) = self.hide_event(target.to_string()).await {
                    tracing::warn!("hide re-sent original: {e}");
                }
                Ok(true)
            }
            ItemAction::RetryReaction(key) => {
                if tl
                    .retry_send(&id, SendTarget::Reaction { key: key.clone() })
                    .await
                    .sdk()?
                {
                    return Ok(true);
                }
                let target = remote()?;
                let b = self.bridged(room_id).await?;
                let reaction = b
                    .reaction_event(target.as_str(), &key)
                    .context("no reaction of ours")?
                    .to_owned();
                self.bridge_retry(room_id, &reaction, |b| b.reaction(target.as_str(), &key))
                    .await?;
                // Toggle off (redacts the failed reaction), then on again.
                tl.toggle_reaction(&id, &key).await.sdk()?;
                tl.toggle_reaction(&id, &key).await.sdk()?;
                Ok(true)
            }
            ItemAction::RetryEdit => {
                if tl.retry_send(&id, SendTarget::Edit).await.sdk()? {
                    return Ok(true);
                }
                let target = remote()?;
                let b = self.bridged(room_id).await?;
                let edit = b
                    .edit_event(target.as_str())
                    .context("no edit of ours")?
                    .to_owned();
                self.bridge_retry(room_id, &edit, |b| b.edit(target.as_str()))
                    .await?;
                let msg = event.content().as_message().context("not a message")?;
                tl.edit(
                    &id,
                    EditedContent::RoomMessage(Message::new(msg.msgtype().clone())),
                )
                .await
                .sdk()?;
                Ok(true)
            }
            ItemAction::RetryRedaction => {
                if tl.retry_send(&id, SendTarget::Redaction).await.sdk()? {
                    return Ok(true);
                }
                // Beeper accepts a second redaction of an already redacted
                // event without creating one (verified 2026-12-03), so the
                // bridge never sees it: a bridge failure here is final.
                anyhow::bail!("the network still has this message; the bridge did not delete it")
            }
            ItemAction::Cancel => Ok(tl.abort_send(&id, SendTarget::Event).await.sdk()?),
            ItemAction::Redact { reason } => {
                tl.redact(&id, reason.as_deref()).await.sdk()?;
                Ok(true)
            }
        }
    }

    /// What the room's bridge said about this account's events.
    pub(crate) async fn bridged(&self, room_id: &str) -> Result<crate::bridged::Bridged> {
        let room = self.room(room_id)?;
        let bots = crate::bridge_bots(&room).await;
        let (cache, _drop) = self
            .client()
            .event_cache()
            .context("event cache")?
            .room(room.room_id())
            .await
            .sdk()?;
        let events = cache.events().await.sdk()?;
        Ok(crate::bridged::Bridged::new(
            &self.user_id(),
            &bots,
            &events,
        ))
    }

    /// Allows one re-send per failed event, and only for FAIL_RETRIABLE.
    async fn bridge_retry(
        &self,
        room_id: &str,
        failed_event: &str,
        status: impl Fn(&crate::bridged::Bridged) -> Option<&crate::BridgeStatus>,
    ) -> Result<()> {
        let b = self.bridged(room_id).await?;
        match status(&b).map(|s| s.status.as_str()) {
            Some("FAIL_RETRIABLE") => {}
            Some("FAIL_PERMANENT") => anyhow::bail!("the bridge rejected this permanently"),
            _ => anyhow::bail!("nothing to retry"),
        }
        anyhow::ensure!(!b.retried(failed_event), "already re-sent");
        anyhow::ensure!(
            self.resent.lock().unwrap().insert(failed_event.to_owned()),
            "already re-sent"
        );
        Ok(())
    }

    /// Marks the room read up to its newest event: moves the fully-read
    /// marker (`m.fully_read`) there and sends a read receipt, private
    /// (`m.read.private`, seen only by this account) when `private`, and
    /// clears the "marked unread" flag, which zeroes the room's unread
    /// count. False when the room has no remote event to point at yet.
    pub async fn mark_read(&self, room_id: &str, private: bool) -> Result<bool> {
        use matrix_sdk::room::Receipts;
        let room = self.room(room_id)?;
        if room.is_marked_unread() {
            room.set_unread_flag(false).await.sdk()?;
        }
        let tl = self.timeline(room_id).await?;
        let Some(newest) = tl.latest_event_id().await else {
            return Ok(false);
        };
        let receipts = Receipts::new().fully_read_marker(newest.clone());
        let receipts = if private {
            receipts.private_read_receipt(newest)
        } else {
            receipts.public_read_receipt(newest)
        };
        // Skips any receipt that wouldn't move forward.
        tl.send_multiple_receipts(receipts).await.sdk()?;
        Ok(true)
    }

    /// Tells the room this account is typing, or has stopped. The SDK
    /// sends at most one "typing" every few seconds while it holds.
    pub async fn send_typing(&self, room_id: &str, typing: bool) -> Result<()> {
        self.room(room_id)?.typing_notice(typing).await.sdk()?;
        Ok(())
    }

    /// Chat-row actions (stock1, 4): Pin is the `m.favourite` tag, Low is
    /// `m.lowpriority`, and Mute is the room's notification mode, so all
    /// three follow the account to other clients.
    pub async fn set_favourite(&self, room_id: &str, on: bool) -> Result<()> {
        self.room(room_id)?.set_is_favourite(on, None).await.sdk()?;
        Ok(())
    }

    /// Beeper's Archive. On Beeper this is the server's inbox_state call
    /// (what mautrix bridges use), which stores `com.beeper.inbox.done`
    /// room account data with the `com.beeper.hs.order` it was archived at;
    /// `at_order` 0 unarchives (a null `done` is a server error). Elsewhere
    /// Loom writes the same account data itself so it reads back the same.
    pub async fn set_archived(&self, room_id: &str, on: bool) -> Result<()> {
        let room = self.room(room_id)?;
        let beeper = self
            .client
            .unstable_features()
            .await
            .is_ok_and(|f| f.iter().any(|f| f.as_str() == "com.beeper.inbox_state"));
        if !beeper {
            let now = u64::from(matrix_sdk::ruma::MilliSecondsSinceUnixEpoch::now().0);
            let content =
                serde_json::json!({"at_order": u64::from(on), "at_ts": now, "updated_ts": now});
            room.set_account_data_raw(
                crate::INBOX_DONE.into(),
                matrix_sdk::ruma::serde::Raw::new(&content)?.cast_unchecked(),
            )
            .await
            .sdk()?;
            return Ok(());
        }
        let order = if on { latest_order(&room).await? } else { 0 };
        let mut url = self.client.homeserver();
        url.path_segments_mut()
            .map_err(|()| anyhow::anyhow!("homeserver URL"))?
            .pop_if_empty()
            .extend(["_matrix", "client", "unstable", "com.beeper.inbox", "user"])
            .push(self.client.user_id().context("signed out")?.as_str())
            .extend(["rooms", room.room_id().as_str(), "inbox_state"]);
        let resp = crate::http()?
            .put(url)
            .bearer_auth(self.client.access_token().context("signed out")?)
            .json(&serde_json::json!({"done": {"at_delta": 0, "at_order": order}}))
            .send()
            .await?;
        ensure!(
            resp.status().is_success(),
            "inbox_state: HTTP {}",
            resp.status()
        );
        Ok(())
    }

    pub async fn set_low_priority(&self, room_id: &str, on: bool) -> Result<()> {
        self.room(room_id)?
            .set_is_low_priority(on, None)
            .await
            .sdk()?;
        Ok(())
    }

    pub async fn set_muted(&self, room_id: &str, on: bool) -> Result<()> {
        use matrix_sdk::notification_settings::RoomNotificationMode as M;
        let room = self.room(room_id)?;
        let settings = self.client.notification_settings().await;
        if on {
            settings
                .set_room_notification_mode(room.room_id(), M::Mute)
                .await?;
        } else {
            settings
                .delete_user_defined_room_rules(room.room_id())
                .await?;
        }
        // Refresh the cached mode the room list reads.
        room.user_defined_notification_mode().await;
        Ok(())
    }

    /// Marks the room unread (`m.marked_unread`), as other clients do.
    pub async fn mark_unread(&self, room_id: &str) -> Result<()> {
        self.room(room_id)?.set_unread_flag(true).await.sdk()?;
        Ok(())
    }

    /// Sends a photo, video or file through the SDK's send queue (local echo,
    /// upload, encryption, retry). `width`/`height` describe an image.
    pub async fn send_media(
        &self,
        room_id: &str,
        bytes: Vec<u8>,
        filename: &str,
        mimetype: &str,
        caption: Option<String>,
        width: Option<u32>,
        height: Option<u32>,
        duration_ms: Option<u64>,
    ) -> Result<()> {
        use matrix_sdk::attachment::{AttachmentInfo, BaseFileInfo, BaseImageInfo, BaseVideoInfo};
        let mime: mime::Mime = mimetype.parse().context("mimetype")?;
        let size = Some(matrix_sdk::ruma::UInt::try_from(bytes.len() as u64)?);
        let info = if mime.type_() == "image" {
            AttachmentInfo::Image(BaseImageInfo {
                width: width.map(Into::into),
                height: height.map(Into::into),
                size,
                ..Default::default()
            })
        } else if mime.type_() == "video" {
            // info.duration, width and height let every client show the
            // length and reserve the frame before it downloads.
            AttachmentInfo::Video(BaseVideoInfo {
                duration: duration_ms.map(std::time::Duration::from_millis),
                width: width.map(Into::into),
                height: height.map(Into::into),
                size,
                ..Default::default()
            })
        } else {
            AttachmentInfo::File(BaseFileInfo { size })
        };
        let config = AttachmentConfig {
            info: Some(info),
            caption: caption
                .filter(|c| !c.trim().is_empty())
                .map(matrix_sdk::ruma::events::room::message::TextMessageEventContent::markdown),
            ..Default::default()
        };
        self.timeline(room_id)
            .await?
            .send_attachment(
                AttachmentSource::Data {
                    bytes,
                    filename: filename.to_owned(),
                },
                mime,
                config,
            )
            .use_send_queue()
            .await
            .sdk()?;
        Ok(())
    }

    /// Account data holding the "Delete for me" list, synced to every
    /// device of this account and never sent to the room.
    const HIDDEN: &'static str = "dev.petalnet.loom.hidden_events";

    pub(crate) async fn load_hidden(&self) {
        use matrix_sdk::ruma::events::GlobalAccountDataEventType as T;
        let Ok(Some(raw)) = self
            .client()
            .account()
            .account_data_raw(T::from(Self::HIDDEN))
            .await
        else {
            return;
        };
        if let Ok(v) = raw.deserialize_as::<serde_json::Value>()
            && let Some(ids) = v["events"].as_array()
        {
            self.hidden
                .lock()
                .unwrap()
                .extend(ids.iter().filter_map(|i| i.as_str().map(ToOwned::to_owned)));
        }
    }

    /// Hides another person's message on this account only (no redaction).
    pub async fn hide_for_me(&self, room_id: &str, item_id: &str) -> Result<()> {
        let tl = self.timeline(room_id).await?;
        let items = tl.items().await;
        let id = items
            .iter()
            .find(|i| i.unique_id().0 == item_id)
            .and_then(|i| i.as_event())
            .and_then(|e| e.event_id().map(ToString::to_string))
            .context("item has no remote event ID")?;
        self.hide_event(id).await
    }

    /// Adds an event ID to the account's "Delete for me" list.
    pub(crate) async fn hide_event(&self, id: String) -> Result<()> {
        use matrix_sdk::ruma::{events::GlobalAccountDataEventType as T, serde::Raw};
        self.load_hidden().await;
        let all: Vec<String> = {
            let mut h = self.hidden.lock().unwrap();
            h.insert(id);
            h.iter().cloned().collect()
        };
        let content = Raw::from_json(serde_json::value::to_raw_value(
            &serde_json::json!({ "events": all }),
        )?);
        self.client()
            .account()
            .set_account_data_raw(T::from(Self::HIDDEN), content)
            .await
            .sdk()?;
        Ok(())
    }

    /// Account data holding contacts combined or split by hand (#111), as
    /// JSON `{"links": [[room IDs]], "apart": [room IDs]}`.
    const PEOPLE: &'static str = "dev.petalnet.loom.people";

    /// The account's manual contact links as JSON, or `{}` when none are set.
    pub async fn people_links(&self) -> Result<String> {
        use matrix_sdk::ruma::events::GlobalAccountDataEventType as T;
        let raw = self
            .client()
            .account()
            .account_data_raw(T::from(Self::PEOPLE))
            .await
            .sdk()?;
        Ok(raw.map_or_else(|| "{}".to_owned(), |r| r.json().get().to_owned()))
    }

    /// Replaces the account's manual contact links with `json`.
    pub async fn set_people_links(&self, json: &str) -> Result<()> {
        use matrix_sdk::ruma::{events::GlobalAccountDataEventType as T, serde::Raw};
        let value: serde_json::Value = serde_json::from_str(json)?;
        ensure!(value.is_object(), "people links must be a JSON object");
        let content = Raw::from_json(serde_json::value::to_raw_value(&value)?);
        self.client()
            .account()
            .set_account_data_raw(T::from(Self::PEOPLE), content)
            .await
            .sdk()?;
        Ok(())
    }

    /// Registers (or with `pushkey` None, removes) this device's HTTP pusher.
    /// With UnifiedPush the pushkey is the distributor's endpoint URL and the
    /// gateway is the distributor's Matrix gateway (`…/_matrix/push/v1/notify`).
    pub async fn set_pusher(
        &self,
        app_id: &str,
        pushkey: &str,
        gateway: Option<&str>,
        device_name: &str,
    ) -> Result<()> {
        use matrix_sdk::ruma::{
            api::client::push::{PusherIds, PusherInit, PusherKind},
            push::{HttpPusherData, PushFormat},
        };
        let ids = PusherIds::new(pushkey.to_owned(), app_id.to_owned());
        let Some(gateway) = gateway else {
            return Ok(self.client().pusher().delete(ids).await.sdk()?);
        };
        // UnifiedPush gateway discovery: the distributor's own Matrix gateway
        // answers GET with {"unifiedpush":{"gateway":"matrix"}}; otherwise
        // use the public one.
        let ok = async {
            let v: serde_json::Value = crate::http()
                .ok()?
                .get(gateway)
                .send()
                .await
                .ok()?
                .json()
                .await
                .ok()?;
            (v["unifiedpush"]["gateway"] == "matrix").then_some(())
        };
        let gateway = if ok.await.is_some() {
            gateway
        } else {
            tracing::warn!("{gateway} is not a Matrix push gateway; using the public one");
            "https://matrix.gateway.unifiedpush.org/_matrix/push/v1/notify"
        };
        let mut data = HttpPusherData::new(gateway.to_owned());
        data.format = Some(PushFormat::EventIdOnly);
        let pusher = PusherInit {
            ids,
            kind: PusherKind::Http(data),
            app_display_name: "Loom".to_owned(),
            device_display_name: device_name.to_owned(),
            profile_tag: None,
            lang: "en".to_owned(),
        };
        Ok(self
            .client()
            .pusher()
            .set(pusher.into(), false)
            .await
            .sdk()?)
    }

    /// Downloads (and decrypts) media from a `MediaInfo.source`. With a size
    /// and an unencrypted source, asks the server for a thumbnail instead.
    pub async fn media_bytes(
        &self,
        source: &str,
        thumbnail: Option<(u32, u32)>,
    ) -> Result<Vec<u8>> {
        use matrix_sdk::media::{MediaFormat, MediaRequestParameters, MediaThumbnailSettings};
        use matrix_sdk::ruma::events::room::MediaSource;
        let source: MediaSource = serde_json::from_str(source).context("media source")?;
        let format = match (&source, thumbnail) {
            (MediaSource::Plain(_), Some((w, h))) => {
                // Crop, so square avatars fill their circle at the size asked.
                MediaFormat::Thumbnail(MediaThumbnailSettings::with_method(
                    matrix_sdk::ruma::api::client::media::get_content_thumbnail::v3::Method::Crop,
                    w.into(),
                    h.into(),
                ))
            }
            _ => MediaFormat::File,
        };
        Ok(self
            .client()
            .media()
            .get_media_content(&MediaRequestParameters { source, format }, true)
            .await
            .sdk()?)
    }

    /// Fetches and decrypts a pushed event for a notification. With no sync
    /// loop running (app closed), first syncs once so room keys arrive.
    pub async fn notification(&self, room_id: &str, event_id: &str) -> Result<PushResult> {
        self.catch_up().await?;
        let event = EventId::parse(event_id)?;
        let room = self.room(RoomId::parse(room_id)?.as_str())?;
        let ev = match room.event(&event, None).await {
            Ok(ev) => ev,
            Err(e) => {
                tracing::warn!("push event {event_id}: {e}");
                return Ok(PushResult::NotFound);
            }
        };
        let Ok(parsed) = ev.raw().deserialize() else {
            return Ok(PushResult::NotFound);
        };
        if Some(parsed.sender()) == self.client().user_id() {
            return Ok(PushResult::Filtered);
        }
        Ok(push_result(&room, &parsed).await)
    }

    /// While the app is open (web, #95): each event synced from now on that
    /// the account's push rules say should notify, so mutes and mention
    /// rules apply, except this account's own, with the room and event IDs.
    /// Call once per session.
    pub async fn subscribe_notifications(
        &self,
        on: impl Fn(String, String, PushResult)
        + matrix_sdk_common::SendOutsideWasm
        + matrix_sdk_common::SyncOutsideWasm
        + 'static,
    ) {
        let since = u64::from(matrix_sdk::ruma::MilliSecondsSinceUnixEpoch::now().0);
        let on = std::sync::Arc::new(on);
        self.client()
            .register_notification_handler(move |n, room, client| {
                let on = on.clone();
                async move {
                    use matrix_sdk::deserialized_responses::RawAnySyncOrStrippedTimelineEvent as E;
                    // Invites arrive stripped; only timeline messages notify here.
                    let E::Sync(raw) = n.event else { return };
                    let Ok(parsed) = raw.deserialize() else {
                        return;
                    };
                    // The first sync after opening brings back what arrived
                    // while the app was closed; that is not new.
                    if Some(parsed.sender()) == client.user_id()
                        || u64::from(parsed.origin_server_ts().0) < since
                    {
                        return;
                    }
                    if let r @ PushResult::Message { .. } = push_result(&room, &parsed).await {
                        on(room.room_id().to_string(), parsed.event_id().to_string(), r);
                    }
                }
            })
            .await;
    }
}

/// A notification's text, sender and media for a fetched or synced event.
async fn push_result(
    room: &matrix_sdk::Room,
    parsed: &matrix_sdk::ruma::events::AnySyncTimelineEvent,
) -> PushResult {
    use matrix_sdk::ruma::events::room::message::MessageType;
    use matrix_sdk::ruma::events::{AnySyncMessageLikeEvent as M, AnySyncTimelineEvent as T};
    let mut image = None;
    let body = match parsed {
        T::MessageLike(M::RoomMessage(m)) => match m.as_original() {
            None => return PushResult::Redacted,
            Some(m) => Some(match &m.content.msgtype {
                MessageType::Image(i) => {
                    let source = i
                        .info
                        .as_ref()
                        .and_then(|i| i.thumbnail_source.as_ref())
                        .unwrap_or(&i.source);
                    image = serde_json::to_string(source).ok();
                    i.caption().unwrap_or("📷 Photo").to_owned()
                }
                MessageType::Video(v) => v.caption().unwrap_or("🎥 Video").to_owned(),
                other
                    if matches!(
                        m.content.relates_to,
                        Some(matrix_sdk::ruma::events::room::message::Relation::Reply { .. })
                    ) =>
                {
                    crate::strip_reply_fallback(other.body()).to_owned()
                }
                other => other.body().to_owned(),
            }),
        },
        T::MessageLike(M::RoomEncrypted(_)) => None,
        T::MessageLike(M::Sticker(_)) => Some("Sticker".to_owned()),
        T::MessageLike(M::Reaction(r)) => r
            .as_original()
            .map(|r| format!("Reacted {}", r.content.relates_to.key)),
        _ => return PushResult::Filtered,
    };
    let (sender, sender_avatar) = match room.get_member_no_sync(parsed.sender()).await {
        Ok(Some(m)) => (
            m.name().to_owned(),
            m.avatar_url().and_then(crate::avatar_source),
        ),
        _ => (parsed.sender().to_string(), None),
    };
    let name = match room.cached_display_name() {
        Some(n) => n.to_string(),
        None => room
            .display_name()
            .await
            .map(|n| n.to_string())
            .unwrap_or_default(),
    };
    PushResult::Message {
        room: name,
        sender,
        sender_id: parsed.sender().to_string(),
        sender_avatar,
        room_avatar: room.avatar_url().as_deref().and_then(crate::avatar_source),
        body,
        image,
        is_direct: room.is_direct().await.unwrap_or(false),
        ts: parsed.origin_server_ts().0.into(),
    }
}

impl LoomClient {
    /// Asks all of this account's other devices to verify this one (the
    /// own identity's request goes to every device; the first to accept
    /// wins). Returns the flow ID.
    pub async fn request_self_verification(&self) -> Result<String> {
        let me = self.client.user_id().context("not logged in")?;
        let identity = self
            .client
            .encryption()
            .get_user_identity(me)
            .await?
            .context("no cross-signing identity")?;
        Ok(identity
            .request_verification_with_methods(vec![VerificationMethod::SasV1])
            .await
            .sdk()?
            .flow_id()
            .to_owned())
    }

    /// A request from another of this account's devices still waiting for
    /// an answer here.
    pub async fn incoming_verification(&self) -> Option<String> {
        let flow = self.incoming_verification.lock().unwrap().clone()?;
        let req = self.verification_request(&flow).await.ok()?;
        matches!(req.state(), VerificationRequestState::Requested { .. }).then_some(flow)
    }

    /// Initiate SAS with one of our other devices, never auto-confirm it.
    pub async fn request_sas(&self, device_id: &str) -> Result<String> {
        let me = self.client.user_id().context("not logged in")?;
        let dev = self
            .client
            .encryption()
            .get_device(me, device_id.into())
            .await?
            .context("unknown device")?;
        Ok(dev
            .request_verification_with_methods(vec![VerificationMethod::SasV1])
            .await
            .sdk()?
            .flow_id()
            .to_owned())
    }

    async fn verification_request(&self, flow_id: &str) -> Result<VerificationRequest> {
        self.client
            .encryption()
            .get_verification_request(self.client.user_id().context("not logged in")?, flow_id)
            .await
            .context("unknown self-verification flow")
    }

    pub async fn sas_state(
        &self,
        flow_id: &str,
    ) -> Result<(&'static str, Option<(u16, u16, u16)>, Vec<(String, String)>)> {
        use VerificationRequestState::*;
        // The SDK forgets a request once it ends; the device's trust then
        // says how it ended.
        let Ok(req) = self.verification_request(flow_id).await else {
            let trusted = self
                .client
                .encryption()
                .get_own_device()
                .await
                .ok()
                .flatten()
                .is_some_and(|d| d.is_cross_signed_by_owner());
            return Ok((if trusted { "done" } else { "cancelled" }, None, vec![]));
        };
        Ok(match req.state() {
            Created { .. } => ("requested", None, vec![]),
            Requested { .. } => ("incoming", None, vec![]),
            Ready { .. } => ("ready", None, vec![]),
            Transitioned { verification } => {
                let sas = verification.sas().context("not a SAS flow")?;
                let emoji = sas
                    .emoji()
                    .map(|e| {
                        e.iter()
                            .map(|e| (e.symbol.to_owned(), e.description.to_owned()))
                            .collect()
                    })
                    .unwrap_or_default();
                (
                    if sas.is_done() {
                        "done"
                    } else if sas.is_cancelled() {
                        "cancelled"
                    } else {
                        "sas"
                    },
                    sas.decimals(),
                    emoji,
                )
            }
            Done => ("done", None, vec![]),
            Cancelled(_) => ("cancelled", None, vec![]),
        })
    }

    pub async fn advance_sas(&self, flow_id: &str, action: SasAction) -> Result<()> {
        let req = self.verification_request(flow_id).await?;
        match action {
            SasAction::AcceptRequest => req
                .accept_with_methods(vec![VerificationMethod::SasV1])
                .await
                .sdk()?,
            SasAction::Start => {
                req.start_sas()
                    .await
                    .sdk()?
                    .context("request is not ready")?;
            }
            SasAction::Cancel => req.cancel().await.sdk()?,
            SasAction::AcceptSas | SasAction::ConfirmMatch => {
                let VerificationRequestState::Transitioned { verification } = req.state() else {
                    anyhow::bail!("no SAS exchange")
                };
                let sas = verification.sas().context("not a SAS flow")?;
                if matches!(action, SasAction::ConfirmMatch) {
                    ensure!(sas.decimals().is_some(), "no comparison available");
                    sas.confirm().await.sdk()?;
                } else {
                    sas.accept().await.sdk()?;
                }
            }
        }
        Ok(())
    }
}

pub enum SasAction {
    AcceptRequest,
    Start,
    AcceptSas,
    ConfirmMatch,
    Cancel,
}

/// Beeper's `com.beeper.hs.order` of the room's newest event, which Beeper
/// compares with the archive's `at_order` to bring a chat back on activity.
async fn latest_order(room: &matrix_sdk::Room) -> Result<u64> {
    let mut opts = matrix_sdk::room::MessagesOptions::backward();
    opts.limit = 1u32.into();
    let page = room.messages(opts).await.sdk()?;
    let order = page.chunk.first().and_then(|e| {
        let v: serde_json::Value = serde_json::from_str(e.raw().json().get()).ok()?;
        v["unsigned"]["com.beeper.hs.order"].as_u64()
    });
    Ok(order.unwrap_or(1).max(1))
}
