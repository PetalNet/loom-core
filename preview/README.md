# loom-preview

Link previews for Loom's link cards (#172). The page, its image and every
redirect are fetched by this service, never by the client. Loom calls it
through the deployment's own origin, behind whatever gate protects the app.

- `GET /preview?url=<link>` returns JSON: `url`, `final_url` (after redirects,
  trackers removed), `removed` (tracker names), `title`, `site_name`,
  `description`, `image`, `image_width`, `image_height`, and `icon` (the
  site's icon: its first `<link rel="icon">` that loads, else
  `/favicon.ico`). 404 means no
  preview; 422 means the link was refused.
- `GET /image/<key>` returns a preview image or icon re-hosted from the cache.

Safety: http(s) on ports 80 and 443 only; no URLs with credentials; every
hop of a redirect chain (at most 5) is checked, and the connection goes to
an address checked to be public (no private, loopback, link-local, CGNAT,
ULA or NAT64 ranges). Pages are read up to 1 MiB, images up to 8 MiB, icons
up to 256 KiB, 8 s
per request. Results, including failures, are cached on disk for the TTL.

## Config

| Variable | Default | |
| --- | --- | --- |
| `LOOM_PREVIEW_LISTEN` | `0.0.0.0:8080` | listen address |
| `LOOM_PREVIEW_CACHE` | `/cache` | cache directory |
| `LOOM_PREVIEW_TTL` | `86400` | cache lifetime, seconds |
| `LOOM_PREVIEW_PREFIX` | empty | path the client reaches the service under, used in `image` URLs, e.g. `/_preview` |

The Loom web build finds it at the same origin under `/_preview/`; set
`--dart-define=LOOM_PREVIEW_URL=…` to point a build elsewhere.

## Build

    cargo test
    RUSTFLAGS="-C link-arg=-Wl,--dynamic-linker=/lib64/ld-linux-x86-64.so.2" cargo build --release
    cp target/release/loom-preview . && docker build -t loom-preview .
