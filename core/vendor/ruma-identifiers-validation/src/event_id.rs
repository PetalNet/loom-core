use crate::{Error, validate_delimited_id};

pub fn validate(s: &str) -> Result<(), Error> {
    if s.contains(':') {
        match validate_delimited_id(s, b'$') {
            // Loom: event IDs from room version 3 on are opaque, and bridges
            // mint `$…:…` IDs whose part after the first colon isn't a server
            // name. Stock ruma rejected them, so whole `m.fully_read` events
            // failed to parse and those rooms lost their read marker.
            Err(Error::InvalidServerName) => {}
            r => r?,
        }
    } else if !s.starts_with('$') {
        return Err(Error::MissingLeadingSigil);
    }

    Ok(())
}
