use std::io::{self, Write};

use tracing::{Level, Metadata};
use tracing_subscriber::{EnvFilter, fmt::MakeWriter, prelude::*};
use web_sys::{UrlSearchParams, console};

pub(crate) fn init() {
    // FRB's default user utils would install a global TRACE console logger.
    flutter_rust_bridge::setup_backtrace();
    let query = web_sys::window()
        .and_then(|w| w.location().search().ok())
        .and_then(|s| UrlSearchParams::new_with_str(&s).ok());
    let on = |key| query.as_ref().and_then(|q| q.get(key)).as_deref() == Some("1");
    let filter = if on("debugRust") {
        "warn,loom_core=debug,rust_lib_loom_spike=debug,matrix_sdk=info"
    } else if on("debug") {
        "warn,loom_core=debug,rust_lib_loom_spike=debug"
    } else {
        // One warning pair per undecryptable event floods the console of a
        // session that hasn't entered its recovery key yet; `?debug=1`
        // still shows them.
        "warn,matrix_sdk_crypto::machine=error,matrix_sdk::event_cache::redecryptor=error"
    };
    let _ = tracing_subscriber::registry()
        .with(
            tracing_subscriber::fmt::layer()
                .without_time()
                .with_ansi(false)
                .with_writer(Console)
                .with_filter(tracing_subscriber::filter::filter_fn(|m| {
                    !crate::known_sdk_noise(m)
                })),
        )
        .with(EnvFilter::new(filter))
        .try_init();
}

struct Console;
struct Line(Level);

impl<'a> MakeWriter<'a> for Console {
    type Writer = Line;
    fn make_writer(&'a self) -> Line {
        Line(Level::INFO)
    }
    fn make_writer_for(&'a self, meta: &Metadata<'_>) -> Line {
        Line(*meta.level())
    }
}

impl Write for Line {
    fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
        let line = String::from_utf8_lossy(bytes).trim_end().into();
        match self.0 {
            Level::ERROR => console::error_1(&line),
            Level::WARN => console::warn_1(&line),
            _ => console::log_1(&line),
        }
        Ok(bytes.len())
    }
    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}
