//! rex as a [`Backend`]: machines whose agents run in rex blocks instead of
//! herdr panes. The backend speaks herdr's vocabulary to the app (so the app
//! needs no second model) and rex's `rex.control.v1` to the server: JSON over a
//! WebSocket on rex's local unix socket, reached through the one SSH exec
//! channel to `herdr-host serve`, which is what rex itself recommends for
//! remote use. No port, no token, no second connection per machine.
//!
//! Mapping: workspace = rex session, tab = window, pane = terminal block.
//! Status is the program's own word (OSC 7501 `program_status`), not parsed
//! from the screen; a pane no program reports on is `unknown`.
//!
//! # What the spike measured (rex 0.1.0-preview.21, API revision 18)
//!
//! Full numbers and the scene: `docs/research/rex/spike.md`.
//!
//! - **hello** must carry `api_revision` (else rex treats the client as
//!   revision 0 and `format` ignores `max_bytes`); `welcome.api_server_revision`
//!   is 18. Requests carry their arguments in `payload`; `block.method` takes the
//!   short method name and its own `args`. After `session.bootstrap` with
//!   `event_scope: "all"` every session answers without `session.attach`.
//! - **`blob_read.offset`** counts bytes of the UTF-8 output (`total` too);
//!   `max_bytes` counts the escaped JSON, so a read can end short of `eof`.
//!   Reading from `total - N` returns the tail; an offset inside a character
//!   begins with U+FFFD.
//! - **`format vt`** is line-oriented (`\r\n`; SGR, `CSI n C` blanks and
//!   `CSI n X` erases, no cursor positioning), so colour is served; no text
//!   fallback is needed. Trailing blank rows are not output.
//! - **`client.key`** names are W3C (`escape`, `arrow_up`, `key_g`, `digit_1`);
//!   a printable key needs `text`.
//! - **`block.event paste`** wraps the text in bracketed-paste markers only when
//!   the program turned them on.
//! - **Cost**: `format {max_bytes:1}` on ~100,000 lines is 15 to 35 ms, and
//!   stores the output as a compressed blob server-side.
//! - **Agents**: Claude Code reports idle, working and blocked/permission with
//!   its message; omp reports idle and done, and its `working` is dropped by rex
//!   at once; Pi 0.87 and Codex 0.160 reported nothing.
//! - **Socket**: `$REX_RUNTIME_DIR/server.sock`, else
//!   `/run/user/<uid>/rex/server.sock` on Linux. macOS is not documented, so
//!   there the socket path must be given.

mod conn;
mod keys;
mod live;
mod methods;
mod model;
mod read;
mod translate;

use super::{Availability, Backend, BackendError, EventSource};
use crate::service::{Class, MethodKind, MethodSpec};
pub use live::{Live, Tuning};
use serde_json::Value;
use std::collections::HashMap;
use std::os::unix::fs::FileTypeExt;
use std::path::{Path, PathBuf};
use std::sync::{Arc, LazyLock, Mutex, MutexGuard, PoisonError, Weak};
use wire::{ClientHello, HerdrHello};

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

/// The longest path a unix socket address holds (`sun_path` is 108 with its NUL).
const MAX_SOCKET_PATH: usize = 107;

/// The rex socket `socket` names (the machine's setting), else the one rex
/// itself listens on.
///
/// # Errors
/// The reason, when the path is unusable or there is no default to look for.
pub fn socket_path(socket: Option<&str>, runtime_dirs: &RuntimeDirs) -> Result<PathBuf, String> {
    if let Some(s) = socket.filter(|s| !s.is_empty()) {
        if !s.starts_with('/') || s.contains('\0') {
            return Err("rex socket path must be absolute".to_string());
        }
        if s.len() > MAX_SOCKET_PATH {
            return Err(format!("rex socket path is over {MAX_SOCKET_PATH} bytes"));
        }
        return Ok(PathBuf::from(s));
    }
    let candidates = runtime_dirs.candidates();
    if candidates.is_empty() {
        return Err("set the rex socket path in the machine's settings".to_string());
    }
    // The first that is there; else the likeliest, for the message.
    Ok(candidates
        .iter()
        .find(|p| std::fs::metadata(p).is_ok_and(|m| m.file_type().is_socket()))
        .unwrap_or(&candidates[0])
        .clone())
}

/// Where rex's socket may be, read from the environment when it is looked for.
#[derive(Clone, Debug, Default)]
pub struct RuntimeDirs {
    /// `$REX_RUNTIME_DIR` (the socket is `<dir>/server.sock`).
    pub rex_runtime_dir: Option<PathBuf>,
    /// The user's id, for `/run/user/<uid>/rex/server.sock`.
    pub uid: Option<u32>,
}

impl RuntimeDirs {
    #[must_use]
    pub fn from_env() -> Self {
        let var = |k: &str| {
            std::env::var_os(k)
                .filter(|v| !v.is_empty())
                .map(PathBuf::from)
        };
        Self {
            rex_runtime_dir: var("REX_RUNTIME_DIR"),
            // A non-login SSH session often has no XDG_RUNTIME_DIR; rex still
            // listens under /run/user/<uid> (spike, question h).
            uid: cfg!(target_os = "linux").then(|| rustix::process::getuid().as_raw()),
        }
    }

    /// The places rex's socket may be, in the order rex itself looks for it.
    ///
    /// `$XDG_RUNTIME_DIR` is deliberately not among them: the spike measured
    /// that `rex server run` ignores it and binds the uid path anyway
    /// (`docs/research/rex/spike.md`, question h), so probing it would report
    /// a running rex down — or, for a start, wait on a path rex never binds.
    fn candidates(&self) -> Vec<PathBuf> {
        let mut out = Vec::new();
        if let Some(d) = &self.rex_runtime_dir {
            out.push(d.join("server.sock"));
        }
        if let Some(uid) = self.uid {
            out.push(PathBuf::from(format!("/run/user/{uid}/rex/server.sock")));
        }
        out
    }
}

/// One rex server's shared state: the live connection, dialled on first use and
/// again after it dropped.
struct Shared {
    path: PathBuf,
    tuning: Tuning,
    slot: Mutex<Option<Arc<Live>>>,
}

impl Shared {
    fn live(&self) -> Result<Arc<Live>, BackendError> {
        let mut slot = lock(&self.slot);
        if let Some(live) = slot.as_ref().filter(|l| !l.is_dead()) {
            return Ok(Arc::clone(live));
        }
        *slot = None;
        let live = Live::dial(&self.path, self.tuning)?;
        *slot = Some(Arc::clone(&live));
        Ok(live)
    }
}

type Registry = Mutex<HashMap<PathBuf, Weak<Shared>>>;

/// Streams of one machine share one connection and one model: the mux stream
/// and the events stream look up the same `Shared` by socket path.
fn shared_for(path: &Path, tuning: Tuning) -> Arc<Shared> {
    static REGISTRY: LazyLock<Registry> = LazyLock::new(|| Mutex::new(HashMap::new()));
    let mut map = lock(&REGISTRY);
    map.retain(|_, w| w.strong_count() > 0);
    if let Some(s) = map.get(path).and_then(Weak::upgrade) {
        return s;
    }
    let s = Arc::new(Shared {
        path: path.to_path_buf(),
        tuning,
        slot: Mutex::new(None),
    });
    map.insert(path.to_path_buf(), Arc::downgrade(&s));
    s
}

/// rex, found the way rex finds its own socket.
#[derive(Clone)]
pub struct RexBackend {
    dirs: RuntimeDirs,
    tuning: Tuning,
    /// The server a backend [`bind`](Backend::bind)-ed to one stream talks to.
    bound: Option<Result<Arc<Shared>, String>>,
    /// A fixed socket (tests): the machine's setting still wins over it.
    fixed: Option<PathBuf>,
}

impl Default for RexBackend {
    fn default() -> Self {
        Self::new()
    }
}

impl RexBackend {
    /// Reads `$REX_RUNTIME_DIR` and the user id each time the socket is looked
    /// for (rex ignores `$XDG_RUNTIME_DIR`, so it is not read).
    #[must_use]
    pub fn new() -> Self {
        Self {
            dirs: RuntimeDirs::from_env(),
            tuning: Tuning::default(),
            bound: None,
            fixed: None,
        }
    }

    /// rex at `socket` whatever the environment says (tests).
    #[must_use]
    pub fn with_socket(socket: impl Into<PathBuf>) -> Self {
        Self {
            dirs: RuntimeDirs::default(),
            tuning: Tuning::default(),
            bound: None,
            fixed: Some(socket.into()),
        }
    }

    /// Tests: another poll rhythm.
    #[must_use]
    pub fn with_tuning(mut self, tuning: Tuning) -> Self {
        self.tuning = tuning;
        self
    }

    /// The socket `hello` names, or why there is none.
    ///
    /// # Errors
    /// See [`socket_path`].
    pub fn resolve(&self, hello: &ClientHello) -> Result<PathBuf, String> {
        let named = hello.herdr.socket.as_deref().filter(|s| !s.is_empty());
        match (&self.fixed, named) {
            (Some(path), None) => Ok(path.clone()),
            _ => socket_path(named, &self.dirs),
        }
    }

    fn shared(&self) -> Result<Arc<Shared>, BackendError> {
        match &self.bound {
            Some(found) => found.clone().map_err(BackendError::Unavailable),
            None => {
                let hello = ClientHello {
                    proto: wire::PROTO,
                    client: wire::ClientInfo {
                        name: String::new(),
                        version: String::new(),
                    },
                    herdr: HerdrHello::default(),
                };
                let path = self.resolve(&hello).map_err(BackendError::Unavailable)?;
                Ok(shared_for(&path, self.tuning))
            }
        }
    }

    /// The live connection, dialled if need be (tests read its state).
    ///
    /// # Errors
    /// [`BackendError`] when rex cannot be reached.
    #[doc(hidden)]
    pub fn live_for_tests(&self) -> Result<Arc<Live>, BackendError> {
        self.shared()?.live()
    }
}

static METHODS: &[MethodSpec] = &[
    MethodSpec {
        name: "mux",
        kind: MethodKind::Stream,
        class: Class::Interactive,
        summary: "Pipelined requests to rex, in herdr's request vocabulary (session.snapshot, pane.read, pane.send_keys, ...): the host sends one MSG {\"ready\":true} once rex is reachable (END error `unavailable` before it when it is not), then the client sends MSG {id,method,params,have?} per request and gets exactly one MSG per request, out of order: herdr's response object, cut down by projections[method]. rex has no worktrees, agent hooks or splits: those answer herdr's `unknown variant`. session.snapshot and pane.read answers carry seq and rows or a delta against the answer `have` names. The rex socket is the HELLO's herdr.socket (else rex's default); herdr.session is unused.",
        args_example: r#"{"session":"default","socket":null,"projections":{"pane.read":{"id":true,"error":true,"result":{"read":{"text":true,"truncated":true}}}},"delta":{"min_chars":512,"max_rows":4000,"keep":256,"keep_chars":4194304}}"#,
        result_example: "{}",
    },
    MethodSpec {
        name: "events",
        kind: MethodKind::Stream,
        class: Class::Interactive,
        summary: "rex's changes as herdr's event feed. First MSG is the acknowledgement; then one MSG per event cut down to `projection`: pane_updated, pane_agent_status_changed, pane_created/closed/exited, tab_* , workspace_*, layout_updated (rex has no output event on its control plane, so a pane read in the last 15 s is polled for screen changes while a subscriber asks for pane.updated). Optional `coalesce_ms` as for herdr.events.",
        args_example: r#"{"session":"default","socket":null,"subscriptions":[{"type":"pane.updated"}],"projection":{"event":true,"data":{"pane":{"pane_id":true,"agent_status":true}}},"coalesce_ms":250}"#,
        result_example: "{}",
    },
];

impl Backend for RexBackend {
    fn id(&self) -> &'static str {
        "rex"
    }

    fn methods(&self) -> &'static [MethodSpec] {
        METHODS
    }

    fn discover(&self, hello: &ClientHello) -> Availability {
        let path = match self.resolve(hello) {
            Ok(path) => path,
            Err(reason) => return Availability::Unavailable { reason },
        };
        match std::fs::metadata(&path) {
            Ok(meta) if meta.file_type().is_socket() => Availability::Available,
            _ => Availability::Unavailable {
                reason: format!("rex isn't running (no socket at {})", path.display()),
            },
        }
    }

    fn bind(&self, hello: &ClientHello) -> Self {
        let bound = self
            .resolve(hello)
            .map(|path| shared_for(&path, self.tuning));
        Self {
            bound: Some(bound),
            ..self.clone()
        }
    }

    fn call(&self, request: &Value) -> Result<Value, BackendError> {
        let live = self.shared()?.live()?;
        methods::dispatch(&live, request)
    }

    fn subscribe(&self, request: &Value) -> Result<Box<dyn EventSource>, BackendError> {
        let live = self.shared()?.live()?;
        Ok(Box::new(live.subscribe(request)))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::net::UnixListener;

    fn dirs(tmp: &Path) -> RuntimeDirs {
        RuntimeDirs {
            rex_runtime_dir: Some(tmp.join("rexrt")),
            uid: Some(4242),
        }
    }

    #[test]
    fn the_machines_socket_wins_and_must_be_a_usable_absolute_path() {
        let d = RuntimeDirs::default();
        assert_eq!(
            socket_path(Some("/run/x/rex.sock"), &d),
            Ok(PathBuf::from("/run/x/rex.sock"))
        );
        for bad in ["rex.sock", "./rex.sock", "/a\0b"] {
            assert_eq!(
                socket_path(Some(bad), &d),
                Err("rex socket path must be absolute".to_string()),
                "{bad:?}"
            );
        }
        let long = format!("/{}", "a".repeat(MAX_SOCKET_PATH));
        assert_eq!(
            socket_path(Some(&long), &d),
            Err(format!("rex socket path is over {MAX_SOCKET_PATH} bytes"))
        );
        // An empty setting is no setting.
        assert_eq!(
            socket_path(Some(""), &d),
            Err("set the rex socket path in the machine's settings".to_string())
        );
    }

    #[test]
    fn the_default_socket_is_the_first_candidate_that_is_a_socket() {
        let tmp = tempfile::tempdir().expect("tmp");
        let d = dirs(tmp.path());
        // Nothing there: the first candidate names it in the message.
        assert_eq!(
            socket_path(None, &d),
            Ok(tmp.path().join("rexrt/server.sock"))
        );
        // The runtime-dir candidate wins when it is the socket.
        std::fs::create_dir_all(tmp.path().join("rexrt")).expect("dir");
        let _l = UnixListener::bind(tmp.path().join("rexrt/server.sock")).expect("bind");
        assert_eq!(
            socket_path(None, &d),
            Ok(tmp.path().join("rexrt/server.sock"))
        );
        // A file that is not a socket does not count.
        drop(_l);
        std::fs::remove_file(tmp.path().join("rexrt/server.sock")).expect("remove");
        std::fs::write(tmp.path().join("rexrt/server.sock"), "").expect("file");
        // The uid path is next, but it is not this machine's, so the first
        // candidate still names it.
        assert_eq!(
            socket_path(None, &d),
            Ok(tmp.path().join("rexrt/server.sock"))
        );
    }

    #[test]
    fn without_a_runtime_dir_the_uid_path_is_looked_at() {
        let d = RuntimeDirs {
            uid: Some(1000),
            ..RuntimeDirs::default()
        };
        assert_eq!(
            socket_path(None, &d),
            Ok(PathBuf::from("/run/user/1000/rex/server.sock"))
        );
    }

    #[test]
    fn with_no_place_to_look_the_message_asks_for_a_path() {
        assert_eq!(
            socket_path(None, &RuntimeDirs::default()),
            Err("set the rex socket path in the machine's settings".to_string())
        );
    }
}
