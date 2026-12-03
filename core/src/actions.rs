//! UI actions delegate to the SDK objects that own their state.
use crate::SdkResult;
use crate::LoomClient;
use anyhow::{Context, Result, ensure};
use matrix_sdk::{
    encryption::verification::{VerificationRequest, VerificationRequestState},
    room::edit::EditedContent,
    ruma::{
        EventId, RoomId,
        api::client::receipt::create_receipt::v3::ReceiptType,
        events::{
            AnySyncMessageLikeEvent, AnySyncTimelineEvent, key::verification::VerificationMethod,
            room::message::RoomMessageEventContentWithoutRelation as Message,
        },
    },
};
use matrix_sdk_ui::{
    notification_client::{
        NotificationClient, NotificationEvent, NotificationProcessSetup, NotificationStatus,
    },
    timeline::{SendTarget, TimelineEventItemId},
};

pub enum ItemAction {
    Edit(String),
    Reply(String),
    React(String),
    Read { private: bool },
    Retry,
}

pub enum PushResult {
    Message {
        room: String,
        sender: String,
        body: Option<String>,
    },
    Filtered,
    Redacted,
    NotFound,
}

impl LoomClient {
    /// `item_id` comes from a timeline snapshot, not from the homeserver.
    pub async fn item_action(
        &self,
        room_id: &str,
        item_id: &str,
        action: ItemAction,
    ) -> Result<bool> {
        let tl = self.timeline(room_id).await?;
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
                    EditedContent::RoomMessage(Message::text_markdown(body)),
                )
                .await.sdk()?;
                Ok(true)
            }
            ItemAction::Reply(body) => {
                tl.send_reply(Message::text_markdown(body), remote()?)
                    .await.sdk()?;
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
                .await.sdk()?),
            ItemAction::Retry => Ok(tl.retry_send(&id, SendTarget::Event).await.sdk()?),
        }
    }

    pub async fn notification(&self, room_id: &str, event_id: &str) -> Result<PushResult> {
        let room = RoomId::parse(room_id)?;
        let event = EventId::parse(event_id)?;
        let nc = self
            .notifications
            .get_or_try_init(|| async {
                Ok::<_, anyhow::Error>(
                    NotificationClient::new(
                        self.client.clone(),
                        NotificationProcessSetup::SingleProcess {
                            sync_service: self.sync_service()?,
                        },
                    )
                    .await.sdk()?,
                )
            })
            .await?;
        Ok(match nc.get_notification(&room, &event).await.sdk()? {
            NotificationStatus::Event(n) => {
                let body = match &n.event {
                    NotificationEvent::Timeline(e) => match e.as_ref() {
                        AnySyncTimelineEvent::MessageLike(
                            AnySyncMessageLikeEvent::RoomMessage(m),
                        ) => m.as_original().map(|m| m.content.body().to_owned()),
                        _ => None,
                    },
                    _ => None,
                };
                PushResult::Message {
                    room: n.room_computed_display_name,
                    sender: n
                        .sender_display_name
                        .unwrap_or_else(|| n.event.sender().to_string()),
                    body,
                }
            }
            NotificationStatus::EventFilteredOut => PushResult::Filtered,
            NotificationStatus::EventNotFound => PushResult::NotFound,
            NotificationStatus::EventRedacted => PushResult::Redacted,
        })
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
            .await.sdk()?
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
    ) -> Result<(&'static str, Option<(u16, u16, u16)>)> {
        use VerificationRequestState::*;
        let req = self.verification_request(flow_id).await?;
        Ok(match req.state() {
            Created { .. } => ("requested", None),
            Requested { .. } => ("incoming", None),
            Ready { .. } => ("ready", None),
            Transitioned { verification } => {
                let sas = verification.sas().context("not a SAS flow")?;
                ("sas", sas.decimals())
            }
            Done => ("done", None),
            Cancelled(_) => ("cancelled", None),
        })
    }

    pub async fn advance_sas(&self, flow_id: &str, action: SasAction) -> Result<()> {
        let req = self.verification_request(flow_id).await?;
        match action {
            SasAction::AcceptRequest => {
                req.accept_with_methods(vec![VerificationMethod::SasV1])
                    .await.sdk()?
            }
            SasAction::Start => {
                req.start_sas().await.sdk()?.context("request is not ready")?;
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
