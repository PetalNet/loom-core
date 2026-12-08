//! Fetching with every hop checked. Redirects are followed here, not by the
//! HTTP client, so each target is checked before it is contacted; and the
//! client resolves hosts through [crate::resolve], so the address it connects
//! to is one that was checked.

use std::sync::OnceLock;

use url::Url;

use crate::{MAX_HOPS, TIMEOUT, read_capped, resolve};

pub struct Fetched {
    /// Where the last hop was.
    pub url: Url,
    pub mime: String,
    pub body: Vec<u8>,
}

/// [raw] parsed and checked: http(s), no credentials, port 80 or 443.
pub fn checked_url(raw: &str) -> Result<Url, String> {
    let u = Url::parse(raw.trim()).map_err(|_| "not a URL".to_owned())?;
    if !matches!(u.scheme(), "http" | "https") {
        return Err("only http and https".into());
    }
    if !u.username().is_empty() || u.password().is_some() {
        return Err("refused: URL has credentials".into());
    }
    if u.host_str().is_none_or(str::is_empty) {
        return Err("no host".into());
    }
    if !matches!(u.port_or_known_default(), Some(80 | 443)) {
        return Err("refused: only ports 80 and 443".into());
    }
    Ok(u)
}

fn agent() -> &'static ureq::Agent {
    static AGENT: OnceLock<ureq::Agent> = OnceLock::new();
    AGENT.get_or_init(|| {
        ureq::AgentBuilder::new()
            .redirects(0)
            .timeout(TIMEOUT)
            .user_agent("Mozilla/5.0 (compatible; LoomPreview/0.1; +link preview)")
            .resolver(|addr: &str| {
                let (host, port) = addr
                    .rsplit_once(':')
                    .ok_or_else(|| std::io::Error::other("address"))?;
                let port = port.parse().map_err(|_| std::io::Error::other("port"))?;
                let host = host.trim_start_matches('[').trim_end_matches(']');
                resolve(host, port).map_err(std::io::Error::other)
            })
            .build()
    })
}

/// Fetches [start], following up to MAX_HOPS redirects, each checked.
pub fn follow(start: Url, cap: u64, html: bool) -> Result<Fetched, String> {
    let mut last = start.clone();
    follow_tracking(start, cap, html, &mut last)
}

/// [follow], leaving in [last] the last checked hop it reached, so a caller
/// can still judge where a link leads when the site there will not answer.
pub fn follow_tracking(
    start: Url,
    cap: u64,
    html: bool,
    last: &mut Url,
) -> Result<Fetched, String> {
    let mut url = start;
    for _ in 0..=MAX_HOPS {
        *last = url.clone();
        let accept = if html {
            "text/html,application/xhtml+xml;q=0.9,*/*;q=0.5"
        } else {
            "image/*"
        };
        let resp = match agent()
            .request_url("GET", &url)
            .set("Accept", accept)
            .call()
        {
            Ok(r) => r,
            Err(ureq::Error::Status(code, r)) if (300..400).contains(&code) => r,
            Err(ureq::Error::Status(code, _)) => return Err(format!("site answered {code}")),
            // ureq's own message carries the whole URL; keep logs to the host.
            Err(ureq::Error::Transport(t)) => {
                let cause = std::error::Error::source(&t)
                    .map(|c| format!(": {c}"))
                    .unwrap_or_default();
                return Err(format!(
                    "fetch failed: {}: {}{cause}",
                    t.kind(),
                    t.message().unwrap_or("")
                ));
            }
        };
        if (300..400).contains(&resp.status()) {
            let loc = resp.header("Location").ok_or("redirect without Location")?;
            let next = url.join(loc).map_err(|_| "bad redirect".to_owned())?;
            url = checked_url(next.as_str())?;
            continue;
        }
        let mime = resp.content_type().to_ascii_lowercase();
        let body = read_capped(resp.into_reader(), cap).map_err(|e| format!("read failed: {e}"))?;
        return Ok(Fetched { url, mime, body });
    }
    Err("too many redirects".into())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn urls_are_checked_before_any_fetch() {
        assert!(checked_url("https://example.org/a?b=1").is_ok());
        for bad in [
            "ftp://example.org/",
            "https://user:pw@example.org/",
            "https://user@example.org/",
            "http://example.org:8080/",
            "file:///etc/passwd",
            "javascript:alert(1)",
        ] {
            assert!(checked_url(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn private_hosts_are_refused_at_connect() {
        for host in [
            "http://127.0.0.1/",
            "http://localhost/",
            "http://10.10.10.14/",
            "http://[::1]/",
        ] {
            let err = follow(checked_url(host).unwrap(), 1024, true)
                .err()
                .unwrap();
            assert!(err.contains("not a public address"), "{host}: {err}");
        }
    }
}
