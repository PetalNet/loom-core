//! Tracking parameters removed from links (#172's starting list).

use url::Url;

/// Whether a query parameter only tracks who shared or clicked the link.
pub fn is_tracker(name: &str) -> bool {
    let n = name.to_ascii_lowercase();
    n.starts_with("utm_")
        || matches!(
            n.as_str(),
            "fbclid" | "gclid" | "igsh" | "si" | "ref_src" | "mc_eid"
        )
}

/// [u] without tracking parameters, and the names removed, in order.
pub fn clean(u: &Url) -> (Url, Vec<String>) {
    let mut removed = Vec::new();
    let kept: Vec<(String, String)> = u
        .query_pairs()
        .filter(|(k, _)| {
            let t = is_tracker(k);
            if t {
                removed.push(k.to_string());
            }
            !t
        })
        .map(|(k, v)| (k.into_owned(), v.into_owned()))
        .collect();
    if removed.is_empty() {
        return (u.clone(), removed);
    }
    let mut out = u.clone();
    if kept.is_empty() {
        out.set_query(None);
    } else {
        out.query_pairs_mut().clear().extend_pairs(kept);
    }
    (out, removed)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn trackers_go_and_everything_else_stays() {
        let u = Url::parse("https://x.org/a?id=7&utm_source=tw&utm_Medium=s&fbclid=Iw&q=a+b#top")
            .unwrap();
        let (c, removed) = clean(&u);
        assert_eq!(c.as_str(), "https://x.org/a?id=7&q=a+b#top");
        assert_eq!(removed, ["utm_source", "utm_Medium", "fbclid"]);
        let only = Url::parse("https://youtu.be/abc?si=xyz").unwrap();
        assert_eq!(clean(&only).0.as_str(), "https://youtu.be/abc");
        let clean_url = Url::parse("https://x.org/?site=1").unwrap();
        assert_eq!(clean(&clean_url), (clean_url.clone(), vec![]));
    }
}
