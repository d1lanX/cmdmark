# cmdmark

cmdmark is a Linux command bookmark and process manager. Save shell commands, launch them through
`$SHELL`, inspect live status and logs, and stop, pause, resume, kill, or restart their process
groups. The desktop UI is rendered natively by GPUI through gpuix-svelte; there is no webview or
embedded terminal emulator.

## Requirements

- Linux x86_64 for the prebuilt CLI and GUI executables.
- A user session with `XDG_RUNTIME_DIR` set for the daemon socket.
- The GUI additionally requires `libxcb`, `libxkbcommon`, and `libxkbcommon-x11`.
- Bun **1.4.0** (pinned in `.bun-version`) is required only to build or run from source.

## Development

```bash
bun install
bun run start                 # native GUI; starts cmdmarkd on demand
bun run packages/cli/src/main.ts help
bun test                      # daemon, protocol, CLI and log parser tests
bun run typecheck             # strict TS and gpuix-svelte checks
bun run test:ui               # real Linux native-window automation
bun run build                 # dist/cmdmark, dist/cmdmarkd alias, and dist/cmdmark-gui
```

Linux's `@gpuix/native` prebuild does not include its headless test renderer. The GUI smoke test
therefore drives a real Linux window through gpuix-svelte automation; screenshot capture is not
available in that Linux automation backend.

## Install

Run the interactive installer from a checkout:

```bash
./install.sh
```

It offers three choices:

1. **Desktop GUI** — installs `cmdmark` (the CLI and daemon), `cmdmark-gui`, a `cmdmarkd` alias,
   and an application-menu entry.
2. **Command line only** — installs `cmdmark` and the `cmdmarkd` alias.
3. **Uninstall** — stops the daemon and removes the binaries, application-menu entry, optional
   systemd unit, socket, SQLite database, saved commands, logs and settings.

Both install modes default to `~/.local/bin`; pass `--install-dir DIR` (or set `BINDIR`) to pick
another directory. The script reports when the directory is not on `PATH` and never edits your
shell profile. Uninstall uses the directory recorded at install time; pass the same
`--install-dir` when removing an install made by an older script.

When stdin is not a terminal the installer stays non-interactive, so this still installs only the
CLI (once a release is published):

```bash
curl -fsSL https://raw.githubusercontent.com/d1lanX/cmdmark/main/install.sh | sh
```

For unattended or scripted installs:

```bash
./install.sh --cli --yes
./install.sh --gui --yes --install-dir "$HOME/bin"
./install.sh --uninstall --yes
```

Until a GitHub release is published, the download step has nothing to fetch. When run from a
checkout, the installer offers to build the binaries locally instead; `--source` requests that
directly (it requires Bun 1.4.0):

```bash
./install.sh --cli --source
./install.sh --gui --source
```

`--restart` stops a running `cmdmarkd` before the binaries are replaced, so the next command starts
the new daemon; it terminates any active runs. Without it, the installer reports a daemon that is
still using the previous build.

The GUI needs `libxcb`, `libxkbcommon`, and `libxkbcommon-x11`; the installer warns when they are
missing. The standalone CLI includes the daemon and starts it on demand, so neither mode needs Bun
unless you build from source. `cmdmark-gui` is also published as `cmdmark-gui-linux-x86_64` in
the [GitHub releases](https://github.com/d1lanX/cmdmark/releases) once releases exist.

## CLI commands

```text
cmdmark                                            pick and run a saved command
cmdmark find [query] [--print]                     search and pick a saved command
cmdmark add <name> -- <shell command>
cmdmark list
cmdmark search <query>
cmdmark run <id-or-name> [--attach] [--param name=value]
cmdmark run -- <shell command>
cmdmark ps
cmdmark stop <run_id>
cmdmark kill <run_id>
cmdmark logs <run_id> [--follow]
cmdmark attach <run_id>
```

Run `cmdmark` with no arguments in a terminal to open a fuzzy picker over saved commands. Type to
filter, move with the arrow keys, and press Enter to start the selected command and attach to it;
Ctrl-R starts it in the background instead, and Esc cancels. Search is incremental and matches token
prefixes, so `sta` finds a command named `status`. `cmdmark find [query]` opens the same picker with
an initial query, while `cmdmark find --print` (and any piped use) writes the ranked table for
scripts.

`cmdmark run` also accepts an exact saved name, not only an id. When a name is unique it starts
immediately; an ambiguous name lists candidates instead of guessing, and `--attach` starts a run
and connects this terminal. `cmdmark search` keeps its scriptable `id<TAB>score<TAB>name<TAB>command`
output.

`cmdmark attach` connects to the run's PTY from the caller's terminal. The default detach sequence
is Ctrl-]; detaching never stops the process. In the GUI, **Terminal** on a Library bookmark starts
it and opens the attach session; **Terminal** on an active run attaches to that existing session.
The selected or detected terminal emulator is used (including Terminator). If a short command
finishes before its terminal attaches, the terminal displays its saved output instead.

## Runtime files

- JSON-RPC socket: `$XDG_RUNTIME_DIR/cmdmark.sock` (`0600`, same-user access).
- SQLite database and append-only logs: `$XDG_STATE_HOME/cmdmark/`, defaulting to
  `~/.local/state/cmdmark/`.
- Closing the GUI or CLI leaves jobs running. Stopping the daemon terminates its active process
  groups; after an unclean restart, leftover active runs are cleaned up and marked `lost`.

## User systemd service

Install `systemd/cmdmarkd.service` under `~/.config/systemd/user/`, adjust `ExecStart` to the
installed `cmdmark` path, then run:

```bash
systemctl --user daemon-reload
systemctl --user enable --now cmdmarkd.service
```

See [docs/FINDINGS.md](docs/FINDINGS.md), [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md), and
[docs/PROTOCOL.md](docs/PROTOCOL.md) for renderer constraints, architecture, and the RPC contract.
