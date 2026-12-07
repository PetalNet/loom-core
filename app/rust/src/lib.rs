pub mod api;
mod frb_generated;
#[cfg(target_family = "wasm")]
mod web_logging;

/// matrix-sdk 0.20 registers each room in a sync response with its latest
/// events before storing the room, then computes at once, so every room new
/// to this client logs "Room is unknown" at ERROR. The value is computed
/// correctly once the room is stored, so this one log is noise. It is the
/// only event in that module with a `room` field; its other errors stay.
pub(crate) fn known_sdk_noise(meta: &tracing::Metadata<'_>) -> bool {
    *meta.level() == tracing::Level::ERROR
        && meta.target() == "matrix_sdk::latest_events::room_latest_events"
        && meta.fields().field("room").is_some()
}
