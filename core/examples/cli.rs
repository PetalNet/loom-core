//! Headless driver for the core, used to verify the stack before Flutter.
//!
//!   cli login-start <email>                         → prints request id
//!   cli login-finish <data_dir> <request> <code>    → logs in as a new device
//!   cli login-password <data_dir> <homeserver> <user>  → password from $LOOM_PASSWORD
//!   cli run <data_dir> [secs] [--recover] [--open ROOM_ID] [--send TEXT] [--create-room NAME]
//!           [--any: --target may be someone else's message] [--read] [--media OUT_DIR] [--push EVENT_ID] [--send-file PATH]
//!   cli logout <data_dir>
//!
//! `--recover` reads the recovery key from $LOOM_RECOVERY_KEY.

use std::time::Duration;

use anyhow::{Result, bail};
use loom_core::{LoomClient, beeper, runtime};

fn main() -> Result<()> {
    tracing_subscriber::fmt()
        .with_env_filter(std::env::var("RUST_LOG").unwrap_or_else(|_| "loom_core=info,warn".into()))
        .init();
    runtime().block_on(run())
}

async fn run() -> Result<()> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let flag = |name: &str| {
        args.iter()
            .position(|a| a == name)
            .and_then(|i| args.get(i + 1))
            .cloned()
    };
    match args.first().map(String::as_str) {
        Some("login-start") => println!("{}", beeper::request_email_code(&args[1]).await?),
        Some("login-finish") => {
            let jwt = beeper::submit_code(&args[2], &args[3]).await?;
            let c =
                LoomClient::login_jwt(&args[1], beeper::HOMESERVER, &jwt, "Loom spike CLI").await?;
            println!("logged in {} as {:?}", c.user_id(), c.client().device_id());
        }
        Some("login-password") => {
            let pw = std::env::var("LOOM_PASSWORD")?;
            let c = LoomClient::login_password(
                &args[1],
                &args[2],
                &args[3],
                &pw,
                "Loom plumbing CLI (temp)",
            )
            .await?;
            println!("logged in {} as {:?}", c.user_id(), c.client().device_id());
        }
        Some("logout") => {
            let c = LoomClient::restore(&args[1])
                .await?
                .ok_or_else(|| anyhow::anyhow!("no session"))?;
            c.client().matrix_auth().logout().await?;
            println!("logged out");
        }
        Some("run") => {
            let c = LoomClient::restore(&args[1])
                .await?
                .ok_or_else(|| anyhow::anyhow!("no session"))?;
            let secs: u64 = args.get(2).and_then(|s| s.parse().ok()).unwrap_or(20);
            c.start_sync(|s| println!("[sync] {s}")).await?;
            c.subscribe_rooms(|rooms| {
                println!("[rooms] {}", rooms.len());
                for r in rooms {
                    println!(
                        "  {} | {} | net={} dm={} ids={:?} unread={} enc={} | {}: {}",
                        r.id,
                        r.name,
                        r.network,
                        r.is_direct,
                        r.dm_identifiers,
                        r.unread,
                        r.encrypted,
                        r.last_sender.unwrap_or_default(),
                        r.last_message
                            .unwrap_or_default()
                            .chars()
                            .take(40)
                            .collect::<String>()
                    );
                }
            })
            .await?;
            if args.iter().any(|a| a == "--recover") {
                let key = std::env::var("LOOM_RECOVERY_KEY")?;
                c.recover(&key).await?;
                println!("[e2ee] recovered");
            }
            if let Some(name) = flag("--create-room") {
                println!("[room] created {}", c.create_test_room(&name).await?);
            }
            tokio::time::sleep(Duration::from_secs(3)).await;
            if let Some(room) = flag("--open") {
                c.subscribe_timeline(&room, |items| {
                    println!("[timeline] {} items", items.len());
                    for i in items.iter().rev().take(12).rev() {
                        println!(
                            "  {} ({}) [{}] {:?}: {} reacts={:?} mine={:?} edited={} reply={:?} media={:?}",
                            i.sender_name.clone().unwrap_or(i.sender.clone()),
                            i.kind,
                            i.ts,
                            i.send_state,
                            i.body.chars().take(60).collect::<String>(),
                            i.reactions,
                            i.my_reactions,
                            i.edited,
                            i.reply.as_ref().map(|r| (&r.sender_name, &r.body)),
                            i.media.as_ref().map(|m| (&m.filename, &m.mimetype, m.width, m.height)),
                        );
                        if !i.tapbacks.is_empty() {
                            println!("      tapbacks={:?}", i.tapbacks.iter().map(|(k, t)| (k, &t.step, t.retry, &t.reason)).collect::<Vec<_>>());
                        }
                        if i.delivery.is_some() || i.bridge_status.is_some() || i.redaction_status.is_some() {
                            println!(
                                "      delivery={:?} bridge={:?} reactions={:?} reaction_bridge={:?} edit={:?} redaction={:?}",
                                i.delivery, i.bridge_status, i.reaction_states, i.reaction_bridge, i.edit_status, i.redaction_status
                            );
                        }
                    }
                })
                .await?;
                let _ = c.paginate_back(&room, 30).await;
                if let Some(text) = flag("--send") {
                    c.send_text(&room, &text).await?;
                }
                if let Some(path) = flag("--send-file") {
                    let bytes = std::fs::read(&path)?;
                    c.send_media(
                        &room,
                        bytes,
                        "loom-test.png",
                        "image/png",
                        None,
                        Some(64),
                        Some(64),
                        None,
                    )
                    .await?;
                    println!("[media] queued {path}");
                }
                if let Some(ev) = flag("--push") {
                    println!(
                        "[push] {:?}",
                        c.notification(&room, &ev).await.map(|p| match p {
                            loom_core::actions::PushResult::Message {
                                room,
                                sender,
                                body,
                                image,
                                is_direct,
                                ..
                            } => format!(
                                "{room} / {sender}: {body:?} image={} dm={is_direct}",
                                image.is_some()
                            ),
                            loom_core::actions::PushResult::Filtered => "filtered".into(),
                            loom_core::actions::PushResult::Redacted => "redacted".into(),
                            loom_core::actions::PushResult::NotFound => "not found".into(),
                        })
                    );
                }
                // Acts on this account's newest message containing --target.
                if let Some(target) = flag("--target") {
                    use loom_core::actions::ItemAction as A;
                    tokio::time::sleep(Duration::from_secs(3)).await;
                    let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
                    c.subscribe_timeline(&room, move |items| {
                        let _ = tx.send(items);
                    })
                    .await?;
                    let items = rx.recv().await.unwrap_or_default();
                    let item = items
                        .iter()
                        .rev()
                        .find(|i| {
                            (i.is_own || args.iter().any(|a| a == "--any"))
                                && (i.body.contains(&target)
                                    || i.event_id.as_deref() == Some(target.as_str()))
                        })
                        .ok_or_else(|| anyhow::anyhow!("no own message with {target}"))?;
                    println!("[target] {} {:?}", item.id, item.event_id);
                    let id = item.id.clone();
                    for (name, action) in [
                        ("react", flag("--react").map(A::React)),
                        ("edit", flag("--edit").map(A::Edit)),
                    ] {
                        if let Some(a) = action {
                            println!("[{name}] {:?}", c.item_action(&room, &id, a).await);
                            tokio::time::sleep(Duration::from_secs(4)).await;
                        }
                    }
                    if let Some(key) = flag("--retry-reaction") {
                        println!(
                            "[retry-reaction] {:?}",
                            c.item_action(&room, &id, A::RetryReaction(key.clone()))
                                .await
                        );
                        tokio::time::sleep(Duration::from_secs(6)).await;
                    }
                    if args.iter().any(|a| a == "--retry-redaction") {
                        println!(
                            "[retry-redaction] {:?}",
                            c.item_action(&room, &id, A::RetryRedaction)
                                .await
                                .map_err(|e| e.to_string())
                        );
                        tokio::time::sleep(Duration::from_secs(6)).await;
                    }
                    if let Some(key) = flag("--unreact") {
                        println!(
                            "[unreact] {:?}",
                            c.item_action(&room, &id, A::React(key)).await
                        );
                        tokio::time::sleep(Duration::from_secs(4)).await;
                    }
                    if args.iter().any(|a| a == "--redact") {
                        println!(
                            "[redact] {:?}",
                            c.item_action(&room, &id, A::Redact { reason: None }).await
                        );
                    }
                }
                if args.iter().any(|a| a == "--actions") {
                    use loom_core::actions::ItemAction as A;
                    tokio::time::sleep(Duration::from_secs(4)).await;
                    let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
                    c.subscribe_timeline(&room, move |items| {
                        let _ = tx.send(items);
                    })
                    .await?;
                    let items = rx.recv().await.unwrap_or_default();
                    let mine: Vec<_> = items
                        .iter()
                        .filter(|i| i.is_own && i.kind == "text" && i.event_id.is_some())
                        .collect();
                    let (a, b) = (
                        mine[mine.len() - 2].id.clone(),
                        mine[mine.len() - 1].id.clone(),
                    );
                    println!(
                        "[act] react {:?}",
                        c.item_action(&room, &a, A::React("👍".into())).await
                    );
                    println!(
                        "[act] reply {:?}",
                        c.item_action(&room, &a, A::Reply("reply via loom core".into()))
                            .await
                    );
                    println!(
                        "[act] edit {:?}",
                        c.item_action(&room, &b, A::Edit("edited via loom core".into()))
                            .await
                    );
                    tokio::time::sleep(Duration::from_secs(3)).await;
                    c.send_text(&room, "this one gets deleted").await?;
                    tokio::time::sleep(Duration::from_secs(4)).await;
                    let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
                    c.subscribe_timeline(&room, move |items| {
                        let _ = tx.send(items);
                    })
                    .await?;
                    let items = rx.recv().await.unwrap_or_default();
                    let del = items
                        .iter()
                        .rev()
                        .find(|i| i.body == "this one gets deleted")
                        .map(|i| i.id.clone());
                    if let Some(del) = del {
                        println!(
                            "[act] redact {:?}",
                            c.item_action(&room, &del, A::Redact { reason: None }).await
                        );
                    }
                }
                if let Some(body) = flag("--hide") {
                    tokio::time::sleep(Duration::from_secs(3)).await;
                    let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
                    c.subscribe_timeline(&room, move |items| {
                        let _ = tx.send(items);
                    })
                    .await?;
                    let items = rx.recv().await.unwrap_or_default();
                    if let Some(i) = items.iter().rev().find(|i| i.body == body) {
                        println!("[hide] {:?}", c.hide_for_me(&room, &i.id).await);
                    }
                }
                if args.iter().any(|a| a == "--read") {
                    tokio::time::sleep(Duration::from_secs(3)).await;
                    println!("[read] {:?}", c.mark_read(&room, false).await);
                }
                if let Some(dir) = flag("--media") {
                    tokio::time::sleep(Duration::from_secs(5)).await;
                    let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
                    c.subscribe_timeline(&room, move |items| {
                        let _ = tx.send(items);
                    })
                    .await?;
                    let items = rx.recv().await.unwrap_or_default();
                    for (n, m) in items.iter().filter_map(|i| i.media.clone()).enumerate() {
                        let full = c.media_bytes(&m.source, None).await;
                        let thumb = c.media_bytes(&m.source, Some((320, 320))).await;
                        let full_len = full.as_ref().map(|b| b.len());
                        if let Ok(b) = &full {
                            std::fs::write(format!("{dir}/{n}-{}", m.filename), b)?;
                        }
                        println!(
                            "[media] {} full={:?} thumb={:?}",
                            m.filename,
                            full_len,
                            thumb.map(|b| b.len())
                        );
                    }
                }
            } else if flag("--send").is_some() {
                bail!("--send needs --open");
            }
            tokio::time::sleep(Duration::from_secs(secs)).await;
            println!("[e2ee] {:?}", c.e2ee_status().await?);
            c.stop().await;
        }
        _ => bail!("usage: see examples/cli.rs"),
    }
    Ok(())
}
