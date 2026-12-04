# Rex backend spike (rex 0.1.0-preview.21, API revision 18)

Measured against a scratch `rex server run` on a throwaway socket, 4 Dec 2026,
Linux x64. Fixtures for the backend come from `tool/capture-rex.sh`
(`rust/crates/host/tests/fixtures/rex/`). The owner's server was never touched.

This note corrects `rex-protocol.md` where the two differ.

## Gate: passed

An agent emits `program_status` on its own: Claude Code 2.1.332 goes
`idle` → `working` → `blocked/permission` (msg `approve Write: <path>`) → `idle`
after Esc. The rest of the plan is built.

| Agent | Version | Reports | Seen |
|---|---|---|---|
| claude | 2.1.332 | `app=claude-code`; idle, working (msg `Writing x`), blocked/permission (msg `approve Write: /scratch/work/x`), idle on cancel | yes, all four |
| omp | 18.10.2 | `app=omp`; idle, working, done | `working` is dropped by rex at once (`program_status_removed reason=prompt`) and `done` follows; a tool-heavy turn showed **no record for ~3 s** (the pane reads `unknown` then). No `blocked`: omp asked nothing in the one turn run |
| pi | 0.87.1 | nothing | below the 1.1.0 that emits OSC 7501 |
| codex | 0.160.0 | nothing | the account had no access to the configured model, so no turn ran: unverified |

Consequence: a pane whose agent reports nothing is `unknown` (the app already
treats that honestly: no timer, listed last, never answered in batch). No
heuristic fills the gap.

## Answers to the spike questions

**a. Handshake.** `hello` MUST carry `api_revision: 18` (and `api_min_revision`).
Without it the server treats the client as revision 0: `format` ignores
`max_bytes` and fails `too_large` on a scrollback over 1 MiB (the earlier note
said hello needs no revision; that is wrong for anything that reads a screen).
`welcome` echoes `api_revision` and `api_server_revision` (18).

**Envelope gotchas** (cost time): request args go in `payload`; `block.method`
takes its own `args` object and the **short** method name (`format`, not
`com.superlogical.terminal.format`, which answers `conflict` or
`method_not_found`). A connection that did not run `session.bootstrap`
(`event_scope: "all"`) gets `conflict: stream is not attached`; after it, every
session, including ones created later, answers `block.method` and `client.key`
with no `session.attach`. `block.method` does not wait for earlier requests on
the connection; `client.key` and `block.event` run in order with each other.
The shell flavor rejects `interactive` unless `command` is set.

**b. `blob_read`.** `total` and `offset` are bytes of the UTF-8 content.
`max_bytes` counts the JSON-encoded reply (ESC is 6 bytes), so a read can
return fewer raw bytes than asked with `eof: false`: loop until `eof`.
An offset inside a character yields U+FFFD first. Reading from
`offset = total - N` returns the tail. `format` fills `id`/`total` only when
the output exceeds `max_bytes`; `max_bytes: 1` always does.

**c. `vt` is line-oriented.** Lines end `\r\n`; the only sequences are SGR
(`m`), `CSI n C` (n blank cells) and `CSI n X` (erase n, written before the
matching `C`): no cursor positioning. The backend turns `\r\n` into `\n`,
drops `X` and turns `nC` into n spaces. No text fallback is needed.
Trailing blank rows are not output at all, so "the last `rows` lines" is not
exactly the viewport when the screen is part empty (scrollback lines above it
are included). Unverified how often that misleads prompt detection.

**d. Keys.** `client.key` takes W3C names: `escape`, `enter`, `tab`,
`backspace`, `space`, `arrow_up|down|left|right`, `key_a`..`key_z`,
`digit_0`..`digit_9`. `shift+tab` is `tab` + `mods:"shift"` and cycled Claude
Code's mode. A printable key needs `text` (`key_z` with empty `text` types
nothing); ctrl/alt keys carry empty `text` and the unshifted code point
(`^X`, `ESC a` verified through `cat -v`). `unshifted_codepoint` is the
lower-case code point.

**e. Paste.** `block.event {type:"paste", payload:{text}}` types the text, and
wraps it in `ESC[200~ … ESC[201~` when the program turned bracketed paste on.

**f. Cost.** `format {max_bytes:1}` on ~100,000 lines (1.7 MB text) takes
15 to 35 ms and stores the whole output as a compressed blob server-side
(`dataspool`, discarded when it needs room). A 64 KiB tail `blob_read` takes
about 3 ms.

**g.** See the table above.

**h. Socket.** Linux: `$REX_RUNTIME_DIR/server.sock` when set, else
`/run/user/<uid>/rex/server.sock`. `XDG_RUNTIME_DIR` alone was ignored by
`rex server run` here (it still bound `/run/user/1000`). Non-login SSH
sessions often have no `XDG_RUNTIME_DIR`, so the uid path matters. macOS is not
documented: the backend needs an explicit path there.

## Protocol facts the backend relies on

- `msg` and `title` are base64 in OSC 7501, plain text in the API.
- `done`/`error` records survive a shell prompt and exit; `working`/`blocked`
  are dropped at the next OSC 133 prompt or process exit.
- Event frames are `{"type":"event","seq":N,"payload":E}` with `E` one of
  `session_created`, `session_destroyed`, `client_*` or
  `session_event{session_id,event}`; block events nest as
  `event.type=block_event`, `payload{block_id,creator_name,name,payload}`.
- `session.view` has `windows[].layers[].blocks[]`; a block's `label` is
  `shell` until renamed.
