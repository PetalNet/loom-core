#![recursion_limit = "256"]

//! Loom against a real homeserver and a Matrix client that is not built on
//! matrix-rust-sdk. Started by `tool/interop/interop.sh run [section...]`;
//! `tool/interop/README.md` says what each section checks.
//!
//! Loom's side is [`LoomClient`]. The other side is raw client-server requests
//! ([`Raw`]) where nothing is encrypted, and `tool/interop/mate` ([`Mate`]), a
//! client on mautrix-go, where something is. Accounts are made as they are
//! needed, with passwords that are never written down.
//!
//! A check that fails does not stop the others. All are written to
//! `target/results.md` as they end.

use std::{
    collections::HashMap,
    future::Future,
    io::{BufRead, BufReader, Write},
    path::PathBuf,
    process::{Child, ChildStdin, Command, Stdio},
    sync::{
        Arc, Mutex,
        atomic::{AtomicU64, Ordering},
    },
    time::{Duration, Instant},
};

use anyhow::{Context, Result, bail, ensure};
use base64::{Engine, engine::general_purpose::STANDARD};
use loom_core::{
    ChatView, LoomClient, RecoverySetup, RoomSummary, SubscriptionStop, TimelineEntry,
    actions::{ItemAction, PushResult, SasAction},
    joining::{Entry, Refusal},
    presence::Presence,
    runtime,
};
use rand::RngCore;
use serde_json::{Value, json};
use tokio::sync::oneshot;

const SERVER: &str = "interop.test";

/// Long enough for a busy computer; nothing waits this long when it works.
const WAIT: u64 = 30;

const SECTIONS: &[&str] = &[
    "drafts", "ignoring", "invites", "knocks", "joining", "media", "threads", "polls", "spaces",
    "direct", "presence", "stickers", "voice",
];

fn main() -> Result<()> {
    runtime().block_on(run())
}

async fn run() -> Result<()> {
    let dir = PathBuf::from(std::env::var("INTEROP_DIR").context("use tool/interop/interop.sh")?);
    let log = std::fs::File::create(dir.join("loom.log"))?;
    tracing_subscriber::fmt()
        .with_env_filter(std::env::var("RUST_LOG").unwrap_or_else(|_| "loom_core=info,warn".into()))
        .with_ansi(false)
        .with_writer(Mutex::new(log))
        .init();
    let world = World::new(dir).await?;
    let mut sections: Vec<String> = std::env::args().skip(1).collect();
    if sections.is_empty() {
        sections = SECTIONS.iter().map(|s| (*s).to_owned()).collect();
    }
    let closed = async {
        let raw = world.raw(String::new());
        let refused = raw.register("stranger", &secret()).await;
        ensure!(refused.is_err(), "anyone who reaches the server can");
        Ok(())
    };
    world
        .check("-", "a stranger cannot make an account", closed)
        .await;
    for section in &sections {
        println!("== {section}");
        let done = match section.as_str() {
            "drafts" => drafts(&world).await,
            "ignoring" => ignoring(&world).await,
            "invites" => invites(&world).await,
            "knocks" => knocks(&world).await,
            "joining" => joining(&world).await,
            "media" => media(&world).await,
            "threads" => threads(&world).await,
            "polls" => polls(&world).await,
            "spaces" => spaces(&world).await,
            "direct" => direct(&world).await,
            "presence" => presence(&world).await,
            // Needs `interop.sh up --no-presence`.
            "no-presence" => no_presence(&world).await,
            "stickers" => stickers(&world).await,
            "voice" => voice(&world).await,
            _ => bail!("no section {section}; there are {SECTIONS:?} and no-presence"),
        };
        if let Err(e) = done {
            world.write("-", &format!("{section}: could not go on"), "FAILED", &e);
        }
    }
    let failed = world.failed.load(Ordering::SeqCst);
    ensure!(failed == 0, "{failed} failed");
    Ok(())
}

/// Asks until there is an answer. An error is one more reason to ask again,
/// and is what is told of when the time runs out.
async fn until<T>(
    what: &str,
    secs: u64,
    mut ask: impl AsyncFnMut() -> Result<Option<T>>,
) -> Result<T> {
    let end = Instant::now() + Duration::from_secs(secs);
    loop {
        let last = match ask().await {
            Ok(Some(found)) => return Ok(found),
            Ok(None) => None,
            Err(e) => Some(e),
        };
        if Instant::now() > end {
            match last {
                Some(e) => bail!("not within {secs} s: {what} ({e:#})"),
                None => bail!("not within {secs} s: {what}"),
            }
        }
        pause(0.2).await;
    }
}

async fn pause(secs: f32) {
    tokio::time::sleep(Duration::from_secs_f32(secs)).await;
}

fn secret() -> String {
    let mut bytes = [0; 18];
    rand::thread_rng().fill_bytes(&mut bytes);
    STANDARD.encode(bytes)
}

fn text(body: &str) -> Value {
    json!({"msgtype": "m.text", "body": body})
}

/// The server, the other client, and what has been found.
struct World {
    url: String,
    /// What the server makes accounts for.
    secret: String,
    dir: PathBuf,
    http: reqwest::Client,
    mate: Mate,
    failed: AtomicU64,
    people: AtomicU64,
    run: String,
}

impl World {
    async fn new(dir: PathBuf) -> Result<Self> {
        let url = std::env::var("INTEROP_URL")?;
        ensure!(
            url.starts_with("http://127.0.0.1:"),
            "only for a server on this computer"
        );
        let mut run = [0; 3];
        rand::thread_rng().fill_bytes(&mut run);
        Ok(Self {
            url,
            secret: std::env::var("INTEROP_SECRET")?,
            mate: Mate::start(&dir.join("mate"))?,
            dir,
            http: reqwest::Client::new(),
            failed: AtomicU64::new(0),
            people: AtomicU64::new(0),
            run: run.iter().map(|b| format!("{b:02x}")).collect(),
        })
    }

    fn write(&self, issue: &str, name: &str, result: &str, detail: &dyn std::fmt::Debug) {
        if result == "FAILED" {
            self.failed.fetch_add(1, Ordering::SeqCst);
        }
        let detail = format!("{detail:?}").replace('\n', " ").replace('|', "/");
        let line = format!(
            "| {issue} | {name} | {result} | {} |",
            detail.trim_matches('"')
        );
        println!("{line}");
        let file = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(self.dir.join("results.md"));
        if let Ok(mut file) = file {
            let _ = writeln!(file, "{line}");
        }
    }

    /// Something to know, neither right nor wrong.
    fn note(&self, issue: &str, name: &str, found: &str) {
        self.write(issue, name, "noted", &found);
    }

    async fn check<T>(
        &self,
        issue: &str,
        name: &str,
        check: impl Future<Output = Result<T>>,
    ) -> Option<T> {
        let began = Instant::now();
        match check.await {
            Ok(found) => {
                let took = format!("{:.1} s", began.elapsed().as_secs_f32());
                self.write(issue, name, "passed", &took);
                Some(found)
            }
            Err(e) => {
                self.write(issue, name, "FAILED", &e);
                None
            }
        }
    }

    fn raw(&self, id: String) -> Raw {
        Raw {
            http: self.http.clone(),
            url: self.url.clone(),
            token: String::new(),
            id,
        }
    }

    /// A new account called `name`.
    async fn person(&self, name: &str) -> Result<Person> {
        let n = self.people.fetch_add(1, Ordering::SeqCst);
        let user = format!("{}-{}{n}", name.to_lowercase(), self.run);
        let password = secret();
        let mut raw = self.raw(format!("@{user}:{SERVER}"));
        let made = self
            .mate
            .ask(
                "register",
                json!({"server": self.url, "secret": self.secret, "user": user, "password": password}),
            )
            .await?;
        raw.token = made["access_token"].as_str().context("a token")?.to_owned();
        let path = format!("v3/profile/{}/displayname", raw.id);
        raw.call("PUT", &path, json!({"displayname": name})).await?;
        Ok(Person {
            user,
            password,
            raw,
        })
    }

    async fn loom(&self, person: &Person) -> Result<Loom> {
        let mut unique = [0; 6];
        rand::thread_rng().fill_bytes(&mut unique);
        let unique: String = unique.iter().map(|b| format!("{b:02x}")).collect();
        let dir = self.dir.join("devices").join(unique);
        std::fs::create_dir_all(&dir)?;
        let (client, record) =
            LoomClient::login_password(&dir, &self.url, &person.user, &person.password, "Loom")
                .await?;
        Loom::begin(client, record, dir).await
    }

    /// The person's device in the other client.
    async fn mate(&self, person: &Person) -> Result<MateDevice<'_>> {
        let who = format!("{}/{}", person.user, secret());
        self.mate
            .ask(
                "login",
                json!({"who": who, "server": self.url, "user": person.user, "password": person.password}),
            )
            .await?;
        Ok(MateDevice {
            mate: &self.mate,
            who,
        })
    }
}

struct Person {
    user: String,
    password: String,
    /// The device the account was made with.
    raw: Raw,
}

/// Plain requests, as one device.
#[derive(Clone)]
struct Raw {
    http: reqwest::Client,
    url: String,
    token: String,
    id: String,
}

impl Raw {
    async fn call(&self, method: &str, path: &str, body: Value) -> Result<Value> {
        let path = path.replace('#', "%23");
        let mut request = self
            .http
            .request(
                method.parse()?,
                format!("{}/_matrix/client/{path}", self.url),
            )
            .timeout(Duration::from_secs(60));
        if !self.token.is_empty() {
            request = request.bearer_auth(&self.token);
        }
        if method != "GET" {
            request = request.json(&body);
        }
        let response = request.send().await.map_err(|e| e.without_url())?;
        let status = response.status();
        let answer: Value = response.json().await.map_err(|e| e.without_url())?;
        ensure!(
            status.is_success(),
            "{method} {}: {status} {} {}",
            path.split('?').next().unwrap_or_default(),
            answer["errcode"],
            answer["error"]
        );
        Ok(answer)
    }

    async fn register(&self, user: &str, password: &str) -> Result<Value> {
        let body = json!({"username": user, "password": password, "auth": {"type": "m.login.dummy"},
                          "initial_device_display_name": "raw"});
        self.call("POST", "v3/register", body).await
    }

    async fn get(&self, path: &str) -> Result<Value> {
        self.call("GET", path, Value::Null).await
    }

    async fn create(&self, options: Value) -> Result<String> {
        let made = self.call("POST", "v3/createRoom", options).await?;
        Ok(made["room_id"].as_str().context("a room")?.to_owned())
    }

    /// A private room with these people invited, and what else is asked for.
    async fn room(&self, name: &str, invite: &[&str], encrypted: bool) -> Result<String> {
        let mut state = vec![];
        if encrypted {
            state.push(json!({"type": "m.room.encryption", "state_key": "",
                              "content": {"algorithm": "m.megolm.v1.aes-sha2"}}));
        }
        self.create(
            json!({"name": name, "preset": "private_chat", "invite": invite,
                           "initial_state": state}),
        )
        .await
    }

    async fn join(&self, room: &str) -> Result<()> {
        self.call("POST", &format!("v3/join/{room}"), json!({}))
            .await?;
        Ok(())
    }

    async fn send(&self, room: &str, kind: &str, content: Value) -> Result<String> {
        let path = format!(
            "v3/rooms/{room}/send/{kind}/{}",
            rand::thread_rng().next_u64()
        );
        let sent = self.call("PUT", &path, content).await?;
        Ok(sent["event_id"].as_str().context("an event")?.to_owned())
    }

    async fn state(&self, room: &str, kind: &str, key: &str) -> Result<Value> {
        self.get(&format!("v3/rooms/{room}/state/{kind}/{key}"))
            .await
    }

    async fn set_state(&self, room: &str, kind: &str, key: &str, content: Value) -> Result<()> {
        let path = format!("v3/rooms/{room}/state/{kind}/{key}");
        self.call("PUT", &path, content).await?;
        Ok(())
    }

    async fn membership(&self, room: &str, user: &str) -> Result<String> {
        let member = self.state(room, "m.room.member", user).await?;
        Ok(member["membership"].as_str().unwrap_or_default().to_owned())
    }

    /// Waits until the room's server says `user` is `membership`.
    async fn is(&self, room: &str, user: &str, membership: &str) -> Result<()> {
        until(&format!("{user} is {membership}"), WAIT, async || {
            Ok((self.membership(room, user).await? == membership).then_some(()))
        })
        .await
    }

    async fn invite(&self, room: &str, user: &str) -> Result<()> {
        let body = json!({"user_id": user});
        self.call("POST", &format!("v3/rooms/{room}/invite"), body)
            .await?;
        Ok(())
    }

    async fn event(&self, room: &str, id: &str) -> Result<Value> {
        self.get(&format!("v3/rooms/{room}/event/{id}")).await
    }

    /// The room's newest events, oldest first.
    async fn messages(&self, room: &str) -> Result<Vec<Value>> {
        let page = self
            .get(&format!("v3/rooms/{room}/messages?dir=b&limit=100"))
            .await?;
        let mut all = page["chunk"].as_array().cloned().unwrap_or_default();
        all.reverse();
        Ok(all)
    }

    async fn account_data(&self, kind: &str) -> Result<Value> {
        self.get(&format!("v3/user/{}/account_data/{kind}", self.id))
            .await
    }

    async fn set_account_data(&self, kind: &str, content: Value) -> Result<()> {
        let path = format!("v3/user/{}/account_data/{kind}", self.id);
        self.call("PUT", &path, content).await?;
        Ok(())
    }

    /// Everything a new device is told.
    async fn first_sync(&self) -> Result<Value> {
        self.get("v3/sync?timeout=0&set_presence=offline").await
    }

    async fn upload(&self, bytes: &[u8], kind: &str) -> Result<String> {
        let response = self
            .http
            .post(format!("{}/_matrix/media/v3/upload", self.url))
            .bearer_auth(&self.token)
            .header("content-type", kind)
            .body(bytes.to_vec())
            .send()
            .await?;
        let up: Value = response.error_for_status()?.json().await?;
        Ok(up["content_uri"].as_str().context("a URI")?.to_owned())
    }

    /// With the account's token from the authenticated address, or without
    /// from the old one.
    async fn download(&self, mxc: &str, authenticated: bool) -> Result<Vec<u8>> {
        let file = mxc.strip_prefix("mxc://").context("an mxc URI")?;
        let request = if authenticated {
            let url = format!("{}/_matrix/client/v1/media/download/{file}", self.url);
            self.http.get(url).bearer_auth(&self.token)
        } else {
            self.http
                .get(format!("{}/_matrix/media/v3/download/{file}", self.url))
        };
        let response = request.send().await?;
        ensure!(response.status().is_success(), "{}", response.status());
        Ok(response.bytes().await?.to_vec())
    }
}

type Waiting = Arc<Mutex<HashMap<u64, oneshot::Sender<Result<Value>>>>>;

/// The process of the other client.
struct Mate {
    stdin: Mutex<ChildStdin>,
    waiting: Waiting,
    last: AtomicU64,
    child: Mutex<Child>,
}

impl Mate {
    fn start(program: &std::path::Path) -> Result<Self> {
        let log = std::fs::File::create(program.with_extension("log"))?;
        let mut child = Command::new(program)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(log)
            .spawn()
            .context("the other client")?;
        let waiting = Waiting::default();
        let answers = waiting.clone();
        let mut lines = BufReader::new(child.stdout.take().context("stdout")?).lines();
        std::thread::spawn(move || {
            while let Some(Ok(line)) = lines.next() {
                let Ok(mut answer) = serde_json::from_str::<Value>(&line) else {
                    continue;
                };
                let id = answer["id"].as_u64().unwrap_or_default();
                let Some(asked) = answers.lock().unwrap().remove(&id) else {
                    continue;
                };
                let _ = asked.send(match answer["error"].as_str() {
                    Some(e) => Err(anyhow::anyhow!("mautrix-go: {e}")),
                    None => Ok(answer["ok"].take()),
                });
            }
            answers.lock().unwrap().clear();
        });
        Ok(Self {
            stdin: Mutex::new(child.stdin.take().context("stdin")?),
            waiting,
            last: AtomicU64::new(0),
            child: Mutex::new(child),
        })
    }

    async fn ask(&self, what: &str, mut request: Value) -> Result<Value> {
        let id = self.last.fetch_add(1, Ordering::SeqCst) + 1;
        request["id"] = id.into();
        request["do"] = what.into();
        let (tx, rx) = oneshot::channel();
        self.waiting.lock().unwrap().insert(id, tx);
        let line = format!("{request}\n");
        self.stdin.lock().unwrap().write_all(line.as_bytes())?;
        tokio::time::timeout(Duration::from_secs(90), rx)
            .await
            .with_context(|| format!("mautrix-go did not answer {what}"))?
            .context("mautrix-go has gone")?
    }
}

impl Drop for Mate {
    fn drop(&mut self) {
        let mut child = self.child.lock().unwrap();
        let _ = child.kill();
        let _ = child.wait();
    }
}

struct MateDevice<'a> {
    mate: &'a Mate,
    who: String,
}

impl MateDevice<'_> {
    async fn ask(&self, what: &str, mut request: Value) -> Result<Value> {
        request["who"] = self.who.as_str().into();
        self.mate.ask(what, request).await
    }

    async fn event(&self, room: &str, id: &str) -> Result<Value> {
        until(&format!("mautrix-go has {id}"), WAIT, async || {
            let all = self.ask("events", json!({"room": room})).await?;
            if let Some(why) = all["failed"][id].as_str() {
                bail!("could not decrypt: {why}");
            }
            let found = |e: &&Value| e["event_id"] == id && e["type"] != "m.room.encrypted";
            Ok(all["events"]
                .as_array()
                .and_then(|all| all.iter().find(found))
                .cloned())
        })
        .await
    }

    async fn events(&self, room: &str) -> Result<Vec<Value>> {
        let all = self.ask("events", json!({"room": room})).await?;
        Ok(all["events"].as_array().cloned().unwrap_or_default())
    }
}

/// Someone in a room who does not use Loom: by plain requests in a room that
/// is not encrypted, on mautrix-go in one that is.
struct Other<'a> {
    person: Person,
    mate: MateDevice<'a>,
}

impl<'a> Other<'a> {
    async fn new(world: &'a World, name: &str) -> Result<Self> {
        let person = world.person(name).await?;
        let mate = world.mate(&person).await?;
        mate.ask("bootstrap", json!({"password": person.password}))
            .await?;
        Ok(Self { person, mate })
    }

    fn id(&self) -> &str {
        &self.person.raw.id
    }

    async fn send(&self, room: &Room, kind: &str, content: Value) -> Result<String> {
        if !room.encrypted {
            return self.person.raw.send(&room.id, kind, content).await;
        }
        until("mautrix-go knows of the encryption", WAIT, async || {
            let known = self.mate.ask("encrypted", json!({"room": room.id})).await?;
            Ok((known == true).then_some(()))
        })
        .await?;
        let sent = self
            .mate
            .ask(
                "send",
                json!({"room": room.id, "type": kind, "content": content}),
            )
            .await?;
        let id = sent.as_str().context("an event")?.to_owned();
        let stored = self.person.raw.event(&room.id, &id).await?;
        ensure!(
            stored["type"] == "m.room.encrypted",
            "{kind} was sent unencrypted"
        );
        Ok(id)
    }

    /// An event as this person's client has it.
    async fn event(&self, room: &Room, id: &str) -> Result<Value> {
        if room.encrypted {
            let stored = self.person.raw.event(&room.id, id).await?;
            ensure!(
                stored["type"] == "m.room.encrypted",
                "{id} is not encrypted"
            );
            self.mate.event(&room.id, id).await
        } else {
            self.person.raw.event(&room.id, id).await
        }
    }

    async fn events(&self, room: &Room) -> Result<Vec<Value>> {
        if room.encrypted {
            self.mate.events(&room.id).await
        } else {
            self.person.raw.messages(&room.id).await
        }
    }

    /// The first event that `is` what is looked for.
    async fn find(&self, room: &Room, what: &str, is: impl Fn(&Value) -> bool) -> Result<Value> {
        until(&format!("the other client has {what}"), WAIT, async || {
            Ok(self.events(room).await?.into_iter().find(&is))
        })
        .await
    }

    /// Uploads a file and gives what an event says of where it is.
    async fn upload(&self, room: &Room, bytes: &[u8], kind: &str) -> Result<Value> {
        if !room.encrypted {
            return Ok(json!({"url": self.person.raw.upload(bytes, kind).await?}));
        }
        let file = self
            .mate
            .ask("upload", json!({"data": STANDARD.encode(bytes)}))
            .await?;
        Ok(json!({"file": file}))
    }

    /// The bytes of what an event's content names.
    async fn download(&self, content: &Value) -> Result<Vec<u8>> {
        match content["url"].as_str() {
            Some(url) => self.person.raw.download(url, true).await,
            None => {
                let got = self
                    .mate
                    .ask("download", json!({"content": content["file"]}))
                    .await?;
                Ok(STANDARD.decode(got.as_str().context("bytes")?)?)
            }
        }
    }
}

struct Room {
    id: String,
    encrypted: bool,
}

impl Room {
    fn kind(&self) -> &'static str {
        if self.encrypted {
            "encrypted"
        } else {
            "unencrypted"
        }
    }
}

/// `value` with the fields of `more`.
fn with(mut value: Value, more: Value) -> Value {
    if let (Some(value), Value::Object(more)) = (value.as_object_mut(), more) {
        value.extend(more);
    }
    value
}

type Entries = Arc<Mutex<Vec<TimelineEntry>>>;

/// One of Loom's devices, syncing, with its inbox open.
struct Loom {
    client: LoomClient,
    record: String,
    dir: PathBuf,
    rooms: Arc<Mutex<Vec<RoomSummary>>>,
}

impl std::ops::Deref for Loom {
    type Target = LoomClient;
    fn deref(&self) -> &LoomClient {
        &self.client
    }
}

impl Loom {
    async fn begin(client: LoomClient, record: String, dir: PathBuf) -> Result<Self> {
        let (tx, mut synced) = tokio::sync::mpsc::unbounded_channel();
        client
            .start_sync(move |state| {
                let _ = tx.send(state);
            })
            .await?;
        let rooms = Arc::<Mutex<Vec<RoomSummary>>>::default();
        let shown = rooms.clone();
        client
            .subscribe_rooms(move |rows| *shown.lock().unwrap() = rows)
            .await?;
        let first = async { while synced.recv().await.is_some_and(|state| state != "synced") {} };
        tokio::time::timeout(Duration::from_secs(WAIT), first)
            .await
            .context("Loom's first sync")?;
        Ok(Self {
            client,
            record,
            dir,
            rooms,
        })
    }

    /// As when the app is closed and opened again.
    async fn restart(self) -> Result<Self> {
        self.client.stop().await;
        let Self {
            client,
            record,
            dir,
            ..
        } = self;
        drop(client);
        pause(1.0).await;
        let client = LoomClient::restore(&dir, &record).await?;
        Self::begin(client, record, dir).await
    }

    /// This device's own token, for raw requests as this account.
    fn raw(&self, world: &World) -> Result<Raw> {
        Ok(Raw {
            http: world.http.clone(),
            url: world.url.clone(),
            token: self.client().access_token().context("signed in")?,
            id: self.user_id(),
        })
    }

    fn row(&self, room: &str) -> Option<RoomSummary> {
        let rows = self.rooms.lock().unwrap();
        rows.iter().find(|r| r.id == room).cloned()
    }

    /// Waits for the room's row in the inbox to be as it should.
    async fn row_is(
        &self,
        room: &str,
        what: &str,
        is: impl Fn(&RoomSummary) -> bool,
    ) -> Result<RoomSummary> {
        let mut last = None;
        let found = until(what, WAIT, async || {
            last = self.row(room);
            Ok(last.clone().filter(&is))
        })
        .await;
        found.with_context(|| match last {
            None => "the room is not in the inbox".to_owned(),
            Some(r) => format!(
                "name {:?} invite {} asked {} direct {} channel {} server {:?} unread {} last {:?} member {:?} of {:?}",
                r.name,
                r.invite,
                r.asked,
                r.is_direct,
                r.is_channel,
                r.server,
                r.unread,
                r.last_message,
                r.direct_member,
                r.member_count
            ),
        })
    }

    async fn row_gone(&self, room: &str) -> Result<()> {
        until("the room leaves the inbox", WAIT, async || {
            Ok(self.row(room).is_none().then_some(()))
        })
        .await
    }

    async fn open(&self, view: impl Into<ChatView<'_>>) -> Result<Entries> {
        let entries = Entries::default();
        let shown = entries.clone();
        self.subscribe_timeline(view, move |items| *shown.lock().unwrap() = items)
            .await?;
        Ok(entries)
    }

    /// Accepts the invite, and waits until it is a chat.
    async fn accept(&self, room: &str) -> Result<()> {
        self.row_is(room, "the invite is in the inbox", |r| r.invite)
            .await?;
        self.accept_invite(room).await?;
        self.row_is(room, "the invite is a chat", |r| !r.invite)
            .await?;
        Ok(())
    }

    /// Turns on cross-signing and a recovery key, as the first device does.
    async fn first_device(&self, person: &Person) -> Result<()> {
        match self.setup_recovery(Some(&person.password)).await? {
            RecoverySetup::Done(_) => Ok(()),
            // Not what it is: it would show a key.
            _ => bail!("recovery was not set up"),
        }
    }
}

/// Waits for an entry that `is` what is looked for.
async fn entry(
    entries: &Entries,
    what: &str,
    is: impl Fn(&TimelineEntry) -> bool,
) -> Result<TimelineEntry> {
    let found = until(what, WAIT, async || {
        Ok(entries.lock().unwrap().iter().find(|e| is(e)).cloned())
    })
    .await;
    found.with_context(|| {
        let all = entries.lock().unwrap();
        let last = all.iter().rev().take(6).rev();
        let last: Vec<_> = last.map(|e| format!("{}:{}", e.kind, e.body)).collect();
        format!("the chat ends {last:?}")
    })
}

async fn says(entries: &Entries, body: &str) -> Result<TimelineEntry> {
    entry(entries, &format!("Loom shows {body:?}"), |e| {
        e.body == body && e.kind != "utd" && e.event_id.is_some()
    })
    .await
}

fn shows(entries: &Entries, body: &str) -> bool {
    entries.lock().unwrap().iter().any(|e| e.body == body)
}

/// A room of Loom's account and `other`, both in it.
async fn shared(loom: &Loom, other: &Other<'_>, name: &str, encrypted: bool) -> Result<Room> {
    let me = loom.user_id();
    let id = other.person.raw.room(name, &[&me], encrypted).await?;
    loom.accept(&id).await?;
    let room = Room { id, encrypted };
    if encrypted {
        // Told before anything is sent, or it would go out for nobody.
        loom.row_is(&room.id, "Loom knows of the encryption", |r| r.encrypted)
            .await?;
        pause(1.0).await;
    }
    Ok(room)
}

// Two of an account's devices comparing emoji.

/// Without what only says how a symbol is drawn, which clients differ in.
fn plain_emoji(symbol: &str) -> String {
    symbol.replace('\u{fe0f}', "")
}

async fn sas_is(loom: &Loom, flow: &str, state: &str) -> Result<Vec<String>> {
    until(&format!("the verification is {state}"), WAIT, async || {
        let (now, _, emoji) = loom.sas_state(flow).await?;
        ensure!(
            now != "cancelled" || state == "cancelled",
            "it was cancelled"
        );
        let emoji: Vec<_> = emoji.iter().map(|(s, _)| plain_emoji(s)).collect();
        Ok((now == state && (state != "sas" || emoji.len() == 7)).then_some(emoji))
    })
    .await
}

/// `new` asks, `old` accepts, and both see the same emoji.
async fn verify_looms(old: &Loom, new: &Loom) -> Result<()> {
    let flow = new.request_self_verification().await?;
    until("the request arrives", WAIT, async || {
        Ok(old.incoming_verification().await.filter(|f| *f == flow))
    })
    .await?;
    old.advance_sas(&flow, SasAction::AcceptRequest).await?;
    sas_is(new, &flow, "ready").await?;
    new.advance_sas(&flow, SasAction::Start).await?;
    until("the compare can be accepted", WAIT, async || {
        old.advance_sas(&flow, SasAction::AcceptSas).await?;
        Ok(Some(()))
    })
    .await?;
    let (ours, theirs) = (
        sas_is(new, &flow, "sas").await?,
        sas_is(old, &flow, "sas").await?,
    );
    ensure!(ours == theirs, "the emoji differ: {ours:?} and {theirs:?}");
    old.advance_sas(&flow, SasAction::ConfirmMatch).await?;
    new.advance_sas(&flow, SasAction::ConfirmMatch).await?;
    sas_is(new, &flow, "done").await?;
    sas_is(old, &flow, "done").await?;
    has_keys(new).await
}

async fn has_keys(loom: &Loom) -> Result<()> {
    until(
        "the new device is verified and has the keys",
        WAIT,
        async || {
            let status = loom.e2ee_status().await?;
            Ok((status.device_verified && status.cross_signing_complete).then_some(()))
        },
    )
    .await
}

/// The same with mautrix-go as the new device.
async fn verify_mate(old: &Loom, new: &MateDevice<'_>) -> Result<()> {
    let flow = new.ask("verify", json!({"user": old.user_id()})).await?;
    let flow = flow.as_str().context("a flow")?;
    let mate_is = async |state: &str| {
        until(&format!("mautrix-go's side is {state}"), WAIT, async || {
            let now = new.ask("flows", json!({})).await?[flow].clone();
            ensure!(now["state"] != "cancelled", "{}", now["why"]);
            Ok((now["state"] == state).then_some(now))
        })
        .await
    };
    until("the request arrives", WAIT, async || {
        Ok(old.incoming_verification().await.filter(|f| f == flow))
    })
    .await?;
    old.advance_sas(flow, SasAction::AcceptRequest).await?;
    mate_is("ready").await?;
    new.ask("sas", json!({"flow": flow})).await?;
    until("the compare can be accepted", WAIT, async || {
        old.advance_sas(flow, SasAction::AcceptSas).await?;
        Ok(Some(()))
    })
    .await?;
    let theirs = sas_is(old, flow, "sas").await?;
    let ours = mate_is("sas").await?;
    let ours: Vec<_> = ours["emoji"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|e| e.as_str().map(plain_emoji))
        .collect();
    ensure!(ours == theirs, "the emoji differ: {ours:?} and {theirs:?}");
    old.advance_sas(flow, SasAction::ConfirmMatch).await?;
    new.ask("confirm", json!({"flow": flow})).await?;
    sas_is(old, flow, "done").await?;
    mate_is("done").await?;
    until("mautrix-go's device is verified", WAIT, async || {
        let trusted = new.ask("trusted", json!({})).await?;
        Ok((trusted == true).then_some(()))
    })
    .await
}

// #413 and #465.

const DRAFT: &str = "dev.petalnet.draft";

fn draft(body: &str, ts: u64, replaces: u64, reply: Option<&str>) -> String {
    let mut draft = json!({"body": body, "ts": ts, "replaces": replaces});
    if let Some(id) = reply {
        draft["m.relates_to"] = json!({"m.in_reply_to": {"event_id": id}});
    }
    draft.to_string()
}

async fn draft_is(loom: &Loom, room: &str, body: &str) -> Result<Value> {
    until(&format!("the draft {body:?} arrives"), WAIT, async || {
        let Some(draft) = loom.read_draft(room).await? else {
            return Ok(None);
        };
        let draft: Value = serde_json::from_str(&draft)?;
        Ok((draft["body"] == body).then_some(draft))
    })
    .await
}

async fn drafts(w: &World) -> Result<()> {
    let maya = w.person("Maya").await?;
    let a = w.loom(&maya).await?;
    a.first_device(&maya).await?;
    let raw = a.raw(w)?;
    let room = raw.room("Boat trip", &[], true).await?;
    let open_room = raw.room("Notice board", &[], false).await?;
    let original = raw
        .send(&open_room, "m.room.message", text("Who brings the map?"))
        .await?;
    let stored = async |room: &str| {
        raw.get(&format!(
            "v3/user/{}/rooms/{room}/account_data/{DRAFT}",
            raw.id
        ))
        .await
    };
    let b = w.loom(&maya).await?;
    for loom in [&a, &b] {
        loom.row_is(&room, "the room syncs", |_| true).await?;
        loom.row_is(&open_room, "the room syncs", |_| true).await?;
    }
    let ts = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)?
        .as_millis() as u64;

    w.check("413", "an unverified device may not write a draft", async {
        let refused = b.write_draft(&room, &draft("Too early", ts, 0, None)).await;
        ensure!(refused.is_err(), "it was written");
        pause(1.0).await;
        let e = stored(&room).await.err().context("the server has one")?;
        ensure!(e.to_string().contains("404"), "{e}");
        Ok(())
    })
    .await;
    w.check(
        "465",
        "a second Loom device is verified by emoji, without the recovery key",
        verify_looms(&a, &b),
    )
    .await
    .context("nothing more can be checked")?;
    for (kind, room) in [("encrypted", &room), ("unencrypted", &open_room)] {
        w.check(
            "465",
            &format!("a text draft goes from the first device to the second ({kind} room)"),
            async {
                a.write_draft(room, &draft("Running ten minutes late", ts + 1, 0, None))
                    .await?;
                draft_is(&b, room, "Running ten minutes late").await
            },
        )
        .await;
        w.check(
            "465",
            &format!("a reply draft goes back ({kind} room)"),
            async {
                b.write_draft(
                    room,
                    &draft("I have the map", ts + 2, ts + 1, Some(&original)),
                )
                .await?;
                let got = draft_is(&a, room, "I have the map").await?;
                ensure!(
                    got["m.relates_to"]["m.in_reply_to"]["event_id"] == *original,
                    "{got}"
                );
                Ok(())
            },
        )
        .await;
        w.check(
            "465",
            &format!("the raw account data tells nothing of it ({kind} room)"),
            async {
                let content = stored(room).await?;
                let mut fields: Vec<_> = content
                    .as_object()
                    .context("an object")?
                    .keys()
                    .cloned()
                    .collect();
                fields.sort();
                ensure!(
                    fields == ["algorithm", "ciphertext", "key_id", "nonce"],
                    "{fields:?}"
                );
                let raw = content.to_string();
                ensure!(
                    !raw.contains("map") && !raw.contains(&original),
                    "it holds the draft"
                );
                let sealed = content["ciphertext"]
                    .as_str()
                    .unwrap_or_default()
                    .trim_end_matches('=')
                    .len()
                    * 3
                    / 4;
                ensure!(sealed % 256 == 16, "{sealed} bytes: not padded");
                Ok(())
            },
        )
        .await;
        w.check(
            "413",
            &format!("clearing on one device arrives as an empty draft on the other ({kind} room)"),
            async {
                a.write_draft(room, &draft("", ts + 3, ts + 2, None))
                    .await?;
                let got = draft_is(&b, room, "").await?;
                ensure!(got.get("m.relates_to").is_none(), "{got}");
                Ok(())
            },
        )
        .await;
    }

    let other = w.mate(&maya).await?;
    let verified = w
        .check(
            "465",
            "a device on mautrix-go is verified by emoji with Loom",
            verify_mate(&a, &other),
        )
        .await;
    if verified.is_some() {
        w.check(
            "465",
            "that device is given the self-signing key by Loom",
            async { other.ask("secret", json!({})).await },
        )
        .await;
        w.check(
            "465",
            "a Go implementation of the document opens Loom's draft",
            async {
                a.write_draft(
                    &room,
                    &draft("Bring the “big” map 🗺", ts + 10, ts + 3, Some(&original)),
                )
                .await?;
                let got = other.ask("read-draft", json!({"room": room})).await?;
                ensure!(
                    got["body"] == "Bring the “big” map 🗺"
                        && got["ts"] == ts + 10
                        && got["m.relates_to"]["m.in_reply_to"]["event_id"] == *original,
                    "{got}"
                );
                Ok(())
            },
        )
        .await;
        w.check(
            "465",
            "Loom opens a draft the Go implementation wrote",
            async {
                let ask =
                    json!({"room": room, "body": "Bring <both> maps & a pen", "reply": original});
                let wrote = other.ask("write-draft", ask).await?;
                ensure!(wrote["replaces"] == ts + 10, "{wrote}");
                for loom in [&a, &b] {
                    let got = draft_is(loom, &room, "Bring <both> maps & a pen").await?;
                    ensure!(got["ts"] == wrote["ts"], "{got}");
                    ensure!(
                        got["m.relates_to"]["m.in_reply_to"]["event_id"] == *original,
                        "{got}"
                    );
                }
                let fetched = a.fetch_draft(&room).await?.context("the server's")?;
                ensure!(fetched.contains("both"), "{fetched}");
                Ok(())
            },
        )
        .await;
        w.check(
            "465",
            "Loom takes the Go implementation's clearing for one",
            async {
                other
                    .ask("write-draft", json!({"room": room, "body": ""}))
                    .await?;
                draft_is(&b, &room, "").await
            },
        )
        .await;
    }
    w.check(
        "413",
        "after the first device signed out, a new one verified by emoji reads the draft",
        async {
            let now = b.fetch_draft(&room).await?.context("the cleared one")?;
            let was = serde_json::from_str::<Value>(&now)?["ts"]
                .as_u64()
                .context("ts")?;
            a.write_draft(&room, &draft("Left for later", was + 1, was, None))
                .await?;
            draft_is(&b, &room, "Left for later").await?;
            a.logout_here().await?;
            let c = w.loom(&maya).await?;
            verify_looms(&b, &c).await?;
            draft_is(&c, &room, "Left for later").await
        },
    )
    .await;
    Ok(())
}

// #252.

const IGNORED: &str = "m.ignored_user_list";

async fn ignoring(w: &World) -> Result<()> {
    let maya = w.person("Maya").await?;
    let (ben, cleo) = (w.person("Ben").await?, w.person("Cleo").await?);
    let before = format!("@someone-else:{SERVER}");
    maya.raw
        .set_account_data(IGNORED, json!({"ignored_users": {&before: {}}}))
        .await?;
    let room = maya
        .raw
        .room("Garden club", &[&ben.raw.id, &cleo.raw.id], false)
        .await?;
    for person in [&ben, &cleo] {
        person.raw.join(&room).await?;
    }
    // One Ben is not in.
    let quiet = maya.raw.room("Book club", &[&cleo.raw.id], false).await?;
    cleo.raw.join(&quiet).await?;
    let sent = text("Chapter two by Friday");
    cleo.raw.send(&quiet, "m.room.message", sent).await?;
    let say =
        async |who: &Person, body: &str| who.raw.send(&room, "m.room.message", text(body)).await;
    say(&cleo, "The seeds are here").await?;
    say(&ben, "I dug up the tulips").await?;
    let loom = w.loom(&maya).await?;
    let alerts = Arc::<Mutex<Vec<String>>>::default();
    let heard = alerts.clone();
    loom.subscribe_notifications(move |_, _, what| {
        if let PushResult::Message { sender_id, .. } = what {
            heard.lock().unwrap().push(sender_id);
        }
    })
    .await;
    let chat = loom.open(&room).await?;
    says(&chat, "I dug up the tulips").await?;
    says(&chat, "The seeds are here").await?;
    loom.row_is(&room, "the preview is Ben's", |r| {
        r.last_message.as_deref() == Some("I dug up the tulips")
    })
    .await?;

    w.check(
        "252",
        "ignoring someone takes their messages from the open chat and the preview",
        async {
            loom.set_ignored(&ben.raw.id, true).await?;
            until("Ben's message leaves", WAIT, async || {
                Ok((!shows(&chat, "I dug up the tulips")).then_some(()))
            })
            .await?;
            loom.row_is(&room, "the preview is not Ben's", |r| {
                r.last_message.as_deref() != Some("I dug up the tulips")
            })
            .await
        },
    )
    .await;
    w.check(
        "252",
        "other people's messages are still there after the sync echo",
        async {
            refilled(&loom, &room, &chat).await?;
            says(&chat, "The seeds are here").await?;
            ensure!(!shows(&chat, "I dug up the tulips"), "Ben's is back");
            loom.row_is(&room, "the preview is Cleo's", |r| {
                r.last_message.as_deref() == Some("The seeds are here")
            })
            .await
        },
    )
    .await;
    w.check("252", "a chat they are not in keeps its preview", async {
        loom.row_is(&quiet, "its last message", |r| {
            r.last_message.as_deref() == Some("Chapter two by Friday")
        })
        .await?;
        Ok(())
    })
    .await;
    w.check(
        "252",
        "the server's list has them and who was on it before",
        async {
            let list = maya.raw.account_data(IGNORED).await?;
            let users = list["ignored_users"].as_object().context("a list")?;
            ensure!(
                users.contains_key(&ben.raw.id) && users.contains_key(&before),
                "{list}"
            );
            Ok(())
        },
    )
    .await;
    w.check(
        "252",
        "what they send while ignored never shows, alerts or counts as unread",
        async {
            loom.mark_read(&room, true, None).await?;
            loom.row_is(&room, "all is read", |r| r.unread == 0).await?;
            alerts.lock().unwrap().clear();
            say(&ben, "Can you hear me").await?;
            pause(4.0).await;
            ensure!(!shows(&chat, "Can you hear me"), "it shows");
            let row = loom.row(&room).context("the row")?;
            ensure!(row.unread == 0, "unread {}", row.unread);
            ensure!(alerts.lock().unwrap().is_empty(), "it alerted");
            say(&cleo, "Quiet today").await?;
            says(&chat, "Quiet today").await?;
            until("Cleo's message alerts", WAIT, async || {
                Ok(alerts.lock().unwrap().contains(&cleo.raw.id).then_some(()))
            })
            .await?;
            ensure!(
                !alerts.lock().unwrap().contains(&ben.raw.id),
                "Ben's alerted"
            );
            Ok(())
        },
    )
    .await;
    w.check(
        "252",
        "another client taking them off the list brings their earlier messages back",
        async {
            maya.raw
                .set_account_data(IGNORED, json!({"ignored_users": {&before: {}}}))
                .await?;
            until("Loom's list follows", WAIT, async || {
                Ok((loom.ignored_users().await == [before.clone()]).then_some(()))
            })
            .await?;
            refilled(&loom, &room, &chat).await?;
            says(&chat, "I dug up the tulips").await
        },
    )
    .await;
    pause(3.0).await;
    let open = shows(&chat, "Can you hear me");
    let loom = loom.restart().await?;
    let chat = loom.open(&room).await?;
    says(&chat, "Quiet today").await?;
    while !loom.paginate_back(&room, 50).await? {}
    pause(2.0).await;
    let reopened = shows(&chat, "Can you hear me");
    w.note(
        "252",
        "a message sent while they were ignored, once they no longer are",
        &format!("in the open chat: {open}; after a restart and scrolling back: {reopened}"),
    );
    w.check(
        "252",
        "a message sent while they were ignored can be read after a restart",
        async {
            ensure!(reopened, "it does not come back");
            Ok(())
        },
    )
    .await;
    w.check(
        "252",
        "another client adding someone hides them here",
        async {
            let list = json!({"ignored_users": {&before: {}, &cleo.raw.id: {}}});
            maya.raw.set_account_data(IGNORED, list).await?;
            until("Cleo's messages leave", WAIT, async || {
                Ok(
                    (!shows(&chat, "Quiet today") && !shows(&chat, "The seeds are here"))
                        .then_some(()),
                )
            })
            .await?;
            refilled(&loom, &room, &chat).await?;
            says(&chat, "I dug up the tulips").await
        },
    )
    .await;
    Ok(())
}

/// The SDK lets go of every room's messages when the server has a new ignore
/// list. The app then loads the open chat again, as is done here.
async fn refilled(loom: &Loom, room: &str, chat: &Entries) -> Result<()> {
    until("the chat empties", WAIT, async || {
        Ok(chat.lock().unwrap().is_empty().then_some(()))
    })
    .await?;
    while !loom.paginate_back(room, 30).await? {}
    Ok(())
}

// #242.

async fn invites(w: &World) -> Result<()> {
    let maya = w.person("Maya").await?;
    let loom = w.loom(&maya).await?;
    let ben = Other::new(w, "Ben").await?;
    let theirs = &ben.person.raw;
    let me = loom.user_id();
    for encrypted in [false, true] {
        let kind = Room {
            id: String::new(),
            encrypted,
        }
        .kind();
        let room = theirs.room("Picnic", &[&me], encrypted).await?;
        w.check(
            "242",
            &format!("an invite shows who sent it ({kind})"),
            async {
                let row = loom
                    .row_is(&room, "the invite arrives", |r| r.invite)
                    .await?;
                ensure!(
                    row.inviter.as_deref() == Some(ben.id()),
                    "{:?}",
                    row.inviter
                );
                ensure!(row.name == "Picnic", "{}", row.name);
                Ok(())
            },
        )
        .await;
        w.check(
            "242",
            &format!("accepted, it is a chat with messages both ways ({kind})"),
            async {
                loom.accept(&room).await?;
                theirs.is(&room, &me, "join").await?;
                if encrypted {
                    loom.row_is(&room, "it is encrypted", |r| r.encrypted)
                        .await?;
                    pause(1.0).await;
                }
                let room = Room {
                    id: room.clone(),
                    encrypted,
                };
                let chat = loom.open(&room.id).await?;
                ben.send(&room, "m.room.message", text("Glad you came"))
                    .await?;
                says(&chat, "Glad you came").await?;
                loom.send_text(&room.id, "Thanks for asking me").await?;
                let sent = says(&chat, "Thanks for asking me").await?;
                let got = ben.event(&room, &sent.event_id.context("sent")?).await?;
                ensure!(got["content"]["body"] == "Thanks for asking me", "{got}");
                Ok(())
            },
        )
        .await;
    }
    let declined = theirs.room("Early swim", &[&me], false).await?;
    w.check(
        "242",
        "declined, the server has it as left and the room is gone",
        async {
            loom.row_is(&declined, "the invite arrives", |r| r.invite)
                .await?;
            loom.decline_invite(&declined).await?;
            theirs.is(&declined, &me, "leave").await?;
            loom.row_gone(&declined).await
        },
    )
    .await;
    w.check(
        "242",
        "declined once, a new invite to the same room can be accepted and used",
        async {
            let choir = theirs.room("Choir", &[&me], false).await?;
            loom.row_is(&choir, "the invite arrives", |r| r.invite)
                .await?;
            loom.decline_invite(&choir).await?;
            // The sync after it has the leave.
            pause(3.0).await;
            theirs.invite(&choir, &me).await?;
            loom.accept(&choir).await?;
            let chat = loom.open(&choir).await?;
            theirs
                .send(&choir, "m.room.message", text("Seven o'clock then"))
                .await?;
            says(&chat, "Seven o'clock then").await?;
            loom.row_is(&choir, "its preview", |r| {
                r.last_message.as_deref() == Some("Seven o'clock then")
            })
            .await?;
            Ok(())
        },
    )
    .await;
    let joined = theirs.room("Old book club", &[&me], false).await?;
    loom.accept(&joined).await?;
    w.check(
        "242",
        "messages in another chat arrive while an invite is declined",
        async {
            let chat = loom.open(&joined).await?;
            let invite = theirs.room("Night swim", &[&me], false).await?;
            loom.row_is(&invite, "the invite arrives", |r| r.invite)
                .await?;
            let talk = async {
                for n in 1..=40 {
                    let line = text(&format!("Page {n}"));
                    theirs.send(&joined, "m.room.message", line).await?;
                }
                anyhow::Ok(())
            };
            let decline = async {
                pause(0.1).await;
                loom.decline_invite(&invite).await
            };
            tokio::try_join!(talk, decline)?;
            says(&chat, "Page 40").await?;
            pause(3.0).await;
            // A sync can leave messages out, but then says how to get them.
            while !loom.paginate_back(&joined, 50).await? {}
            pause(2.0).await;
            let missing: Vec<_> = (1..=40)
                .map(|n| format!("Page {n}"))
                .filter(|body| !shows(&chat, body))
                .collect();
            ensure!(missing.is_empty(), "not shown: {missing:?}");
            Ok(())
        },
    )
    .await;
    w.check("242", "declining an invite that calls a joined room its predecessor leaves that one alone", async {
        let next = theirs
            .create(json!({"name": "New book club", "preset": "private_chat", "invite": [&me],
                           "creation_content": {"predecessor": {"room_id": joined, "event_id": "$gone"}}}))
            .await?;
        loom.row_is(&next, "the invite arrives", |r| r.invite).await?;
        loom.decline_invite(&next).await?;
        theirs.is(&next, &me, "leave").await?;
        pause(3.0).await;
        ensure!(theirs.membership(&joined, &me).await? == "join", "it was left too");
        loom.row_is(&joined, "it is still in the inbox", |r| !r.invite).await
    })
    .await;
    for accept in [true, false] {
        let what = if accept { "accepted" } else { "declined" };
        w.check("242", &format!("a space's invite can be {what}"), async {
            let space = theirs
                .create(
                    json!({"name": "Allotments", "preset": "private_chat", "invite": [&me],
                               "creation_content": {"type": "m.space"}}),
                )
                .await?;
            loom.row_is(&space, "the invite arrives", |r| r.invite)
                .await?;
            if accept {
                loom.accept_invite(&space).await?;
                theirs.is(&space, &me, "join").await?;
                loom.row_is(&space, "it is a space", |r| r.is_space && !r.invite)
                    .await?;
            } else {
                loom.decline_invite(&space).await?;
                theirs.is(&space, &me, "leave").await?;
                loom.row_gone(&space).await?;
            }
            Ok(())
        })
        .await;
    }
    w.check(
        "242",
        "an invite to a direct chat is one once accepted",
        async {
            let room = theirs
                .create(
                    json!({"preset": "trusted_private_chat", "is_direct": true, "invite": [&me]}),
                )
                .await?;
            loom.accept(&room).await?;
            loom.row_is(&room, "it is direct", |r| r.is_direct).await?;
            until("m.direct has it", WAIT, async || {
                let direct = maya.raw.account_data("m.direct").await?;
                let rooms = direct[ben.id()].as_array().cloned().unwrap_or_default();
                Ok(rooms.contains(&json!(room)).then_some(()))
            })
            .await
        },
    )
    .await;
    w.check(
        "242",
        "an ignored person's invites are not shown, from before or after",
        async {
            let before = theirs.room("Quiz night", &[&me], false).await?;
            loom.row_is(&before, "the invite arrives", |r| r.invite)
                .await?;
            loom.set_ignored(ben.id(), true).await?;
            loom.row_gone(&before).await?;
            let after = theirs.room("Quiz night again", &[&me], false).await?;
            pause(4.0).await;
            ensure!(loom.row(&after).is_none(), "the later one shows");
            let still = theirs.membership(&before, &me).await?;
            w.note("242", "the server's word on the hidden invite", &still);
            Ok(())
        },
    )
    .await;
    loom.set_ignored(ben.id(), false).await?;
    w.check(
        "242",
        "a declined invite is not back after a restart, nor on a new device",
        async {
            let loom = loom.restart().await?;
            loom.row_is(&joined, "the inbox is there", |_| true).await?;
            ensure!(loom.row(&declined).is_none(), "it is back after a restart");
            let id = matrix_sdk::ruma::RoomId::parse(&declined)?;
            ensure!(
                loom.client().get_room(&id).is_none(),
                "the device still has the room"
            );
            let new = w.loom(&maya).await?;
            new.row_is(&joined, "the inbox is there", |_| true).await?;
            ensure!(new.row(&declined).is_none(), "it is on a new device");
            Ok(())
        },
    )
    .await;
    Ok(())
}

async fn knocks(w: &World) -> Result<()> {
    let maya = w.person("Maya").await?;
    let (ben, cleo) = (w.person("Ben").await?, w.person("Cleo").await?);
    let loom = w.loom(&maya).await?;
    let room = loom.create_group("Choir", None, &[]).await?;
    loom.row_is(&room, "the group is there", |_| true).await?;
    w.check("242", "Loom opens a group to requests", async {
        loom.set_join_rule(&room, "knock", &[]).await?;
        let rule = maya.raw.state(&room, "m.room.join_rules", "").await?;
        ensure!(rule["join_rule"] == "knock", "{rule}");
        Ok(())
    })
    .await
    .context("no room to knock on")?;
    let asks = async |who: &Person, reason: &str| {
        who.raw
            .call(
                "POST",
                &format!("v3/knock/{room}"),
                json!({"reason": reason}),
            )
            .await?;
        until("the request shows with its reason", WAIT, async || {
            let people = loom.moderated_people(&room).await?;
            Ok(people
                .into_iter()
                .find(|p| p.user_id == who.raw.id && p.membership == "knock")
                .filter(|p| p.reason.as_deref() == Some(reason)))
        })
        .await
    };
    w.check(
        "242",
        "a request shows with its reason and can be accepted",
        async {
            asks(&ben, "I sing bass").await?;
            ensure!(loom.accept_knock(&room, &ben.raw.id).await?, "not asking");
            maya.raw.is(&room, &ben.raw.id, "invite").await?;
            ben.raw.join(&room).await
        },
    )
    .await;
    w.check("242", "a request can be turned down", async {
        asks(&cleo, "I sing alto").await?;
        ensure!(
            loom.decline_knock(&room, &cleo.raw.id, None).await?,
            "not asking"
        );
        maya.raw.is(&room, &cleo.raw.id, "leave").await
    })
    .await;
    w.check(
        "242",
        "a request that was taken back is no longer there",
        async {
            asks(&cleo, "Second try").await?;
            cleo.raw
                .call("POST", &format!("v3/rooms/{room}/leave"), json!({}))
                .await?;
            until("the request goes", WAIT, async || {
                let people = loom.moderated_people(&room).await?;
                Ok((!people.iter().any(|p| p.user_id == cleo.raw.id)).then_some(()))
            })
            .await?;
            ensure!(
                !loom.accept_knock(&room, &cleo.raw.id).await?,
                "it could be accepted"
            );
            Ok(())
        },
    )
    .await;

    let theirs = ben
        .raw
        .create(json!({"name": "Orchestra", "preset": "private_chat",
                       "room_alias_name": format!("orchestra-{}", w.run),
                       "initial_state": [{"type": "m.room.join_rules", "state_key": "",
                                          "content": {"join_rule": "knock"}}]}))
        .await?;
    let me = loom.user_id();
    let asked = async |reason: &str| {
        let address = format!("#orchestra-{}:{SERVER}", w.run);
        let found = loom.find_room(&address, &[]).await?;
        let found = found.map_err(|r| anyhow::anyhow!("{r:?}"))?;
        ensure!(found.entry == Entry::Ask, "{found:?}");
        let answer = loom
            .ask_to_join(&found.room_id, &found.via, Some(reason))
            .await?;
        answer.map_err(|r| anyhow::anyhow!("{r:?}"))?;
        ben.raw.is(&theirs, &me, "knock").await?;
        let member = ben.raw.state(&theirs, "m.room.member", &me).await?;
        ensure!(member["reason"] == reason, "{member}");
        loom.row_is(&theirs, "the inbox says so", |r| r.asked).await
    };
    w.check(
        "242",
        "Loom asks to join, and the other side sees it",
        asked("I play the cello"),
    )
    .await;
    w.check("242", "Loom takes its request back", async {
        loom.withdraw_request(&theirs).await?;
        ben.raw.is(&theirs, &me, "leave").await?;
        loom.row_gone(&theirs).await
    })
    .await;
    w.check(
        "242",
        "a request of Loom's that is accepted arrives as an invite",
        async {
            asked("Still playing the cello").await?;
            ben.raw
                .call(
                    "POST",
                    &format!("v3/rooms/{theirs}/invite"),
                    json!({"user_id": me}),
                )
                .await?;
            loom.row_is(&theirs, "it is an invite", |r| r.invite && !r.asked)
                .await?;
            loom.accept(&theirs).await?;
            ben.raw.is(&theirs, &me, "join").await
        },
    )
    .await;
    Ok(())
}

// #260.

async fn joining(w: &World) -> Result<()> {
    let maya = w.person("Maya").await?;
    let ben = w.person("Ben").await?;
    let loom = w.loom(&maya).await?;
    let me = loom.user_id();
    let open = ben
        .raw
        .create(
            json!({"name": "Town square", "topic": "For everyone", "preset": "public_chat",
                       "room_alias_name": format!("square-{}", w.run)}),
        )
        .await?;
    let address = format!("#square-{}:{SERVER}", w.run);
    w.check(
        "260",
        "an address leads to its room, which can be joined",
        async {
            let found = loom.find_room(&address, &[]).await?;
            let found = found.map_err(|r| anyhow::anyhow!("{r:?}"))?;
            ensure!(
                found.room_id == open
                    && found.name.as_deref() == Some("Town square")
                    && found.topic.as_deref() == Some("For everyone")
                    && found.entry == Entry::Join,
                "{found:?}"
            );
            let answer = loom.join_room(&found.room_id, &found.via).await?;
            answer.map_err(|r| anyhow::anyhow!("{r:?}"))?;
            ben.raw.is(&open, &me, "join").await?;
            loom.row_is(&open, "it is in the inbox", |r| r.name == "Town square")
                .await?;
            let chat = loom.open(&open).await?;
            ben.raw
                .send(&open, "m.room.message", text("Welcome"))
                .await?;
            says(&chat, "Welcome").await
        },
    )
    .await;
    w.check(
        "260",
        "a room ID with a server to ask leads there too",
        async {
            let second = ben
                .raw
                .create(json!({"name": "Side street", "preset": "public_chat"}))
                .await?;
            let found = loom.find_room(&second, &[SERVER.to_owned()]).await?;
            let found = found.map_err(|r| anyhow::anyhow!("{r:?}"))?;
            ensure!(found.name.as_deref() == Some("Side street"), "{found:?}");
            let answer = loom.join_room(&found.room_id, &found.via).await?;
            answer.map_err(|r| anyhow::anyhow!("{r:?}"))?;
            ben.raw.is(&second, &me, "join").await
        },
    )
    .await;
    w.check("260", "an address nobody has is not found", async {
        let found = loom.find_room(&format!("#nowhere:{SERVER}"), &[]).await?;
        ensure!(found == Err(Refusal::NotFound), "{found:?}");
        Ok(())
    })
    .await;
    w.check("260", "a private room does not let Loom in", async {
        let closed = ben.raw.room("Back room", &[], false).await?;
        let answer = loom.join_room(&closed, &[]).await?;
        ensure!(answer == Err(Refusal::Forbidden), "{answer:?}");
        ensure!(loom.row(&closed).is_none(), "it is in the inbox");
        Ok(())
    })
    .await;
    Ok(())
}

/// A PNG whose left half is see-through and whose right half is `rgb`.
fn png(width: u32, height: u32, rgb: [u8; 3]) -> Vec<u8> {
    fn crc(bytes: &[u8]) -> u32 {
        !bytes.iter().fold(!0u32, |mut c, b| {
            c ^= u32::from(*b);
            for _ in 0..8 {
                c = if c & 1 == 1 {
                    c >> 1 ^ 0xedb8_8320
                } else {
                    c >> 1
                };
            }
            c
        })
    }
    fn chunk(out: &mut Vec<u8>, kind: &[u8; 4], data: &[u8]) {
        out.extend((data.len() as u32).to_be_bytes());
        let body = [kind.as_slice(), data].concat();
        out.extend(&body);
        out.extend(crc(&body).to_be_bytes());
    }
    let alphas = (0..width).map(|x| if x < width / 2 { 0 } else { 255 });
    let mut row = vec![0];
    row.extend(alphas.flat_map(|alpha| [rgb[0], rgb[1], rgb[2], alpha]));
    let pixels = row.repeat(height as usize);
    // Zlib without compressing.
    let mut data = vec![0x78, 0x01];
    let blocks = pixels.chunks(65535).count();
    for (n, block) in pixels.chunks(65535).enumerate() {
        data.push(u8::from(n + 1 == blocks));
        data.extend((block.len() as u16).to_le_bytes());
        data.extend((!(block.len() as u16)).to_le_bytes());
        data.extend(block);
    }
    let (a, b) = pixels.iter().fold((1u32, 0u32), |(a, b), p| {
        let a = (a + u32::from(*p)) % 65521;
        (a, (b + a) % 65521)
    });
    data.extend((b << 16 | a).to_be_bytes());
    let mut out = b"\x89PNG\r\n\x1a\n".to_vec();
    let size = [width.to_be_bytes(), height.to_be_bytes()].concat();
    chunk(
        &mut out,
        b"IHDR",
        &[size.as_slice(), &[8, 6, 0, 0, 0]].concat(),
    );
    chunk(&mut out, b"IDAT", &data);
    chunk(&mut out, b"IEND", &[]);
    out
}

async fn media(w: &World) -> Result<()> {
    let maya = w.person("Maya").await?;
    let loom = w.loom(&maya).await?;
    let ben = Other::new(w, "Ben").await?;
    let photo = png(900, 700, [200, 60, 90]);
    w.check("260", "the server gives no file without a token", async {
        let url = ben.person.raw.upload(&photo, "image/png").await?;
        ensure!(
            ben.person.raw.download(&url, true).await? == photo,
            "changed"
        );
        ensure!(
            ben.person.raw.download(&url, false).await.is_err(),
            "it did"
        );
        Ok(())
    })
    .await;
    for encrypted in [false, true] {
        let room = shared(&loom, &ben, "Holiday photos", encrypted).await?;
        let kind = room.kind();
        let chat = loom.open(&room.id).await?;
        w.check(
            "260",
            &format!("Loom opens a photo from the other client ({kind})"),
            async {
                let place = ben.upload(&room, &photo, "image/png").await?;
                let info =
                    json!({"mimetype": "image/png", "w": 900, "h": 700, "size": photo.len()});
                let content = with(
                    json!({"msgtype": "m.image", "body": "beach.png", "info": info}),
                    place,
                );
                let id = ben.send(&room, "m.room.message", content).await?;
                let shown = entry(&chat, "the photo", |e| e.event_id.as_ref() == Some(&id)).await?;
                let media = shown.media.context("no media")?;
                ensure!(
                    shown.kind == "image" && media.width == Some(900),
                    "{media:?}"
                );
                ensure!(
                    loom.media_bytes(&media.source, None).await? == photo,
                    "changed"
                );
                // As the chat asks for it.
                let small = loom.media_bytes(&media.source, Some((320, 320))).await?;
                ensure!(!small.is_empty(), "no thumbnail");
                Ok(())
            },
        )
        .await;
        w.check(
            "260",
            &format!("the other client opens a photo from Loom ({kind})"),
            async {
                loom.send_media(
                    &room.id,
                    photo.clone(),
                    "dunes.png",
                    "image/png",
                    Some("The dunes".into()),
                    Some(900),
                    Some(700),
                    None,
                    None,
                    None,
                    None,
                )
                .await?;
                let sent = entry(&chat, "the photo is sent", |e| {
                    e.is_own && e.kind == "image" && e.event_id.is_some()
                })
                .await?;
                let got = ben.event(&room, &sent.event_id.context("sent")?).await?;
                let content = &got["content"];
                ensure!(
                    content["msgtype"] == "m.image"
                        && content["filename"] == "dunes.png"
                        && content["body"] == "The dunes",
                    "{content}"
                );
                ensure!(content["file"].is_null() != encrypted, "{content}");
                ensure!(ben.download(content).await? == photo, "changed");
                Ok(())
            },
        )
        .await;
    }
    Ok(())
}

// #236.

async fn threads(w: &World) -> Result<()> {
    let maya = w.person("Maya").await?;
    let mut loom = w.loom(&maya).await?;
    let ben = Other::new(w, "Ben").await?;
    for encrypted in [false, true] {
        let room = shared(&loom, &ben, "Kitchen", encrypted).await?;
        let kind = room.kind();
        let root = ben
            .send(&room, "m.room.message", text("What do we cook?"))
            .await?;
        let mut replies = vec![];
        for n in 1..=25 {
            let last = replies.last().unwrap_or(&root).clone();
            let relates = json!({"rel_type": "m.thread", "event_id": root, "is_falling_back": true,
                                 "m.in_reply_to": {"event_id": last}});
            let content = with(text(&format!("Idea {n}")), json!({"m.relates_to": relates}));
            replies.push(ben.send(&room, "m.room.message", content).await?);
        }
        loom.set_thread_replies_hidden(true);
        let view = ChatView {
            room: &room.id,
            thread: Some(&root),
        };
        w.check(
            "236",
            &format!("a thread from the other client is a summary under its root ({kind})"),
            async {
                let chat = loom.open(&room.id).await?;
                // The replies stay in the chat until their root is loaded.
                while !loom.paginate_back(&room.id, 30).await? {}
                let shown = entry(&chat, "a summary of 25 replies", |e| {
                    e.event_id.as_ref() == Some(&root)
                        && e.thread.as_ref().is_some_and(|t| t.count == 25)
                })
                .await?;
                let thread = shown.thread.context("the summary")?;
                let latest = thread.latest.context("the latest")?;
                ensure!(
                    latest.body == "Idea 25" && thread.people.len() == 1,
                    "{latest:?}"
                );
                ensure!(!shows(&chat, "Idea 25"), "the replies are in the chat too");
                Ok(())
            },
        )
        .await;
        // A device that was not there when the replies came has only the last.
        loom = loom.restart().await?;
        loom.set_thread_replies_hidden(true);
        let chat = loom.open(&room.id).await?;
        w.check(
            "236",
            &format!("it opens with every reply, in order ({kind})"),
            async {
                let thread = loom.open(view).await?;
                until("all 25", WAIT, async || {
                    loom.paginate_back(view, 20).await?;
                    let all = thread.lock().unwrap();
                    let bodies: Vec<_> = all
                        .iter()
                        .filter(|e| e.kind == "text")
                        .map(|e| e.body.clone())
                        .collect();
                    let wanted: Vec<_> = std::iter::once("What do we cook?".to_owned())
                        .chain((1..=25).map(|n| format!("Idea {n}")))
                        .collect();
                    ensure!(bodies == wanted, "{bodies:?}");
                    Ok(Some(()))
                })
                .await
            },
        )
        .await;
        let thread = loom.open(view).await?;
        w.check(
            "236",
            &format!("Loom's reply in it is in that thread there ({kind})"),
            async {
                loom.send_text(view, "Soup, all of it").await?;
                let sent = says(&thread, "Soup, all of it").await?;
                let got = ben.event(&room, &sent.event_id.context("sent")?).await?;
                let relates = &got["content"]["m.relates_to"];
                ensure!(
                    relates["rel_type"] == "m.thread" && relates["event_id"] == *root,
                    "{got}"
                );
                ensure!(relates["is_falling_back"] == true, "{relates}");
                // The server, which clients ask for a thread, agrees.
                let page = ben
                    .person
                    .raw
                    .get(&format!(
                        "v1/rooms/{}/relations/{root}/m.thread?limit=100",
                        room.id
                    ))
                    .await?;
                ensure!(
                    page["chunk"].as_array().map(Vec::len) == Some(26),
                    "{} there",
                    page["chunk"].as_array().map_or(0, Vec::len)
                );
                Ok(())
            },
        )
        .await;
        w.check(
            "260",
            &format!(
                "answering a message inside a thread, from the chat, stays in the thread ({kind})"
            ),
            async {
                // With the replies in the chat, as before threads could be opened.
                loom.set_thread_replies_hidden(false);
                let answered = says(&chat, "Idea 25").await?;
                loom.item_action(
                    &room.id,
                    &answered.id,
                    ItemAction::Reply("The last is best".into()),
                )
                .await?;
                let sent = says(&chat, "The last is best").await?;
                loom.set_thread_replies_hidden(true);
                let got = ben.event(&room, &sent.event_id.context("sent")?).await?;
                let relates = &got["content"]["m.relates_to"];
                ensure!(
                    relates["rel_type"] == "m.thread"
                        && relates["event_id"] == *root
                        && relates["m.in_reply_to"]["event_id"] == *replies[24]
                        && relates["is_falling_back"] != true,
                    "{relates}"
                );
                Ok(())
            },
        )
        .await;
        w.check(
            "236",
            &format!("a thread begun in Loom is one there ({kind})"),
            async {
                let root = ben
                    .send(&room, "m.room.message", text("Who shops?"))
                    .await?;
                says(&chat, "Who shops?").await?;
                let view = ChatView {
                    room: &room.id,
                    thread: Some(&root),
                };
                let thread = loom.open(view).await?;
                loom.send_text(view, "I can go").await?;
                let sent = says(&thread, "I can go").await?;
                let got = ben.event(&room, &sent.event_id.context("sent")?).await?;
                let relates = &got["content"]["m.relates_to"];
                ensure!(
                    relates["rel_type"] == "m.thread" && relates["event_id"] == *root,
                    "{got}"
                );
                let stored = ben.person.raw.event(&room.id, &root).await?;
                let summary = &stored["unsigned"]["m.relations"]["m.thread"];
                ensure!(summary["count"] == 1, "the server's summary: {summary}");
                entry(&chat, "the summary in Loom", |e| {
                    e.event_id.as_ref() == Some(&root)
                        && e.thread.as_ref().is_some_and(|t| t.count == 1)
                })
                .await
            },
        )
        .await;
        w.check("236", &format!("reading it in Loom clears the unread state in both ({kind})"), async {
            let relates = json!({"rel_type": "m.thread", "event_id": root, "is_falling_back": true,
                                 "m.in_reply_to": {"event_id": replies[24]}});
            let content = with(text("One more idea"), json!({"m.relates_to": relates}));
            ben.send(&room, "m.room.message", content).await?;
            says(&thread, "One more idea").await?;
            loom.row_is(&room.id, "the chat is unread", |r| r.unread > 0).await?;
            loom.mark_thread_read(&room.id, &root, false, None).await?;
            loom.mark_read(&room.id, false, None).await?;
            loom.row_is(&room.id, "the chat is read", |r| r.unread == 0).await?;
            let filter = json!({"room": {"timeline": {"unread_thread_notifications": true}}}).to_string();
            let filter = filter.replace('{', "%7B").replace('}', "%7D").replace('"', "%22");
            until("the server counts nothing unread", WAIT, async || {
                let sync = maya.raw.get(&format!("v3/sync?timeout=0&set_presence=offline&filter={filter}")).await?;
                let room = &sync["rooms"]["join"][&room.id];
                let main = room["unread_notifications"]["notification_count"].as_u64();
                let in_threads = room["unread_thread_notifications"].as_object().map_or(0, |all| {
                    all.values().filter_map(|t| t["notification_count"].as_u64()).sum()
                });
                ensure!(main == Some(0) && in_threads == 0, "chat {main:?}, threads {in_threads}: {}", room["unread_notifications"]);
                Ok(Some(()))
            })
            .await
        })
        .await;
    }
    Ok(())
}

// #237.

const TEXT: &str = "org.matrix.msc1767.text";

fn poll(question: &str, disclosed: bool) -> Value {
    let kind = if disclosed {
        "disclosed"
    } else {
        "undisclosed"
    };
    json!({
        TEXT: format!("{question} 1. Tea 2. Coffee"),
        "org.matrix.msc3381.poll.start": {
            "question": {TEXT: question},
            "kind": format!("org.matrix.msc3381.poll.{kind}"),
            "max_selections": 1,
            "answers": [{"id": "tea", TEXT: "Tea"}, {"id": "coffee", TEXT: "Coffee"}],
        }
    })
}

/// A vote for `answer`, or none to take it back.
fn vote(poll: &str, answers: &[&str]) -> Value {
    json!({"m.relates_to": {"rel_type": "m.reference", "event_id": poll},
           "org.matrix.msc3381.poll.response": {"answers": answers}})
}

fn end(poll: &str) -> Value {
    json!({"m.relates_to": {"rel_type": "m.reference", "event_id": poll}, TEXT: "Ended",
           "org.matrix.msc3381.poll.end": {}})
}

/// What each person chose, by the rules of MSC3381: the last vote counts.
/// Neither other client counts polls itself, so this does, from what it got.
async fn counted(
    other: &Other<'_>,
    room: &Room,
    poll: &str,
) -> Result<HashMap<String, Vec<String>>> {
    let mut votes = HashMap::new();
    for e in other.events(room).await? {
        if e["type"] == "org.matrix.msc3381.poll.response"
            && e["content"]["m.relates_to"]["event_id"] == poll
        {
            let answers = e["content"]["org.matrix.msc3381.poll.response"]["answers"].as_array();
            let answers = answers.into_iter().flatten();
            let answers: Vec<_> = answers
                .filter_map(|a| a.as_str().map(str::to_owned))
                .collect();
            votes.insert(e["sender"].as_str().unwrap_or_default().to_owned(), answers);
        }
    }
    votes.retain(|_, answers| !answers.is_empty());
    Ok(votes)
}

async fn polls(w: &World) -> Result<()> {
    let maya = w.person("Maya").await?;
    let loom = w.loom(&maya).await?;
    let me = loom.user_id();
    let (ben, cleo) = (Other::new(w, "Ben").await?, Other::new(w, "Cleo").await?);
    for encrypted in [false, true] {
        let room = shared(&loom, &ben, "Office", encrypted).await?;
        let kind = room.kind();
        ben.person
            .raw
            .call(
                "POST",
                &format!("v3/rooms/{}/invite", room.id),
                json!({"user_id": cleo.id()}),
            )
            .await?;
        cleo.person.raw.join(&room.id).await?;
        let chat = loom.open(&room.id).await?;
        entry(&chat, "Loom knows Cleo is in", |e| {
            e.kind == "state_join" && e.sender == cleo.id()
        })
        .await?;
        pause(1.0).await;
        let shown = async |id: &str, what: &str, is: &dyn Fn(&loom_core::Poll) -> bool| {
            let e = entry(&chat, what, |e| {
                e.event_id.as_deref() == Some(id) && e.poll.as_ref().is_some_and(is)
            })
            .await;
            e.with_context(|| {
                let all = chat.lock().unwrap();
                format!(
                    "{:?}",
                    all.iter()
                        .find(|e| e.event_id.as_deref() == Some(id))
                        .map(|e| &e.poll)
                )
            })
        };
        let voters = |p: &loom_core::Poll, n: usize| {
            let mut all = p.answers[n].voters.clone();
            all.sort();
            all
        };
        let id = ben
            .send(
                &room,
                "org.matrix.msc3381.poll.start",
                poll("Tea or coffee?", true),
            )
            .await?;
        w.check(
            "237",
            &format!("a poll shows its question and answers ({kind})"),
            async {
                let e = shown(&id, "the poll", &|_| true).await?;
                let p = e.poll.context("poll")?;
                let answers: Vec<_> = p.answers.iter().map(|a| a.text.as_str()).collect();
                ensure!(
                    e.body == "Tea or coffee?"
                        && answers == ["Tea", "Coffee"]
                        && p.revealed
                        && !p.ended,
                    "{p:?}"
                );
                Ok(())
            },
        )
        .await;
        w.check(
            "237",
            &format!("a vote, a changed one and one taken back count there ({kind})"),
            async {
                for choice in [&["tea"][..], &["coffee"], &[]] {
                    let item = shown(&id, "the poll", &|_| true).await?.id;
                    let choice: Vec<_> = choice.iter().map(|c| (*c).to_owned()).collect();
                    loom.item_action(&room.id, &item, ItemAction::Vote(choice.clone()))
                        .await?;
                    let what = format!("the other client counts {choice:?}");
                    until(&what, WAIT, async || {
                        let votes = counted(&ben, &room, &id).await?;
                        Ok((votes.get(&me).cloned().unwrap_or_default() == choice).then_some(()))
                    })
                    .await?;
                    shown(&id, "Loom shows its own vote", &|p| {
                        p.answers.iter().all(|a| a.mine == choice.contains(&a.id))
                    })
                    .await?;
                }
                Ok(())
            },
        )
        .await;
        w.check(
            "237",
            &format!("Loom counts the others' votes, also changed and taken back ({kind})"),
            async {
                let response = "org.matrix.msc3381.poll.response";
                ben.send(&room, response, vote(&id, &["tea"])).await?;
                cleo.send(&room, response, vote(&id, &["tea"])).await?;
                let mut both = [ben.id().to_owned(), cleo.id().to_owned()];
                both.sort();
                shown(&id, "two for tea", &|p| voters(p, 0) == both).await?;
                cleo.send(&room, response, vote(&id, &["coffee"])).await?;
                shown(&id, "one each", &|p| {
                    voters(p, 0) == [ben.id()] && voters(p, 1) == [cleo.id()]
                })
                .await?;
                ben.send(&room, response, vote(&id, &[])).await?;
                shown(&id, "one for coffee", &|p| {
                    voters(p, 0).is_empty() && voters(p, 1) == [cleo.id()]
                })
                .await
            },
        )
        .await;
        w.check(
            "237",
            &format!("an end by someone who may not end it changes nothing ({kind})"),
            async {
                cleo.send(&room, "org.matrix.msc3381.poll.end", end(&id))
                    .await?;
                ben.send(&room, "m.room.message", text("Still open?"))
                    .await?;
                says(&chat, "Still open?").await?;
                pause(2.0).await;
                shown(&id, "it is open", &|p| !p.ended).await?;
                ben.send(&room, "org.matrix.msc3381.poll.end", end(&id))
                    .await?;
                shown(&id, "its creator ends it", &|p| p.ended).await
            },
        )
        .await;
        w.check(
            "237",
            &format!("an undisclosed poll keeps its result until it ends ({kind})"),
            async {
                let id = ben
                    .send(
                        &room,
                        "org.matrix.msc3381.poll.start",
                        poll("Secret snack?", false),
                    )
                    .await?;
                ben.send(
                    &room,
                    "org.matrix.msc3381.poll.response",
                    vote(&id, &["coffee"]),
                )
                .await?;
                let item = shown(&id, "the poll", &|_| true).await?.id;
                loom.item_action(&room.id, &item, ItemAction::Vote(vec!["tea".into()]))
                    .await?;
                pause(2.0).await;
                shown(&id, "it tells no votes", &|p| {
                    !p.revealed
                        && p.answers[0].mine
                        && p.answers
                            .iter()
                            .all(|a| !a.voters.contains(&ben.id().to_owned()))
                })
                .await?;
                ben.send(&room, "org.matrix.msc3381.poll.end", end(&id))
                    .await?;
                shown(&id, "the result", &|p| {
                    p.ended
                        && p.revealed
                        && voters(p, 0) == [me.clone()]
                        && voters(p, 1) == [ben.id()]
                })
                .await
            },
        )
        .await;
        w.check(
            "237",
            &format!("a poll made and ended in Loom reads right there ({kind})"),
            async {
                let answers = ["Train".to_owned(), "Boat".to_owned()];
                loom.send_poll(&room.id, "How do we travel?", &answers, 1, true)
                    .await?;
                let mine = entry(&chat, "Loom's poll", |e| {
                    e.body == "How do we travel?" && e.event_id.is_some()
                })
                .await?;
                let id = mine.event_id.clone().context("sent")?;
                let got = ben.event(&room, &id).await?;
                let start = &got["content"]["org.matrix.msc3381.poll.start"];
                ensure!(
                    got["type"] == "org.matrix.msc3381.poll.start"
                        && start["question"][TEXT] == "How do we travel?"
                        && start["answers"][1][TEXT] == "Boat"
                        && start["max_selections"] == 1
                        && start["kind"] == "org.matrix.msc3381.poll.disclosed",
                    "{got}"
                );
                let fallback = got["content"][TEXT].as_str().unwrap_or_default();
                ensure!(
                    fallback.contains("How do we travel?") && fallback.contains("Boat"),
                    "fallback {fallback:?}"
                );
                let boat = start["answers"][1]["id"].as_str().context("an ID")?;
                ben.send(
                    &room,
                    "org.matrix.msc3381.poll.response",
                    vote(&id, &[boat]),
                )
                .await?;
                shown(&id, "Ben's vote", &|p| voters(p, 1) == [ben.id()]).await?;
                let item = shown(&id, "the poll", &|_| true).await?.id;
                loom.item_action(&room.id, &item, ItemAction::EndPoll)
                    .await?;
                let ended = ben
                    .find(&room, "the end", |e| {
                        e["type"] == "org.matrix.msc3381.poll.end"
                            && e["content"]["m.relates_to"]["event_id"] == *id
                    })
                    .await?;
                ensure!(
                    ended["sender"] == me
                        && ended["content"]["m.relates_to"]["rel_type"] == "m.reference",
                    "{ended}"
                );
                shown(&id, "it has ended", &|p| p.ended).await
            },
        )
        .await;
        w.check("237", &format!("a poll in the stable format shows, votes and ends ({kind})"), async {
            let words = |t: &str| json!([{"body": t}]);
            let content = json!({"m.text": words("Lunch? 1. Soup 2. Salad"), "m.poll": {
                "kind": "m.disclosed", "max_selections": 1, "question": {"m.text": words("Lunch?")},
                "answers": [{"m.id": "soup", "m.text": words("Soup")}, {"m.id": "salad", "m.text": words("Salad")}]}});
            let id = ben.send(&room, "m.poll.start", content).await?;
            let e = shown(&id, "the poll", &|p| p.question == "Lunch?" && p.answers.len() == 2).await?;
            let refer = json!({"rel_type": "m.reference", "event_id": id});
            ben.send(&room, "m.poll.response", json!({"m.relates_to": refer, "m.selections": ["salad"]})).await?;
            shown(&id, "Ben's vote", &|p| voters(p, 1) == [ben.id()]).await?;
            loom.item_action(&room.id, &e.id, ItemAction::Vote(vec!["soup".into()])).await?;
            ben.find(&room, "Loom's vote", |e| {
                e["type"] == "m.poll.response" && e["sender"] == *me && e["content"]["m.selections"] == json!(["soup"])
            })
            .await?;
            ben.send(&room, "m.poll.end", json!({"m.relates_to": refer, "m.text": words("Ended")})).await?;
            shown(&id, "the end", &|p| p.ended).await
        })
        .await;
    }
    // Whether a new poll notifies by the server's default rules.
    let ids = async |kind: &str| -> Result<Vec<String>> {
        let rules = maya.raw.get("v3/pushrules/").await?;
        let rules = rules["global"][kind]
            .as_array()
            .cloned()
            .unwrap_or_default();
        Ok(rules
            .iter()
            .filter_map(|r| r["rule_id"].as_str())
            .filter(|r| r.contains("poll"))
            .map(str::to_owned)
            .collect())
    };
    let named = [ids("override").await?, ids("underride").await?].concat();
    let quiet = ben.person.raw.room("Poll only", &[&me], false).await?;
    loom.accept(&quiet).await?;
    loom.mark_read(&quiet, true, None).await?;
    ben.person
        .raw
        .send(
            &quiet,
            "org.matrix.msc3381.poll.start",
            poll("Anyone?", true),
        )
        .await?;
    pause(2.0).await;
    let sync = maya.raw.first_sync().await?;
    let count = &sync["rooms"]["join"][&quiet]["unread_notifications"]["notification_count"];
    w.note("237", "a new poll under the server's default push rules", &format!(
        "rules that name polls: {named:?}; notifications counted for one poll in a group: {count}"));
    Ok(())
}

// #42.

async fn spaces(w: &World) -> Result<()> {
    let maya = w.person("Maya").await?;
    let ben = w.person("Ben").await?;
    let cleo = w.person("Cleo").await?;
    let loom = w.loom(&maya).await?;
    let me = loom.user_id();
    let space = async |name: &str| {
        let id = ben
            .raw
            .create(
                json!({"name": name, "preset": "private_chat", "invite": [&me],
                                       "creation_content": {"type": "m.space"}}),
            )
            .await?;
        loom.accept(&id).await?;
        anyhow::Ok(id)
    };
    let chat = async |name: &str| {
        // A private room of two stays a chat, so there are three.
        let id = ben.raw.room(name, &[&me, &cleo.raw.id], false).await?;
        cleo.raw.join(&id).await?;
        loom.accept(&id).await?;
        anyhow::Ok(id)
    };
    let child = async |space: &str, room: &str, on: bool| {
        let content = if on {
            json!({"via": [SERVER]})
        } else {
            json!({})
        };
        ben.raw
            .set_state(space, "m.space.child", room, content)
            .await
    };
    let village = space("Village").await?;
    let hall = chat("Hall").await?;
    loom.row_is(&hall, "it begins as a chat", |r| !r.is_channel)
        .await?;
    w.check("42", "a room added to a space is under its name", async {
        child(&village, &hall, true).await?;
        loom.row_is(&hall, "it is under Village", |r| {
            r.server.as_deref() == Some("Village")
        })
        .await
    })
    .await;
    w.check(
        "42",
        "a room of three in a space is a channel",
        loom.row_is(&hall, "it is a channel", |r| r.is_channel),
    )
    .await;
    w.check(
        "42",
        "taken out again, it is a chat without a restart",
        async {
            child(&village, &hall, false).await?;
            loom.row_is(&hall, "it is a chat", |r| {
                !r.is_channel && r.server.is_none()
            })
            .await
        },
    )
    .await;
    w.check(
        "42",
        "a room of a space in a space is under the outer one",
        async {
            let sports = space("Sports").await?;
            let pitch = chat("Pitch").await?;
            child(&sports, &pitch, true).await?;
            loom.row_is(&pitch, "it is under Sports", |r| {
                r.server.as_deref() == Some("Sports")
            })
            .await?;
            child(&village, &sports, true).await?;
            loom.row_is(&pitch, "it is under Village", |r| {
                r.server.as_deref() == Some("Village")
            })
            .await
        },
    )
    .await;
    w.check("42", "a direct chat added to a space stays a chat", async {
        let direct = ben
            .raw
            .create(json!({"preset": "trusted_private_chat", "is_direct": true, "invite": [&me]}))
            .await?;
        loom.accept(&direct).await?;
        loom.row_is(&direct, "it is direct", |r| r.is_direct)
            .await?;
        child(&village, &direct, true).await?;
        child(&village, &hall, true).await?;
        // The later change has arrived, so the earlier one has too.
        loom.row_is(&hall, "Hall is under Village", |r| r.server.is_some())
            .await?;
        pause(1.0).await;
        loom.row_is(&direct, "it is still a chat", |r| {
            r.is_direct && !r.is_channel
        })
        .await
    })
    .await;
    w.check(
        "42",
        "a room in a space nobody else is in stays a chat",
        async {
            let own = maya
                .raw
                .create(json!({"name": "My folder", "creation_content": {"type": "m.space"}}))
                .await?;
            let choir = chat("Choir").await?;
            maya.raw
                .set_state(&own, "m.space.child", &choir, json!({"via": [SERVER]}))
                .await?;
            loom.row_is(&choir, "it is a chat of three, under the folder", |r| {
                !r.is_channel
                    && r.server.as_deref() == Some("My folder")
                    && r.member_count == Some(3)
            })
            .await
        },
    )
    .await;
    let loom = w
        .check("42", "all of it is the same after a restart", async {
            let loom = loom.restart().await?;
            loom.row_is(&hall, "Hall is a channel under Village", |r| {
                r.server.as_deref() == Some("Village") && r.is_channel
            })
            .await?;
            Ok(loom)
        })
        .await
        .context("no restart")?;
    w.check(
        "42",
        "who left while Loom was closed is not counted, behind a gap in the messages",
        async {
            loom.stop().await;
            cleo.raw
                .call("POST", &format!("v3/rooms/{hall}/leave"), json!({}))
                .await?;
            for n in 0..40 {
                let line = json!({"msgtype": "m.text", "body": format!("Line {n}")});
                ben.raw.send(&hall, "m.room.message", line).await?;
            }
            let loom = loom.restart().await?;
            loom.row_is(&hall, "it is a chat of two", |r| {
                r.member_count == Some(2) && !r.is_channel
            })
            .await
        },
    )
    .await;
    Ok(())
}

// #243.

async fn direct(w: &World) -> Result<()> {
    let maya = w.person("Maya").await?;
    let ben = Other::new(w, "Ben").await?;
    let old_friend = format!("@old-friend:{SERVER}");
    maya.raw
        .set_account_data("m.direct", json!({&old_friend: ["!long-ago:interop.test"]}))
        .await?;
    let loom = w.loom(&maya).await?;
    let me = loom.user_id();
    let id = w
        .check(
            "243",
            "a direct chat is started",
            loom.start_direct_chat(ben.id()),
        )
        .await
        .context("no chat")?;
    w.check(
        "243",
        "m.direct has the chat, and what it had before",
        async {
            let direct = maya.raw.account_data("m.direct").await?;
            ensure!(
                direct[ben.id()] == json!([id])
                    && direct[&old_friend] == json!(["!long-ago:interop.test"]),
                "{direct}"
            );
            Ok(())
        },
    )
    .await;
    w.check(
        "243",
        "the chat is encrypted, and the invite says it is direct",
        async {
            let encryption = maya.raw.state(&id, "m.room.encryption", "").await?;
            ensure!(
                encryption["algorithm"] == "m.megolm.v1.aes-sha2",
                "{encryption}"
            );
            let sync = ben.person.raw.first_sync().await?;
            let state = &sync["rooms"]["invite"][&id]["invite_state"]["events"];
            let invite = state
                .as_array()
                .into_iter()
                .flatten()
                .find(|e| e["state_key"] == *ben.id());
            ensure!(
                invite.is_some_and(|e| e["content"]["is_direct"] == true),
                "{state}"
            );
            Ok(())
        },
    )
    .await;
    w.check(
        "243",
        "a second start gives the same chat while the other is only invited",
        async {
            ensure!(loom.start_direct_chat(ben.id()).await? == id, "another one");
            Ok(())
        },
    )
    .await;
    ben.person.raw.join(&id).await?;
    w.check(
        "243",
        "and after they joined, also after a restart",
        async {
            loom.row_is(&id, "it is a direct chat", |r| r.is_direct)
                .await?;
            ensure!(loom.start_direct_chat(ben.id()).await? == id, "another one");
            let joined = maya.raw.get("v3/joined_rooms").await?;
            ensure!(joined["joined_rooms"] == json!([id]), "{joined}");
            Ok(())
        },
    )
    .await;
    w.check(
        "243",
        "the inbox knows that the chat is with them, and of two",
        loom.row_is(&id, "it is a direct chat with Ben", |r| {
            r.direct_member.as_deref() == Some(ben.id()) && r.member_count == Some(2)
        }),
    )
    .await;
    w.check(
        "437",
        "a chat of two says who the other one is, as a bot's chat needs",
        loom.row_is(&id, "it is with Ben alone", |r| {
            r.lone_member.as_deref() == Some(ben.id())
        }),
    )
    .await;
    let room = Room {
        id: id.clone(),
        encrypted: true,
    };
    w.check(
        "243",
        "an encrypted message and its answer can be read on both sides",
        async {
            let chat = loom.open(&id).await?;
            loom.send_text(&id, "Hello Ben").await?;
            let hello = says(&chat, "Hello Ben").await?.event_id.context("sent")?;
            ben.event(&room, &hello).await?;
            let answer = with(
                text("Hello Maya"),
                json!({"m.relates_to": {"m.in_reply_to": {"event_id": hello}}}),
            );
            ben.send(&room, "m.room.message", answer).await?;
            let got = says(&chat, "Hello Maya").await?;
            ensure!(
                got.reply.is_some_and(|r| r.event_id == hello),
                "not an answer"
            );
            loom.item_action(&id, &got.id, ItemAction::Reply("How are you".into()))
                .await?;
            let sent = says(&chat, "How are you").await?.event_id.context("sent")?;
            let there = ben.event(&room, &sent).await?;
            ensure!(
                there["content"]["m.relates_to"]["m.in_reply_to"]["event_id"]
                    == json!(got.event_id),
                "{there}"
            );
            Ok(())
        },
    )
    .await;
    w.check(
        "243",
        "a group has its name, photo, encryption and invite, and is no direct chat",
        async {
            let photo = png(96, 96, [40, 120, 90]);
            let group = loom
                .create_group("Book swap", Some(photo.clone()), &[ben.id().to_owned()])
                .await?;
            let state = async |kind: &str| maya.raw.state(&group, kind, "").await;
            ensure!(state("m.room.name").await?["name"] == "Book swap", "name");
            ensure!(
                state("m.room.join_rules").await?["join_rule"] == "invite",
                "join rule"
            );
            ensure!(
                state("m.room.encryption").await?["algorithm"] == "m.megolm.v1.aes-sha2",
                "encryption"
            );
            let avatar = state("m.room.avatar").await?;
            let bytes = ben
                .person
                .raw
                .download(avatar["url"].as_str().context("no photo")?, true)
                .await?;
            ensure!(
                bytes.starts_with(b"\x89PNG") && bytes.len() >= photo.len() / 2,
                "the photo"
            );
            maya.raw.is(&group, ben.id(), "invite").await?;
            let direct = maya.raw.account_data("m.direct").await?;
            ensure!(!direct.to_string().contains(&group), "{direct}");
            let row = loom
                .row_is(&group, "it is in the inbox", |r| r.name == "Book swap")
                .await?;
            ensure!(
                !row.is_direct && row.avatar.is_some() && !row.invite,
                "{row:?}"
            );
            Ok(())
        },
    )
    .await;
    w.check(
        "243",
        "people are found by their whole ID and by name",
        async {
            // The directory only has people one shares a room with.
            let found = loom.find_people(ben.id(), 10).await?;
            ensure!(
                found
                    .iter()
                    .any(|p| p.user_id == ben.id() && p.name.as_deref() == Some("Ben")),
                "{found:?}"
            );
            until("the directory has Ben", WAIT, async || {
                let found = loom.find_people("Ben", 10).await?;
                Ok(found.iter().any(|p| p.user_id == ben.id()).then_some(()))
            })
            .await?;
            let found = loom.find_people(&me, 10).await?;
            ensure!(!found.iter().any(|p| p.user_id == me), "it finds oneself");
            Ok(())
        },
    )
    .await;
    Ok(())
}

// #251.

type Seen = Arc<Mutex<Option<Option<Presence>>>>;

async fn watch(loom: &Loom, user: &str) -> Result<Seen> {
    let seen = Seen::default();
    let shown = seen.clone();
    loom.subscribe_presence_until(user, SubscriptionStop::default(), move |now| {
        *shown.lock().unwrap() = Some(now);
        true
    })
    .await?;
    Ok(seen)
}

async fn seen_as(
    seen: &Seen,
    what: &str,
    secs: u64,
    is: impl Fn(&Option<Presence>) -> bool,
) -> Result<Option<Presence>> {
    let found = until(what, secs, async || {
        Ok(seen.lock().unwrap().clone().filter(&is))
    })
    .await;
    found.with_context(|| format!("it is {:?}", seen.lock().unwrap()))
}

fn now_ms() -> u64 {
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH);
    now.map(|d| d.as_millis() as u64).unwrap_or_default()
}

/// A client that syncs as online until it is dropped.
struct Online(tokio::task::JoinHandle<()>);

impl Online {
    fn new(raw: &Raw) -> Self {
        let raw = raw.clone();
        Self(tokio::spawn(async move {
            let mut since = String::new();
            loop {
                match raw
                    .get(&format!("v3/sync?set_presence=online&timeout=5000{since}"))
                    .await
                {
                    Ok(sync) => {
                        since =
                            format!("&since={}", sync["next_batch"].as_str().unwrap_or_default())
                    }
                    Err(_) => pause(0.5).await,
                }
            }
        }))
    }
}

impl Drop for Online {
    fn drop(&mut self) {
        self.0.abort();
    }
}

async fn presence(w: &World) -> Result<()> {
    let (maya, ben) = (w.person("Maya").await?, w.person("Ben").await?);
    let loom = w.loom(&maya).await?;
    let room = ben
        .raw
        .create(
            json!({"preset": "trusted_private_chat", "is_direct": true, "invite": [&maya.raw.id]}),
        )
        .await?;
    loom.accept(&room).await?;
    // How Loom is seen from the outside.
    let told = async || -> Result<String> {
        let now = ben
            .raw
            .get(&format!("v3/presence/{}/status", maya.raw.id))
            .await?;
        Ok(now["presence"].as_str().unwrap_or_default().to_owned())
    };
    w.check(
        "251",
        "syncing with no window open does not show Loom as online",
        async {
            for _ in 0..8 {
                let now = told().await?;
                ensure!(now != "online", "{now}");
                pause(1.0).await;
            }
            Ok(())
        },
    )
    .await;
    let seen = watch(&loom, &ben.raw.id).await?;
    let online = Online::new(&ben.raw);
    w.check("251", "someone whose client syncs is online", async {
        seen_as(&seen, "Ben is online", WAIT, |p| {
            p.as_ref().is_some_and(|p| p.online)
        })
        .await
    })
    .await;
    w.check(
        "251",
        "ignoring them hides it, and no longer ignoring them brings it back",
        async {
            loom.set_ignored(&ben.raw.id, true).await?;
            seen_as(&seen, "nothing is said", WAIT, Option::is_none).await?;
            loom.set_ignored(&ben.raw.id, false).await?;
            seen_as(&seen, "Ben is back", WAIT, |p| {
                p.as_ref().is_some_and(|p| p.online)
            })
            .await
        },
    )
    .await;
    w.check(
        "251",
        "gone, they were last active about when they left",
        async {
            drop(online);
            let left = now_ms();
            let p = seen_as(&seen, "Ben is offline", 120, |p| {
                p.as_ref().is_some_and(|p| !p.online)
            })
            .await?;
            let last = p.and_then(|p| p.last_active).context("no time")?;
            // A sync counts as activity for as long as the server waited on it.
            ensure!(
                last.abs_diff(left) < 15_000,
                "{} s off",
                last.abs_diff(left) / 1000
            );
            Ok(())
        },
    )
    .await;
    let window = Arc::new(AtomicU64::new(0));
    let number = window.clone();
    loom.open_window(move |id| {
        number.store(id.into(), Ordering::SeqCst);
        true
    });
    let window = until("the window has its number", 5, async || {
        Ok(u32::try_from(window.load(Ordering::SeqCst))
            .ok()
            .filter(|id| *id != 0))
    })
    .await?;
    w.check(
        "251",
        "with a window on screen Loom is seen online",
        async {
            loom.say_presence(Some(window), true, Some(false), loom.presence_ticket());
            until("Loom is online", WAIT, async || {
                Ok((told().await? == "online").then_some(()))
            })
            .await
        },
    )
    .await;
    w.check(
        "251",
        "with Ghost Mode on it is seen offline, and stays so over long polls",
        async {
            loom.say_presence(Some(window), true, Some(true), loom.presence_ticket());
            until("Loom is offline", 10, async || {
                Ok((told().await? != "online").then_some(()))
            })
            .await?;
            let end = Instant::now() + Duration::from_secs(95);
            while Instant::now() < end {
                let now = told().await?;
                ensure!(now != "online", "it is {now} again");
                pause(1.0).await;
            }
            Ok(())
        },
    )
    .await;
    Ok(())
}

async fn no_presence(w: &World) -> Result<()> {
    let (maya, ben) = (w.person("Maya").await?, w.person("Ben").await?);
    let loom = w.loom(&maya).await?;
    let room = ben
        .raw
        .create(
            json!({"preset": "trusted_private_chat", "is_direct": true, "invite": [&maya.raw.id]}),
        )
        .await?;
    loom.accept(&room).await?;
    w.check(
        "251",
        "a server with presence off says nothing of anyone, and nothing fails",
        async {
            let seen = watch(&loom, &ben.raw.id).await?;
            let _online = Online::new(&ben.raw);
            seen_as(&seen, "an answer", WAIT, Option::is_none).await?;
            let window = Arc::new(AtomicU64::new(0));
            let number = window.clone();
            loom.open_window(move |id| {
                number.store(id.into(), Ordering::SeqCst);
                true
            });
            pause(1.0).await;
            let window = window.load(Ordering::SeqCst) as u32;
            loom.say_presence(Some(window), true, Some(false), loom.presence_ticket());
            let chat = loom.open(&room).await?;
            ben.raw
                .send(&room, "m.room.message", text("Still works"))
                .await?;
            says(&chat, "Still works").await?;
            pause(10.0).await;
            seen_as(&seen, "still nothing", 1, Option::is_none).await
        },
    )
    .await;
    Ok(())
}

// #238.

/// What a file is by its first bytes.
fn kind_of(bytes: &[u8]) -> &'static str {
    match bytes {
        [0x89, b'P', b'N', b'G', ..] => "PNG",
        [0xff, 0xd8, ..] => "JPEG",
        [
            b'R',
            b'I',
            b'F',
            b'F',
            _,
            _,
            _,
            _,
            b'W',
            b'E',
            b'B',
            b'P',
            ..,
        ] => "WebP",
        _ => "something else",
    }
}

async fn stickers(w: &World) -> Result<()> {
    let maya = w.person("Maya").await?;
    let loom = w.loom(&maya).await?;
    let ben = Other::new(w, "Ben").await?;
    let picture = png(400, 300, [240, 170, 30]);
    let webp = made(
        w,
        "sticker.png",
        &picture,
        "sticker.webp",
        &[&["cwebp", "-quiet", "-lossless", "{in}", "-o", "{out}"]],
    );
    for encrypted in [false, true] {
        let room = shared(&loom, &ben, "Stickers", encrypted).await?;
        let chat = loom.open(&room.id).await?;
        let mut ways = vec![(
            "a plain url",
            json!({"url": ben.person.raw.upload(&picture, "image/png").await?}),
        )];
        if encrypted {
            ways.push((
                "an encrypted file",
                ben.upload(&room, &picture, "image/png").await?,
            ));
        }
        for (way, place) in ways {
            let kind = room.kind();
            w.check(
                "238",
                &format!("a sticker with {way} is one in Loom ({kind})"),
                async {
                    let info =
                        json!({"mimetype": "image/png", "w": 400, "h": 300, "size": picture.len()});
                    let content = with(json!({"body": "Waving cat", "info": info}), place.clone());
                    let id = ben.send(&room, "m.sticker", content).await?;
                    let e =
                        entry(&chat, "the sticker", |e| e.event_id.as_ref() == Some(&id)).await?;
                    let media = e.media.context("no media")?;
                    let mxc = place["url"]
                        .as_str()
                        .or(place["file"]["url"].as_str())
                        .context("a place")?;
                    ensure!(
                        e.kind == "sticker" && media.source.contains(mxc),
                        "{} {media:?}",
                        e.kind
                    );
                    ensure!(
                        (media.width, media.height) == (Some(400), Some(300)),
                        "{media:?}"
                    );
                    ensure!(media.mimetype.as_deref() == Some("image/png"), "{media:?}");
                    ensure!(
                        loom.media_bytes(&media.source, None).await? == picture,
                        "changed"
                    );
                    loom.row_is(&room.id, "the preview says so", |r| {
                        r.last_message.as_deref() == Some("Sticker")
                    })
                    .await?;
                    let answer = with(
                        text("Nice cat"),
                        json!({"m.relates_to": {"m.in_reply_to": {"event_id": id}}}),
                    );
                    ben.send(&room, "m.room.message", answer).await?;
                    until("the answer's quote says so", WAIT, async || {
                        let all = chat.lock().unwrap();
                        let quote = all
                            .iter()
                            .rev()
                            .find(|e| e.body == "Nice cat")
                            .and_then(|e| e.reply.clone());
                        let quote = quote.filter(|q| q.event_id == id).and_then(|q| q.body);
                        ensure!(quote.as_deref() == Some("Sticker"), "{quote:?}");
                        Ok(Some(()))
                    })
                    .await
                },
            )
            .await;
        }
        w.check(
            "238",
            &format!(
                "one that says nothing of its picture still has it ({})",
                room.kind()
            ),
            async {
                let place = ben.upload(&room, &picture, "image/png").await?;
                let id = ben
                    .send(
                        &room,
                        "m.sticker",
                        with(json!({"body": "Cat", "info": {}}), place),
                    )
                    .await?;
                let e = entry(&chat, "the sticker", |e| e.event_id.as_ref() == Some(&id)).await?;
                let media = e.media.context("no media")?;
                ensure!(e.kind == "sticker" && media.width.is_none(), "{media:?}");
                ensure!(
                    loom.media_bytes(&media.source, None).await? == picture,
                    "changed"
                );
                Ok(())
            },
        )
        .await;
        if !encrypted {
            let mut found = vec![];
            for (name, bytes) in [("PNG", Some(&picture)), ("WebP", webp.as_ref())] {
                let Some(bytes) = bytes else {
                    found.push(format!("{name}: not made"));
                    continue;
                };
                let url = ben
                    .person
                    .raw
                    .upload(bytes, &format!("image/{}", name.to_lowercase()))
                    .await?;
                let id = ben
                    .send(
                        &room,
                        "m.sticker",
                        json!({"body": name, "info": {}, "url": url}),
                    )
                    .await?;
                let e = entry(&chat, "the sticker", |e| e.event_id.as_ref() == Some(&id)).await?;
                let source = e.media.context("no media")?.source;
                let small = loom.media_bytes(&source, Some((320, 320))).await?;
                found.push(format!("{name}: {}", kind_of(&small)));
            }
            w.note(
                "238",
                "what the server makes of a see-through picture as a thumbnail",
                &found.join(", "),
            );
        }
    }
    Ok(())
}

/// A file made by a program of this computer's; None where it has none.
fn made(w: &World, from: &str, bytes: &[u8], to: &str, ways: &[&[&str]]) -> Option<Vec<u8>> {
    let (from, to) = (w.dir.join(from), w.dir.join(to));
    std::fs::write(&from, bytes).ok()?;
    for way in ways {
        let args = way[1..].iter().map(|a| match *a {
            "{in}" => from.clone().into_os_string(),
            "{out}" => to.clone().into_os_string(),
            other => other.into(),
        });
        let ran = Command::new(way[0])
            .args(args)
            .stderr(Stdio::null())
            .stdout(Stdio::null())
            .status();
        if ran.is_ok_and(|s| s.success()) {
            return std::fs::read(&to).ok();
        }
    }
    None
}

// #235.

/// Two seconds of a tone that swells, as a WAV file, and its loudness.
fn tone() -> (Vec<u8>, Vec<f32>) {
    const RATE: u32 = 16_000;
    let samples = RATE * 2;
    let mut data = Vec::new();
    for n in 0..samples {
        let loud = n as f32 / samples as f32;
        let wave = (n as f32 / RATE as f32 * 440.0 * std::f32::consts::TAU).sin();
        data.extend(((wave * loud * 20_000.0) as i16).to_le_bytes());
    }
    let mut wav = b"RIFF".to_vec();
    wav.extend((36 + data.len() as u32).to_le_bytes());
    wav.extend(b"WAVEfmt ");
    wav.extend(16u32.to_le_bytes());
    wav.extend([1u16, 1].iter().flat_map(|n| n.to_le_bytes()));
    wav.extend([RATE, RATE * 2].iter().flat_map(|n| n.to_le_bytes()));
    wav.extend([2u16, 16].iter().flat_map(|n| n.to_le_bytes()));
    wav.extend(b"data");
    wav.extend((data.len() as u32).to_le_bytes());
    wav.extend(data);
    // More levels than an event may hold.
    (wav, (0..150).map(|n| n as f32 / 149.0).collect())
}

async fn voice(w: &World) -> Result<()> {
    let maya = w.person("Maya").await?;
    let loom = w.loom(&maya).await?;
    let ben = Other::new(w, "Ben").await?;
    let (wav, levels) = tone();
    let aac = made(
        w,
        "voice.wav",
        &wav,
        "voice.m4a",
        &[
            &["afconvert", "-f", "m4af", "-d", "aac", "{in}", "{out}"],
            &["ffmpeg", "-y", "-i", "{in}", "-c:a", "aac", "{out}"],
        ],
    );
    if aac.is_none() {
        w.write(
            "235",
            "a real AAC file",
            "not run",
            &"neither afconvert nor ffmpeg is here",
        );
    }
    for encrypted in [false, true] {
        let room = shared(&loom, &ben, "Voice notes", encrypted).await?;
        let chat = loom.open(&room.id).await?;
        let kind = room.kind();
        for (name, mime, bytes) in [
            ("note.m4a", "audio/mp4", aac.as_ref()),
            ("note.wav", "audio/wav", Some(&wav)),
        ] {
            let Some(bytes) = bytes else { continue };
            let sent = async |duration: Option<u64>, waveform: Option<Vec<f32>>| {
                let known: Vec<_> = chat
                    .lock()
                    .unwrap()
                    .iter()
                    .filter_map(|e| e.event_id.clone())
                    .collect();
                loom.send_media(
                    &room.id,
                    bytes.clone(),
                    name,
                    mime,
                    None,
                    None,
                    None,
                    duration,
                    waveform,
                    None,
                    None,
                )
                .await?;
                let mine = entry(&chat, "it is sent", |e| {
                    e.kind == "audio" && e.event_id.as_ref().is_some_and(|id| !known.contains(id))
                })
                .await?;
                let got = ben
                    .event(&room, mine.event_id.as_deref().context("sent")?)
                    .await?;
                anyhow::Ok((mine, got["content"].clone()))
            };
            w.check(
                "235",
                &format!("a recorded {mime} goes out as a voice message ({kind})"),
                async {
                    let (mine, content) = sent(Some(2000), Some(levels.clone())).await?;
                    ensure!(
                        content["msgtype"] == "m.audio"
                            && content["org.matrix.msc3245.voice"].is_object(),
                        "{content}"
                    );
                    ensure!(
                        content["info"]["duration"] == 2000 && content["info"]["mimetype"] == mime,
                        "{content}"
                    );
                    ensure!(content["info"]["size"] == bytes.len(), "{content}");
                    let audio = &content["org.matrix.msc1767.audio"];
                    let waveform = audio["waveform"].as_array().context("no waveform")?;
                    ensure!(
                        !waveform.is_empty() && waveform.len() <= 100,
                        "{} levels",
                        waveform.len()
                    );
                    let levels: Option<Vec<_>> = waveform.iter().map(Value::as_u64).collect();
                    let levels = levels.context("a level that is no whole number")?;
                    ensure!(
                        levels.iter().all(|l| *l <= 1024) && levels.iter().max() > levels.first(),
                        "{levels:?}"
                    );
                    ensure!(audio["duration"] == 2000, "{audio}");
                    ensure!(content["file"].is_null() != encrypted, "{content}");
                    ensure!(ben.download(&content).await? == *bytes, "changed");
                    let media = mine.media.context("no media")?;
                    ensure!(
                        media.mimetype.as_deref() == Some(mime)
                            && media.duration_ms == Some(2000)
                            && media.waveform.is_some(),
                        "{media:?}"
                    );
                    Ok(())
                },
            )
            .await;
            w.check(
                "235",
                &format!("a picked {mime} goes out as a plain audio file ({kind})"),
                async {
                    let (mine, content) = sent(None, None).await?;
                    ensure!(
                        content["msgtype"] == "m.audio"
                            && content["org.matrix.msc3245.voice"].is_null(),
                        "{content}"
                    );
                    ensure!(
                        mine.media.context("no media")?.waveform.is_none(),
                        "a waveform"
                    );
                    Ok(())
                },
            )
            .await;
        }
        w.check(
            "235",
            &format!("a voice message from the other client has its length and waveform ({kind})"),
            async {
                let place = ben.upload(&room, &wav, "audio/wav").await?;
                let content = with(
                    json!({"msgtype": "m.audio", "body": "Voice message",
                "info": {"mimetype": "audio/wav", "duration": 2000, "size": wav.len()},
                "org.matrix.msc3245.voice": {},
                "org.matrix.msc1767.audio": {"duration": 2000, "waveform": [0, 256, 512, 1024]}}),
                    place,
                );
                let id = ben.send(&room, "m.room.message", content).await?;
                let e = entry(&chat, "it arrives", |e| e.event_id.as_ref() == Some(&id)).await?;
                let media = e.media.context("no media")?;
                ensure!(
                    e.kind == "audio"
                        && media.duration_ms == Some(2000)
                        && media.waveform.is_some(),
                    "{media:?}"
                );
                ensure!(
                    loom.media_bytes(&media.source, None).await? == wav,
                    "changed"
                );
                Ok(())
            },
        )
        .await;
    }
    Ok(())
}
