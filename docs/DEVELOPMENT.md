# Development

## Setup

Requires Flutter ≥ 3.47 (Dart ≥ 3.13) with `flutter` on `PATH`.

## Commands

```bash
cd app
flutter pub get
flutter analyze
flutter test                 # unit tests
flutter run                  # device / emulator
flutter run -d linux         # desktop, handy for iterating
```

**Hot reload on a phone that holds real machines:** never let `flutter run`
install. When its `adb install -r` fails it uninstalls the app and installs
again without saying so, and the uninstall wipes the saved machines and their
SSH keys (it happened on the S23 on 2026-12-17; the cause of the failed install
was not found). Install yourself, where a failure stops instead of wiping, then
attach:

```bash
flutter build apk --debug && adb install -r build/app/outputs/flutter-apk/app-debug.apk
flutter attach -d <device>   # r / R as usual
```

The host helper and the test fakes are Rust, and the Dart tests that talk to a
host run the real binaries, so build them first (CI does the same before
`flutter test`):

```bash
cd rust
cargo build --release -p host -p testkit   # herdr-host, fake-acp-agent, fake-herdr, fake-rex, bench-acp-agent
cargo fmt --check && cargo clippy --workspace --all-targets -- -D warnings && cargo test --workspace
```

The Dart side finds the helper through `HERDR_HOST_BIN` (default
`rust/target/release/herdr-host`) and the fakes through `HERDR_TESTKIT_DIR`
(default: next to the helper). The keeper tests fail with the build command in
their message when one is missing; the files and transfer tests skip with
it as the reason, so a run without the build says what it did not cover, never
that it passed. `tool/check.sh` does not build the Rust side; it warns up front
when the helper or the fakes are missing. Every workflow that runs it builds them
first (`ci.yml` test jobs, the `apk` job of `release.yml`).
No python is needed anywhere in the product or
its tests; the few python scripts left in `tool/` (screenshot framing, trace
capture, TUI pictures) are developer tools. `herdr-host api` prints the
service catalogue; `docs/host-api.json` is that output, and a Rust test fails
until you regenerate it after changing a method (`docs/HOST_PROTOCOL.md`,
"Changing the protocol").

`tool/check.sh [--quick]` runs pub get, analyze and the tests in one command
(`--quick` skips the tests); run it before yielding. It runs the Flutter that
`tool/flutter-bin.sh` picks: the first whose Dart fits the `sdk:` constraint
of `app/pubspec.yaml`, from `flutter` on `PATH`, then `~/.cache/flutter-*`,
fvm, puro and `~/flutter` (newest first), saying which it skipped and why.
`HERDR_FLUTTER_BIN` (an SDK's `bin` directory) forces one, and fails loudly
if its Dart does not fit. The autoresearch scripts and the analyze hook below
use the same picker. Why: the `flutter` on `PATH` was once Dart 3.10 against
`^3.13.5`, and pub get failed with a resolver error that never named the SDK.
The tests run with `flutter test --experimental-faster-testing`, one job per
usable core (`nproc`, so CPU pinning and a 4-core runner count; most files wait
on processes and timers, but 1.5 jobs per core made timing tests fail);
`HERDR_TEST_JOBS` overrides. Why: the default runner compiles and starts an
engine per file through one compiler, and on 4 cores 308 files spent ~25,000
summed seconds loading against ~625 running (1,243 s to 341 s with this
runner). Two things follow from it. All files share one engine, so a file that
needs the app fonts loads them itself (`loadAppFonts`, `test/support/shot.dart`)
instead of relying on another file having done it. And the runner resolves this
package's `"rootUri": "../"` in `.dart_tool/package_config.json` against the
wrong directory (Flutter 3.47), so `tool/check.sh` writes an absolute path for
the run and restores the file. CI splits the tests over four runners
(`HERDR_TEST_SHARD=<i>/4 tool/check.sh --tests`; analyze and the lint are
their own job, `--quick`): 4 cores cannot take more than one job per core
without timing tests failing, and a quarter of the suite takes ~91-101 s, ~25 s of it
compile, on each runner against ~300 s whole (measured on 4 pinned cores, not on
a hosted runner). A test must not depend on the tests before it in its file:
a shard runs a different subset. A test that asserts on real time (a timer
raced against a bound, a process answering within N ms) and fails when the CPU
is busy gets `@Tags(['timing'])` on its library (`app/dart_test.yaml`): CI runs
those in their own job at half the jobs (`HERDR_TEST_ONLY=timing`), the shards
run the rest (`rest`), and an unset `HERDR_TEST_ONLY` runs everything. Why: they
failed intermittently beside the others on 4 cores; the tag is a quarantine,
not a fix, so prefer polling or an injected clock when the test allows. A keeper test file stays under ~30 s so none of
them ends the run waiting alone: split a file that grows past that.

## Code layout

```
app/lib/
  main.dart, boot.dart  start-up: system bars, stores the first frame needs,
                        loaded before runApp
  app.dart              app root: routes, theme, edge-to-edge wrapper, deep
                        links, KeyboardFrames
  data/
    app_info.dart   version shown in Settings > About (repeats pubspec.yaml;
                    test/app_info_test.dart fails when they disagree)
    repositories/app_update.dart, services/release_feed.dart,
    release_files.dart, apk_installer.dart
                    the in-app update: GitHub release, resumable verified
                    download, Android installer (see "Android release build")
    models/         herdr_models.dart (and its wire field lists),
                    machine_profile.dart, pane previews, remote files, slash
                    commands
    acp/            Agent Client Protocol client, pure Dart: JSON-RPC over
                    newline-delimited JSON, models, the session reducer;
                    background/ (background jobs), subagents/, turns/
                    (a transcript as turns, changes, diffs)
    decision/       pure rules for what the person is asked to judge: mode
                    danger, permission evidence, text hygiene, composer chips
    observed/       observed sessions: an agent in a herdr pane (omp, Claude
                    Code, Codex) shown as a chat, read from its own session log
    streaming/      when a session flushes to its listeners, and RevealPacer
                    (how much arrived text to show now)
    services/       transports: herdr_transport.dart (interface),
                    ssh_transport.dart, isolate_transport.dart,
                    transport_factory.dart, mux_client.dart (request/response
                    client over a message channel), bridge_command.dart (the
                    projections the host cuts answers to, and the bridge command
                    for hosts without the helper); herdr_api.dart;
                    the keeper (keeper_command.dart: the serve and install
                    commands; ssh_agent_host.dart, ssh_log_source.dart); SFTP
                    for hosts without the helper (sftp_files.dart,
                    remote_files.dart); images and the phone's gallery;
                    notifications (local_notifier.dart, task_mover.dart);
                    caches (snapshot_cache.dart, transcript_cache.dart,
                    thumb_cache.dart); network_monitor.dart
    host/           the host link (`herdr-host serve`): wire.dart (frames),
                    host_link.dart (streams, credit), host_channels.dart,
                    host_install.dart, host_files.dart, host_transfer.dart,
                    host_ports.dart; docs/HOST_PROTOCOL.md
    repositories/   machine_repository.dart   saved machines + secrets
                    machine_connection.dart   one machine: snapshot + reconnect
                    fleet_repository.dart     all machines, merged agent list
                    agent_session_repository.dart, acp_agent_session.dart,
                    observed_session(s).dart  agent sessions
                    app_settings.dart, terminal_settings.dart,
                    notification_settings.dart, agent_screens.dart, ...
                                              saved settings and state
                    command_risk.dart, prompt_detector.dart, slash_catalog.dart,
                    batch_actions.dart, host_inbox.dart, session_launcher.dart,
                    attention_notifier.dart, ...
  ui/
    core/           the kit, and only the kit: tokens, theme, motion and every
                    shared component (bars, sheets, rows, chips, toast,
                    answer chips), exported by kit.dart; imports nothing
                    above it
    render/         renderers built on the kit: terminal/ (ansi.dart and
                    cell_width.dart, terminal_document.dart, a cell grid with
                    backgrounds and box drawing painted per row, snapped to
                    device pixels: terminal_cells.dart, box_drawing.dart;
                    line_wrap.dart, table_lines.dart, terminal_links.dart,
                    pinch to zoom), markdown/ (the chat's Markdown),
                    visible_text.dart
    support/        app plumbing without pixels of its own: deep_link.dart,
                    keyboard_frames.dart, open_link.dart, tap_guard.dart,
                    error_view.dart, ...
    features/       views + view models, one folder per screen family:
                    agents/          the board, batch actions, opening an
                                     agent and switching between agents
                                     (agent_navigation.dart: openAgent, the
                                     Show terminal / Show chat row;
                                     agent_swipe.dart)
                    agent_session/   an agent (ACP) session: transcript,
                                     composer, permission and question docks
                    attach/          the attach sheet
                    create/          new agent session, machine actions
                                     (rename, close), start-form helpers
                    files/           file browser and viewer
                    ports/           the Ports sheet
                    history/         past sessions of an agent
                    machines/        machine list and form
                    pane/            a terminal pane: the bar (pane_bar.dart),
                                     key row, slash palette, answer dock
                    photos/          the one photo viewer
                    settings/
    shell/          home_shell.dart (home: the Agents board, no tab bar),
                    home_pages.dart (Machines and Settings, pushed from the
                    board's header and from links), arrival_cue.dart (one
                    haptic when another agent starts waiting)
app/test/                    unit and widget tests; support/ (fakes, shot.dart),
                             fixtures/ (prompts, traces, omp_logs)
rust/crates/                 acp (pure ACP), wire (frames, golden vectors),
                             keeper (daemon, records, replay log, follow, ctl),
                             host (herdr-host: serve, services, the CLI), viewer
                             (herdr-tui), wsio (WebSocket for rex), testkit
                             (fake-acp-agent, fake-herdr, fake-rex,
                             bench-acp-agent); docs/TUI.md, rust/README.md
app/benchmark/               benchmarks: transfer_bench.dart (bytes on the wire,
                             the Rust fake-herdr), pane_bench.dart, startup_bench.dart,
                             session_open_bench.dart (+ session_open_aot.dart,
                             open_cache_bench_test.dart,
                             session_open_wire_bench_test.dart: bytes and round
                             trips of an open, any desktop;
                             observed_open_bench_test.dart: the same for a chat
                             of an agent in a herdr pane),
                             upload_real_bench.dart, background_bench_test.dart
                             (virtual time); on a phone:
                             keyboard_device_bench.dart, stream_device_bench.dart
app/screenshot_test/         demo fleet rendered for docs/screenshots
autoresearch.sh              battery and network of watching agents (no phone)
autoresearch-open.sh         open-a-chat time on slow links, modelled (no phone)
autoresearch-keyboard.sh     keyboard bench on a phone (adb)
autoresearch-stream.sh       streaming bench on a phone (adb)
docs/GUIDE.md                using the app
docs/ARCHITECTURE.md         how the app is put together
docs/DESIGN.md               the design system; docs/screens/ per screen
docs/AGENT_SESSIONS.md       terminal sessions and ACP agent sessions, the keeper
docs/ALERTS.md               local notifications, and the optional ntfy host plugin
docs/ENGINEERING.md          per-subsystem facts
docs/HOST_PROTOCOL.md        the host protocol and what the helper may do
docs/host-api.json           service catalogue, printed by `herdr-host api` (checked by a test)
docs/herdr-api.schema.json   protocol schema, from `herdr api schema` (0.8.2)
docs/screenshots/            store screenshots (tool/screenshots/run.sh)
tool/check.sh                analyze + tests
tool/install-host.sh         installs herdr-host from a release (embedded in the app)
tool/flutter-bin.sh          the Flutter SDK whose Dart fits pubspec.yaml
tool/capture-prompt.sh       capture a prompt fixture from a real screen
tool/capture-rex.sh          record a scratch rex server's answers as fixtures (it
                             starts its own server; never point it at a real one)
tool/capture-trace.sh        capture an agent trace (capture_trace.py)
tool/trace_cadence.py        rewrites the traces' CADENCE.md
tool/screenshots/            renders and frames the store screenshots
tool/md-bench/               Markdown engine bench-off, not part of the app
tool/plugins/herdr-ntfy/     optional herdr plugin: posts to ntfy when an agent needs you
.agents/skills/              the project's own skills: herdr-design, herdr-motion,
                             herdr-screen-check (and skill-creator)
```

Architecture: views → `ChangeNotifier` view models → repositories → services.

## Screenshots

`tool/screenshots/run.sh` regenerates `docs/screenshots/*.png`: it renders the
demo fleet (`app/screenshot_test/store_shots_test.dart`) through the real
widgets (real fonts, phone-sized surface, light and dark), then frames each
render in a device mock-up with a headline (`tool/screenshots/compose.py`).
Needs Flutter on `PATH` and Pillow (`pip install pillow`).

### Screenshots in a pull request

A change someone can see gets pictures in its PR description, and they never go
into git: pictures go stale and the repository only grows. Upload them as assets
of the `pr-screenshots` pre-release (a tag no workflow reads, so it builds
nothing and is never "latest") and link them:

```bash
gh release upload pr-screenshots prNN-what-it-shows.png      # name them prNN-...
# ![what](https://github.com/tuan3w/herdr-mobile/releases/download/pr-screenshots/prNN-what-it-shows.png)
```

The TUI draws a real screen into text with `tmux capture-pane -e -p`;
`tool/tui-render-png.py in.ansi out.png dark` turns it into a picture (its font
has no emoji: a ✅ shows as a box in the picture, not in the terminal). Delete a
PR's assets once it is merged (`gh release delete-asset pr-screenshots NAME`).

## Agent hooks

In `.omp/hooks/`:

- `post/dart-analyze.ts` — after `edit`/`write`/`ast_edit` touches a `.dart`
  file under `app/`, runs `dart analyze` and `dart format --set-exit-if-changed`
  on it and feeds findings back as context: the issues, and the files that
  need `dart format`. Silent when clean. Never formats by itself (it moves
  lines, which would break the edit anchors of a file the agent is still
  working on); the agent runs `dart format` when its edits are done and
  re-reads. Uses the `dart` of the SDK `tool/flutter-bin.sh` picks (asked once
  per process); logs a warning and reports nothing when no SDK fits.

## Formatting

`dart format .` in `app/` (and `../tool`) formats everything; `tool/check.sh`
and so CI fail on a file it would change. The width is 120, pinned in
`app/analysis_options.yaml` (`formatter.page_width`) so every `dart format`
agrees. Why: the code was written to about 120 columns, and the 80 default
rewrote 763 of 817 files. A design-lint `allow(...)` comment covers the line
below it, so after formatting check it still sits directly above the line the
lint reports (the formatter can split an expression under it).

## Android release build

```bash
export ANDROID_HOME=/path/to/android-sdk   # platforms;android-36, build-tools;36.0.0
cd app
flutter build apk --release --target-platform android-arm,android-arm64 --split-debug-info=build/symbols
```

What keeps the APK small (0.1.11 was 51.5 MB; the same code built this way is
23.3 MB):

- **Native code is compressed** (`useLegacyPackaging` in
  `android/app/build.gradle.kts`). AGP stores `.so` files raw by default, which
  suits a store that compresses the download itself; this app is downloaded
  whole from GitHub at every update. Android extracts the libraries at
  install, so the space used on the phone stays about the same.
- **Dart symbols are split off** (`--split-debug-info`). The release attaches
  them as `herdr-mobile-X.Y.Z-symbols.zip`; to read a crash's stack trace,
  unzip it and run `flutter symbolize -i trace.txt -d app.android-arm64.symbols`
  (or `-arm` for a 32-bit phone). A build made without the flag still runs;
  it is only larger.
- **No x86 libraries in a release**: a plugin ships them, the release variant
  excludes them (an x86 emulator's debug build keeps them).

Release signing reads `app/android/key.properties` (git-ignored):

```properties
storeFile=/abs/path/release.jks
storePassword=…
keyAlias=herdr-mobile
keyPassword=…
```

Without it a release or profile build **fails** (it used to fall back to the
debug key, which made APKs that look like releases but cannot update the real
app). For a build you will not publish, pass
`--android-project-arg=allowDebugSigning=true`; the benchmark builds
(`appIdSuffix`) are exempt because they install beside the real app. Keep the
keystore backed up: an update only installs over an earlier release if it is
signed with the same key.

### A branch build on the phone

A feature is not done until it has run on the owner's phone. Install it as the
`.work` app, which sits beside the real one and keeps its own machines, so a
branch build never replaces or breaks the released app:

```bash
cd app
flutter build apk --release --target-platform android-arm64 --android-project-arg=appIdSuffix=.work
adb connect <phone>:<port>   # Developer options > Wireless debugging; `adb devices` may already list it
adb -s <device> install -r build/app/outputs/flutter-apk/app-release.apk
```

The port changes each time wireless debugging is turned on. Use the address
`adb devices` shows if it already lists the phone. A `.work` update keeps its
data only when it is signed with the same debug key as the build already
installed. If `adb install` says the signatures don't match, ask the owner
before uninstalling: uninstalling removes the machines and keys saved in it.

A branch that changes the helper also needs its helper on the machine. The
app downloads the *released* helper for its version, which lacks the branch's
methods. A call to a missing method fails quietly, so a missing feature looks
like "nothing to show" (found on the sync-machines branch, 2026-12-16). Install
the branch's helper with the `install-host.sh` steps below, then reconnect the
phone. A helper that is already running keeps the old binary until then.

### What the in-app update reads from a release

Settings > Update (`data/repositories/app_update.dart`) offers whatever
`releases/latest` on GitHub names, so a release is only offered if it keeps
this shape (the release workflow produces it; so must a by-hand upload):

- the tag is `vX.Y.Z` (a tag like `v0.2.0-rc1` is never offered);
- the APK is the asset `herdr-mobile-X.Y.Z.apk`, with a `SHA256SUMS` asset
  beside it (or GitHub's own `digest` on the asset). **A release without a
  checksum is refused**, never installed unchecked. The checksum comes from the
  same release as the APK, so it catches a broken, cut or swapped download, not
  a compromised release: that is Android's same-signing-key rule. A release
  re-published under the same tag (`gh release upload --clobber`) is handled:
  a download that no longer matches is thrown away and the release is read
  again, so re-publish before anyone has the file, not after;
- the release body is the update sheet, as Markdown: it is the version's
  `CHANGELOG.md` section (`tool/release-notes.sh`), so write it for the person
  who reads it before tapping Download. A first line
  `[![label](…/X.Y.Z-whats-new.jpg)](…/X.Y.Z-whats-new.mp4)` becomes the sheet's
  poster and play button (`ReleaseClip`; both files of that release only);
- every URL must start with `https://github.com/tuan3w/herdr-mobile/releases/download/`;
  anything else is ignored.

The APK is downloaded to `cache/updates/` (resumable `.part`, renamed only after
the SHA-256 matched) and handed to Android's installer through
`UpdateFileProvider` (`res/xml/update_paths.xml` limits it to that folder).
Android installs it only when it is signed with the same key as the installed
app: a debug build cannot update to a release, and Android then says "App not
installed". Not measured on a phone: the install itself (the build and the
download/verify code are tested; Android's dialog is not).

### The host helper in a release, and in development

`release.yml` builds `herdr-host` for Linux and macOS (x86-64 and arm64) in the
same job as `herdr-tui` and publishes `herdr-host-<os>-<arch>`,
`herdr-host-SHA256SUMS` and `install-host.sh` in the same release as the APK.
Why the same release: the app pins the helper to its own version
(`~/.herdr-mobile/bin/herdr-host-<appVersion>`), and the installer downloads that
exact tag, so an updated app always finds its helper, and the two never
disagree about the wire.

So that holds even when a job fails, the workflow makes the release as a
**draft** and publishes it as its last job. The graph:

```
draft (tag = pubspec, notes exist, create draft)
 ├─ apk ── tests, build, sign, attach the APK
 └─ tui (4 platforms) ── tui-publish (attach helpers + checksums)
                 publish (needs apk + tui-publish: checks the assets, then un-drafts)
```

A published release without the helper (one platform's build failed) or without
the APK would be what every phone's update check offers next, and each phone that
took it could not start an agent session. A failed job leaves a draft nobody is
offered (the update check reads `releases/latest`, which skips drafts): fix the
cause and re-run the failed jobs; the `publish` job then runs by itself. The
asset check in `publish` names what is missing. Without the signing secrets no
APK is built, so the release stays a draft: upload the APK by hand
(`herdr-mobile-X.Y.Z.apk`, `SHA256SUMS`, the symbols zip), then
`gh release edit vX.Y.Z --draft=false`.

A debug build, or a version with no release yet, has no helper to download (the
pinned download is a 404 and the app says the machine could not set up the agent
helper). Install one from your own build on the machine instead:

```bash
cd rust && cargo build --release -p host
mkdir /tmp/herdr-host-dist && cp target/release/herdr-host /tmp/herdr-host-dist/herdr-host-linux-x86_64   # your OS/arch
(cd /tmp/herdr-host-dist && sha256sum herdr-host-* > herdr-host-SHA256SUMS)
HERDR_HOST_BASE_URL=file:///tmp/herdr-host-dist VERSION=v<appVersion> sh tool/install-host.sh
```

The script runs the binary for `--version` and names the file after it, so the
app finds `herdr-host-<appVersion>` and never downloads.
