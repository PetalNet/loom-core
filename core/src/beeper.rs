//! Beeper's passwordless login: email → emailed code → JWT, which Matrix
//! accepts as `org.matrix.login.jwt`. Mirrors beeper/bridge-manager's
//! `api/beeperapi/login.go`.

use anyhow::{Context, Result, bail};
use serde::Deserialize;
use serde_json::json;

const API: &str = "https://api.beeper.com";
/// Beeper's public client header for the login endpoints (same as bbctl).
const LOGIN_AUTH: &str = "Bearer BEEPER-PRIVATE-API-PLEASE-DONT-USE";
pub const HOMESERVER: &str = "https://matrix.beeper.com";

#[derive(Deserialize)]
struct StartLogin {
    request: String,
}

#[derive(Deserialize)]
struct CodeResponse {
    token: String,
}

async fn post(path: &str, body: serde_json::Value) -> Result<reqwest::Response> {
    let builder = reqwest::Client::builder();
    #[cfg(not(target_family = "wasm"))]
    let builder = builder.tls_certs_only(crate::root_certs());
    let resp = builder
        .build()?
        .post(format!("{API}{path}"))
        .header("Authorization", LOGIN_AUTH)
        .json(&body)
        .send()
        .await
        .with_context(|| format!("POST {path}"))?;
    if !resp.status().is_success() {
        let status = resp.status();
        let text = resp.text().await.unwrap_or_default();
        bail!("POST {path}: HTTP {status}: {text}");
    }
    Ok(resp)
}

/// Starts a login and asks Beeper to email a code. Returns the request ID.
pub async fn request_email_code(email: &str) -> Result<String> {
    let start: StartLogin = post("/user/login", json!({})).await?.json().await?;
    post(
        "/user/login/email",
        json!({ "request": start.request, "email": email, "appType": "loom", "onlyExistingAccounts": true }),
    )
    .await?;
    Ok(start.request)
}

/// Exchanges the emailed code for a JWT usable with `org.matrix.login.jwt`.
pub async fn submit_code(request: &str, code: &str) -> Result<String> {
    let resp: CodeResponse = post(
        "/user/login/response",
        json!({ "request": request, "response": code.trim(), "appType": "loom", "onlyExistingAccounts": true }),
    )
    .await?
    .json()
    .await?;
    Ok(resp.token)
}
