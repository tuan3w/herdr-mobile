# Engineering notes

The facts each subsystem depends on, most of them learned the hard way.
AGENTS.md holds the principles; this file holds the specifics. When you change
a subsystem, update its section in the same change.

## Layering and isolates

- Layering: `ui/` → view models → `data/repositories` → `data/services`.
  Widgets never touch transports. The one exception is the machine form's
  Test, whose view model builds a transport for a profile that isn't saved
  yet (`machine_form_view_model.dart`).
- The pane must stay smooth while an agent streams ~140 KB per refresh.
  Network, crypto and decoding herdr's API answers belong in the transport
  isolate (`IsolateTransport`, created only through `createSshTransport`);
  never construct `SshTransport` on the main isolate. ACP and keeper lines
  are decoded on the UI isolate, in batches (`json_rpc.dart`,
  `ssh_agent_host.dart`).
- Keep cipher preference in `sshAlgorithms` (GCM is ~30x slower in dartssh2);
  `ssh_algorithms_test.dart` guards it.

## Design system

Not Material. UI is built from the kit in `ui/core/`, which features import
through one barrel, `ui/core/kit.dart`; renderers live in `ui/render/`
(Markdown, terminal) and app plumbing in `ui/support/`. The system is written
up in `docs/DESIGN.md`, and `tool/design_lint.dart` (run by `tool/check.sh`)
fails on raw values and on Material widgets.

- Do not use `Card`, `ListTile`, `ExpansionTile`, `NavigationBar`, FAB,
  Material buttons, `SegmentedButton`, `AlertDialog`, `PopupMenuButton`,
  `AppBar`, `InkWell` or `Icons.*` in `lib/ui`. Colours come from `context.ds`,
  text from `Type.*`, icons from Lucide.
- Text uses `textSecondary` or `textMuted` (both >= 4.5:1), never
  `textTertiary` (icons and rings only); status words use
  `blockedText`/`dangerText`.
- Every touch target is >= 44dp (`PressBuilder.minTapSize`; chip rows are
  `AppChip.height`).
- Semantics: leave `semanticLabel` null where the child already has text (it
  merges into one node), set it only for icon-only controls, and mark titles
  as headers (see DESIGN.md "Semantics").
- Check a screen by rendering it with `test/support/shot.dart` in light and
  dark, with worst-case data (long names, one item, zero items, Vietnamese
  diacritics), and look at the PNG.

## Transport and wire format

- herdr's socket takes **one request per connection** and `events.subscribe`
  is the only long-lived herdr channel. Latency comes from not paying a
  connection per request: `SshTransport` multiplexes requests over one stream
  (`herdr.mux`) of the machine's one host link (`herdr-host serve`, one SSH exec
  channel, `docs/HOST_PROTOCOL.md`; `mux_client.dart`) and falls back to a
  channel per request (`herdr remote-api-bridge`/`socat`) only when the helper
  is not on the host or the mux is unavailable. Never open a channel per call
  in new code: open a stream on the link.
- **Wire format** (`docs/HOST_PROTOCOL.md`, `app/lib/data/host/`,
  `bridge_command.dart`, `mux_client.dart`):
  - Frames are `len · kind · stream · payload` with credit-based flow control
    per stream. The host deflates a payload of 512 B or more when that is
    smaller; a stream opened with `zctx` (mux, events, keeper attach and
    follow) deflates everything of 64 B or more through one continuous zlib
    stream per direction, so a request that repeats the shape of the last costs
    about 16 bytes and an event about 30.
  - The host cuts snapshots, pane reads and events to the fields the models
    read. The app sends the cut (`muxProjections`, `eventProjection`, built
    from `snapshotWireFields`/`paneWireFields` in `herdr_models.dart`) when it
    opens the stream, so the host knows no field names: add a field there when
    a `fromJson` starts reading it; `herdr_models_test.dart` fails otherwise;
    `paneReadWireFields` likewise.
  - The host answers a `pane.read` or `session.snapshot` with row deltas
    against the answer the client names in `have` (a snapshot always travels
    as rows, and the client must keep the host's own row strings: the ops
    index into them). The rules are in `rust/crates/host/src/mux.rs` and the
    golden fixture `rust/crates/host/tests/fixtures/mux_golden.json` pins them.
  - `benchmark/transfer_bench.dart` measures it; its fake herdr is the Rust
    `fake-herdr` of `rust/crates/testkit`.
- Never read the SSH channel's stream with `await for`/`async*`: the pause per
  chunk cost 40 ms per round trip. Read lines with `splitLines`.
- Every `HerdrTransportException` must say whether it is `fatal`; fatal means
  stop retrying and surface `LinkState.attention`.
- Remote commands are built in `bridge_command.dart`. Anything interpolated
  into the remote shell (session name, socket path) must stay validated or
  quoted; there are tests for injection.
- Event handling is a **throttle**, not a debounce — busy agents emit events
  continuously (see `machine_connection_test.dart`).
- Every `events.subscribe` entry must be valid without parameters: herdr
  rejects the WHOLE subscription if one is invalid (`pane.agent_status_changed`
  needs a `pane_id`), which makes the connection flap. `herdr_api_test.dart`
  checks the list against the schema.
- **Never probe a live herdr with mutating methods and empty params**: an empty
  `tab.create` really creates a tab. Use scratch workspaces with a real label,
  `focus: false`, and close them. herdr answers an unknown method with
  `"id":""`; the mux restores the request id (`restore_id` in
  `rust/crates/host/src/backend/herdr.rs`).

### Battery and latency of the host link

What the link does for the radio and the clock, and why. The numbers are
desktop and modelled unless said otherwise; none is measured on a phone.

- **Pipelined cold start.** `HostLink.start` sends the HELLO, the `herdr.mux`
  (or `herdr.events`) OPEN and the first request in one burst instead of one
  after the other, because the host reads frames in order and its HELLO window
  is fixed (1 MiB). Over a mobile link a round trip is the cost, not the bytes.
  Modelled first request on an 80 ms RTT link: 560 to 400 ms (`cold_first_request_ms`
  in `app/benchmark/background_bench_test.dart`). A helper that is not installed
  fails the streams opened early with `HostMissing`, so the app installs and
  retries instead of treating it as a dropped link.
- **Coalesced events.** `herdr.events` takes `coalesce_ms` (the app sends 250;
  default 0 = off, capped at 5000): an identical pruned `pane_updated` is
  dropped and at most one per pane per window is sent (the first at once, then
  the latest), and every other event goes through at once. A streaming agent
  makes herdr announce its pane many times a second; the app needs the newest
  state, and the radio does not need the rest. This is a foreground rule: the
  background profile does not subscribe to `pane_updated` at all.
- **Batched writes.** The host's writer holds a batched stream's frames for up
  to 30 ms (`herdr.events`, `keeper.attach`, `keeper.follow`): the first goes
  at once, those inside the window leave in one write, and any other stream's
  frame flushes the lot. 30 ms is under two frames of a 60 Hz redraw, and
  behind SSH one write is one packet. On a throwaway bench (5 panes at 10
  events per second for 5 s, in process, desktop): socket writes 251 to 64
  (-75%), MSG frames 251 to 106.
- **Ports cache.** `ports.watch` remembers which process owns each socket
  inode, so a tick where nothing changed reads `/proc/net/tcp{,6}` and walks no
  `/proc/<pid>/fd`, which a scan every 2 s while the Ports sheet or Made is
  open would otherwise repeat for every process (how much cheaper the tick is
  was not measured). The watch exists only while a sheet that shows it is open:
  nothing polls in the background.
- **Thumbnails on the host.** A photo tile or row asks `fs.thumb` for a 256 px
  JPEG instead of reading the file: a 4000x3000 3.3 MB photo came to 9,401 bytes
  at 256 px (44.6 ms median on the host; desktop, release, warm cache). On a
  fake host in a test a 3 MB JPEG tile went from a glyph (over the grid's 2 MB
  limit) or the whole 1.45 MB file to 3,815 bytes; a real photo is likely 10-30
  KB (unmeasured). Why: a phone photo is several MB and a tile draws a few
  dozen pixels of it. A tile that scrolls away sends
  RESET and the host stops decoding, so a fast scroll does not queue work on
  the machine. A picture the host cannot decode is asked once and remembered.
  Not measured on a phone: the saving over a real radio, and decoding the small
  JPEG in the isolate.
- **Search on the host.** `fs.search` walks and filters on the machine and
  sends batches of at most 100 matches as it finds them, so the phone sends
  one request and receives matches, where the SFTP walk costs one round trip
  per folder (it is capped at 3,000 entries and 4 s for that reason). The host
  walk scanned 51,000 entries in 10-13 ms (desktop, host side only; the link
  is not in that number). The screen stops the stream when it is covered,
  backgrounded or closed, so a search never keeps the radio busy unseen.
- **A status event is shown at once.** `MachineConnection._patchStatus` applies
  a working/blocked/idle change of a known agent pane when its event arrives
  and the urgent verification refresh still follows, so a wrong patch lives for
  one round trip. `eventProjection` keeps the flat status event data
  (`pane_id`, `workspace_id`, `agent`, `agent_status`) because the background
  `pane.agent_status_changed` event carries no `pane`. A confirmed patch is one
  notification at event time; a reversed one cancels like a blip. Modelled
  (80 ms RTT, virtual clock, desktop): attention latency p95 0.230 s to 0.000 s
  from event arrival; radio cost, wakeups and snapshots unchanged
  (`bg_score_s_per_h` 356.075). Unverified against a live herdr: a 900 s
  read-only subscription saw no status events (the agents were idle), so the
  event shape rests on `docs/herdr-api.schema.json` and the bench fake.
- **What the model says** (`./autoresearch.sh`, desktop, virtual clock and a
  radio model, not a phone): foreground traffic `fg_kb_per_min` 3820.7 to 561.5
  and `resume_kb` 1440 to 216, while the background radio cost (356 s/h) and
  wakeups (29/h) did not move. Timers, not bytes, set the background cost: it
  is the heartbeat, the idle ping and the safety poll (`Notifications and the
  background profile`), and this link did not add or remove one.
- **Footprint** (desktop, measured): the release binary is 1.87 MB stripped
  (1,872,648 bytes; the picture decoders and encoder added 423 KiB to 1.43 MB)
  and an idle `serve` holds 3.8 MB resident, 5.3 MB after a 256 px JPEG and
  24 MB at the peak of a 1024 px one.

## Frames, motion and haptics

- Never add a looping animation (they keep the GPU busy forever and cost
  battery). The only exception is `BusySpinner` (`ui/core/spinner.dart`) for
  work the user is actively waiting on (a saving/testing button, a send in
  flight; it must stop when the work does).
- `KeyboardFrames`' ticker is not a loop: it lives only while the keyboard
  moves (test in `keyboard_frames_test.dart`).
- A `StatusGlyph` is still at rest and settles once (`Motion.settle`, then its
  ticker stops) when its status changes on screen; `ui/support/step_clock.dart` only
  drives the minute labels.
- Haptics go through `Haptics` (`tick/hold/sent/armed/failed` in
  `ui/core/motion.dart`), never `HapticFeedback` directly.
- Avoid `Opacity`/`AnimatedOpacity`/`FadeTransition` at opacity 1: each is a
  composited layer (wrap only when actually dimmed).
- **Measure on a phone, not a desktop.** Frame stalls only showed up on a real
  device: profile build (`flutter build apk --profile`), real touch input
  (`adb shell input swipe`), and a controllable load, e.g. a herdr pane running
  a script that streams coloured output. `build.gradle.kts` signs profile
  builds with the release key so they install over the shipped app.
- Android builds opt out of Impeller (`AndroidManifest.xml`) because it
  measured slower than Skia on a Mali-G72 phone. Do not remove that without
  re-measuring.

## Keyboard

### One relayout per frame, no rebuilds

The host `Scaffold` resizes the pane every frame of the IME animation. Nothing
under it may rebuild for a height change: `TerminalView` hands its
`LayoutBuilder` the same cached body unless the width or row env changed (test
in `terminal_view_test.dart`). Never read `box.maxHeight` in that builder, and
never make the pane depend on `viewInsets` (`CompactScope` is the one exception
and only notifies when its answer flips). `AnswerDock` (a blocked pane's
question and answers above the key row) is built once by the page and reads no
`viewInsets`; keep it that way.

`chat_bottom_container` was evaluated and not adopted: it swaps the keyboard
with a custom panel (fixed placeholder height, remembered IME height); its
Android half is a closed, obfuscated jitpack AAR that only reports the final
IME height. It does nothing for plain keyboard open/close, which is what costs
us.

### The engine bug and the workaround

On Android 11-14 (API 30-34), Flutter 3.44+ (still in 3.47.6) takes the
navigation bar's height off every animated IME inset unless the window has
`SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION` or `HIDE_NAVIGATION`; `edgeToEdge` now
clears both (`setSystemUiVisibility(0)` + `setDecorFitsSystemWindows(false)`)
and the inset reported once the keyboard settles keeps the bar. The pane ran
48 dp low for the whole opening and snapped on the last frame
(flutter/flutter#190974, #191094).

`MainActivity` keeps the flag set on API 30-34 only (the engine installs the
sync at 30 and stops subtracting at 35; a layout listener and `onPostResume`:
Flutter clears it at start-up and on every resume); it changes no layout, the
window is already under the bar. Remove it when an engine with the fix ships,
and check that `snap_dp` stays ~0.

The "KeyboardAnimationBuilder" hack (a Medium post) pads from the same
`viewInsets` and clamps to a cached height (286.9 on Android, this phone's
short value), which hides the snap and leaves the field 48 dp low;
`flutter_keyboard_controller` (native `WindowInsetsAnimationCompat`) was not
needed once `snap_dp` read 0.8.

### Asking for the keyboard

The composer asks for the keyboard on pointer-down (`showComposerKeyboard`, test in
`pane_screen_test.dart`): the keyboard app needs ~280 ms from the request to
the first movement, and the finger's press (typically ~100 ms) was pure
waiting. The rest of that wait is the keyboard app's (a bare `TextField` waits
the same on a Samsung Keyboard): do not chase it in the pane.

### KeyboardFrames

Android reports the keyboard once per vsync (~17 positions per opening), but
the frame that an update asks for came a vsync late about every second time,
so 8 of 17 positions were never drawn: the layout stepped at 30 Hz under a
keyboard moving at 60 Hz, and the composer trailed it by 20-26 dp in 6 of 10
recorded openings (the screen recording shows it behind the keyboard for a
frame or two).

`KeyboardFrames` (`ui/core`, mounted once in `app.dart`) keeps a ticker running
while `viewInsets.bottom` changes and for 120 ms after, so the vsync is already
armed: 0 of 17 skipped, and 8 of 11 recorded openings kept the composer within
0.6 dp of its place on every frame (two trailed by 4-8 dp, one started two
frames late and trailed by 25). The cost is drawing at 60 fps while the
keyboard moves: raster p95 of a busy pane went 8.8 -> 14.3 ms (budget 16.7, max
15.2): watch it on slower GPUs. `DartPerformanceMode.latency` while the field
is focused measured nothing.

### `./autoresearch-keyboard.sh` measures the keyboard on a phone

adb to a real device; the header says how, Wi-Fi works and it finds the phone
again when Wireless debugging changes port. It builds the real app tree over an
in-memory herdr as `dev.herdrmobile.herdr_mobile.kbbench`, beside the shipped
app, taps the composer in-app and logs, per keyboard animation, the inset the
layout obeys (`max(viewInsets, viewPadding).bottom`, since the composer sits
above the navigation bar) and build/raster time of every frame
(`app/benchmark/keyboard_device_bench.dart`). `KB_CONTROL=1` runs a bare
`TextField` instead: whatever it shows is not this app's UI. This LAN isolates
Wi-Fi clients (phone to PC and back time out), so the phone is reached over
Tailscale.

### Dictation

`data/services/dictation.dart` (the only file that imports `speech_to_text`),
`ui/features/dictation/`. Android's `SpeechRecognizer` through the plugin:

- **One language per listen**, no code-switching: a Vietnamese sentence with
  English technical words is heard in the language chosen. The person picks it
  with a long press on the mic.
- **The audio may leave the phone.** The default recognizer is Google's and
  uses the network unless an offline language pack is installed in the phone's
  speech service; the language sheet says so. The app never stores audio.
- **The microphone is asked for on the first tap**, not at launch
  (`RECORD_AUDIO`, plus a `queries` entry for `RecognitionService` so Android
  11+ lets the plugin see the installed services). A refusal says to allow
  it in Android settings; no service at all says that instead, told apart by
  `hasPermission`.
- **A listen ends by itself** after 4 s of silence or 1 min; the words stay.
- **Unverified on a phone**: the fakes in `test/support/fake_dictation.dart`
  drive every path, but how the recognizer behaves on a real device
  (Vietnamese availability, offline packs, latency) has not been measured.

## Terminal pane

- **Pane width is not ours to set.** herdr's socket API has no size parameter
  (`pane.resize` only moves split ratios). Geometry belongs to the *clients*:
  the server sizes a tab to the client that views or claims it
  (`tab_geometry_controllers` in herdr's
  `src/server/headless/client_views.rs`, https://github.com/herdrdev/herdr; otherwise the
  foreground client's terminal size), and a client announces its size in the
  endpoint handshake (`surface_size`, `src/protocol/endpoint.rs`, a JSON
  "client-owned shell" contract, generation 1, documented as stable for
  Local/SSH/Cloud). Attaching as such a client would re-lay the tab out for the
  phone's width, and would resize it for a desktop viewer of the same tab; it
  means speaking the shell surface protocol, a different architecture from the
  socket + `pane.read` one used here. Phone width is handled client-side: pinch
  zoom, and a wrap mode that re-flows `recent_unwrapped` reads but leaves table
  and box rows whole (`table_lines.dart`; the view then scrolls sideways for
  them).
- **A pane is drawn in the theme's colours.** The ANSI parser always yields
  `TerminalColors` (dark) values; `TerminalPalette.recolor` maps them to the
  palette of the theme (`context.terminal`, light on paper unless Settings >
  Dark terminal) when a row is prepared, so the dark palette costs nothing.
- **Scrollback is capped by herdr, not by us.** `pane.read` clamps `lines` to
  1000 rows server-side (measured on 0.8.2; `lines.min(1000)` in source) even
  when the pane holds thousands, and the read runs on herdr's main loop (~5 ms,
  ~245 KB for 1000 ANSI rows). `pane.scroll` + `visible` does NOT page history
  (visible ignores the offset) and would move the desktop user's view: never
  use it. The pane view therefore tails 300 rows, reads 1000 only on demand
  while the user is scrolled near the top (relaxed cadence), and keeps rows
  that scroll off in memory (`ScrollbackHistory`, capped) while the screen is
  open. `TerminalDocument` (incremental, per-line memo) replaced
  `AnsiParser`/`WrapMemo`.
- **Links in terminal output**: http(s) URLs and file paths are detected per
  line (`terminal_links.dart`), underlined, and a plain tap opens a sheet (URL:
  open/copy; a plain `http` localhost-type address on a machine offers `Open on
  phone`, an `https` one is copy-only) or the file viewer. Plain `http` is only
  opened from an explicit tap that shows the URL; the sign-in banner path stays
  https-only. `openPreviewUrl` is the only opener of `http://localhost` in the
  phone's browser, and only for URLs the app built (`Open in browser` on a
  page shown in herdr).
- **Web pages on the phone** (`WebBridgeHost`, `WebPreview`, shown in herdr by
  `WebPreviewScreen` in `ui/features/web/`): measured before
  built, with a Node prototype, real headless Chrome and a real sshd (120 ms
  RTT, 10 Mbit model). What it settled, so nobody re-argues it:
  - Cookie auth, not a path prefix (root-absolute assets). URL host `localhost`
    (no measurable difference from `127.0.0.1`). A forward takes the *same port
    number* as its target when free: a page that hardcodes
    `ws://localhost:3000` only works then.
  - A forward's entry URL goes to a separate entry listener, not the forward's
    own port (`WebBridgeInfo.entryPort`): see `docs/ARCHITECTURE.md` "Pages
    from a machine". Pauses on a stream subscription nest: a stray
    `resume()` next to the backpressure `onPause` undid it, and 64 MiB went
    through a stalled channel (`web_bridge_forward_test`).
  - The lab's Chrome was given the entry URL by hand, a navigation with no
    initiator, which counts as same-site. A Custom Tab's has an opaque one, so
    the 302 the entry URL first answered with lost the `Strict` cookie and
    every page on the phone was "Not allowed". The entry now sends the browser
    on with `Refresh: 0` (`docs/ARCHITECTURE.md` "Pages from a machine"), and
    the tests open entry URLs the Custom Tab way (`test/support/custom_tab.dart`).
  - `Range`, `Last-Modified`/304 and `Cache-Control: no-cache` on static files:
    reload 0.54 s against 1.49 s cold. An extensionless HTML navigation to a
    missing path gets `index.html` (single-page apps).
  - One SFTP read is two round trips (open, read), so reads go three at a time,
    256 KiB each: a 6 MiB page 5.9 s instead of 11.3 s, peak 63 MB (measured
    over SFTP; an `fs.read` through the helper is one round trip, not
    re-measured: the three-at-a-time rule is kept).
  - `HttpServer.idleTimeout` is 15 s: Chrome keeps sockets it has finished with,
    and the idle timer only runs with nothing open.
  - Aborting a body in dart:io: `detachSocket` throws once headers are out;
    closing short of the announced Content-Length destroys the socket.
  - Never return a map's `remove` from `whenComplete` on the future stored in
    that map: it waits for itself.
  - Shown in herdr, not in a Custom Tab: with the tab in front herdr was in the
    background, Android dropped the SSH connection and the page sat on
    "Opening…" (0.1.17, Samsung, Android 14). The screen holds its machine up
    while it is open (`FleetRepository.holdAlive`, counted only while the
    Watching notice is up; see `docs/ALERTS.md`). `webview_flutter` 4.14
    (`webview_flutter_android` 4.13, minSdk 24, Flutter's default: no change).
    Cleartext to `localhost`/`127.0.0.1` needs
    `res/xml/network_security_config.xml` (Android 9+ refuses it by default;
    unverified on a phone without it, added before the first release).
  - The Android plugin cancels every navigation a page starts and loads it
    again with `loadUrl` when the app allows it, so the entry page's refresh
    adds a history entry instead of replacing it. The screen counts the pages
    behind the one shown (`_behind`) and leaves on Back when there is none, so
    the entry page under the first page is never shown; one under a second
    listener's page (opened from the `Open` toast) is covered and skipped
    (`_skipEntry`). A page opened again (Retry, a connection back) starts its
    own history: Back leaves after it. A file (download) comes back as a
    second request for the same URL before any page starts, which is refused
    with a word (loading it again would loop); a double tap on one link before
    its page starts reads the same and gets the same word (no way to tell them
    apart through the plugin). `test/support/fake_webview.dart` models all of
    this; it is read from the plugin's code, not seen on a phone.
  - What the view loads is one pure rule, `webNavigation` (`web_navigation.dart`,
    `docs/ARCHITECTURE.md` "Network traffic"). The plugin never asks about a
    form POST or a frame, and sets `setSupportMultipleWindows(true)` with no
    public switch: a `window.open` is asked about like any navigation. Copy
    link copies the page's address on the machine (`WebPreview.machinePage`:
    the machine's port, never the phone's listener port or token); Retry and
    Open in browser ask for the listener again (`WebPreview.reopen`), which
    restarts one that stopped. A single-page app's title is read again
    `Dwell.titleSettle` after its route changes (frameworks set it after the
    route renders).
- **Made in this session** (`session_made.dart` in `data/acp`, the `Made` chip and
  sheet in `ui/features/agent_session`): the servers, pages, pictures, videos,
  documents and links a session made, found by scanning the transcript, so a link printed an hour ago
  is not lost with the chat. The scan is memoized per
  transcript item, per list and per folder. The rules are narrow because a wide
  scan was wrong: run over 6,000 recorded sessions, "every `localhost` URL and
  every `.html` name in commands and output" was right for about 6% of its rows
  (a `curl` probe of Milvus, the pages a `curl -o` downloaded, the files a
  `grep` named, a heredoc's own links). So a row needs the agent to have MADE
  or ANNOUNCED the thing:
  - Files, by extension (`made_files.dart`): pages (`.html`, `.htm`, `.xhtml`,
    `.svg`), pictures (`png jpg jpeg gif webp bmp`) and documents (`md markdown
    pdf docx xlsx pptx csv`; NOT `txt`, `json`, `log`, `yaml`, which a build
    prints and a project is configured with). A page: a completed edit's diff or path;
    a file a COMPLETED command writes (`>`, `>>`, `tee`, `-o`/`--output`, a `cp`/`mv`
    target, `open`; a denied, failed or cancelled one wrote nothing), with a leading
    `cd X` honoured; a path with a folder in the agent's own words, or a bare name
    right after a word of making ("created report.html"); a line a tool printed that
    says it saved a file ("Saved screenshot to out/a.png": the first 8 KB, a word of
    making and a path with a folder). A picture or document is the same, except that a
    document must be a NEW file (an edit of a README is not something the agent
    made), a diff never makes a picture, and naming one in words needs a word of
    making right before it (the chat names existing files all day): the verb sits in
    the last 4 words of the clause the path is in (after the last `.`, `,`, `;`,
    `:`, `!`, `?`, line break, `and`, `then` or `but`), so "I created the handler
    and then updated the README.md" lists nothing; `opened` and `output` are not
    verbs of making, `built` counts only directly before the path. A deleted or moved
    page leaves the list, also a patch that empties a file (how Codex deletes one). NOT a
    file only read, grepped, listed or downloaded; NOT command output; NOT the
    body of a heredoc; NOT a fenced code block; NOT a path with `$`, a drive
    letter or a URL; NOT `node_modules`, `.git` or system folders; NOT a
    relative name when no folder is known (an empty session folder counts as
    unknown: it would be taken against the login folder and open a decoy).
  - Videos (`mp4 mov webm mkv m4v`): the same rules as a picture (a command's `-o`
    target or a `cp`/`mv` target, a saved line, a path after a word of making), shown
    on the `Media` tab as a play glyph and the name. No thumbnail is read: that would
    be the file over the radio. Not audio, `avi` or `3gp`: not measured in the
    recorded sessions, so not guessed; add one when a session shows it.
  - Pictures a tool returned (`_shots`): a finished `execute`, `edit`, `move` or
    `other` call whose result holds an image with data (a browser screenshot has no
    file and no name). NOT what a `read`, `search`, `fetch` or `think` call returned: of
    2,468 image results in the recorded sessions 1,813 were `read`, the agent looking
    at an image, 646 came from an `eval` tool and 9 from `write` (regex counts over
    11,671 omp logs on a laptop, 2026-11-15: not the Dart scanner, not a phone). At most 6 per
    call. The row holds the block, not a path, so it opens in the chat's viewer
    (`showContentImage`, the single picture: it never swipes with the file pictures) and a
    `MadeHistory` never keeps it (`MadeFold.history` leaves it out before the cap, so memory,
    disk and the cap agree; the row is read again with the log). A picture with no data is
    left out: the chat shows it as a reference line.
  - Links (`MadeKind.link`): every address the agent wrote in its own words, outside
    a code block (`_sayLinks`), newest first, one row per address; the person asked
    "web link ?" and "wandb link ?" again and again (about 40 such asks in 569
    recorded sessions on one machine, 2026-11-24), and agents announced a
    tailnet or LAN address 186 times in 31 sessions against 37 for localhost, so
    the earlier rule (only a GitHub item the agent made, "NOT any other host") hid what
    was asked for. A GitHub pull request, issue, release or CI run is named by what
    it is (`PR #93 <title>`, `Release v0.1.51`, from `_ghLink`), the title from
    `gh pr create` / `gh issue create` (`_ghLinks`; a global `-R o/r` before the
    subcommand is skipped); a markdown link is called by its label, with its host
    under it; any other address by its host, port and path (the port is part of
    the name: two dashboards of one machine differ by it), nothing under it. Not a
    row: loopback in any spelling (`127.x`, `*.localhost`, `[::1]`, `0.0.0.0`: the
    phone's browser would open its OWN, a dead end, and an address of the machine
    that can be shown is a server row), a name without a dot, a placeholder
    (`example.com`, `*.test`, `*.invalid`, the SVG namespace), a template
    (`{id}`, `$name`), an address longer than 2,000 characters. Credentials and the
    fragment are dropped, the query kept. NOT `gh pr view` or `gh release list`
    output (what is already there) and NOT `git push`'s "Create a pull request" line (an
    offer): only what the agent SAID or `gh` made. A link is said, not made: it is
    not counted by `madeCountOf`, so `Made N` and "N items made" stay true. A row
    opens in herdr (`_openMade`): the machine's own address through its SSH
    connection (`WebPreview.ownHostLink`), any other `https` address as a website
    (`openWebsite`), and a sign-in or plain `http` through the link sheet.
  - A file the agent says it LEFT alone ("I left /tmp/old_build.html alone",
    "untouched", "not", "never", "without" in the 8 words before the path, looking back over
    a `:` or a line break so a list "Files I did not touch:" works) is named, not made: a
    page with a folder in it counted without a verb and was a row. A verb of making right
    before the path wins ("not the CSS, I wrote docs/a.html"). Heuristic: a sentence it
    misreads loses a row, never invents one.
  - Not handled: `local://` documents (omp's own artifact folder for a session). The
    phone has no path for them and the agent's folder is not in the transcript, so a
    row would be a dead end; 74 such writes in 49 recorded sessions (the same laptop regex count).
  - Servers: a loopback link in the agent's own words (path kept: one row per
    page the agent named, newest 5 per port, `madeServerPathsCap`: with one row
    per port, a table of a dashboard and its four tabs showed only the last tab;
    a bare `localhost:5173`, `127.0.0.1:5173`, `0.0.0.0:5173` or `[::1]:5173`
    counts, but only as the origin, and not when the same message links to a path
    of that port, and not when a `/`, `@`, `:`, `.` or `-` comes right before it:
    a tunnel `-L 9100:127.0.0.1:9101` or a database URL is not a server), or a
    BANNER line a launched command printed in
    its first 8 KB, origin only: a labelled address at the start of the line
    (`Local: http://...`, `Network:`, `Local URL:`) or a launch phrase
    (`Uvicorn running on`, `Serving HTTP on`; `listening on` only from a command
    that looks like a launch). Read while the command still runs (a server never
    finishes) but not after it failed or was cancelled. NOT a test run
    (`pytest`, `jest`, `vitest run`, `go test`, `cargo test`, `flutter test`,
    `npm test`: they start servers of their own), NOT the output of a probe (`curl`, `cat`, `rg`, `git`,
    `ssh`, `docker exec`, ...) and NOT a command's own text. Only `localhost`,
    `127.0.0.1`, `::1`, `0.0.0.0` and `::` count (`isPreviewHost`): another
    `127.x`, `*.localhost` or `*.local` name is resolved by the machine, so the
    address shown and the host dialed could differ. A port outside 1-65535, and
    credentials in the link, are dropped.
  - A server is `Running` only while a background task that is RUNNING and
    whose command names its port exists, `Stopped` when only ended or paused
    ones do, else unknown (`Status unknown`, and `mentioned 4m ago` when the
    transcript has a time). A saved copy or a link that is down says unknown for
    all: nothing in it is known to run now.
  - **An app** is the row of a port (`madeAppsOf`): the pages the agent named on
    it are chips under the row, and a tap opens its root page when the agent named
    it, else the newest page named. Its name is what started it, never words a
    model wrote: the command of a background task that names the port, else the
    command the transcript launched it with (`MadeAsset.launch`, `launchLabelOf`:
    no `cd`, wrapper, `VAR=x` or redirect, the program's folder dropped, 60
    characters), else `App on port N`. A launch comes from a banner's command or
    from a launch command's `--port N`, `-p N`, `http.server N` or `PORT=N`; it
    makes NO row by itself (a command is not proof that a server came up). The
    `Made N` chip and the tab count apps, not their pages (`madeCountOf`). The launch is
    kept with the row, so `madeScanVersion` is 2 (3 since videos, links and returned pictures, 4 since every link the agent said). A link or a bare `localhost:port`
    quoted in the agent's own words (a chat about this very sheet) still makes a
    row: the scan cannot tell a quote from an announcement.
  - A port that is not a web server (SSH, Docker, MySQL, PostgreSQL, Redis,
    Elasticsearch, Memcached, MongoDB; `sensitiveServiceOf`) is listed dimmed
    with its name and is not opened from the list: an agent, steered by text it
    read, could name one, and a tap would forward the phone's browser to it. The
    link sheet, where the whole address is on screen, still opens it.
  - Cost: text is capped, a token is split by delimiters and then tested (a
    lazy regex with a lookahead took 30 s on a 64 KB unbroken run), at most 40
    mentions per item and 150 rows per kind and session (a flood of screenshots
    cannot push a server out); a command's scan is memoized by
    its input, which a streaming patch keeps. The chip and sheet compare what
    the rows SHOW (`sameMadeAssets`), not the list, because a streaming tool
    replaces the transcript list on every chunk.
  - **A long observed chat.** The phone opens an observed session with the last
    192 KB of its log, so what was made earlier was not in the transcript (a 6.8 MB
    session showed `Made 1` of 10 things). `MadeHistory` is what the earlier part
    made: the sheet, when opened, reads `[last read, where the shown part
    starts)` with `follow --to N --digest` (the host drops the model's thinking,
    cuts strings to 8 KB and skips `custom`/`model_usage` entries: 0.70 MB against
    0.99 MB zipped for that log, measured on a laptop, not a phone), maps it with
    the same mapper and scanner (no second implementation to drift), and keeps
    the rows in `DiskCache` per machine and log (`madeKey`), so the next visit
    has them at once and reads only what is new. `MadeReach` says whether the
    rows are all of them: the chip says `Made 9+` and the sheet `Only the end of
    this chat has been read` until then. The shown part is read on top of the
    history, so a file made earlier and deleted later is gone; reading some lines
    twice (a wider tail overlaps the history) changes nothing, because the last
    event of a row wins. Rules changed in the scanner bump `madeScanVersion`:
    older kept rows are read again. A kept history is trusted while the log is the
    same file (omp names logs with a time and an id); a log that starts over is
    dropped. UNVERIFIED on a phone: the cost of the pass over a radio. Agent
    sessions through a keeper have the same hole (the keeper trims old turns and
    a trimmed call loses its output and diffs): not covered. A call whose line
    is in one stretch and its result in the next (the shown part's start, a
    resume point) is not scanned: its mapper starts without it. A read stops when
    nobody holds the session (the next open reads again from the kept history).
  - A message that is still streaming is read once it has settled. UNVERIFIED:
    after a `session/load` replay the last message may stay live until the next
    item (`withSetup` does not settle it), so a link in it shows late.
  - The sheet freezes its rows while it is open (a bottom sheet grows upward, so
    a row added anywhere moves the others) and its height too: the switch is
    pinned above a scroll area that is as tall as the tallest tab's first batch,
    at most 60% of the screen, for EVERY tab (estimated from the type scale: the
    tabs not open are not built; the cap is why an Apps tab of two rows sits
    in some empty space under a long Media tab), so changing tab or
    scrolling a long list never moves the switch
    from under the thumb. The tabs are the pages of a `PageView`: a swipe sideways
    goes to the next kind and the switch follows (`_paged`), a tap on the switch
    slides the page (`_settling` keeps the pages passed on the way from being
    taken as choices), and only the page in view is built (a neighbour's picture
    grid would read up to 2 MiB per tile over the radio). A tap says `Opening X…`
    (not for a picture: the toast would stand over the viewer for its 3 s), a
    second tap on a row that is opening says `Still opening X…`, one open per row
    at a time. A row opens OVER the sheet, which stays on the stack: Back lands on
    the list, on the same tab and scroll position, not on the board (the sheet
    used to close on every tap, so a person could not look at the next item).
    An error is a toast over the sheet. A picture opens in the viewer with the
    sheet's other pictures (in its order, those the grid found gone left out) to
    swipe to.
  - The sheet: the app's one switch (`Segmented`, docs/DESIGN.md "Components")
    leads it with the kinds present (`Apps`, `Pages 17`, `Media 13`, `Links 3`,
    `Docs 8`, a live dot before Apps while one runs), only when two or more
    kinds exist, the choice remembered per session; the default is the newest
    non-app kind. Pictures are a lazy grid of real thumbnails (`PhotoThumbs`, the
    folder grid's cache; with the helper each is the machine's own 256 px
    thumbnail, without it a file over 2 MB shows its size): only the tiles at the
    viewport and a row beyond ask the machine for their stat and picture (each is
    a few tens of KB from the helper, up to 2 MiB over SFTP), and the crossed-out picture is for a file the
    machine says is not there; a stat that failed (link down, a timeout) is a
    neutral tile that asks again on a tap, never cached as gone. The rest are rows; at most
    60 rows / 24 tiles built, `N more` for the rest. How it got here: a stand-in
    of 40 items showed one list buries the pictures below the first screen; a
    Segmented control with a white thumb, underline tabs and board chips were
    each tried in the sheet and rejected (a third look, a style the app does not
    have, and "reads as a filter, in the middle"); the (since removed) tab
    bar's capsule on a borderless tinted pill read as tabs and as the app, so `Segmented` was rebuilt on it.
- **Keys are not a send.** `PaneViewModel.sendKeys` never sets `sending` (a
  tapped hotkey must not disable the key row) and keeps calls in order; only
  `sendLine` is a tracked send.
  - Ctrl/Alt are one-shot latches (`StickyModifiers`, `key_modifiers.dart`):
    `ModifierTypingFormatter` turns the next typed character into a chord and
    keeps it out of the field.
  - herdr's key names have no home/end/pgup/pgdn/delete (`parse_key_combo`);
    `pane.send_text` is the raw route for those.
  - `pane.send_input` brackets text when the pane asks, so a newline in the
    composer does not submit.
- **Command palette** (`SlashCatalog`, `CommandSource`, `CommandPaletteModel`,
  `CommandPalette`): one palette for the pane's composer and the chat's.
  - Shown only for a lone `/word` (or Codex's `$word`) in an agent's composer.
    A pane reads the catalog (`CatalogCommandSource`), loaded on the first
    trigger (not at pane open) and re-read after 2 minutes; a chat takes the
    session's commands (`SessionCommandSource`): an ACP session's advertised
    list, an observed session's catalog plus the skills its log listed (Claude's
    `skill_listing` attachment: plugin and bundled skills have no folder, so a
    pane, which has no log open, lacks them: accepted). Hidden in the compact
    (landscape + keyboard) layout of the pane.
  - Codex skills are `$name`, found in `.agents/skills` of the folder and the
    ones above it (6 levels, not the home), `~/.agents/skills` and
    `~/.codex/skills`. Pins and usage remember a skill as `$name`, so it never
    collides with `/name`.
  - Discovery reads through the file backend (`fs`, SFTP without the helper), best effort, never throws.
  - The built-in tables are hand-written per herdr agent label and WILL drift
    from the agents: they only fill the composer, the agent decides on send.
    Add agents to `builtInSlashCommands` and to `SlashCatalog._project/_user`
    (folders) only after checking the agent's own docs.
  - Usage and pins live in `SlashUsage` (`slashUsage.v1` prefs, 40 per agent,
    keyed by lower-case agent label): a bare `/` lists pinned, then the 5 most
    recent, then the catalog, and names the catalog lacks still complete, so an
    agent with no table (omp, pi, ...) still gets a palette.
  - A picked command shows what it takes after it in the field
    (`CommandHintController`: ghost text after `/review `, from the hint the
    agent advertised; not in the text, so never sent; gone with the first
    character; nothing is made up for a command with no hint).
  - A send whose first word is a `/command` the agent does not list is held
    once (`UnknownCommandGuard`, `CommandPaletteModel.unknownCommand`): a typo
    would go to the model as a message and cost a turn. It says nothing when
    the list has not arrived (no table: omp over a pane, a list still loading),
    for `$word` (a sentence like `$PATH is wrong`), for a path, for a word the
    person sent or pinned before, and for `clear new help exit quit`, which
    every terminal takes and the tables often lack. "Send as message" sends
    it as typed, once. Why no auto-send of a command that "takes no input":
    the tables cannot say it. In the captured tables `input` is absent both for
    `logout` (Codex) and for skills that take arguments (Claude's
    `deep-research`, `ars-full`), so a tap that sent it could sign the person out
    or run a skill with nothing; a pick fills the field and the send stays the
    person's own act.

## Files, photos and attach

### Attaching to an agent in a terminal

The attach flow needs only an `AttachTarget` (key, machine, folder, what the
agent takes, `AttachMode`): a chat session is one, and so is a pane
(`PaneAttachTarget`). `blocks` (ACP) sends content blocks; `paths` (an agent in
a terminal, in the chat view or the pane view) uploads the file to the host
inbox and types its path, as a person would.

- A picture is downscaled and stripped of EXIF like for ACP, uploaded as a small
  JPEG and pasted by its absolute path alone (`TerminalPrompt.pastes`): Claude
  Code and Codex turn a pasted image path into `[Image #N]` (captured, Claude
  Code 2.1.296 and Codex 0.153.4). The message's line follows after `pasteSettle`:
  sent at once, Claude Code submits it before the image has attached and the
  message goes without the picture (100 ms and up works; 250 ms kept).
- A file is typed as an `@` mention: `@relative/path` inside the folder,
  `@/absolute/path` outside it (every phone file lands in
  `~/.herdr-mobile/inbox`). Captured with Claude Code: `@path` is attached with
  no permission prompt, inside or outside the folder; a bare absolute path is
  NOT attached (it answers from memory), and Claude's own Read of an inbox path
  prompts. A name with whitespace is `@"a b/c.txt"` (unverified in Claude Code).
  A name with a control character or a `"` cannot be quoted: the message is
  refused with the reason (`terminalAttachmentRefusal`), chips kept.
- A pane that stopped being an agent keeps its chips and refuses to send them
  (nothing typed into a shell, said in a toast); the paperclip is gone.
- Every agent label gets `paths`, but only Claude Code and Codex were captured;
  another agent receives the picture's path as plain text.
- A failure after the paste leaves the picture in the agent's input: the failure
  text says so, nothing tries to clear it (no key clears an input line in every
  agent).
- The chat shows the sent picture from the agent's log: both agents write the
  placeholder into the user message; `withImageMarkers` adds `[image]` where
  none is written, so a message with a picture is never empty. (A Claude picture
  with a fetchable ref is a block instead, see "Observed Claude Code and Codex".)

### Files come over the helper, never a shell

- File access goes through the transport isolate
  (`statFile/listDirectory/readFile/realPath`) over a `RemoteFileBackend`:
  `HostFiles` (`app/lib/data/host/host_files.dart`: the helper's read-only `fs`
  service, one request and one answer per call, reads that carry
  `if_match:{size,mtime_ms}` and so fail with `changed` instead of mixing two
  versions of a file, a real `watch`) when the host has `fs`, else `SftpFiles`
  (SFTP, on a host without the helper). The choice is made per call from the
  machine's one link. Reads are clamped to 8 MB per call by the app
  (`remoteReadCap`; the host's own cap is 64 MiB); a larger file is read in
  pieces (`readAll`, which the photo viewer calls with 2 MB pieces up to 40 MB,
  progress and a `ReadCancel`); bytes cross the isolate as
  `TransferableTypedData`.
- A host that has neither the helper nor the sftp subsystem is reported as
  `unsupported` after a short handshake timeout.
- A remote path reaches a shell only as a validated, single-quoted word: the
  socket path (`bridge_command.dart`) and the sign-in terminal's `cd`
  (`session_launcher.dart`). Each is injection-tested. Everything else, file
  paths included, is a field of a message to the helper, which validates it
  (tested in Rust).
- File screens are pushed BEFORE the host is asked (never `await` a file call
  ahead of a `push`), one `FileBrowserSession` per walk owns the stack (a
  breadcrumb pops, it never pushes) and the shared options, the viewer waits
  for the host's change event (`fs.watch`; a `stat` every 15 s over SFTP) only
  while it is the screen in front, and thumbnails load at most 3 at a
  time (an `fs.thumb` from the helper; over SFTP a read, of files up to 512 KB
  in rows and 2 MB in the grid); Search is `fs.search` with a bounded SFTP walk
  as the fallback (`file_walk_search.dart`); see `docs/screens/files.md`.

### Upload

Sending a phone file TO the host is the helper's `transfer` service
(`host_transfer.dart`; without the helper there are no uploads). The phone asks
the host to `reserve` a path (`HerdrTransport.reserveInboxFile`): the host
builds `~/.herdr-mobile/inbox/<12 hex of sha1(key)>/<UTC time>-<safe name>`
itself, so the target never comes from a name the phone or agent supplied (the
rules and their tests are in `rust/crates/host/src/svc/transfer.rs`). The
transport isolate then computes the file's sha256 and streams it with
`transfer.put`: only paths and counters (every 100 ms) cross to the UI, the
write is a bulk stream on the shared link (so a permission answer is never
queued behind it), 200 MB cap in the app (2 GiB on the host), 2 at a time. It
**resumes**: the host keeps `<path>.part` and says how many bytes it has
(`have`) when the same size and sha256 are asked for again, and a mismatch at
the end deletes it and fails with `changed` rather than leave a wrong file.
Once a day the app asks for a sweep (`HerdrTransport.sweepInbox`). See
`docs/AGENT_SESSIONS.md` "Sending a phone file to the host".

### One photo viewer

`ui/features/photos/`, `docs/screens/photos.md`. Every picture (file,
chat, attachment chip, folder grid) opens through
`openPhotoViewer`/`photoViewerRoute`; never add a second image screen. Its
gestures are springs that start from the live value and stop when a finger
lands (no timed tweens, no `InteractiveViewer`); the arithmetic lives in
`photo_math.dart` with pure tests. Decode to ~1.5x the screen first and sharpen
on zoom; hold only the open photo and its neighbours.

### One disk cache

`data/services/disk_cache.dart`, `DiskCache.shared`: the only cache of fetched
bytes on disk (named for bytes, not pictures: a file viewer can use it later,
see below), shared by the photo viewer (whole files up to 12 MB), both
folder thumbnail loaders (one thumbnail per file under the same `t:` key: the
helper's 256 px JPEG q70 kept as it came, or, for a file read over SFTP, a 240 px
JPEG q80 or PNG when the source may be see-through) and the chat pictures
of terminal-log sessions (`l:` keeper, `o:` omp). Hard cap 192 MB, trimmed to
160 MB, least recently used first (recency is the file's modified time, so a
restart keeps the order); Settings > Storage shows the size (`Cache · 38 MB`)
and clears it (`Clear cache`; its subtitle says what is in it, so it stays true
when a new kind is added, and the label does not claim files before there are
any). A new kind of entry adds a key prefix and a key helper on `DiskCache` and
shares the one cap; `diskCacheEntryLimit` (12 MB, also the picture decode, viewer preload and log picture bound) is the one limit to revisit.
Rules: a key holds what identifies the bytes (machine id, path, size, mtime, or
a content hash), so a changed file is a miss and never served stale; an
empty `RemoteFiles.machineId` means no cache; a cache failure is silent and
the app goes to the network; **nothing is ever fetched on the cache's behalf**,
it keeps only what the person already asked to see. The listing's mtime has
one-second resolution: a file rewritten within the same second to the same size
is served from the cache until it changes again (accepted: the listing is the
only free revalidation). Not measured on a phone: disk latency, and jank while
a thumbnail is encoded in the isolate.

### Files taken to the phone: staging, not the cache

`data/services/remote_file_staging.dart`, `FileCopyModel`
(`ui/features/files/`). A video is played, and any file is shared or saved, from
a copy on the phone: the player and the share sheet open files by path, and a
video is far past the `DiskCache` (12 MB an entry, 192 MB in all, bytes under a
key). So the copy goes to `remote_files/` in the temporary directory, in 2 MB
reads (memory stays flat, a read is one round trip), to a `.part` file that
is renamed when whole. One file at a time: starting another removes the rest; the
last stays, because an app that was handed it may still be reading it. A copy of
the same file (machine, path, size, mtime) is reused, so Save to gallery after
playing does not read it again. A video up to `videoAutoCopyLimit` (24 MB) starts
copying when opened; a bigger one waits for a tap, because a long copy over the
radio is the person's to start. Not measured on a phone: copy speed over a mobile
link, the player's codecs (Android decides: `mkv` and `avi` may be refused, which
the card says and offers the share sheet for), and playback while the app is in
the background (it pauses). Saving into the Downloads folder would need native
MediaStore code, which this app has none of: the share sheet is the way out.

### One attach sheet

`ui/features/attach/`, `docs/screens/attach.md`.

- It is the app's one sheet with `fill: true` (`SheetRoute`, `SheetFrame`):
  the content is laid out once at full height and moved with a paint offset
  (`SheetPosition`), so never size a tab from the screen, keep a tab's end
  clear with `SheetScope.bottomClearance`, top-align its empty states and use
  `SheetScroll` for its scroll view.
- Selection lives in ONE `AttachTray` shared by the tabs; tiles listen to it
  themselves (no per-tile notifier, no grid rebuild per pick).
- Nothing asks the system for the photo permission except the tap on the
  Gallery panel, nothing queries the library in the background, and the
  gallery's thumbnails go through `ThumbCache` (LRU, evictions evict the
  decoded bitmap).
- A phone file is streamed to the host inbox with `transfer.put`
  (`HerdrTransport.uploadFile`), never read whole into memory.

## Board, prompts and actions

- **One-tap answers show what they approve.** `PromptInfo.subject` is the
  command (or path) the agent asks about: mono on the card, in full in the
  sheet. The confirm gate (`command_risk.dart`) reads only the subject, the
  question, the row above it and the option, never scrollback, and names its
  reason on the chip (`Hold to send · pushes to a remote`): a risky answer is
  HELD (`HoldToConfirm`), a tap only shows the hint. Standing grants ("don't
  ask again", "always allow") always need the hold. The semantic tap
  (TalkBack) keeps a two-step prime-then-send path. It is a hint with gaps,
  never the only safeguard: the command stays visible. A menu with no command
  block (pointer, radio, a question with nothing indented under it) takes the
  row above its question as the subject only when that row is what flagged the
  question: any other row may be scrollback (a tab title, a log line) and
  would put noise on every card and change its digest as it scrolls. A block
  that runs to the top of the 12-row window may go on above it, so it counts
  as cut (`long command, check it all`). The reasons are not in the digest, so
  the recheck before a send also refuses an answer that became gated since the
  chip was drawn, and an observed prompt's dock gets the detector's reason as
  `PermissionOption.gate`.
- **Prompt fixtures are captured, not written.** `tool/capture-prompt.sh`
  saves a real screen under `app/test/fixtures/prompts/<agent>/`;
  `UPDATE_EXPECTED=1 flutter test test/prompt_corpus_test.dart` writes the
  `.expected`, which you read against the screen. Agents change their prompts
  weekly; a fixture per layout is how a detector change stays honest.
- **Batch actions** (`BoardSelection`, `batch_actions.dart`,
  `batch_actions_sheet.dart`). Selection state is a small notifier only the
  rows and the two bars listen to; it is not restored after a restart. A
  blocked terminal agent is never typed into unless `Send anyway` is on (off by
  default); a blocked agent session never. The confirm sheet is built from
  live data and keeps updating while open.
- **Launch and stay.** `Start` pops back to the opener with a toast;
  `Start and open` replaces the form. A `Duplicate` prefill (`SessionPrefill`)
  persists nothing until Start.
- **The only workspace the phone starts is the sign-in terminal** (`SessionLauncher`,
  used by `auth_panel.dart`): a new herdr workspace in the agent's folder, a plain
  shell. The phone has no form for starting bare terminal workspaces any more (see
  `docs/screens/board.md` "Starting and duplicating"). Named herdr sessions (separate
  server namespaces) cannot be created through the socket API. It works on every
  herdr version (no `agent.start` dependency); older servers answer unknown
  methods with `HerdrUnsupportedException`.
- **Deep links.** `DeepLinks` (`ui/support/deep_link.dart`) must be registered
  before the `MaterialApp` builds and it handles every pushed route:
  `herdr://agent/<machine>/<pane>`, `herdr://session/<machine>/<keeper>`,
  `herdr://agents`. It goes back with `maybePop` one route at a time, never
  `popUntil`, so a screen's `PopScope` guard is respected, and opens Machines
  or Settings over home through `HomePages` (`ui/shell/home_pages.dart`),
  never a second copy of one already in front.

## Agent sessions (ACP)

### Two session types

Terminal sessions are herdr panes (screen-scraped prompts). Agent sessions
speak ACP and are the phone-first path; omp is the first route (Claude Code,
Codex and pi have unit coverage only, see `docs/AGENT_SESSIONS.md`, which holds
the design, the routes and the keeper).

Layers:

- `data/acp/` is pure Dart (client, models, reducer; `LiveText` only borrows
  `Listenable` from `flutter/foundation`).
- The keeper (`herdr-host`, a Rust binary on the host, installed once per host
  through `keeperInstallCommand`, then reached as a service of `herdr-host
  serve`) owns the agent process so it survives SSH drops.
- `SshAgentHost` calls and streams the `keeper` service over the machine's ONE
  host link (`HerdrTransport.hostCall` / `openHostStream`, on the one SSH
  connection, never a second connection); the link installs the helper when
  the host does not have it.
- `AgentSessionRepository` / `AcpAgentSession` are what screens read through
  the `AgentSessionView` / `AgentSessions` interfaces.

Rules:

- Read lines with `splitLines`, never `await for` a channel.
- The app implements `AcpClientHandler` and nothing may allow a permission
  silently, by default or on a timeout (`AcpAgentSession` answers only through
  `answerPermission`/`answerQuestion`, and cancel/end/dispose answer
  `cancelled`).
- A session detaches 90 s after the app is backgrounded (the keeper keeps the
  agent alive) and the repository's list timer runs only while the board
  is visible (not under a pushed page).
- The permission card always shows the command and gates standing grants with
  a hold (`command_risk.dart`).
- `SshTransport` pings only an idle link (25 s in the foreground, 330 s in the
  background profile, 10-15 s timeout) and the mux heartbeats every 8 s (300 s
  in the background, skipped while a real answer came within the interval), so a dead link ends every channel within ~35 s in the
  foreground; a refused channel (sshd `MaxSessions`) fails that channel only,
  never the connection.

### Permission safety

`ui/features/agent_session/`. Every string the person sees or the risk rules
read passes `visibleText()`; a long or overflowing command needs `Read all` or
a hold; a new request ignores taps for 450 ms; nothing is cut silently; links
in agent text show their full URL first. The session list comes from ONE short
`list` per machine (30 s while the board is visible); at most 4 sessions per
machine hold an attach stream (waiting ones first, a screen that is open always
wins). The cap dates from when each attach was an exec channel against sshd's
`MaxSessions` (default 10); it was kept because a stream on the one link is a
thread on the host and a share of the radio, and the link holds 64 streams for
everything (`limits.max_streams`). Whether 4 is still the right number is not
measured.

### Streaming transcript

`ui/features/agent_session/`, `docs/screens/session.md`.

- The message that is arriving is the ONE live row (`LiveMessageRow`): a chunk
  appends to its `LiveText` in place and rebuilds that row alone; the
  transcript list is planned again (`TranscriptPlan`, from the first changed
  item) only when `state.items` is a new list.
- Never read the text of a live message through `blocks` per frame (it joins),
  never put a per-chunk `setState` on the transcript view, and keep the settled
  rows pixel-identical to the live row (same widgets, `mdBlockGap`): ending a
  message must not move anything.
- Pacing is `RevealPacer` driven by a `Ticker` that exists only while text is
  held back; it snaps (shows everything, no animation) when the message ends,
  the app resumes, a finger goes down on the transcript, the backlog passes
  8 KB, Smooth text (`AppSettings.smoothText`, Settings > Look, on by
  default) is off, or the transcript is hidden; text already there when the
  row first shows is history and is not paced; reduced motion reveals whole
  lines. No fade, no caret, no looping animation.
- The view never moves under a finger and never animates its follow; away from
  the end the chevron becomes `N new` (rows finished since the reader left).
- The transcript is a list of turns (`TranscriptPlan` plans from the first TURN
  that changed; a finished turn folds its log to one line, the answer, the
  Changed card and the exceptions stay; the turn that runs shows its log open;
  see `docs/screens/session.md` "Turns"): the toggles live with the view, the newer
  slivers start at a row found again BY KEY after every plan (an index would
  shift the content when rows come or go above), and a message that was the
  answer and becomes narration changes colour only.
- `StatusLine` (`Running flutter test · 12s`, `Quiet for 2m`) is the only
  liveness indicator and keeps its line when empty so a turn ending slides
  nothing.

### Opening a thread is instant, and a saved copy is never live

- A finger going down on a session row starts the attach (`PreconnectTap` ->
  `AgentSessions.preconnect` -> `AcpAgentSession.warm`; never in the
  background, never past the 4 channels per machine, never on hover).
- The last window of a session's `session/update` lines is kept in private
  **cache files** (`FileTranscriptCache`,
  `data/services/transcript_cache.dart`: versioned, 1 MiB per session and
  5 MiB in all, written atomically in a worker isolate, debounced, at turn end
  / screen release / background, never per chunk, never in prefs) and folded
  by the replay's own reducer (`applyUpdateParams`) into a held state shown
  while the real attach runs (`cachedAsOf`, link strip `Updating…`).
- Requests are not in a log: a saved copy has none, `PromptDock` shows none
  and `answerPermission`/`answerQuestion` ignore everything while `cachedAsOf`
  is set. Do not add anything that answers from a saved copy, and do not
  attach a finished-unseen session to warm it (the keeper clears `unseen_done`
  on load for every device; read its copy instead).

### Opening a terminal pane is instant, and a saved copy is never live

`data/repositories/pane_tails.dart` (`PaneTails`, owned by `PanePreviews`:
`previews.tails`), `PaneViewModel`, `AgentsScreen._warmNeedsYou`.

- **The first frame has text.** Every successful 300-row tail read is kept (one
  per pane, at most 8 panes and 1 MiB in all, least recently read out first;
  dropped when its machine is removed or its pane is gone). A pane opens on its
  kept tail, else on the board card's rows (`PanePreviews.known`, the agent's
  own input box taken off), as `PaneViewModel.isSaved`: dimmed and
  `stale · 12s` (`LiveEdge`) until the screen's first read lands. A kept tail
  goes through `ScrollbackHistory` like any read, so a first read that finds
  the same rows moves nothing; a card's rows are not rows of the window and are
  dropped when the read lands. The answer dock reads the live preview, never
  this text; its chips keep the tap guard and the recheck before a send.
- **A finger going down starts the read.** `PreconnectTap` on a board card or
  row -> `PaneTails.warm`: 40 ms after the press (a scroll leaves the touch
  slop sooner and lets go: nothing is sent) one tail read, never in the
  background, never for a pane read in the last 5 s, at most 2 in flight per
  machine. The screen's first read joins a read on its way (or one that landed
  under 300 ms ago): one read per open. A sent read cannot be recalled; its
  answer is kept either way.
- **The board warms the likeliest taps.** While the Agents board is in front
  and the app is too, the first two blocked agents' tails are read when they
  start to wait, when their question changes and when the kept tail is 30 s
  old; at most one read in flight per machine for this, one per pane per
  10 s, never for an agent that is not blocked, and none once the board is
  covered or the app leaves (the 15 s timer goes with it). Modelled in
  `autoresearch.sh` (`warm_*`, `open_*`, virtual time; no phone baseline is
  recorded yet): two waiting agents cost 2.7 reads and +0.5 KB per minute
  (+0.1% of the board's foreground KB), and nothing in the background or with
  the board covered. Worst case is one read per waiting agent per 10 s.
- Do not paint a kept tail without the saved mark, answer from it, or keep it
  across a machine removal.

### The board gets its chats ready

`data/repositories/chat_preload.dart` (`ChatPreload`, provided next to the
sessions), `AgentsScreen._preloadChats`, `AgentSessions.preconnect` and
`ObservedSessions.preconnect` (`untilCancelled`). Tests:
`test/ui/board_preload_test.dart`, `open_no_shift_test.dart`,
`board_preload_shots_test.dart` (`PRELOAD_SHOTS=1`).

- **What the person sees.** Opening the board leaves its chats ready: a tap
  shows the messages on the first frame, no `Connecting…`, no rows loading in.
  A chat that is held is live, so it needs no `saved` word; if its link drops
  while the board is open the strip comes back as it always did. A saved copy
  never answers a permission.
- **What it holds.** While the board is in front *and* the app is in the
  foreground, the chats of the first 6 agents in the board's order (needs you,
  working, to review, idle newest first), at most 3 on one machine so a channel
  stays free for the tapped agent (a host gives four per SSH connection,
  shared with the mux and SFTP), at most 3 of agents that are working
  (`maxWorking`: their lines stream while the chat is held, see the cost
  below), and 2 on a link whose active interfaces are
  cellular only (`NetworkMonitor.current.signature`: `mobile` without `wifi`
  or `ethernet`; a metered hotspot reads as Wi-Fi: not detected). The holds are
  the finger's two (an agent session's attach, an observed chat's log follow)
  without the 6 s timer: the controller owns them. Not held: a machine that is
  not live, an ended or failed session, a stale pane, a pane that opens as its
  terminal or whose agent has no log (those keep the 0.1.72 tail warm), and an
  agent session that finished a turn nobody saw (attaching it clears the
  keeper's "to review" for every device; its saved copy is read instead, under
  the overlaid `Updating…`).
- **When it lets go.** At once when the app leaves the front (the sessions'
  own background profile takes over: 0 starts and 0 reads in the background);
  `coverGrace` (6 s, the finger hold's TTL) after the board is covered, so
  opening a chat, going back and opening the next one finds the first one hot;
  at once for the chats that fall out of the first 6 when the order changes.
  Nothing starts while the board is covered. A session the preload attached is
  replayed fully into memory; letting go of the last hold keeps that replay as
  the saved transcript copy (`AcpAgentSession.cool` asks the cache, the same as
  leaving a screen does). Why: a chat the board warmed and the person never
  opened would lose its replay and open blank the next cold time, then flush.
  Bounded by the copy's own limits (1 MB per session, 5 MB in all).
- **Why it is not the saved copy's job.** The saved copy answers "something to
  read", the preload answers "the same thing the keeper has": a hot session
  opens with its replay done, so the screen has no `Updating…` to show and
  nothing to replace.
- **The cost, modelled (desktop, virtual time and the real host helper, no
  phone; headers of `autoresearch.sh` / `autoresearch-open.sh`, `preload_*`).**
  Each held chat is one stream. Cold, measured: an observed chat's follow
  (tail capped at 192 KB, deflated by the zctx stream) was 32 KB on the bench's
  837 KB omp log, where the helper sent an 80 KB tail; an agent session's
  attach replay was 167 KB without a saved copy and 1.1 KB with one. Worst
  case for 6 chats on this workload: 192 KB (6 observed), about 1 MB (6
  sessions, no copy), 7 KB (6 sessions, copies). Steady: an idle chat or one
  that waits on the person sends nothing; a working chat sends its lines, per
  minute (from the recorded omp traces' pace, tiny prompts: a floor, not a
  busy session) 27 KB for an observed chat (617 wire bytes per log line, 3
  lines per tool call) and 128 KB for a session (255 bytes per update, which
  the fake agent plays in one burst: a floor too). On the bench fleet (9
  agents, 2 machines, 404 KB/min on the board in front) six held chats with
  four working would have cost +26.5% KB/min, over the 25% line, so
  `maxWorking` is 3: +19.9%. Held chats are 0 in the background and with the
  board covered, and `bg_*` do not move. A session the repository already holds
  attached (blocked ones, the 3 most recent) streams today and is not new
  cost. Unverified on a phone: the radio, the cellular detection and how the
  open feels are not measured.
- **No pull on the open path** (`open_no_shift_test.dart` records every row's
  position frame by frame). The causes found: the link strip took layout room
  above the transcript, so a short thread slid by its height (and a full one
  by half a pixel while `Collapse` ended) when `Connecting…` / `Updating…`
  came and went: what passes (connecting, updating, reconnecting) is now
  drawn over the transcript's top edge, folding open (`Collapse`), and takes
  no room; what stays (ended, failed, an error, a login) keeps its place
  above the transcript.
  Replayed or caught-up history never goes through `RevealPacer`/`LiveMessageRow`
  (only a message that streams in is paced; `_Reveal` runs only for a fold the
  person opened), and a replay over a saved copy replaces rows with the same
  keys without a row leaving or moving. Not fixed (outside this change): a
  Mermaid diagram that is laid out for the first time swaps its code block for
  the drawing a few ms later (`md_diagram_view.dart`), and an image whose size
  is not known reserves a placeholder.

### Background work

`data/acp/background/`, `background_strip.dart`, `background_sheet.dart`.
Stop ends the turn only; jobs are `BackgroundWork`
next to `AgentPhase`, never a new phase. Words come from `waitingOnBackground`,
derived once in the session. Stopping a job is a hold; omp has no stop key, so
its route is a message (`Ask omp to stop`; ids from logs are validated as
data). Claude/Codex declare `asyncTasks` in the keeper's `initialize`, never
`perTaskStopAffordance`.

### Agent traces are captured, not written

`tool/capture-trace.sh <omp|claude|codex|pi|all> [scenario ...]` runs a real
agent on a tiny turn in a scratch directory (stores redirected, permissions
answered by the driver, fixtures redacted; it costs a few cents per turn and
never overwrites without `--force`) and saves every JSON-RPC line with its time
under `app/test/fixtures/traces/<agent>/<scenario>.jsonl`. The live-slot
reducer test, the transcript plan test and the screen replay test
(`agent_session_live_test.dart`) replay them; `python3 tool/trace_cadence.py`
rewrites `CADENCE.md`, which `autoresearch-stream.sh` replays on the phone.

### `./autoresearch-stream.sh` measures streaming on a phone

Same adb rules and the same Tailscale route as `autoresearch-keyboard.sh`; the header
lists the environment: `STREAM_PROFILES`, `STREAM_KB`, `STREAM_ROWS`,
`STREAM_SMOOTH`, `STREAM_NO_BUILD`. It builds
`app/benchmark/stream_device_bench.dart` as a profile APK
(`...herdr_mobile.streambench`) and drives the REAL `AgentSessionScreen` over
`StreamBenchSession` (a fake session that copies `AcpAgentSession`'s data
path: reducer per chunk, one flush per frame, `FrameFlush`) with a 2000-row
transcript under a 20 KB answer arriving at the recorded cadence of omp, claude
and codex. Per case it logs, as `METRIC` lines, build/raster time per frame,
dropped frames, per-chunk cost, the lag between a character arriving and being
painted (`LagProbe` reads the `RenderParagraph`s of the Markdown blocks) and
the drift while following. The budget, on the phone in a profile build: per
chunk < 0.3 ms; per frame build p95 < 4 ms, raster p95 < 8 ms and no dropped
frames; lag <= 250 ms at p95. No phone baseline is recorded yet. Never quote a
desktop number for the phone.

### `benchmark/session_open_bench.dart` measures opening a chat

Real keeper (the `herdr-host` binary), sessions tiled from those traces, RTT 40/120 ms link
models, the real `AgentSessionScreen`: `flutter test
benchmark/session_open_bench.dart`. It prints where an open spends its time
(the replay bytes, then 4 round trips); those are desktop numbers, never quote
them for the phone.

### `benchmark/session_open_wire_bench_test.dart` measures what an open costs the link

`BENCH_OUT=/tmp/open.txt flutter test benchmark/session_open_wire_bench_test.dart`
(macOS or Linux, no python, about 20 s, no sshd). The real keeper and the real
`AcpAgentSession.acquire()` over a `keeper.attach` stream of the link; every byte
the keeper writes is counted before anything reads it. Per variant (`plain`,
`zip`) and scenario (`cold`: nothing on the phone; `copy`: a new session
object that holds the saved copy of an earlier open): `wire_kb`, `rtts` (the
depth of the chain of requests the open waits on; the link is already up, so a
stream costs no channel to open), `phone_cpu_ms` (main-thread CPU of this
machine, JIT, asserts on) and `open_<fast|mid|slow>_ms`, the modelled time on a
link: `rtts * RTT + wire * 8 / rate + phone_cpu_ms`. The links (40 ms / 30
Mbit, 120 / 10, 300 / 2) and `phone_cpu_ms` are assumptions, not a phone's
measurements: compare changes with them, never quote them. The variants are
`zip` (the stream opened as the app does, with `zctx`) and `plain` (without it,
which still deflates each frame of 512 B or more on its own: the difference is
what the shared zlib context saves). The figures this paragraph used to carry
(a 600-item chat: cold 1.5 MB / 4 round trips plain, 172 KB / 3 zipped; copy
172 KB zipped, 3 KB with `session/load` asked from the copy's last turn) were
measured with the python keeper, one exec channel per attach; they have not
been re-measured on the helper link (unverified): run the bench before quoting
any.

### Observed Claude Code and Codex

Each agent's chat is its own session log mapped to the ACP updates
(`app/lib/data/observed/`), its hand is the pane. Everything below was
captured on a real agent (Claude Code 2.1.293 / 2.1.295, Codex 0.153.4,
herdr 0.9.3; fixtures in `app/test/fixtures/claude_logs`, `codex_logs`,
`prompts/{claude,codex}`) and is what the mappers rely on. Agents change
weekly: when a layout moves, capture it again before changing a mapper.

**Finding the log.** herdr's `agent_session` exists only when its integration
is installed, and its hook fires on SessionStart only (a session that was running
when it was installed reports nothing until it is restarted or resumed).

- Claude: `~/.claude/projects/<cwd, every non-alphanumeric char as "-">/<sessionId>.jsonl`,
  made at the first prompt (not at start; `/clear` makes the new file at once).
  The folder uses the real path (`/private/tmp/...` on macOS). Without a report:
  `pane.process_info` names the process (`argv0` is `claude`, its `name` is the
  VERSION string, and the foreground list also holds MCP helpers) and
  `~/.claude/sessions/<pid>.json` names its session (updated by `/clear`;
  verified on a live session). The `session_id` field with an underscore inside a
  log is stale after `/clear`: use `sessionId`.
- Codex: `~/.codex/sessions/YYYY/MM/DD/rollout-<stamp>-<id>.jsonl`, the date and
  the stamp in the HOST's local time of the thread's creation, `<id>` a
  UUIDv7 whose first 48 bits are that moment in UTC: look in the day before,
  of and after. The file is made at the first prompt. herdr's hook reports the
  thread id only. With no report nothing links a pane to a thread.

**Pictures.** The host cuts every binary payload out of the log it sends and
leaves `[N bytes of data not sent; ref=<start>.<hash>]` (`start` is the byte
offset of the log line, `hash` the first 16 hex of the SHA-1 of the payload).
`keeper.py blob PATH START HASH` re-reads that one line and prints the payload
as `B` records and a closing `D<length>` (exit 66 when the log moved on). The
mappers turn a note with a `ref` into a `LogImageBlock` (Claude user messages;
Codex only when an `image` part of the `UserMessage` carries one: the captured
`UserMessage` lists a `local_image` path only, so Codex pictures stay an
`[image]` line); omp's `blob:sha256:<hex>` image is a plain file at
`<agentDir>/blobs/<hex>`, read through the file backend. A picture of a tool result stays
text. The chat shows `Tap to load` and fetches only on the tap (a picture the
cache holds shows by itself). Only a picture in a log line of up to 4 MiB (`FOLLOW_LINE`, about 3 MiB of picture) gets a ref; a bigger one stays `[line of N bytes not sent]`.

**What the logs hold, and what they do not.**

- Claude writes one content block per line (same `message.id`, contiguous), a
  tool call BEFORE it runs (the pending tool_use is the last line while a
  permission dialog or a question shows), each tool result as a line of its own,
  and `thinking` with a signature only. `parentUuid` is not a chain, timestamps
  are not in order: only the file order counts. Esc writes `[Request interrupted
  by user ...]` and NO `turn_duration`; refusing a tool writes the same and a
  `turn_duration`. A denial is `toolDenialKind: "user-rejected"` on the result
  line. The owner's hooks may rewrite a command: the dialog shows `rtk ping`, the
  log keeps `ping`, so a card is tied to its call by the command only when they
  are equal, and is otherwise a card without the call.
- Codex (`history_mode: paginated`): the chat is `event_msg` `item_completed`
  items; `response_item.message` repeats it and is never mapped. The model
  calls one tool, `exec`, a JavaScript script (a JS object, not JSON: `{cmd:"ls"}`);
  `CommandExecution` / `FileChange` items carry NO call id and land before the
  output, after a "Script running" output, inside a LATER call, or after
  `task_complete`. They are matched by `process_id` (a script's `session_id`),
  then by the command string, then by the call still open. A declined approval
  interrupts the whole turn (`turn_aborted`). A `compacted` line is 1.2 MB and
  is skipped from its first 160 characters.
- A subagent: Claude writes `<session>/subagents/agent-<agentId>.jsonl` with a
  `.meta.json` naming the call (`toolUseId`), every line `isSidechain: true`
  (the main file has none); its finish is a `<task-notification>`. Codex's
  child is a thread of its own: its rollout starts with a replay of the parent,
  its own lines from `subagent_history_start_ordinal`.
- Background work: Claude's `Bash` with `run_in_background` returns a
  `backgroundTaskId`; the end is a `<task-notification>` (a user line, or an
  attachment when the person stopped it), `TaskStop` leaves none. Codex has two
  things: a unified-exec PROCESS (a script's `session_id`, ended by its
  `CommandExecution`, no model tool stops it) and a script CELL (`Script running
  with cell ID N`, stopped by `wait {cell_id, terminate:true}`); only a cell has a
  stop route. Both stop messages were verified on a live agent.

**The screens.** Claude 2.1 draws a command dialog as a header, a tip, a
description, the command between two dashed rules (`╌`), then the question:
`cleanPreviewRow` keeps a dashed rule as `dashedRuleRow` so `detectPrompt` can
tell the command from the description (a dialog about a file keeps its diff out of
the subject). Codex's `request_user_input` has no `enter` after the digit
(an `enter` would answer the next question with its first option). A captured
screen must be read with `--lines 60`: the blank rows under the dialog count.
Claude's `AskUserQuestion` is answered by `ClaudeAskDriver` (key table in its
header; arrow counts, never a digit that could be typed text) and its result
text is compared with what was answered.

**Reviewed hazards, kept in mind.** Approval cards are read from a screen the agent
draws: a command can contain anything, so the detector treats a dashed rule as a
rule only when it is a whole row of 20+ with no bar (a command row behind ` │ ` is
the command's), takes every row of a Codex command, and ties a card to its log call
only when exactly one call matches (two open calls with a cut subject in common
show the screen's text, not either call). A card made before the log arrives is
made again when it has the call. A new Claude/Codex chat with no log file yet is
live and empty (the first prompt makes the file); a reported path is `stat`ed
first. `Agent` calls and Codex cells are not offered as "the call a dialog asks
about".

**Keeping up with the agents.** `app/lib/data/observed/agent_coverage.dart` lists
every kind of tool call and item the mappers know and what the app does with
it. An unlisted kind is still shown (Claude: any tool call is a row; Codex: an
unknown item is a row naming its type), never dropped. `tool/sync-agent-schemas.sh`
writes the kinds the installed agents ship a schema for (Codex's protocol
schema, Claude Code's SDK tool schemas) into `app/test/fixtures/schemas/`;
`test/agent_coverage_test.dart` fails when one is not in the tables, and when a
captured log holds one that is not. Run the script after each agent update, add
the row, capture a real log of the new kind. What the schemas cannot tell (the
shape of a log line, which screen a dialog draws) still needs a capture: rows
marked "not captured" in the tables are the ones to check first.

### `benchmark/observed_open_bench_test.dart` measures opening the chat of an agent in a pane

`BENCH_OUT=/tmp/obs.txt flutter test benchmark/observed_open_bench_test.dart`
(no python, about 15 s, no sshd). The real helper (`keeper.follow` of
`herdr-host serve`), `SshLogSource`
over a new `SshAgentHost` per session (as `boot.dart` makes it),
`ObservedAgentSession`, `OmpLogMapper` and the reducer; SSH is `sh -c`, and the
follow is a stream on a `HostLink` as in the app.
The log (`support/omp_log_workload.dart`, fixed seed) has the shape of a real
omp log; its sizes are assumptions the file states. `cold` is a new session
object; `relink` is the same session coming back after the follow was dropped.
The formula is in the bench's header (host start and the transfer in series,
parse and apply after); `./autoresearch-open.sh` sums this bench and the wire
bench over the three links into `open_score_ms`, a trend number whose two parts
are modelled differently. The figures this paragraph carried (desktop, JIT,
modelled link, not a phone: cold 45 KB, 0.19 / 0.37 / 0.88 s on the fast / mid /
slow link; back to the same chat 0.17 / 0.33 / 0.69 s; before the work that
shortened it, 2.6 s and 3.1 s on the slow link, 159 KB) were measured with the
python helper and one exec channel per follow; they have not been re-measured
on the helper link (unverified), and the before figures cannot be reproduced
from the tree.

How the open of an observed chat is kept short, and why:

- **No fixed wait for the channel.** A follow is a stream on the machine's one
  link, opened at once: `HostLink.start` does not wait for the host's HELLO, and
  a helper that is not installed (exit 65) ends the stream with `HostMissing`,
  after which the transport installs it once and the follow is opened again.
  Before the link, every cold open paid a fixed 2 s watching an attach channel
  for that exit code (`boot.dart` makes a new host per session).
- **The helper says when it has caught up.** An empty log, or a resume at its
  end, prints no record, so the session cannot tell "caught up" from "not here
  yet"; it used to call itself live after `readyAfter` (2.5 s) of silence. The
  follower prints `C\t<offset>` once after its first read to the end;
  `SshLogSource` turns it into an empty batch only when nothing else was
  delivered. `readyAfter` stays as the fallback for a channel that is quiet
  without failing.
- **Less on the wire.** The follow stream is opened with `zctx` (one zlib
  stream per direction), and the helper leaves out what only omp reads
  (`usage`, `contextSnapshot`, the response envelope of an assistant
  message, `thinkingSignature`, `details.displayContent`, `credential_pin`
  entries). On the benchmark log the replay is 159 KB plain; the cut alone makes
  it 97 KB, deflate ~3x makes that 33 KB (figures from the python follower,
  not re-measured on the Rust one). The cut's share is
  partly by construction (the generated log holds these fields in the
  proportions its author chose); the real share on a real log is unverified.
  The omp fixtures read identically with and without it
  (`log_follower_test.dart`), but that test cannot see a key the mapper starts to
  read later: such a key MUST leave `MESSAGE_NOISE`
  (`rust/crates/keeper/src/follow.rs`).
- **The first batch is shown at once.** `ObservedAgentSession._changed` held
  every notification for `notifyEvery` (16 ms), so the first paint of an open
  came a frame late. The change that shows the first batch of a follow goes out
  on the next turn of the event loop (never synchronously: `acquire()` runs in
  `initState`); the following ones are held to one per 16 ms as before.

Not done, and why:

- A persisted copy of an observed chat: the open is already two round trips and
  45 KB, a copy would save bytes, not trips, and needs its own staleness rules.
- A tail-first replay of an agent session (the biggest cell left, 172 KB on the
  slow link): it changes what the chat shows on open and needs a way to ask for
  the rest, an owner decision.
- The saved copy of an agent session is read and folded on the UI thread after
  the worker has decoded it: 36 ms of main-thread CPU on a 600-item chat
  (desktop, JIT). Folding it in the worker as well halves that, but needs
  three forms of one copy (decoded updates, stored lines, folded state) kept in
  step by two caches; it was tried and dropped for that.

## Platform shell

- **Edge to edge.** `main()` enables `SystemUiMode.edgeToEdge` and `app.dart`
  wraps every route in one `AnnotatedRegion` using `AppTheme.systemBars`. Do
  not use Flutter's stock `SystemUiOverlayStyle.light/dark` (no status bar
  colour: OEM grey shows through; forces a black navigation bar). Lists with an
  explicit `padding:` on pushed screens must add
  `MediaQuery.paddingOf(context).bottom` themselves (only default-padded lists
  get the inset automatically). The same builder wraps routes in
  `SafeArea(top: false, bottom: false)` for the side insets, so screens never
  handle left/right themselves.
- **Predictive back.** The manifest sets
  `android:enableOnBackInvokedCallback="true"`. Flutter 3.47 routes the system
  back gesture through the framework, and our Cupertino page transition is
  driven by it. Not verified on a device; if back swipes misbehave, remove it
  first.
- **State that survives a launch**: theme (`AppSettings`; the last root tab
  went with the tabs),
  terminal font and wrap (`TerminalSettings`), and the agent screen in front
  with its view (`AgentScreens` with `PrefsAgentScreensStore`, prefs key
  `frontAgent.v1`, loaded in `main()`; `resumeAgent` puts it back in front
  once, without the slide). A session not listed yet is waited for up to 8 s
  while the board is in front and untouched, then forgotten. The tabs the app
  used to save (legacy `openTabs.v1`) are read once on the first launch after
  the update, carrying the terminal that was in front over, and removed. The
  toggle's view per agent and the drafts live in `AgentScreens` for the app
  run only. Load such state before `runApp`.

## Notifications and the background profile

Notifications are local, optional and off by default (`NotificationSettings`,
`AttentionNotifier`, `LocalNotifier` over `flutter_local_notifications`;
`connectivity_plus` stays on 6.x because the plugin's Linux half needs dbus
0.7).

- A notification is posted on a TRANSITION into blocked (or done, if asked)
  while the app is away; whatever was blocked when the app was left (last
  known state, reachable or not) is never announced.
- `resumed` clears them all, as does a fresh start; an agent seen to leave the
  state cancels its own, but a link blip or an offline machine never does.
- At most 3 per burst, then one summary per kind.
- While enabled and an agent is working or blocked, a quiet `specialUse`
  foreground service ("Watching N agents") keeps the process alive;
  `FleetRepository.keepAliveInBackground` and the session repository's
  equivalent skip the 90 s suspend. The same service runs for a page from a
  machine held open (`FleetRepository.holdAlive`), whatever the setting:
  that keeps only the page's machine, and only once the notice is up
  (`pageNotice`); without it (refused, or iOS) the 90 s rule applies and the
  page says the connection dropped.
- Without that service the app leaves the process to Android, and what it
  holds is let go after a grace period the person chooses (Settings > Agents,
  `Stay connected when away`: Off, 90 s, 5 min, 15 min;
  `AppSettings.backgroundHold`, 5 min until chosen). `FleetRepository`,
  `AgentSessions` and `ObservedSessions` ask for it as a `BackgroundGrace`
  when the app goes away, so a change applies from the next absence. Back
  inside the grace period nothing is rebuilt: each connection that is up is
  asked for a snapshot, and one that errors or is silent for `probeTimeout`
  (4 s) is reconnected, as every one used to be after 5 s away. Why: a person
  who steps out to copy something came back to a handshake. Not measured on a
  phone: whether Android keeps the sockets alive for the whole grace period
  (the probe is what makes a wrong guess cost 4 s instead of a stale board).
- Back at the app's root moves the task to the background instead of finishing
  while watching (`PopScope` in `HomeShell`, `TaskMover`);
  `MainActivity.onDestroy` stops the service for any non-configuration
  destroy.
- The host-side ntfy plugin (`tool/plugins/herdr-ntfy`, `docs/ALERTS.md`) is an
  optional extra the app no longer mentions.

THE BACKGROUND PROFILE (`HerdrTransport.setBackground(true)` +
`MachineConnection.setBackground`):

- The event stream is status-only (`pane.agent_status_changed` per agent pane +
  structural events; `pane.updated` fires for every spinner frame and would
  keep the radio awake; the pane list is rebuilt from a fresh snapshot because
  a vanished pane id rejects the WHOLE subscription).
- Mux heartbeat 8 s -> 300 s, idle link ping 25 s -> 330 s, safety poll 20 s ->
  4 min (the poll is the liveness test: its answer counts as proof of life, so
  the other two only fire when it stops being answered), session list 4 min on
  the same clock grid as the poll (`AlignedTicker`: one radio wake-up for all
  machines), streaming sessions notify at most every 2 s, a down
  machine is retried at most every 5 min.
- Anything that adds a timer, a subscription or a retry must respect it.

`./autoresearch.sh` measures all of this without a phone
(`app/benchmark/background_bench_test.dart`): the real fleet, connection, SSH
transport, mux and notifier over an in-memory link, on a virtual clock, with
every message metered. Its radio model (a 10 s high-power tail after any packet,
a wake-up worth 2 s more) and its round trip (80 ms) are assumptions, not
measurements: use it to compare changes, and measure the battery on a phone
before quoting a number. `DateTime.now()` is not moved by `fakeAsync`, so any
new clock in this path must be injectable, or the bench (and its tests) see the
machine's time.
