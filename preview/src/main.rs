//! loom-preview: link previews for Loom, fetched on the server so a client
//! never contacts the linked site.
//!
//! GET /preview?url=…[&shown=<domain>]
//!                     → JSON { url, final_url, removed, lookalike, title,
//!                              site_name, description, image, image_width,
//!                              image_height, icon }
//!   `shown` is the domain the message's link text displays, if any; with
//!   og:url, og:site_name and a list of often-imitated sites it is what a
//!   lookalike final site is checked against (see lookalike.rs). A lookalike
//!   gets no title, description or image.
//!   `icon` is the site's icon: its first <link rel="icon"> that loads,
//!   else /favicon.ico; absent when neither does.
//! GET /image/<key>    → the preview image or icon, re-hosted from the cache.
//!
//! Every hop of a redirect chain is checked before it is fetched: http(s)
//! only, no credentials, a default port, and every address the host resolves
//! to must be public. The connection then goes to the checked address, so a
//! second DNS answer cannot swap in a private one. Bodies and time are capped,
//! and results are cached on disk with a TTL.
//!
//! Config (environment):
//!   LOOM_PREVIEW_LISTEN   address to listen on (default 0.0.0.0:8080)
//!   LOOM_PREVIEW_CACHE    cache directory (default /cache)
//!   LOOM_PREVIEW_TTL      cache lifetime in seconds (default 86400)
//!   LOOM_PREVIEW_PREFIX   path the client reaches this under, for image URLs
//!                         (default "", for example "/_preview")

mod fetch;
mod lookalike;
mod page;
mod trackers;

use std::io::Read;
use std::net::{IpAddr, ToSocketAddrs};
use std::path::PathBuf;
use std::sync::Arc;
use std::time::{Duration, SystemTime};

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use tiny_http::{Header, Method, Response, Server};

pub const MAX_PAGE: u64 = 1 << 20; // HTML read up to 1 MiB
pub const MAX_IMAGE: u64 = 8 << 20;
pub const MAX_ICON: u64 = 256 << 10;
pub const MAX_HOPS: usize = 5;
pub const TIMEOUT: Duration = Duration::from_secs(8);

#[derive(Serialize, Deserialize, Clone, Debug, Default)]
pub struct Preview {
    /// The link as asked for.
    pub url: String,
    /// Where it ends after redirects, with trackers removed.
    pub final_url: String,
    /// Tracker parameter names removed from the final URL.
    pub removed: Vec<String>,
    /// The site the final link imitates (a domain or site name), when it is a
    /// lookalike; such a preview has no title, description or image.
    #[serde(default)]
    pub lookalike: Option<String>,
    pub title: Option<String>,
    pub site_name: Option<String>,
    pub description: Option<String>,
    /// This service's URL for the re-hosted image.
    pub image: Option<String>,
    pub image_width: Option<u32>,
    pub image_height: Option<u32>,
    /// This service's URL for the re-hosted site icon.
    #[serde(default)]
    pub icon: Option<String>,
}

#[derive(Serialize, Deserialize)]
struct Cached {
    at: u64,
    /// None: the page had nothing to preview, or could not be fetched.
    preview: Option<Preview>,
}

struct Config {
    cache: PathBuf,
    ttl: u64,
    prefix: String,
}

fn now() -> u64 {
    SystemTime::now()
        .duration_since(SystemTime::UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

fn key(s: &str) -> String {
    let d = Sha256::digest(s.as_bytes());
    d.iter().map(|b| format!("{b:02x}")).collect()
}

fn main() {
    let listen = std::env::var("LOOM_PREVIEW_LISTEN").unwrap_or_else(|_| "0.0.0.0:8080".into());
    let cfg = Arc::new(Config {
        cache: std::env::var("LOOM_PREVIEW_CACHE")
            .unwrap_or_else(|_| "/cache".into())
            .into(),
        ttl: std::env::var("LOOM_PREVIEW_TTL")
            .ok()
            .and_then(|v| v.parse().ok())
            .unwrap_or(86_400),
        prefix: std::env::var("LOOM_PREVIEW_PREFIX").unwrap_or_default(),
    });
    for d in ["pages", "images"] {
        std::fs::create_dir_all(cfg.cache.join(d)).expect("cache directory");
    }
    let server = Arc::new(Server::http(&listen).expect("listen"));
    eprintln!("loom-preview listening on {listen}");
    let workers: Vec<_> = (0..8)
        .map(|_| {
            let (server, cfg) = (server.clone(), cfg.clone());
            std::thread::spawn(move || {
                for req in server.incoming_requests() {
                    handle(req, &cfg);
                }
            })
        })
        .collect();
    for w in workers {
        let _ = w.join();
    }
}

fn json(code: u16, body: String) -> Response<std::io::Cursor<Vec<u8>>> {
    Response::from_string(body)
        .with_status_code(code)
        .with_header(Header::from_bytes("Content-Type", "application/json").unwrap())
        .with_header(Header::from_bytes("Cache-Control", "private, max-age=3600").unwrap())
}

fn handle(req: tiny_http::Request, cfg: &Config) {
    if *req.method() != Method::Get {
        let _ = req.respond(json(405, r#"{"error":"GET only"}"#.into()));
        return;
    }
    let full = format!("http://x{}", req.url());
    let Ok(u) = url::Url::parse(&full) else {
        let _ = req.respond(json(400, r#"{"error":"bad request"}"#.into()));
        return;
    };
    let path = u.path().to_owned();
    if path == "/health" {
        let _ = req.respond(json(200, r#"{"ok":true}"#.into()));
    } else if path == "/preview" {
        let Some(target) = u
            .query_pairs()
            .find(|(k, _)| k == "url")
            .map(|(_, v)| v.into_owned())
        else {
            let _ = req.respond(json(400, r#"{"error":"url missing"}"#.into()));
            return;
        };
        let shown = u
            .query_pairs()
            .find(|(k, _)| k == "shown")
            .and_then(|(_, v)| url::Url::parse(&format!("http://{v}/")).ok())
            .and_then(|s| s.host_str().map(str::to_owned));
        match preview(&target, shown.as_deref(), cfg) {
            Ok(Some(p)) => {
                let _ = req.respond(json(200, serde_json::to_string(&p).unwrap()));
            }
            Ok(None) => {
                let _ = req.respond(json(404, r#"{"error":"no preview"}"#.into()));
            }
            Err(e) => {
                let _ = req.respond(json(422, serde_json::json!({"error": e}).to_string()));
            }
        }
    } else if let Some(k) = path.strip_prefix("/image/") {
        let ok = k.len() == 64 && k.bytes().all(|b| b.is_ascii_hexdigit());
        let file = cfg.cache.join("images").join(k);
        match (
            ok,
            std::fs::read(&file),
            std::fs::read_to_string(file.with_extension("type")),
        ) {
            (true, Ok(bytes), Ok(mime)) => {
                let _ = req.respond(
                    Response::from_data(bytes)
                        .with_header(Header::from_bytes("Content-Type", mime.trim()).unwrap())
                        .with_header(
                            Header::from_bytes("X-Content-Type-Options", "nosniff").unwrap(),
                        )
                        .with_header(
                            Header::from_bytes("Cache-Control", "private, max-age=86400").unwrap(),
                        ),
                );
            }
            _ => {
                let _ = req.respond(json(404, r#"{"error":"not found"}"#.into()));
            }
        }
    } else {
        let _ = req.respond(json(404, r#"{"error":"not found"}"#.into()));
    }
}

/// A cached or fresh preview. Err only for a URL this service refuses.
fn preview(target: &str, shown: Option<&str>, cfg: &Config) -> Result<Option<Preview>, String> {
    let start = fetch::checked_url(target)?;
    let file = cfg
        .cache
        .join("pages")
        // v2: previews carry the site icon apart from the image.
        .join(key(&format!("{start}\n{}\nv2", shown.unwrap_or(""))));
    if let Ok(raw) = std::fs::read(&file) {
        if let Ok(c) = serde_json::from_slice::<Cached>(&raw) {
            if now().saturating_sub(c.at) < cfg.ttl {
                return Ok(c.preview);
            }
        }
    }
    let result = build(start.clone(), shown, cfg);
    // Refusals mid-chain (a redirect into the LAN) and fetch failures are
    // cached as "no preview" too, so they are not retried on every view.
    let preview = result.unwrap_or_else(|e| {
        eprintln!(
            "{}://{}: {e}",
            start.scheme(),
            start.host_str().unwrap_or("")
        );
        None
    });
    let tmp = file.with_extension("tmp");
    if std::fs::write(
        &tmp,
        serde_json::to_vec(&Cached {
            at: now(),
            preview: preview.clone(),
        })
        .unwrap(),
    )
    .is_ok()
    {
        let _ = std::fs::rename(tmp, &file);
    }
    Ok(preview)
}

fn build(start: url::Url, shown: Option<&str>, cfg: &Config) -> Result<Option<Preview>, String> {
    let mut last = start.clone();
    let page = match fetch::follow_tracking(start.clone(), MAX_PAGE, true, &mut last) {
        Ok(page) => page,
        // Lookalike sites often refuse previews (a bad certificate, a 403);
        // where the link leads is still worth a warning.
        Err(e) => {
            let (cleaned, removed) = trackers::clean(&last);
            let refs: Vec<_> = shown.map(lookalike::Reference::Host).into_iter().collect();
            let Some(imitates) = cleaned.host_str().and_then(|h| lookalike::check(h, &refs)) else {
                return Err(e);
            };
            return Ok(Some(Preview {
                url: start.to_string(),
                final_url: cleaned.to_string(),
                removed,
                lookalike: Some(imitates),
                ..Preview::default()
            }));
        }
    };
    let (final_url, removed) = trackers::clean(&page.url);
    if !page.mime.contains("html") {
        return Ok(None);
    }
    let meta = page::parse(&String::from_utf8_lossy(&page.body), &page.url);
    let page_host = meta.page_url.as_ref().and_then(|u| u.host_str());
    let mut refs: Vec<lookalike::Reference> = Vec::new();
    refs.extend(shown.map(lookalike::Reference::Host));
    refs.extend(page_host.map(lookalike::Reference::Host));
    refs.extend(meta.site_name.as_deref().map(lookalike::Reference::Name));
    if let Some(imitates) = final_url
        .host_str()
        .and_then(|h| lookalike::check(h, &refs))
    {
        // Nothing from the page is shown, not even its image.
        return Ok(Some(Preview {
            url: start.to_string(),
            final_url: final_url.to_string(),
            removed,
            lookalike: Some(imitates),
            ..Preview::default()
        }));
    }
    let (mut w, mut h) = (meta.image_width, meta.image_height);
    let image = meta.image.as_ref().and_then(|src| {
        let (url, body) = rehost(src, MAX_IMAGE, cfg)?;
        if w.is_none() || h.is_none() {
            (w, h) = page::image_size(&body).unzip();
        }
        Some(url)
    });
    // Three tries at most: the page's first two icons, then /favicon.ico.
    let tries = meta.icons.len().saturating_sub(1).min(2);
    let icon = meta.icons[..tries]
        .iter()
        .chain(meta.icons.last())
        .find_map(|src| rehost(src, MAX_ICON, cfg))
        .map(|(url, _)| url);
    if meta.title.is_none() && image.is_none() {
        return Ok(None);
    }
    Ok(Some(Preview {
        url: start.to_string(),
        final_url: final_url.to_string(),
        removed,
        lookalike: None,
        title: meta.title,
        site_name: meta.site_name,
        description: meta.description,
        image,
        image_width: w,
        image_height: h,
        icon,
    }))
}

/// [src] fetched, checked to be a raster image and kept in the cache: this
/// service's URL for it, and its bytes.
fn rehost(src: &url::Url, cap: u64, cfg: &Config) -> Option<(String, Vec<u8>)> {
    let img = fetch::checked_url(src.as_str())
        .and_then(|u| fetch::follow(u, cap, false))
        .ok()?;
    if !img.mime.starts_with("image/") || img.mime.contains("svg") || img.body.is_empty() {
        return None;
    }
    let k = key(img.url.as_str());
    let dir = cfg.cache.join("images");
    let _ = std::fs::write(dir.join(format!("{k}.type")), &img.mime);
    std::fs::write(dir.join(&k), &img.body).ok()?;
    Some((format!("{}/image/{k}", cfg.prefix), img.body))
}

/// Whether [ip] is a public unicast address.
pub fn public(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v) => {
            let o = v.octets();
            !(v.is_private()
                || v.is_loopback()
                || v.is_link_local()
                || v.is_broadcast()
                || v.is_multicast()
                || v.is_unspecified()
                || v.is_documentation()
                || o[0] == 0
                || (o[0] == 100 && (o[1] & 0xc0) == 64) // 100.64.0.0/10 CGNAT
                || (o[0] == 192 && o[1] == 0 && o[2] == 0) // 192.0.0.0/24
                || (o[0] == 198 && (o[1] & 0xfe) == 18) // 198.18.0.0/15
                || o[0] >= 240)
        }
        IpAddr::V6(v) => {
            if let Some(v4) = v.to_ipv4_mapped() {
                return public(IpAddr::V4(v4));
            }
            let s = v.segments();
            !(v.is_loopback()
                || v.is_unspecified()
                || v.is_multicast()
                || (s[0] & 0xfe00) == 0xfc00 // fc00::/7 ULA
                || (s[0] & 0xffc0) == 0xfe80 // fe80::/10 link-local
                || (s[0] == 0x64 && s[1] == 0xff9b) // NAT64
                || (s[0] == 0x2001 && s[1] == 0xdb8)) // documentation
        }
    }
}

/// The host's addresses, all public, or a refusal.
pub fn resolve(host: &str, port: u16) -> Result<Vec<std::net::SocketAddr>, String> {
    let addrs: Vec<_> = (host, port)
        .to_socket_addrs()
        .map_err(|_| "host does not resolve".to_owned())?
        .collect();
    if addrs.is_empty() {
        return Err("host does not resolve".into());
    }
    if let Some(a) = addrs.iter().find(|a| !public(a.ip())) {
        return Err(format!("refused: {} is not a public address", a.ip()));
    }
    Ok(addrs)
}

pub fn read_capped(r: impl Read, cap: u64) -> std::io::Result<Vec<u8>> {
    let mut out = Vec::new();
    r.take(cap).read_to_end(&mut out)?;
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn private_ranges_are_refused() {
        for ip in [
            "127.0.0.1",
            "10.10.10.14",
            "172.16.0.1",
            "192.168.1.1",
            "100.64.0.1",
            "169.254.169.254",
            "0.0.0.0",
            "198.18.0.1",
            "::1",
            "fe80::1",
            "fd00::1",
            "::ffff:10.0.0.1",
            "64:ff9b::a00:1",
        ] {
            assert!(!public(ip.parse().unwrap()), "{ip}");
        }
        for ip in ["93.184.215.14", "1.1.1.1", "2606:4700::1111", "100.128.0.1"] {
            assert!(public(ip.parse().unwrap()), "{ip}");
        }
    }
}
