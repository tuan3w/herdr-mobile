//! `herdrctl`: is the machine's multiplexer running, and start it when it is
//! not.
//!
//! The `herdr` (or `rex`) mux service says the multiplexer is down (its HELLO
//! entry is unavailable, a `herdr.mux` open ends `unavailable`), but it cannot
//! bring it back: that would need a process of its own. This service can,
//! because `serve` is one. `status` answers whether the socket the client's
//! HELLO names exists; `start` runs the multiplexer's server detached and waits
//! for that socket to appear.
//!
//! The backend (`herdr`, the default, `rex` or `core`) comes from the OPEN's
//! `backend` arg, because the HELLO carries none — only
//! `herdr.session`/`herdr.socket`, which every backend reads the same way.
//! `herdr` runs `herdr server` for the HELLO's session; `rex` runs
//! `rex server run`, which binds the socket rex derives from the host's
//! environment (the same derived path the rex backend probes), so a machine
//! that pins an explicit socket cannot be started safely by a bare
//! `rex server run` and gets a reason instead of a start; `core` runs
//! `hc server start`, with `HC_SOCKET` set to a pinned socket so the core binds
//! where the app looks and `HC_SESSION` for a named session.
//!
//! Always available: the whole point is to work *while the multiplexer is down*,
//! and the helper link (`serve`) is up exactly then. It is not part of the
//! `herdr` service (which the mux owns); it is its own, so a phone that knows
//! the multiplexer is down can still ask for it back.

use crate::backend::hc::HcBackend;
use crate::backend::herdr;
use crate::backend::rex::RexBackend;
use crate::service::{Class, MethodKind, MethodSpec, Service};
use crate::session::StreamCtx;
use serde_json::{json, Value};
use std::os::unix::fs::{FileTypeExt, PermissionsExt};
use std::os::unix::process::CommandExt;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};
use wire::{ClientHello, ErrorCode, ServiceStatus, WireError};

/// How long `start` waits for the socket after spawning the server.
const START_TIMEOUT: Duration = Duration::from_secs(15);
/// How often the socket is looked for while waiting.
const POLL_EVERY: Duration = Duration::from_millis(250);

/// Which multiplexer a call is about. The HELLO carries no backend, so the app
/// says it in the OPEN's `backend` arg; absent or unknown is herdr, the default.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Backend {
    Herdr,
    Rex,
    Core,
}

impl Backend {
    fn parse(v: &Value) -> Self {
        match v.get("backend").and_then(Value::as_str) {
            Some("rex") => Backend::Rex,
            Some("core") => Backend::Core,
            _ => Backend::Herdr,
        }
    }
}

static METHODS: &[MethodSpec] = &[
    MethodSpec {
        name: "status",
        kind: MethodKind::Call,
        class: Class::Interactive,
        summary: "Whether the machine's multiplexer is running: `running` when its socket exists and is a socket, `socket` the path looked at. `backend` (OPEN arg, `herdr`|`rex`|`core`, default `herdr`) picks which multiplexer and socket.",
        args_example: r#"{"backend":"herdr"}"#,
        result_example: r#"{"running":false,"socket":"/home/me/.config/herdr/herdr.sock"}"#,
    },
    MethodSpec {
        name: "start",
        kind: MethodKind::Call,
        class: Class::Interactive,
        summary: "Starts the machine's multiplexer for the session the HELLO names (detached, its own process group) and waits up to 15 s for its socket. `started` is false when it was already running. `backend` (OPEN arg, `herdr`|`rex`|`core`, default `herdr`): herdr runs `herdr server`; rex runs `rex server run`, which binds the socket rex derives from the host's environment, so a machine that pins an explicit socket is refused (a bare start would bind somewhere else); core runs `hc server start` (with `HC_SOCKET` set to the pinned socket, if any). Errors: bad_request (rex with a pinned socket), unavailable (no binary), failed (it did not start in time; the message says why).",
        args_example: r#"{"backend":"herdr"}"#,
        result_example: r#"{"running":true,"started":true,"socket":"/home/me/.config/herdr/herdr.sock"}"#,
    },
];

/// The `herdrctl` service.
#[derive(Debug, Default)]
pub struct HerdrCtlService;

impl HerdrCtlService {
    #[must_use]
    pub fn new() -> Self {
        Self
    }
}

impl Service for HerdrCtlService {
    fn name(&self) -> &'static str {
        "herdrctl"
    }

    fn methods(&self) -> &'static [MethodSpec] {
        METHODS
    }

    /// Always: it answers while the `herdr` mux service says herdr is down.
    fn availability(&self, _: &ClientHello) -> ServiceStatus {
        ServiceStatus::available()
    }

    fn open(&self, method: &str, ctx: &StreamCtx) -> Result<Value, WireError> {
        let backend = Backend::parse(ctx.args());
        match method {
            "status" => status(ctx, backend),
            "start" => start(ctx, backend),
            other => Err(WireError::new(
                ErrorCode::UnknownMethod,
                format!("herdrctl has no method {other}"),
            )),
        }
    }
}

/// The socket path the client's HELLO names for `backend`, or why there is none.
fn socket_of(ctx: &StreamCtx, backend: Backend) -> Result<std::path::PathBuf, WireError> {
    let resolved = match backend {
        Backend::Herdr => herdr::HerdrBackend::new().resolve(ctx.hello()),
        Backend::Rex => RexBackend::new().resolve(ctx.hello()),
        Backend::Core => HcBackend::new().resolve(ctx.hello()),
    };
    resolved.map_err(|reason| WireError::new(ErrorCode::BadRequest, reason))
}

fn status(ctx: &StreamCtx, backend: Backend) -> Result<Value, WireError> {
    let path = socket_of(ctx, backend)?;
    let running = std::fs::metadata(&path).is_ok_and(|m| m.file_type().is_socket());
    Ok(json!({"running": running, "socket": path.display().to_string()}))
}

fn start(ctx: &StreamCtx, backend: Backend) -> Result<Value, WireError> {
    let path = socket_of(ctx, backend)?;
    if std::fs::metadata(&path).is_ok_and(|m| m.file_type().is_socket()) {
        return Ok(
            json!({"running": true, "started": false, "socket": path.display().to_string()}),
        );
    }
    match backend {
        Backend::Herdr => start_herdr(ctx, &path),
        Backend::Rex => start_rex(ctx, &path),
        Backend::Core => start_core(ctx, &path),
    }
}

/// Runs `herdr server` for the HELLO's session and waits for `path`.
///
/// A machine that *pins* an explicit socket (the machine's setting) cannot be
/// started this way: `herdr server` binds the default socket for the session,
/// so a start would spawn a stray server at a path the app does not look at,
/// then time out waiting for the pinned one. It is refused with the reason,
/// the same treatment rex gets.
fn start_herdr(ctx: &StreamCtx, path: &std::path::Path) -> Result<Value, WireError> {
    if ctx
        .hello()
        .herdr
        .socket
        .as_deref()
        .is_some_and(|s| !s.is_empty())
    {
        return Err(WireError::new(
            ErrorCode::BadRequest,
            "this machine pins a herdr socket; `herdr server` binds the default socket instead. Start herdr by hand, or clear the socket path in the machine's settings."
                .to_string(),
        ));
    }
    let home = ctx.home();
    let binary = locate_herdr(home)?;
    let session = &ctx.hello().herdr.session;
    let mut command = Command::new(&binary);
    // Only a named session gets `--session`: the default one is what a bare
    // `herdr server` serves, and passing it would be noise.
    if session != "default" {
        if !herdr::is_safe_session(session) {
            return Err(WireError::new(
                ErrorCode::BadRequest,
                format!("invalid herdr session name {session:?}"),
            ));
        }
        command.args(["--session", session]);
    }
    command.arg("server");
    spawn_detached(command, "herdr")?;
    wait_for_socket(ctx, path, "herdr")
}

/// Runs `rex server run` and waits for `path`.
///
/// A bare `rex server run` binds the socket rex derives from the host's
/// environment — the same derived path the rex backend probes — so the started
/// server lands where the app looks. A machine that *pins* an explicit socket
/// (the machine's setting) cannot be started that way: the bare command would
/// bind the derived socket, not the pinned one, so it is refused with the
/// reason rather than started somewhere the app does not look.
///
/// The invocation is `rex server run` detached (the capture script and the
/// spike both ran it this way on a socket; whether it daemonises on its own was
/// not verified here, so it is spawned the same detached way `herdr server` is).
fn start_rex(ctx: &StreamCtx, path: &std::path::Path) -> Result<Value, WireError> {
    if ctx
        .hello()
        .herdr
        .socket
        .as_deref()
        .is_some_and(|s| !s.is_empty())
    {
        return Err(WireError::new(
            ErrorCode::BadRequest,
            "this machine pins a rex socket; a bare `rex server run` would bind the socket rex derives instead. Start rex by hand, or clear the socket path in the machine's settings.".to_string(),
        ));
    }
    let home = ctx.home();
    let binary = locate_rex(home)?;
    let mut command = Command::new(&binary);
    command.args(["server", "run"]);
    spawn_detached(command, "rex")?;
    wait_for_socket(ctx, path, "rex")
}

/// Runs `hc server start` and waits for `path`.
///
/// `hc server start` starts a stopped core with this process's environment and
/// returns once it is up; it binds the socket the core derives from `HC_SOCKET`,
/// the config file and the runtime folder. A machine that pins a socket gets
/// `HC_SOCKET` set to it, so the core binds where the app looks.
fn start_core(ctx: &StreamCtx, path: &std::path::Path) -> Result<Value, WireError> {
    let home = ctx.home();
    let binary = locate_core(home)?;
    let mut command = Command::new(&binary);
    command.args(["server", "start"]);
    // A second core on this host (`HC_SESSION`) is the machine's session.
    let session = &ctx.hello().herdr.session;
    if !crate::backend::hc::is_session_name(session) {
        return Err(WireError::new(
            ErrorCode::BadRequest,
            format!("invalid herdr-core session name {session:?}"),
        ));
    }
    // Always set: the core would otherwise take the session from this process's
    // own environment, which is not what the machine says.
    command.env("HC_SESSION", session);
    if ctx
        .hello()
        .herdr
        .socket
        .as_deref()
        .is_some_and(|s| !s.is_empty())
    {
        command.env("HC_SOCKET", path);
    }
    spawn_detached(command, "herdr-core")?;
    wait_for_socket(ctx, path, "herdr-core")
}

/// Spawns `command` detached: its own process group, no inherited descriptors,
/// so it outlives this stream and the `serve` process, and nothing of the wire
/// reaches it.
///
/// The child is reaped on a background thread: dropping it without waiting
/// leaves a zombie until `serve` exits, and a start pressed repeatedly would
/// accumulate them. The thread is detached (it only waits on this one child
/// and ends when the child does), so it costs nothing while the server runs.
fn spawn_detached(mut command: Command, what: &str) -> Result<(), WireError> {
    let mut child = command
        .process_group(0)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|e| {
            WireError::new(ErrorCode::Failed, format!("{what} did not start: {e}")).retryable()
        })?;
    std::thread::spawn(move || {
        let _ = child.wait();
    });
    Ok(())
}

/// Waits up to [`START_TIMEOUT`] for `path` to be a socket. The stream's own
/// sleep ends early when the client left, so a phone that gave up stops the
/// wait (the server keeps running; it is detached).
fn wait_for_socket(
    ctx: &StreamCtx,
    path: &std::path::Path,
    what: &str,
) -> Result<Value, WireError> {
    let deadline = Instant::now() + START_TIMEOUT;
    while Instant::now() < deadline {
        if std::fs::metadata(path).is_ok_and(|m| m.file_type().is_socket()) {
            return Ok(
                json!({"running": true, "started": true, "socket": path.display().to_string()}),
            );
        }
        if !ctx.sleep(POLL_EVERY) {
            // The client ended or reset the stream. The server is starting;
            // this call just will not answer it.
            return Err(WireError::new(
                ErrorCode::Cancelled,
                format!("the client left before {what} started"),
            ));
        }
    }
    Err(WireError::new(
        ErrorCode::Failed,
        format!(
            "{what} did not start in time (no socket at {} after 15 s)",
            path.display()
        ),
    )
    .retryable())
}

/// The herdr binary to run: `$HERDR_MOBILE_HERDR`, else the first `herdr` in
/// the usual places (the same search the keeper's pane uses).
fn locate_herdr(home: &std::path::Path) -> Result<std::path::PathBuf, WireError> {
    locate("herdr", "HERDR_MOBILE_HERDR", home, "herdr")
}

/// The rex binary to run: the first `rex` in the usual places (the same search
/// the keeper's pane uses). There is no `HERDR_MOBILE_REX`: rex is one binary
/// with no keeper-specific variant to point at.
fn locate_rex(home: &std::path::Path) -> Result<std::path::PathBuf, WireError> {
    locate("rex", "", home, "rex")
}

/// The herdr-core command to run: `hc`, else `herdr-core` (the same program;
/// the desktop app's installer puts both in `~/.local/bin`).
fn locate_core(home: &std::path::Path) -> Result<std::path::PathBuf, WireError> {
    locate("hc", "", home, "herdr-core").or_else(|_| locate("herdr-core", "", home, "herdr-core"))
}

/// Finds `name`: `env_var` when it names an executable, else the first `name` in
/// the usual places. The error names `what` as not installed.
fn locate(
    name: &str,
    env_var: &str,
    home: &std::path::Path,
    what: &str,
) -> Result<std::path::PathBuf, WireError> {
    if !env_var.is_empty() {
        if let Some(h) = std::env::var_os(env_var).filter(|h| !h.is_empty()) {
            let path = std::path::PathBuf::from(h);
            if is_executable(&path) {
                return Ok(path);
            }
        }
    }
    let dirs = keeper::search::dirs(&std::env::var("PATH").unwrap_or_default(), home);
    keeper::search::which(name, &dirs).ok_or_else(|| {
        WireError::new(
            ErrorCode::Unavailable,
            format!("{what} is not installed on this machine"),
        )
    })
}

fn is_executable(path: &std::path::Path) -> bool {
    std::fs::metadata(path).is_ok_and(|m| m.is_file() && m.permissions().mode() & 0o111 != 0)
}
