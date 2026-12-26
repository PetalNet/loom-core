//! Who voted in a poll and whether it has ended, counted from the room's
//! own events (#237).
//!
//! MSC3381 lets a poll be ended by whoever started it or by someone who may
//! redact other people's events. The SDK's timeline ends a poll on any
//! `poll.end` that names it, keeps no record of who sent it, and orders
//! votes and the end by `origin_server_ts`, which the sender's server
//! writes. So one member of a group could close anybody's poll and, in a
//! poll that keeps its results until it ends, have them told early; and a
//! vote sent after the end could date itself before it.
//!
//! The SDK also applies no edit once it has an end, so a forged one would
//! leave a poll with its old words.
//!
//! Nothing here trusts the SDK's end, its count or, when the room holds the
//! poll's own event, its words. The poll, its votes, ends and edits are read from the room's event cache, like a call's answer and
//! hangup, in the order the server gave them: a poll has ended only when the
//! cache holds an end from someone with the right to send it, and counts the
//! votes that came before that end.
//!
//! A poll comes in one of two families of event types: MSC3381's own, which
//! the SDK's timeline draws and Loom sends, and the `m.poll.*` ones of the
//! Matrix specification, which it does not. Both follow the rules above, the
//! second with nothing from the SDK, and each is voted in and ended with the
//! types it was started with. An act of the other family is none of its own:
//! no other client would count it.

use std::{
    collections::{BTreeMap, BTreeSet, HashMap},
    sync::Arc,
};

use anyhow::{Result, ensure};
use matrix_sdk::{
    deserialized_responses::{
        TimelineEvent, TimelineEventKind, VerificationLevel, VerificationState,
    },
    ruma::{
        OwnedEventId, OwnedUserId, UserId,
        events::{
            AnySyncMessageLikeEvent as M, AnySyncStateEvent as S, AnySyncTimelineEvent as T,
            message::TextContentBlock,
            poll::{
                start::{PollContentBlock, PollKind},
                unstable_start::{
                    NewUnstablePollStartEventContent, UnstablePollAnswer, UnstablePollAnswers,
                    UnstablePollStartContentBlock, UnstablePollStartEventContent as Start,
                },
            },
            room::{
                message::Relation,
                power_levels::{RoomPowerLevels, SyncRoomPowerLevelsEvent},
            },
        },
        room_version_rules::AuthorizationRules,
        serde::Raw,
    },
};
use matrix_sdk_ui::timeline::PollResult;
use tokio::sync::{Mutex, MutexGuard, watch};

/// A new poll. Text is trimmed and an answer with none is left out; what is
/// left must be a poll someone can vote in, and one that the chat's network
/// takes (`limits`).
pub(crate) fn new_poll(
    question: &str,
    answers: &[String],
    max_selections: u32,
    disclosed: bool,
    limits: &crate::RoomFeatures,
) -> Result<NewUnstablePollStartEventContent> {
    let question = question.trim();
    ensure!(!question.is_empty(), "a poll needs a question");
    let answers: Vec<_> = answers
        .iter()
        .map(|a| a.trim())
        .filter(|a| !a.is_empty())
        .collect();
    ensure!(!answers.is_empty(), "a poll needs an answer");
    ensure!(
        answers.len() <= limits.poll_max_answers as usize,
        "a poll has {} answers at most here",
        limits.poll_max_answers
    );
    // As mautrix has it: "in characters", which no bridge counts itself.
    ensure!(
        answers
            .iter()
            .all(|a| a.chars().count() <= limits.poll_answer_length as usize),
        "an answer has {} characters at most here",
        limits.poll_answer_length
    );
    ensure!(
        limits.poll_repeats || answers.iter().collect::<BTreeSet<_>>().len() == answers.len(),
        "each answer must be different here"
    );
    ensure!(
        (1..=answers.len()).contains(&(max_selections as usize)),
        "nobody can choose {max_selections} of {} answers",
        answers.len()
    );
    // What a client that has no polls shows, as MSC3381 writes it.
    let mut text = question.to_owned();
    for (n, answer) in answers.iter().enumerate() {
        text.push_str(&format!("\n{}. {answer}", n + 1));
    }
    let answers: Vec<_> = answers
        .iter()
        .enumerate()
        .map(|(n, a)| UnstablePollAnswer::new((n + 1).to_string(), *a))
        .collect();
    let mut poll =
        UnstablePollStartContentBlock::new(question, UnstablePollAnswers::try_from(answers)?);
    poll.max_selections = max_selections.into();
    poll.kind = if disclosed {
        PollKind::Disclosed
    } else {
        PollKind::Undisclosed
    };
    Ok(NewUnstablePollStartEventContent::plain_text(text, poll))
}

/// How sure it is that an event is from its sender, least first.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
enum Proof {
    /// Encrypted with a key that is somebody else's.
    Forged,
    /// Not encrypted: the server's word for it.
    Plain,
    Encrypted,
}

/// What one event says a poll asks.
struct Wording {
    question: String,
    /// Each answer's ID and text, in order.
    answers: Vec<(String, String)>,
    max_selections: u64,
    /// It tells its results before it ends.
    disclosed: bool,
}

impl From<&UnstablePollStartContentBlock> for Wording {
    fn from(block: &UnstablePollStartContentBlock) -> Self {
        Self {
            question: block.question.text.clone(),
            answers: block
                .answers
                .iter()
                .map(|a| (a.id.clone(), a.text.clone()))
                .collect(),
            max_selections: block.max_selections.into(),
            disclosed: block.kind == PollKind::Disclosed,
        }
    }
}

impl From<&PollContentBlock> for Wording {
    fn from(block: &PollContentBlock) -> Self {
        let plain = |t: &TextContentBlock| t.find_plain().unwrap_or_default().to_owned();
        Self {
            question: plain(&block.question.text),
            answers: block
                .answers
                .iter()
                .map(|a| (a.id.clone(), plain(&a.text)))
                .collect(),
            max_selections: block.max_selections.into(),
            disclosed: block.kind == PollKind::Disclosed,
        }
    }
}

/// The text of the answer `id`. Of two answers with one ID it is the first,
/// which is the one shown.
fn text<'a>(answers: &'a [(String, String)], id: &str) -> Option<&'a str> {
    answers
        .iter()
        .find(|(a, _)| a == id)
        .map(|(_, text)| text.as_str())
}

/// The answers a vote counts for, or none at all when it is spoiled.
fn fit<'a>(asked: &Asked, answers: &'a [String]) -> Option<BTreeSet<&'a str>> {
    let limit = usize::try_from(asked.max_selections).unwrap_or(usize::MAX);
    answers
        .iter()
        .all(|a| text(&asked.answers, a).is_some())
        .then(|| answers.iter().take(limit).map(String::as_str).collect())
}

/// What one event did to a poll.
enum Act {
    /// The poll's own event.
    Started(OwnedUserId, Wording),
    /// An edit of it.
    Edited(OwnedUserId, Wording),
    /// A vote: who, the time its sender's server claims, and the answers.
    Vote(OwnedUserId, u64, Vec<String>),
    /// An end, from someone with the right to send it or not: who, the time
    /// its sender's server claims, and how many changes of the room's power
    /// levels came before it.
    End(OwnedUserId, u64, usize),
}

struct Entry {
    proof: Proof,
    /// Of the `m.poll.*` family.
    stable: bool,
    act: Act,
}

/// What happened to each poll in one room, by the poll's event ID, in the
/// order the server gave the events.
#[derive(Default)]
pub struct Polls {
    logs: HashMap<String, Vec<Entry>>,
    /// Every change of the room's power levels here, oldest first.
    levels: Vec<SyncRoomPowerLevelsEvent>,
    rights: Option<Rights>,
    /// What this account chose in a poll and the room does not have yet, by
    /// the poll's event ID. See [`Choices`].
    choices: HashMap<String, Vec<String>>,
}

/// What decides who may redact in a room.
pub struct Rights {
    /// The levels as they are now, and when they were set (milliseconds).
    pub now: RoomPowerLevels,
    pub since: u64,
    pub rules: AuthorizationRules,
    pub creators: Vec<OwnedUserId>,
}

/// What a poll asks, and what the SDK makes of its votes and end.
#[derive(Clone, Debug, Default)]
pub struct Asked {
    /// Of the `m.poll.*` family, whose votes and end the SDK does not read.
    pub stable: bool,
    pub question: String,
    /// Each answer's ID and text, in the poll's order.
    pub answers: Vec<(String, String)>,
    pub max_selections: u64,
    /// Results are told before the poll ends, as it now reads.
    pub disclosed: bool,
    /// The poll came encrypted, so what is done to it must too.
    pub encrypted: bool,
    /// Its creator has edited it.
    pub edited: bool,
    /// When the SDK thinks the poll ended, by whoever's end it saw first.
    pub sdk_end: Option<u64>,
    /// Who the SDK counts for each answer, a vote still being sent included.
    pub sdk_votes: HashMap<String, Vec<OwnedUserId>>,
}

impl From<PollResult> for Asked {
    fn from(r: PollResult) -> Self {
        Self {
            stable: false,
            question: r.question,
            answers: r.answers.into_iter().map(|a| (a.id, a.text)).collect(),
            max_selections: r.max_selections,
            disclosed: r.kind == PollKind::Disclosed,
            encrypted: false,
            edited: r.has_been_edited,
            sdk_end: r.end_time.map(|t| t.0.into()),
            sdk_votes: r.votes,
        }
    }
}

impl Asked {
    /// What the `m.poll.start` event `raw` asks. None for any other event.
    pub(crate) fn stable(raw: &Raw<T>) -> Option<Self> {
        let Ok(T::MessageLike(M::PollStart(start))) = raw.deserialize() else {
            return None;
        };
        let now = Wording::from(&start.as_original()?.content.poll);
        Some(Self {
            stable: true,
            question: now.question,
            answers: now.answers,
            max_selections: now.max_selections,
            disclosed: now.disclosed,
            ..Default::default()
        })
    }
}

/// A poll's count: who chose each answer, and whether it has ended.
#[derive(Debug, Default, PartialEq)]
pub struct Tally {
    /// Who chose each answer, by its ID: one vote a person.
    pub votes: HashMap<String, BTreeSet<OwnedUserId>>,
    /// Someone with the right to end the poll has ended it.
    pub ended: bool,
    /// Everyone's votes may be told, not only this account's.
    pub revealed: bool,
}

impl Polls {
    /// `events` as the room's event cache holds them, oldest first.
    pub fn new(events: &[TimelineEvent]) -> Self {
        let mut logs = HashMap::<String, Vec<Entry>>::new();
        let mut levels = Vec::new();
        for ev in events {
            let kind = ev.raw().get_field::<&str>("type").ok().flatten();
            if kind == Some("m.room.power_levels") {
                // Only as the state the server let through. What came out of
                // an encrypted event is a member's word, and no state.
                if matches!(ev.kind, TimelineEventKind::PlainText { .. })
                    && let Ok(T::State(S::RoomPowerLevels(change))) = ev.raw().deserialize()
                {
                    levels.push(change);
                }
                continue;
            }
            let stable = kind.is_some_and(|k| k.starts_with("m.poll."));
            if !stable && !kind.is_some_and(|k| k.starts_with("org.matrix.msc3381.poll.")) {
                continue;
            }
            // The type the SDK's timeline reads them with, so what is an end
            // to it is one here, and nothing else is. A redacted event, and
            // one with no sender, is no longer or never was one.
            let Ok(T::MessageLike(event)) = ev.raw().deserialize() else {
                continue;
            };
            let (poll, act) = match event {
                M::UnstablePollStart(e) => {
                    let Some(e) = e.as_original() else { continue };
                    match &e.content {
                        Start::New(new) => (
                            e.event_id.clone(),
                            Act::Started(e.sender.clone(), (&new.poll_start).into()),
                        ),
                        Start::Replacement(edit) => (
                            edit.relates_to.event_id.clone(),
                            Act::Edited(
                                e.sender.clone(),
                                (&edit.relates_to.new_content.poll_start).into(),
                            ),
                        ),
                        _ => continue,
                    }
                }
                M::PollStart(e) => {
                    let Some(e) = e.as_original() else { continue };
                    match &e.content.relates_to {
                        Some(Relation::Replacement(edit)) => (
                            edit.event_id.clone(),
                            Act::Edited(e.sender.clone(), (&edit.new_content.poll).into()),
                        ),
                        _ => (
                            e.event_id.clone(),
                            Act::Started(e.sender.clone(), (&e.content.poll).into()),
                        ),
                    }
                }
                M::PollResponse(e) => {
                    let Some(e) = e.as_original() else { continue };
                    (
                        e.content.relates_to.event_id.clone(),
                        Act::Vote(
                            e.sender.clone(),
                            e.origin_server_ts.0.into(),
                            e.content.selections.iter().cloned().collect(),
                        ),
                    )
                }
                M::PollEnd(e) => {
                    let Some(e) = e.as_original() else { continue };
                    (
                        e.content.relates_to.event_id.clone(),
                        Act::End(e.sender.clone(), e.origin_server_ts.0.into(), levels.len()),
                    )
                }
                M::UnstablePollResponse(e) => {
                    let Some(e) = e.as_original() else { continue };
                    (
                        e.content.relates_to.event_id.clone(),
                        Act::Vote(
                            e.sender.clone(),
                            e.origin_server_ts.0.into(),
                            e.content.poll_response.answers.clone(),
                        ),
                    )
                }
                M::UnstablePollEnd(e) => {
                    let Some(e) = e.as_original() else { continue };
                    (
                        e.content.relates_to.event_id.clone(),
                        Act::End(e.sender.clone(), e.origin_server_ts.0.into(), levels.len()),
                    )
                }
                _ => continue,
            };
            let proof = match ev.encryption_info().map(|i| &i.verification_state) {
                None => Proof::Plain,
                Some(VerificationState::Unverified(VerificationLevel::MismatchedSender)) => {
                    Proof::Forged
                }
                Some(_) => Proof::Encrypted,
            };
            logs.entry(poll.to_string())
                .or_default()
                .push(Entry { proof, stable, act });
        }
        Self {
            logs,
            levels,
            rights: None,
            choices: HashMap::new(),
        }
    }

    /// Whether anyone sent an end here: only then are the room's power
    /// levels worth reading.
    pub fn has_ends(&self) -> bool {
        self.logs
            .values()
            .flatten()
            .any(|e| matches!(e.act, Act::End(..)))
    }

    /// Who may redact in the room, and so end a poll they did not start.
    /// Without this only a poll's creator ends it.
    pub fn with_rights(mut self, rights: Rights) -> Self {
        self.rights = Some(rights);
        self
    }

    /// Whether `who` could redact other people's events when they sent an
    /// end dated `ts`, after the first `changes` changes of the levels here.
    ///
    /// The levels then are what counts: someone given the right later did
    /// not have it, and someone who lost it later did. They are those of the
    /// last change before the end. With no change here at all, those the
    /// room has now, unless they were set after the end was sent: then the
    /// change is still on its way here. Otherwise they are not known, and
    /// only a creator whose power no levels limit (room version 12) had the
    /// right for certain.
    fn could_redact(&self, who: &UserId, ts: u64, changes: usize) -> bool {
        let Some(rights) = &self.rights else {
            return false;
        };
        if rights.rules.explicitly_privilege_room_creators
            && rights.creators.iter().any(|c| c == who)
        {
            return true;
        }
        match changes
            .checked_sub(1)
            .and_then(|last| self.levels.get(last))
        {
            Some(then) => then
                .power_levels(&rights.rules, rights.creators.clone())
                .user_can_redact_event_of_other(who),
            None => {
                self.levels.is_empty()
                    && rights.since <= ts
                    && rights.now.user_can_redact_event_of_other(who)
            }
        }
    }

    /// What was done to the poll `id` that `creator` started, up to the
    /// first valid end, and whether there was one.
    ///
    /// Valid is an end from the poll's creator or from someone who could
    /// redact other people's events when they sent it. An event that came unencrypted to an
    /// encrypted poll is the server's word against its sender's, and one
    /// encrypted with somebody else's key is nobody's: neither is told here.
    /// Nor is one of the family the poll is not of (`stable`).
    fn acts(&self, id: &str, creator: &UserId, encrypted: bool, stable: bool) -> (Vec<&Act>, bool) {
        let log = self.logs.get(id).map_or(&[][..], |log| log);
        let log = || log.iter().filter(|e| e.stable == stable);
        let encrypted = encrypted
            || log().any(|e| e.proof == Proof::Encrypted && matches!(e.act, Act::Started(..)));
        let needed = if encrypted {
            Proof::Encrypted
        } else {
            Proof::Plain
        };
        let mut acts = Vec::new();
        for Entry { act, .. } in log().filter(|e| e.proof >= needed) {
            match act {
                Act::End(who, ts, changes)
                    if who == creator || self.could_redact(who, *ts, *changes) =>
                {
                    return (acts, true);
                }
                Act::End(..) => {}
                // An edit its sender did not make changes nothing.
                Act::Edited(who, _) if who != creator => {}
                _ => acts.push(act),
            }
        }
        (acts, false)
    }

    /// What the poll `id` asks now, by its own event and its creator's
    /// edits, for where only its question is told.
    pub fn question(&self, id: &str) -> Option<&str> {
        let (creator, stable) = self.logs.get(id)?.iter().find_map(|e| match &e.act {
            Act::Started(who, _) => Some((who, e.stable)),
            _ => None,
        })?;
        let (acts, _) = self.acts(id, creator, false, stable);
        words(&acts).map(|(now, _)| now.question.as_str())
    }

    /// What the poll `id` that `creator` started asks, and its count.
    ///
    /// Its words are those of its own event and its creator's edits before
    /// it ended. Only when the room does not hold that event are they the
    /// SDK's (`sdk`).
    ///
    /// It has ended when the room holds a valid end (see `acts`), and not
    /// otherwise, whatever the SDK says. Each person counts once, from the
    /// last vote the server put before that end: a vote that names an answer
    /// the poll lacks is spoiled, one past the limit loses its later
    /// choices, and one sent before an edit that changed the question or the
    /// text of an answer it chose is void, since it was for something else.
    ///
    /// Votes are told once it has ended, or before that when the poll has
    /// said so all along: people who voted while it kept its results are
    /// not told on by an edit.
    ///
    /// A vote this account (`me`) has just sent is in the SDK's count before
    /// it is in the room's events, and counts from there until it arrives.
    /// The SDK never counts those in an `m.poll.*` poll, so there it is what
    /// [`Choices`] has.
    pub fn tally(
        &self,
        id: Option<&str>,
        creator: &UserId,
        me: Option<&UserId>,
        sdk: &Asked,
    ) -> (Asked, Tally) {
        let (acts, ended) = id.map_or_else(Default::default, |id| {
            self.acts(id, creator, sdk.encrypted, sdk.stable)
        });
        let words = words(&acts);
        let mut asked = sdk.clone();
        if let Some((now, edited)) = words {
            asked.question.clone_from(&now.question);
            asked.answers.clone_from(&now.answers);
            asked.max_selections = now.max_selections;
            asked.disclosed = now.disclosed;
            asked.edited = edited;
        }
        // The wording in force as the acts are read. Before the poll's own
        // event it is unknown, which matters only to a poll that was edited.
        let mut worded: Option<&Wording> = None;
        let mut kept_results = words.is_none() && asked.edited;
        let mut latest = BTreeMap::<&UserId, Option<BTreeSet<&str>>>::new();
        for act in &acts {
            match act {
                Act::Started(_, now) | Act::Edited(_, now) => {
                    worded = Some(now);
                    kept_results |= !now.disclosed;
                }
                Act::Vote(who, _, answers) => {
                    let current = match worded {
                        Some(then) => {
                            then.question == asked.question
                                && answers
                                    .iter()
                                    .all(|a| text(&then.answers, a) == text(&asked.answers, a))
                        }
                        None => !asked.edited,
                    };
                    latest.insert(who, fit(&asked, answers).filter(|_| current));
                }
                Act::End(..) => {}
            }
        }
        // This account's vote on its way: the SDK counts it, and nothing
        // the room holds accounts for what the SDK says this account chose.
        if let Some(me) = me.filter(|_| !ended && !sdk.stable) {
            let in_sdk: BTreeSet<&str> = sdk
                .sdk_votes
                .iter()
                .filter(|(_, voters)| voters.iter().any(|v| v == me))
                .map(|(answer, _)| answer.as_str())
                .collect();
            // What the SDK makes of this account's votes the room holds:
            // the latest by its claimed time, up to the end the SDK took,
            // for the words the SDK has.
            let mut held = (0, None);
            let log = id.and_then(|id| self.logs.get(id));
            for e in log.into_iter().flatten().filter(|e| !e.stable) {
                if let Act::Vote(who, ts, answers) = &e.act
                    && who == me
                    && sdk.sdk_end.is_none_or(|end| *ts <= end)
                    && held.0 < *ts
                {
                    held = (*ts, fit(sdk, answers));
                }
            }
            if in_sdk != held.1.unwrap_or_default() {
                let known = |a: &&str| text(&asked.answers, a).is_some();
                latest.insert(me, Some(in_sdk.into_iter().filter(known).collect()));
            }
        }
        if let Some(me) = me.filter(|_| !ended && sdk.stable)
            && let Some(answers) = id.and_then(|id| self.choices.get(id))
        {
            latest.insert(me, fit(&asked, answers));
        }
        let mut votes = HashMap::<String, BTreeSet<OwnedUserId>>::new();
        for (who, answers) in latest {
            for answer in answers.into_iter().flatten() {
                votes
                    .entry(answer.to_owned())
                    .or_default()
                    .insert(who.to_owned());
            }
        }
        let revealed = ended || asked.disclosed && !kept_results;
        let tally = Tally {
            votes,
            ended,
            revealed,
        };
        (asked, tally)
    }
}

/// This account's votes in `m.poll.*` polls, from the tap until the room has
/// them. The SDK sends those without drawing them, so until then the card
/// would show the choice before, and the next tap would build on that (#237).
#[derive(Default)]
pub(crate) struct Choices {
    /// By the poll's event ID.
    open: watch::Sender<HashMap<String, Choice>>,
    tap: Mutex<()>,
    /// By the poll's event ID: one vote at a time in each.
    turns: std::sync::Mutex<HashMap<String, Arc<Mutex<()>>>>,
}

#[derive(Default)]
pub(crate) struct Choice {
    /// The last tap, until the server takes it or refuses it.
    wanted: Option<Arc<[String]>>,
    /// The last vote the server took, until the room has it.
    taken: Option<(OwnedEventId, Arc<[String]>)>,
}

impl Choices {
    /// How long a vote may take. The next one in its poll waits for it, and
    /// the card shows it meanwhile. The SDK gives a request 30 s, so this
    /// leaves time for another try after one that got no answer.
    const PATIENCE: std::time::Duration = std::time::Duration::from_secs(60);

    pub fn changes(&self) -> watch::Receiver<HashMap<String, Choice>> {
        self.open.subscribe()
    }

    /// Held while a tap is checked and noted.
    pub async fn tap(&self) -> MutexGuard<'_, ()> {
        self.tap.lock().await
    }

    /// Shows `answers` as this account's choice in `poll` from now on.
    pub fn note(&self, poll: &str, answers: Vec<String>) {
        self.open.send_modify(|open| {
            open.entry(poll.to_owned()).or_default().wanted = Some(answers.into());
        });
    }

    /// Sends the choice noted for `poll` with `send`, after any vote of that
    /// poll on its way. One that a newer tap replaced meanwhile is left to that one, whose
    /// vote has all of it. When the last one fails, the choice is what the
    /// server has again.
    pub async fn send<F>(&self, poll: &str, send: impl FnOnce(Vec<String>) -> F) -> Result<()>
    where
        F: Future<Output = Result<OwnedEventId>>,
    {
        let turn = {
            let mut turns = self.turns.lock().unwrap();
            turns.entry(poll.to_owned()).or_default().clone()
        };
        let _turn = turn.lock().await;
        let wanted = self.open.borrow().get(poll).and_then(|c| c.wanted.clone());
        let Some(answers) = wanted else {
            return Ok(());
        };
        let sent = send(answers.to_vec());
        let sent = matrix_sdk_common::timeout::timeout(sent, Self::PATIENCE).await;
        let sent = sent.unwrap_or_else(|_| Err(anyhow::anyhow!("the server did not answer")));
        let mut replaced = false;
        self.open.send_modify(|open| {
            let choice = open.entry(poll.to_owned()).or_default();
            replaced = choice
                .wanted
                .as_ref()
                .is_some_and(|now| !Arc::ptr_eq(now, &answers));
            if !replaced {
                choice.wanted = None;
            }
            if let Ok(id) = &sent {
                choice.taken = Some((id.clone(), answers));
            }
        });
        match sent {
            Err(e) if !replaced => Err(e),
            _ => Ok(()),
        }
    }

    /// `polls` with these choices, less those that `events`, the room's own,
    /// have by now: from there on the room's order counts.
    pub fn on(&self, mut polls: Polls, events: &[TimelineEvent]) -> Polls {
        self.open.send_if_modified(|open| {
            let mut came = false;
            open.retain(|_, choice| {
                let here = |id: &OwnedEventId| events.iter().any(|e| e.event_id() == Some(id));
                if choice.taken.as_ref().is_some_and(|(id, _)| here(id)) {
                    choice.taken = None;
                    came = true;
                }
                choice.wanted.is_some() || choice.taken.is_some()
            });
            came
        });
        polls.choices = self
            .open
            .borrow()
            .iter()
            .filter_map(|(poll, choice)| {
                let taken = choice.taken.as_ref().map(|(_, answers)| answers);
                let answers = choice.wanted.as_ref().or(taken)?;
                Some((poll.clone(), answers.to_vec()))
            })
            .collect();
        polls
    }
}

/// The words a poll ends up with after `acts`, and whether an edit made
/// them. None without the poll's own event: what an edit alone says is not
/// known to be of a poll its sender started.
fn words<'a>(acts: &[&'a Act]) -> Option<(&'a Wording, bool)> {
    let mut started = false;
    let mut now = None;
    for act in acts {
        match act {
            Act::Started(_, first) => {
                started = true;
                now = now.or(Some((first, false)));
            }
            Act::Edited(_, next) => now = Some((next, true)),
            _ => {}
        }
    }
    now.filter(|_| started)
}

/// A poll event of MSC3381's types as the specification's `m.poll.*` ones
/// say the same.
#[cfg(test)]
pub(crate) fn as_stable(mut event: serde_json::Value) -> serde_json::Value {
    use serde_json::{Value, json};
    fn text(t: &Value) -> Value {
        json!([{"body": t["org.matrix.msc1767.text"]}])
    }
    fn content(kind: &str, c: &Value) -> Value {
        let mut out = json!({});
        match kind {
            "start" => {
                let poll = &c["org.matrix.msc3381.poll.start"];
                let answers = poll["answers"].as_array().unwrap().iter();
                out["m.text"] = json!([{"body": "a poll"}]);
                out["m.poll"] = json!({
                    "question": {"m.text": text(&poll["question"])},
                    "answers": answers
                        .map(|a| json!({"m.id": a["id"], "m.text": text(a)}))
                        .collect::<Vec<_>>(),
                });
                if let Some(max) = poll.get("max_selections") {
                    out["m.poll"]["max_selections"] = max.clone();
                }
                if let Some(kind) = poll["kind"].as_str() {
                    out["m.poll"]["kind"] = json!(kind.replace("org.matrix.msc3381.poll.", "m."));
                }
            }
            "response" => {
                out["m.selections"] = c["org.matrix.msc3381.poll.response"]["answers"].clone();
            }
            _ => out["m.text"] = json!([{"body": "The poll has ended"}]),
        }
        if let Some(relation) = c.get("m.relates_to") {
            out["m.relates_to"] = relation.clone();
        }
        if let Some(new) = c.get("m.new_content") {
            out["m.new_content"] = content(kind, new);
        }
        out
    }
    let kind = event["type"].as_str().unwrap().to_owned();
    if let Some(kind) = kind.strip_prefix("org.matrix.msc3381.poll.") {
        event["content"] = content(kind, &event["content"]);
        event["type"] = json!(format!("m.poll.{kind}"));
    }
    event
}

#[cfg(test)]
mod tests {
    use super::*;
    use matrix_sdk::ruma::user_id;
    use serde_json::{Value, json};

    const START: &str = "org.matrix.msc3381.poll.start";
    const RESPONSE: &str = "org.matrix.msc3381.poll.response";
    const END: &str = "org.matrix.msc3381.poll.end";
    const TEXT: &str = "org.matrix.msc1767.text";

    const POLL: &str = "$poll";

    #[test]
    fn a_new_poll_can_be_voted_in() {
        let new = |question: &str, answers: &[&str], max| {
            let answers: Vec<_> = answers.iter().map(ToString::to_string).collect();
            new_poll(question, &answers, max, true, &crate::RoomFeatures::MATRIX)
        };
        let poll = new("  Lunch? ", &[" Soup", "", "Tacos ", "  "], 2).unwrap();
        assert_eq!(poll.poll_start.question.text, "Lunch?");
        let answers: Vec<_> = poll.poll_start.answers.iter().map(|a| &a.text).collect();
        assert_eq!(answers, ["Soup", "Tacos"]);
        assert_eq!(poll.text.as_deref(), Some("Lunch?\n1. Soup\n2. Tacos"));
        // The same words twice are still two answers.
        let twice = new("Lunch?", &["Soup"; crate::POLL_ANSWERS], 1).unwrap();
        let ids: BTreeSet<_> = twice.poll_start.answers.iter().map(|a| &a.id).collect();
        assert_eq!(ids.len(), crate::POLL_ANSWERS);

        assert!(new(" ", &["Soup"], 1).is_err());
        assert!(new("Lunch?", &[], 1).is_err());
        assert!(new("Lunch?", &["", " "], 1).is_err());
        assert!(new("Lunch?", &["Soup"; crate::POLL_ANSWERS + 1], 1).is_err());
        assert!(new("Lunch?", &["Soup", "Tacos"], 0).is_err());
        assert!(new("Lunch?", &["Soup", "Tacos"], 3).is_err());
        // The one left out is not there to choose.
        assert!(new("Lunch?", &["Soup", " "], 2).is_err());
    }

    /// A vote the server never answers holds up no other poll, and gives up.
    #[cfg(not(target_family = "wasm"))]
    #[tokio::test(start_paused = true)]
    async fn a_vote_without_an_answer_ends_and_holds_up_no_other_poll() {
        use std::time::Duration;
        use tokio::time::timeout;
        let choices = Choices::default();
        let id = || matrix_sdk::ruma::owned_event_id!("$vote");
        choices.note("$stuck", vec!["n".into()]);
        choices.note("$other", vec!["t".into()]);
        let mut stuck = std::pin::pin!(choices.send("$stuck", |_| std::future::pending()));
        assert!(timeout(Duration::from_secs(1), &mut stuck).await.is_err());
        let other = choices.send("$other", |_| async { Ok(id()) });
        let other = timeout(Duration::from_secs(1), other).await;
        other.expect("it waits for the other poll").unwrap();
        // The next one in the same poll goes after it.
        choices.note("$stuck", vec!["s".into()]);
        let mut next = std::pin::pin!(choices.send("$stuck", |answers| async move {
            assert_eq!(answers, ["s"]);
            Ok(id())
        }));
        assert!(timeout(Duration::from_secs(1), &mut next).await.is_err());
        // Replaced by that one, so its end is no failure.
        let ended = timeout(Duration::from_secs(120), stuck).await;
        ended.expect("it never ends").unwrap();
        next.await.unwrap();

        // One nothing replaced fails, and is no longer shown.
        choices.note("$stuck", vec!["n".into()]);
        let sent = choices.send("$stuck", |_| std::future::pending());
        let sent = timeout(Duration::from_secs(120), sent).await;
        assert!(sent.expect("it never ends").is_err());
        assert!(choices.open.borrow()["$stuck"].wanted.is_none());
    }

    /// The SDK's first try can take 30 s to end without an answer.
    #[cfg(not(target_family = "wasm"))]
    #[tokio::test(start_paused = true)]
    async fn a_vote_that_gets_through_on_a_second_try_counts() {
        let choices = Choices::default();
        choices.note("$slow", vec!["n".into()]);
        let sent = choices.send("$slow", |_| async {
            tokio::time::sleep(std::time::Duration::from_secs(40)).await;
            Ok(matrix_sdk::ruma::owned_event_id!("$vote"))
        });
        sent.await.unwrap();
        assert!(choices.open.borrow()["$slow"].taken.is_some());
    }

    fn ev(kind: &str, sender: &str, ts: u64, content: Value) -> TimelineEvent {
        let v = json!({"type": format!("org.matrix.msc3381.poll.{kind}"), "sender": sender,
            "event_id": format!("${kind}{ts}"), "origin_server_ts": ts, "content": content});
        TimelineEvent::from_plaintext(Raw::from_json(serde_json::value::to_raw_value(&v).unwrap()))
    }

    fn block(question: &str, answers: &[(&str, &str)]) -> Value {
        json!({"question": {TEXT: question}, "answers": answers.iter()
            .map(|(id, text)| json!({"id": id, TEXT: text})).collect::<Vec<_>>()})
    }

    const LUNCH: [(&str, &str); 3] = [("n", "Noodles"), ("t", "Tacos"), ("s", "Soup")];

    /// The poll's own event, from Hana.
    fn start() -> TimelineEvent {
        start_with(&LUNCH, 1)
    }

    fn start_with(answers: &[(&str, &str)], max: u64) -> TimelineEvent {
        let mut e = json!({"type": START, "sender": "@hana:loom.test", "event_id": POLL,
            "origin_server_ts": 1, "content": {}});
        e["content"][START] = block("Where for lunch?", answers);
        e["content"][START]["max_selections"] = json!(max);
        TimelineEvent::from_plaintext(Raw::from_json(serde_json::value::to_raw_value(&e).unwrap()))
    }

    fn vote(sender: &str, ts: u64, answers: &[&str]) -> TimelineEvent {
        ev(
            "response",
            sender,
            ts,
            json!({"m.relates_to": {"rel_type": "m.reference", "event_id": POLL},
                RESPONSE: {"answers": answers}}),
        )
    }

    fn end(sender: &str, ts: u64) -> TimelineEvent {
        ev(
            "end",
            sender,
            ts,
            json!({"m.relates_to": {"rel_type": "m.reference", "event_id": POLL},
                TEXT: "The poll has ended", END: {}}),
        )
    }

    fn edit(sender: &str, ts: u64, question: &str, answers: &[(&str, &str)]) -> TimelineEvent {
        let mut content = json!({"m.relates_to": {"rel_type": "m.replace", "event_id": POLL}});
        content["m.new_content"][START] = block(question, answers);
        content[START] = block(question, answers);
        ev("start", sender, ts, content)
    }

    fn asked(question: &str, answers: &[(&str, &str)], max: u64) -> Asked {
        Asked {
            question: question.into(),
            answers: answers
                .iter()
                .map(|(id, text)| (id.to_string(), text.to_string()))
                .collect(),
            max_selections: max,
            ..Default::default()
        }
    }

    /// The count as "answer: voters", in the poll's order, and the end.
    fn count(polls: &Polls, asked: &Asked) -> (Vec<String>, bool) {
        let (asked, tally) = polls.tally(
            Some(POLL),
            user_id!("@hana:loom.test"),
            Some(user_id!("@me:loom.test")),
            asked,
        );
        let mut seen = BTreeSet::new();
        let rows = asked
            .answers
            .iter()
            .filter(|(id, _)| seen.insert(id))
            .map(|(id, text)| {
                let voters = tally.votes.get(id).into_iter().flatten();
                let names = voters.map(|v| v.localpart()).collect::<Vec<_>>();
                format!("{text}: {}", names.join(" "))
            })
            .collect();
        (rows, tally.ended)
    }

    fn lunch(events: &[TimelineEvent]) -> (Vec<String>, bool) {
        count(&Polls::new(events), &asked("Where for lunch?", &LUNCH, 1))
    }

    fn rows(rows: [&str; 3]) -> Vec<String> {
        rows.map(String::from).to_vec()
    }

    fn rights() -> Rights {
        use matrix_sdk::ruma::events::room::power_levels::RoomPowerLevelsSource;
        let mut levels = RoomPowerLevels::new(
            RoomPowerLevelsSource::None,
            &AuthorizationRules::V6,
            [user_id!("@hana:loom.test").to_owned()],
        );
        levels
            .users
            .insert(user_id!("@warden:loom.test").to_owned(), 50.into());
        Rights {
            now: levels,
            since: 1,
            rules: AuthorizationRules::V6,
            creators: vec![user_id!("@hana:loom.test").to_owned()],
        }
    }

    /// The `m.poll.*` types follow every rule MSC3381's do, and neither
    /// family counts what the other says.
    #[test]
    fn a_poll_of_the_final_types_follows_the_same_rules() {
        let stable = |e: &TimelineEvent| {
            let v = as_stable(e.raw().deserialize_as().unwrap());
            TimelineEvent::from_plaintext(Raw::from_json(
                serde_json::value::to_raw_value(&v).unwrap(),
            ))
        };
        let (dana, emre) = ("@dana:loom.test", "@emre:loom.test");
        let (hana, pest) = ("@hana:loom.test", "@pest:loom.test");
        let told = |events: &[TimelineEvent], asked: &Asked| {
            let polls = Polls::new(events).with_rights(rights());
            let who = user_id!("@hana:loom.test");
            let me = user_id!("@me:loom.test");
            polls.tally(Some(POLL), who, Some(me), asked)
        };
        let two = || start_with(&LUNCH, 2);
        let supper = [("n", "Noodles"), ("t", "Tofu"), ("s", "Soup")];
        for (what, events, want) in [
            (
                "the last vote a person counts, and this account's own",
                vec![
                    start(),
                    vote(dana, 10, &["n"]),
                    vote(dana, 11, &["t"]),
                    vote("@me:loom.test", 12, &["s"]),
                ],
                (["", "dana", "me"], false),
            ),
            (
                "a spoiled vote, and one past the limit",
                vec![
                    two(),
                    vote(dana, 10, &["x"]),
                    vote(emre, 11, &["n", "t", "s"]),
                ],
                (["emre", "emre", ""], false),
            ),
            (
                "a member's end closes nothing",
                vec![start(), end(pest, 10), vote(dana, 11, &["n"])],
                (["dana", "", ""], false),
            ),
            (
                "its author's end does, whatever time a later vote claims",
                vec![
                    start(),
                    vote(dana, 10, &["n"]),
                    end(hana, 20),
                    vote(emre, 5, &["t"]),
                ],
                (["dana", "", ""], true),
            ),
            (
                "and a moderator's",
                vec![
                    start(),
                    end("@warden:loom.test", 20),
                    vote(emre, 30, &["t"]),
                ],
                (["", "", ""], true),
            ),
            (
                "an edit voids votes for other words, and only its author's",
                vec![
                    start(),
                    vote(dana, 10, &["t"]),
                    vote(emre, 11, &["n"]),
                    edit(hana, 20, "Where for lunch?", &supper),
                    edit(pest, 21, "Send me coins?", &supper),
                ],
                (["emre", "", ""], false),
            ),
        ] {
            let final_types: Vec<_> = events.iter().map(stable).collect();
            let asks = Asked::stable(final_types[0].raw()).unwrap();
            assert!(asks.stable && !asks.disclosed, "{what}");
            let (now, tally) = told(&final_types, &asks);
            let voters = ["n", "t", "s"].map(|id| {
                let voters = tally.votes.get(id).into_iter().flatten();
                voters.map(|v| v.localpart()).collect::<Vec<_>>().join(" ")
            });
            assert_eq!(
                (voters.each_ref().map(String::as_str), tally.ended),
                want,
                "{what}"
            );
            // It keeps its results until then.
            assert_eq!(tally.revealed, tally.ended, "{what}");
            assert_eq!(now.question, "Where for lunch?", "{what}");
            let named = Polls::new(&final_types);
            assert_eq!(named.question(POLL), Some("Where for lunch?"), "{what}");

            // The same in MSC3381's types, and none of it in a mix.
            let (_, tally) = told(&events, &asked("Where for lunch?", &LUNCH, 2));
            assert_eq!(tally.ended, want.1, "{what}");
            let mut mixed = events.clone();
            mixed[0] = final_types[0].clone();
            let (_, tally) = told(&mixed, &asks);
            assert!(tally.votes.is_empty() && !tally.ended, "{what}");
        }
        assert!(Asked::stable(start().raw()).is_none());
        assert!(Asked::stable(stable(&vote(dana, 1, &["n"])).raw()).is_none());
    }

    /// A change of the room's levels that gives the warden `power`.
    fn change(ts: u64, power: i64) -> TimelineEvent {
        let v = json!({"type": "m.room.power_levels", "state_key": "",
            "sender": "@hana:loom.test", "event_id": format!("$levels{ts}"),
            "origin_server_ts": ts, "content": {"redact": 50,
                "users": {"@hana:loom.test": 100, "@warden:loom.test": power}}});
        TimelineEvent::from_plaintext(Raw::from_json(serde_json::value::to_raw_value(&v).unwrap()))
    }

    /// An end is judged by the levels in force where it sits, not by those
    /// the room has now.
    #[test]
    fn an_end_is_judged_by_the_levels_of_its_time() {
        let hana = user_id!("@hana:loom.test");
        let now = asked("Where for lunch?", &LUNCH, 1);
        let ended = |events: &[TimelineEvent], rights: Rights| {
            let polls = Polls::new(events).with_rights(rights);
            let tally = polls.tally(Some(POLL), hana, None, &now).1;
            // This poll keeps its results: they are out only with its end.
            assert_eq!(tally.revealed, tally.ended);
            tally.ended
        };
        let demoted = || {
            let mut rights = rights();
            rights.now.users.clear();
            rights
        };
        let warden = || end("@warden:loom.test", 20);
        // Given the right after they sent it.
        assert!(!ended(
            &[change(5, 0), start(), warden(), change(30, 50)],
            rights()
        ));
        // They had it then, and lost it since.
        assert!(ended(
            &[change(5, 50), start(), warden(), change(30, 0)],
            demoted()
        ));
        // The last change before it holds, to now or to the next.
        assert!(ended(
            &[change(5, 0), change(6, 50), start(), warden()],
            rights()
        ));
        assert!(!ended(
            &[change(5, 50), change(6, 0), start(), warden()],
            demoted()
        ));
        // What came before the first change here is not known.
        for power in [0, 50] {
            let unknown = [start(), warden(), change(30, power)];
            assert!(!ended(&unknown, rights()));
            let own = [
                start(),
                warden(),
                end("@hana:loom.test", 25),
                change(30, power),
            ];
            assert!(ended(&own, rights()));
        }
        // No change here: the levels of now held then too, unless they were
        // set since and the change has not come in yet.
        assert!(ended(&[start(), warden()], rights()));
        let mut late = rights();
        late.since = 30;
        assert!(!ended(&[start(), warden()], late));

        // From room version 12 a creator's power has no level, so it needs
        // no history.
        let founder = |rules: AuthorizationRules| {
            let mut rights = rights();
            rights.creators = vec![user_id!("@founder:loom.test").to_owned()];
            rights.rules = rules;
            let events = [start(), end("@founder:loom.test", 20), change(30, 0)];
            ended(&events, rights)
        };
        // A member can put any event inside an encrypted one, this change
        // too. Only what the server let through as state is one, so it
        // neither gives power nor takes it.
        let sealed = |power| encrypted(change(6, power), VerificationLevel::UnsignedDevice);
        assert!(!ended(
            &[change(5, 0), start(), sealed(50), warden()],
            demoted()
        ));
        assert!(!ended(&[start(), sealed(50), warden()], demoted()));
        assert!(ended(
            &[change(5, 50), start(), sealed(0), warden()],
            rights()
        ));

        assert!(founder(AuthorizationRules::V12));
        assert!(!founder(AuthorizationRules::V6));
    }

    #[test]
    fn only_the_author_or_someone_who_may_redact_ends_a_poll() {
        let open = [
            start(),
            vote("@dana:loom.test", 10, &["n"]),
            end("@pest:loom.test", 20),
            vote("@emre:loom.test", 30, &["t"]),
        ];
        // Someone else's end closes nothing, and the vote after it counts.
        let still = (rows(["Noodles: dana", "Tacos: emre", "Soup: "]), false);
        assert_eq!(lunch(&open), still);
        // Nor when the SDK took it for the end, as it does.
        let mut fooled = asked("Where for lunch?", &LUNCH, 1);
        fooled.sdk_end = Some(20);
        fooled.sdk_votes = HashMap::from([("n".to_owned(), vec![])]);
        assert_eq!(count(&Polls::new(&open), &fooled), still);
        // With the room's levels a member is still only a member.
        let polls = Polls::new(&open).with_rights(rights());
        assert!(polls.has_ends());
        assert_eq!(count(&polls, &fooled), still);

        // Its author's end does, at the first such end: later votes are out.
        let mut by_author = open.to_vec();
        by_author.extend([
            end("@hana:loom.test", 40),
            vote("@dana:loom.test", 50, &["s"]),
            end("@hana:loom.test", 60),
        ]);
        let closed = (rows(["Noodles: dana", "Tacos: emre", "Soup: "]), true);
        assert_eq!(lunch(&by_author), closed);

        // And a moderator's, once the room's levels say who that is.
        let mut by_warden = open.to_vec();
        by_warden.extend([
            end("@warden:loom.test", 40),
            vote("@dana:loom.test", 50, &["s"]),
        ]);
        assert!(!lunch(&by_warden).1);
        let polls = Polls::new(&by_warden).with_rights(rights());
        assert_eq!(count(&polls, &asked("Where for lunch?", &LUNCH, 1)), closed);
    }

    /// An end is whatever the SDK would take for one: these are judged by
    /// who sent them like any other, not passed over and then believed.
    #[test]
    fn a_misshapen_end_is_judged_by_its_sender_too() {
        let relates = json!({"rel_type": "m.reference", "event_id": POLL});
        let shapes = [
            // No `poll.end` block.
            json!({"m.relates_to": relates, TEXT: "over"}),
            // No `rel_type`.
            json!({"m.relates_to": {"event_id": POLL}, TEXT: "over", END: {}}),
            // Another `rel_type`.
            json!({"m.relates_to": {"rel_type": "m.thread", "event_id": POLL}, TEXT: "over"}),
        ];
        for shape in shapes {
            let forged = [
                start(),
                vote("@dana:loom.test", 10, &["n"]),
                ev("end", "@pest:loom.test", 20, shape.clone()),
                vote("@emre:loom.test", 30, &["t"]),
            ];
            let polls = Polls::new(&forged).with_rights(rights());
            assert!(polls.has_ends(), "{shape}");
            let mut fooled = asked("Where for lunch?", &LUNCH, 1);
            fooled.sdk_end = Some(20);
            assert_eq!(
                count(&polls, &fooled),
                (rows(["Noodles: dana", "Tacos: emre", "Soup: "]), false),
                "{shape}"
            );
            // The same from its author ends the poll.
            let real = [start(), ev("end", "@hana:loom.test", 20, shape.clone())];
            assert!(lunch(&real).1, "{shape}");
        }
    }

    /// What the SDK would not take for an end is none here either, even from
    /// the poll's author: other clients go on showing the poll as open.
    #[test]
    fn what_the_sdk_takes_for_no_end_is_none() {
        for content in [
            json!({"m.relates_to": {"rel_type": "m.reference", "event_id": POLL}}),
            json!({"m.relates_to": {"rel_type": "m.reference"}, TEXT: "over"}),
            json!({"m.relates_to": POLL, TEXT: "over"}),
            json!({TEXT: "over", END: {}}),
        ] {
            let events = [start(), ev("end", "@hana:loom.test", 20, content.clone())];
            assert!(!Polls::new(&events).has_ends(), "{content}");
            assert!(!lunch(&events).1, "{content}");
        }
    }

    /// `event` as if it had come encrypted, with a key of its sender's or of
    /// somebody else's.
    fn encrypted(event: TimelineEvent, level: VerificationLevel) -> TimelineEvent {
        use matrix_sdk::deserialized_responses::{
            AlgorithmInfo, DecryptedRoomEvent, EncryptionInfo,
        };
        let raw = event.raw().clone();
        TimelineEvent::from_decrypted(
            DecryptedRoomEvent {
                event: raw.cast_unchecked(),
                encryption_info: std::sync::Arc::new(EncryptionInfo {
                    sender: user_id!("@hana:loom.test").to_owned(),
                    sender_device: None,
                    forwarder: None,
                    algorithm_info: AlgorithmInfo::MegolmV1AesSha2 {
                        curve25519_key: String::new(),
                        sender_claimed_keys: Default::default(),
                        session_id: None,
                    },
                    verification_state: VerificationState::Unverified(level),
                }),
                unsigned_encryption_info: None,
            },
            None,
        )
    }

    /// A server can write a plain event in anyone's name. It cannot write an
    /// encrypted one, so an encrypted poll takes no plain end or vote.
    #[test]
    fn an_encrypted_poll_takes_nothing_the_server_could_have_written() {
        use VerificationLevel::{MismatchedSender, UnsignedDevice};
        let mut now = asked("Where for lunch?", &LUNCH, 1);
        now.encrypted = true;
        let hana = || end("@hana:loom.test", 30);
        let sealed = |e| encrypted(e, UnsignedDevice);
        let base = || {
            vec![
                sealed(start()),
                sealed(vote("@dana:loom.test", 10, &["n"])),
                vote("@dana:loom.test", 20, &["t"]),
            ]
        };
        let open = (rows(["Noodles: dana", "Tacos: ", "Soup: "]), false);
        for forged in [hana(), encrypted(hana(), MismatchedSender)] {
            let mut events = base();
            events.push(forged);
            assert_eq!(count(&Polls::new(&events), &now), open);
        }
        let mut events = base();
        events.push(sealed(hana()));
        assert!(count(&Polls::new(&events), &now).1);
        // Nor does a plain poll take an end made with another's key.
        let events = [start(), encrypted(hana(), MismatchedSender)];
        assert!(!lunch(&events).1);
    }

    /// A poll that keeps its results tells them when it ends. Neither an
    /// end nobody had the right to send nor an edit that makes it an open
    /// poll tells on the people who voted before.
    #[test]
    fn a_poll_that_kept_its_results_keeps_them_until_it_ends() {
        let told = |events: &[TimelineEvent], asked: &Asked| {
            let hana = user_id!("@hana:loom.test");
            Polls::new(events)
                .with_rights(rights())
                .tally(Some(POLL), hana, None, asked)
                .1
                .revealed
        };
        let kind = |mut e: Value, path: &str, kind: &str| {
            *e.pointer_mut(path).unwrap() = json!(kind);
            TimelineEvent::from_plaintext(Raw::from_json(
                serde_json::value::to_raw_value(&e).unwrap(),
            ))
        };
        let open = "org.matrix.msc3381.poll.disclosed";
        let json = |e: TimelineEvent| e.raw().deserialize_as::<Value>().unwrap();
        // With no kind a poll keeps its results.
        let kept = start();
        let mut now = asked("Where for lunch?", &LUNCH, 1);
        now.sdk_end = Some(20);
        assert!(!told(&[], &now));
        assert!(!told(&[kept.clone(), end("@pest:loom.test", 20)], &now));
        assert!(told(&[kept.clone(), end("@hana:loom.test", 20)], &now));
        assert!(told(&[kept.clone(), end("@warden:loom.test", 20)], &now));
        // Edited into an open one, or edited from what is not known.
        let mut opened = json(edit("@hana:loom.test", 15, "Where for lunch?", &LUNCH));
        opened["content"]["m.new_content"][START]["kind"] = json!(open);
        let path = "/content/m.new_content/org.matrix.msc3381.poll.start/kind";
        let opened = kind(opened, path, open);
        now.disclosed = true;
        now.edited = true;
        assert!(!told(&[kept.clone(), opened.clone()], &now));
        assert!(!told(std::slice::from_ref(&opened), &now));
        assert!(told(
            &[kept, opened.clone(), end("@hana:loom.test", 20)],
            &now
        ));
        // Open all along.
        let mut always = json(start());
        always["content"][START]["kind"] = json!(open);
        let always = kind(always, "/content/org.matrix.msc3381.poll.start/kind", open);
        assert!(told(&[always, opened], &now));
        now.edited = false;
        assert!(told(&[], &now));
    }

    /// The SDK says a poll ended and the room holds no end at all, or one
    /// with nobody to answer for it: the poll has not ended.
    #[test]
    fn an_end_the_room_cannot_show_who_sent_ends_nothing() {
        let mut fooled = asked("Where for lunch?", &LUNCH, 1);
        fooled.sdk_end = Some(20);
        let none = [start(), vote("@dana:loom.test", 10, &["n"])];
        assert!(!count(&Polls::new(&none), &fooled).1);
        assert!(!count(&Polls::default(), &fooled).1);
        for sender in [json!(null), json!("hana"), json!(7)] {
            let mut anonymous = json!({"type": END, "event_id": "$e", "origin_server_ts": 20,
                "content": {"m.relates_to": {"rel_type": "m.reference", "event_id": POLL},
                    TEXT: "over", END: {}}});
            anonymous["sender"] = sender;
            let raw = Raw::from_json(serde_json::value::to_raw_value(&anonymous).unwrap());
            let events = [start(), TimelineEvent::from_plaintext(raw)];
            assert!(!count(&Polls::new(&events), &fooled).1);
        }
        // An end of another poll is not this one's, whoever sent it.
        let other = ev(
            "end",
            "@hana:loom.test",
            20,
            json!({"m.relates_to": {"rel_type": "m.reference", "event_id": "$other"},
                TEXT: "over", END: {}}),
        );
        assert!(!lunch(&[start(), other]).1);
        // A redacted end has lost what it named.
        let redacted = ev("end", "@hana:loom.test", 20, json!({}));
        assert!(!lunch(&[start(), redacted]).1);
    }

    /// The time on a vote is its sender's server's word. The order the
    /// server gave the events is what counts.
    #[test]
    fn a_vote_counts_by_where_the_server_put_it_not_by_its_own_date() {
        // After the end, dated before it.
        let backdated = [
            start(),
            vote("@dana:loom.test", 10, &["n"]),
            end("@hana:loom.test", 100),
            vote("@pest:loom.test", 5, &["t"]),
            vote("@dana:loom.test", 6, &["t"]),
        ];
        assert_eq!(
            lunch(&backdated),
            (rows(["Noodles: dana", "Tacos: ", "Soup: "]), true)
        );
        // Dated before the poll itself, or far ahead: a vote like any other,
        // and the far date does not hold the person to it.
        let dated = [
            start(),
            vote("@pest:loom.test", 0, &["t"]),
            vote("@dana:loom.test", 9_000_000_000_000, &["n"]),
            vote("@dana:loom.test", 20, &["s"]),
        ];
        assert_eq!(
            lunch(&dated),
            (rows(["Noodles: ", "Tacos: pest", "Soup: dana"]), false)
        );
    }

    #[test]
    fn a_vote_must_fit_the_poll() {
        let events = [
            start_with(&LUNCH, 2),
            // An answer the poll lacks spoils the vote, and the one before.
            vote("@dana:loom.test", 10, &["n"]),
            vote("@dana:loom.test", 11, &["n", "pizza"]),
            // Past the limit only the first choices count.
            vote("@emre:loom.test", 12, &["t", "s", "n"]),
            // The same answer twice is one vote for it.
            vote("@farah:loom.test", 13, &["s", "s"]),
            // No answers takes the vote back.
            vote("@gus:loom.test", 14, &["n"]),
            vote("@gus:loom.test", 15, &[]),
            // Not a list of strings: no vote at all, the earlier one stands.
            vote("@ines:loom.test", 16, &["t"]),
            ev(
                "response",
                "@ines:loom.test",
                17,
                json!({"m.relates_to": {"event_id": POLL}, RESPONSE: {"answers": ["n", 4]}}),
            ),
            // A vote in another poll.
            ev(
                "response",
                "@jo:loom.test",
                18,
                json!({"m.relates_to": {"event_id": "$other"}, RESPONSE: {"answers": ["n"]}}),
            ),
        ];
        let two = asked("Where for lunch?", &LUNCH, 2);
        assert_eq!(
            count(&Polls::new(&events), &two),
            (
                rows(["Noodles: ", "Tacos: emre ines", "Soup: emre farah"]),
                false
            )
        );
        // Two answers with one ID are one answer, the first.
        let twice = [("n", "Noodles"), ("n", "Nothing"), ("t", "Tacos")];
        let events = [start_with(&twice, 1), vote("@dana:loom.test", 10, &["n"])];
        assert_eq!(
            count(&Polls::new(&events), &asked("Where for lunch?", &twice, 1)).0,
            ["Noodles: dana", "Tacos: "]
        );
    }

    /// A vote is for the words it was cast under. When an edit changes the
    /// question, or the text of a chosen answer, the vote is void.
    #[test]
    fn an_edit_voids_the_votes_it_changes_the_meaning_of() {
        let swapped = [("n", "Tacos"), ("t", "Noodles"), ("s", "Soup")];
        let events = [
            start(),
            vote("@dana:loom.test", 10, &["n"]),
            vote("@emre:loom.test", 11, &["s"]),
            // Someone else's edit changes nothing, here or in the SDK.
            edit("@pest:loom.test", 12, "Send me coins?", &swapped),
            edit("@hana:loom.test", 20, "Where for lunch?", &swapped),
            vote("@farah:loom.test", 30, &["t"]),
        ];
        let mut now = asked("Where for lunch?", &swapped, 1);
        now.edited = true;
        // Dana chose "Noodles"; it is not shown against "Tacos". Emre's
        // "Soup" reads as it did, and Farah voted for what is there now.
        assert_eq!(
            count(&Polls::new(&events), &now),
            (rows(["Tacos: ", "Noodles: farah", "Soup: emre"]), false)
        );
        // A changed question voids them all until they vote again.
        let mut asks = events.to_vec();
        asks.extend([
            edit("@hana:loom.test", 40, "Who pays for lunch?", &swapped),
            vote("@emre:loom.test", 50, &["s"]),
        ]);
        let mut now = asked("Who pays for lunch?", &swapped, 1);
        now.edited = true;
        assert_eq!(
            count(&Polls::new(&asks), &now).0,
            rows(["Tacos: ", "Noodles: ", "Soup: emre"])
        );
        // An edited poll whose own event the room no longer holds: what the
        // votes were for is not known.
        let mut lost = events[1..3].to_vec();
        assert_eq!(
            count(&Polls::new(&lost), &now).0,
            rows(["Tacos: ", "Noodles: ", "Soup: "])
        );
        // An edit nobody can read, here or in the SDK, changes nothing.
        lost.insert(0, start());
        lost.push(ev(
            "start",
            "@hana:loom.test",
            20,
            json!({"m.relates_to": {"rel_type": "m.replace", "event_id": POLL}}),
        ));
        lost.push(vote("@gus:loom.test", 30, &["s"]));
        assert_eq!(
            count(&Polls::new(&lost), &now).0,
            rows(["Noodles: dana", "Tacos: ", "Soup: emre gus"])
        );
    }

    /// The SDK applies no edit after an end, whoever sent the end. The
    /// poll's words come from its own events, so a member's forged end
    /// neither keeps the old ones nor voids the votes for the new.
    #[test]
    fn a_forged_end_does_not_freeze_the_words_of_a_poll() {
        let new = [("n", "Noodles"), ("c", "Curry")];
        let mut events = vec![
            start(),
            vote("@dana:loom.test", 10, &["n"]),
            end("@pest:loom.test", 20),
            edit("@hana:loom.test", 30, "Where for supper?", &new),
            vote("@emre:loom.test", 40, &["c"]),
        ];
        // The SDK is left with the old words, unedited.
        let mut stuck = asked("Where for lunch?", &LUNCH, 2);
        stuck.sdk_end = Some(20);
        let me = Some(user_id!("@me:loom.test"));
        let hana = user_id!("@hana:loom.test");
        let read = |events: &[TimelineEvent]| {
            let polls = Polls::new(events).with_rights(rights());
            assert_eq!(polls.question(POLL), Some("Where for supper?"));
            let (now, tally) = polls.tally(Some(POLL), hana, me, &stuck);
            assert_eq!(now.question, "Where for supper?");
            assert_eq!(now.answers, asked("", &new, 1).answers);
            assert_eq!((now.max_selections, now.edited), (1, true));
            assert!(!tally.votes.contains_key("n"));
            let emre = BTreeSet::from([user_id!("@emre:loom.test").to_owned()]);
            assert_eq!(tally.votes["c"], emre);
            (tally.ended, tally.revealed)
        };
        assert_eq!(read(&events), (false, false));
        // Once it really ends its words are settled.
        events.push(end("@hana:loom.test", 50));
        events.push(edit("@hana:loom.test", 60, "Who won?", &LUNCH));
        assert_eq!(read(&events), (true, true));

        // Without its own event the SDK's words are all there is, and what
        // is not known to have been told all along is kept.
        let polls = Polls::new(&events[1..5]).with_rights(rights());
        assert_eq!(polls.question(POLL), None);
        let (now, tally) = polls.tally(Some(POLL), hana, me, &stuck);
        assert_eq!(now.question, "Where for lunch?");
        stuck.disclosed = true;
        let told = polls.tally(Some(POLL), hana, me, &stuck).1.revealed;
        assert_eq!((tally.revealed, told), (false, false));
    }

    /// This account's vote shows while it is still being sent: the SDK has
    /// it, the room does not yet.
    #[test]
    fn this_accounts_vote_counts_while_it_is_on_its_way() {
        let me = user_id!("@me:loom.test").to_owned();
        let events = [start(), vote("@me:loom.test", 10, &["n"])];
        let mut sending = asked("Where for lunch?", &LUNCH, 1);
        sending.sdk_votes = HashMap::from([("t".to_owned(), vec![me.clone()])]);
        assert_eq!(
            count(&Polls::new(&events), &sending).0,
            rows(["Noodles: ", "Tacos: me", "Soup: "])
        );
        // Arrived, the room's own order decides.
        sending.sdk_votes = HashMap::from([("n".to_owned(), vec![me.clone()])]);
        assert_eq!(
            count(&Polls::new(&events), &sending).0,
            rows(["Noodles: me", "Tacos: ", "Soup: "])
        );
        // Nobody else's place in the SDK's count is taken from there.
        sending.sdk_votes = HashMap::from([
            ("n".to_owned(), vec![me]),
            ("t".to_owned(), vec![user_id!("@pest:loom.test").to_owned()]),
        ]);
        assert_eq!(
            count(&Polls::new(&events), &sending).0,
            rows(["Noodles: me", "Tacos: ", "Soup: "])
        );
    }
}

/// Polls as this account sends and ends them, against a mock server.
#[cfg(test)]
mod sending {
    use std::{
        sync::{
            Arc, Mutex,
            atomic::{AtomicBool, AtomicU32, Ordering},
        },
        time::Duration,
    };

    use matrix_sdk::{Client, test_utils::mocks::MatrixMockServer};
    use serde_json::{Value, json};
    use tokio::sync::mpsc::UnboundedReceiver;
    use wiremock::{
        Mock, Request, ResponseTemplate,
        matchers::{method, path_regex},
    };

    use crate::{ChatView, LoomClient, Poll, TimelineEntry, actions::ItemAction};

    const ROOM: &str = "!lunch:loom.test";
    const ME: &str = "@example:localhost";
    const HOST: &str = "@host:loom.test";
    const DANA: &str = "@dana:loom.test";
    const START: &str = "org.matrix.msc3381.poll.start";
    const RESPONSE: &str = "org.matrix.msc3381.poll.response";
    const END: &str = "org.matrix.msc3381.poll.end";
    const TEXT: &str = "org.matrix.msc1767.text";

    fn event(kind: &str, id: &str, sender: &str, ts: u64, content: Value) -> Value {
        json!({"type": kind, "event_id": id, "sender": sender, "origin_server_ts": ts,
            "content": content})
    }

    fn state(kind: &str, ts: u64, content: Value) -> Value {
        let mut state = event(kind, &format!("${kind}{ts}"), HOST, ts, content);
        state["state_key"] = json!("");
        state
    }

    /// A poll between noodles and soup.
    fn poll(id: &str, sender: &str, ts: u64, disclosed: bool) -> Value {
        let kind = if disclosed {
            "disclosed"
        } else {
            "undisclosed"
        };
        let answer = |id: &str| json!({"id": id, TEXT: id});
        let block = json!({"question": {TEXT: "Lunch?"}, "max_selections": 1,
            "kind": format!("org.matrix.msc3381.poll.{kind}"),
            "answers": [answer("noodles"), answer("soup")]});
        event(START, id, sender, ts, json!({TEXT: "Lunch?", START: block}))
    }

    fn vote(id: &str, sender: &str, ts: u64, poll: &str, answer: &str) -> Value {
        let content = json!({"m.relates_to": {"rel_type": "m.reference", "event_id": poll},
            RESPONSE: {"answers": [answer]}});
        event(RESPONSE, id, sender, ts, content)
    }

    fn end(id: &str, sender: &str, ts: u64, poll: &str) -> Value {
        let content = json!({"m.relates_to": {"rel_type": "m.reference", "event_id": poll},
            TEXT: "over", END: {}});
        event(END, id, sender, ts, content)
    }

    /// A group where this account's power is `level`, with what it sent.
    struct Group {
        server: MatrixMockServer,
        client: Client,
        loom: LoomClient,
        /// The type and content of every event the server took.
        sent: Arc<Mutex<Vec<(String, Value)>>>,
        /// The server turns down whatever is sent.
        refuse: Arc<AtomicBool>,
        /// Told of each event as the server gets it.
        came: Arc<tokio::sync::Notify>,
        /// Given one, the server answers the next event only once the sender
        /// is dropped.
        hold: Arc<Mutex<Option<std::sync::mpsc::Receiver<()>>>>,
        batch: AtomicU32,
    }

    impl Group {
        async fn new(level: i64) -> Self {
            let server = MatrixMockServer::new().await;
            server.mock_room_state_encryption().plain().mount().await;
            let sent = Arc::new(Mutex::new(Vec::<(String, Value)>::new()));
            let refuse = Arc::new(AtomicBool::new(false));
            let hold = Arc::new(Mutex::new(None::<std::sync::mpsc::Receiver<()>>));
            let came = Arc::new(tokio::sync::Notify::new());
            let (log, no, held) = (sent.clone(), refuse.clone(), hold.clone());
            let tell = came.clone();
            Mock::given(method("PUT"))
                .and(path_regex(r"/rooms/.*/send/"))
                .respond_with(move |request: &Request| {
                    if no.load(Ordering::SeqCst) {
                        return ResponseTemplate::new(403)
                            .set_body_json(json!({"errcode": "M_FORBIDDEN", "error": "no"}));
                    }
                    let kind = request.url.path().rsplit('/').nth(1).unwrap().to_owned();
                    let count = {
                        let mut log = log.lock().unwrap();
                        log.push((kind, request.body_json().unwrap()));
                        log.len()
                    };
                    tell.notify_one();
                    // The server has a thread of its own to wait on.
                    let held = held.lock().unwrap().take();
                    held.map(|answer| answer.recv());
                    ResponseTemplate::new(200)
                        .set_body_json(json!({"event_id": format!("$sent{count}")}))
                })
                .mount(server.server())
                .await;
            let client = server.client_builder().build().await;
            let loom = LoomClient::new(client.clone(), std::env::temp_dir());
            let group = Self {
                server,
                client,
                loom,
                sent,
                refuse,
                came,
                hold,
                batch: AtomicU32::new(0),
            };
            let levels = json!({"users": {HOST: 100, ME: level}, "redact": 50});
            group
                .receive(vec![
                    state("m.room.create", 0, json!({"room_version": "11"})),
                    state("m.room.power_levels", 1, levels),
                ])
                .await;
            group
        }

        async fn receive(&self, events: Vec<Value>) {
            let batch = self.batch.fetch_add(1, Ordering::SeqCst);
            let _sync = self
                .server
                .mock_sync()
                .respond_with_code_and_json(
                    200,
                    json!({"next_batch": format!("s{batch}"), "rooms": {"join": {ROOM:
                        {"timeline": {"events": events}}}}}),
                )
                .mount_as_scoped()
                .await;
            self.client.sync_once(Default::default()).await.unwrap();
        }

        async fn open(&self) -> Chat {
            let (tx, rx) = tokio::sync::mpsc::unbounded_channel();
            self.loom
                .subscribe_timeline(ROOM, move |items| {
                    let _ = tx.send(items);
                })
                .await
                .unwrap();
            Chat(rx)
        }

        async fn act(&self, item: &TimelineEntry, action: ItemAction) -> anyhow::Result<bool> {
            self.loom.item_action(ROOM, &item.id, action).await
        }

        /// What the server took, once there are `count`.
        async fn sent(&self, count: usize) -> Vec<(String, Value)> {
            for _ in 0..200 {
                if self.sent.lock().unwrap().len() >= count {
                    break;
                }
                tokio::time::sleep(Duration::from_millis(25)).await;
            }
            let sent = self.sent.lock().unwrap().clone();
            assert_eq!(sent.len(), count, "{sent:#?}");
            sent
        }
    }

    struct Chat(UnboundedReceiver<Vec<TimelineEntry>>);

    impl Chat {
        /// The chat once it is as wanted.
        async fn until(
            &mut self,
            what: &str,
            fits: impl Fn(&[TimelineEntry]) -> bool,
        ) -> Vec<TimelineEntry> {
            let mut last = Vec::new();
            tokio::time::timeout(Duration::from_secs(5), async {
                loop {
                    last = self.0.recv().await.expect("the timeline stopped");
                    if fits(&last) {
                        return last.clone();
                    }
                }
            })
            .await
            .unwrap_or_else(|_| panic!("{what}: last {last:#?}"))
        }

        /// The first poll of the chat once it is as wanted.
        async fn poll(
            &mut self,
            what: &str,
            fits: impl Fn(&TimelineEntry) -> bool,
        ) -> TimelineEntry {
            let mut last = None;
            tokio::time::timeout(Duration::from_secs(5), async {
                loop {
                    let items = self.0.recv().await.expect("the timeline stopped");
                    last = items.into_iter().find(|i| i.kind == "poll");
                    if let Some(item) = last.as_ref().filter(|i| fits(i)) {
                        return item.clone();
                    }
                }
            })
            .await
            .unwrap_or_else(|_| panic!("{what}: last {last:#?}"))
        }
    }

    fn of(item: &TimelineEntry) -> &Poll {
        item.poll.as_ref().unwrap()
    }

    /// Who chose each answer.
    fn votes(item: &TimelineEntry) -> Vec<Vec<&str>> {
        let answers = of(item).answers.iter();
        answers
            .map(|a| a.voters.iter().map(String::as_str).collect())
            .collect()
    }

    #[tokio::test]
    async fn a_new_poll_shows_at_once_and_goes_out_whole() {
        let group = Group::new(0).await;
        let mut chat = group.open().await;
        let answers = ["Noodles", " ", "Soup "].map(String::from);
        let send = async |view: ChatView<'_>, max, disclosed| {
            let sent = group
                .loom
                .send_poll(view, "Lunch? ", &answers, max, disclosed);
            sent.await
        };
        assert!(send(ROOM.into(), 3, true).await.is_err());
        send(ROOM.into(), 2, true).await.unwrap();
        let echo = chat.poll("echo", |_| true).await;
        assert_eq!((echo.body.as_str(), echo.is_own), ("Lunch?", true));
        assert_eq!(of(&echo).question, "Lunch?");
        let texts: Vec<_> = of(&echo).answers.iter().map(|a| a.text.as_str()).collect();
        assert_eq!(texts, ["Noodles", "Soup"]);
        assert!(of(&echo).revealed && !of(&echo).ended && of(&echo).max_selections == 2);

        let body = |kind: &str, max: u32| {
            json!({
                TEXT: "Lunch?\n1. Noodles\n2. Soup",
                START: {
                    "question": {TEXT: "Lunch?"},
                    "kind": format!("org.matrix.msc3381.poll.{kind}"),
                    "max_selections": max,
                    "answers": [{"id": "1", TEXT: "Noodles"}, {"id": "2", TEXT: "Soup"}],
                }
            })
        };
        let sent = group.sent(1).await;
        assert_eq!(sent[0], (START.to_owned(), body("disclosed", 2)));
        send(ROOM.into(), 1, false).await.unwrap();
        assert_eq!(group.sent(2).await[1].1, body("undisclosed", 1));

        // One started in a thread stays in it.
        group
            .receive(vec![event(
                "m.room.message",
                "$root",
                DANA,
                10,
                json!({"msgtype": "m.text", "body": "hungry"}),
            )])
            .await;
        let thread = ChatView {
            room: ROOM,
            thread: Some("$root"),
        };
        send(thread, 1, true).await.unwrap();
        let content = &group.sent(3).await[2].1;
        assert_eq!(content["m.relates_to"]["rel_type"], "m.thread");
        assert_eq!(content["m.relates_to"]["event_id"], "$root");
        assert_eq!(content[START]["question"][TEXT], "Lunch?");
        group.loom.stop().await;
    }

    #[tokio::test]
    async fn a_poll_that_was_not_sent_goes_out_on_a_retry() {
        let group = Group::new(0).await;
        let mut chat = group.open().await;
        group.refuse.store(true, Ordering::SeqCst);
        let answers = ["Noodles", "Soup"].map(String::from);
        let send = group.loom.send_poll(ROOM, "Lunch?", &answers, 1, true);
        send.await.unwrap();
        let failed = |e: &TimelineEntry| e.delivery.as_deref() == Some("failed");
        let echo = chat.poll("refused", failed).await;
        group.refuse.store(false, Ordering::SeqCst);
        assert!(group.act(&echo, ItemAction::Retry).await.unwrap());
        let sent = group.sent(1).await;
        assert_eq!(sent[0].0, START);
        assert_eq!(sent[0].1[START]["question"][TEXT], "Lunch?");
        group.loom.stop().await;
    }

    /// The homeserver took the poll and the bridge did not.
    #[tokio::test]
    async fn a_poll_the_bridge_turned_down_is_sent_again_as_a_poll() {
        turned_down(|event| event, START).await;
        turned_down(super::as_stable, "m.poll.start").await;
    }

    /// With the poll's event as `types` has it, of type `sent_as`.
    async fn turned_down(types: fn(Value) -> Value, sent_as: &str) {
        let group = Group::new(0).await;
        let bot = "@bot:loom.test";
        let status = json!({"m.relates_to": {"rel_type": "m.reference", "event_id": "$mine"},
            "status": "FAIL_RETRIABLE"});
        group
            .receive(vec![
                state(
                    "m.bridge",
                    5,
                    json!({"bridgebot": bot, "protocol": {"id": "whatsapp"}}),
                ),
                types(poll("$mine", ME, 10, true)),
                event("com.beeper.message_send_status", "$status", bot, 11, status),
            ])
            .await;
        let mut chat = group.open().await;
        let failed = |e: &TimelineEntry| e.delivery.as_deref() == Some("failed");
        let mine = chat.poll("turned down", failed).await;
        assert!(group.act(&mine, ItemAction::Retry).await.unwrap());
        let (kind, content) = group.sent(1).await.remove(0);
        assert_eq!(kind, sent_as);
        let asked = types(poll("$mine", ME, 10, true))["content"].take();
        for (key, said) in asked.as_object().unwrap() {
            assert_eq!(&content[key], said, "{key}");
        }
        assert_eq!(content[crate::bridged::RETRY]["original_event_id"], "$mine");
        // Once only.
        assert!(group.act(&mine, ItemAction::Retry).await.is_err());
        group.loom.stop().await;
    }

    #[tokio::test]
    async fn whoever_started_a_poll_ends_it() {
        let group = Group::new(0).await;
        group
            .receive(vec![
                poll("$mine", ME, 10, false),
                vote("$v1", DANA, 11, "$mine", "soup"),
                // Not Dana's to end.
                end("$forged", DANA, 12, "$mine"),
            ])
            .await;
        let mut chat = group.open().await;
        let open = chat.poll("open", |_| true).await;
        assert!(!of(&open).ended && !of(&open).revealed);
        // An end the server turns down is an error, and ends nothing.
        group.refuse.store(true, Ordering::SeqCst);
        assert!(group.act(&open, ItemAction::EndPoll).await.is_err());
        group.refuse.store(false, Ordering::SeqCst);

        assert!(group.act(&open, ItemAction::EndPoll).await.unwrap());
        let sent = group.sent(1).await;
        let content = json!({
            "m.relates_to": {"rel_type": "m.reference", "event_id": "$mine"},
            TEXT: "The poll has ended",
            END: {}
        });
        assert_eq!(sent[0], (END.to_owned(), content.clone()));

        // Back from the server it closes the poll and tells its results.
        group
            .receive(vec![event(END, "$end", ME, 20, content)])
            .await;
        let closed = chat.poll("ended", |e| of(e).ended).await;
        assert!(of(&closed).revealed);
        assert_eq!(votes(&closed), [vec![], vec![DANA]]);
        assert!(group.act(&closed, ItemAction::EndPoll).await.is_err());
        let vote = ItemAction::Vote(vec!["soup".into()]);
        assert!(group.act(&closed, vote).await.is_err());
        group.sent(1).await;
        group.loom.stop().await;
    }

    #[tokio::test]
    async fn someone_elses_poll_is_a_moderators_to_end() {
        for (level, may) in [(0, false), (49, false), (50, true)] {
            let group = Group::new(level).await;
            group.receive(vec![poll("$theirs", HOST, 10, true)]).await;
            let mut chat = group.open().await;
            let theirs = chat.poll("open", |_| true).await;
            let ended = group.act(&theirs, ItemAction::EndPoll).await;
            assert_eq!(ended.is_ok(), may, "level {level}: {ended:?}");
            let sent = group.sent(may.into()).await;
            if let Some((kind, content)) = sent.first() {
                assert_eq!(kind, END);
                assert_eq!(content["m.relates_to"]["event_id"], "$theirs");
            }
            group.loom.stop().await;
        }
    }

    /// A poll of the specification's own `m.poll.*` types, which the SDK's
    /// timeline does not read, is drawn, voted in, ended and named like any
    /// other, and answered in the types it came in.
    #[tokio::test]
    async fn a_poll_of_the_final_types_is_drawn_and_answered_in_kind() {
        let group = Group::new(0).await;
        let said = |id: &str, ts: u64, body: &str| {
            let content = json!({"msgtype": "m.text", "body": body});
            event("m.room.message", id, DANA, ts, content)
        };
        let batch = |events: Vec<Value>| events.into_iter().map(super::as_stable).collect();
        // The room's events are kept from the first subscription on.
        let mut chat = group.open().await;
        group
            .receive(batch(vec![
                said("$before", 5, "hungry"),
                poll("$theirs", HOST, 10, true),
                vote("$v1", DANA, 11, "$theirs", "noodles"),
                vote("$v2", DANA, 12, "$theirs", "soup"),
                // Not Dana's to end.
                end("$forged", DANA, 13, "$theirs"),
            ]))
            .await;
        let voted = |e: &TimelineEntry| votes(e) == [vec![], vec![DANA]];
        let theirs = chat.poll("voted", voted).await;
        assert_eq!(
            (theirs.body.as_str(), theirs.kind.as_str()),
            ("Lunch?", "poll")
        );
        assert_eq!(theirs.event_id.as_deref(), Some("$theirs"));
        let (asks, answers) = (of(&theirs), &of(&theirs).answers);
        assert_eq!((asks.question.as_str(), asks.max_selections), ("Lunch?", 1));
        assert_eq!([&answers[0].id, &answers[1].text], ["noodles", "soup"]);
        assert!(asks.revealed && !asks.ended);

        // It names its chat, over the message before it.
        let room = group.client.get_room(ROOM.try_into().unwrap()).unwrap();
        let row = Box::pin(crate::summarize(&room, &json!({}))).await;
        assert_eq!(row.last_message.as_deref(), Some("Poll: Lunch?"));
        assert_eq!(
            (row.last_sender.as_deref(), row.last_ts),
            (Some(HOST), Some(10))
        );

        // A vote goes out in the poll's own types, and counts once back.
        let choose = |answer: &str| ItemAction::Vote(vec![answer.into()]);
        assert!(group.act(&theirs, choose("cake")).await.is_err());
        assert!(group.act(&theirs, choose("noodles")).await.unwrap());
        let mine = json!({"m.relates_to": {"rel_type": "m.reference", "event_id": "$theirs"},
            "m.selections": ["noodles"]});
        assert_eq!(
            group.sent(1).await[0],
            ("m.poll.response".to_owned(), mine.clone())
        );
        // Somebody else's poll is not this account's to end.
        assert!(group.act(&theirs, ItemAction::EndPoll).await.is_err());

        let mut withdrawn = event("m.poll.response", "$gone", DANA, 21, json!({}));
        withdrawn["unsigned"] = json!({"redacted_because": {"type": "m.room.redaction",
            "event_id": "$r", "sender": DANA, "origin_server_ts": 22, "content": {}}});
        group
            .receive(batch(vec![
                event("m.poll.response", "$v3", ME, 20, mine),
                end("$end", HOST, 30, "$theirs"),
                vote("$late", DANA, 5, "$theirs", "noodles"),
                said("$after", 31, "see you there"),
            ]))
            .await;
        group.receive(vec![withdrawn]).await;
        let ended = chat.poll("ended", |e| of(e).ended).await;
        assert_eq!(votes(&ended), [vec![ME], vec![DANA]]);
        assert!(of(&ended).answers[0].mine);
        assert!(group.act(&ended, choose("soup")).await.is_err());
        // A later message names the chat again.
        let row = Box::pin(crate::summarize(&room, &json!({}))).await;
        assert_eq!(row.last_message.as_deref(), Some("see you there"));

        // One of this account's own, which keeps its results, is ended in
        // its types too. Nothing done to either poll is a row of the chat.
        group
            .receive(batch(vec![
                poll("$mine", ME, 40, false),
                vote("$v4", DANA, 41, "$mine", "soup"),
            ]))
            .await;
        let own = |items: &[TimelineEntry]| {
            let own = items
                .iter()
                .find(|i| i.event_id.as_deref() == Some("$mine"));
            own.cloned()
        };
        let items = chat.until("own poll", |items| own(items).is_some()).await;
        let rows: Vec<_> = items
            .iter()
            .filter_map(|i| i.event_id.as_deref())
            // The room's own state, from before.
            .filter(|id| !id.starts_with("$m.room."))
            .collect();
        assert_eq!(rows, ["$before", "$theirs", "$after", "$mine"]);
        let kept = own(&items).unwrap();
        assert!(!of(&kept).revealed && votes(&kept).concat().is_empty());
        assert!(group.act(&kept, ItemAction::EndPoll).await.unwrap());
        let over = json!({"m.relates_to": {"rel_type": "m.reference", "event_id": "$mine"},
            "m.text": [{"body": "The poll has ended"}]});
        assert_eq!(
            group.sent(2).await[1],
            ("m.poll.end".to_owned(), over.clone())
        );
        group
            .receive(vec![event("m.poll.end", "$over", ME, 50, over)])
            .await;
        let done = |items: &[TimelineEntry]| own(items).is_some_and(|e| of(&e).ended);
        let items = chat.until("own poll ended", done).await;
        assert_eq!(votes(&own(&items).unwrap()), [vec![], vec![DANA]]);
        group.loom.stop().await;
    }

    /// A chat goes by its newest poll of the final types until something is
    /// newer, or the poll is deleted.
    #[tokio::test]
    async fn a_poll_of_the_final_types_names_its_chat_while_it_is_the_newest() {
        let group = Group::new(0).await;
        let mut chat = group.open().await;
        let said = json!({"msgtype": "m.text", "body": "hungry"});
        group
            .receive(vec![
                event("m.room.message", "$before", DANA, 5, said),
                super::as_stable(poll("$first", HOST, 40, true)),
            ])
            .await;
        let room = group.client.get_room(ROOM.try_into().unwrap()).unwrap();
        let named = async || {
            let row = Box::pin(crate::summarize(&room, &Value::Null)).await;
            row.last_message
        };
        assert_eq!(named().await.as_deref(), Some("Poll: Lunch?"));
        group.loom.send_text(ROOM, "on my way").await.unwrap();
        group.sent(1).await;
        let sent = || {
            (*room)
                .latest_event()
                .event_id()
                .is_some_and(|id| id == "$sent1")
        };
        for _ in 0..200 {
            if sent() {
                break;
            }
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
        assert!(sent());
        assert_eq!(named().await.as_deref(), Some("on my way"));

        // A deleted poll names nothing.
        let redaction = |id: &str, poll: &str, ts: u64| {
            json!({"type": "m.room.redaction", "event_id": id, "sender": HOST,
                "origin_server_ts": ts, "redacts": poll, "content": {"redacts": poll}})
        };
        let mut heard = event(
            "m.room.message",
            "$sent1",
            ME,
            60,
            json!({"msgtype": "m.text", "body": "on my way"}),
        );
        heard["unsigned"] = json!({});
        group
            .receive(vec![heard, super::as_stable(poll("$last", HOST, 70, true))])
            .await;
        assert_eq!(named().await.as_deref(), Some("Poll: Lunch?"));
        group.receive(vec![redaction("$r2", "$last", 71)]).await;
        let gone = |items: &[TimelineEntry]| {
            let last = items
                .iter()
                .find(|i| i.event_id.as_deref() == Some("$last"));
            last.is_some_and(|e| e.kind == "redacted" && e.poll.is_none())
        };
        chat.until("deleted", gone).await;
        assert_eq!(named().await.as_deref(), Some("on my way"));
        group.loom.stop().await;
    }

    /// A bridge refuses a poll past its network's limits only once it has
    /// it, and a retry would send the same one (#237).
    #[tokio::test]
    async fn a_poll_keeps_to_what_the_bridge_takes() {
        let group = Group::new(0).await;
        let send = async |answers: &[String]| {
            let sent = group.loom.send_poll(ROOM, "Lunch?", answers, 1, true);
            sent.await
        };
        let some = |n: usize| (0..n).map(|n| format!("Dish {n}")).collect::<Vec<_>>();
        let twice = |a: &str, b: &str| [a.to_owned(), b.to_owned()];
        // Plain Matrix has MSC3381's limit alone.
        send(&some(20)).await.unwrap();
        send(&twice("Yes", "Yes")).await.unwrap();
        group.sent(2).await;

        let features = |ts: u64, duplicates: i64| {
            let content = json!({"poll": 2, "poll_max_options": 12,
                "poll_option_max_length": 100, "poll_duplicate_options": duplicates});
            state("com.beeper.room_features", ts, content)
        };
        group.receive(vec![features(5, -2)]).await;
        assert!(send(&some(13)).await.is_err());
        assert!(send(&twice("Yes", " Yes ")).await.is_err());
        assert!(send(&["é".repeat(101)]).await.is_err());
        // Characters, however many bytes or UTF-16 units each takes.
        send(&["🍜".repeat(100)]).await.unwrap();
        send(&some(12)).await.unwrap();
        send(&twice("Yes", "yes")).await.unwrap();
        group.sent(5).await;
        group.receive(vec![features(6, 2)]).await;
        send(&twice("Yes", "Yes")).await.unwrap();
        group.sent(6).await;
        group.loom.stop().await;
    }

    /// This account's own choice, as the card has it.
    fn mine(item: &TimelineEntry) -> Vec<&str> {
        let answers = of(item).answers.iter().filter(|a| a.mine);
        answers.map(|a| a.id.as_str()).collect()
    }

    /// The SDK draws nothing of a vote of the final types on its way, so the
    /// card would keep the choice before it, and a second tap would send
    /// that one plus the new answer.
    #[tokio::test]
    async fn quick_votes_in_a_poll_of_the_final_types_add_up() {
        let group = Group::new(0).await;
        let mut chat = group.open().await;
        let mut lunch = super::as_stable(poll("$lunch", HOST, 10, true));
        lunch["content"]["m.poll"]["max_selections"] = json!(2);
        group.receive(vec![lunch]).await;
        let card = chat.poll("poll", |_| true).await;
        let choose =
            |answers: &[&str]| ItemAction::Vote(answers.iter().map(ToString::to_string).collect());

        // The second tap comes while the server still has the first.
        let (answer, held) = std::sync::mpsc::channel();
        *group.hold.lock().unwrap() = Some(held);
        let (first, second) = tokio::join!(group.act(&card, choose(&["noodles"])), async {
            let card = chat
                .poll("first tap shows", |e| mine(e) == ["noodles"])
                .await;
            // The card shows a tap before the server has heard of it.
            let came = tokio::time::timeout(Duration::from_secs(5), group.came.notified());
            came.await.expect("the first vote never came");
            let act = group.act(&card, choose(&["noodles", "soup"]));
            let (second, ()) = tokio::join!(act, async {
                chat.poll("second tap shows", |e| mine(e) == ["noodles", "soup"])
                    .await;
                assert_eq!(group.sent.lock().unwrap().len(), 1);
                // Only now is the first one answered.
                drop(answer);
            });
            second
        });
        assert!(first.unwrap() && second.unwrap());
        let sent = group.sent(2).await;
        assert_eq!(sent[0].1["m.selections"], json!(["noodles"]));
        assert_eq!(sent[1].1["m.selections"], json!(["noodles", "soup"]));

        // One that fails leaves what the server took, synced or not.
        let both = |e: &TimelineEntry| mine(e) == ["noodles", "soup"];
        let card = group.open().await.poll("both", both).await;
        group.refuse.store(true, Ordering::SeqCst);
        assert!(group.act(&card, choose(&[])).await.is_err());
        let mut chat = group.open().await;
        chat.poll("both again", both).await;
        let back = |id: &str, ts: u64, answers: Value| {
            let content = json!({"m.relates_to": {"rel_type": "m.reference", "event_id": "$lunch"},
                "m.selections": answers});
            event("m.poll.response", id, ME, ts, content)
        };
        group
            .receive(vec![
                back("$sent1", 20, json!(["noodles"])),
                back("$sent2", 21, json!(["noodles", "soup"])),
            ])
            .await;
        assert!(group.act(&card, choose(&["soup"])).await.is_err());
        group.open().await.poll("still both", both).await;

        // Once they are back, a later vote from another device counts.
        group
            .receive(vec![back("$elsewhere", 22, json!(["soup"]))])
            .await;
        chat.poll("elsewhere", |e| mine(e) == ["soup"]).await;
        group.loom.stop().await;
    }

    /// An edit is in the place of what it edits, not the newest thing said.
    #[tokio::test]
    async fn an_edit_of_an_older_message_leaves_the_poll_naming_the_chat() {
        let group = Group::new(0).await;
        let _chat = group.open().await;
        let said = |id: &str, ts: u64, body: &str| {
            let content = json!({"msgtype": "m.text", "body": body});
            event("m.room.message", id, DANA, ts, content)
        };
        let edit = |id: &str, ts: u64, of: &str, body: &str| {
            let content = json!({"msgtype": "m.text", "body": format!("* {body}"),
                "m.new_content": {"msgtype": "m.text", "body": body},
                "m.relates_to": {"rel_type": "m.replace", "event_id": of}});
            event("m.room.message", id, DANA, ts, content)
        };
        group
            .receive(vec![
                said("$before", 5, "hungry"),
                super::as_stable(poll("$lunch", HOST, 10, true)),
                edit("$edit", 15, "$before", "very hungry"),
            ])
            .await;
        let room = group.client.get_room(ROOM.try_into().unwrap()).unwrap();
        let named = async || {
            let row = Box::pin(crate::summarize(&room, &Value::Null)).await;
            row.last_message
        };
        assert_eq!(named().await.as_deref(), Some("Poll: Lunch?"));
        group
            .receive(vec![
                said("$after", 20, "noodles"),
                edit("$edit2", 21, "$after", "noodles then"),
            ])
            .await;
        assert_eq!(named().await.as_deref(), Some("noodles then"));
        group.loom.stop().await;
    }

    /// Who read a poll in a thread is told by that thread's receipts.
    #[tokio::test]
    async fn a_poll_of_the_final_types_in_a_thread_is_read_there() {
        let group = Group::new(0).await;
        let _chat = group.open().await;
        let mut asked = super::as_stable(poll("$mine", ME, 10, true));
        asked["content"]["m.relates_to"] = json!({"rel_type": "m.thread", "event_id": "$before"});
        let said = json!({"msgtype": "m.text", "body": "hungry"});
        group
            .receive(vec![
                event("m.room.message", "$before", DANA, 5, said),
                asked,
            ])
            .await;
        let room = group.client.get_room(ROOM.try_into().unwrap()).unwrap();
        let row = Box::pin(crate::summarize(&room, &Value::Null)).await;
        assert_eq!(row.last_message.as_deref(), Some("Poll: Lunch?"));
        assert!(!row.last_read);
        let read = json!({"type": "m.receipt", "content": {"$mine": {"m.read":
            {DANA: {"ts": 11, "thread_id": "$before"}}}}});
        let _sync = group
            .server
            .mock_sync()
            .respond_with_code_and_json(
                200,
                json!({"next_batch": "read", "rooms": {"join": {ROOM:
                    {"ephemeral": {"events": [read]}}}}}),
            )
            .mount_as_scoped()
            .await;
        group.client.sync_once(Default::default()).await.unwrap();
        let row = Box::pin(crate::summarize(&room, &Value::Null)).await;
        assert!(row.last_read);
        group.loom.stop().await;
    }
}
