//! Headless driver for the core, used to verify the stack before Flutter.
//!
//!   cli login-start <email>                         → prints request id
//!   cli login-finish <data_dir> <request> <code>    → logs in as a new device
//!   cli run <data_dir> [secs] [--recover] [--open ROOM_ID] [--send TEXT] [--create-room NAME]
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
    let flag = |name: &str| args.iter().position(|a| a == name).and_then(|i| args.get(i + 1)).cloned();
    match args.first().map(String::as_str) {
        Some("login-start") => println!("{}", beeper::request_email_code(&args[1]).await?),
        Some("login-finish") => {
            let jwt = beeper::submit_code(&args[2], &args[3]).await?;
            let c = LoomClient::login_jwt(&args[1], beeper::HOMESERVER, &jwt, "Loom spike CLI").await?;
            println!("logged in {} as {:?}", c.user_id(), c.client().device_id());
        }
        Some("run") => {
            let c = LoomClient::restore(&args[1]).await?.ok_or_else(|| anyhow::anyhow!("no session"))?;
            let secs: u64 = args.get(2).and_then(|s| s.parse().ok()).unwrap_or(20);
            c.start_sync(|s| println!("[sync] {s}")).await?;
            c.subscribe_rooms(|rooms| {
                println!("[rooms] {}", rooms.len());
                for r in rooms {
                    println!(
                        "  {} | {} | enc={} | {}: {}",
                        r.id,
                        r.name,
                        r.encrypted,
                        r.last_sender.unwrap_or_default(),
                        r.last_message.unwrap_or_default()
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
                    for i in items.iter().rev().take(8).rev() {
                        println!("  {} ({}) [{}] {:?}: {}", i.sender_name.clone().unwrap_or(i.sender.clone()), i.kind, i.ts, i.send_state, i.body);
                    }
                })
                .await?;
                let _ = c.paginate_back(&room, 30).await;
                if let Some(text) = flag("--send") {
                    c.send_text(&room, &text).await?;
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
