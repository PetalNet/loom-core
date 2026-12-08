//! Lookalike sites (#172 slice 4): a link whose final site is dressed up as
//! another one, such as a bit.ly link landing on androidauth0rity-login.com.
//!
//! The final registrable domain (eTLD+1 by the Public Suffix List) is compared
//! with references: the domain the message's link text shows, the page's own
//! og:url and og:site_name, and a short list of often-imitated sites. It is a
//! lookalike only when it is a different registrable domain whose name, or a
//! hyphen-separated part of it, is a disguised copy of a reference's name:
//! the same UTS #39 confusable skeleton but different characters
//! (paypa1, аpple in Cyrillic), or, for names of 8 or more letters, one edit
//! away. Subdomains of the real site, the real site itself, and names that
//! merely contain a brand word unchanged (google-analytics.com) never flag.

use unicode_security::confusable_detection::skeleton;

/// Often-imitated sites, by registrable domain.
const KNOWN: &[&str] = &[
    "google.com",
    "gmail.com",
    "youtube.com",
    "microsoft.com",
    "outlook.com",
    "office.com",
    "apple.com",
    "icloud.com",
    "paypal.com",
    "github.com",
    "amazon.com",
    "facebook.com",
    "instagram.com",
    "whatsapp.com",
    "netflix.com",
    "linkedin.com",
    "dropbox.com",
    "chase.com",
    "bankofamerica.com",
    "wellsfargo.com",
    "capitalone.com",
    "americanexpress.com",
    "coinbase.com",
    "binance.com",
    "stripe.com",
    "venmo.com",
    "docusign.com",
    "adobe.com",
    "discord.com",
    "steamcommunity.com",
    "twitter.com",
    "telegram.org",
    "signal.org",
];

/// Real sites close to a KNOWN name that are not imitations, found by
/// sweeping the Tranco top million. A domain here never flags.
const GENUINE: &[&str] = &[
    "s-microsoft.com", // Microsoft's own CDN
    "telegra.ph",      // Telegram's own publishing site
    "teleguam.net",    // GTA TeleGuam
    "capitaline.com",  // Capitaline, Indian financial data
];

/// Ordinary words in other languages that sit one edit from a KNOWN name
/// (Telegraf newspapers, German "Telegramm"); a name part equal to one of
/// these is not a disguise.
const WORDS: &[&str] = &["telegraf", "telegramm", "telegra"];

/// The registrable domain (eTLD+1) of [host], Unicode form, lowercase.
pub fn registrable(host: &str) -> Option<String> {
    let host = host.trim_end_matches('.').to_lowercase();
    let ascii = idna::domain_to_ascii(&host).ok()?;
    let d = psl::domain_str(&ascii)?;
    let (unicode, _) = idna::domain_to_unicode(d);
    Some(unicode)
}

/// The name part of a registrable domain: "androidauthority.com" → "androidauthority".
fn name(domain: &str) -> &str {
    let ascii_suffix = psl::suffix_str(domain).map(str::len);
    match ascii_suffix {
        Some(n) if n < domain.len() => domain[..domain.len() - n].trim_end_matches('.'),
        _ => domain.split('.').next().unwrap_or(domain),
    }
}

fn skel(s: &str) -> String {
    let once: String = skeleton(&s.to_lowercase()).collect();
    once.to_lowercase()
}

/// Optimal string alignment distance, small strings only.
fn distance(a: &str, b: &str) -> usize {
    let (a, b): (Vec<char>, Vec<char>) = (a.chars().collect(), b.chars().collect());
    let mut d = vec![vec![0usize; b.len() + 1]; a.len() + 1];
    for (i, row) in d.iter_mut().enumerate() {
        row[0] = i;
    }
    for j in 0..=b.len() {
        d[0][j] = j;
    }
    for i in 1..=a.len() {
        for j in 1..=b.len() {
            let cost = usize::from(a[i - 1] != b[j - 1]);
            d[i][j] = (d[i - 1][j] + 1)
                .min(d[i][j - 1] + 1)
                .min(d[i - 1][j - 1] + cost);
            if i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1] {
                d[i][j] = d[i][j].min(d[i - 2][j - 2] + 1);
            }
        }
    }
    d[a.len()][b.len()]
}

/// Whether [part] is a disguised copy of [real] (both lowercase names).
fn disguised(part: &str, real: &str) -> bool {
    part != real
        && real.chars().count() >= 4
        && (skel(part) == skel(real) || (real.chars().count() >= 8 && distance(part, real) == 1))
}

/// A site the final link pretends to be, as a reference.
#[derive(Clone, Copy)]
pub enum Reference<'a> {
    /// A host, such as the link text's domain or the page's og:url.
    Host(&'a str),
    /// A site name, such as og:site_name ("Android Authority").
    Name(&'a str),
}

/// What [final_host] imitates, for the warning: a domain or a site name.
pub fn check(final_host: &str, refs: &[Reference]) -> Option<String> {
    let fd = registrable(final_host)?;
    if GENUINE.contains(&fd.as_str()) {
        return None;
    }
    let fname = name(&fd).to_owned();
    let parts: Vec<&str> = std::iter::once(fname.as_str())
        .chain(fname.split(['-', '.']))
        .filter(|p| !p.is_empty() && !WORDS.contains(p))
        .collect();
    let known = KNOWN.iter().map(|k| Reference::Host(k));
    for r in refs.iter().copied().chain(known) {
        let (real, shown) = match r {
            Reference::Host(h) => {
                let Some(rd) = registrable(h) else { continue };
                // The real site, or one of its subdomains.
                if rd == fd {
                    continue;
                }
                (name(&rd).to_owned(), rd)
            }
            Reference::Name(n) => {
                let real: String = n
                    .to_lowercase()
                    .chars()
                    .filter(|c| c.is_alphanumeric())
                    .collect();
                if real.chars().count() < 6 {
                    continue;
                }
                (real, n.trim().to_owned())
            }
        };
        let whole: String = fname.chars().filter(|c| *c != '-').collect();
        if parts.iter().any(|p| disguised(p, &real)) || (whole != fname && disguised(&whole, &real))
        {
            return Some(shown);
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn registrable_domains() {
        assert_eq!(
            registrable("www.androidauthority.com").as_deref(),
            Some("androidauthority.com")
        );
        assert_eq!(registrable("news.bbc.co.uk").as_deref(), Some("bbc.co.uk"));
        assert_eq!(
            registrable("xn--pple-43d.com").as_deref(),
            Some("аpple.com")
        );
    }

    #[test]
    fn a_shortener_to_a_lookalike_flags() {
        // bit.ly → androidauth0rity-login.com, a clone that copies the real
        // page's og tags.
        let refs = [
            Reference::Host("www.androidauthority.com"),
            Reference::Name("Android Authority"),
        ];
        assert_eq!(
            check("androidauth0rity-login.com", &refs).as_deref(),
            Some("androidauthority.com")
        );
        // The same with only the site name to go on.
        assert_eq!(
            check(
                "androidauth0rity-login.com",
                &[Reference::Name("Android Authority")]
            )
            .as_deref(),
            Some("Android Authority")
        );
        // A link whose text shows the real domain.
        assert_eq!(
            check(
                "www.androidauthorlty.com",
                &[Reference::Host("androidauthority.com")]
            )
            .as_deref(),
            Some("androidauthority.com")
        );
    }

    #[test]
    fn a_cyrillic_homoglyph_flags() {
        // аpple.com with a Cyrillic а, as the browser sees it in punycode.
        assert_eq!(check("xn--pple-43d.com", &[]).as_deref(), Some("apple.com"));
        assert_eq!(check("www.paypa1.com", &[]).as_deref(), Some("paypal.com"));
        assert_eq!(
            check("secure-rnicrosoft.com", &[]).as_deref(),
            Some("microsoft.com")
        );
    }

    #[test]
    fn real_sites_and_ordinary_redirects_do_not_flag() {
        // bit.ly / youtu.be / t.co landing on the expected site.
        let refs = [
            Reference::Host("www.androidauthority.com"),
            Reference::Name("Android Authority"),
        ];
        assert_eq!(check("www.androidauthority.com", &refs), None);
        assert_eq!(
            check("www.youtube.com", &[Reference::Name("YouTube")]),
            None
        );
        assert_eq!(check("github.com", &[Reference::Name("GitHub")]), None);
        // Subdomains of the real site, and the real brand word unchanged.
        assert_eq!(
            check("accounts.google.com", &[Reference::Host("google.com")]),
            None
        );
        assert_eq!(
            check("gist.github.com", &[Reference::Host("github.com")]),
            None
        );
        assert_eq!(check("google-analytics.com", &[]), None);
        assert_eq!(check("githubusercontent.com", &[]), None);
        assert_eq!(check("paypay.ne.jp", &[]), None);
        assert_eq!(check("gitlab.com", &[Reference::Name("GitLab")]), None);
        // Sites whose og:site_name is not their domain.
        assert_eq!(
            check("www.nytimes.com", &[Reference::Name("The New York Times")]),
            None
        );
        assert_eq!(check("www.bbc.co.uk", &[Reference::Name("BBC News")]), None);
        assert_eq!(
            check("example.com", &[Reference::Host("example.org")]),
            None
        );
        // Near a known name but genuine (from sweeping the Tranco top million).
        assert_eq!(check("c.s-microsoft.com", &[]), None);
        assert_eq!(check("telegra.ph", &[]), None);
        assert_eq!(check("www.telegraf.rs", &[]), None);
        assert_eq!(check("arznei-telegramm.de", &[]), None);
        // ...while the typosquats it found still flag.
        assert_eq!(
            check("telegramn-downapps.com", &[]).as_deref(),
            Some("telegram.org")
        );
        assert_eq!(check("facebok.com", &[]).as_deref(), Some("facebook.com"));
    }
}
