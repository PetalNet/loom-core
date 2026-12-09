//! What a page says about itself: OpenGraph, then Twitter cards, then the
//! plain <title> and description. A small tag scanner, not a full HTML parser:
//! only <meta>, <link> and <title> in the first MiB matter.

use std::sync::LazyLock;

use regex::Regex;
use url::Url;

#[derive(Debug, Default, PartialEq)]
pub struct Meta {
    pub title: Option<String>,
    pub site_name: Option<String>,
    /// og:url, the page's own idea of where it lives.
    pub page_url: Option<Url>,
    pub description: Option<String>,
    pub image: Option<Url>,
    pub image_width: Option<u32>,
    pub image_height: Option<u32>,
    /// The site's icons, best first: each <link rel="icon">, then
    /// /favicon.ico, which browsers fall back to as well.
    pub icons: Vec<Url>,
}

static TAG: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?is)<(meta|link)\b([^>]*)>").unwrap());
static ATTR: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r#"(?is)([a-z:_-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))"#).unwrap()
});
static TITLE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?is)<title[^>]*>(.*?)</title>").unwrap());

fn unescape(s: &str) -> String {
    let s = s
        .replace("&amp;", "&")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", "\"")
        .replace("&#39;", "'")
        .replace("&#039;", "'")
        .replace("&apos;", "'")
        .replace("&nbsp;", " ");
    let numeric = Regex::new(r"&#(x?)([0-9a-fA-F]+);").unwrap();
    let s = numeric.replace_all(&s, |c: &regex::Captures| {
        let n = if &c[1] == "x" {
            u32::from_str_radix(&c[2], 16)
        } else {
            c[2].parse()
        };
        n.ok()
            .and_then(char::from_u32)
            .map(String::from)
            .unwrap_or_default()
    });
    s.split_whitespace().collect::<Vec<_>>().join(" ")
}

pub fn parse(html: &str, base: &Url) -> Meta {
    let mut props = std::collections::HashMap::<String, String>::new();
    let mut icons = Vec::new();
    for tag in TAG.captures_iter(html) {
        let mut attrs = std::collections::HashMap::new();
        for a in ATTR.captures_iter(&tag[2]) {
            let v = a
                .get(2)
                .or(a.get(3))
                .or(a.get(4))
                .map_or("", |m| m.as_str());
            attrs.insert(a[1].to_ascii_lowercase(), unescape(v));
        }
        if tag[1].eq_ignore_ascii_case("meta") {
            let name = attrs
                .get("property")
                .or(attrs.get("name"))
                .map(|n| n.to_ascii_lowercase());
            if let (Some(n), Some(c)) = (name, attrs.get("content")) {
                if !c.is_empty() {
                    props.entry(n).or_insert_with(|| c.clone());
                }
            }
        } else if attrs.get("rel").is_some_and(|r| {
            r.to_ascii_lowercase()
                .split_whitespace()
                .any(|r| r == "icon")
        }) {
            icons.extend(attrs.get("href").and_then(|h| base.join(h).ok()));
        }
    }
    let get = |keys: &[&str]| keys.iter().find_map(|k| props.get(*k)).cloned();
    let num = |keys: &[&str]| get(keys).and_then(|v| v.trim().parse().ok());
    let title = get(&["og:title", "twitter:title"]).or_else(|| {
        TITLE
            .captures(html)
            .map(|c| unescape(&c[1]))
            .filter(|t| !t.is_empty())
    });
    let image = get(&[
        "og:image:secure_url",
        "og:image",
        "og:image:url",
        "twitter:image",
        "twitter:image:src",
    ])
    .and_then(|i| base.join(&i).ok());
    icons.extend(base.join("/favicon.ico"));
    icons.dedup();
    Meta {
        title,
        site_name: get(&["og:site_name", "application-name"]),
        page_url: get(&["og:url"]).and_then(|u| base.join(&u).ok()),
        description: get(&["og:description", "twitter:description", "description"]),
        image,
        image_width: num(&["og:image:width"]),
        image_height: num(&["og:image:height"]),
        icons,
    }
}

/// Width and height from a PNG, GIF, WebP or JPEG header.
pub fn image_size(b: &[u8]) -> Option<(u32, u32)> {
    let be32 = |i: usize| {
        b.get(i..i + 4)
            .map(|s| u32::from_be_bytes(s.try_into().unwrap()))
    };
    let le16 = |i: usize| {
        b.get(i..i + 2)
            .map(|s| u16::from_le_bytes(s.try_into().unwrap()) as u32)
    };
    if b.starts_with(b"\x89PNG") {
        return Some((be32(16)?, be32(20)?));
    }
    if b.starts_with(b"GIF8") {
        return Some((le16(6)?, le16(8)?));
    }
    if b.starts_with(b"RIFF") && b.get(8..12) == Some(b"WEBP") {
        return match b.get(12..16)? {
            b"VP8 " => Some((le16(26)? & 0x3fff, le16(28)? & 0x3fff)),
            b"VP8L" => {
                let v = u32::from_le_bytes(b.get(21..25)?.try_into().ok()?);
                Some(((v & 0x3fff) + 1, ((v >> 14) & 0x3fff) + 1))
            }
            b"VP8X" => {
                let w = u32::from_le_bytes([b[24], b[25], b[26], 0]) + 1;
                let h = u32::from_le_bytes([b[27], b[28], b[29], 0]) + 1;
                Some((w, h))
            }
            _ => None,
        };
    }
    if b.starts_with(b"\xff\xd8") {
        let mut i = 2;
        while i + 9 < b.len() {
            if b[i] != 0xff {
                i += 1;
                continue;
            }
            let marker = b[i + 1];
            let len = u16::from_be_bytes([b[i + 2], b[i + 3]]) as usize;
            if (0xc0..=0xcf).contains(&marker) && !matches!(marker, 0xc4 | 0xc8 | 0xcc) {
                let h = u16::from_be_bytes([b[i + 5], b[i + 6]]) as u32;
                let w = u16::from_be_bytes([b[i + 7], b[i + 8]]) as u32;
                return Some((w, h));
            }
            i += 2 + len;
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn open_graph_wins_then_twitter_then_title() {
        let base = Url::parse("https://example.org/a/b").unwrap();
        let m = parse(
            r#"<html><head><title>Plain &amp; title</title>
            <meta name="twitter:title" content="Twitter title">
            <meta content='OG &quot;title&quot;' property="og:title">
            <meta property="og:image" content="/img/card.jpg">
            <meta property="og:image:width" content="1200"><meta property="og:image:height" content="628">
            <meta property="og:site_name" content="Example">
            <link rel="shortcut icon" href="favicon.ico"></head>"#,
            &base,
        );
        assert_eq!(m.title.as_deref(), Some("OG \"title\""));
        assert_eq!(m.site_name.as_deref(), Some("Example"));
        assert_eq!(
            m.image.unwrap().as_str(),
            "https://example.org/img/card.jpg"
        );
        assert_eq!((m.image_width, m.image_height), (Some(1200), Some(628)));
        assert_eq!(m.icons[0].as_str(), "https://example.org/a/favicon.ico");

        let plain = parse(
            "<title>\n  Just &#x41; page </title><link rel=icon href=/i.png>",
            &base,
        );
        assert_eq!(plain.title.as_deref(), Some("Just A page"));
        // The icon is the site's icon, never the preview image (Eli 12-09).
        assert_eq!(plain.image, None);
        let icons: Vec<_> = plain.icons.iter().map(Url::as_str).collect();
        assert_eq!(
            icons,
            [
                "https://example.org/i.png",
                "https://example.org/favicon.ico"
            ]
        );
    }

    #[test]
    fn png_and_gif_sizes() {
        let mut png = b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR".to_vec();
        png.extend(300u32.to_be_bytes());
        png.extend(157u32.to_be_bytes());
        assert_eq!(image_size(&png), Some((300, 157)));
        assert_eq!(image_size(b"GIF89a\x2c\x01\x9d\x00"), Some((300, 157)));
    }
}
