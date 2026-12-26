//! UI actions delegate to the SDK objects that own their state.
use crate::{ChatView, LoomClient, SdkResult};
use anyhow::{Context, Result, ensure};
use matrix_sdk::{
    encryption::verification::{
        SasState, SasVerification, VerificationRequest, VerificationRequestState,
    },
    room::edit::EditedContent,
    ruma::{
        EventId, OwnedEventId, RoomId,
        api::client::receipt::create_receipt::v3::ReceiptType,
        events::{
            key::verification::VerificationMethod,
            room::message::RoomMessageEventContentWithoutRelation as Message,
        },
        push::RuleKind,
    },
};
use matrix_sdk_ui::timeline::{
    AttachmentConfig, AttachmentSource, SendTarget, Timeline, TimelineEventItemId,
};
use std::time::Duration;

/// The room's `m.fully_read` marker as the last sync left it.
async fn server_marker(room: &matrix_sdk::Room) -> Result<Option<OwnedEventId>> {
    use matrix_sdk::ruma::events::fully_read::FullyReadEventContent;
    Ok(
        match room
            .account_data_static::<FullyReadEventContent>()
            .await
            .sdk()?
        {
            Some(raw) => Some(raw.deserialize()?.content.event_id),
            None => None,
        },
    )
}

/// The event an account has read up to in a room, and when it was sent
/// (milliseconds), if this device holds it (#250).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ReadMarker {
    pub event_id: String,
    pub ts: Option<u64>,
}

/// What alerts by default in one kind of chat (#253).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AlertLevel {
    All,
    /// Mentions and keywords only.
    Mentions,
    Off,
}

/// The account's push rules the Notifications page edits.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AlertRules {
    pub direct: AlertLevel,
    pub groups: AlertLevel,
    pub keywords: Vec<String>,
}

/// The most characters an alert keyword has.
const ALERT_KEYWORD: usize = 100;

async fn alert_rules(
    settings: &matrix_sdk::notification_settings::NotificationSettings,
) -> AlertRules {
    use matrix_sdk::notification_settings::{
        IsEncrypted as E, IsOneToOne as O, RoomNotificationMode as M,
    };
    let rules = settings.ruleset().await;
    let level = async |direct: bool| {
        let silenced = rules
            .get(RuleKind::Override, off_rule(direct))
            .is_some_and(|r| r.enabled());
        if silenced {
            return AlertLevel::Off;
        }
        // A room is encrypted or it is not, and each has its own rule.
        // "All" is only true when both alert.
        let one = if direct { O::Yes } else { O::No };
        for encrypted in [E::Yes, E::No] {
            if settings
                .get_default_room_notification_mode(encrypted, one)
                .await
                != M::AllMessages
            {
                return AlertLevel::Mentions;
            }
        }
        AlertLevel::All
    };
    AlertRules {
        direct: level(true).await,
        groups: level(false).await,
        keywords: settings.enabled_keywords().await.into_iter().collect(),
    }
}

/// The override rule that silences every chat of two people, or every
/// larger one.
fn off_rule(direct: bool) -> &'static str {
    if direct {
        "dev.petalnet.loom.direct_off"
    } else {
        "dev.petalnet.loom.groups_off"
    }
}

pub enum ItemAction {
    Edit(String),
    Reply(String),
    React(String),
    /// Votes in a poll for these answer IDs, replacing this account's
    /// earlier vote; none takes the vote back.
    Vote(Vec<String>),
    /// Ends a poll this account started or, as someone who may delete other
    /// people's messages, anyone's.
    EndPoll,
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

#[derive(Clone)]
pub enum PushResult {
    Message {
        room: String,
        sender: String,
        sender_id: String,
        /// `MediaSource` JSON for `media_bytes`, like `RoomSummary.avatar`.
        sender_avatar: Option<String>,
        room_avatar: Option<String>,
        /// The caption of a photo or video, or its kind ("Photo") when it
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
    /// `item_id` comes from a snapshot of this view, not from the homeserver. A
    /// reply also takes the original's event ID, which outlives the snapshot
    /// (a reply draft restored after a reload) and needs no loaded item.
    pub async fn item_action(
        &self,
        view: impl Into<ChatView<'_>>,
        item_id: &str,
        action: ItemAction,
    ) -> Result<bool> {
        let view = view.into();
        let room_id = view.room;
        let root = self.thread_root(view).await?;
        let tl = self.timeline_at(room_id, root.clone()).await?;
        // Formatting only where the network carries it (#402).
        // "@room" only where this account may call on everyone (#239).
        let text = async |body: &str| {
            crate::text_message(
                body,
                self.formatting(room_id).await,
                self.may_call_room(room_id, body).await,
            )
        };
        if let (ItemAction::Reply(body), Ok(original)) = (&action, EventId::parse(item_id)) {
            if let Some(root) = &root {
                self.ensure_in_thread(room_id, root, &original).await?;
            }
            let tl = self.replies_to(room_id, &original, tl).await?;
            let content = self.typed_message(room_id, body).await;
            tl.send_reply(content, original).await.sdk()?;
            return Ok(true);
        }
        let view_tl = tl;
        let (tl, event) = self.item_in(room_id, root.as_ref(), item_id).await?;
        let event = &event;
        let id = event.identifier();
        let remote = || match &id {
            TimelineEventItemId::EventId(id) => Ok(id.clone()),
            _ => anyhow::bail!("item has no remote event ID yet"),
        };
        match action {
            ItemAction::Edit(body) => {
                use matrix_sdk::ruma::events::room::message::MessageType;
                self.ensure_may_change(room_id, true, false).await?;
                let new = text(&body).await;
                let content = match event.content().as_message().map(|m| m.msgtype()) {
                    // The words with a photo, video, audio or file are its
                    // caption; a message in its place would drop the file.
                    Some(
                        MessageType::Image(_)
                        | MessageType::Video(_)
                        | MessageType::Audio(_)
                        | MessageType::File(_),
                    ) => {
                        let (caption, mentions) = caption_of(new)?;
                        EditedContent::MediaCaption {
                            caption: Some(caption.body),
                            formatted_caption: caption.formatted,
                            mentions,
                        }
                    }
                    Some(MessageType::Location(_)) => {
                        anyhow::bail!("a location cannot be edited")
                    }
                    // An action stays one.
                    Some(MessageType::Emote(_)) => EditedContent::RoomMessage(crate::as_emote(new)),
                    _ => EditedContent::RoomMessage(new),
                };
                let edit = async { tl.edit(&id, content).await.sdk() };
                // Editing a queued reply to an unsent message would send it
                // without its original.
                if matches!(id, TimelineEventItemId::TransactionId(_)) {
                    self.outbox.park_replies(tl.room(), edit).await?;
                } else {
                    edit.await?;
                }
                Ok(true)
            }
            ItemAction::Reply(body) => {
                let content = self.typed_message(room_id, &body).await;
                // A sent local echo keeps its transaction ID until it syncs.
                match (&id, event.event_id()) {
                    (_, Some(original)) => {
                        let original = original.to_owned();
                        let tl = self.replies_to(room_id, &original, tl.clone()).await?;
                        tl.send_reply(content, original).await.sdk()?;
                    }
                    (TimelineEventItemId::TransactionId(original), None) => {
                        let reply = crate::outbox::reply_to_unsent(
                            content,
                            original,
                            event.content().thread_root(),
                        )?;
                        let send = async { tl.send(reply.into()).await.sdk() };
                        self.outbox.park_replies(tl.room(), send).await?;
                    }
                    (_, None) => anyhow::bail!("no message to reply to"),
                }
                Ok(true)
            }
            ItemAction::React(key) => Ok(tl.toggle_reaction(&id, &key).await.sdk()?),
            ItemAction::Vote(answers) => {
                use matrix_sdk::ruma::events::poll::{
                    response::PollResponseEventContent,
                    unstable_response::UnstablePollResponseEventContent as Response,
                };
                // An end nobody had the right to send closes no poll.
                let room = self.room(room_id)?;
                // One tap at a time, so each builds on the one before it.
                let tap = self.choices.tap().await;
                let events = self.held_events(view).await?;
                let polls = crate::polls_of(&room, &events).await;
                let polls = self.choices.on(polls, &events);
                let me = self.client.user_id();
                let (poll, tally) = crate::poll_tally(event, me, &polls).context("not a poll")?;
                ensure!(!tally.ended, "this poll has ended");
                // A vote naming an answer the poll lacks is spoiled, and
                // one past the limit loses its later choices.
                ensure!(
                    answers
                        .iter()
                        .all(|a| poll.answers.iter().any(|(id, _)| id == a)),
                    "not an answer of this poll"
                );
                ensure!(
                    answers.len() as u64 <= poll.max_selections,
                    "too many answers for this poll"
                );
                // A second tap before the first vote is back sends nothing
                // twice: this is already this account's choice.
                let mine = |id: &String| {
                    tally
                        .votes
                        .get(id)
                        .is_some_and(|v| me.is_some_and(|me| v.contains(me)))
                };
                let chosen = poll.answers.iter().filter(|(id, _)| mine(id)).count();
                if chosen == answers.len() && answers.iter().all(mine) {
                    return Ok(true);
                }
                // A poll is voted in with the types it was started with. The
                // SDK draws nothing of these on their way, so nothing would
                // say that a queued one failed: `choices` has them instead.
                if poll.stable {
                    let id = remote()?;
                    self.choices.note(id.as_str(), answers);
                    drop(tap);
                    let send = |answers: Vec<String>| {
                        let vote = PollResponseEventContent::new(answers.into(), id.clone());
                        let retry = matrix_sdk::config::RequestConfig::short_retry();
                        let sent = room.send(vote).with_request_config(retry);
                        async { Ok(sent.await.sdk()?.response.event_id) }
                    };
                    self.choices.send(id.as_str(), send).await?;
                    return Ok(true);
                }
                tl.send(Response::new(answers, remote()?).into())
                    .await
                    .sdk()?;
                Ok(true)
            }
            ItemAction::EndPoll => {
                use matrix_sdk::{
                    config::RequestConfig,
                    ruma::events::poll::{
                        end::PollEndEventContent, unstable_end::UnstablePollEndEventContent as End,
                    },
                };
                const TEXT: &str = "The poll has ended";
                let room = self.room(room_id)?;
                let polls = crate::polls_of(&room, &self.held_events(view).await?).await;
                let me = self.client.user_id();
                let (asked, tally) = crate::poll_tally(event, me, &polls).context("not a poll")?;
                ensure!(!tally.ended, "this poll has ended");
                ensure!(
                    event.is_own() || self.room_powers(room_id).await?.can_delete_others,
                    "only whoever started this poll or a moderator can end it"
                );
                // Not queued: a queued end has no row to say that it failed,
                // and the poll would go on without anyone knowing.
                let poll = event.event_id().context("not sent yet")?;
                let retry = RequestConfig::short_retry();
                if asked.stable {
                    let end = PollEndEventContent::with_plain_text(TEXT, poll.to_owned());
                    room.send(end).with_request_config(retry).await.sdk()?;
                } else {
                    let end = End::new(TEXT, poll.to_owned());
                    room.send(end).with_request_config(retry).await.sdk()?;
                }
                Ok(true)
            }
            ItemAction::Read { private } => Ok(view_tl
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
                let content = event.content();
                ensure!(
                    content.as_message().is_some() || crate::is_poll(content),
                    "only messages can be re-sent"
                );
                // The copy keeps the original content (reply relation,
                // mentions, media) and carries mautrix's retry marker, so
                // every device and every restart sees it was re-sent.
                let raw = event.original_json().context("no original event")?;
                let kind: String = raw.get_field("type")?.context("no type")?;
                let mut content: serde_json::Value =
                    raw.get_field("content")?.context("no content")?;
                content[crate::bridged::RETRY] =
                    serde_json::json!({"original_event_id": target.as_str(), "retry_count": 1});
                let b = self.bridged(view).await?;
                self.bridge_retry(&b, target.as_str(), b.event(target.as_str()))?;
                self.room(room_id)?
                    .send_queue()
                    .send_raw(
                        matrix_sdk::ruma::serde::Raw::new(&content)?.cast_unchecked(),
                        kind,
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
                let b = self.bridged(view).await?;
                let reaction = b
                    .reaction_event(target.as_str(), &key)
                    .context("no reaction of ours")?
                    .to_owned();
                self.bridge_retry(&b, &reaction, b.reaction(target.as_str(), &key))?;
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
                let b = self.bridged(view).await?;
                let edit = b
                    .edit_event(target.as_str())
                    .context("no edit of ours")?
                    .to_owned();
                self.bridge_retry(&b, &edit, b.edit(target.as_str()))?;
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
                // A moderator deletes other people's messages only where
                // the room's power levels say so (#245).
                self.ensure_may_change(room_id, event.is_own(), true)
                    .await?;
                tl.redact(&id, reason.as_deref()).await.sdk()?;
                Ok(true)
            }
        }
    }

    /// What the room's bridge said about this account's events.
    pub(crate) async fn bridged(&self, view: ChatView<'_>) -> Result<crate::bridged::Bridged> {
        let bots = crate::bridge_bots(&self.room(view.room)?).await;
        let events = self.held_events(view).await?;
        Ok(crate::bridged::Bridged::new(
            &self.user_id(),
            &bots,
            &events,
        ))
    }

    /// Allows one re-send per failed event, and only for FAIL_RETRIABLE.
    fn bridge_retry(
        &self,
        b: &crate::bridged::Bridged,
        failed_event: &str,
        status: Option<&crate::BridgeStatus>,
    ) -> Result<()> {
        match status.map(|s| s.status.as_str()) {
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

    /// The newest event the server has given this room, which
    /// [`mark_read`](Self::mark_read) reads up to by default.
    pub async fn newest_event(&self, room_id: &str) -> Result<Option<String>> {
        let newest = self.timeline(room_id).await?.latest_event_id().await;
        Ok(newest.map(|id| id.to_string()))
    }

    /// Moves the fully-read marker and the selected receipt to `up_to`, or to
    /// the newest event. An empty timeline can still clear a manual unread
    /// marker.
    pub async fn mark_read(
        &self,
        room_id: &str,
        private: bool,
        up_to: Option<&str>,
    ) -> Result<ReadMark> {
        let tl = self.timeline(room_id).await?;
        let newest = tl.latest_event_id().await;
        let target = match up_to {
            Some(id) => Some(OwnedEventId::try_from(id)?),
            None => newest.clone(),
        };
        let Some(target) = target else {
            let room = self.room(room_id)?;
            if !room.is_marked_unread() {
                return Ok(ReadMark::Nothing);
            }
            return read_mark(room.set_unread_flag(false).await);
        };
        // Where the marker was, to tell its move from the server's echo of it.
        let room = self.room(room_id)?;
        let before = server_marker(&room).await;
        let mark = read_mark(send_read(&tl, target.clone(), newest.as_ref(), private).await)?;
        if mark == ReadMark::Sent {
            let mut marked = self.marked.lock().unwrap();
            match before {
                // The marker moved: until a sync brings it back it is here.
                Ok(before) if before.as_ref() != Some(&target) => {
                    marked.insert(room.room_id().to_owned(), (before, target));
                }
                // It was already there, so nothing is awaited.
                _ => {
                    marked.remove(room.room_id());
                }
            }
        }
        Ok(mark)
    }

    /// Where the account last read up to in the room, on any device: the
    /// server's `m.fully_read` marker (#250). None when the room has none.
    ///
    /// The marker can sit on an event no chat draws (a reaction, an edit), so
    /// its time comes too when this device holds the event. Nothing is
    /// fetched for it: a chat asks as it opens, and must not wait on the
    /// network before it marks itself read.
    ///
    /// The server's echo of a marker this device moved comes with a later
    /// sync. Until it does the marker is where `mark_read` put it, not where
    /// the server last said: that would mark as new what was just read.
    pub async fn fully_read(&self, room_id: &str) -> Result<Option<ReadMarker>> {
        let room = self.room(room_id)?;
        let server = server_marker(&room).await?;
        let id = {
            let mut marked = self.marked.lock().unwrap();
            match marked.get(room.room_id()) {
                Some((before, to)) if *before == server => Some(to.clone()),
                // The server has moved it since, here or on another device.
                Some(_) => {
                    marked.remove(room.room_id());
                    server
                }
                None => server,
            }
        };
        let Some(id) = id else {
            return Ok(None);
        };
        let ts = match self.client().event_cache() {
            Some(caches) => match caches.room(room.room_id()).await {
                Ok((cache, _drop)) => cache
                    .find_event(&id)
                    .await
                    .ok()
                    .flatten()
                    .and_then(|e| e.timestamp())
                    .map(|t| u64::from(t.get())),
                Err(_) => None,
            },
            None => None,
        };
        Ok(Some(ReadMarker {
            event_id: id.to_string(),
            ts,
        }))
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

    /// Joins a room this account was invited to (#242). Only ever called
    /// for the user's own tap: Loom never joins on its own.
    pub async fn accept_invite(&self, room_id: &str) -> Result<()> {
        let room = self.room(room_id)?;
        ensure!(
            room.state() != matrix_sdk::RoomState::Invited || crate::inviter(&room).await.is_some(),
            "the invite does not say who sent it"
        );
        room.join().await.sdk()?;
        crate::room_details::joined(&self.client, [room.room_id().to_owned()]).await;
        self.room_changed(&room);
        Ok(())
    }

    /// Turns an invite down: leaves the room it is to, and only that room,
    /// then forgets it. See [`LoomClient::withdraw`]. A room this account
    /// has joined meanwhile, on another device say, is not left. An invite
    /// that sync says is gone already, taken back or answered elsewhere, is
    /// declined: the screen that shows it can still be open.
    pub async fn decline_invite(&self, room_id: &str) -> Result<()> {
        use matrix_sdk::RoomState;
        let room = self.room(room_id)?;
        if matches!(room.state(), RoomState::Left | RoomState::Banned) {
            self.declined(&room).await;
            self.room_changed(&room);
            return Ok(());
        }
        ensure!(
            room.state() == RoomState::Invited,
            "You have no open invite to this chat"
        );
        self.withdraw(&room).await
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
        self.set_room_rule(&room, on.then_some(M::Mute)).await?;
        // Refresh the cached mode the room list reads.
        room.user_defined_notification_mode().await;
        Ok(())
    }

    /// The account's push rules, one copy for the session: it takes each
    /// change as the server accepts it, so a change that failed halfway is
    /// told as far as it got, before a sync brings the rules back.
    async fn push_settings(&self) -> matrix_sdk::notification_settings::NotificationSettings {
        // Rules that cannot be read now may be the next time.
        if self.push_settings.get().is_none() && self.client.account().push_rules().await.is_err() {
            return self.client.notification_settings().await;
        }
        self.push_settings
            .get_or_init(|| self.client.notification_settings())
            .await
            .clone()
    }

    /// Sets the room's own rule, or with no mode takes it away. The SDK
    /// clears every rule that names the room on the way; where another
    /// client wrote one of its own, under another ID, only the rules whose
    /// ID is the room's are touched here.
    async fn set_room_rule(
        &self,
        room: &matrix_sdk::Room,
        mode: Option<matrix_sdk::notification_settings::RoomNotificationMode>,
    ) -> Result<()> {
        use matrix_sdk::{
            notification_settings::RoomNotificationMode as M,
            ruma::{
                api::client::push::{delete_pushrule, set_pushrule},
                push::{
                    EventMatchConditionData, NewConditionalPushRule, NewPushRule,
                    NewSimplePushRule, PushCondition,
                },
            },
        };
        let settings = self.push_settings().await;
        let id = room.room_id();
        let rules = settings.ruleset().await;
        let names_room = |c: &PushCondition| matches!(c, PushCondition::EventMatch(e) if e.key == "room_id" && e.pattern == *id);
        let others = rules
            .override_
            .iter()
            .chain(&rules.underride)
            .any(|r| r.rule_id != *id && r.conditions.iter().any(names_room));
        if !others {
            match mode {
                Some(mode) => settings.set_room_notification_mode(id, mode).await?,
                None => settings.delete_user_defined_room_rules(id).await?,
            }
            return Ok(());
        }
        let new = mode.map(|mode| match mode {
            M::Mute => NewPushRule::Override(NewConditionalPushRule::new(
                id.to_string(),
                vec![PushCondition::EventMatch(EventMatchConditionData::new(
                    "room_id".into(),
                    id.to_string(),
                ))],
                vec![],
            )),
            M::MentionsAndKeywordsOnly => {
                NewPushRule::Room(NewSimplePushRule::new(id.to_owned(), vec![]))
            }
            M::AllMessages => NewPushRule::Room(NewSimplePushRule::new(
                id.to_owned(),
                vec![matrix_sdk::ruma::push::Action::Notify],
            )),
        });
        let kept = new.as_ref().map(NewPushRule::kind);
        if let Some(rule) = new {
            self.client
                .send(set_pushrule::v3::Request::new(rule))
                .await
                .sdk()?;
        }
        for kind in [RuleKind::Override, RuleKind::Room, RuleKind::Underride] {
            if Some(&kind) != kept.as_ref() && rules.get(kind.clone(), id).is_some() {
                self.client
                    .send(delete_pushrule::v3::Request::new(kind, id.to_string()))
                    .await
                    .sdk()?;
            }
        }
        Ok(())
    }

    /// The account's push rules as the Notifications page shows them
    /// (#253): what alerts by default in chats of two people and in larger
    /// ones, and the words that alert like a mention.
    pub async fn alert_rules(&self) -> AlertRules {
        alert_rules(&self.push_settings().await).await
    }

    /// Sets what alerts by default in chats of two people (`direct`) or in
    /// larger ones. The spec's own rules cover "all" and "mentions"; "off"
    /// is one more override rule of this account, which every client and
    /// the push gateway obey, so a mention stays quiet there too.
    ///
    /// Each change answers with the rules as they now stand: the SDK only
    /// stores them once the server sends them back down the sync.
    pub async fn set_default_alerts(&self, direct: bool, level: AlertLevel) -> Result<AlertRules> {
        use matrix_sdk::notification_settings::{
            IsEncrypted as E, IsOneToOne as O, RoomNotificationMode as M,
        };
        use matrix_sdk::ruma::{
            push::{PushCondition, RoomMemberCountConditionData, RoomMemberCountIs},
            uint,
        };
        let settings = self.push_settings().await;
        let id = off_rule(direct);
        let known = settings
            .ruleset()
            .await
            .get(RuleKind::Override, id)
            .map(|r| r.enabled());
        if level == AlertLevel::Off {
            match known {
                Some(true) => {}
                Some(false) => {
                    settings
                        .set_push_rule_enabled(RuleKind::Override, id, true)
                        .await?
                }
                None => {
                    let people = if direct {
                        RoomMemberCountIs::from(uint!(2))
                    } else {
                        RoomMemberCountIs::gt(uint!(2))
                    };
                    settings
                        .create_custom_conditional_push_rule(
                            id.to_owned(),
                            RuleKind::Override,
                            vec![],
                            vec![PushCondition::RoomMemberCount(
                                RoomMemberCountConditionData::new(people),
                            )],
                        )
                        .await?
                }
            }
            return Ok(alert_rules(&settings).await);
        }
        let mode = if level == AlertLevel::All {
            M::AllMessages
        } else {
            M::MentionsAndKeywordsOnly
        };
        let one = if direct { O::Yes } else { O::No };
        for encrypted in [E::Yes, E::No] {
            settings
                .set_default_room_notification_mode(encrypted, one, mode)
                .await?;
        }
        if known == Some(true) {
            settings
                .set_push_rule_enabled(RuleKind::Override, id, false)
                .await?;
        }
        Ok(alert_rules(&settings).await)
    }

    /// Adds a word that alerts like a mention, as a content push rule
    /// other clients list too.
    pub async fn add_alert_keyword(&self, word: &str) -> Result<AlertRules> {
        let word = word.trim();
        ensure!(!word.is_empty(), "empty keyword");
        // `*` and `?` match anything in a rule's pattern and cannot be
        // escaped: a lone `*` would alert for every message. The word is
        // also the rule's ID, which takes no slash and no leading dot.
        ensure!(
            word.chars().count() <= ALERT_KEYWORD
                && !word.starts_with('.')
                && !word.contains(|c: char| c.is_control() || "*?/\\".contains(c)),
            "not a keyword"
        );
        let settings = self.push_settings().await;
        // The SDK's own error can name the rule, which is the word.
        settings
            .add_keyword(word.to_owned())
            .await
            .map_err(|_| anyhow::anyhow!("keyword not added"))?;
        Ok(alert_rules(&settings).await)
    }

    pub async fn remove_alert_keyword(&self, word: &str) -> Result<AlertRules> {
        let settings = self.push_settings().await;
        settings
            .remove_keyword(word)
            .await
            .map_err(|_| anyhow::anyhow!("keyword not removed"))?;
        Ok(alert_rules(&settings).await)
    }

    /// Whether the room only alerts for mentions and keywords: a room push
    /// rule of this account that does not notify.
    pub async fn mentions_only(&self, room_id: &str) -> Result<bool> {
        use matrix_sdk::notification_settings::RoomNotificationMode as M;
        let room = self.room(room_id)?;
        let settings = self.push_settings().await;
        Ok(settings
            .get_user_defined_room_notification_mode(room.room_id())
            .await
            == Some(M::MentionsAndKeywordsOnly))
    }

    /// Turns mentions-only on for the room, or puts it back on the
    /// account's default. A muted room is left muted when turning it off.
    pub async fn set_mentions_only(&self, room_id: &str, on: bool) -> Result<()> {
        use matrix_sdk::notification_settings::RoomNotificationMode as M;
        let room = self.room(room_id)?;
        if on {
            self.set_room_rule(&room, Some(M::MentionsAndKeywordsOnly))
                .await?;
        } else if self.mentions_only(room_id).await? {
            self.set_room_rule(&room, None).await?;
        }
        room.user_defined_notification_mode().await;
        Ok(())
    }

    /// Marks the room unread (`m.marked_unread`), as other clients do.
    pub async fn mark_unread(&self, room_id: &str) -> Result<()> {
        self.room(room_id)?.set_unread_flag(true).await.sdk()?;
        Ok(())
    }

    /// Sends a photo, video, audio clip or file through the SDK queue (local echo,
    /// upload, encryption, retry). `width`/`height` describe an image or
    /// video; `thumbnail` is its small preview (a video's poster frame).
    /// `waveform` is a recording's loudness over time, each level from 0 to 1.
    /// `reply_to` is the message it answers, by item ID or event ID.
    #[expect(clippy::too_many_arguments)]
    pub async fn send_media(
        &self,
        view: impl Into<ChatView<'_>>,
        bytes: Vec<u8>,
        filename: &str,
        mimetype: &str,
        caption: Option<String>,
        width: Option<u32>,
        height: Option<u32>,
        duration_ms: Option<u64>,
        waveform: Option<Vec<f32>>,
        thumbnail: Option<MediaThumbnail>,
        reply_to: Option<String>,
    ) -> Result<()> {
        use matrix_sdk::attachment::{AttachmentInfo, BaseFileInfo, BaseImageInfo, BaseVideoInfo};
        let view = view.into();
        let room_id = view.room;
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
        } else if mime.type_() == mime::AUDIO {
            audio_metadata(size, duration_ms, waveform)
        } else {
            AttachmentInfo::File(BaseFileInfo { size })
        };
        // Written like any message: formatted only where the network carries
        // it (#402), its mentions notified (#140).
        let (caption, mentions) = match caption.filter(|c| !c.trim().is_empty()) {
            Some(c) => {
                let formatting = self.formatting(room_id).await;
                let call_room = self.may_call_room(room_id, &c).await;
                let (text, mentions) = caption_of(crate::text_message(&c, formatting, call_room))?;
                (Some(text), mentions)
            }
            None => (None, None),
        };
        let root = self.thread_root(view).await?;
        let tl = self.timeline_at(room_id, root.clone()).await?;
        let mut waits = false;
        let (in_reply_to, extra_content) = match reply_to.as_deref() {
            None => match root {
                Some(root) => {
                    let items = self.items_in(room_id, Some(&root)).await?;
                    let thread = crate::threads::new_reply(&items, root);
                    (None, Some(crate::outbox::file_relation(thread)?))
                }
                None => (None, None),
            },
            Some(id) => match EventId::parse(id) {
                Ok(id) => {
                    if let Some(root) = &root {
                        self.ensure_in_thread(room_id, root, &id).await?;
                    }
                    (Some(id), None)
                }
                Err(_) => {
                    let (_, original) = self.item_in(room_id, root.as_ref(), id).await?;
                    match (original.identifier(), original.event_id()) {
                        (_, Some(id)) => (Some(id.to_owned()), None),
                        (TimelineEventItemId::TransactionId(id), None) => {
                            let root = original.content().thread_root();
                            let reply = crate::outbox::file_reply_to_unsent(&id, root)?;
                            waits = true;
                            (None, Some(reply))
                        }
                        (_, None) => anyhow::bail!("no message to reply to"),
                    }
                }
            },
        };
        let tl = match (&extra_content, &in_reply_to) {
            // A thread's timeline would write its own relation over this one.
            (Some(_), _) => self.timeline(room_id).await?,
            (None, Some(original)) => self.replies_to(room_id, original, tl).await?,
            (None, None) => tl,
        };
        let config = AttachmentConfig {
            info: Some(info),
            caption,
            mentions,
            in_reply_to,
            extra_content,
            thumbnail: attachment_thumbnail(&mime, thumbnail),
            ..Default::default()
        };
        let source = AttachmentSource::Data {
            bytes,
            filename: filename.to_owned(),
        };
        let send = async {
            let send = tl.send_attachment(source, mime, config);
            send.use_send_queue().await.sdk()
        };
        if waits {
            self.outbox.park_replies(tl.room(), send).await
        } else {
            send.await
        }
    }

    /// Account data holding the "Delete for me" list, synced to every
    /// device of this account and never sent to the room.
    pub(crate) const HIDDEN: &'static str = "dev.petalnet.loom.hidden_events";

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
        if let Ok(v) = raw.deserialize_as::<serde_json::Value>() {
            Self::merge_hidden(&self.hidden, &v);
        }
    }

    pub(crate) fn merge_hidden(
        hidden: &tokio::sync::watch::Sender<std::collections::HashSet<String>>,
        content: &serde_json::Value,
    ) {
        if let Some(ids) = content["events"].as_array() {
            hidden.send_if_modified(|seen| {
                let before = seen.len();
                seen.extend(ids.iter().filter_map(|i| i.as_str().map(ToOwned::to_owned)));
                seen.len() != before
            });
        }
    }

    /// Hides another person's message on this account only (no redaction).
    pub async fn hide_for_me(&self, view: impl Into<ChatView<'_>>, item_id: &str) -> Result<()> {
        let view = view.into();
        let root = self.thread_root(view).await?;
        let (_, item) = self.item_in(view.room, root.as_ref(), item_id).await?;
        let id = item.event_id().context("item has no remote event ID")?;
        self.hide_event(id.to_string()).await
    }

    /// Adds an event ID to the account's "Delete for me" list.
    pub(crate) async fn hide_event(&self, id: String) -> Result<()> {
        use matrix_sdk::ruma::{events::GlobalAccountDataEventType as T, serde::Raw};
        self.load_hidden().await;
        let mut all: Vec<String> = self.hidden.borrow().iter().cloned().collect();
        all.push(id.clone());
        let content = Raw::from_json(serde_json::value::to_raw_value(
            &serde_json::json!({ "events": all }),
        )?);
        self.client()
            .account()
            .set_account_data_raw(T::from(Self::HIDDEN), content)
            .await
            .sdk()?;
        self.hidden.send_if_modified(|h| h.insert(id));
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
            return self.client().pusher().delete(ids).await.sdk();
        };
        // UnifiedPush gateway discovery: the distributor's own Matrix gateway
        // answers GET with {"unifiedpush":{"gateway":"matrix"}}; otherwise
        // use the public one.
        let ok = async {
            let answer = crate::http().ok()?.get(gateway).send().await.ok()?;
            let answer = read_within(answer, 64 * 1024).await.ok()?;
            let v: serde_json::Value = serde_json::from_slice(&answer).ok()?;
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
        self.client().pusher().set(pusher.into(), false).await.sdk()
    }

    /// Downloads (and decrypts) media from a `MediaInfo.source`. With a size
    /// and an unencrypted source, asks the server for a thumbnail instead: a
    /// square is cropped to fill it, any other box holds the whole image.
    ///
    /// A thumbnail the server refuses, sends empty or does not send in time
    /// gives way to the whole file, so a picture the server cannot resize
    /// still shows (#118). Anyone can set any file as their photo, so the
    /// whole file is taken only within bounds: see [`Self::whole_file`].
    ///
    /// A picture asked for small that does not load is told in the log
    /// ([`Self::tell_picture`]).
    pub async fn media_bytes(
        &self,
        source: &str,
        thumbnail: Option<(u32, u32)>,
    ) -> Result<Vec<u8>> {
        self.media_bytes_within(source, thumbnail, THUMBNAIL_PATIENCE)
            .await
    }

    async fn media_bytes_within(
        &self,
        source: &str,
        thumbnail: Option<(u32, u32)>,
        patience: Duration,
    ) -> Result<Vec<u8>> {
        let loaded = self.load_media(source, thumbnail, patience).await;
        if let Some((w, h)) = thumbnail {
            self.tell_picture(format!("{source} {w}x{h}"), loaded.as_ref().err());
        }
        loaded.map_err(|e| e.error)
    }

    /// Writes one line on why a picture did not load: on a phone it is all
    /// there is to tell why someone is still a letter (#118). The line gives
    /// only the reason, so it can be sent along with a report: never the
    /// error, which can hold the picture's address or the server's words.
    ///
    /// The app asks again for a picture that failed. The same reason for the
    /// same `picture` is told once, until it has loaded.
    fn tell_picture(&self, picture: String, failed: Option<&MediaFailure>) {
        const REMEMBERED: usize = 512;
        let Ok(mut told) = self.unloaded.lock() else {
            return;
        };
        let Some(failed) = failed else {
            told.retain(|(known, _)| *known != picture);
            return;
        };
        let reason = match &failed.thumbnail {
            Some(first) => format!("{} (thumbnail: {first})", failed.why),
            None => failed.why.to_string(),
        };
        if told.len() >= REMEMBERED {
            told.clear();
        }
        if told.insert((picture, reason.clone())) {
            tracing::warn!("picture did not load: {reason}");
        }
    }

    async fn load_media(
        &self,
        source: &str,
        thumbnail: Option<(u32, u32)>,
        patience: Duration,
    ) -> Result<Vec<u8>, MediaFailure> {
        use matrix_sdk::media::{MediaFormat, MediaRequestParameters, MediaThumbnailSettings};
        use matrix_sdk::ruma::api::client::media::get_content_thumbnail::v3::Method;
        use matrix_sdk::ruma::events::room::MediaSource;
        use matrix_sdk_common::timeout::timeout;
        let source: MediaSource = serde_json::from_str(source).context("media source")?;
        let media = self.client().media();
        let file = MediaRequestParameters {
            source: source.clone(),
            format: MediaFormat::File,
        };
        let (MediaSource::Plain(_), Some((w, h))) = (&source, thumbnail) else {
            return media
                .get_media_content(&file, true)
                .await
                .map_err(|e| Why::of(&e).with(e));
        };
        // Square avatars fill their circle at the size asked; photos in a
        // chat keep their shape.
        let method = if w == h { Method::Crop } else { Method::Scale };
        let small = MediaRequestParameters {
            source,
            format: MediaFormat::Thumbnail(MediaThumbnailSettings::with_method(
                method,
                w.into(),
                h.into(),
            )),
        };
        // The SDK gives media requests no timeout, and retries a server
        // error for ever: on a phone whose connection stalled, a thumbnail
        // would otherwise never arrive and never fail, and its picture
        // would stay a letter while holding one of the app's load slots.
        let refused = match timeout(media.get_media_content(&small, true), patience).await {
            Ok(Ok(bytes)) if !bytes.is_empty() => return Ok(bytes),
            Ok(Ok(_)) => Why::Empty,
            Ok(Err(e)) => match Why::of(&e) {
                Why::TooLarge => {
                    return Err(Why::TooLarge.with(anyhow::anyhow!(
                        "media: too large for the server, {NOTHING_IN_PLACE}"
                    )));
                }
                Why::Status(status) if thumbnail_refused(status) => Why::Status(status),
                why => return Err(why.with(e)),
            },
            Err(_) => Why::TimedOut,
        };
        tracing::debug!("no thumbnail ({refused}); loading the whole file");
        // Asked for as something small: it may not wait for ever either.
        let whole = match timeout(self.whole_file(&file), patience * 3).await {
            Ok(whole) => whole,
            Err(_) => Err(Why::TimedOut.with(anyhow::anyhow!("media load timed out"))),
        };
        whole.map_err(|e| MediaFailure {
            thumbnail: Some(refused),
            ..e
        })
    }

    /// The whole of an unencrypted file, in place of a thumbnail the server
    /// would not make, if it is small enough to be one.
    ///
    /// The file is whatever its sender uploaded. It is read from the
    /// network only up to [`WHOLE_FILE_BYTES`], and passed on only if its
    /// header says it is a picture of at most [`WHOLE_FILE_SIDE`] pixels a
    /// side: a few kilobytes can claim a picture that takes gigabytes to
    /// decode. The SDK's own download has no limit, so this one is made
    /// here.
    async fn whole_file(
        &self,
        file: &matrix_sdk::media::MediaRequestParameters,
    ) -> Result<Vec<u8>, MediaFailure> {
        use matrix_sdk::ruma::events::room::MediaSource;
        use matrix_sdk_base::media::store::IgnoreMediaRetentionPolicy;
        let MediaSource::Plain(uri) = &file.source else {
            return Err(anyhow::anyhow!("media: not a plain file").into());
        };
        let client = self.client();
        let kept = client
            .media_store()
            .lock()
            .await
            .sdk()?
            .get_media_content(file)
            .await
            .sdk()?;
        if let Some(bytes) = kept {
            check_whole_file(&bytes)?;
            return Ok(bytes);
        }
        let (server, id) = uri.parts().sdk().context("media source")?;
        let token = client.access_token();
        let http = crate::http()?;
        // The authenticated endpoint; the older open one where the server
        // has no such endpoint.
        let mut bytes = None;
        for path in [
            ["_matrix", "client", "v1", "media", "download"],
            ["_matrix", "media", "v3", "download", ""],
        ] {
            let mut url = client.homeserver();
            url.path_segments_mut()
                .map_err(|()| anyhow::anyhow!("media: homeserver"))?
                .pop_if_empty()
                .extend(path.iter().filter(|part| !part.is_empty()))
                .extend([server.as_str(), id]);
            let mut request = http.get(url);
            if let (Some(token), "client") = (&token, path[1]) {
                request = request.bearer_auth(token);
            }
            let response = request.send().await.map_err(|e| {
                // Without the URL, which names the file.
                Why::of_request(&e).with(anyhow::anyhow!("media: {}", e.without_url()))
            })?;
            let status = response.status();
            let missing = matches!(status.as_u16(), 404 | 405);
            if missing && path[1] == "client" {
                continue;
            }
            if !status.is_success() {
                let error = anyhow::anyhow!("media: the server answered {status}");
                return Err(Why::Status(status).with(error));
            }
            bytes = Some(read_within(response, WHOLE_FILE_BYTES).await.map_err(|e| {
                if e.to_string() == TOO_LARGE {
                    Why::TooLarge.with(anyhow::anyhow!("media: too large, {NOTHING_IN_PLACE}"))
                } else {
                    Why::Network.with(anyhow::anyhow!("media: {e}"))
                }
            })?);
            break;
        }
        let bytes = bytes.ok_or_else(|| {
            Why::Status(reqwest::StatusCode::NOT_FOUND).with(anyhow::anyhow!("media: not found"))
        })?;
        check_whole_file(&bytes)?;
        // Kept as the SDK keeps a download, for the next ask and the viewer.
        if let Ok(store) = client.media_store().lock().await {
            let _ = store
                .add_media_content(file, bytes.clone(), IgnoreMediaRetentionPolicy::No)
                .await;
        }
        Ok(bytes)
    }

    /// Fetches and decrypts a pushed event for a notification. With no sync
    /// loop running (app closed), first syncs once so room keys arrive.
    pub async fn notification(&self, room_id: &str, event_id: &str) -> Result<PushResult> {
        self.catch_up().await?;
        let event = EventId::parse(event_id)?;
        let room = self.room(RoomId::parse(room_id)?.as_str())?;
        // An invite nobody has answered waits in the inbox (#242). Its name,
        // its people and their photos are the inviter's to choose, so it
        // never posts a notification that could pass for somebody else's.
        // Nor does one this account has only asked to join.
        if crate::unanswered(&room) {
            return Ok(PushResult::Filtered);
        }
        // A queued push may arrive after the user muted this room.
        if room.user_defined_notification_mode().await
            == Some(matrix_sdk::notification_settings::RoomNotificationMode::Mute)
        {
            return Ok(PushResult::Filtered);
        }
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
        // The server may push what an ignored person sent, or have queued
        // it before they were ignored (#252).
        self.show_ignored().await;
        if self.ignored.borrow().contains(parsed.sender().as_str()) {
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
        self.subscribe_notifications_until(move |room, event, notice| {
            on(room, event, notice);
            true
        })
        .await
    }

    /// The foreground app and background worker share one SDK handler,
    /// but their Dart listeners have independent lifetimes and delivery rules.
    pub async fn subscribe_notifications_until(
        &self,
        on: impl Fn(String, String, PushResult) -> bool
        + matrix_sdk_common::SendOutsideWasm
        + matrix_sdk_common::SyncOutsideWasm
        + 'static,
    ) {
        let mut notices = self.notices.subscribe();
        self.notice_handler
            .get_or_init(|| self.install_notice_handler())
            .await;
        self.spawn(async move {
            use tokio::sync::broadcast::error::RecvError;
            loop {
                match notices.recv().await {
                    Ok((room, event, notice)) => {
                        if !on(room, event, notice) {
                            break;
                        }
                    }
                    Err(RecvError::Lagged(n)) => tracing::warn!(n, "slow notice listener"),
                    Err(RecvError::Closed) => break,
                }
            }
        });
    }

    async fn install_notice_handler(&self) {
        let since = u64::from(matrix_sdk::ruma::MilliSecondsSinceUnixEpoch::now().0);
        let on = self.notices.clone();
        self.show_ignored().await;
        let ignored = self.ignored.clone();
        self.client()
            .register_notification_handler(move |n, room, client| {
                let on = on.clone();
                let ignored = ignored.clone();
                async move {
                    use matrix_sdk::deserialized_responses::RawAnySyncOrStrippedTimelineEvent as E;
                    // Invites arrive stripped; only timeline messages notify here.
                    let E::Sync(raw) = n.event else { return };
                    let Ok(parsed) = raw.deserialize() else {
                        return;
                    };
                    // The first sync after opening brings back what arrived
                    // while the app was closed; that is not new.
                    if on.receiver_count() == 0
                        || Some(parsed.sender()) == client.user_id()
                        || ignored.borrow().contains(parsed.sender().as_str())
                        || u64::from(parsed.origin_server_ts().0) < since
                    {
                        return;
                    }
                    if let r @ PushResult::Message { .. } = push_result(&room, &parsed).await {
                        let _ =
                            on.send((room.room_id().to_string(), parsed.event_id().to_string(), r));
                    }
                }
            })
            .await;
    }
}

/// A notification's text, sender and media for a fetched or synced event.
pub(crate) async fn push_result(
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
                    i.caption().unwrap_or("Photo").to_owned()
                }
                MessageType::Video(v) => v.caption().unwrap_or("Video").to_owned(),
                MessageType::Audio(a) => a.caption().unwrap_or("Voice message").to_owned(),
                MessageType::Location(_) => "Location".to_owned(),
                // Its own body is a fallback that says this app can't verify.
                MessageType::VerificationRequest(_) => "Verification request".to_owned(),
                // As the inbox previews it: without markup or Markdown links.
                other
                    if let Some(text) = crate::html_body(other).map(|h| crate::html_text(&h))
                        && !text.is_empty() =>
                {
                    text
                }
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
        // A new poll notifies with its question; votes and edits do not.
        T::MessageLike(M::UnstablePollStart(p)) => match p.as_original().map(|p| &p.content) {
            Some(
                matrix_sdk::ruma::events::poll::unstable_start::UnstablePollStartEventContent::New(
                    p,
                ),
            ) => Some(crate::poll_preview(&p.poll_start.question.text)),
            _ => return PushResult::Filtered,
        },
        T::MessageLike(M::PollStart(p)) => {
            use matrix_sdk::ruma::events::room::message::Relation;
            match p.as_original().map(|p| &p.content) {
                Some(p) if !matches!(p.relates_to, Some(Relation::Replacement(_))) => Some(
                    crate::poll_preview(p.poll.question.text.find_plain().unwrap_or_default()),
                ),
                _ => return PushResult::Filtered,
            }
        }
        T::MessageLike(M::Reaction(r)) => r
            .as_original()
            .map(|r| format!("Reacted {}", r.content.relates_to.key)),
        _ => return PushResult::Filtered,
    };
    let (sender, sender_avatar) = match room.get_member_no_sync(parsed.sender()).await {
        Ok(Some(m)) => (
            m.display_name()
                .and_then(crate::pins::clean_name)
                .unwrap_or_else(|| crate::pins::shown_localpart(m.user_id().as_str())),
            m.avatar_url().and_then(crate::avatar_source),
        ),
        _ => (crate::pins::shown_id(parsed.sender().as_str()), None),
    };
    let accounts = crate::bridge_accounts(&room.client()).await;
    let identity = crate::identity(room, &accounts, &crate::Roster::default()).await;
    PushResult::Message {
        room: identity.name,
        sender,
        sender_id: parsed.sender().to_string(),
        sender_avatar,
        room_avatar: identity.avatar.as_deref().and_then(crate::avatar_source),
        body,
        image,
        is_direct: identity.is_direct,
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
        let req = identity
            .request_verification_with_methods(vec![VerificationMethod::SasV1])
            .await
            .sdk()?;
        self.follow_verification(&req);
        Ok(req.flow_id().to_owned())
    }

    /// A request from another of this account's devices, or from someone
    /// else in the chat with them, still waiting for an answer here.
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
        let req = dev
            .request_verification_with_methods(vec![VerificationMethod::SasV1])
            .await
            .sdk()?;
        self.follow_verification(&req);
        Ok(req.flow_id().to_owned())
    }

    /// Whether someone else's identity is verified, and whether this device
    /// can verify it: they have cross-signing keys, and this device holds
    /// the key that signs other people (#257).
    pub async fn user_trust(&self, user_id: &str) -> Result<UserTrust> {
        let user = <&matrix_sdk::ruma::UserId>::try_from(user_id)?;
        let enc = self.client.encryption();
        let identity = match enc.get_user_identity(user).await {
            Ok(Some(i)) => Some(i),
            // Not tracked yet (no encrypted chat synced with them).
            _ => enc.request_user_identity(user).await.ok().flatten(),
        };
        let signs = crate::signs_people(&self.client).await;
        Ok(UserTrust {
            verified: identity.as_ref().is_some_and(|i| i.is_verified()),
            can_verify: identity.is_some() && signs && self.client.user_id() != Some(user),
        })
    }

    /// Who else is in a room and what the SDK holds about each, for the
    /// chat's lock (#414). A person the SDK has not tracked reads as
    /// unverified. In a chat with one other person their identity is
    /// asked for when it is missing, since that is whom the lock is about.
    ///
    /// The people are everyone the SDK sends this room's keys to, not only
    /// who has joined: unless history is for joined members only it shares
    /// each key with invited people too, so an invited person counts from
    /// the moment they are invited. Being verified is about the identity;
    /// the SDK also sends keys to every device a person's homeserver lists,
    /// so a device their identity has not signed is reported beside it.
    ///
    /// The list is called everyone only once the server has been asked for
    /// it since a sync last touched the room's members, and while this run's
    /// sync is current ([`Roster::complete`]). This asks when it has to and
    /// does not wait: until the list is in, the answer is the unfinished
    /// one, with any changed identity in it, and `subscribe_trust` reports
    /// the list's arrival. What the store holds from an earlier run is not
    /// proof of anything now, so `current` says when that is all there is.
    ///
    /// A store that cannot be read is an error: with nobody listed, a
    /// changed identity would be missing without a word.
    ///
    /// Past [`TRUST_ROSTER`] people the joined, or the invited, are not
    /// listed and the list says it is not everyone. Anyone can be invited
    /// by anyone allowed to invite, so the two are counted apart, and in an
    /// encrypted room the ones not listed are still gone through for a
    /// verified identity that changed: no crowd hides that warning. A room
    /// that is not encrypted has no keys to send and warns as it is.
    pub async fn room_trust(&self, room_id: &str) -> Result<RoomTrust> {
        use matrix_sdk::RoomMemberships;
        let room = self.room(room_id)?;
        let me = self.client.user_id();
        let enc = self.client.encryption();
        let signs = crate::signs_people(&self.client).await;
        let encrypted = room.encryption_state().is_encrypted();
        let store = self.client.state_store();
        let current = self.is_current();
        // Read before the people are, so a list that arrives meanwhile does
        // not vouch for the ones read before it.
        let checked = self.members.checked(&room);
        let unreadable = self.members.unreadable(&room);
        // Who the store has, which is who the SDK sends keys to.
        let ids = async |memberships| store.get_user_ids(room.room_id(), memberships).await.sdk();
        let joined = ids(RoomMemberships::JOIN).await?;
        let invited = ids(RoomMemberships::INVITE).await?;
        let listed = |ids: &[matrix_sdk::ruma::OwnedUserId]| ids.len() as u64 <= TRUST_ROSTER;
        // Ask the server who is here when that is not known. Nobody is asked
        // about in a room that is not encrypted: no keys are sent there and
        // the lock warns as it is. Failing leaves the list unfinished.
        let few = listed(&joined) && listed(&invited);
        if current
            && !checked
            && unreadable.is_empty()
            && encrypted
            && room.state() == matrix_sdk::RoomState::Joined
            && (few || !room.are_members_synced())
        {
            let (room, members) = (room.clone(), self.members.clone());
            self.spawn(async move { members.settle(&room, TRUST_ROSTER as usize).await });
        }
        let bridge = crate::bridge_people(&room, &joined).await?;
        let complete = Roster {
            current,
            own: joined.iter().any(|user| Some(&**user) == me),
            // A sync may also have come since.
            checked: checked && self.members.checked(&room),
            joined: joined.len() as u64,
            invited: invited.len() as u64,
            counted_joined: room.joined_members_count(),
            counted_invited: room.invited_members_count(),
        }
        .complete();
        let alone = complete && joined.len() + invited.len() == 2;
        let unsigned =
            async |user: &matrix_sdk::ruma::UserId| match enc.get_user_devices(user).await {
                Ok(devices) => devices
                    .devices()
                    .any(|d| !d.is_deleted() && !d.is_cross_signed_by_owner()),
                // Not readable is not known to be clean.
                Err(_) => true,
            };
        // The store does not have these, and the lock has to say they are
        // here, and that their identity changed if it did.
        let odd: Vec<_> = unreadable
            .iter()
            .filter_map(|id| matrix_sdk::ruma::UserId::parse(id).ok())
            .filter(|user| !joined.contains(user) && !invited.contains(user))
            .collect();
        // Shown as whose identity was verified, so never as another ID.
        let named = |m: &matrix_sdk::room::RoomMember| {
            crate::pins::name_beside_id(m.display_name()?, m.user_id())
        };
        let mut people = Vec::new();
        for (group, memberships) in [
            (&joined, RoomMemberships::JOIN),
            (&invited, RoomMemberships::INVITE),
            (&odd, RoomMemberships::empty()),
        ] {
            // Too many to list, and no keys are sent here to warn about.
            if !listed(group) && !encrypted {
                continue;
            }
            // The names of a group that is listed, in one read.
            let names: std::collections::HashMap<_, _> =
                if listed(group) && !group.is_empty() && !memberships.is_empty() {
                    room.members_no_sync(memberships)
                        .await
                        .unwrap_or_default()
                        .into_iter()
                        .filter_map(|m| Some((m.user_id().to_owned(), named(&m)?)))
                        .collect()
                } else {
                    Default::default()
                };
            for user in group.iter().filter(|user| Some(&***user) != me) {
                let identity = match enc.get_user_identity(user).await.sdk()? {
                    // A bridge's bot has none to ask for.
                    None if alone && !bridge.has(user) => {
                        enc.request_user_identity(user).await.ok().flatten()
                    }
                    known => known,
                };
                let changed = identity
                    .as_ref()
                    .is_some_and(|i| i.has_verification_violation());
                // Too many to list: only the ones the lock has to warn of.
                if !listed(group) && !changed {
                    continue;
                }
                let verified = identity.as_ref().is_some_and(|i| i.is_verified());
                people.push(PersonTrust {
                    user_id: user.to_string(),
                    name: match names.get(user) {
                        Some(name) => Some(name.clone()),
                        None if listed(group) => None,
                        None => room
                            .get_member_no_sync(user)
                            .await
                            .ok()
                            .flatten()
                            .and_then(|m| named(&m)),
                    },
                    verified,
                    // Only asked of a verified person: for anyone else the
                    // lock already claims nothing about who holds their
                    // keys.
                    unsigned_devices: verified && unsigned(user).await,
                    changed,
                    on_bridge: bridge.has(user),
                    can_verify: identity.is_some() && signs,
                    identity_key: identity
                        .as_ref()
                        .and_then(|i| i.master_key().get_first_key())
                        .map(|k| k.to_base64()),
                });
            }
        }
        people.sort_by(|a, b| a.user_id.cmp(&b.user_id));
        let own_changed = match me {
            Some(me) => enc
                .get_user_identity(me)
                .await
                .sdk()?
                .is_some_and(|i| i.has_verification_violation()),
            None => false,
        };
        // It can have stopped being so while the rest was read.
        let current = current && self.is_current();
        Ok(RoomTrust {
            people,
            complete: complete && current,
            unreadable,
            current,
            own_changed,
            own_unsigned_devices: match me {
                Some(me) => unsigned(me).await,
                None => true,
            },
            device_id: self.client.device_id().map(ToString::to_string),
            device_key: enc.ed25519_key().await,
        })
    }

    /// Calls `on_change` each time what `room_trust` says may have changed,
    /// until it returns false: the SDK stored a new or changed identity or
    /// device for anyone, a sync brought a membership event, since
    /// someone can leave as someone else joins or is invited with no count
    /// changing, or what a room's list of people is held against changed:
    /// whether its members are synced (a sync skipped part of a timeline, or
    /// the server's whole list came in) and are the server's, how many the
    /// server counts, whether it is encrypted, or whether this run's sync is
    /// current. A changed key has to show at once (#414).
    /// So it is called too when the SDK has read this device's keys again
    /// because another tab had the store: what it stored since then it told
    /// nobody who was listening before.
    /// It is also called once as soon as it is listening, so a caller that
    /// read `room_trust` first reads it again and misses nothing in between.
    pub async fn subscribe_trust(
        &self,
        on_change: impl Fn() -> bool
        + matrix_sdk_common::SendOutsideWasm
        + matrix_sdk_common::SyncOutsideWasm
        + 'static,
    ) -> Result<()> {
        use futures_util::StreamExt;
        use matrix_sdk::ruma::events::room::member::SyncRoomMemberEvent;
        let count = self.shared_store.as_ref().map(|s| s.count.subscribe());
        let keys = key_changes(&self.client, count.clone()).await.sdk()?;
        // Anew each time those end. Whatever was stored in between is asked
        // for once.
        let again = futures_util::stream::unfold(
            (self.client.clone(), count),
            |(client, mut count)| async move {
                if let Some(count) = &mut count {
                    count.borrow_and_update();
                }
                let keys = key_changes(&client, count.clone()).await.ok()?;
                let keys = futures_util::stream::iter([()]).chain(keys);
                Some((keys, (client, count)))
            },
        );
        let keys = keys.chain(again.flatten());
        let moved = std::sync::Arc::new(tokio::sync::Notify::new());
        let handler = self.client.add_event_handler({
            let moved = moved.clone();
            move |_: SyncRoomMemberEvent| {
                // One stored permit: a sync full of joins asks once.
                moved.notify_one();
                async {}
            }
        });
        let members = futures_util::stream::unfold(moved, |moved| async {
            moved.notified().await;
            Some(((), moved))
        });
        let checks = futures_util::stream::unfold(self.members.subscribe(), |mut rx| async {
            rx.changed().await.ok()?;
            Some(((), rx))
        });
        let currency = self.currency();
        // Every change to a room's info is announced; only a change in what
        // `room_trust` reads from it is passed on.
        let read = |room: &matrix_sdk::Room| {
            (
                room.are_members_synced(),
                room.joined_members_count(),
                room.invited_members_count(),
                room.encryption_state().is_encrypted(),
            )
        };
        let mut known: std::collections::HashMap<_, _> = self
            .client
            .rooms()
            .into_iter()
            .map(|room| (room.room_id().to_owned(), read(&room)))
            .collect();
        let rosters = futures_util::stream::unfold(
            (
                self.client.room_info_notable_update_receiver(),
                self.client.clone(),
            ),
            move |(mut updates, client)| async move {
                use tokio::sync::broadcast::error::RecvError;
                match updates.recv().await {
                    Ok(update) => {
                        let now = client.get_room(&update.room_id).map(|room| read(&room));
                        Some((Some((update.room_id, now)), (updates, client)))
                    }
                    // Some were missed: one of them may have mattered.
                    Err(RecvError::Lagged(_)) => Some((None, (updates, client))),
                    Err(RecvError::Closed) => None,
                }
            },
        )
        .filter_map(move |update| {
            let changed = match update {
                Some((room, Some(now))) => known.insert(room, now) != Some(now),
                _ => true,
            };
            async move { changed.then_some(()) }
        });
        let client = self.client.clone();
        self.spawn(async move {
            let changes = futures_util::stream::select(
                keys,
                futures_util::stream::select(
                    futures_util::stream::select(members, rosters),
                    futures_util::stream::select(checks, currency),
                ),
            );
            futures_util::pin_mut!(changes);
            if on_change() {
                while changes.next().await.is_some() {
                    if !on_change() {
                        break;
                    }
                }
            }
            client.remove_event_handler(handler);
        });
        Ok(())
    }

    /// Asks someone else to compare emoji, in the direct chat with them.
    /// Returns the flow ID.
    pub async fn request_user_verification(&self, user_id: &str) -> Result<String> {
        let user = <&matrix_sdk::ruma::UserId>::try_from(user_id)?;
        ensure!(self.client.user_id() != Some(user), "that is this account");
        let enc = self.client.encryption();
        let identity = match enc.get_user_identity(user).await? {
            Some(i) => i,
            None => enc
                .request_user_identity(user)
                .await
                .sdk()?
                .context("no cross-signing identity")?,
        };
        let req = identity
            .request_verification_with_methods(vec![VerificationMethod::SasV1])
            .await
            .sdk()?;
        let flow = req.flow_id().to_owned();
        self.verification_peers
            .lock()
            .unwrap()
            .insert(flow.clone(), user.to_owned());
        self.follow_verification(&req);
        Ok(flow)
    }

    /// The other person in a verification and their name; None when the
    /// flow is between this account's own devices. Anyone can take any
    /// display name, and the same localpart on another server, so the name
    /// is only ever shown beside the whole user ID, and is that ID for
    /// someone who has set none.
    pub async fn verification_peer(&self, flow_id: &str) -> Option<(String, String)> {
        let user = self
            .verification_peers
            .lock()
            .unwrap()
            .get(flow_id)
            .cloned()?;
        let member = match self.client.get_dm_room(&user) {
            Some(room) => room.get_member_no_sync(&user).await.ok().flatten(),
            None => None,
        };
        let name = member
            .as_ref()
            .and_then(|m| m.display_name())
            .and_then(|n| crate::pins::name_beside_id(n, &user))
            .unwrap_or_else(|| crate::pins::shown_id(user.as_str()));
        Some((user.to_string(), name))
    }

    /// Follows a flow to its end and keeps how it ended. Every flow this
    /// device learns of passes through here.
    fn follow_verification(&self, req: &VerificationRequest) {
        let flow = req.flow_id().to_owned();
        {
            let mut ends = self.verification_ends.lock().unwrap();
            if ends.contains_key(&flow) {
                return;
            }
            ends.insert(flow.clone(), None);
        }
        let peer = self.verification_peer_id(&flow);
        let (req, ends) = (req.clone(), self.verification_ends.clone());
        self.spawn(async move {
            if let Some(compared) = flow_end(&req, peer.as_deref()).await {
                note_end(&ends, &flow, compared);
            }
        });
    }

    fn verification_peer_id(&self, flow_id: &str) -> Option<matrix_sdk::ruma::OwnedUserId> {
        self.verification_peers
            .lock()
            .unwrap()
            .get(flow_id)
            .cloned()
    }

    /// The emoji compare of a flow, while the SDK still has it.
    async fn flow_sas(&self, flow_id: &str) -> Option<SasVerification> {
        let peer = self.verification_peer_id(flow_id);
        let user = peer.as_deref().or(self.client.user_id())?;
        let enc = self.client.encryption();
        enc.get_verification(user, flow_id).await?.sas()
    }

    /// Keeps the end `state` and `sas` show, if they show one.
    fn observe(
        &self,
        flow_id: &str,
        state: Option<&VerificationRequestState>,
        sas: Option<&SasVerification>,
    ) {
        let peer = self.verification_peer_id(flow_id);
        let end = match (state, sas) {
            (Some(VerificationRequestState::Cancelled(_)), _) => Some(false),
            (_, Some(sas)) => compared(sas, peer.as_deref()),
            _ => None,
        };
        if let Some(end) = end {
            note_end(&self.verification_ends, flow_id, end);
        }
    }

    /// Whether the trust a flow is for is there now: the other person's
    /// identity is verified, or this device is signed by its account. Asks
    /// the server once when the store does not say so yet, since the
    /// signature a compare makes comes back from there.
    async fn flow_trusted(&self, flow_id: &str) -> bool {
        let enc = self.client.encryption();
        let peer = self.verification_peer_id(flow_id);
        for ask in [false, true] {
            let user = peer.as_deref().or(self.client.user_id());
            if ask && let Some(user) = user {
                let _ = enc.request_user_identity(user).await;
            }
            let trusted = match &peer {
                Some(user) => enc
                    .get_user_identity(user)
                    .await
                    .ok()
                    .flatten()
                    .is_some_and(|i| i.is_verified()),
                None => enc
                    .get_own_device()
                    .await
                    .ok()
                    .flatten()
                    .is_some_and(|d| d.is_cross_signed_by_owner()),
            };
            if trusted {
                return true;
            }
        }
        false
    }

    /// How a flow that has ended reads; None while it runs. "done" takes
    /// both a compare this device saw succeed and the trust it was for:
    /// trust alone may be older than the flow, and a compare alone may have
    /// verified a device and not the person.
    async fn flow_outcome(&self, flow_id: &str) -> Option<&'static str> {
        let end = *self.verification_ends.lock().unwrap().get(flow_id)?;
        Some(match end? {
            FlowEnd::Failed => "cancelled",
            FlowEnd::Compared(_) if self.flow_trusted(flow_id).await => "done",
            FlowEnd::Compared(at) if at.elapsed() < TRUST_WAIT => "confirming",
            FlowEnd::Compared(_) => {
                let mut ends = self.verification_ends.lock().unwrap();
                ends.insert(flow_id.to_owned(), Some(FlowEnd::Failed));
                "cancelled"
            }
        })
    }

    async fn verification_request(&self, flow_id: &str) -> Result<VerificationRequest> {
        let peer = self.verification_peer_id(flow_id);
        let user = match &peer {
            Some(user) => user,
            None => self.client.user_id().context("not logged in")?,
        };
        let req = self
            .client
            .encryption()
            .get_verification_request(user, flow_id)
            .await
            .context("unknown verification flow")?;
        self.follow_verification(&req);
        Ok(req)
    }

    /// Where a flow is: "requested", "incoming", "ready", "sas" (with the
    /// numbers and emoji to compare), "confirming" (compared; the trust is
    /// not in yet), "done" or "cancelled".
    pub async fn sas_state(
        &self,
        flow_id: &str,
    ) -> Result<(&'static str, Option<(u16, u16, u16)>, Vec<(String, String)>)> {
        use VerificationRequestState::*;
        // The SDK forgets a request on the sync after it ends, and the
        // other side's "done" ends a request whatever became of the
        // compare. So the request never says a flow succeeded: the compare
        // this device followed does, and a flow that ended unseen is one
        // that verified nobody.
        let req = self.verification_request(flow_id).await.ok();
        let state = req.as_ref().map(|r| r.state());
        let sas = match &state {
            Some(Transitioned { verification }) => verification.clone().sas(),
            _ => self.flow_sas(flow_id).await,
        };
        self.observe(flow_id, state.as_ref(), sas.as_ref());
        if let Some(outcome) = self.flow_outcome(flow_id).await {
            return Ok((outcome, None, vec![]));
        }
        Ok(match state {
            Some(Created { .. }) => ("requested", None, vec![]),
            Some(Requested { .. }) => ("incoming", None, vec![]),
            Some(Ready { .. }) => ("ready", None, vec![]),
            Some(Transitioned { .. }) => {
                let sas = sas.context("not a SAS flow")?;
                let emoji = sas
                    .emoji()
                    .map(|e| {
                        e.iter()
                            .map(|e| (e.symbol.to_owned(), e.description.to_owned()))
                            .collect()
                    })
                    .unwrap_or_default();
                ("sas", sas.decimals(), emoji)
            }
            // They say done and this side's compare has not ended: it
            // either ends in a moment or the flow is forgotten unfinished.
            Some(Done) if sas.is_some() => ("confirming", None, vec![]),
            _ => ("cancelled", None, vec![]),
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
                    self.notify_contacts_changed();
                } else {
                    sas.accept().await.sdk()?;
                }
            }
        }
        let sas = self.flow_sas(flow_id).await;
        self.observe(flow_id, Some(&req.state()), sas.as_ref());
        Ok(())
    }
}

/// How a flow this device followed ended.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum FlowEnd {
    /// Cancelled, timed out, or it verified nobody.
    Failed,
    /// The emoji compare succeeded, at this time. Not yet "done": the trust
    /// it was for has to be there too.
    Compared(web_time::Instant),
}

/// Each new or changed identity or device of anyone the SDK stores from here
/// on, until `count` changes: the SDK may have read this device's keys again
/// (see [`crate::SharedStore`]). These streams do not end then. They hold the
/// keys from before themselves, and so keep the SDK's own stream of room keys
/// from ending, by which it knows to listen anew. So they are let go.
async fn key_changes(
    client: &matrix_sdk::Client,
    count: Option<tokio::sync::watch::Receiver<Option<u64>>>,
) -> matrix_sdk::Result<impl futures_util::Stream<Item = ()> + use<>> {
    use futures_util::StreamExt;
    let enc = client.encryption();
    let identities = enc.user_identities_stream().await?;
    let devices = enc.devices_stream().await?;
    let changes = futures_util::stream::select(identities.map(|_| ()), devices.map(|_| ()));
    Ok(changes.take_until(async move {
        if let Some(mut count) = count
            && count.changed().await.is_ok()
        {
            return;
        }
        std::future::pending().await
    }))
}

/// How long after a compare its trust may take to show (a signature
/// upload and a key query) before the flow counts as failed.
const TRUST_WAIT: std::time::Duration = std::time::Duration::from_secs(30);

/// Keeps how a flow ended; the first end stands.
fn note_end(
    ends: &std::sync::Mutex<std::collections::HashMap<String, Option<FlowEnd>>>,
    flow_id: &str,
    compared: bool,
) {
    let end = if compared {
        FlowEnd::Compared(web_time::Instant::now())
    } else {
        FlowEnd::Failed
    };
    let mut ends = ends.lock().unwrap();
    ends.entry(flow_id.to_owned())
        .or_default()
        .get_or_insert(end);
}

/// Whether an emoji compare has ended, and if it verified who the flow is
/// for: with `peer`, that person's identity, not just the device they held.
fn compared(sas: &SasVerification, peer: Option<&matrix_sdk::ruma::UserId>) -> Option<bool> {
    match sas.state() {
        SasState::Done {
            verified_identities,
            ..
        } => Some(peer.is_none_or(|p| verified_identities.iter().any(|i| i.user_id() == p))),
        SasState::Cancelled(_) => Some(false),
        _ => None,
    }
}

/// Waits for a flow to end: true when its compare succeeded. None when the
/// SDK drops the flow without ending it.
async fn flow_end(
    req: &VerificationRequest,
    peer: Option<&matrix_sdk::ruma::UserId>,
) -> Option<bool> {
    use VerificationRequestState::*;
    use futures_util::StreamExt;
    let changes = req.changes();
    futures_util::pin_mut!(changes);
    let mut state = req.state();
    let sas = loop {
        match &state {
            Transitioned { verification } => {
                if let Some(sas) = verification.clone().sas() {
                    break sas;
                }
            }
            // Ended with no compare: whatever the request says, nothing
            // was verified.
            Done | Cancelled(_) => return Some(false),
            _ => {}
        }
        state = changes.next().await?;
    };
    // From here only the compare says how it went. The request turns Done
    // on the other side's word alone.
    let steps = sas.changes();
    futures_util::pin_mut!(steps);
    loop {
        if let Some(end) = compared(&sas, peer) {
            return Some(end);
        }
        if req.is_cancelled() {
            return Some(false);
        }
        tokio::select! {
            step = steps.next() => {
                step?;
            }
            next = changes.next() => {
                next?;
            }
        }
    }
}

/// Trust in someone else's identity, from `user_trust`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct UserTrust {
    pub verified: bool,
    pub can_verify: bool,
}

/// Past this many people who have joined, or who are invited, a room's lock
/// does not list them: it says the group is not all verified, which is the
/// weaker answer. It still warns of a verified identity that changed.
const TRUST_ROSTER: u64 = 200;

/// What `room_trust` holds about a room's list of people, for whether that
/// list is everyone.
#[derive(Clone, Copy, Debug)]
struct Roster {
    /// This run's sync is current: `is_current`.
    current: bool,
    /// This account is among the joined.
    own: bool,
    /// The stored members were compared with the server's list and nothing
    /// has touched them since: `Members::checked`.
    checked: bool,
    /// How many the store holds.
    joined: u64,
    invited: u64,
    /// How many the server's sync summary counted; zero when it sent none.
    counted_joined: u64,
    counted_invited: u64,
}

impl Roster {
    /// The list is everyone. Sizes alone do not say so: a sync that skips
    /// part of the timeline can skip one person leaving and another
    /// joining, so the members also have to be the server's. A homeserver
    /// counts a room's members only for a sync with lazy loading, which Loom
    /// does not ask for; with this account joined a count of zero is no
    /// count, and the server's list is then everyone. A count of invited
    /// people the server left out never hides one the room's state names.
    fn complete(self) -> bool {
        self.current
            && self.own
            && self.checked
            && self.joined <= TRUST_ROSTER
            && self.invited <= TRUST_ROSTER
            && (self.counted_joined == 0 || self.joined == self.counted_joined)
            && self.invited >= self.counted_invited
    }
}

/// One other person in a room, from `room_trust`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PersonTrust {
    pub user_id: String,
    pub name: Option<String>,
    /// The SDK's `is_verified` for their identity.
    pub verified: bool,
    /// They were verified and their identity has changed since.
    pub changed: bool,
    /// They are the bridge of this account's that runs the room: its bot, a
    /// ghost of its own, or anyone on the account's own on-device bridge's
    /// server. Not a Matrix account of its own, and not another bridge.
    pub on_bridge: bool,
    pub can_verify: bool,
    /// They are verified, and one of their devices is not signed by that
    /// identity. The SDK sends it the room's keys all the same, so being
    /// verified does not cover it.
    pub unsigned_devices: bool,
    /// Their master cross-signing key, when the SDK has their identity.
    pub identity_key: Option<String>,
}

/// From `room_trust`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RoomTrust {
    /// Everyone else the SDK knows has joined or been invited, by user ID:
    /// the people this room's keys are sent to.
    pub people: Vec<PersonTrust>,
    /// `people` is all of them. False while members are still loading, and
    /// for a room too large to go through.
    pub complete: bool,
    /// People the server has in the room whose member events cannot be read,
    /// by the ID the event gives. `complete` is false with any.
    pub unreadable: Vec<String>,
    /// This run's sync is current. When it is not, the rest is what the
    /// store last knew, and only its warnings count.
    pub current: bool,
    /// This account's own identity was verified on this device and has been
    /// replaced since, which by itself makes everyone it had verified read
    /// as changed.
    pub own_changed: bool,
    /// One of this account's own devices is not signed by its identity, or
    /// that could not be read. It gets the room's keys too.
    pub own_unsigned_devices: bool,
    pub device_id: Option<String>,
    /// This device's Ed25519 fingerprint.
    pub device_key: Option<String>,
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

/// A small preview sent with a photo or video (`info.thumbnail_url`, or
/// `info.thumbnail_file` in an encrypted room), so other clients show a
/// poster without downloading the whole file.
#[derive(Clone, Debug)]
pub struct MediaThumbnail {
    pub bytes: Vec<u8>,
    pub mimetype: String,
    pub width: u32,
    pub height: u32,
}

/// Only photos and videos carry a preview, and only a usable one is sent:
/// a bad preview must never stop the attachment itself.
fn attachment_thumbnail(
    mime: &mime::Mime,
    thumbnail: Option<MediaThumbnail>,
) -> Option<matrix_sdk::attachment::Thumbnail> {
    let t = thumbnail?;
    if !matches!(mime.type_(), mime::IMAGE | mime::VIDEO)
        || t.bytes.is_empty()
        || t.width == 0
        || t.height == 0
    {
        return None;
    }
    let content_type = t
        .mimetype
        .parse::<mime::Mime>()
        .ok()
        .filter(|m| m.type_() == mime::IMAGE)?;
    Some(matrix_sdk::attachment::Thumbnail {
        size: u32::try_from(t.bytes.len()).ok()?.into(),
        data: t.bytes,
        content_type,
        width: t.width.into(),
        height: t.height.into(),
    })
}

/// The composer supplies an audio duration only for recordings. Picking an
/// existing file, even one named voice.m4a, must not mark it as a voice note.
fn audio_metadata(
    size: Option<matrix_sdk::ruma::UInt>,
    duration_ms: Option<u64>,
    waveform: Option<Vec<f32>>,
) -> matrix_sdk::attachment::AttachmentInfo {
    use matrix_sdk::attachment::{AttachmentInfo, BaseAudioInfo};

    let duration = duration_ms
        .filter(|ms| *ms > 0)
        .map(std::time::Duration::from_millis);
    let info = BaseAudioInfo {
        size,
        duration,
        // Only a recording has a waveform: the one its recorder drew.
        waveform: duration.and(waveform).and_then(|w| sent_waveform(&w)),
    };
    if duration.is_some() {
        AttachmentInfo::Voice(info)
    } else {
        AttachmentInfo::Audio(info)
    }
}

/// A file's caption and whom it mentions, from the text written for it.
fn caption_of(
    text: matrix_sdk::ruma::events::room::message::RoomMessageEventContentWithoutRelation,
) -> Result<(
    matrix_sdk::ruma::events::room::message::TextMessageEventContent,
    Option<matrix_sdk::ruma::events::Mentions>,
)> {
    use matrix_sdk::ruma::events::room::message::MessageType;
    match text.msgtype {
        MessageType::Text(caption) => Ok((caption, text.mentions)),
        _ => anyhow::bail!("a caption is text"),
    }
}

/// The loudest level in each of at most 100 equal stretches, which is what
/// other clients expect of a voice message. None if there is nothing to draw.
fn sent_waveform(levels: &[f32]) -> Option<Vec<f32>> {
    let level = |v: &f32| {
        if v.is_finite() {
            v.clamp(0.0, 1.0)
        } else {
            0.0
        }
    };
    if !levels.iter().any(|v| level(v) > 0.0) {
        return None;
    }
    let bars = levels.len().min(100);
    Some(
        (0..bars)
            .map(|i| {
                levels[i * levels.len() / bars..(i + 1) * levels.len() / bars]
                    .iter()
                    .map(level)
                    .fold(0.0, f32::max)
            })
            .collect(),
    )
}

#[cfg(all(test, not(target_family = "wasm")))]
mod audio_metadata_tests {
    use matrix_sdk::{
        ruma::room_id, send_queue::LocalEchoContent, test_utils::mocks::MatrixMockServer,
    };

    use super::audio_metadata;
    use matrix_sdk::{attachment::AttachmentInfo, ruma::events::room::message::AudioInfo};

    // Check the event content the real SDK queue retains before upload.
    #[tokio::test]
    async fn audio_metadata_survives_the_send_queue() {
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let room = server
            .sync_joined_room(&client, room_id!("!audio:loom.test"))
            .await;
        let queue = room.send_queue();
        queue.set_enabled(false);
        let loom = crate::LoomClient::new(client, std::env::temp_dir());
        for duration in [Some(1234), None] {
            let waveform = Some(vec![0.0, 0.5, 1.0]);
            loom.send_media(
                room.room_id().as_str(),
                vec![1, 2, 3],
                "voice.m4a",
                "audio/mp4",
                None,
                None,
                None,
                duration,
                waveform,
                None,
                None,
            )
            .await
            .unwrap();
        }
        let (echoes, _) = queue.subscribe().await.unwrap();
        assert_eq!(echoes.len(), 2);
        for (echo, voice) in echoes.iter().zip([true, false]) {
            let LocalEchoContent::Event {
                serialized_event, ..
            } = &echo.content
            else {
                panic!("missing audio event");
            };
            let content: serde_json::Value =
                serde_json::from_str(serialized_event.raw().0.json().get()).unwrap();
            assert_eq!(content["msgtype"], "m.audio");
            assert_eq!(content["info"]["size"], 3);
            assert_eq!(content["info"]["mimetype"], "audio/mp4");
            assert_eq!(content["org.matrix.msc3245.voice"].is_object(), voice);
            let audio = &content["org.matrix.msc1767.audio"];
            if voice {
                assert_eq!(content["info"]["duration"], 1234);
                assert_eq!(audio["duration"], 1234);
                assert_eq!(audio["waveform"], serde_json::json!([0, 512, 1024]));
            } else {
                assert!(content["info"]["duration"].is_null());
                assert!(audio.is_null());
            }
        }
    }

    #[test]
    fn recording_keeps_voice_type_and_serializes_duration_and_size() {
        let info = audio_metadata(Some(4000u32.into()), Some(1234), None);
        assert!(matches!(info, AttachmentInfo::Voice(_)));
        let serialized = serde_json::to_value(AudioInfo::from(info)).unwrap();
        assert_eq!(serialized["duration"], 1234);
        assert_eq!(serialized["size"], 4000);
    }

    #[test]
    fn ordinary_audio_does_not_claim_voice_or_zero_duration() {
        for duration in [None, Some(0)] {
            let info = audio_metadata(Some(512u32.into()), duration, Some(vec![0.5]));
            let AttachmentInfo::Audio(base) = &info else {
                panic!("not plain audio");
            };
            assert!(base.waveform.is_none());
            let audio = AudioInfo::from(info);
            assert_eq!(audio.size, Some(512u32.into()));
            assert!(audio.duration.is_none());
        }
    }

    #[test]
    fn sent_waveform_is_bounded_and_skips_silence() {
        use super::sent_waveform;
        assert_eq!(sent_waveform(&[]), None);
        assert_eq!(sent_waveform(&[0.0, f32::NAN, -1.0]), None);
        assert_eq!(
            sent_waveform(&[0.25, 2.0, f32::INFINITY]),
            Some(vec![0.25, 1.0, 0.0])
        );
        let long: Vec<f32> = (0..3000).map(|i| (i % 30) as f32 / 29.0).collect();
        let bars = sent_waveform(&long).unwrap();
        assert_eq!(bars.len(), 100);
        assert!(bars.iter().all(|b| *b == 1.0));
    }
}

/// What became of a request to mark a room read.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ReadMark {
    Sent,
    /// The room has no event to read up to.
    Nothing,
    /// The server could not be reached, or could not answer: worth sending
    /// again later.
    Unreachable,
}

pub(crate) fn read_mark(sent: Result<(), matrix_sdk::Error>) -> Result<ReadMark> {
    match sent {
        Ok(()) => Ok(ReadMark::Sent),
        Err(e) if is_unreachable(&e) => Ok(ReadMark::Unreachable),
        Err(e) => Err(e).sdk(),
    }
}

/// Whether the server could not be reached, or could not answer.
pub(crate) fn is_unreachable(error: &matrix_sdk::Error) -> bool {
    let matrix_sdk::Error::Http(e) = error else {
        return false;
    };
    e.as_client_api_error()
        .is_none_or(|e| e.status_code.is_server_error() || e.status_code.as_u16() == 429)
}

async fn send_read(
    tl: &Timeline,
    target: OwnedEventId,
    newest: Option<&OwnedEventId>,
    private: bool,
) -> Result<(), matrix_sdk::Error> {
    use matrix_sdk::room::Receipts;
    let marker = Receipts::new().fully_read_marker(target.clone());
    // The SDK's batch path suppresses receipts when the only events
    // loaded are ours. Its whole-room path has a specific fallback that
    // lets the server recompute badges in that case. Hidden events may
    // have no visible item, so use the same path if ownership is unknown.
    // It always reads the whole room, so not when newer events came in.
    let whole = newest == Some(&target)
        && tl
            .item_by_event_id(&target)
            .await
            .is_none_or(|e| e.is_own());
    if whole {
        let kind = if private {
            ReceiptType::ReadPrivate
        } else {
            ReceiptType::Read
        };
        tl.mark_as_read(kind).await?;
        return tl.send_multiple_receipts(marker).await;
    }
    tl.send_multiple_receipts(if private {
        marker.private_read_receipt(target)
    } else {
        marker.public_read_receipt(target)
    })
    .await
}

/// The most bytes of a whole file taken in place of a thumbnail. A phone's
/// photo, set as a profile picture as it is, fits.
const WHOLE_FILE_BYTES: usize = 4 * 1024 * 1024;

/// The most pixels a side of such a file. Decoded whole it is at most 64 MB;
/// the app decodes it smaller (`SmallImage` in `small_image.dart`).
const WHOLE_FILE_SIDE: u32 = 4096;

/// Ends the error for a picture the server makes no thumbnail of, and whose
/// original is not taken either. The app then opens the original on a tap
/// instead of asking again (`lacksThumbnail` in `media.dart`).
const NOTHING_IN_PLACE: &str = "with nothing to load in place of a thumbnail";

const TOO_LARGE: &str = "the server's answer is too large";

/// Why media did not load, as far as the log may tell: nothing here names a
/// file, a server or a person.
#[derive(Clone, Copy, Debug)]
enum Why {
    Status(reqwest::StatusCode),
    TooLarge,
    Unreadable,
    Empty,
    TimedOut,
    Network,
    Other,
}

impl std::fmt::Display for Why {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(match self {
            Self::Status(status) => return write!(f, "HTTP {}", status.as_u16()),
            Self::TooLarge => "too large",
            Self::Unreadable => "unreadable format",
            Self::Empty => "empty",
            Self::TimedOut => "timed out",
            Self::Network => "network",
            Self::Other => "other",
        })
    }
}

impl Why {
    fn of(error: &matrix_sdk::Error) -> Self {
        use matrix_sdk::{Error, HttpError, ruma::api::error::ErrorKind};
        if let Some(api) = error.as_client_api_error() {
            let too_large = api.status_code == reqwest::StatusCode::PAYLOAD_TOO_LARGE
                || matches!(api.error_kind(), Some(ErrorKind::TooLarge));
            return if too_large {
                Self::TooLarge
            } else {
                Self::Status(api.status_code)
            };
        }
        match error {
            Error::Http(http) => match &**http {
                HttpError::Reqwest(e) => Self::of_request(e),
                _ => Self::Other,
            },
            _ => Self::Other,
        }
    }

    fn of_request(error: &reqwest::Error) -> Self {
        if error.is_timeout() {
            Self::TimedOut
        } else {
            Self::Network
        }
    }

    /// `error` as it is, with this as its reason: the app reads its text
    /// (`lacksThumbnail` in `media.dart`).
    fn with<E>(self, error: E) -> MediaFailure
    where
        std::result::Result<(), E>: SdkResult<()>,
    {
        let error = Err::<(), E>(error).sdk().unwrap_err();
        MediaFailure {
            why: self,
            thumbnail: None,
            error,
        }
    }
}

/// Media that did not load.
#[derive(Debug)]
struct MediaFailure {
    why: Why,
    /// Why there was no thumbnail, where the whole file was tried after it.
    thumbnail: Option<Why>,
    error: anyhow::Error,
}

impl From<anyhow::Error> for MediaFailure {
    fn from(error: anyhow::Error) -> Self {
        Why::Other.with(error)
    }
}

/// A response's body, read only as far as `most` bytes, counted as they
/// arrive: a length the server gives is that of the compressed body, which
/// can unpack to any size.
pub(crate) async fn read_within(response: reqwest::Response, most: usize) -> Result<Vec<u8>> {
    use futures_util::StreamExt;
    let said = response.content_length();
    anyhow::ensure!(said.is_none_or(|n| n <= most as u64), TOO_LARGE);
    let mut chunks = std::pin::pin!(response.bytes_stream());
    let mut bytes = Vec::new();
    while let Some(chunk) = chunks.next().await {
        // Without the URL, which can name a file.
        let chunk = chunk.map_err(|e| anyhow::anyhow!("answer: {}", e.without_url()))?;
        anyhow::ensure!(bytes.len() + chunk.len() <= most, TOO_LARGE);
        bytes.extend_from_slice(&chunk);
    }
    Ok(bytes)
}

/// Refuses what is not a picture of a size worth decoding in place of a
/// thumbnail. A format this cannot measure is refused too: its size would
/// only be known once a decoder had allocated for it.
fn check_whole_file(bytes: &[u8]) -> Result<(), MediaFailure> {
    let too_large = || Why::TooLarge.with(anyhow::anyhow!("media: too large, {NOTHING_IN_PLACE}"));
    if bytes.len() > WHOLE_FILE_BYTES {
        return Err(too_large());
    }
    let Some((width, height)) = image_size(bytes) else {
        return Err(Why::Unreadable.with(anyhow::anyhow!(
            "media: not a picture whose size can be read, {NOTHING_IN_PLACE}"
        )));
    };
    let side = 1..=WHOLE_FILE_SIDE;
    if !side.contains(&width) || !side.contains(&height) {
        return Err(too_large());
    }
    Ok(())
}

/// The pixel size a JPEG, PNG or WebP file's header gives, read without
/// decoding anything. None for everything else, and wherever a decoder might
/// read the file differently from this: the decoder in the app has the last
/// word (`SmallImage` in `small_image.dart`), and this only keeps the plain
/// cases from reaching it. No GIF: its frames can be larger than its header.
fn image_size(b: &[u8]) -> Option<(u32, u32)> {
    let be16 = |at: usize| {
        Some(u32::from(u16::from_be_bytes(
            b.get(at..at + 2)?.try_into().ok()?,
        )))
    };
    let le16 = |at: usize| {
        Some(u32::from(u16::from_le_bytes(
            b.get(at..at + 2)?.try_into().ok()?,
        )))
    };
    let be32 = |at: usize| Some(u32::from_be_bytes(b.get(at..at + 4)?.try_into().ok()?));
    let le32 = |at: usize| Some(u32::from_le_bytes(b.get(at..at + 4)?.try_into().ok()?));
    let le24 = |at: usize| Some(le16(at)? | u32::from(*b.get(at + 2)?) << 16);
    if b.starts_with(b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR") {
        return Some((be32(16)?, be32(20)?));
    }
    if b.starts_with(b"RIFF") && b.get(8..12) == Some(b"WEBP") {
        return match b.get(12..16)? {
            b"VP8 " if b.get(23..26) == Some(&[0x9d, 0x01, 0x2a]) => {
                Some((le16(26)? & 0x3fff, le16(28)? & 0x3fff))
            }
            b"VP8L" if b.get(20) == Some(&0x2f) => {
                let bits = le32(21)?;
                Some(((bits & 0x3fff) + 1, ((bits >> 14) & 0x3fff) + 1))
            }
            b"VP8X" => Some((le24(24)? + 1, le24(27)? + 1)),
            _ => None,
        };
    }
    if b.starts_with(&[0xff, 0xd8]) {
        // Segment by segment to the frame header, which holds the size.
        let mut at = 2;
        while b.get(at) == Some(&0xff) {
            match b.get(at + 1)? {
                // Baseline, extended and progressive frames.
                0xc0..=0xc2 => return Some((be16(at + 7)?, be16(at + 5)?)),
                // The only segments a photo has before its frame: tables,
                // the restart interval, application data and comments.
                0xc4 | 0xdb | 0xdd | 0xe0..=0xef | 0xfe => {
                    let length = be16(at + 2)?;
                    if length < 2 {
                        return None;
                    }
                    at += 2 + length as usize;
                }
                _ => return None,
            }
        }
    }
    None
}

/// How long a thumbnail may take before the whole file is tried instead.
const THUMBNAIL_PATIENCE: Duration = Duration::from_secs(20);

/// Whether the server's answer to a thumbnail request means it will not make
/// one, so the whole file is worth asking for. Not a rejected or forbidden
/// request, and not "slow down": the file would get the same answer. And
/// not "too large", which is the one answer the whole file must not follow.
fn thumbnail_refused(status: reqwest::StatusCode) -> bool {
    use reqwest::StatusCode as S;
    !matches!(
        status,
        S::UNAUTHORIZED | S::FORBIDDEN | S::TOO_MANY_REQUESTS | S::PAYLOAD_TOO_LARGE
    ) && (status.is_client_error() || status.is_server_error())
}

#[cfg(all(test, not(target_family = "wasm")))]
mod read_tests {
    use super::ReadMark;
    use matrix_sdk::{
        ruma::owned_user_id,
        test_utils::{client::MockClientBuilder, mocks::MatrixMockServer},
    };
    use serde_json::json;
    use wiremock::{
        Mock, ResponseTemplate,
        matchers::{body_json, method, path_regex},
    };

    const FACE: &str = r#"{"url":"mxc://loom.test/face"}"#;

    /// The server is this test's own: whole files come through the client all
    /// tests share, whose open connection to a reused server ends with the
    /// test that opened it.
    async fn media_client() -> (MatrixMockServer, crate::LoomClient) {
        media_client_as(|builder| builder).await
    }

    /// What a log is searched for. The SDK's own is "1234", which the time
    /// at the start of a line can have in it.
    const TOKEN: &str = "made_up_token_that_no_log_has";

    /// [`media_client`], signed in with [`TOKEN`].
    async fn logged_media_client() -> (MatrixMockServer, crate::LoomClient) {
        let (me, device) = (owned_user_id!("@example:localhost"), "DEVICEID".into());
        media_client_as(|builder| builder.logged_in_with_token(TOKEN.into(), me, device)).await
    }

    async fn media_client_as(
        login: impl FnOnce(MockClientBuilder) -> MockClientBuilder,
    ) -> (MatrixMockServer, crate::LoomClient) {
        let server = crate::tests::own_server().await;
        let client = login(server.client_builder()).build().await;
        let loom = crate::LoomClient::new(client, std::env::temp_dir());
        (server, loom)
    }

    /// An avatar comes from the authenticated thumbnail endpoint, with this
    /// account's token, and never from the old open one (#118).
    #[tokio::test]
    async fn avatar_thumbnail_uses_authenticated_media() {
        use matrix_sdk::ruma::media::Method;
        let (server, loom) = media_client().await;
        server
            .mock_authed_media_thumbnail(Method::Crop, 96, 96, false)
            .ok()
            .expect(1)
            .mount()
            .await;
        server
            .mock_media_thumbnail(Method::Crop, 96, 96, false)
            .ok()
            .never()
            .mount()
            .await;
        let bytes = loom.media_bytes(FACE, Some((96, 96))).await.unwrap();
        assert_eq!(bytes, b"binaryjpegthumbnaildata");
        // The second ask is answered from the media store.
        let again = loom.media_bytes(FACE, Some((96, 96))).await.unwrap();
        assert_eq!(again, bytes);
    }

    #[tokio::test]
    async fn avatar_loads_whole_when_the_server_refuses_a_thumbnail() {
        use matrix_sdk::ruma::media::Method;
        let (server, loom) = media_client().await;
        server
            .mock_authed_media_thumbnail(Method::Crop, 96, 96, false)
            .respond_with(ResponseTemplate::new(400).set_body_json(json!({
                "errcode": "M_UNKNOWN", "error": "Cannot generate thumbnails for this media",
            })))
            .mount()
            .await;
        server
            .mock_authed_media_download()
            .ok_bytes(png(640, 480, 64))
            .expect(1)
            .mount()
            .await;
        let bytes = loom.media_bytes(FACE, Some((96, 96))).await.unwrap();
        assert_eq!(bytes, png(640, 480, 64));
        // Kept: the next ask is not another download.
        let again = loom.media_bytes(FACE, Some((96, 96))).await.unwrap();
        assert_eq!(again, bytes);
    }

    #[tokio::test]
    async fn avatar_loads_whole_when_the_thumbnail_is_empty() {
        use matrix_sdk::ruma::media::Method;
        let (server, loom) = media_client().await;
        server
            .mock_authed_media_thumbnail(Method::Crop, 96, 96, false)
            .respond_with(ResponseTemplate::new(200).set_body_raw(Vec::new(), "image/jpeg"))
            .mount()
            .await;
        server
            .mock_authed_media_download()
            .ok_bytes(png(64, 64, 0))
            .mount()
            .await;
        let bytes = loom.media_bytes(FACE, Some((96, 96))).await.unwrap();
        assert_eq!(bytes, png(64, 64, 0));
    }

    /// A request the server turned away for who is asking is not asked again
    /// as a whole file.
    #[tokio::test]
    async fn avatar_fails_when_the_server_forbids_it() {
        use matrix_sdk::ruma::media::Method;
        let (server, loom) = media_client().await;
        server
            .mock_authed_media_thumbnail(Method::Crop, 96, 96, false)
            .respond_with(ResponseTemplate::new(403).set_body_json(json!({
                "errcode": "M_FORBIDDEN", "error": "No",
            })))
            .mount()
            .await;
        server
            .mock_authed_media_download()
            .ok_image()
            .never()
            .mount()
            .await;
        assert!(loom.media_bytes(FACE, Some((96, 96))).await.is_err());
    }

    /// The first bytes of a PNG that says it is `width` by `height`, then
    /// `padding` more bytes: enough for the size check, which reads only
    /// the header.
    fn png(width: u32, height: u32, padding: usize) -> Vec<u8> {
        let mut bytes = b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR".to_vec();
        bytes.extend(width.to_be_bytes());
        bytes.extend(height.to_be_bytes());
        bytes.extend([8, 6, 0, 0, 0, 0, 0, 0, 0]);
        bytes.resize(bytes.len() + padding, 0);
        bytes
    }

    async fn refuse_thumbnail(server: &MatrixMockServer) {
        use matrix_sdk::ruma::media::Method;
        server
            .mock_authed_media_thumbnail(Method::Crop, 96, 96, false)
            .respond_with(ResponseTemplate::new(400).set_body_json(json!({
                "errcode": "M_UNKNOWN", "error": "Cannot generate thumbnails for this media",
            })))
            .mount()
            .await;
    }

    /// A picture that stays a letter says in the log why, once, and never
    /// whose it is (#118). The log is the one Android keeps: the same filter
    /// and the same lines left out.
    #[tokio::test]
    async fn a_picture_that_does_not_load_is_logged_with_its_reason_alone() {
        use matrix_sdk::ruma::media::Method;
        use std::time::Duration;
        let refused = || {
            ResponseTemplate::new(400).set_body_json(json!({
                "errcode": "M_UNKNOWN", "error": "Cannot generate thumbnails for this media",
            }))
        };
        let forbidden = ResponseTemplate::new(403).set_body_json(json!({
            "errcode": "M_FORBIDDEN", "error": "No",
        }));
        let whole = |bytes: Vec<u8>| ResponseTemplate::new(200).set_body_raw(bytes, "image/png");
        let slow = || ResponseTemplate::new(200).set_delay(Duration::from_secs(30));
        // (the thumbnail's answer, the whole file's, what the log says)
        let cases = [
            (
                refused(),
                ResponseTemplate::new(404),
                "HTTP 404 (thumbnail: HTTP 400)",
            ),
            (forbidden, whole(png(64, 64, 0)), "HTTP 403"),
            (
                ResponseTemplate::new(413),
                whole(png(64, 64, 0)),
                "too large",
            ),
            (
                refused(),
                whole(png(64, 64, super::WHOLE_FILE_BYTES)),
                "too large (thumbnail: HTTP 400)",
            ),
            (
                refused(),
                whole(b"<svg xmlns='http://www.w3.org/2000/svg'/>".to_vec()),
                "unreadable format (thumbnail: HTTP 400)",
            ),
            (slow(), slow(), "timed out (thumbnail: timed out)"),
        ];
        for (thumbnail, file, reason) in cases {
            let (server, loom) = logged_media_client().await;
            server
                .mock_authed_media_thumbnail(Method::Crop, 96, 96, false)
                .expect_access_token(TOKEN)
                .respond_with(thumbnail)
                .mount()
                .await;
            server
                .mock_authed_media_download()
                .expect_access_token(TOKEN)
                .respond_with(file)
                .mount()
                .await;
            let (log, _guard) = crate::log_text::Written::here("loom_core=info,warn");
            // The app asks again a few times: that is still one line.
            for _ in 0..3 {
                let patience = Duration::from_millis(if reason.starts_with("timed") {
                    50
                } else {
                    5_000
                });
                loom.media_bytes_within(FACE, Some((96, 96)), patience)
                    .await
                    .unwrap_err();
            }
            private_log_with(&log.text(), &loom, reason);
        }
    }

    /// Checks that the one line about a picture gives `reason`, and that
    /// nothing in the whole log tells which picture it was, or whose.
    fn private_log_with(log: &str, loom: &crate::LoomClient, reason: &str) {
        let lines: Vec<_> = log
            .lines()
            .filter(|l| l.contains("picture did not load"))
            .collect();
        assert_eq!(lines.len(), 1, "{reason}: {log}");
        assert!(
            lines[0].ends_with(&format!("picture did not load: {reason}")),
            "{reason}: {log}"
        );
        assert!(lines[0].contains("WARN loom_core"), "{log}");
        let token = loom.client().access_token().unwrap();
        assert_eq!(token, TOKEN, "a token the log cannot have by chance");
        for private in ["mxc", "face", "loom.test", &loom.user_id(), &token] {
            assert!(!log.contains(private), "{private} is in {log}");
        }
    }

    /// Without a connection the SDK logs the whole address it asked for, so
    /// that is cut out of its line too.
    #[tokio::test]
    async fn a_picture_the_network_dropped_is_logged_without_its_address() {
        let (server, loom) = logged_media_client().await;
        Mock::given(path_regex("/media/"))
            .respond_with_err(|_: &wiremock::Request| {
                std::io::Error::from(std::io::ErrorKind::ConnectionReset)
            })
            .mount(server.server())
            .await;
        let (log, _guard) = crate::log_text::Written::here("loom_core=info,warn");
        loom.media_bytes(FACE, Some((96, 96))).await.unwrap_err();
        private_log_with(&log.text(), &loom, "network");
    }

    /// Once a picture has loaded, its next failure is news again.
    #[tokio::test]
    async fn a_picture_that_loaded_and_fails_again_is_logged_again() {
        let (server, loom) = media_client().await;
        refuse_thumbnail(&server).await;
        let (log, _guard) = crate::log_text::Written::here("loom_core=info,warn");
        let told = || log.text().matches("picture did not load").count();
        let failing = || {
            Mock::given(path_regex("/media/download/"))
                .respond_with(ResponseTemplate::new(404))
                .mount_as_scoped(server.server())
        };
        let gone = failing().await;
        loom.media_bytes(FACE, Some((96, 96))).await.unwrap_err();
        loom.media_bytes(FACE, Some((96, 96))).await.unwrap_err();
        assert_eq!(told(), 1);
        drop(gone);
        let back = server
            .mock_authed_media_download()
            .ok_bytes(png(64, 64, 0))
            .mount_as_scoped()
            .await;
        loom.media_bytes(FACE, Some((96, 96))).await.unwrap();
        assert_eq!(told(), 1, "a picture that shows is no failure");
        drop(back);
        loom.client()
            .media_store()
            .lock()
            .await
            .unwrap()
            .remove_media_content_for_uri("mxc://loom.test/face".into())
            .await
            .unwrap();
        let _gone = failing().await;
        loom.media_bytes(FACE, Some((96, 96))).await.unwrap_err();
        assert_eq!(told(), 2);
    }

    /// "Too large" is the server's answer about the file itself: asking for
    /// all of it is exactly what must not follow.
    #[tokio::test]
    async fn avatar_is_not_loaded_whole_when_the_server_says_it_is_too_large() {
        use matrix_sdk::ruma::media::Method;
        for status in [413, 400] {
            let (server, loom) = media_client().await;
            server
                .mock_authed_media_thumbnail(Method::Crop, 96, 96, false)
                .respond_with(ResponseTemplate::new(status).set_body_json(json!({
                    "errcode": "M_TOO_LARGE", "error": "Too large to thumbnail",
                })))
                .mount()
                .await;
            server
                .mock_authed_media_download()
                .ok_bytes(png(64, 64, 0))
                .never()
                .mount()
                .await;
            assert!(loom.media_bytes(FACE, Some((96, 96))).await.is_err());
        }
        // The same for a 413 with any other body, as a proxy would send.
        let (server, loom) = media_client().await;
        server
            .mock_authed_media_thumbnail(Method::Crop, 96, 96, false)
            .respond_with(ResponseTemplate::new(413))
            .mount()
            .await;
        server
            .mock_authed_media_download()
            .ok_bytes(png(64, 64, 0))
            .never()
            .mount()
            .await;
        assert!(loom.media_bytes(FACE, Some((96, 96))).await.is_err());
    }

    /// Anyone can set a huge file as their photo. In place of a thumbnail
    /// it is only taken up to a size a photo that small could need.
    #[tokio::test]
    async fn an_oversized_file_is_not_taken_in_place_of_a_thumbnail() {
        let (server, loom) = media_client().await;
        refuse_thumbnail(&server).await;
        server
            .mock_authed_media_download()
            .ok_bytes(png(64, 64, super::WHOLE_FILE_BYTES))
            .mount()
            .await;
        let e = loom.media_bytes(FACE, Some((96, 96))).await.unwrap_err();
        assert!(e.to_string().contains("too large"), "{e}");
        assert!(e.to_string().contains(super::NOTHING_IN_PLACE), "{e}");
    }

    /// A compressed answer gives the length it has on the wire. What it
    /// unpacks to is counted as it comes, and reading stops at the limit.
    #[tokio::test]
    async fn an_answer_that_unpacks_past_the_limit_is_not_read_to_the_end() {
        use std::io::{Read, Write};
        // A mebibyte of zeros, gzipped: a kilobyte, itself mostly zeros.
        let packed = [
            &[
                0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02, 0xff, 0xed, 0xc1, 0x31, 0x01,
                0x00, 0x00, 0x00, 0xc2, 0xa0, 0xf5, 0x4f, 0x6d, 0x08, 0x5f, 0xa0,
            ][..],
            &[0; 1016],
            &[0x3e, 0x03, 0x1c, 0xea, 0x38, 0xa7, 0x00, 0x00, 0x10, 0x00],
        ]
        .concat();
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let at = listener.local_addr().unwrap();
        std::thread::spawn(move || {
            for stream in listener.incoming().flatten() {
                let mut stream = stream;
                let _ = stream.read(&mut [0; 4096]);
                let _ = write!(
                    stream,
                    "HTTP/1.1 200 OK\r\ncontent-encoding: gzip\r\n\
                     content-length: {}\r\nconnection: close\r\n\r\n",
                    packed.len()
                );
                let _ = stream.write_all(&packed);
            }
        });
        let ask = || async {
            let http = crate::http().unwrap();
            http.get(format!("http://{at}/")).send().await.unwrap()
        };
        let e = super::read_within(ask().await, 64 * 1024)
            .await
            .unwrap_err();
        assert!(e.to_string().contains("too large"), "{e}");
        let whole = super::read_within(ask().await, 1024 * 1024).await.unwrap();
        assert_eq!(whole.len(), 1024 * 1024);
    }

    /// A few bytes can claim a picture that takes gigabytes to decode. The
    /// size in the header is read before anything is handed to a decoder.
    #[tokio::test]
    async fn a_file_with_huge_dimensions_is_not_taken_in_place_of_a_thumbnail() {
        for (width, height) in [(60_000, 60_000), (5_000, 4_000), (1, 100_000)] {
            let (server, loom) = media_client().await;
            refuse_thumbnail(&server).await;
            server
                .mock_authed_media_download()
                .ok_bytes(png(width, height, 64))
                .mount()
                .await;
            let e = loom.media_bytes(FACE, Some((96, 96))).await.unwrap_err();
            assert!(e.to_string().contains("too large"), "{width}x{height}: {e}");
            assert!(e.to_string().contains(super::NOTHING_IN_PLACE), "{e}");
        }
        // What is no picture this can measure is not passed on either.
        let (server, loom) = media_client().await;
        refuse_thumbnail(&server).await;
        server
            .mock_authed_media_download()
            .ok_bytes(b"<svg xmlns='http://www.w3.org/2000/svg'/>".to_vec())
            .mount()
            .await;
        assert!(loom.media_bytes(FACE, Some((96, 96))).await.is_err());
    }

    #[test]
    fn a_pictures_size_is_read_from_its_header() {
        use super::image_size;
        assert_eq!(image_size(&png(640, 480, 0)), Some((640, 480)));
        assert_eq!(image_size(&png(640, 480, 0)[..20]), None);
        // JPEG: an application segment that holds what looks like a frame
        // header is stepped over, to the real one.
        let mut jpeg = vec![0xff, 0xd8, 0xff, 0xe1, 0x00, 0x0b];
        jpeg.extend([0xff, 0xc0, 0x00, 0x11, 0x08, 0x00, 0x01, 0x00, 0x01]);
        jpeg.extend([0xff, 0xdb, 0x00, 0x02]);
        jpeg.extend([0xff, 0xc2, 0x00, 0x11, 0x08, 0x0b, 0xb8, 0x0f, 0xa0]);
        assert_eq!(image_size(&jpeg), Some((4000, 3000)));
        // One that reaches its data with no frame header has no size.
        assert_eq!(image_size(&[0xff, 0xd8, 0xff, 0xda, 0x00, 0x02]), None);
        assert_eq!(image_size(&[0xff, 0xd8, 0xff, 0xe1, 0xff, 0xff]), None);
        let webp = |kind: &[u8; 4], rest: &[u8]| {
            let mut bytes = b"RIFF\0\0\0\0WEBP".to_vec();
            bytes.extend(kind);
            bytes.extend([0; 4]);
            bytes.extend(rest);
            bytes
        };
        assert_eq!(
            image_size(&webp(
                b"VP8 ",
                &[0, 0, 0, 0x9d, 0x01, 0x2a, 0x20, 0x03, 0x58, 0x02]
            )),
            Some((800, 600))
        );
        // 14 bits each of width - 1 and height - 1, after the signature.
        let bits = (799u32 | (599 << 14)).to_le_bytes();
        let mut lossless = vec![0x2f];
        lossless.extend(bits);
        assert_eq!(image_size(&webp(b"VP8L", &lossless)), Some((800, 600)));
        assert_eq!(
            image_size(&webp(b"VP8X", &[0, 0, 0, 0, 0x1f, 0x03, 0, 0x57, 0x02, 0])),
            Some((800, 600))
        );
        for unknown in [
            &b""[..],
            b"<svg/>",
            b"\0\0\0\x1cftypavif",
            b"RIFF\0\0\0\0WAVE",
            // Pictures, but not kinds a profile picture needs.
            b"GIF89a\x40\x01\xf0\x00\x00\x00\x00",
            b"BM\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\x40\0\0\0\x40\0\0\0",
        ] {
            assert_eq!(image_size(unknown), None);
        }
        assert!(super::check_whole_file(&png(4096, 4096, 0)).is_ok());
        assert!(super::check_whole_file(&png(4097, 1, 0)).is_err());
        assert!(super::check_whole_file(&png(0, 10, 0)).is_err());
    }

    /// A GIF's header gives the size of its canvas, and a frame may be far
    /// larger: this one says 1x1 and holds a 65535x65535 frame. No GIF is
    /// taken in place of a thumbnail.
    #[tokio::test]
    async fn a_gif_is_not_taken_in_place_of_a_thumbnail() {
        let mut gif = b"GIF89a\x01\x00\x01\x00\x00\x00\x00".to_vec();
        gif.extend(b"\x2c\0\0\0\0\xff\xff\xff\xff\0\x02\0\x3b");
        let (server, loom) = media_client().await;
        refuse_thumbnail(&server).await;
        server
            .mock_authed_media_download()
            .ok_bytes(gif)
            .mount()
            .await;
        assert!(loom.media_bytes(FACE, Some((96, 96))).await.is_err());
    }

    /// A decoder does not step over everything a reader might. Where the two
    /// could part ways, the size is not known and the file is refused.
    #[test]
    fn a_jpeg_that_could_hide_its_frame_header_has_no_size() {
        use super::image_size;
        let frame = |side: u16| {
            let [a, b] = side.to_be_bytes();
            [0xff, 0xc0, 0x00, 0x11, 0x08, a, b, a, b]
        };
        let jpeg = |middle: &[u8]| {
            let mut bytes = vec![0xff, 0xd8];
            bytes.extend(middle);
            bytes.extend(frame(64));
            bytes
        };
        assert_eq!(image_size(&jpeg(&[])), Some((64, 64)));
        // A huge frame header where a skipped "segment" would be.
        let mut hidden = vec![0xff, 0x00, 0x00, 0x0b];
        hidden.extend(frame(65_535));
        assert_eq!(image_size(&jpeg(&hidden)), None);
        for middle in [
            // Reserved and stray markers, and a second start of image.
            &[0xff, 0x02, 0x00, 0x02][..],
            &[0xff, 0xf0, 0x00, 0x02],
            &[0xff, 0xc8, 0x00, 0x02],
            &[0xff, 0x01],
            &[0xff, 0xd0],
            &[0xff, 0xd8],
            // A length that does not cover itself.
            &[0xff, 0xe0, 0x00, 0x01],
            &[0xff, 0xe0, 0x00, 0x00],
        ] {
            assert_eq!(image_size(&jpeg(middle)), None, "{middle:02x?}");
        }
    }

    /// A stalled thumbnail gives way to the whole file, and a stalled file
    /// fails instead of waiting for ever.
    #[tokio::test]
    async fn stalled_avatar_falls_back_then_fails() {
        use matrix_sdk::ruma::media::Method;
        use std::time::Duration;
        let (server, loom) = media_client().await;
        let slow = Duration::from_secs(30);
        server
            .mock_authed_media_thumbnail(Method::Crop, 96, 96, false)
            .respond_with(ResponseTemplate::new(200).set_delay(slow))
            .mount()
            .await;
        let file = server
            .mock_authed_media_download()
            .ok_bytes(png(64, 64, 0))
            .mount_as_scoped()
            .await;
        let patience = Duration::from_millis(200);
        let bytes = loom
            .media_bytes_within(FACE, Some((96, 96)), patience)
            .await
            .unwrap();
        assert_eq!(bytes, png(64, 64, 0));
        drop(file);
        server
            .mock_authed_media_download()
            .respond_with(ResponseTemplate::new(200).set_delay(slow))
            .mount()
            .await;
        let other = r#"{"url":"mxc://loom.test/other"}"#;
        let started = std::time::Instant::now();
        let failed = loom
            .media_bytes_within(other, Some((96, 96)), patience)
            .await;
        assert!(failed.unwrap_err().to_string().contains("timed out"));
        assert!(started.elapsed() < Duration::from_secs(10));
    }

    #[tokio::test]
    async fn room_list_wakes_on_a_marker_only_update() {
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = crate::LoomClient::new(client.clone(), std::env::temp_dir());
        server
            .sync_joined_room(&client, matrix_sdk::ruma::room_id!("!changed:loom.test"))
            .await;
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        loom.subscribe_rooms(move |rooms| {
            let _ = tx.send(rooms[0].marked_unread);
        })
        .await
        .unwrap();
        assert_eq!(rx.recv().await, Some(false));
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({
                    "next_batch":"changed", "rooms":{"join":{
                        "!changed:loom.test":{"account_data":{"events":[{
                            "type":"m.marked_unread","content":{"unread":true}
                        }]}}
                    }}
                }),
            )
            .mount()
            .await;
        // Exercise the notable-update channel without Loom's periodic sync wake.
        client.sync_once(Default::default()).await.unwrap();
        tokio::time::timeout(std::time::Duration::from_secs(5), async {
            while let Some(marked) = rx.recv().await {
                if marked {
                    return;
                }
            }
            panic!("room list stopped");
        })
        .await
        .unwrap();
    }

    #[tokio::test]
    async fn mark_read_falls_back_to_own_event_and_batches_peer_receipts() {
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = crate::LoomClient::new(client.clone(), std::env::temp_dir());
        let me = client.user_id().unwrap().to_string();
        let room = |sender: &str, id: &str| {
            json!({"timeline":{"events":[{
                "type":"m.room.message", "sender":sender, "event_id":id,
                "origin_server_ts":100, "content":{"msgtype":"m.text","body":"hi"}
            }]}})
        };
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({
                    "next_batch":"s1", "rooms":{"join":{
                        "!mine:loom.test":room(&me,"$mine"),
                        "!peer:loom.test":room("@bob:loom.test","$peer"),
                        "!empty:loom.test":{},
                        "!flagged:loom.test":{"account_data":{"events":[{
                            "type":"m.marked_unread","content":{"unread":true}
                        }]}}
                    }}
                }),
            )
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        Mock::given(method("POST"))
            .and(path_regex(r"/receipt/m\.read\.private/.*mine$"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({})))
            .expect(1)
            .mount(server.server())
            .await;
        for body in [
            json!({"m.fully_read":"$mine"}),
            json!({"m.fully_read":"$peer","m.read":"$peer"}),
        ] {
            Mock::given(method("POST"))
                .and(path_regex("/read_markers$"))
                .and(body_json(body))
                .respond_with(ResponseTemplate::new(200).set_body_json(json!({})))
                .expect(1)
                .mount(server.server())
                .await;
        }
        Mock::given(method("PUT"))
            .and(path_regex(r"/account_data/m\.marked_unread$"))
            .and(body_json(json!({"unread":false})))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({})))
            .expect(1)
            .mount(server.server())
            .await;
        for (room, private, mark) in [
            ("!empty:loom.test", false, ReadMark::Nothing),
            ("!flagged:loom.test", false, ReadMark::Sent),
            ("!mine:loom.test", true, ReadMark::Sent),
            ("!peer:loom.test", false, ReadMark::Sent),
        ] {
            let sent = loom.mark_read(room, private, None).await.unwrap();
            assert_eq!(sent, mark, "{room}");
        }
    }

    /// A read sent after a wait leaves what came in since unread (#462).
    #[tokio::test]
    async fn mark_read_stops_at_the_event_that_was_read() {
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = crate::LoomClient::new(client.clone(), std::env::temp_dir());
        let room = "!r:loom.test";
        let sync = |id: &str| {
            json!({"next_batch": id, "rooms": {"join": {room: {"timeline": {"events": [{
                "type": "m.room.message", "sender": "@bob:loom.test", "event_id": id,
                "origin_server_ts": 100, "content": {"msgtype": "m.text", "body": "hi"}
            }]}}}}})
        };
        for id in ["$read", "$since"] {
            let _sync = server
                .mock_sync()
                .respond_with_code_and_json(200, sync(id))
                .mount_as_scoped()
                .await;
            client.sync_once(Default::default()).await.unwrap();
            assert_eq!(loom.newest_event(room).await.unwrap().unwrap(), id);
        }
        for (status, body, times) in [
            (502, json!({}), 1),
            (403, json!({"errcode": "M_FORBIDDEN", "error": "no"}), 1),
            (200, json!({}), 1),
        ] {
            Mock::given(method("POST"))
                .and(path_regex("/read_markers$"))
                .and(body_json(
                    json!({"m.fully_read": "$read", "m.read.private": "$read"}),
                ))
                .respond_with(ResponseTemplate::new(status).set_body_json(body))
                .up_to_n_times(times)
                .expect(times)
                .mount(server.server())
                .await;
        }
        let read = || loom.mark_read(room, true, Some("$read"));
        assert_eq!(read().await.unwrap(), ReadMark::Unreachable);
        assert!(read().await.is_err());
        assert_eq!(read().await.unwrap(), ReadMark::Sent);
    }

    /// #250: the marker a chat asks for is where this device just put it,
    /// before the server says so; and reading a chat with nothing new in it
    /// leaves the marker to the server, so what arrives later is new.
    #[tokio::test]
    async fn fully_read_follows_a_mark_read_and_then_the_server() {
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = crate::LoomClient::new(client.clone(), std::env::temp_dir());
        let room = "!pottery:loom.test";
        let message = |id: &str, ts: u64| {
            json!({"type":"m.room.message", "sender":"@noor:loom.test", "event_id":id,
                "origin_server_ts":ts, "content":{"msgtype":"m.text","body":"hi"}})
        };
        let marker =
            |id: &str| json!({"events":[{"type":"m.fully_read","content":{"event_id":id}}]});
        let sync = async |batch: &str, body: serde_json::Value| {
            let mock = server
                .mock_sync()
                .respond_with_code_and_json(
                    200,
                    json!({"next_batch":batch, "rooms":{"join":{room:body}}}),
                )
                .mount_as_scoped()
                .await;
            client.sync_once(Default::default()).await.unwrap();
            drop(mock);
        };
        Mock::given(method("POST"))
            .and(path_regex("/read_markers$"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({})))
            .mount(server.server())
            .await;
        let read = || loom.mark_read(room, false, None);
        let at = async || loom.fully_read(room).await.unwrap().map(|m| m.event_id);
        sync(
            "s1",
            json!({"timeline":{"events":[message("$one", 100), message("$two", 200)]},
                "account_data":marker("$one")}),
        )
        .await;
        assert_eq!(at().await.as_deref(), Some("$one"));

        // Read to the end: the marker is there at once, and stays there
        // when the server's echo comes.
        assert_eq!(read().await.unwrap(), ReadMark::Sent);
        assert_eq!(at().await.as_deref(), Some("$two"));
        sync("s2", json!({"account_data":marker("$two")})).await;
        assert_eq!(at().await.as_deref(), Some("$two"));

        // Opened again with nothing new, then two messages arrive: they
        // are after the marker, which is told as it is.
        assert_eq!(read().await.unwrap(), ReadMark::Sent);
        sync(
            "s3",
            json!({"timeline":{"events":[message("$three", 300), message("$four", 400)]}}),
        )
        .await;
        assert_eq!(at().await.as_deref(), Some("$two"));

        // Another device reads on before this one's echo: the server wins.
        assert_eq!(read().await.unwrap(), ReadMark::Sent);
        assert_eq!(at().await.as_deref(), Some("$four"));
        sync("s4", json!({"account_data":marker("$three")})).await;
        assert_eq!(at().await.as_deref(), Some("$three"));
    }

    #[tokio::test]
    async fn fully_read_is_the_marker_the_server_holds() {
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = crate::LoomClient::new(client.clone(), std::env::temp_dir());
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({
                    "next_batch":"s1", "rooms":{"join":{
                        "!read:loom.test":{"account_data":{"events":[{
                            "type":"m.fully_read","content":{"event_id":"$seen:loom.test"}
                        }]}},
                        "!never:loom.test":{}
                    }}
                }),
            )
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        let marker = loom.fully_read("!read:loom.test").await.unwrap().unwrap();
        assert_eq!(marker.event_id, "$seen:loom.test");
        // Its event was never on this device, and nothing is fetched for it.
        assert_eq!(marker.ts, None);
        assert_eq!(loom.fully_read("!never:loom.test").await.unwrap(), None);
        assert!(loom.fully_read("!gone:loom.test").await.is_err());
    }

    #[tokio::test]
    async fn push_result_uses_plain_media_labels_without_emojis() {
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({
                    "next_batch": "s1",
                    "rooms": {"join": {"!r:loom.test": {}}}
                }),
            )
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        let room = client
            .get_room(matrix_sdk::ruma::room_id!("!r:loom.test"))
            .unwrap();
        let cases = [
            (
                json!({"msgtype": "m.image", "body": "a.jpg", "url": "mxc://loom.test/1"}),
                "Photo",
            ),
            (
                json!({"msgtype": "m.video", "body": "a.mp4", "url": "mxc://loom.test/2"}),
                "Video",
            ),
            (
                json!({"msgtype": "m.audio", "body": "a.m4a", "url": "mxc://loom.test/3"}),
                "Voice message",
            ),
            (
                json!({"msgtype": "m.location", "body": "geo:38.6,-90.3", "geo_uri": "geo:38.6,-90.3"}),
                "Location",
            ),
            (
                json!({"msgtype": "m.text", "body": "[https://a.example/x](https://a.example/x)",
                    "format": "org.matrix.custom.html",
                    "formatted_body": "<a href=\"https://a.example/x\">https://a.example/x</a>"}),
                "https://a.example/x",
            ),
        ];
        for (content, expected) in cases {
            let parsed: matrix_sdk::ruma::events::AnySyncTimelineEvent =
                serde_json::from_value(json!({
                    "type": "m.room.message",
                    "sender": "@bob:loom.test",
                    "event_id": "$e",
                    "origin_server_ts": 100,
                    "content": content,
                }))
                .unwrap();
            let super::PushResult::Message { body, .. } = super::push_result(&room, &parsed).await
            else {
                panic!("expected message push result");
            };
            assert_eq!(body.as_deref(), Some(expected));
        }
        // #237: a new poll notifies with its question; a vote does not.
        let poll = |kind: &str, content: serde_json::Value| {
            let parsed: matrix_sdk::ruma::events::AnySyncTimelineEvent =
                serde_json::from_value(json!({
                    "type": format!("org.matrix.msc3381.poll.{kind}"),
                    "sender": "@bob:loom.test",
                    "event_id": "$p",
                    "origin_server_ts": 100,
                    "content": content,
                }))
                .unwrap();
            parsed
        };
        let start = poll(
            "start",
            json!({"org.matrix.msc1767.text": "Where for lunch?",
                "org.matrix.msc3381.poll.start": {
                    "kind": "org.matrix.msc3381.poll.disclosed", "max_selections": 1,
                    "question": {"org.matrix.msc1767.text": "Where for lunch?"},
                    "answers": [{"id": "a", "org.matrix.msc1767.text": "Noodles"}]}}),
        );
        let super::PushResult::Message { body, .. } = super::push_result(&room, &start).await
        else {
            panic!("expected a poll to notify");
        };
        assert_eq!(body.as_deref(), Some("Poll: Where for lunch?"));
        let vote = poll(
            "response",
            json!({"m.relates_to": {"rel_type": "m.reference", "event_id": "$p"},
                "org.matrix.msc3381.poll.response": {"answers": ["a"]}}),
        );
        assert!(matches!(
            super::push_result(&room, &vote).await,
            super::PushResult::Filtered
        ));
        // The same of the specification's own types.
        let asks = json!({"m.text": [{"body": "Where for lunch?"}], "m.poll": {
            "question": {"m.text": [{"body": "Where for lunch?"}]},
            "answers": [{"m.id": "a", "m.text": [{"body": "Noodles"}]}]}});
        let mut edit = asks.clone();
        edit["m.new_content"] = asks.clone();
        edit["m.relates_to"] = json!({"rel_type": "m.replace", "event_id": "$p"});
        let to_poll = json!({"rel_type": "m.reference", "event_id": "$p"});
        for (kind, content, expected) in [
            ("start", asks, Some("Poll: Where for lunch?")),
            ("start", edit, None),
            (
                "response",
                json!({"m.relates_to": to_poll, "m.selections": ["a"]}),
                None,
            ),
            (
                "end",
                json!({"m.relates_to": to_poll, "m.text": [{"body": "over"}]}),
                None,
            ),
        ] {
            let parsed: matrix_sdk::ruma::events::AnySyncTimelineEvent =
                serde_json::from_value(json!({
                    "type": format!("m.poll.{kind}"),
                    "sender": "@bob:loom.test",
                    "event_id": "$p",
                    "origin_server_ts": 100,
                    "content": content,
                }))
                .unwrap();
            let body = match super::push_result(&room, &parsed).await {
                super::PushResult::Message { body, .. } => body,
                _ => None,
            };
            assert_eq!(body.as_deref(), expected, "{kind}");
        }
        // #241: a room change is never a notification, whoever makes it and
        // whether or not the timeline shows it.
        let changes = [
            json!({"type": "m.room.member", "state_key": "@bob:loom.test",
                "content": {"membership": "join", "displayname": "Bobby"},
                "unsigned": {"prev_content": {"membership": "join", "displayname": "Bob"}}}),
            json!({"type": "m.room.name", "state_key": "", "content": {"name": "Plans"}}),
            json!({"type": "m.room.topic", "state_key": "", "content": {"topic": "Friday"}}),
        ];
        for mut change in changes {
            change["sender"] = json!("@bob:loom.test");
            change["event_id"] = json!("$s");
            change["origin_server_ts"] = json!(100);
            let parsed: matrix_sdk::ruma::events::AnySyncTimelineEvent =
                serde_json::from_value(change).unwrap();
            assert!(matches!(
                super::push_result(&room, &parsed).await,
                super::PushResult::Filtered
            ));
        }
    }
}

#[cfg(all(test, not(target_family = "wasm")))]
mod recovery_tests {
    use matrix_sdk::test_utils::mocks::MatrixMockServer;
    use serde_json::json;
    use wiremock::{
        Mock, ResponseTemplate,
        matchers::{method, path_regex},
    };

    /// A key server that no other test's client can still reach. The usual
    /// ones are used again from test to test, and a request left over from
    /// the last one, with a login this one does not know, breaks the key
    /// server for good.
    pub(super) async fn key_server() -> MatrixMockServer {
        let server = wiremock::MockServer::builder().start().await;
        let server = MatrixMockServer::from_server(server);
        server.mock_crypto_endpoints_preset().await;
        server
    }

    /// A fresh account with no other client (#257): no cross-signing keys,
    /// no backup, no secret storage.
    pub(super) async fn fresh_account(backup: bool) -> (MatrixMockServer, crate::LoomClient) {
        let server = fresh_server(backup).await;
        let loom = mira(&server, |builder| builder).await;
        (server, loom)
    }

    /// Mira's device, on the store `stores` gives it.
    async fn mira(
        server: &MatrixMockServer,
        stores: impl FnOnce(matrix_sdk::ClientBuilder) -> matrix_sdk::ClientBuilder,
    ) -> crate::LoomClient {
        let client = server
            .client_builder_for_crypto_end_to_end(
                matrix_sdk::ruma::user_id!("@mira:loom.test"),
                matrix_sdk::ruma::device_id!("FRESHDEVICE"),
            )
            .on_builder(stores)
            .build()
            .await;
        crate::LoomClient::new(client, std::env::temp_dir())
    }

    /// The server of [`fresh_account`], with nobody signed in.
    async fn fresh_server(backup: bool) -> MatrixMockServer {
        let server = key_server().await;
        Mock::given(method("GET"))
            .and(path_regex(r"/_matrix/client/v3/room_keys/version"))
            .respond_with(if backup {
                ResponseTemplate::new(200).set_body_json(json!({
                    "algorithm": "m.megolm_backup.v1.curve25519-aes-sha2",
                    "auth_data": {"public_key": "abcdefg", "signatures": {}},
                    "count": 42, "etag": "anopaquestring", "version": "1",
                }))
            } else {
                ResponseTemplate::new(404)
                    .set_body_json(json!({"errcode": "M_NOT_FOUND", "error": "none"}))
            })
            .mount(server.server())
            .await;
        Mock::given(method("POST"))
            .and(path_regex(r"/_matrix/client/v3/room_keys/version"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({"version": "1"})))
            .mount(server.server())
            .await;
        for verb in ["GET", "PUT"] {
            Mock::given(method(verb))
                .and(path_regex(r"/_matrix/client/v3/user/[^/]+/account_data/.+"))
                .respond_with(if verb == "GET" {
                    ResponseTemplate::new(404)
                        .set_body_json(json!({"errcode": "M_NOT_FOUND", "error": "none"}))
                } else {
                    ResponseTemplate::new(200).set_body_json(json!({}))
                })
                .mount(server.server())
                .await;
        }
        server
    }

    #[tokio::test]
    async fn a_fresh_account_gets_keys_and_a_recovery_key() {
        let (_server, loom) = fresh_account(false).await;
        let before = loom.e2ee_status().await.unwrap();
        assert!(!before.has_identity && !before.device_verified);

        let crate::RecoverySetup::Done(key) = loom.setup_recovery(None).await.unwrap() else {
            panic!("setup did not finish");
        };
        assert!(!key.trim().is_empty());
        let after = loom.e2ee_status().await.unwrap();
        assert!(after.has_identity && after.cross_signing_complete && after.device_verified);
    }

    const PASSWORD: &str = "correct horse battery";
    const UPLOAD: &str = "/keys/device_signing/upload";

    /// The server takes new signing keys only with what `passes` accepts,
    /// and answers anything else 401 with `stage` to complete.
    async fn asks_before_taking_keys(
        server: &MatrixMockServer,
        stage: &'static str,
        passes: fn(&serde_json::Value) -> bool,
    ) {
        Mock::given(method("POST"))
            .and(path_regex(UPLOAD))
            .and(move |req: &wiremock::Request| {
                !passes(&req.body_json().unwrap_or(serde_json::Value::Null))
            })
            .respond_with(ResponseTemplate::new(401).set_body_json(json!({
                "flows": [{"stages": [stage]}], "params": {}, "session": "uiaa-1",
            })))
            .with_priority(1)
            .mount(server.server())
            .await;
    }

    fn right_password(body: &serde_json::Value) -> bool {
        body["auth"]
            == json!({
                "type": "m.login.password", "session": "uiaa-1", "password": PASSWORD,
                "identifier": {"type": "m.id.user", "user": "@mira:loom.test"},
            })
    }

    /// The bodies of the signing-key uploads the server was sent.
    async fn uploads(server: &MatrixMockServer) -> Vec<serde_json::Value> {
        let all = server.server().received_requests().await.unwrap();
        all.iter()
            .filter(|r| r.url.path().ends_with(UPLOAD))
            .map(|r| r.body_json().unwrap())
            .collect()
    }

    async fn assert_not_set_up(loom: &crate::LoomClient) {
        assert_reads_not_set_up(loom).await;
        assert_eq!(loom.e2ee_status().await.unwrap().recovery, "Disabled");
    }

    /// What the app goes by to offer setup, whatever recovery says.
    async fn assert_reads_not_set_up(loom: &crate::LoomClient) {
        let s = loom.e2ee_status().await.unwrap();
        assert!(!s.has_identity && !s.cross_signing_complete && !s.device_verified);
        assert!(!crate::signs_people(&loom.client).await);
    }

    async fn assert_reads_set_up(loom: &crate::LoomClient) {
        let s = loom.e2ee_status().await.unwrap();
        assert!(s.has_identity && s.cross_signing_complete && s.device_verified);
        assert!(crate::signs_people(&loom.client).await);
    }

    /// Keeps the account data it is sent, as a server does.
    async fn remembers_account_data(server: &MatrixMockServer) {
        let kept = std::sync::Arc::new(std::sync::Mutex::new(std::collections::HashMap::<
            String,
            serde_json::Value,
        >::new()));
        for verb in ["GET", "PUT"] {
            let kept = kept.clone();
            Mock::given(method(verb))
                .and(path_regex(r"/_matrix/client/v3/user/[^/]+/account_data/.+"))
                .respond_with(move |req: &wiremock::Request| {
                    let mut kept = kept.lock().unwrap();
                    let kind = req.url.path().to_owned();
                    if req.method.as_str() == "PUT" {
                        kept.insert(kind, req.body_json().unwrap());
                        return ResponseTemplate::new(200).set_body_json(json!({}));
                    }
                    match kept.get(&kind) {
                        Some(body) => ResponseTemplate::new(200).set_body_json(body),
                        None => ResponseTemplate::new(404)
                            .set_body_json(json!({"errcode": "M_NOT_FOUND", "error": "none"})),
                    }
                })
                .with_priority(1)
                .mount(server.server())
                .await;
        }
    }

    /// What setup on its first build left behind when the server asked for
    /// a password (#455): signing keys the server never took, recovery on,
    /// and nothing that says so. The recovery key comes with it.
    async fn half_set_up(server: &MatrixMockServer, loom: &crate::LoomClient) -> String {
        remembers_account_data(server).await;
        asks_before_taking_keys(server, "m.login.password", right_password).await;
        let enc = loom.client.encryption();
        assert!(enc.bootstrap_cross_signing(None).await.is_err());
        let key = enc.recovery().enable().await.unwrap();
        assert!(!crate::keys_unsent(&loom.client).await);
        let s = loom.e2ee_status().await.unwrap();
        assert_eq!(s.recovery, "Enabled");
        assert!(s.has_identity && s.cross_signing_complete);
        assert!(crate::signs_people(&loom.client).await);
        key
    }

    /// Answers the next `times` key queries with `code` and `body`.
    async fn next_queries_answer(
        server: &MatrixMockServer,
        times: u64,
        code: u16,
        body: serde_json::Value,
    ) {
        Mock::given(method("POST"))
            .and(path_regex(r"/keys/query"))
            .respond_with(ResponseTemplate::new(code).set_body_json(body))
            .up_to_n_times(times)
            .with_priority(1)
            .mount(server.server())
            .await;
    }

    /// How often the server was asked for anyone's keys.
    async fn queries(server: &MatrixMockServer) -> usize {
        let all = server.server().received_requests().await.unwrap();
        all.iter()
            .filter(|r| r.url.path().ends_with("/keys/query"))
            .count()
    }

    #[tokio::test]
    async fn an_account_half_set_up_by_an_early_build_is_offered_setup_again() {
        let (server, loom) = fresh_account(false).await;
        let old = half_set_up(&server, &loom).await;
        let ours = master_key(&loom.client).await.unwrap();

        crate::check_keys_sent(&loom.client).await.unwrap();
        assert_reads_not_set_up(&loom).await;
        // Once is enough.
        let asked = queries(&server).await;
        crate::check_keys_sent(&loom.client).await.unwrap();
        assert_eq!(queries(&server).await, asked);

        // Setup sends the keys that were made then, and finishes.
        assert_eq!(
            loom.setup_recovery(None).await.unwrap(),
            crate::RecoverySetup::PasswordNeeded
        );
        let crate::RecoverySetup::Done(key) = loom.setup_recovery(Some(PASSWORD)).await.unwrap()
        else {
            panic!("setup did not finish");
        };
        assert!(!key.trim().is_empty() && key != old);
        let sent = uploads(&server).await;
        let taken: Vec<_> = sent.iter().filter(|b| right_password(b)).collect();
        assert_eq!(taken.len(), 1);
        let keys = taken[0]["master_key"]["keys"].as_object().unwrap();
        assert_eq!(keys.values().next().unwrap(), &json!(ours));
        assert!(!crate::keys_unsent(&loom.client).await);
        assert_reads_set_up(&loom).await;
    }

    async fn within_20s<T>(it: impl std::future::Future<Output = T>) -> T {
        tokio::time::timeout(std::time::Duration::from_secs(20), it)
            .await
            .expect("it came to that")
    }

    async fn until_checked(loom: &crate::LoomClient) {
        while !checked(loom).await {
            tokio::time::sleep(std::time::Duration::from_millis(20)).await;
        }
    }

    /// Waits for more refused key queries than the SDK sends by itself.
    async fn still_asked(
        refused: &(
            std::sync::atomic::AtomicBool,
            std::sync::atomic::AtomicUsize,
        ),
    ) {
        use std::sync::atomic::Ordering::SeqCst;
        let before = refused.1.load(SeqCst);
        within_20s(async {
            while refused.1.load(SeqCst) < before + 4 {
                tokio::time::sleep(std::time::Duration::from_millis(20)).await;
            }
        })
        .await;
    }

    #[tokio::test]
    async fn sync_has_the_keys_checked_and_a_restart_keeps_the_answer() {
        let dir = std::env::temp_dir().join(format!(
            "loom-keys-check-{}",
            matrix_sdk::ruma::TransactionId::new()
        ));
        let server = fresh_server(false).await;
        let loom = mira(&server, |b| b.sqlite_store(&dir, None)).await;
        half_set_up(&server, &loom).await;
        let refused = queries_refused(&server).await;
        // One sync ends, and the next waits for news that never comes. So
        // the SDK's own key queries, one before each, come to an end too.
        server
            .mock_sync()
            .respond_with(
                ResponseTemplate::new(200)
                    .set_body_json(json!({"next_batch": "s2"}))
                    .set_delay(std::time::Duration::from_secs(600)),
            )
            .mount()
            .await;
        server
            .mock_sync()
            .respond_with(
                ResponseTemplate::new(200)
                    .set_body_json(json!({
                        "next_batch": "s1",
                        "device_one_time_keys_count": {"signed_curve25519": 50},
                    }))
                    .set_delay(std::time::Duration::from_millis(20)),
            )
            .up_to_n_times(1)
            .with_priority(1)
            .mount()
            .await;
        loom.observe_sync(|_| true).await.unwrap();
        let mut state = loom.sync_state.subscribe();
        within_20s(state.wait_for(|s| s == "synced")).await.unwrap();
        // Without an answer it asks again, and again.
        still_asked(&refused).await;
        assert!(!checked(&loom).await && !crate::keys_unsent(&loom.client).await);
        refused.0.store(false, std::sync::atomic::Ordering::SeqCst);
        within_20s(until_checked(&loom)).await;
        assert_reads_not_set_up(&loom).await;

        // So does the check after a recovery key, once that has given up.
        refused.0.store(true, std::sync::atomic::Ordering::SeqCst);
        loom.check_unlocked_keys().await;
        still_asked(&refused).await;
        assert!(!checked(&loom).await);
        refused.0.store(false, std::sync::atomic::Ordering::SeqCst);
        within_20s(until_checked(&loom)).await;
        assert_reads_not_set_up(&loom).await;
        loom.stop().await;
        drop(loom);

        let back = mira(&server, |b| b.sqlite_store(&dir, None)).await;
        let asked = queries(&server).await;
        crate::check_keys_sent(&back.client).await.unwrap();
        assert_eq!(queries(&server).await, asked);
        assert_reads_not_set_up(&back).await;
        assert_eq!(queries(&server).await, asked, "the status asks nothing");
        back.stop().await;
        drop(back);
        let _ = std::fs::remove_dir_all(dir);
    }

    async fn checked(loom: &crate::LoomClient) -> bool {
        let store = loom.client.state_store();
        let kept = store.get_custom_value(crate::KEYS_CHECKED).await;
        kept.unwrap().as_deref() == Some(crate::CHECKED)
    }

    /// Refuses key queries while the switch is on, and counts them.
    async fn queries_refused(
        server: &MatrixMockServer,
    ) -> std::sync::Arc<(
        std::sync::atomic::AtomicBool,
        std::sync::atomic::AtomicUsize,
    )> {
        use std::sync::atomic::Ordering::SeqCst;
        let refused = std::sync::Arc::new((true.into(), 0.into()));
        let state: std::sync::Arc<(
            std::sync::atomic::AtomicBool,
            std::sync::atomic::AtomicUsize,
        )> = refused.clone();
        Mock::given(method("POST"))
            .and(path_regex(r"/keys/query"))
            .and(move |_: &wiremock::Request| {
                let on = state.0.load(SeqCst);
                state.1.fetch_add(usize::from(on), SeqCst);
                on
            })
            .respond_with(
                ResponseTemplate::new(403).set_body_json(json!({"errcode": "M_FORBIDDEN"})),
            )
            .with_priority(1)
            .mount(server.server())
            .await;
        refused
    }

    #[tokio::test]
    async fn an_account_whose_keys_the_server_has_is_never_marked() {
        // This device's own.
        let (_server, loom) = fresh_account(false).await;
        assert!(matches!(
            loom.setup_recovery(None).await.unwrap(),
            crate::RecoverySetup::Done(_)
        ));
        crate::check_keys_sent(&loom.client).await.unwrap();
        assert!(checked(&loom).await);
        assert_reads_set_up(&loom).await;

        // Another device's, while this one holds keys of its own.
        let (server, loom) = fresh_account(false).await;
        half_set_up(&server, &loom).await;
        set_up_elsewhere(&server).await;
        crate::check_keys_sent(&loom.client).await.unwrap();
        assert!(checked(&loom).await && !crate::keys_unsent(&loom.client).await);

        // No private keys here, whatever the server has: it is not asked.
        let (server, loom) = fresh_account(false).await;
        let asked = queries(&server).await;
        crate::check_keys_sent(&loom.client).await.unwrap();
        assert!(checked(&loom).await && !crate::keys_unsent(&loom.client).await);
        assert_eq!(queries(&server).await, asked);
    }

    #[tokio::test]
    async fn no_answer_about_the_keys_marks_nothing_and_is_asked_for_again() {
        let (server, loom) = fresh_account(false).await;
        half_set_up(&server, &loom).await;
        for (code, body) in [
            (403, json!({"errcode": "M_FORBIDDEN", "error": "not now"})),
            // An answer that says the server could not look.
            (
                200,
                json!({"device_keys": {}, "failures": {"loom.test": {"status": 503}}}),
            ),
        ] {
            next_queries_answer(&server, 1, code, body).await;
            assert!(crate::check_keys_sent(&loom.client).await.is_err());
            assert!(!checked(&loom).await && !crate::keys_unsent(&loom.client).await);
        }
        crate::check_keys_sent(&loom.client).await.unwrap();
        assert!(checked(&loom).await);
        assert_reads_not_set_up(&loom).await;
    }

    #[tokio::test]
    async fn a_store_that_cannot_give_this_devices_key_is_no_answer() {
        use matrix_sdk_base::crypto::store::IntoCryptoStore;
        use matrix_sdk_common::cross_process_lock::CrossProcessLockConfig::SingleProcess;
        let dir = std::env::temp_dir().join(format!(
            "loom-keys-store-{}",
            matrix_sdk::ruma::TransactionId::new()
        ));
        let server = fresh_server(false).await;
        let keys = matrix_sdk::SqliteCryptoStore::open(&dir, None).await;
        let keys = keys.unwrap().into_crypto_store();
        let stores = matrix_sdk::config::StoreConfig::new(SingleProcess).crypto_store(keys.clone());
        let loom = mira(&server, |b| b.store_config(stores)).await;
        half_set_up(&server, &loom).await;

        keys.close().await.unwrap();
        assert!(crate::check_keys_sent(&loom.client).await.is_err());
        assert!(!checked(&loom).await && !crate::keys_unsent(&loom.client).await);
        keys.reopen().await.unwrap();
        crate::check_keys_sent(&loom.client).await.unwrap();
        assert!(checked(&loom).await);
        assert_reads_not_set_up(&loom).await;
        drop((loom, keys));
        let _ = std::fs::remove_dir_all(dir);
    }

    /// The check asks, a setup sends the keys and removes the mark, and only
    /// then does the check make it.
    #[tokio::test]
    async fn a_check_overtaken_by_setup_leaves_no_mark() {
        let none = json!({"device_keys": {}});
        let (server, loom) = fresh_account(false).await;
        assert!(matches!(
            loom.setup_recovery(None).await.unwrap(),
            crate::RecoverySetup::Done(_)
        ));
        next_queries_answer(&server, 1, 200, none.clone()).await;
        crate::check_keys_sent(&loom.client).await.unwrap();
        assert!(checked(&loom).await);
        assert_reads_set_up(&loom).await;

        // The same, with the second answer lost: settled on the next try.
        let store = loom.client.state_store();
        store
            .remove_custom_value(crate::KEYS_CHECKED)
            .await
            .unwrap();
        next_queries_answer(&server, 1, 200, none.clone()).await;
        next_queries_answer(&server, 1, 403, json!({"errcode": "M_FORBIDDEN"})).await;
        assert!(crate::check_keys_sent(&loom.client).await.is_err());
        assert!(!checked(&loom).await);
        crate::check_keys_sent(&loom.client).await.unwrap();
        assert_reads_set_up(&loom).await;

        // Overtaken by another device's setup: theirs are the account's.
        let (server, loom) = fresh_account(false).await;
        half_set_up(&server, &loom).await;
        set_up_elsewhere(&server).await;
        next_queries_answer(&server, 1, 200, none).await;
        crate::check_keys_sent(&loom.client).await.unwrap();
        assert!(checked(&loom).await && !crate::keys_unsent(&loom.client).await);
    }

    /// The mark goes with the keys it is about. Nobody removes it when
    /// another device sets the account up and this one is verified there:
    /// left standing, it would offer a setup that replaces the recovery key
    /// made on that device.
    #[tokio::test]
    async fn keys_another_device_set_up_end_the_mark_of_the_unsent_ones() {
        // Made by the check, by a setup, or by a build that named no key,
        // which the one check of this run then finds: before the SDK has
        // dropped this device's own keys, or after.
        for by in ["check", "setup", "older", "older, dropped"] {
            let (server, loom) = fresh_account(false).await;
            half_set_up(&server, &loom).await;
            match by {
                "check" => crate::check_keys_sent(&loom.client).await.unwrap(),
                "setup" => assert_eq!(
                    loom.setup_recovery(None).await.unwrap(),
                    crate::RecoverySetup::PasswordNeeded
                ),
                _ => crate::set_keys_unsent(&loom.client, Some(crate::ANY_KEY))
                    .await
                    .unwrap(),
            }
            assert_reads_not_set_up(&loom).await;

            let (other, theirs) = set_up_elsewhere(&server).await;
            // Sync brings the account's new keys, and the SDK drops this
            // device's own.
            let enc = loom.client.encryption();
            let me = loom.client.user_id().unwrap();
            if by == "older" {
                crate::check_keys_sent(&loom.client).await.unwrap();
                // This device still holds the keys nobody uses.
                assert_reads_not_set_up(&loom).await;
            }
            enc.request_user_identity(me).await.unwrap();
            assert_eq!(master_key(&loom.client).await, Some(theirs));
            if by == "older, dropped" {
                crate::check_keys_sent(&loom.client).await.unwrap();
            }
            // One to verify, not one to set up.
            let s = loom.e2ee_status().await.unwrap();
            assert!(s.has_identity && !s.cross_signing_complete, "{by}");
            assert!(!s.device_verified);

            // Verified there, it is given the account's keys.
            let store = other.encryption().secret_storage();
            let store = store.create_secret_store().await.unwrap();
            let key = store.secret_storage_key();
            let store = enc.secret_storage().open_secret_store(&key).await.unwrap();
            store.import_secrets().await.unwrap();
            assert!(!crate::keys_unsent(&loom.client).await, "{by}");
            assert_reads_set_up(&loom).await;
        }
    }

    /// A mark that names no key goes when this device holds none. It can be
    /// a setup's that is making them right now, here or in another tab, so
    /// that is not the last word: should the setup be cut short, the next
    /// run finds what it left.
    #[tokio::test]
    async fn a_check_that_meets_a_setup_before_its_keys_is_not_the_last() {
        let (server, loom) = fresh_account(false).await;
        crate::set_keys_unsent(&loom.client, Some(crate::ANY_KEY))
            .await
            .unwrap();
        crate::check_keys_sent(&loom.client).await.unwrap();
        assert!(!checked(&loom).await && !crate::keys_unsent(&loom.client).await);

        half_set_up(&server, &loom).await;
        crate::check_keys_sent(&loom.client).await.unwrap();
        assert!(checked(&loom).await);
        assert_reads_not_set_up(&loom).await;
    }

    /// The check makes its mark, no second answer comes, and by the next try
    /// the account has another device's keys.
    #[tokio::test]
    async fn a_mark_the_check_could_not_confirm_is_taken_back() {
        for dropped in [false, true] {
            let (server, loom) = fresh_account(false).await;
            half_set_up(&server, &loom).await;
            next_queries_answer(&server, 1, 200, json!({"device_keys": {}})).await;
            next_queries_answer(&server, 1, 403, json!({"errcode": "M_FORBIDDEN"})).await;
            assert!(crate::check_keys_sent(&loom.client).await.is_err());
            assert!(!checked(&loom).await && crate::keys_unsent(&loom.client).await);

            set_up_elsewhere(&server).await;
            if dropped {
                let me = loom.client.user_id().unwrap();
                let enc = loom.client.encryption();
                enc.request_user_identity(me).await.unwrap();
            }
            crate::check_keys_sent(&loom.client).await.unwrap();
            assert!(checked(&loom).await && !crate::keys_unsent(&loom.client).await);
        }
    }

    #[tokio::test]
    async fn a_recovery_key_does_not_make_unsent_keys_the_accounts() {
        let (server, loom) = fresh_account(false).await;
        let key = half_set_up(&server, &loom).await;
        crate::check_keys_sent(&loom.client).await.unwrap();
        assert_reads_not_set_up(&loom).await;
        loom.recover(&key).await.unwrap();
        assert_reads_not_set_up(&loom).await;

        // Nor does it when the server gives no answer about them.
        next_queries_answer(&server, 1, 403, json!({"errcode": "M_FORBIDDEN"})).await;
        loom.check_unlocked_keys().await;
        assert!(!checked(&loom).await);
        assert_reads_not_set_up(&loom).await;

        // Once it has them, the same key does.
        let auth = json!({"type": "m.login.password", "session": "uiaa-1", "password": PASSWORD,
            "identifier": {"type": "m.id.user", "user": "@mira:loom.test"}});
        let auth = serde_json::from_value(auth).unwrap();
        let enc = loom.client.encryption();
        enc.bootstrap_cross_signing(Some(auth)).await.unwrap();
        loom.recover(&key).await.unwrap();
        assert!(!crate::keys_unsent(&loom.client).await);
        assert_reads_set_up(&loom).await;
    }

    #[tokio::test]
    async fn keys_the_server_refused_are_never_reported_set_up() {
        let (server, loom) = fresh_account(false).await;
        asks_before_taking_keys(&server, "m.login.password", right_password).await;
        use crate::RecoverySetup::{Done, PasswordNeeded};

        assert_eq!(loom.setup_recovery(None).await.unwrap(), PasswordNeeded);
        assert_not_set_up(&loom).await;
        // Asked again (after a restart, say) the keys made the first time
        // are still not on the server, so nothing is finished.
        assert_eq!(loom.setup_recovery(None).await.unwrap(), PasswordNeeded);
        assert_eq!(
            loom.setup_recovery(Some("wrong")).await.unwrap(),
            PasswordNeeded
        );
        assert_not_set_up(&loom).await;
        assert!(!uploads(&server).await.iter().any(right_password));

        let Done(key) = loom.setup_recovery(Some(PASSWORD)).await.unwrap() else {
            panic!("setup did not finish");
        };
        assert!(!key.trim().is_empty());
        // The password went with the keys, once, in the session the server
        // opened for that attempt.
        let sent = uploads(&server).await;
        assert_eq!(sent.iter().filter(|b| right_password(b)).count(), 1);
        assert!(right_password(sent.last().unwrap()));
        let after = loom.e2ee_status().await.unwrap();
        assert!(after.has_identity && after.cross_signing_complete && after.device_verified);
        assert!(crate::signs_people(&loom.client).await);
    }

    /// The server took the new keys and not the signature that makes this
    /// device one of theirs (#257). Setup sends it when tried again, and so
    /// does the next run by itself.
    #[tokio::test]
    async fn a_device_signature_that_was_not_taken_is_sent_again() {
        use std::sync::{
            Arc,
            atomic::{AtomicBool, Ordering},
        };
        const SIGN: &str = "/keys/signatures/upload";
        for by in ["setup", "check"] {
            let (server, loom) = fresh_account(false).await;
            let refuse = Arc::new(AtomicBool::new(true));
            let refused = refuse.clone();
            Mock::given(method("POST"))
                .and(path_regex(SIGN))
                .and(move |_: &wiremock::Request| refused.load(Ordering::SeqCst))
                .respond_with(
                    ResponseTemplate::new(403).set_body_json(json!({"errcode": "M_FORBIDDEN"})),
                )
                .with_priority(1)
                .mount(server.server())
                .await;
            assert!(loom.setup_recovery(None).await.is_err());
            let ours = master_key(&loom.client).await;
            assert_eq!(uploads(&server).await.len(), 1);
            // Still refused: nothing says it is set up.
            assert!(loom.setup_recovery(None).await.is_err(), "{by}");
            assert!(crate::check_keys_sent(&loom.client).await.is_err(), "{by}");
            assert!(!checked(&loom).await);
            assert_reads_not_set_up(&loom).await;
            refuse.store(false, Ordering::SeqCst);

            if by == "setup" {
                let done = loom.setup_recovery(None).await.unwrap();
                assert!(matches!(done, crate::RecoverySetup::Done(_)));
            } else {
                crate::check_keys_sent(&loom.client).await.unwrap();
            }
            assert!(!crate::keys_unsent(&loom.client).await);
            assert_reads_set_up(&loom).await;
            // With the keys the server has, which were not sent twice.
            assert_eq!(master_key(&loom.client).await, ours);
            assert_eq!(uploads(&server).await.len(), 1);
        }
    }

    /// Loom ended during a setup, so its mark names no key, and then the
    /// signature is refused. The account can be set up anew elsewhere before
    /// the next try: this device, verified there, has nothing unsent.
    #[tokio::test]
    async fn a_refused_signature_leaves_a_mark_that_ends_with_its_keys() {
        use std::sync::{
            Arc,
            atomic::{AtomicBool, Ordering},
        };
        for by in ["check", "setup"] {
            for elsewhere in [true, false] {
                let (server, loom) = fresh_account(false).await;
                remembers_account_data(&server).await;
                let refuse = Arc::new(AtomicBool::new(true));
                let refused = refuse.clone();
                Mock::given(method("POST"))
                    .and(path_regex("/keys/signatures/upload"))
                    .and(move |_: &wiremock::Request| refused.load(Ordering::SeqCst))
                    .respond_with(
                        ResponseTemplate::new(403).set_body_json(json!({"errcode": "M_FORBIDDEN"})),
                    )
                    .with_priority(1)
                    .mount(server.server())
                    .await;
                assert!(loom.setup_recovery(None).await.is_err());
                // As it is when Loom ends before it can say more, on a device
                // that was checked before.
                let store = loom.client.state_store();
                store
                    .set_custom_value(crate::KEYS_CHECKED, crate::CHECKED.to_vec())
                    .await
                    .unwrap();
                crate::set_keys_unsent(&loom.client, Some(crate::ANY_KEY))
                    .await
                    .unwrap();
                if by == "check" {
                    assert!(crate::check_keys_sent(&loom.client).await.is_err());
                } else {
                    assert!(loom.setup_recovery(None).await.is_err());
                }
                assert_reads_not_set_up(&loom).await;
                refuse.store(false, Ordering::SeqCst);

                if !elsewhere {
                    // The next try still sends it.
                    crate::check_keys_sent(&loom.client).await.unwrap();
                    assert!(checked(&loom).await, "{by}");
                    assert_reads_set_up(&loom).await;
                    continue;
                }
                let (other, theirs) = set_up_elsewhere(&server).await;
                let enc = loom.client.encryption();
                let me = loom.client.user_id().unwrap();
                enc.request_user_identity(me).await.unwrap();
                assert_eq!(master_key(&loom.client).await, Some(theirs));
                // Verified there, it is given the account's keys, and reads
                // so at once, whenever the next try is.
                let store = other.encryption().secret_storage();
                let store = store.create_secret_store().await.unwrap();
                let key = store.secret_storage_key();
                let store = enc.secret_storage().open_secret_store(&key).await.unwrap();
                store.import_secrets().await.unwrap();
                assert!(!crate::keys_unsent(&loom.client).await, "{by}");
                assert_reads_set_up(&loom).await;
            }
        }
    }

    #[tokio::test]
    async fn a_server_that_approves_keys_elsewhere_stays_not_set_up() {
        let (server, loom) = fresh_account(false).await;
        asks_before_taking_keys(&server, "m.login.msisdn", |_| false).await;
        use crate::RecoverySetup::Unsupported;
        for password in [None, Some(PASSWORD), None] {
            assert_eq!(loom.setup_recovery(password).await.unwrap(), Unsupported);
            assert_not_set_up(&loom).await;
        }
        // Nor does saying it was approved, where nothing was to be.
        assert_eq!(loom.setup_recovery_approved().await.unwrap(), Unsupported);
        assert_not_set_up(&loom).await;
    }

    #[tokio::test]
    async fn keys_approved_in_the_browser_finish_setup() {
        static APPROVED: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);
        let approval = json!({"session": "uiaa-1"});
        let (server, loom) = fresh_account(false).await;
        asks_before_taking_keys(&server, "m.login.sso", |body| {
            APPROVED.load(std::sync::atomic::Ordering::SeqCst)
                && body["auth"] == json!({"session": "uiaa-1"})
        })
        .await;
        use crate::RecoverySetup::{ApprovalNeeded, Done};
        let page = format!(
            "{}/_matrix/client/v3/auth/m.login.sso/fallback/web?session=uiaa-1",
            server.uri()
        );

        // The keys are made and wait: the account is still one to set up,
        // also when it is said to be approved before it was.
        for _ in 0..2 {
            let asked = loom.setup_recovery(None).await.unwrap();
            assert_eq!(asked, ApprovalNeeded(page.clone()));
            assert_not_set_up(&loom).await;
            assert!(crate::keys_unsent(&loom.client).await);
            let early = loom.setup_recovery_approved().await.unwrap();
            assert_eq!(early, ApprovalNeeded(page.clone()));
            assert_not_set_up(&loom).await;
        }
        let ours = master_key(&loom.client).await.unwrap();
        let before = uploads(&server).await.len();

        APPROVED.store(true, std::sync::atomic::Ordering::SeqCst);
        let Done(key) = loom.setup_recovery_approved().await.unwrap() else {
            panic!("setup did not finish");
        };
        assert!(!key.trim().is_empty());
        // One request, in the session that was approved, with the same keys.
        let sent = uploads(&server).await;
        assert_eq!(sent.len(), before + 1);
        let last = sent.last().unwrap();
        assert_eq!(last["auth"], approval);
        let keys = last["master_key"]["keys"].as_object().unwrap();
        assert_eq!(keys.values().next().unwrap(), &json!(ours));
        assert!(!crate::keys_unsent(&loom.client).await);
        assert_reads_set_up(&loom).await;
    }

    #[tokio::test]
    async fn an_approval_the_server_has_forgotten_is_asked_for_again() {
        let (server, loom) = fresh_account(false).await;
        // It knows no session it is told of, and opens one when it isn't.
        Mock::given(method("POST"))
            .and(path_regex(UPLOAD))
            .respond_with(|req: &wiremock::Request| {
                let body: serde_json::Value = req.body_json().unwrap();
                if body["auth"].is_null() {
                    ResponseTemplate::new(401).set_body_json(json!({
                        "flows": [{"stages": ["m.login.sso"]}], "params": {}, "session": "new",
                    }))
                } else {
                    ResponseTemplate::new(400)
                        .set_body_json(json!({"errcode": "M_UNKNOWN", "error": "No such session"}))
                }
            })
            .with_priority(1)
            .mount(server.server())
            .await;
        use crate::RecoverySetup::ApprovalNeeded;
        let asked = loom.setup_recovery(None).await.unwrap();
        assert!(matches!(asked, ApprovalNeeded(_)));
        assert!(loom.setup_recovery_approved().await.is_err());
        assert_not_set_up(&loom).await;
        assert!(crate::keys_unsent(&loom.client).await);
        // The forgotten session is not tried for ever.
        assert_eq!(loom.setup_recovery_approved().await.unwrap(), asked);
        assert_not_set_up(&loom).await;
    }

    /// The person approved the keys, and the network was gone when they came
    /// back: before the upload was sent, or before its answer came. Neither
    /// is the server's answer, so the approval still stands.
    #[tokio::test]
    async fn an_approval_outlives_a_network_that_failed_before_the_answer() {
        use crate::RecoverySetup::{ApprovalNeeded, Done};
        use std::sync::atomic::Ordering::SeqCst;
        let approval = json!({"session": "uiaa-1"});
        let server = fresh_server(false).await;
        let loom = mira(&server, |b| {
            b.request_config(
                matrix_sdk::config::RequestConfig::new()
                    .disable_retry()
                    .timeout(std::time::Duration::from_secs(2)),
            )
        })
        .await;
        asks_before_taking_keys(&server, "m.login.sso", |body| {
            body["auth"] == json!({"session": "uiaa-1"})
        })
        .await;
        let asked = loom.setup_recovery(None).await.unwrap();
        assert!(matches!(asked, ApprovalNeeded(_)));
        let before = uploads(&server).await.len();

        // The key lookup fails: nothing was sent.
        let refused = queries_refused(&server).await;
        assert!(loom.setup_recovery_approved().await.is_err());
        assert_eq!(uploads(&server).await.len(), before);
        refused.0.store(false, SeqCst);

        // The upload is sent, and its answer never comes.
        Mock::given(method("POST"))
            .and(path_regex(UPLOAD))
            .respond_with(
                ResponseTemplate::new(200)
                    .set_body_json(json!({}))
                    .set_delay(std::time::Duration::from_secs(600)),
            )
            .up_to_n_times(1)
            .with_priority(1)
            .mount(server.server())
            .await;
        // The server's own mock came first, and lets an approved one by.
        assert!(loom.setup_recovery_approved().await.is_err());
        assert_not_set_up(&loom).await;
        assert!(crate::keys_unsent(&loom.client).await);

        let done = loom.setup_recovery_approved().await.unwrap();
        assert!(matches!(done, Done(_)), "{done:?}");
        let sent = uploads(&server).await;
        assert_eq!(sent.len(), before + 2);
        for body in &sent[before..] {
            assert_eq!(body["auth"], approval);
            assert_eq!(body["master_key"], sent[0]["master_key"]);
        }
        assert!(!crate::keys_unsent(&loom.client).await);
        assert_reads_set_up(&loom).await;
    }

    /// An approval is for the keys and the session it was asked for with.
    #[tokio::test]
    async fn an_approval_is_not_used_for_other_keys_or_by_another_client() {
        use crate::RecoverySetup::ApprovalNeeded;
        let (server, loom) = fresh_account(false).await;
        asks_before_taking_keys(&server, "m.login.sso", |_| false).await;
        let asked = loom.setup_recovery(None).await.unwrap();
        assert!(matches!(asked, ApprovalNeeded(_)));

        let other = mira(&server, |builder| builder).await;
        assert_eq!(other.setup_recovery_approved().await.unwrap(), asked);
        assert!(uploads(&server).await.last().unwrap()["auth"].is_null());

        let kept = &loom.key_approval;
        kept.lock().await.as_mut().unwrap().key = "other-keys".into();
        assert_eq!(loom.setup_recovery_approved().await.unwrap(), asked);
        assert!(uploads(&server).await.last().unwrap()["auth"].is_null());
        // The one the server then asked for is for the keys it was sent.
        assert_eq!(loom.setup_recovery_approved().await.unwrap(), asked);
        assert_eq!(
            uploads(&server).await.last().unwrap()["auth"],
            json!({"session": "uiaa-1"})
        );
    }

    /// Setup by way of the page an OAuth server names, under the stage's own
    /// name and the one servers used before.
    #[tokio::test]
    async fn keys_approved_on_an_oauth_page_finish_setup() {
        use crate::RecoverySetup::{ApprovalNeeded, Done, Unsupported};
        let page = "https://account.example.org/account?action=org.matrix.cross_signing_reset";
        for (stage, named, fits) in [
            ("m.oauth", page, true),
            ("org.matrix.cross_signing_reset", page, true),
            ("m.oauth", "http://account.example.org/account", false),
        ] {
            let (server, loom) = fresh_account(false).await;
            let approved = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
            let says = approved.clone();
            Mock::given(method("POST"))
                .and(path_regex(UPLOAD))
                .and(move |req: &wiremock::Request| {
                    let body: serde_json::Value = req.body_json().unwrap();
                    let goes_on = body["auth"] == json!({"type": "m.oauth", "session": "uiaa-1"});
                    !(goes_on && says.load(std::sync::atomic::Ordering::SeqCst))
                })
                .respond_with(ResponseTemplate::new(401).set_body_json(json!({
                    "flows": [{"stages": [stage]}],
                    "params": {stage: {"url": named}},
                    "session": "uiaa-1",
                })))
                .with_priority(1)
                .mount(server.server())
                .await;

            let asked = loom.setup_recovery(None).await.unwrap();
            assert_not_set_up(&loom).await;
            assert!(crate::keys_unsent(&loom.client).await);
            if !fits {
                assert_eq!(asked, Unsupported);
                continue;
            }
            assert_eq!(asked, ApprovalNeeded(page.into()), "{stage}");
            // Said too early, the server names its page again.
            assert_eq!(loom.setup_recovery_approved().await.unwrap(), asked);
            assert_not_set_up(&loom).await;
            approved.store(true, std::sync::atomic::Ordering::SeqCst);
            let done = loom.setup_recovery_approved().await.unwrap();
            assert!(matches!(done, Done(_)), "{done:?}");
            assert!(!crate::keys_unsent(&loom.client).await);
            assert_reads_set_up(&loom).await;
        }
    }

    #[tokio::test]
    async fn keys_left_unsent_by_an_older_build_are_sent_before_finishing() {
        // Keys in the store that the server never took, with nothing
        // recording that: what a refused upload used to leave behind.
        let (server, loom) = fresh_account(false).await;
        asks_before_taking_keys(&server, "m.login.password", right_password).await;
        let enc = loom.client.encryption();
        assert!(enc.bootstrap_cross_signing(None).await.is_err());
        let me = loom.client.user_id().unwrap();
        assert!(enc.get_user_identity(me).await.unwrap().is_some());

        assert_eq!(
            loom.setup_recovery(None).await.unwrap(),
            crate::RecoverySetup::PasswordNeeded
        );
        assert_not_set_up(&loom).await;
        assert!(matches!(
            loom.setup_recovery(Some(PASSWORD)).await.unwrap(),
            crate::RecoverySetup::Done(_)
        ));
        assert_eq!(
            uploads(&server)
                .await
                .iter()
                .filter(|b| right_password(b))
                .count(),
            1
        );
    }

    /// Another of Mira's devices sets the account up, answering the server
    /// with her password when it asks. Returns it with the master key the
    /// server now holds.
    async fn set_up_elsewhere(server: &MatrixMockServer) -> (matrix_sdk::Client, String) {
        use matrix_sdk::ruma::api::client::uiaa;
        let me = matrix_sdk::ruma::user_id!("@mira:loom.test");
        let other = server
            .client_builder_for_crypto_end_to_end(me, matrix_sdk::ruma::device_id!("OTHERDEVICE"))
            .build()
            .await;
        let mut auth = uiaa::Password::new(
            uiaa::UserIdentifier::Matrix(uiaa::MatrixUserIdentifier::new(me.to_string())),
            PASSWORD.to_owned(),
        );
        auth.session = Some("uiaa-1".to_owned());
        let enc = other.encryption();
        enc.bootstrap_cross_signing(Some(uiaa::AuthData::Password(auth)))
            .await
            .unwrap();
        let key = master_key(&other).await.unwrap();
        (other, key)
    }

    /// The master key of the account's identity in `client`'s store.
    async fn master_key(client: &matrix_sdk::Client) -> Option<String> {
        let me = client.user_id().unwrap();
        let identity = client.encryption().get_user_identity(me).await.unwrap()?;
        Some(identity.master_key().get_first_key()?.to_base64())
    }

    /// This device holds none of the private keys and reads as one that
    /// still has to be verified on an account that is set up.
    async fn assert_theirs_stand(loom: &crate::LoomClient, theirs: &str) {
        let cs = loom.client.encryption().cross_signing_status().await;
        let cs = cs.unwrap();
        assert!(!cs.has_master && !cs.has_self_signing && !cs.has_user_signing);
        assert_eq!(master_key(&loom.client).await.as_deref(), Some(theirs));
        assert!(!crate::keys_unsent(&loom.client).await);
        assert!(!crate::signs_people(&loom.client).await);
        let s = loom.e2ee_status().await.unwrap();
        assert!(s.has_identity && !s.cross_signing_complete && !s.device_verified);
        assert_eq!(s.recovery, "Disabled");
    }

    #[tokio::test]
    async fn keys_another_app_made_meanwhile_replace_the_unsent_ones() {
        // The server refused this device's keys; before the password came,
        // another device set the account up.
        let (server, loom) = fresh_account(false).await;
        asks_before_taking_keys(&server, "m.login.password", right_password).await;
        assert_eq!(
            loom.setup_recovery(None).await.unwrap(),
            crate::RecoverySetup::PasswordNeeded
        );
        let stale = master_key(&loom.client).await.unwrap();
        let (_other, theirs) = set_up_elsewhere(&server).await;
        assert_ne!(stale, theirs);

        assert_eq!(
            loom.setup_recovery(Some(PASSWORD)).await.unwrap(),
            crate::RecoverySetup::Exists
        );
        // Its own keys are gone with the marker, not left to sign with.
        assert_theirs_stand(&loom, &theirs).await;
        assert_eq!(uploads(&server).await.len(), 2);
    }

    #[tokio::test]
    async fn keys_the_refresh_could_not_replace_stay_marked_unsent() {
        let (server, loom) = fresh_account(false).await;
        asks_before_taking_keys(&server, "m.login.password", right_password).await;
        assert_eq!(
            loom.setup_recovery(None).await.unwrap(),
            crate::RecoverySetup::PasswordNeeded
        );
        let stale = master_key(&loom.client).await.unwrap();
        let (_other, _theirs) = set_up_elsewhere(&server).await;
        // The server answers one more key query, then no more.
        let asked = std::sync::atomic::AtomicUsize::new(0);
        Mock::given(method("POST"))
            .and(path_regex(r"/keys/query"))
            .and(move |_: &wiremock::Request| {
                asked.fetch_add(1, std::sync::atomic::Ordering::SeqCst) > 0
            })
            .respond_with(
                ResponseTemplate::new(403)
                    .set_body_json(json!({"errcode": "M_FORBIDDEN", "error": "no"})),
            )
            .with_priority(1)
            .mount(server.server())
            .await;

        assert!(loom.setup_recovery(Some(PASSWORD)).await.is_err());
        assert_eq!(master_key(&loom.client).await, Some(stale));
        assert!(crate::keys_unsent(&loom.client).await);
        assert_not_set_up(&loom).await;
    }

    #[tokio::test]
    async fn an_account_set_up_elsewhere_gets_no_second_recovery() {
        // No marker: one device never made keys, one holds keys an older
        // build left unsent. The account's keys are another device's, and
        // it has no backup.
        for unsent_keys in [false, true] {
            let (server, loom) = fresh_account(false).await;
            asks_before_taking_keys(&server, "m.login.password", right_password).await;
            if unsent_keys {
                let enc = loom.client.encryption();
                assert!(enc.bootstrap_cross_signing(None).await.is_err());
                assert!(enc.cross_signing_status().await.unwrap().has_master);
            }
            let (_other, theirs) = set_up_elsewhere(&server).await;
            assert!(!crate::keys_unsent(&loom.client).await);

            assert_eq!(
                loom.setup_recovery(Some(PASSWORD)).await.unwrap(),
                crate::RecoverySetup::Exists
            );
            assert_theirs_stand(&loom, &theirs).await;
            let sent = uploads(&server).await;
            assert_eq!(sent.len(), 1 + usize::from(unsent_keys));
        }
    }

    #[tokio::test]
    async fn an_identity_this_device_cannot_sign_for_is_never_replaced() {
        // The store knows the account's identity and holds none of its
        // private keys; the server then answers as if it had no keys.
        let (server, loom) = fresh_account(false).await;
        let (_other, theirs) = set_up_elsewhere(&server).await;
        let enc = loom.client.encryption();
        let me = loom.client.user_id().unwrap();
        enc.request_user_identity(me).await.unwrap();
        assert_eq!(master_key(&loom.client).await.as_deref(), Some(&*theirs));
        Mock::given(method("POST"))
            .and(path_regex(r"/keys/query"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({"device_keys": {}})))
            .with_priority(1)
            .mount(server.server())
            .await;

        assert!(loom.setup_recovery(None).await.is_err());
        // Nothing new was made or sent.
        assert_eq!(uploads(&server).await.len(), 1);
        assert_eq!(master_key(&loom.client).await.as_deref(), Some(&*theirs));
        assert!(!enc.cross_signing_status().await.unwrap().has_master);
        assert_eq!(loom.e2ee_status().await.unwrap().recovery, "Disabled");
    }

    #[tokio::test]
    async fn an_account_with_a_backup_is_sent_to_its_recovery_key() {
        let (_server, loom) = fresh_account(true).await;
        assert_eq!(
            loom.setup_recovery(None).await.unwrap(),
            crate::RecoverySetup::Exists
        );
        // Sent to a key it already has, the account keeps no new keys.
        let after = loom.e2ee_status().await.unwrap();
        assert!(!after.has_identity && !after.cross_signing_complete && !after.device_verified);
    }
}

/// Verifying someone else in the chat with them (#257).
#[cfg(all(test, not(target_family = "wasm")))]
mod person_verification_tests {
    use super::recovery_tests::fresh_account;
    use matrix_sdk::{
        ruma::{MilliSecondsSinceUnixEpoch, device_id, user_id},
        test_utils::mocks::MatrixMockServer,
    };
    use serde_json::json;
    use wiremock::{
        Mock, ResponseTemplate,
        matchers::{method, path_regex},
    };

    const DM: &str = "!dm:loom.test";

    fn member(user: &str) -> serde_json::Value {
        json!({
            "type": "m.room.member", "state_key": user, "sender": user, "room_id": DM,
            "event_id": format!("$member-{user}"), "origin_server_ts": 1,
            "content": {"membership": "join"},
        })
    }

    fn membership(user: &str, membership: &str) -> serde_json::Value {
        json!({
            "type": "m.room.member", "state_key": user, "sender": user, "room_id": DM,
            "event_id": format!("$member-{membership}-{user}"), "origin_server_ts": 1,
            "content": {"membership": membership},
        })
    }

    /// What the server answers when asked who is in the chat. A lower
    /// `priority` answers before one mounted earlier.
    async fn members_are(server: &MatrixMockServer, priority: u8, members: &[(&str, &str)]) {
        let chunk: Vec<_> = members
            .iter()
            .map(|(user, state)| membership(user, state))
            .collect();
        Mock::given(method("GET"))
            .and(path_regex(r"/_matrix/client/v3/rooms/[^/]+/members$"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({"chunk": chunk})))
            .with_priority(priority)
            .mount(server.server())
            .await;
    }

    /// Dev signs in with cross-signing keys, and Mira's device learns of
    /// his: the SDK ignores a request from a device it has not seen.
    async fn dev_with_keys(
        server: &MatrixMockServer,
        loom: &crate::LoomClient,
    ) -> matrix_sdk::Client {
        let dev = server
            .client_builder_for_crypto_end_to_end(
                user_id!("@dev:loom.test"),
                device_id!("DEVDEVICE"),
            )
            .build()
            .await;
        dev.encryption()
            .bootstrap_cross_signing(None)
            .await
            .unwrap();
        server.mock_sync().ok_and_run(&dev, |_| {}).await;
        let trust = loom.user_trust("@dev:loom.test").await.unwrap();
        assert_eq!(
            trust,
            super::UserTrust {
                verified: false,
                can_verify: true
            }
        );
        dev
    }

    /// Mira's chat with Dev gets `timeline` on her next sync.
    async fn sync_dm(
        server: &MatrixMockServer,
        loom: &crate::LoomClient,
        timeline: serde_json::Value,
    ) {
        sync_dm_to(server, loom, "s1", timeline).await;
    }

    /// The same, as the sync that ends at `batch`: the SDK skips a response
    /// that ends where the last one did.
    async fn sync_dm_to(
        server: &MatrixMockServer,
        loom: &crate::LoomClient,
        batch: &str,
        timeline: serde_json::Value,
    ) {
        sync_chat(server, &loom.client, batch, timeline).await;
        // As the loop would have it, with the lock's own question answered.
        loom.members.lost();
        loom.note_synced();
        let room = loom.room(DM).unwrap();
        loom.members.check(&room, 200).await.unwrap();
    }

    /// The chat as either of them gets it.
    async fn sync_chat(
        server: &MatrixMockServer,
        client: &matrix_sdk::Client,
        batch: &str,
        timeline: serde_json::Value,
    ) {
        members_are(
            server,
            5,
            &[("@mira:loom.test", "join"), ("@dev:loom.test", "join")],
        )
        .await;
        let _sync = server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({
                    "next_batch": batch,
                    // Enough one-time keys, so no sync stops to make more.
                    "device_one_time_keys_count": {"signed_curve25519": 50},
                    "account_data": {"events": [
                        {"type": "m.direct", "content": {"@dev:loom.test": [DM]}},
                    ]},
                    "rooms": {"join": {DM: {
                        "summary": {"m.joined_member_count": 2}, "state": {"events": [member("@mira:loom.test"), member("@dev:loom.test")]},
                        "timeline": {"events": timeline},
                    }}},
                }),
            )
            .mount_as_scoped()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        // Opening the chat has asked who is in it.
        let id = matrix_sdk::ruma::RoomId::parse(DM).unwrap();
        let room = client.get_room(&id).unwrap();
        room.sync_members().await.unwrap();
    }

    /// Delivers what each of them sent to the chat to the other, sync after
    /// sync, until neither has more to send. `seen` counts the requests the
    /// server has had; the first event sent is the flow's, `$flow`.
    async fn deliver(
        server: &MatrixMockServer,
        loom: &crate::LoomClient,
        dev: &matrix_sdk::Client,
        seen: &mut usize,
    ) {
        let hers = format!("Bearer {}", loom.client.access_token().unwrap());
        let mut quiet = 0;
        while quiet < 2 {
            let all = server.server().received_requests().await.unwrap();
            let (mut for_her, mut for_him) = (vec![], vec![]);
            for (n, sent) in all.iter().enumerate().skip(*seen) {
                let path: Vec<&str> = sent.url.path().split('/').collect();
                if sent.method.as_str() != "PUT" || path.len() < 3 || path[path.len() - 3] != "send"
                {
                    continue;
                }
                let from_her = sent.headers["authorization"].to_str().unwrap() == hers;
                let first = sent.url.path().contains("m.room.message");
                let event = json!({
                    "type": path[path.len() - 2], "room_id": DM,
                    "sender": if from_her { "@mira:loom.test" } else { "@dev:loom.test" },
                    "event_id": if first { "$flow".to_owned() } else { format!("$sent{n}") },
                    "origin_server_ts": MilliSecondsSinceUnixEpoch::now(),
                    "content": sent.body_json::<serde_json::Value>().unwrap(),
                });
                if from_her { &mut for_him } else { &mut for_her }.push(event);
            }
            quiet = if for_her.is_empty() && for_him.is_empty() {
                quiet + 1
            } else {
                0
            };
            *seen = all.len();
            // Each sync also sends what the SDK queued in answer to the last.
            sync_chat(server, &loom.client, &format!("h{seen}"), json!(for_her)).await;
            sync_chat(server, dev, &format!("d{seen}"), json!(for_him)).await;
        }
    }

    /// Mira asks Dev to verify and both get as far as the emoji. Returns
    /// the flow, Dev's side of the compare and the requests the server has
    /// had.
    async fn emoji_on_both(
        server: &MatrixMockServer,
        loom: &crate::LoomClient,
        dev: &matrix_sdk::Client,
    ) -> (
        String,
        matrix_sdk::encryption::verification::SasVerification,
        usize,
    ) {
        use matrix_sdk::encryption::verification::VerificationRequestState as State;
        let mira = loom.client.user_id().unwrap();
        let his = dev.encryption();
        // Her sync uploads her device's keys, if nothing has yet; he
        // ignores a request from a device he has not seen.
        sync_dm(server, loom, json!([])).await;
        his.request_user_identity(mira).await.unwrap();
        sync_chat(server, dev, "d0", json!([])).await;
        sends_as(server, "$flow").await;
        // The mock server counts one one-time key per device, so every sync
        // here would stop to make fifty more. Their device keys are up
        // already.
        Mock::given(method("POST"))
            .and(path_regex(r"/keys/upload"))
            .respond_with(
                ResponseTemplate::new(200)
                    .set_body_json(json!({"one_time_key_counts": {"signed_curve25519": 50}})),
            )
            .with_priority(1)
            .mount(server.server())
            .await;
        let mut seen = server.server().received_requests().await.unwrap().len();

        let flow = loom
            .request_user_verification("@dev:loom.test")
            .await
            .unwrap();
        deliver(server, loom, dev, &mut seen).await;
        let asked = his.get_verification_request(mira, &flow).await.unwrap();
        asked.accept().await.unwrap();
        deliver(server, loom, dev, &mut seen).await;
        assert_eq!(loom.sas_state(&flow).await.unwrap().0, "ready");
        loom.advance_sas(&flow, super::SasAction::Start)
            .await
            .unwrap();
        deliver(server, loom, dev, &mut seen).await;
        let State::Transitioned { verification } = asked.state() else {
            panic!("Dev has no compare: {:?}", asked.state());
        };
        let sas = verification.sas().unwrap();
        sas.accept().await.unwrap();
        deliver(server, loom, dev, &mut seen).await;
        let (state, _, emoji) = loom.sas_state(&flow).await.unwrap();
        assert_eq!((state, emoji.len()), ("sas", 7));
        (flow, sas, seen)
    }

    #[tokio::test]
    async fn a_compare_that_succeeded_reads_done_after_the_sdk_forgets_it() {
        let (server, loom) = fresh_account(false).await;
        loom.setup_recovery(None).await.unwrap();
        let dev = dev_with_keys(&server, &loom).await;
        let (flow, sas, mut seen) = emoji_on_both(&server, &loom, &dev).await;
        assert!(!loom.user_trust("@dev:loom.test").await.unwrap().verified);
        loom.advance_sas(&flow, super::SasAction::ConfirmMatch)
            .await
            .unwrap();
        sas.confirm().await.unwrap();
        deliver(&server, &loom, &dev, &mut seen).await;

        // Ended and forgotten, it still reads as the success it was.
        let dev_id = dev.user_id().unwrap();
        let enc = loom.client.encryption();
        assert!(enc.get_verification_request(dev_id, &flow).await.is_none());
        assert_eq!(loom.sas_state(&flow).await.unwrap().0, "done");
        enc.request_user_identity(dev_id).await.unwrap();
        assert!(loom.user_trust("@dev:loom.test").await.unwrap().verified);
    }

    #[tokio::test]
    async fn their_word_that_it_is_done_is_not_a_compare() {
        // Dev is verified already, so the trust a success would leave is
        // there before the flow starts.
        let (server, loom) = fresh_account(false).await;
        loom.setup_recovery(None).await.unwrap();
        let dev = dev_with_keys(&server, &loom).await;
        let dev_id = dev.user_id().unwrap();
        let enc = loom.client.encryption();
        let his = enc.get_user_identity(dev_id).await.unwrap().unwrap();
        his.verify().await.unwrap();
        enc.request_user_identity(dev_id).await.unwrap();
        assert!(loom.user_trust("@dev:loom.test").await.unwrap().verified);
        let (flow, _sas, _seen) = emoji_on_both(&server, &loom, &dev).await;

        // With the emoji up and nothing confirmed, his app says "done".
        let said = json!([{
            "type": "m.key.verification.done", "sender": "@dev:loom.test",
            "event_id": "$said", "origin_server_ts": MilliSecondsSinceUnixEpoch::now(),
            "content": {"m.relates_to": {"rel_type": "m.reference", "event_id": flow}},
        }]);
        sync_dm_to(&server, &loom, "said", said).await;
        use matrix_sdk::encryption::verification::VerificationRequestState as State;
        let req = enc.get_verification_request(dev_id, &flow).await.unwrap();
        assert!(matches!(req.state(), State::Done));
        assert_eq!(loom.sas_state(&flow).await.unwrap().0, "confirming");
        // The SDK forgets the request; no compare ever succeeded.
        sync_dm_to(&server, &loom, "after", json!([])).await;
        assert!(enc.get_verification_request(dev_id, &flow).await.is_none());
        assert_eq!(loom.sas_state(&flow).await.unwrap().0, "cancelled");
    }

    #[tokio::test]
    async fn a_compare_that_left_the_person_unverified_is_not_done() {
        // Mira has no keys of her own to sign Dev with: the emoji match and
        // the compare ends well, but it cannot verify him.
        let (server, loom) = fresh_account(false).await;
        let dev = server
            .client_builder_for_crypto_end_to_end(
                user_id!("@dev:loom.test"),
                device_id!("DEVDEVICE"),
            )
            .build()
            .await;
        dev.encryption()
            .bootstrap_cross_signing(None)
            .await
            .unwrap();
        server.mock_sync().ok_and_run(&dev, |_| {}).await;
        let dev_id = dev.user_id().unwrap();
        let enc = loom.client.encryption();
        enc.request_user_identity(dev_id).await.unwrap();
        let (flow, sas, mut seen) = emoji_on_both(&server, &loom, &dev).await;
        loom.advance_sas(&flow, super::SasAction::ConfirmMatch)
            .await
            .unwrap();
        sas.confirm().await.unwrap();
        deliver(&server, &loom, &dev, &mut seen).await;
        assert!(sas.is_done());
        assert!(!loom.user_trust("@dev:loom.test").await.unwrap().verified);

        // Not done while the trust could still arrive, nor once it has not.
        assert_ne!(loom.sas_state(&flow).await.unwrap().0, "done");
        for end in loom.verification_ends.lock().unwrap().values_mut() {
            if let Some(super::FlowEnd::Compared(at)) = end {
                *at -= super::TRUST_WAIT;
            }
        }
        assert_eq!(loom.sas_state(&flow).await.unwrap().0, "cancelled");
        assert_eq!(loom.sas_state(&flow).await.unwrap().0, "cancelled");
    }

    /// The chat is unencrypted, both are in it, and the server names the
    /// next event sent to it `event_id`.
    async fn sends_as(server: &MatrixMockServer, event_id: &str) {
        let routes = [
            (
                "GET",
                r"/rooms/[^/]+/state/m\.room\.encryption",
                404,
                json!({"errcode": "M_NOT_FOUND", "error": "none"}),
            ),
            (
                "GET",
                r"/rooms/[^/]+/members",
                200,
                json!({"chunk": [member("@mira:loom.test"), member("@dev:loom.test")]}),
            ),
            (
                "PUT",
                r"/rooms/[^/]+/send/",
                200,
                json!({"event_id": event_id}),
            ),
        ];
        for (verb, path, code, body) in routes {
            Mock::given(method(verb))
                .and(path_regex(path))
                .respond_with(ResponseTemplate::new(code).set_body_json(body))
                .mount(server.server())
                .await;
        }
    }

    /// Dev asks Mira to verify, just now.
    fn request(event_id: &str) -> serde_json::Value {
        json!([{
            "type": "m.room.message", "sender": "@dev:loom.test", "event_id": event_id,
            "origin_server_ts": MilliSecondsSinceUnixEpoch::now(),
            "content": {
                "msgtype": "m.key.verification.request",
                "body": "Dev is requesting to verify your key.",
                "from_device": "DEVDEVICE", "methods": ["m.sas.v1"],
                "to": "@mira:loom.test",
            },
        }])
    }

    #[tokio::test]
    async fn a_request_in_the_chat_prompts_under_its_event_id_and_sender() {
        let (server, loom) = fresh_account(false).await;
        loom.setup_recovery(None).await.unwrap();
        let _dev = dev_with_keys(&server, &loom).await;
        assert_eq!(loom.incoming_verification().await, None);

        sync_dm(&server, &loom, request("$ask")).await;
        assert_eq!(loom.incoming_verification().await.as_deref(), Some("$ask"));
        let (peer, _name) = loom.verification_peer("$ask").await.unwrap();
        assert_eq!(peer, "@dev:loom.test");
        assert_eq!(loom.sas_state("$ask").await.unwrap().0, "incoming");

        sends_as(&server, "$cancel").await;
        // Declined, it stops prompting and reads as cancelled.
        loom.advance_sas("$ask", super::SasAction::Cancel)
            .await
            .unwrap();
        assert_eq!(loom.incoming_verification().await, None);
        assert_eq!(loom.sas_state("$ask").await.unwrap().0, "cancelled");
    }

    #[tokio::test]
    async fn a_flow_that_ended_unseen_never_reads_as_done() {
        // Mira's device is verified and she has verified Dev already, so
        // trust alone would call any forgotten flow a success.
        let (server, loom) = fresh_account(false).await;
        loom.setup_recovery(None).await.unwrap();
        let dev = dev_with_keys(&server, &loom).await;
        let enc = loom.client.encryption();
        let his = enc
            .get_user_identity(dev.user_id().unwrap())
            .await
            .unwrap()
            .unwrap();
        his.verify().await.unwrap();
        enc.request_user_identity(dev.user_id().unwrap())
            .await
            .unwrap();
        assert!(loom.user_trust("@dev:loom.test").await.unwrap().verified);
        assert!(loom.e2ee_status().await.unwrap().device_verified);

        // Dev asks again and Mira declines; the SDK forgets the request on
        // the next sync.
        sync_dm(&server, &loom, request("$ask")).await;
        assert_eq!(loom.sas_state("$ask").await.unwrap().0, "incoming");
        sends_as(&server, "$cancel").await;
        loom.advance_sas("$ask", super::SasAction::Cancel)
            .await
            .unwrap();
        sync_dm_to(&server, &loom, "s2", json!([])).await;
        assert!(
            enc.get_verification_request(dev.user_id().unwrap(), "$ask")
                .await
                .is_none()
        );
        assert_eq!(loom.sas_state("$ask").await.unwrap().0, "cancelled");
    }

    #[tokio::test]
    async fn a_flow_this_device_never_saw_is_not_a_verified_device() {
        let (_server, loom) = fresh_account(false).await;
        loom.setup_recovery(None).await.unwrap();
        assert!(loom.e2ee_status().await.unwrap().device_verified);
        assert_eq!(loom.sas_state("$never").await.unwrap().0, "cancelled");
    }

    #[tokio::test]
    async fn a_request_from_someone_in_a_shared_room_does_not_prompt() {
        // Dev and Mira share a room that is not her chat with him.
        let (server, loom) = fresh_account(false).await;
        loom.setup_recovery(None).await.unwrap();
        let dev = dev_with_keys(&server, &loom).await;
        let _sync = server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({
                    "next_batch": "s1",
                    "rooms": {"join": {DM: {
                        "state": {"events": [member("@mira:loom.test"), member("@dev:loom.test")]},
                        "timeline": {"events": request("$ask")},
                    }}},
                }),
            )
            .mount_as_scoped()
            .await;
        loom.client.sync_once(Default::default()).await.unwrap();
        // The SDK has the request; Loom does not prompt for it.
        let enc = loom.client.encryption();
        assert!(
            enc.get_verification_request(dev.user_id().unwrap(), "$ask")
                .await
                .is_some()
        );
        assert_eq!(loom.incoming_verification().await, None);
        assert!(loom.verification_peer("$ask").await.is_none());
    }

    #[tokio::test]
    async fn someone_without_a_name_is_shown_by_their_whole_id() {
        let (server, loom) = fresh_account(false).await;
        loom.setup_recovery(None).await.unwrap();
        let _dev = dev_with_keys(&server, &loom).await;
        sync_dm(&server, &loom, request("$ask")).await;
        // No display name: the server part is never dropped, so the same
        // name on another server cannot pass for him.
        assert_eq!(
            loom.verification_peer("$ask").await.unwrap(),
            ("@dev:loom.test".to_owned(), "@dev:loom.test".to_owned())
        );
        // Nor is a name that cannot be seen one, or one that turns the
        // words around it.
        let rename = |id: &str, name: &str| {
            json!([{"type": "m.room.member", "state_key": "@dev:loom.test",
                "sender": "@dev:loom.test", "event_id": id, "origin_server_ts": 50,
                "content": {"membership": "join", "displayname": name}}])
        };
        sync_dm_to(&server, &loom, "s2", rename("$blank", "\u{3164}")).await;
        assert_eq!(
            loom.verification_peer("$ask").await.unwrap().1,
            "@dev:loom.test"
        );
        sync_dm_to(
            &server,
            &loom,
            "s3",
            rename("$turned", "De\u{202e}v\u{200b}on"),
        )
        .await;
        assert_eq!(loom.verification_peer("$ask").await.unwrap().1, "Devon");
        // The lock's card says it the same way.
        let him = loom.room_trust(DM).await.unwrap().people.remove(0);
        assert_eq!(him.name.as_deref(), Some("Devon"));
        // Nor is another's ID a name for him.
        sync_dm_to(&server, &loom, "s4", rename("$other", "@mira:loom.test")).await;
        assert_eq!(
            loom.verification_peer("$ask").await.unwrap().1,
            "@dev:loom.test"
        );
        let him = loom.room_trust(DM).await.unwrap().people.remove(0);
        assert_eq!(him.name, None);
    }

    #[tokio::test]
    async fn a_device_that_cannot_sign_people_is_not_asked() {
        // No recovery set up, so no user-signing key: comparing emoji would
        // end "done" with nobody verified.
        let (server, loom) = fresh_account(false).await;
        let dev = server
            .client_builder_for_crypto_end_to_end(
                user_id!("@dev:loom.test"),
                device_id!("DEVDEVICE"),
            )
            .build()
            .await;
        server.mock_sync().ok_and_run(&dev, |_| {}).await;
        let known = loom
            .client
            .encryption()
            .request_user_identity(dev.user_id().unwrap())
            .await;
        assert!(known.is_ok());
        sync_dm(&server, &loom, request("$ask")).await;
        // The SDK has the request; Loom does not prompt for it.
        let enc = loom.client.encryption();
        assert!(
            enc.get_verification_request(dev.user_id().unwrap(), "$ask")
                .await
                .is_some()
        );
        assert_eq!(loom.incoming_verification().await, None);
        assert!(loom.verification_peer("$ask").await.is_none());
    }

    #[tokio::test]
    async fn someone_with_keys_can_be_asked_in_the_chat_with_them() {
        let (server, loom) = fresh_account(false).await;
        loom.setup_recovery(None).await.unwrap();
        // Before Dev has keys there is nothing to compare.
        let none = super::UserTrust {
            verified: false,
            can_verify: false,
        };
        assert_eq!(loom.user_trust("@dev:loom.test").await.unwrap(), none);
        assert!(
            loom.request_user_verification("@dev:loom.test")
                .await
                .is_err()
        );

        let _dev = dev_with_keys(&server, &loom).await;
        // Never this account itself.
        assert!(!loom.user_trust("@mira:loom.test").await.unwrap().can_verify);
        assert!(
            loom.request_user_verification("@mira:loom.test")
                .await
                .is_err()
        );

        sync_dm(&server, &loom, json!([])).await;
        sends_as(&server, "$flow").await;
        let flow = loom
            .request_user_verification("@dev:loom.test")
            .await
            .unwrap();
        assert_eq!(flow, "$flow");
        let (peer, _name) = loom.verification_peer(&flow).await.unwrap();
        assert_eq!(peer, "@dev:loom.test");
        assert_eq!(loom.sas_state(&flow).await.unwrap().0, "requested");
        // A request this device sent is not one waiting for its answer.
        assert_eq!(loom.incoming_verification().await, None);
    }

    #[tokio::test]
    async fn a_changed_identity_stops_being_verified_at_once() {
        let (server, loom) = fresh_account(false).await;
        loom.setup_recovery(None).await.unwrap();
        let dev = dev_with_keys(&server, &loom).await;
        sync_dm(&server, &loom, json!([])).await;
        let dev_id = dev.user_id().unwrap();
        let enc = loom.client.encryption();

        // Unverified: listed, and nothing more is claimed for him.
        let trust = loom.room_trust(DM).await.unwrap();
        assert!(trust.complete);
        assert_eq!(trust.people.len(), 1);
        let him = &trust.people[0];
        assert_eq!(him.user_id, "@dev:loom.test");
        assert!(!him.verified && !him.changed && him.can_verify);
        assert!(him.identity_key.is_some());
        assert!(trust.device_id.is_some() && trust.device_key.is_some());

        let changes = std::sync::Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let seen = changes.clone();
        loom.subscribe_trust(move || {
            seen.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            true
        })
        .await
        .unwrap();

        let his = enc.get_user_identity(dev_id).await.unwrap().unwrap();
        his.verify().await.unwrap();
        enc.request_user_identity(dev_id).await.unwrap();
        let him = loom.room_trust(DM).await.unwrap().people.remove(0);
        assert!(him.verified && !him.changed);
        let key = him.identity_key.clone();

        // Dev's identity is replaced. The next thing Mira's device learns
        // of it takes the verified state away and says why.
        let before = changes.load(std::sync::atomic::Ordering::SeqCst);
        let reset = dev.encryption().reset_cross_signing().await.unwrap();
        assert!(reset.is_none(), "the server asked for more to reset");
        enc.request_user_identity(dev_id).await.unwrap();
        let him = loom.room_trust(DM).await.unwrap().people.remove(0);
        assert!(!him.verified, "a new identity is not the one compared");
        assert!(him.changed);
        assert_ne!(him.identity_key, key);
        assert!(!loom.user_trust("@dev:loom.test").await.unwrap().verified);
        for _ in 0..50 {
            if changes.load(std::sync::atomic::Ordering::SeqCst) > before {
                break;
            }
            tokio::time::sleep(std::time::Duration::from_millis(20)).await;
        }
        assert!(changes.load(std::sync::atomic::Ordering::SeqCst) > before);
    }

    /// Waits for `count` to pass `before`.
    async fn passes(count: &std::sync::atomic::AtomicUsize, before: usize) -> bool {
        for _ in 0..100 {
            if count.load(std::sync::atomic::Ordering::SeqCst) > before {
                return true;
            }
            tokio::time::sleep(std::time::Duration::from_millis(20)).await;
        }
        false
    }

    #[tokio::test]
    /// #414: the SDK sends a room's keys to invited people, so an invited
    /// stranger ends "everyone here is verified" before they join, and the
    /// membership event alone asks the lock to look again.
    async fn an_invited_person_counts_before_they_join() {
        let (server, loom) = fresh_account(false).await;
        loom.setup_recovery(None).await.unwrap();
        let dev = dev_with_keys(&server, &loom).await;
        sync_dm(&server, &loom, json!([])).await;
        let dev_id = dev.user_id().unwrap();
        let enc = loom.client.encryption();
        let his = enc.get_user_identity(dev_id).await.unwrap().unwrap();
        his.verify().await.unwrap();
        enc.request_user_identity(dev_id).await.unwrap();
        let trust = loom.room_trust(DM).await.unwrap();
        assert!(trust.complete);
        assert_eq!(trust.people.len(), 1);
        assert!(trust.people[0].verified && !trust.people[0].unsigned_devices);
        assert!(!trust.own_unsigned_devices);

        let changes = std::sync::Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let seen = changes.clone();
        loom.subscribe_trust(move || {
            seen.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            true
        })
        .await
        .unwrap();
        // Listening is itself reported, for whoever read before it began.
        assert!(passes(&changes, 0).await);
        let before = changes.load(std::sync::atomic::Ordering::SeqCst);

        sync_dm_to(
            &server,
            &loom,
            "s2",
            json!([{
                "type": "m.room.member", "state_key": "@zed:loom.test", "sender": "@dev:loom.test",
                "event_id": "$invite", "origin_server_ts": 2,
                "content": {"membership": "invite"},
            }]),
        )
        .await;
        assert!(passes(&changes, before).await, "an invite asks again");
        let trust = loom.room_trust(DM).await.unwrap();
        let people: Vec<_> = trust
            .people
            .iter()
            .map(|p| (p.user_id.as_str(), p.verified))
            .collect();
        assert_eq!(
            people,
            [("@dev:loom.test", true), ("@zed:loom.test", false)]
        );
    }

    #[tokio::test]
    /// #414: verifying someone is about their identity. A device their
    /// homeserver lists that the identity has not signed still gets the
    /// room's keys, so it is reported and the lock cannot call the chat
    /// verified.
    async fn an_unsigned_device_of_a_verified_person_is_reported() {
        let (server, loom) = fresh_account(false).await;
        loom.setup_recovery(None).await.unwrap();
        let dev = dev_with_keys(&server, &loom).await;
        sync_dm(&server, &loom, json!([])).await;
        let dev_id = dev.user_id().unwrap();
        let enc = loom.client.encryption();
        let his = enc.get_user_identity(dev_id).await.unwrap().unwrap();
        his.verify().await.unwrap();
        enc.request_user_identity(dev_id).await.unwrap();
        let him = loom.room_trust(DM).await.unwrap().people.remove(0);
        assert!(him.verified && !him.unsigned_devices);

        let changes = std::sync::Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let seen = changes.clone();
        loom.subscribe_trust(move || {
            seen.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            true
        })
        .await
        .unwrap();
        assert!(passes(&changes, 0).await);
        let before = changes.load(std::sync::atomic::Ordering::SeqCst);

        // A second device signs in as Dev and is never cross-signed.
        let other = server
            .client_builder_for_crypto_end_to_end(dev_id, device_id!("DEVOTHER"))
            .build()
            .await;
        server.mock_sync().ok_and_run(&other, |_| {}).await;
        enc.request_user_identity(dev_id).await.unwrap();
        assert!(passes(&changes, before).await, "a new device asks again");
        let him = loom.room_trust(DM).await.unwrap().people.remove(0);
        assert!(him.verified, "his identity is the one compared");
        assert!(him.unsigned_devices);
    }

    fn encryption() -> serde_json::Value {
        json!({
            "type": "m.room.encryption", "state_key": "", "sender": "@dev:loom.test",
            "event_id": "$encryption", "origin_server_ts": 1,
            "content": {"algorithm": "m.megolm.v1.aes-sha2"},
        })
    }

    /// The chat, encrypted, once `joined` more people are in it and
    /// `invited` more have been asked.
    async fn sync_crowd(
        server: &MatrixMockServer,
        loom: &crate::LoomClient,
        batch: &str,
        joined: u64,
        invited: u64,
    ) {
        let mut state = vec![
            member("@mira:loom.test"),
            member("@dev:loom.test"),
            encryption(),
        ];
        state.extend((0..joined).map(|n| member(&format!("@crowd{n}:far.test"))));
        state.extend((0..invited).map(|n| {
            json!({
                "type": "m.room.member", "state_key": format!("@asked{n}:far.test"),
                "sender": "@crowd0:far.test", "event_id": format!("$asked{n}"),
                "origin_server_ts": 2, "content": {"membership": "invite"},
            })
        }));
        let _sync = server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({
                    "next_batch": batch,
                    "device_one_time_keys_count": {"signed_curve25519": 50},
                    "rooms": {"join": {DM: {
                        "summary": {"m.joined_member_count": 2 + joined,
                            "m.invited_member_count": invited},
                        "state": {"events": state},
                    }}},
                }),
            )
            .mount_as_scoped()
            .await;
        loom.sync_now().await;
    }

    /// Mira has verified Dev in their chat, which is encrypted.
    async fn verified_dm() -> (MatrixMockServer, crate::LoomClient, matrix_sdk::Client) {
        let (server, loom) = fresh_account(false).await;
        loom.setup_recovery(None).await.unwrap();
        let dev = dev_with_keys(&server, &loom).await;
        sync_dm(&server, &loom, json!([])).await;
        let enc = loom.client.encryption();
        let his = enc
            .get_user_identity(dev.user_id().unwrap())
            .await
            .unwrap()
            .unwrap();
        his.verify().await.unwrap();
        enc.request_user_identity(dev.user_id().unwrap())
            .await
            .unwrap();
        sync_room(
            &server,
            &loom,
            "sealed",
            json!({"state": {"events": [encryption()]}}),
        )
        .await;
        (server, loom, dev)
    }

    /// Dev's identity is replaced, and Mira's device learns of it.
    async fn replace_identity(loom: &crate::LoomClient, dev: &matrix_sdk::Client) {
        let reset = dev.encryption().reset_cross_signing().await.unwrap();
        assert!(reset.is_none(), "the server asked for more to reset");
        loom.client
            .encryption()
            .request_user_identity(dev.user_id().unwrap())
            .await
            .unwrap();
    }

    #[tokio::test]
    /// #414: anyone who can invite could fill a room with invitations. That
    /// may leave the list of people unfinished; it never hides that someone
    /// verified has a different identity now.
    async fn a_crowd_of_invitations_does_not_hide_a_changed_identity() {
        let (server, loom, dev) = verified_dm().await;
        sync_crowd(&server, &loom, "s2", 0, super::TRUST_ROSTER + 1).await;
        // Too many invitations to go through: the people who have joined
        // are still listed, and the list says it is not everyone.
        let trust = loom.room_trust(DM).await.unwrap();
        assert!(!trust.complete);
        let people: Vec<_> = trust
            .people
            .iter()
            .map(|p| (p.user_id.as_str(), p.verified, p.changed))
            .collect();
        assert_eq!(people, [("@dev:loom.test", true, false)]);

        replace_identity(&loom, &dev).await;
        let trust = loom.room_trust(DM).await.unwrap();
        assert!(!trust.complete);
        let people: Vec<_> = trust
            .people
            .iter()
            .map(|p| (p.user_id.as_str(), p.verified, p.changed))
            .collect();
        assert_eq!(people, [("@dev:loom.test", false, true)]);
    }

    #[tokio::test]
    /// #414: a room too large to list is still gone through for anyone
    /// verified whose identity changed, among the joined and the invited.
    async fn a_crowd_of_members_does_not_hide_a_changed_identity() {
        let (server, loom, dev) = verified_dm().await;
        replace_identity(&loom, &dev).await;
        sync_crowd(&server, &loom, "s2", super::TRUST_ROSTER, 3).await;
        let trust = loom.room_trust(DM).await.unwrap();
        assert!(!trust.complete);
        let changed: Vec<_> = trust
            .people
            .iter()
            .filter(|p| p.changed)
            .map(|p| p.user_id.as_str())
            .collect();
        assert_eq!(changed, ["@dev:loom.test"]);
        // The invited are few enough to list beside him.
        assert_eq!(trust.people.len(), 4);
    }

    #[tokio::test]
    /// #414: nobody reads as verified from a device whose own account has
    /// no identity it has checked, and that device counts as unsigned.
    async fn a_device_that_is_not_verified_itself_verifies_nobody() {
        let (server, loom) = fresh_account(false).await;
        let dev = server
            .client_builder_for_crypto_end_to_end(
                user_id!("@dev:loom.test"),
                device_id!("DEVDEVICE"),
            )
            .build()
            .await;
        dev.encryption()
            .bootstrap_cross_signing(None)
            .await
            .unwrap();
        server.mock_sync().ok_and_run(&dev, |_| {}).await;
        sync_dm(&server, &loom, json!([])).await;
        let trust = loom.room_trust(DM).await.unwrap();
        assert!(trust.own_unsigned_devices);
        assert_eq!(trust.people.len(), 1);
        assert!(!trust.people[0].verified && !trust.people[0].can_verify);
    }

    /// What the lock is told once the server has said who is here.
    async fn settled(loom: &crate::LoomClient) -> super::RoomTrust {
        for _ in 0..500 {
            let trust = loom.room_trust(DM).await.unwrap();
            if trust.complete {
                return trust;
            }
            tokio::time::sleep(std::time::Duration::from_millis(20)).await;
        }
        panic!("the list of people was never finished");
    }

    /// One sync of the chat as `room` gives it.
    async fn sync_room(
        server: &MatrixMockServer,
        loom: &crate::LoomClient,
        batch: &str,
        room: serde_json::Value,
    ) {
        let _sync = server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({
                    "next_batch": batch,
                    "device_one_time_keys_count": {"signed_curve25519": 50},
                    "rooms": {"join": {DM: room}},
                }),
            )
            .mount_as_scoped()
            .await;
        loom.sync_now().await;
    }

    #[tokio::test]
    /// #414: a sync that skips part of the timeline can skip someone
    /// leaving and someone else joining, and the count stays the same. The
    /// SDK marks the members as not known then; the list is asked for again
    /// before anyone is called verified, and the lock is told to look.
    async fn a_gap_in_the_timeline_asks_who_is_here_again() {
        let (server, loom, _dev) = verified_dm().await;
        let trust = settled(&loom).await;
        assert!(trust.people[0].verified);

        let changes = std::sync::Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let seen = changes.clone();
        loom.subscribe_trust(move || {
            seen.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            true
        })
        .await
        .unwrap();
        assert!(passes(&changes, 0).await);
        let before = changes.load(std::sync::atomic::Ordering::SeqCst);

        // In the gap Dev left and a stranger joined: still two people.
        members_are(
            &server,
            1,
            &[
                ("@mira:loom.test", "join"),
                ("@dev:loom.test", "leave"),
                ("@zed:far.test", "join"),
            ],
        )
        .await;
        sync_room(
            &server,
            &loom,
            "s2",
            json!({
                "summary": {"m.joined_member_count": 2},
                "timeline": {"limited": true, "prev_batch": "gap", "events": []},
            }),
        )
        .await;
        assert!(passes(&changes, before).await, "a gap asks again");
        let trust = settled(&loom).await;
        let people: Vec<_> = trust
            .people
            .iter()
            .map(|p| (p.user_id.as_str(), p.verified))
            .collect();
        assert_eq!(people, [("@zed:far.test", false)]);
        assert!(trust.complete);
    }

    #[tokio::test]
    /// #414: when the members cannot be asked for again, what the store
    /// holds may be out of date, so the list is not called complete.
    async fn members_that_cannot_be_fetched_leave_the_list_unfinished() {
        let (server, loom, _dev) = verified_dm().await;
        assert!(loom.room_trust(DM).await.unwrap().complete);
        Mock::given(method("GET"))
            .and(path_regex(r"/_matrix/client/v3/rooms/[^/]+/members$"))
            .respond_with(
                ResponseTemplate::new(403)
                    .set_body_json(json!({"errcode": "M_FORBIDDEN", "error": "no"})),
            )
            .with_priority(1)
            .mount(server.server())
            .await;
        sync_room(
            &server,
            &loom,
            "s2",
            json!({
                "summary": {"m.joined_member_count": 2},
                "timeline": {"limited": true, "prev_batch": "gap", "events": []},
            }),
        )
        .await;
        let trust = loom.room_trust(DM).await.unwrap();
        assert!(!trust.complete);
        // Who it last knew of is still listed.
        assert_eq!(trust.people.len(), 1);
    }

    #[tokio::test]
    /// #414: a homeserver sends a room's member counts only with lazy
    /// loading, which Loom's sync does not ask for. With no counts, the
    /// members the server lists when asked are everyone.
    async fn a_room_with_no_member_counts_can_still_be_complete() {
        let (server, loom) = fresh_account(false).await;
        loom.setup_recovery(None).await.unwrap();
        let dev = dev_with_keys(&server, &loom).await;
        members_are(
            &server,
            5,
            &[("@mira:loom.test", "join"), ("@dev:loom.test", "join")],
        )
        .await;
        sync_room(
            &server,
            &loom,
            "s1",
            json!({"state": {"events": [
                member("@mira:loom.test"), member("@dev:loom.test"), encryption(),
            ]}}),
        )
        .await;
        let room = loom.room(DM).unwrap();
        assert_eq!(room.joined_members_count(), 0, "the server sent a count");
        let enc = loom.client.encryption();
        let his = enc
            .get_user_identity(dev.user_id().unwrap())
            .await
            .unwrap()
            .unwrap();
        his.verify().await.unwrap();
        enc.request_user_identity(dev.user_id().unwrap())
            .await
            .unwrap();
        let trust = settled(&loom).await;
        assert!(trust.complete);
        assert_eq!(trust.people.len(), 1);
        assert!(trust.people[0].verified);
    }

    #[tokio::test]
    /// #414: while the server is asked who is here again, the lock has its
    /// weaker answer at once, a changed identity still shows, and the list
    /// arriving asks the lock to look again.
    async fn the_lock_does_not_wait_for_who_is_here() {
        let (server, loom, dev) = verified_dm().await;
        replace_identity(&loom, &dev).await;
        Mock::given(method("GET"))
            .and(path_regex(r"/_matrix/client/v3/rooms/[^/]+/members$"))
            .respond_with(
                ResponseTemplate::new(200)
                    .set_delay(std::time::Duration::from_secs(2))
                    .set_body_json(json!({"chunk": [
                        membership("@mira:loom.test", "join"), membership("@dev:loom.test", "join"),
                    ]})),
            )
            .with_priority(1)
            .mount(server.server())
            .await;
        sync_room(
            &server,
            &loom,
            "s2",
            json!({
                "summary": {"m.joined_member_count": 2},
                "timeline": {"limited": true, "prev_batch": "gap", "events": []},
            }),
        )
        .await;
        let changes = std::sync::Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let seen = changes.clone();
        loom.subscribe_trust(move || {
            seen.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            true
        })
        .await
        .unwrap();
        assert!(passes(&changes, 0).await);
        let before = changes.load(std::sync::atomic::Ordering::SeqCst);
        let trust =
            tokio::time::timeout(std::time::Duration::from_millis(1500), loom.room_trust(DM))
                .await
                .expect("the lock waited for the member list")
                .unwrap();
        assert!(!trust.complete);
        assert!(trust.people[0].changed);
        for _ in 0..3 {
            if changes.load(std::sync::atomic::Ordering::SeqCst) > before {
                break;
            }
            passes(&changes, before).await;
        }
        assert!(
            changes.load(std::sync::atomic::Ordering::SeqCst) > before,
            "the list arriving asks again"
        );
        assert!(settled(&loom).await.complete);
    }

    #[tokio::test]
    /// #414: the store remembers an earlier run's answer. Until this run has
    /// synced, and once its sync fails or has been silent too long, nothing
    /// of it reads as verified, and a changed identity still shows.
    async fn what_an_earlier_run_knew_is_not_verified() {
        let (server, loom, dev) = verified_dm().await;
        let trust = settled(&loom).await;
        assert!(trust.current && trust.people[0].verified);

        // The app starts again, offline, on the same store.
        let again = crate::LoomClient::new(loom.client.clone(), std::env::temp_dir());
        assert!(again.room(DM).unwrap().are_members_synced());
        let trust = again.room_trust(DM).await.unwrap();
        assert!(!trust.current && !trust.complete);
        assert_eq!(trust.people.len(), 1);

        let changes = std::sync::Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let seen = changes.clone();
        again
            .subscribe_trust(move || {
                seen.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
                true
            })
            .await
            .unwrap();
        assert!(passes(&changes, 0).await);
        let before = changes.load(std::sync::atomic::Ordering::SeqCst);
        sync_room(&server, &again, "again", json!({})).await;
        assert!(passes(&changes, before).await, "a first sync asks again");
        assert!(settled(&again).await.current);

        // A failed sync takes it away, and says so.
        let before = changes.load(std::sync::atomic::Ordering::SeqCst);
        again.fail();
        assert!(passes(&changes, before).await, "a failed sync asks again");
        let trust = again.room_trust(DM).await.unwrap();
        assert!(!trust.current && !trust.complete);
        // Failing again says nothing new.
        tokio::time::sleep(std::time::Duration::from_millis(100)).await;
        let before = changes.load(std::sync::atomic::Ordering::SeqCst);
        again.fail();
        tokio::time::sleep(std::time::Duration::from_millis(200)).await;
        assert_eq!(changes.load(std::sync::atomic::Ordering::SeqCst), before);

        // So does a device that slept through its long poll.
        sync_room(&server, &again, "more", json!({})).await;
        assert!(settled(&again).await.current);
        again.age(91_000);
        assert!(!again.room_trust(DM).await.unwrap().complete);

        replace_identity(&again, &dev).await;
        again.fail();
        let trust = again.room_trust(DM).await.unwrap();
        assert!(!trust.current && trust.people[0].changed);
        assert!(!trust.own_changed, "it is his identity that changed");
    }

    #[tokio::test]
    /// #414: the same through the loop the app runs.
    async fn the_sync_loop_says_when_it_is_current() {
        let (server, loom, _dev) = verified_dm().await;
        let again = crate::LoomClient::new(loom.client.clone(), std::env::temp_dir());
        let states = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let seen = states.clone();
        // No /sync is answered: the server is there and does not know it.
        again
            .start_sync(move |state| seen.lock().unwrap().push(state))
            .await
            .unwrap();
        for _ in 0..200 {
            if states.lock().unwrap().len() > 1 {
                break;
            }
            tokio::time::sleep(std::time::Duration::from_millis(20)).await;
        }
        assert!(states.lock().unwrap()[1].starts_with("error"));
        assert!(!again.room_trust(DM).await.unwrap().current);
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch": "loop", "device_one_time_keys_count": {"signed_curve25519": 50}}),
            )
            .mount()
            .await;
        assert!(settled(&again).await.current);
    }

    #[tokio::test]
    /// #414: an answer to `/members` can be older than the join a sync
    /// brought while it was on its way, and the SDK stores it over the join
    /// and calls the members synced. Whoever sends a message asks for one.
    async fn an_old_member_list_does_not_hide_a_newcomer() {
        let (server, loom) = fresh_account(false).await;
        loom.setup_recovery(None).await.unwrap();
        let dev = dev_with_keys(&server, &loom).await;
        // No counts, as a stock homeserver has it: only the list says.
        members_are(
            &server,
            5,
            &[
                ("@mira:loom.test", "join"),
                ("@dev:loom.test", "join"),
                ("@zed:far.test", "join"),
            ],
        )
        .await;
        let reached = std::sync::Arc::new(tokio::sync::Notify::new());
        let reaches = reached.clone();
        Mock::given(method("GET"))
            .and(path_regex(r"/_matrix/client/v3/rooms/[^/]+/members$"))
            .respond_with(move |_: &wiremock::Request| {
                reaches.notify_one();
                ResponseTemplate::new(200)
                    .set_delay(std::time::Duration::from_secs(2))
                    .set_body_json(json!({"chunk": [
                        membership("@mira:loom.test", "join"),
                        membership("@dev:loom.test", "join"),
                        membership("@zed:far.test", "leave"),
                    ]}))
            })
            .up_to_n_times(1)
            .with_priority(1)
            .mount(server.server())
            .await;
        sync_room(
            &server,
            &loom,
            "s1",
            json!({"state": {"events": [
                member("@mira:loom.test"), member("@dev:loom.test"), encryption(),
            ]}}),
        )
        .await;
        let enc = loom.client.encryption();
        let his = enc
            .get_user_identity(dev.user_id().unwrap())
            .await
            .unwrap()
            .unwrap();
        his.verify().await.unwrap();
        enc.request_user_identity(dev.user_id().unwrap())
            .await
            .unwrap();
        // The SDK asks on its own, and Zed joins before the answer is in.
        let room = loom.room(DM).unwrap();
        let asked = tokio::spawn(async move { room.sync_members().await });
        reached.notified().await;
        sync_room(
            &server,
            &loom,
            "s2",
            json!({"timeline": {"events": [membership("@zed:far.test", "join")]}}),
        )
        .await;
        assert!(!asked.is_finished(), "the old list is still on its way");
        asked.await.unwrap().unwrap();
        // The SDK is satisfied with a list that has no Zed in it.
        assert!(loom.room(DM).unwrap().are_members_synced());
        let trust = loom.room_trust(DM).await.unwrap();
        assert_eq!(trust.people.len(), 1, "the old list did not win");
        assert!(!trust.complete);
        let trust = settled(&loom).await;
        let people: Vec<_> = trust
            .people
            .iter()
            .map(|p| (p.user_id.as_str(), p.verified))
            .collect();
        assert_eq!(people, [("@dev:loom.test", true), ("@zed:far.test", false)]);
    }

    #[tokio::test]
    /// #414: a member event, a gap or a sync that broke off ends what was
    /// known of who is in a room; a message does not.
    async fn what_was_checked_holds_until_the_members_are_touched() {
        let (server, loom, _dev) = verified_dm().await;
        let room = loom.room(DM).unwrap();
        assert!(loom.members.checked(&room));
        sync_room(
            &server,
            &loom,
            "text",
            json!({"timeline": {"events": [{"type": "m.room.message", "sender": "@dev:loom.test",
                "event_id": "$hi", "origin_server_ts": 3, "content": {"msgtype": "m.text", "body": "hi"}}]}}),
        )
        .await;
        assert!(loom.members.checked(&room));
        for (batch, touch) in [
            (
                "timeline",
                json!({"timeline": {"events": [member("@dev:loom.test")]}}),
            ),
            (
                "state",
                json!({"state": {"events": [member("@dev:loom.test")]}}),
            ),
            (
                "gap",
                json!({"timeline": {"limited": true, "prev_batch": "g", "events": []}}),
            ),
        ] {
            sync_room(&server, &loom, batch, touch).await;
            assert!(!loom.members.checked(&room), "{batch}");
            settled(&loom).await;
            assert!(loom.members.checked(&room), "{batch}");
        }
        loom.members.lost();
        assert!(!loom.members.checked(&room));
    }

    #[cfg(not(target_family = "wasm"))]
    #[tokio::test]
    /// #414: with a store that cannot be read nobody is listed, which would
    /// take a changed identity's warning away, so it is an error. Nor is a
    /// room plain Matrix because its bridge event could not be read.
    async fn a_store_that_cannot_be_read_is_an_error() {
        use matrix_sdk::{SqliteCryptoStore, SqliteStateStore, config::StoreConfig};
        use matrix_sdk_base::crypto::store::IntoCryptoStore;
        use matrix_sdk_common::cross_process_lock::CrossProcessLockConfig;
        for broken in ["state", "keys"] {
            let dir = std::env::temp_dir().join(format!(
                "loom-unread-{broken}-{}",
                matrix_sdk::ruma::TransactionId::new()
            ));
            std::fs::create_dir_all(&dir).unwrap();
            let state = SqliteStateStore::open(&dir, None).await.unwrap();
            let keys = SqliteCryptoStore::open(&dir, None)
                .await
                .unwrap()
                .into_crypto_store();
            let server = super::recovery_tests::key_server().await;
            let client = server
                .client_builder_for_crypto_end_to_end(
                    user_id!("@mira:loom.test"),
                    device_id!("MIRADEVICE"),
                )
                .on_builder(|b| {
                    b.store_config(
                        StoreConfig::new(CrossProcessLockConfig::SingleProcess)
                            .state_store(state)
                            .crypto_store(keys.clone()),
                    )
                })
                .build()
                .await;
            let loom = crate::LoomClient::new(client, dir.clone());
            sync_room(
                &server,
                &loom,
                "s1",
                json!({"state": {"events": [member("@mira:loom.test"), member("@dev:loom.test"),
                    {"type": "m.bridge", "state_key": "x", "sender": "@dev:loom.test", "event_id": "$b",
                        "origin_server_ts": 1, "content": {"protocol": {"id": "signal"}}}]}}),
            )
            .await;
            assert_eq!(loom.room_trust(DM).await.unwrap().people.len(), 1);
            let room = loom.room(DM).unwrap();
            let network = async || crate::network_of(&room).await;
            assert_eq!(network().await, "signal");
            if broken == "state" {
                loom.client.state_store().close().await.unwrap();
                assert_eq!(network().await, "bridge");
            } else {
                keys.close().await.unwrap();
            }
            assert!(loom.room_trust(DM).await.is_err(), "{broken}");
            let _ = std::fs::remove_dir_all(&dir);
        }
    }

    #[tokio::test]
    /// #414: the user's own identity being replaced makes everyone they had
    /// verified read as changed. That is told apart from one of them having
    /// changed.
    async fn ones_own_new_identity_is_told_apart() {
        let (server, loom, _dev) = verified_dm().await;
        let trust = settled(&loom).await;
        assert!(trust.people[0].verified && !trust.own_changed);
        // Another device of Mira's sets her account up again.
        let me = loom.client.user_id().unwrap();
        let other = server
            .client_builder_for_crypto_end_to_end(me, device_id!("MIRAOTHER"))
            .build()
            .await;
        server.mock_sync().ok_and_run(&other, |_| {}).await;
        other
            .encryption()
            .bootstrap_cross_signing(None)
            .await
            .unwrap();
        loom.client
            .encryption()
            .request_user_identity(me)
            .await
            .unwrap();
        let trust = loom.room_trust(DM).await.unwrap();
        assert!(trust.own_changed);
        assert!(trust.people[0].changed);
    }

    #[tokio::test]
    /// #414: the server counting someone no event names leaves the list
    /// unfinished, and the lock is told though no membership event came.
    async fn a_count_alone_asks_again() {
        for summary in [
            json!({"m.joined_member_count": 3}),
            json!({"m.joined_member_count": 2, "m.invited_member_count": 1}),
        ] {
            let (server, loom, _dev) = verified_dm().await;
            assert!(loom.room_trust(DM).await.unwrap().complete);
            let changes = std::sync::Arc::new(std::sync::atomic::AtomicUsize::new(0));
            let seen = changes.clone();
            loom.subscribe_trust(move || {
                seen.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
                true
            })
            .await
            .unwrap();
            assert!(passes(&changes, 0).await);
            let before = changes.load(std::sync::atomic::Ordering::SeqCst);
            sync_room(&server, &loom, "s2", json!({"summary": summary})).await;
            assert!(passes(&changes, before).await, "{summary}");
            assert!(!loom.room_trust(DM).await.unwrap().complete, "{summary}");
        }
    }

    /// Counts what `subscribe_trust` reports, once it is listening.
    async fn listening(loom: &crate::LoomClient) -> std::sync::Arc<std::sync::atomic::AtomicUsize> {
        let changes = std::sync::Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let seen = changes.clone();
        loom.subscribe_trust(move || {
            seen.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            true
        })
        .await
        .unwrap();
        assert!(passes(&changes, 0).await);
        changes
    }

    #[tokio::test]
    /// #414: an answer is as old as the moment it was asked for. Whatever
    /// time passes on this side after that, asleep or not, is part of its
    /// age.
    async fn a_syncs_age_counts_from_when_it_was_asked_for() {
        let (server, loom, _dev) = verified_dm().await;
        let again = crate::LoomClient::new(loom.client.clone(), std::env::temp_dir());
        let _sync = server
            .mock_sync()
            .respond_with(
                ResponseTemplate::new(200)
                    .set_delay(std::time::Duration::from_secs(2))
                    .set_body_json(json!({"next_batch": "slow",
                        "device_one_time_keys_count": {"signed_curve25519": 50}})),
            )
            .mount_as_scoped()
            .await;
        let asked: u64 = MilliSecondsSinceUnixEpoch::now().0.into();
        again.start_sync(|_| {}).await.unwrap();
        for _ in 0..300 {
            if again.is_current() {
                break;
            }
            tokio::time::sleep(std::time::Duration::from_millis(20)).await;
        }
        assert!(again.is_current());
        let at = again.synced_at.load(std::sync::atomic::Ordering::SeqCst);
        assert!(at >= asked && at < asked + 1500, "{}", at - asked);
    }

    #[tokio::test]
    /// #414: the SDK tries a server that answers with an error again and
    /// again inside one sync, and says nothing. The last answer then ends
    /// on its age alone, and the lock is told when it does and not at the
    /// next time someone looks.
    async fn an_answer_that_gets_too_old_is_said_at_once() {
        let (_server, loom, _dev) = verified_dm().await;
        assert!(settled(&loom).await.current);
        loom.note_synced();
        loom.age(crate::SYNC_DEADLINE.as_millis() as u64 - 3000);
        // Reported once for listening, and next when the time is up.
        let changes = listening(&loom).await;
        assert!(
            passes(&changes, 1).await || passes(&changes, 1).await,
            "its end was not said"
        );
        assert!(!loom.is_current());
        assert!(!loom.room_trust(DM).await.unwrap().current);
    }

    /// The server's list of who is in the chat, answering only a request
    /// that leaves out whoever has left. `times` is how often it is asked.
    async fn odd_members(
        server: &MatrixMockServer,
        odd: Option<serde_json::Value>,
        times: impl Into<wiremock::Times>,
    ) {
        let mut chunk = vec![
            membership("@mira:loom.test", "join"),
            membership("@dev:loom.test", "join"),
        ];
        chunk.extend(odd);
        Mock::given(method("GET"))
            .and(path_regex(r"/_matrix/client/v3/rooms/[^/]+/members$"))
            .and(wiremock::matchers::query_param("not_membership", "leave"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({"chunk": chunk})))
            .with_priority(1)
            .expect(times)
            .named("the member check")
            .mount(server.server())
            .await;
    }

    #[tokio::test]
    /// #414: whoever has left is not asked for: a room can have had many
    /// more people than it has.
    async fn the_member_check_leaves_out_people_who_left() {
        let (server, loom, _dev) = verified_dm().await;
        odd_members(&server, None, 1).await;
        loom.members.lost();
        assert!(settled(&loom).await.people[0].verified);
        server.verify_and_reset().await;
    }

    #[tokio::test]
    /// #414: someone whose member event the SDK cannot read is in the room
    /// all the same, and nothing is known of them. The list is not everyone,
    /// it says who could not be read, and the server is asked once and not
    /// at every look.
    async fn a_member_that_cannot_be_read_leaves_the_list_unfinished() {
        for state in ["join", "invite"] {
            let (server, loom, _dev) = verified_dm().await;
            let mut odd = membership("@odd:far.test", state);
            odd["content"]["displayname"] = json!(7);
            odd_members(&server, Some(odd), 1).await;
            loom.members.lost();
            let mut trust = loom.room_trust(DM).await.unwrap();
            for _ in 0..100 {
                if !trust.unreadable.is_empty() {
                    break;
                }
                tokio::time::sleep(std::time::Duration::from_millis(20)).await;
                trust = loom.room_trust(DM).await.unwrap();
            }
            assert_eq!(trust.unreadable, ["@odd:far.test"], "{state}");
            // Longer than the wait before a failed check is made again.
            for _ in 0..8 {
                let trust = loom.room_trust(DM).await.unwrap();
                assert!(trust.current && !trust.complete, "{state}");
                let people: Vec<_> = trust
                    .people
                    .iter()
                    .map(|p| (p.user_id.as_str(), p.verified))
                    .collect();
                assert_eq!(people, [("@dev:loom.test", true), ("@odd:far.test", false)]);
                tokio::time::sleep(std::time::Duration::from_millis(100)).await;
            }
            server.verify_and_reset().await;

            // The members change, and all of them can be read again.
            members_are(
                &server,
                1,
                &[("@mira:loom.test", "join"), ("@dev:loom.test", "join")],
            )
            .await;
            loom.members.lost();
            let trust = settled(&loom).await;
            assert!(trust.unreadable.is_empty() && trust.people.len() == 1);
        }
    }

    #[tokio::test]
    /// #414: someone who was verified, whose identity changed, and whose
    /// member event cannot be read still warns.
    async fn a_member_that_cannot_be_read_still_warns_when_changed() {
        let (server, loom, dev) = verified_dm().await;
        replace_identity(&loom, &dev).await;
        // The store has nobody but Mira, as after an event it cannot read.
        let mut odd = membership("@dev:loom.test", "join");
        odd["content"]["displayname"] = json!(7);
        Mock::given(method("GET"))
            .and(path_regex(r"/_matrix/client/v3/rooms/[^/]+/members$"))
            .respond_with(
                ResponseTemplate::new(200)
                    .set_body_json(json!({"chunk": [membership("@mira:loom.test", "join"), odd]})),
            )
            .with_priority(1)
            .mount(server.server())
            .await;
        sync_room(
            &server,
            &loom,
            "gone",
            json!({"timeline": {"events": [membership("@dev:loom.test", "leave")]}}),
        )
        .await;
        for _ in 0..100 {
            if !loom.room_trust(DM).await.unwrap().unreadable.is_empty() {
                break;
            }
            tokio::time::sleep(std::time::Duration::from_millis(20)).await;
        }
        let trust = loom.room_trust(DM).await.unwrap();
        assert!(!trust.complete);
        assert_eq!(trust.people.len(), 1);
        assert!(trust.people[0].changed);
    }

    #[tokio::test]
    /// #414: an event that does not even say who it is about, or whether
    /// they are in the room, fails the check: nothing is known from it.
    async fn a_member_event_without_the_essentials_fails_the_check() {
        let mut nameless = membership("@odd:far.test", "join");
        nameless.as_object_mut().unwrap().remove("state_key");
        let mut stateless = membership("@odd:far.test", "join");
        stateless["content"] = json!({});
        let mut numbered = membership("@odd:far.test", "join");
        numbered["content"]["membership"] = json!(1);
        for odd in [nameless, stateless, numbered] {
            let (server, loom, _dev) = verified_dm().await;
            odd_members(&server, Some(odd.clone()), 1..).await;
            loom.members.lost();
            let room = loom.room(DM).unwrap();
            assert!(loom.members.check(&room, 200).await.is_err(), "{odd}");
            assert!(!loom.members.checked(&room), "{odd}");
            assert!(!loom.room_trust(DM).await.unwrap().complete, "{odd}");
        }
    }

    #[tokio::test]
    /// #414: a check that fails is made once more by itself, so the lock
    /// does not wait for something unrelated to happen.
    async fn a_member_check_that_failed_is_tried_once_more() {
        for (failures, works) in [(1, true), (2, false)] {
            let (server, loom, _dev) = verified_dm().await;
            Mock::given(method("GET"))
                .and(path_regex(r"/_matrix/client/v3/rooms/[^/]+/members$"))
                .respond_with(
                    ResponseTemplate::new(403)
                        .set_body_json(json!({"errcode": "M_FORBIDDEN", "error": "no"})),
                )
                .up_to_n_times(failures)
                .with_priority(1)
                .mount(server.server())
                .await;
            loom.members.lost();
            let changes = listening(&loom).await;
            let before = changes.load(std::sync::atomic::Ordering::SeqCst);
            assert!(!loom.room_trust(DM).await.unwrap().complete);
            assert_eq!(passes(&changes, before).await, works, "{failures} failures");
            assert_eq!(loom.members.checked(&loom.room(DM).unwrap()), works);
        }
    }

    #[tokio::test]
    /// #414: nobody is asked about in a room that is not encrypted: no keys
    /// are sent there, and the lock warns as it is.
    async fn an_unencrypted_room_is_not_checked() {
        let (server, loom) = fresh_account(false).await;
        sync_room(
            &server,
            &loom,
            "s1",
            json!({"state": {"events": [member("@mira:loom.test"), member("@dev:loom.test")]}}),
        )
        .await;
        Mock::given(method("GET"))
            .and(path_regex(r"/_matrix/client/v3/rooms/[^/]+/members$"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({"chunk": []})))
            .expect(0)
            .named("asking who is in it")
            .mount(server.server())
            .await;
        assert!(!loom.room_trust(DM).await.unwrap().complete);
        tokio::time::sleep(std::time::Duration::from_millis(300)).await;
        server.verify_and_reset().await;
    }

    #[tokio::test]
    /// #414: the SDK can store an old answer to `/members` after the check,
    /// over a newer join. Its full reload ends what was checked, and the
    /// lock is told.
    async fn the_sdks_own_reload_ends_what_was_checked() {
        let (_server, loom, _dev) = verified_dm().await;
        loom.members.lost();
        settled(&loom).await;
        let room = loom.room(DM).unwrap();
        assert!(loom.members.checked(&room));
        let changes = listening(&loom).await;
        let before = changes.load(std::sync::atomic::Ordering::SeqCst);
        room.mark_members_missing();
        room.sync_members().await.unwrap();
        assert!(room.are_members_synced());
        assert!(!loom.members.checked(&room));
        assert!(passes(&changes, before).await);
        assert!(settled(&loom).await.complete);
    }

    #[test]
    /// #414: each thing the list being everyone rests on, one at a time.
    fn a_list_of_people_is_everyone_only_when_every_check_holds() {
        let whole = super::Roster {
            current: true,
            own: true,
            checked: true,
            joined: 3,
            invited: 1,
            counted_joined: 3,
            counted_invited: 1,
        };
        assert!(whole.complete());
        // More invitations in the room's state than the server counted.
        assert!(
            super::Roster {
                invited: 2,
                ..whole
            }
            .complete()
        );
        // No counts at all: the server's list is everyone.
        assert!(
            super::Roster {
                counted_joined: 0,
                counted_invited: 0,
                ..whole
            }
            .complete()
        );
        for (why, roster) in [
            (
                "this run has not synced",
                super::Roster {
                    current: false,
                    ..whole
                },
            ),
            (
                "this account is not in the list",
                super::Roster {
                    own: false,
                    ..whole
                },
            ),
            (
                "the members are not known to be the server's",
                super::Roster {
                    checked: false,
                    ..whole
                },
            ),
            (
                "fewer joined than counted",
                super::Roster {
                    counted_joined: 4,
                    ..whole
                },
            ),
            (
                "more joined than counted",
                super::Roster {
                    counted_joined: 2,
                    ..whole
                },
            ),
            (
                "an invitation with no event",
                super::Roster {
                    invited: 0,
                    ..whole
                },
            ),
            (
                "no counts and not checked",
                super::Roster {
                    counted_joined: 0,
                    counted_invited: 0,
                    checked: false,
                    ..whole
                },
            ),
            (
                "too many joined to list",
                super::Roster {
                    joined: super::TRUST_ROSTER + 1,
                    counted_joined: super::TRUST_ROSTER + 1,
                    ..whole
                },
            ),
            (
                "too many invited to list",
                super::Roster {
                    invited: super::TRUST_ROSTER + 1,
                    ..whole
                },
            ),
        ] {
            assert!(!roster.complete(), "{why}");
        }
    }

    #[test]
    fn a_request_is_not_a_message_in_the_chat() {
        use matrix_sdk::ruma::{
            events::AnySyncTimelineEvent, room_version_rules::RoomVersionRules,
        };
        let event = |content: serde_json::Value| -> AnySyncTimelineEvent {
            serde_json::from_value(json!({
                "type": "m.room.message", "sender": "@dev:loom.test", "event_id": "$e",
                "origin_server_ts": 100, "content": content,
            }))
            .unwrap()
        };
        let rules = RoomVersionRules::V11;
        assert!(!crate::timeline_event_filter(
            &event(request("$e")[0]["content"].clone()),
            &rules
        ));
        assert!(crate::timeline_event_filter(
            &event(json!({"msgtype": "m.text", "body": "see you at six"})),
            &rules
        ));
    }
}

#[cfg(all(test, not(target_family = "wasm")))]
mod thumbnail_tests {
    use matrix_sdk::{
        ruma::room_id, send_queue::LocalEchoContent, test_utils::mocks::MatrixMockServer,
    };

    use super::{MediaThumbnail, attachment_thumbnail};

    fn poster() -> MediaThumbnail {
        MediaThumbnail {
            bytes: vec![9; 40],
            mimetype: "image/jpeg".into(),
            width: 320,
            height: 180,
        }
    }

    // #258: a sent video carried no poster, so other clients drew a black tile.
    #[tokio::test]
    async fn a_sent_video_carries_its_poster() {
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let room = server
            .sync_joined_room(&client, room_id!("!video:loom.test"))
            .await;
        let queue = room.send_queue();
        queue.set_enabled(false);
        let loom = crate::LoomClient::new(client, std::env::temp_dir());
        for thumbnail in [Some(poster()), None] {
            loom.send_media(
                room.room_id().as_str(),
                vec![1, 2, 3],
                "clip.mp4",
                "video/mp4",
                None,
                Some(1920),
                Some(1080),
                Some(4000),
                None,
                thumbnail,
                None,
            )
            .await
            .unwrap();
        }
        let (echoes, _) = queue.subscribe().await.unwrap();
        assert_eq!(echoes.len(), 2);
        for (echo, has_poster) in echoes.iter().zip([true, false]) {
            let LocalEchoContent::Event {
                serialized_event, ..
            } = &echo.content
            else {
                panic!("missing video event");
            };
            let content: serde_json::Value =
                serde_json::from_str(serialized_event.raw().0.json().get()).unwrap();
            assert_eq!(content["msgtype"], "m.video");
            let info = &content["info"];
            assert_eq!(info["w"], 1920);
            assert_eq!(info["thumbnail_url"].is_string(), has_poster);
            if has_poster {
                assert_eq!(info["thumbnail_info"]["mimetype"], "image/jpeg");
                assert_eq!(info["thumbnail_info"]["w"], 320);
                assert_eq!(info["thumbnail_info"]["h"], 180);
                assert_eq!(info["thumbnail_info"]["size"], 40);
            } else {
                assert!(info["thumbnail_info"].is_null());
            }
        }
    }

    /// #258: in an encrypted chat the poster is encrypted like the video.
    /// The first copy of the message this device shows points at files here,
    /// whatever the chat; what is sent is the one after the uploads.
    #[tokio::test]
    async fn an_encrypted_video_carries_an_encrypted_poster() {
        use matrix_sdk::{
            ruma::{device_id, user_id},
            send_queue::RoomSendQueueUpdate as Update,
        };
        use serde_json::json;
        let id = room_id!("!video:loom.test");
        let server = MatrixMockServer::new().await;
        server.mock_crypto_endpoints_preset().await;
        let client = server
            .client_builder_for_crypto_end_to_end(user_id!("@mira:loom.test"), device_id!("PHONE"))
            .build()
            .await;
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch": "s1", "rooms": {"join": {id.as_str(): {"state": {"events": [
                    {"type": "m.room.member", "state_key": client.user_id(),
                        "sender": client.user_id(), "event_id": "$me", "origin_server_ts": 1,
                        "content": {"membership": "join"}},
                    {"type": "m.room.encryption", "state_key": "", "sender": client.user_id(),
                        "event_id": "$encryption", "origin_server_ts": 1,
                        "content": {"algorithm": "m.megolm.v1.aes-sha2"}},
                ]}}}}}),
            )
            .mount()
            .await;
        client.sync_once(Default::default()).await.unwrap();
        server
            .mock_room_state_encryption()
            .encrypted()
            .mount()
            .await;
        server
            .mock_authenticated_media_config()
            .ok_default()
            .mount()
            .await;
        // The poster goes up first.
        for uploaded in ["mxc://loom.test/poster", "mxc://loom.test/clip"] {
            server
                .mock_upload()
                .ok(uploaded.into())
                .up_to_n_times(1)
                .expect(1)
                .mount()
                .await;
        }
        let room = client.get_room(id).unwrap();
        assert!(room.encryption_state().is_encrypted());
        let (_, mut updates) = room.send_queue().subscribe().await.unwrap();
        let loom = crate::LoomClient::new(client, std::env::temp_dir());
        loom.send_media(
            id.as_str(),
            vec![1, 2, 3],
            "clip.mp4",
            "video/mp4",
            None,
            Some(1920),
            Some(1080),
            Some(4000),
            None,
            Some(poster()),
            None,
        )
        .await
        .unwrap();
        let sent = tokio::time::timeout(std::time::Duration::from_secs(20), async {
            loop {
                match updates.recv().await.unwrap() {
                    Update::ReplacedLocalEvent { new_content, .. } => break new_content,
                    Update::SendError { error, .. } => panic!("not uploaded: {error}"),
                    _ => {}
                }
            }
        })
        .await
        .unwrap();
        let content: serde_json::Value = serde_json::from_str(sent.raw().0.json().get()).unwrap();
        assert_eq!(content["msgtype"], "m.video");
        assert_eq!(content["file"]["url"], "mxc://loom.test/clip");
        assert!(content["url"].is_null(), "{content}");
        let info = &content["info"];
        let file = &info["thumbnail_file"];
        assert_eq!(file["url"], "mxc://loom.test/poster", "{content}");
        assert!(file["key"]["k"].is_string(), "{content}");
        assert!(file["iv"].is_string(), "{content}");
        assert!(file["hashes"]["sha256"].is_string(), "{content}");
        assert!(info["thumbnail_url"].is_null(), "{content}");
        let about = &info["thumbnail_info"];
        assert_eq!(about["mimetype"], "image/jpeg");
        assert_eq!(
            (&about["w"], &about["h"], &about["size"]),
            (&json!(320), &json!(180), &json!(40))
        );
    }

    #[test]
    fn photos_and_videos_keep_a_usable_preview() {
        for kind in ["image/jpeg", "video/mp4"] {
            let t = attachment_thumbnail(&kind.parse().unwrap(), Some(poster())).unwrap();
            assert_eq!(t.content_type, mime::IMAGE_JPEG);
            assert_eq!((u64::from(t.width), u64::from(t.height)), (320, 180));
            assert_eq!(u64::from(t.size), 40);
        }
    }

    #[test]
    fn an_unusable_preview_is_dropped_instead_of_failing_the_send() {
        let video: mime::Mime = "video/mp4".parse().unwrap();
        assert!(attachment_thumbnail(&video, None).is_none());
        assert!(attachment_thumbnail(&"audio/mp4".parse().unwrap(), Some(poster())).is_none());
        assert!(
            attachment_thumbnail(&"application/pdf".parse().unwrap(), Some(poster())).is_none()
        );
        for broken in [
            MediaThumbnail {
                bytes: vec![],
                ..poster()
            },
            MediaThumbnail {
                width: 0,
                ..poster()
            },
            MediaThumbnail {
                height: 0,
                ..poster()
            },
            MediaThumbnail {
                mimetype: "not a type".into(),
                ..poster()
            },
            MediaThumbnail {
                mimetype: "video/mp4".into(),
                ..poster()
            },
        ] {
            assert!(attachment_thumbnail(&video, Some(broken)).is_none());
        }
    }
}

#[cfg(all(test, not(target_family = "wasm")))]
mod alert_rule_tests {
    use super::{AlertLevel, AlertRules};
    use matrix_sdk::{ruma::room_id, test_utils::mocks::MatrixMockServer};
    use serde_json::{Value, json};
    use wiremock::{
        Mock, ResponseTemplate,
        matchers::{method, path_regex},
    };

    /// How many requests [`sent`] has looked at, by mock server.
    static SEEN: std::sync::Mutex<Vec<(std::net::SocketAddr, usize)>> =
        std::sync::Mutex::new(Vec::new());

    /// A signed-in account whose server accepts every push rule change.
    async fn account() -> (MatrixMockServer, crate::LoomClient) {
        let server = MatrixMockServer::new().await;
        // Mock servers are pooled: one a finished test used comes back at
        // the same address with nothing received.
        SEEN.lock()
            .unwrap()
            .retain(|(at, _)| at != server.server().address());
        let client = server.client_builder().build().await;
        for verb in ["PUT", "DELETE"] {
            Mock::given(method(verb))
                .and(path_regex("^/_matrix/client/v3/pushrules/global/"))
                .respond_with(ResponseTemplate::new(200).set_body_json(json!({})))
                .mount(server.server())
                .await;
        }
        let loom = crate::LoomClient::new(client, std::env::temp_dir());
        (server, loom)
    }

    /// What reached the server since the last look: verb, the rule's path
    /// under `pushrules/global/`, and the body.
    async fn sent(server: &MatrixMockServer) -> Vec<(String, String, Value)> {
        let all = server.server().received_requests().await.unwrap();
        let from = {
            let mut seen = SEEN.lock().unwrap();
            let at = *server.server().address();
            let before = seen.iter().position(|(a, _)| *a == at);
            let from = before.map_or(0, |i| seen[i].1);
            match before {
                Some(i) => seen[i].1 = all.len(),
                None => seen.push((at, all.len())),
            }
            from
        };
        all[from..]
            .iter()
            .filter_map(|r| {
                let rule = r.url.path().split_once("/pushrules/global/")?.1;
                let rule = rule.replace("%21", "!").replace("%3A", ":");
                let body = serde_json::from_slice(&r.body).unwrap_or(Value::Null);
                Some((r.method.to_string(), rule, body))
            })
            .collect()
    }

    #[tokio::test]
    async fn a_new_account_alerts_for_everything() {
        let (_server, loom) = account().await;
        assert_eq!(
            loom.alert_rules().await,
            AlertRules {
                direct: AlertLevel::All,
                groups: AlertLevel::All,
                keywords: vec![],
            }
        );
    }

    /// The server sends the account's rules back down the sync, with
    /// `extra` rules of `kind` added to the ones every account starts with.
    async fn synced(server: &MatrixMockServer, loom: &crate::LoomClient, kind: &str, extra: Value) {
        let me = loom.client.user_id().unwrap();
        let mut global =
            serde_json::to_value(matrix_sdk::ruma::push::Ruleset::server_default(me)).unwrap();
        let rules = global
            .as_object_mut()
            .unwrap()
            .entry(kind)
            .or_insert(json!([]));
        rules.as_array_mut().unwrap().insert(0, extra);
        // A sync that ends where the last one did changes nothing.
        static BATCH: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(2);
        let batch = format!(
            "s{}",
            BATCH.fetch_add(1, std::sync::atomic::Ordering::Relaxed)
        );
        server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch": batch, "account_data": {"events": [
                    {"type": "m.push_rules", "content": {"global": global}}]}}),
            )
            .mock_once()
            .mount()
            .await;
        loom.client.sync_once(Default::default()).await.unwrap();
        sent(server).await;
    }

    #[tokio::test]
    async fn mentions_only_in_groups_quiets_both_group_rules() {
        let (server, loom) = account().await;
        let rules = loom
            .set_default_alerts(false, AlertLevel::Mentions)
            .await
            .unwrap();
        let puts = sent(&server).await;
        for rule in ["underride/.m.rule.message", "underride/.m.rule.encrypted"] {
            assert!(
                puts.contains(&(
                    "PUT".into(),
                    format!("{rule}/actions"),
                    json!({"actions": []})
                )),
                "{rule} not quieted: {puts:?}"
            );
        }
        // Chats of two people are a different rule and keep alerting.
        assert!(puts.iter().all(|(_, rule, _)| !rule.contains("one_to_one")));
        assert_eq!(
            (rules.direct, rules.groups),
            (AlertLevel::All, AlertLevel::Mentions)
        );

        let rules = loom
            .set_default_alerts(false, AlertLevel::All)
            .await
            .unwrap();
        let puts = sent(&server).await;
        assert!(puts.iter().any(|(_, rule, body)| {
            rule == "underride/.m.rule.message/actions" && body["actions"][0] == "notify"
        }));
        assert_eq!(rules.groups, AlertLevel::All);
    }

    #[tokio::test]
    async fn off_for_direct_chats_is_an_override_rule_and_comes_back() {
        let (server, loom) = account().await;
        let rules = loom
            .set_default_alerts(true, AlertLevel::Off)
            .await
            .unwrap();
        let rule = json!({"actions": [], "conditions": [{"kind": "room_member_count", "is": "2"}]});
        assert_eq!(
            sent(&server).await,
            vec![(
                "PUT".to_owned(),
                "override/dev.petalnet.loom.direct_off".to_owned(),
                rule.clone(),
            )]
        );
        assert_eq!(
            (rules.direct, rules.groups),
            (AlertLevel::Off, AlertLevel::All)
        );

        // Leaving "off" switches the rule off and sets the level asked for.
        let mut stored = rule;
        stored["rule_id"] = json!("dev.petalnet.loom.direct_off");
        stored["default"] = json!(false);
        stored["enabled"] = json!(true);
        synced(&server, &loom, "override", stored.clone()).await;
        assert_eq!(loom.alert_rules().await.direct, AlertLevel::Off);
        let rules = loom
            .set_default_alerts(true, AlertLevel::Mentions)
            .await
            .unwrap();
        let puts = sent(&server).await;
        assert!(puts.contains(&(
            "PUT".into(),
            "override/dev.petalnet.loom.direct_off/enabled".into(),
            json!({"enabled": false}),
        )));
        assert!(puts.contains(&(
            "PUT".into(),
            "underride/.m.rule.room_one_to_one/actions".into(),
            json!({"actions": []}),
        )));
        assert_eq!(rules.direct, AlertLevel::Mentions);

        // Going back to "off" reuses the rule.
        stored["enabled"] = json!(false);
        synced(&server, &loom, "override", stored).await;
        assert_eq!(loom.alert_rules().await.direct, AlertLevel::All);
        loom.set_default_alerts(true, AlertLevel::Off)
            .await
            .unwrap();
        assert_eq!(
            sent(&server).await,
            vec![(
                "PUT".to_owned(),
                "override/dev.petalnet.loom.direct_off/enabled".to_owned(),
                json!({"enabled": true}),
            )]
        );
    }

    #[tokio::test]
    async fn off_for_groups_matches_more_than_two_people() {
        let (server, loom) = account().await;
        loom.set_default_alerts(false, AlertLevel::Off)
            .await
            .unwrap();
        let puts = sent(&server).await;
        assert_eq!(puts[0].1, "override/dev.petalnet.loom.groups_off");
        assert_eq!(puts[0].2["conditions"][0]["is"], ">2");
    }

    #[tokio::test]
    async fn keywords_are_content_rules_other_clients_list() {
        let (server, loom) = account().await;
        let rules = loom.add_alert_keyword("  kiln ").await.unwrap();
        let puts = sent(&server).await;
        assert_eq!(puts.len(), 1);
        assert_eq!(
            (puts[0].0.as_str(), puts[0].1.as_str()),
            ("PUT", "content/kiln")
        );
        assert_eq!(puts[0].2["pattern"], "kiln");
        assert_eq!(puts[0].2["actions"][0], "notify");
        assert_eq!(rules.keywords, vec!["kiln".to_owned()]);

        for refused in [
            "   ",
            "*",
            "kiln*",
            "wh?t",
            "a/b",
            "a\\b",
            ".kiln",
            "a\nb",
            &"k".repeat(101),
        ] {
            assert!(
                loom.add_alert_keyword(refused).await.is_err(),
                "{refused:?}"
            );
        }
        assert!(sent(&server).await.is_empty());

        // A keyword another client added is listed and can be removed here.
        synced(
            &server,
            &loom,
            "content",
            json!({"rule_id": "glaze", "default": false, "enabled": true,
                "pattern": "glaze", "actions": ["notify"]}),
        )
        .await;
        assert_eq!(loom.alert_rules().await.keywords, vec!["glaze".to_owned()]);
        let rules = loom.remove_alert_keyword("glaze").await.unwrap();
        let gone = sent(&server).await;
        assert_eq!(
            (gone[0].0.as_str(), gone[0].1.as_str()),
            ("DELETE", "content/glaze")
        );
        assert!(rules.keywords.is_empty());
    }

    /// A keyword is part of its rule's address and is the rule's name. When
    /// the request never reaches a server, the log says what failed without
    /// it, and so does the error.
    #[tokio::test]
    async fn a_keyword_that_did_not_save_is_not_logged_or_told() {
        // The server takes one word, and drops every connection after that.
        let server = MatrixMockServer::new().await;
        Mock::given(method("PUT"))
            .and(path_regex("/pushrules/global/content/zebraglaze$"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({})))
            .mount(server.server())
            .await;
        Mock::given(path_regex("/pushrules/"))
            .respond_with_err(|_: &wiremock::Request| {
                std::io::Error::from(std::io::ErrorKind::ConnectionReset)
            })
            .mount(server.server())
            .await;
        let client = server.client_builder().build().await;
        let loom = crate::LoomClient::new(client, std::env::temp_dir());
        let (log, _guard) = crate::log_text::Written::here("warn,loom_core=debug,matrix_sdk=debug");
        loom.add_alert_keyword("zebraglaze").await.unwrap();
        for failed in [
            loom.add_alert_keyword("zebrakiln").await,
            loom.remove_alert_keyword("zebraglaze").await,
        ] {
            let failed = failed.unwrap_err();
            assert!(!format!("{failed:?} {failed:#}").contains("zebra"));
        }
        let log = log.text();
        assert!(log.contains("/pushrules/global/content/…"), "{log}");
        assert!(!log.contains("zebra"), "{log}");
    }

    /// Rules another client wrote about the same room, word or kind of chat
    /// are its own: no change here removes or rewrites them.
    #[tokio::test]
    async fn a_change_leaves_the_rules_of_other_clients_alone() {
        let (server, loom) = account().await;
        let room = room_id!("!pottery:loom.test");
        server.sync_joined_room(&loom.client, room).await;
        let foreign = json!({"rule_id": "org.other.noor_in_pottery", "default": false,
            "enabled": true, "actions": ["notify"], "conditions": [
                {"kind": "event_match", "key": "room_id", "pattern": room},
                {"kind": "event_match", "key": "sender", "pattern": "@noor:loom.test"}]});
        synced(&server, &loom, "override", foreign).await;
        let id = room.as_str();
        loom.set_mentions_only(id, true).await.unwrap();
        loom.set_muted(id, true).await.unwrap();
        loom.set_muted(id, false).await.unwrap();
        for level in [AlertLevel::Off, AlertLevel::Mentions, AlertLevel::All] {
            loom.set_default_alerts(false, level).await.unwrap();
        }
        loom.add_alert_keyword("kiln").await.unwrap();
        loom.remove_alert_keyword("kiln").await.unwrap();
        let rules: Vec<_> = sent(&server).await.into_iter().map(|(_, r, _)| r).collect();
        assert!(rules.iter().any(|r| r == "room/!pottery:loom.test"));
        assert!(rules.iter().any(|r| r == "override/!pottery:loom.test"));
        assert!(rules.iter().all(|r| !r.contains("org.other")), "{rules:?}");
    }

    /// A level is more than one rule. When the server takes the first and
    /// refuses the next, the rules are told as the server now has them.
    #[tokio::test]
    async fn a_change_that_fails_halfway_is_told_as_far_as_it_got() {
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        let loom = crate::LoomClient::new(client, std::env::temp_dir());
        let answer = |path: &'static str, code: u16| {
            Mock::given(method("PUT"))
                .and(path_regex(path))
                .respond_with(ResponseTemplate::new(code).set_body_json(json!({
                    "errcode": "M_FORBIDDEN", "error": "no"})))
        };
        answer(r"/\.m\.rule\.encrypted/actions$", 200)
            .mount(server.server())
            .await;
        answer(r"/pushrules/", 403).mount(server.server()).await;
        let failed = loom.set_default_alerts(false, AlertLevel::Mentions).await;
        assert!(failed.is_err());
        // Encrypted groups are quiet now, so "All" would not be true.
        let rules = loom.alert_rules().await;
        assert_eq!(rules.groups, AlertLevel::Mentions);
        assert_eq!(rules.direct, AlertLevel::All);
    }

    #[tokio::test]
    async fn a_room_can_alert_for_mentions_only() {
        let (server, loom) = account().await;
        let room = room_id!("!pottery:loom.test");
        server.sync_joined_room(&loom.client, room).await;
        sent(&server).await;
        assert!(!loom.mentions_only(room.as_str()).await.unwrap());

        loom.set_mentions_only(room.as_str(), true).await.unwrap();
        assert_eq!(
            sent(&server).await,
            vec![(
                "PUT".to_owned(),
                "room/!pottery:loom.test".to_owned(),
                json!({"actions": []}),
            )]
        );

        synced(
            &server,
            &loom,
            "room",
            json!({"rule_id": room, "default": false, "enabled": true, "actions": []}),
        )
        .await;
        assert!(loom.mentions_only(room.as_str()).await.unwrap());
        loom.set_mentions_only(room.as_str(), false).await.unwrap();
        let gone = sent(&server).await;
        assert_eq!(
            (gone[0].0.as_str(), gone[0].1.as_str()),
            ("DELETE", "room/!pottery:loom.test")
        );

        // Turning it off never unmutes a muted room.
        synced(
            &server,
            &loom,
            "override",
            json!({"rule_id": room, "default": false, "enabled": true, "actions": [],
                "conditions": [{"kind": "event_match", "key": "room_id", "pattern": room}]}),
        )
        .await;
        assert!(!loom.mentions_only(room.as_str()).await.unwrap());
        loom.set_mentions_only(room.as_str(), false).await.unwrap();
        assert!(sent(&server).await.is_empty());
    }
}
