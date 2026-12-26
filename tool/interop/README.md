# Loom against a real homeserver

Starts a throwaway [Synapse](https://github.com/element-hq/synapse) on this
computer, signs made-up people in, and has the core talk to them. The other
side of every check is not matrix-rust-sdk. It is opt-in and not part of CI.

```sh
tool/interop/interop.sh up
tool/interop/interop.sh run            # everything, or: run drafts polls
tool/interop/interop.sh down           # stops the server, deletes its data
```

It needs Docker, Go, Node and what the core needs. The server listens on
127.0.0.1 only, on a free port, without federation, with at most 1 GB of
memory, in the compose project `loom-interop`. That way of starting it is
untried: Docker started no container on the computer this was written on, and
every run so far was one [without Docker](#without-docker). Nobody can sign up
there: accounts are made with a secret that is new at each start. It and the
passwords are made as it runs and written nowhere but `target/`, which git
ignores, and the container's own settings.

Results go to `target/results.md`, one row a check: the issue, what was
checked, and passed, FAILED, or noted for an answer that is neither. Loom's
log is `target/loom.log`, the other client's `target/mate.log`.

Sections: `drafts`, `ignoring`, `invites`, `knocks`, `joining`, `media`,
`threads`, `polls`, `spaces`, `direct`, `presence`, `stickers`, `voice`. One
more, `no-presence`, needs a server started with `up --no-presence`.

## The other side

- Unencrypted: plain client-server requests, in `core/examples/interop.rs`.
- Encrypted: `mate/`, a small client on
  [mautrix-go](https://github.com/mautrix/go) with goolm, its encryption in Go.
  Neither shares code with the Rust encryption that Loom uses.
- `mate/draft.go` was written from `docs/draft-sync-msc.md` alone. `go test` in
  `mate/` opens that document's test vector.

## Without Docker

`INTEROP_NATIVE=1` on every command runs Synapse as a process of its own, from
a virtual environment in `target/synapse`. Its Python needs an SQLite with
FTS4. On macOS the library built from source loads only if not stripped:

```sh
cd tool/interop
uv venv --python /opt/homebrew/bin/python3.11 target/synapse
CARGO_PROFILE_RELEASE_STRIP=none uv pip install \
  --python target/synapse/bin/python matrix-synapse==1.167.1
```

`INTEROP_CARGO` replaces the `cargo` command.
