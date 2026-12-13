//! herdr-core as a [`Backend`]: machines that run the Herdr desktop app's
//! daemon (`herdr-core serve`, command `hc`) instead of the herdr TUI's server.
//! The backend speaks herdr's vocabulary to the app (so the app needs no
//! second model) and herdr-core's JSON-RPC to the core: one JSON message per
//! line on its local unix socket, reached through the one SSH exec channel to
//! `herdr-host serve`. No port, no token, no second connection per machine.
//!
//! Mapping: workspace = the desktop app's space, tab = its tab, pane = a
//! terminal (its address, `t7`). The core runs flat terminals; the app's spaces
//! and tabs are the document `herdr-app` and the labels `herdr.space` and
//! `herdr.tab` (`model.rs`). Status is the program's own word (OSC 7501), never
//! read from the screen; a terminal no program reports on is `unknown`.
//!
//! What the core answers differently, measured on herdr-core 0.1.23:
//!
//! - **No events for the screen.** The subscription carries status, title,
//!   labels, size, the foreground program and document changes, but no output.
//!   A viewer attached to a terminal is sent its output, so a pane that is read
//!   is watched through an observing attach and its output is a `pane_updated`
//!   (`watch.rs`); a pane that cannot be streamed is polled.
//! - **Colour comes from a viewer's first paint.** `terminal.read` is text only;
//!   an ANSI `pane.read` reads the paint of an observing attach (`vt.rs`).
//! - **`terminal.send` always presses Enter** (after the person's draft is out
//!   of the way, up to 60 s) and `terminal.keys` takes key names; text typed
//!   without Enter goes in through `terminal.attach` as raw input (`rpc.rs`).
//! - **Closing a pane ends its terminal.** The desktop app, when it runs, drops
//!   the pane from its layout; when it does not, the layout keeps the stale
//!   entry and the board ignores it (it lists live terminals only).
//! - **Socket**: `HC_SOCKET`, else `socket` in `~/.config/herdr-core/config.toml`,
//!   else `$XDG_RUNTIME_DIR/herdr-core/default.sock` (`<session>.sock` for a named core session; `/run/user/<uid>` when the
//!   variable is unset, as for a non-login SSH session), else under the state
//!   folder. One of them, as the core picks one.

mod live;
mod methods;
mod model;
mod read;
mod rpc;
mod session;
mod vt;
mod watch;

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

/// Whether `session` can name a core session: the app's own rule for session
/// names, and not a folder reference (the core refuses `.` and `..`).
#[must_use]
pub fn is_session_name(session: &str) -> bool {
    super::herdr::is_safe_session(session) && session != "." && session != ".."
}

/// The core socket `socket` names (the machine's setting), else the one
/// herdr-core itself listens on for `session`.
///
/// # Errors
/// The reason, when the path is unusable or there is no default to look for.
pub fn socket_path(
    socket: Option<&str>,
    session: &str,
    places: &Places,
) -> Result<PathBuf, String> {
    if let Some(s) = socket.filter(|s| !s.is_empty()) {
        if !s.starts_with('/') || s.contains('\0') {
            return Err("herdr-core socket path must be absolute".to_string());
        }
        if s.len() > MAX_SOCKET_PATH {
            return Err(format!(
                "herdr-core socket path is over {MAX_SOCKET_PATH} bytes"
            ));
        }
        return Ok(PathBuf::from(s));
    }
    if !is_session_name(session) {
        return Err(format!("invalid herdr-core session name {session:?}"));
    }
    places
        .default_socket(session)
        .ok_or_else(|| "set the herdr-core socket path in the machine's settings".to_string())
}

/// `socket = "…"` at the top of herdr-core's `config.toml`: the one setting
/// that moves the socket (a table's own `socket` key is not it).
fn config_socket(text: &str) -> Option<PathBuf> {
    for line in text.lines() {
        let line = line.trim();
        if line.starts_with('[') {
            return None;
        }
        let Some((key, value)) = line.split_once('=') else {
            continue;
        };
        if key.trim() != "socket" {
            continue;
        }
        let value = value.trim();
        let quote = value.chars().next().filter(|c| matches!(c, '"' | '\''))?;
        let inner = value[1..].split(quote).next()?;
        return (!inner.is_empty()).then(|| PathBuf::from(inner));
    }
    None
}

/// Where the core's socket may be, read from the environment when it is looked for.
#[derive(Clone, Debug, Default)]
pub struct Places {
    /// `$HC_SOCKET`: the socket itself.
    pub hc_socket: Option<PathBuf>,
    /// `$XDG_RUNTIME_DIR`.
    pub runtime_dir: Option<PathBuf>,
    /// `/run/user/<uid>`, when that folder exists: where the core puts its
    /// socket when there is no `$XDG_RUNTIME_DIR` (a non-login SSH session).
    pub run_user_dir: Option<PathBuf>,
    /// `$XDG_CONFIG_HOME`, else `~/.config`: where `herdr-core/config.toml` is.
    pub config_home: Option<PathBuf>,
    /// `$XDG_STATE_HOME`, else `~/.local/state`: where the core falls back to.
    pub state_home: Option<PathBuf>,
}

impl Places {
    #[must_use]
    pub fn from_env() -> Self {
        let var = |k: &str| {
            std::env::var_os(k)
                .filter(|v| !v.is_empty())
                .map(PathBuf::from)
        };
        let home = var("HOME");
        Self {
            hc_socket: var("HC_SOCKET"),
            runtime_dir: var("XDG_RUNTIME_DIR"),
            run_user_dir: Some(PathBuf::from(format!(
                "/run/user/{}",
                rustix::process::getuid().as_raw()
            )))
            .filter(|p| p.is_dir()),
            config_home: var("XDG_CONFIG_HOME")
                .or_else(|| home.as_ref().map(|h| h.join(".config"))),
            state_home: var("XDG_STATE_HOME")
                .or_else(|| home.as_ref().map(|h| h.join(".local/state"))),
        }
    }

    /// Where the core listens, picked as the core picks: `$HC_SOCKET`, else
    /// `socket` in its config, else the runtime folder (`$XDG_RUNTIME_DIR`,
    /// else `/run/user/<uid>`, else beside the state). Each step excludes the
    /// next, so there is exactly one place to look.
    fn default_socket(&self, session: &str) -> Option<PathBuf> {
        let configured = self.config_home.as_ref().and_then(|config| {
            let text = std::fs::read_to_string(config.join("herdr-core/config.toml")).ok()?;
            config_socket(&text)
        });
        if let Some(socket) = self.hc_socket.clone().or(configured) {
            return Some(socket);
        }
        match self
            .runtime_dir
            .clone()
            .or_else(|| self.run_user_dir.clone())
        {
            Some(run) => Some(run.join(format!("herdr-core/{session}.sock"))),
            None => self
                .state_home
                .as_ref()
                .map(|s| s.join(format!("herdr-core/{session}/{session}.sock"))),
        }
    }
}

/// One core's shared state: the live subscription, dialled on first use and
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

/// Streams of one machine share one subscription and one model: the mux stream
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

/// herdr-core, found the way herdr-core finds its own socket.
#[derive(Clone)]
pub struct HcBackend {
    places: Places,
    tuning: Tuning,
    /// The core a backend [`bind`](Backend::bind)-ed to one stream talks to.
    bound: Option<Result<Arc<Shared>, String>>,
    /// A fixed socket (tests): the machine's setting still wins over it.
    fixed: Option<PathBuf>,
}

impl Default for HcBackend {
    fn default() -> Self {
        Self::new()
    }
}

impl HcBackend {
    /// Reads the environment each time the socket is looked for.
    #[must_use]
    pub fn new() -> Self {
        Self {
            places: Places::from_env(),
            tuning: Tuning::default(),
            bound: None,
            fixed: None,
        }
    }

    /// The core at `socket` whatever the environment says (tests).
    #[must_use]
    pub fn with_socket(socket: impl Into<PathBuf>) -> Self {
        Self {
            places: Places::default(),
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
            _ => socket_path(named, &hello.herdr.session, &self.places),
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

    /// The live subscription, dialled if need be (tests read its state).
    ///
    /// # Errors
    /// [`BackendError`] when the core cannot be reached.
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
        summary: "Pipelined requests to herdr-core, in herdr's request vocabulary (session.snapshot, pane.read, pane.send_keys, ...): the host sends one MSG {\"ready\":true} once herdr-core is reachable (END error `unavailable` before it when it is not), then the client sends MSG {id,method,params,have?} per request and gets exactly one MSG per request, out of order: herdr's response object, cut down by projections[method]. workspace = the desktop app's space, tab = its tab, pane = a terminal (`t7`). herdr-core has no worktrees, agent hooks or splits: those answer herdr's `unknown variant`. pane.read is plain text. session.snapshot and pane.read answers carry seq and rows or a delta against the answer `have` names. The core socket is the HELLO's herdr.socket (else the core's default); herdr.session is the core's session (`HC_SESSION`; `default` unless the machine names a second core).",
        args_example: r#"{"session":"default","socket":null,"projections":{"pane.read":{"id":true,"error":true,"result":{"read":{"text":true,"truncated":true}}}},"delta":{"min_chars":512,"max_rows":4000,"keep":256,"keep_chars":4194304}}"#,
        result_example: "{}",
    },
    MethodSpec {
        name: "events",
        kind: MethodKind::Stream,
        class: Class::Interactive,
        summary: "herdr-core's changes as herdr's event feed. First MSG is the acknowledgement; then one MSG per event cut down to `projection`: pane_updated, pane_agent_status_changed, pane_created/closed, tab_*, workspace_*, layout_updated (the core has no output event, so a pane read in the last 15 s is polled for screen changes while a subscriber asks for pane.updated). Optional `coalesce_ms` as for herdr.events.",
        args_example: r#"{"session":"default","socket":null,"subscriptions":[{"type":"pane.updated"}],"projection":{"event":true,"data":{"pane":{"pane_id":true,"agent_status":true}}},"coalesce_ms":250}"#,
        result_example: "{}",
    },
];

impl Backend for HcBackend {
    fn id(&self) -> &'static str {
        "core"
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
                reason: format!("herdr-core isn't running (no socket at {})", path.display()),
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

    fn places() -> Places {
        Places {
            runtime_dir: Some("/run/user/1000".into()),
            ..Places::default()
        }
    }

    #[test]
    fn the_machines_setting_wins_and_must_be_absolute() {
        assert_eq!(
            socket_path(Some("/tmp/hc.sock"), "default", &places()),
            Ok(PathBuf::from("/tmp/hc.sock"))
        );
        assert!(socket_path(Some("hc.sock"), "default", &places()).is_err());
        assert!(socket_path(Some(&format!("/{}", "a".repeat(120))), "default", &places()).is_err());
        // Empty means unset.
        assert_eq!(
            socket_path(Some(""), "default", &places()),
            Ok(PathBuf::from("/run/user/1000/herdr-core/default.sock"))
        );
    }

    #[test]
    fn the_runtime_folder_is_the_variable_else_the_users_run_folder_else_the_state_folder() {
        let p = Places {
            run_user_dir: Some("/run/user/1001".into()),
            state_home: Some("/home/me/.local/state".into()),
            ..Places::default()
        };
        assert_eq!(
            socket_path(None, "default", &p),
            Ok(PathBuf::from("/run/user/1001/herdr-core/default.sock"))
        );
        // The variable wins, and the user's folder is then not a second guess.
        let p = Places {
            runtime_dir: Some("/tmp/run".into()),
            ..p
        };
        assert_eq!(
            p.default_socket("default"),
            Some(PathBuf::from("/tmp/run/herdr-core/default.sock"))
        );
        // No runtime folder at all (macOS): beside the state.
        let p = Places {
            state_home: Some("/home/me/.local/state".into()),
            ..Places::default()
        };
        assert_eq!(
            socket_path(None, "default", &p),
            Ok(PathBuf::from(
                "/home/me/.local/state/herdr-core/default/default.sock"
            ))
        );
        assert!(socket_path(None, "default", &Places::default()).is_err());
    }

    #[test]
    fn a_named_session_has_its_own_socket_and_a_bad_name_is_refused() {
        assert_eq!(
            socket_path(None, "scratch", &places()),
            Ok(PathBuf::from("/run/user/1000/herdr-core/scratch.sock"))
        );
        let p = Places {
            state_home: Some("/s".into()),
            ..Places::default()
        };
        assert_eq!(
            socket_path(None, "scratch", &p),
            Ok(PathBuf::from("/s/herdr-core/scratch/scratch.sock"))
        );
        for bad in ["", "..", ".", "a/b", "a b", "$(x)"] {
            assert!(socket_path(None, bad, &places()).is_err(), "{bad:?}");
        }
        // A pinned socket is the machine's word, whatever the session.
        assert_eq!(
            socket_path(Some("/x.sock"), "scratch", &places()),
            Ok(PathBuf::from("/x.sock"))
        );
    }

    #[test]
    fn hc_socket_and_the_config_move_the_socket() {
        let dir = tempfile::tempdir().expect("dir");
        std::fs::create_dir_all(dir.path().join("herdr-core")).expect("mkdir");
        std::fs::write(
            dir.path().join("herdr-core/config.toml"),
            "notes = false\nsocket = \"/srv/hc/core.sock\"\n[machines]\nsocket = \"/no\"\n",
        )
        .expect("config");
        let p = Places {
            config_home: Some(dir.path().to_path_buf()),
            ..places()
        };
        assert_eq!(
            socket_path(None, "default", &p),
            Ok(PathBuf::from("/srv/hc/core.sock"))
        );
        let p = Places {
            hc_socket: Some("/x/env.sock".into()),
            ..p
        };
        assert_eq!(
            socket_path(None, "default", &p),
            Ok(PathBuf::from("/x/env.sock"))
        );
    }

    #[test]
    fn only_a_top_level_socket_key_counts() {
        assert_eq!(
            config_socket("socket = '/a.sock'\n"),
            Some(PathBuf::from("/a.sock"))
        );
        assert_eq!(config_socket("[x]\nsocket = \"/a.sock\"\n"), None);
        assert_eq!(config_socket("socket = \"\"\n"), None);
        assert_eq!(config_socket("sockets = \"/a.sock\"\n"), None);
    }

    #[test]
    fn discover_names_herdr_core_and_the_path_when_there_is_no_socket() {
        let backend = HcBackend::with_socket("/nonexistent/hc.sock");
        let hello = ClientHello {
            proto: wire::PROTO,
            client: wire::ClientInfo {
                name: String::new(),
                version: String::new(),
            },
            herdr: HerdrHello::default(),
        };
        assert_eq!(
            backend.discover(&hello),
            Availability::Unavailable {
                reason: "herdr-core isn't running (no socket at /nonexistent/hc.sock)".to_string()
            }
        );
    }

    // ---- fuzz ----

    use crate::backend::testrng::Rng;

    const TEXT: &[&str] = &[
        "socket",
        " = ",
        "=",
        "\"",
        "'",
        "/a/b.sock",
        "\n",
        "[x]",
        "[",
        "#",
        "\u{e9}",
        "\u{1f600}",
        "\r",
        "\t",
        "x",
        "..",
        "/",
        "\0",
    ];

    fn text(rng: &mut Rng) -> String {
        (0..rng.below(14)).map(|_| *rng.pick(TEXT)).collect()
    }

    #[test]
    fn fuzz_a_config_file_never_panics_and_a_socket_it_names_is_never_empty() {
        for seed in 0..6000u64 {
            let mut rng = Rng::new(seed);
            let t = text(&mut rng);
            if let Some(p) = config_socket(&t) {
                assert!(!p.as_os_str().is_empty(), "seed {seed}: {t:?}");
            }
        }
    }

    #[test]
    fn fuzz_a_socket_is_found_or_refused_and_an_explicit_one_is_checked() {
        for seed in 0..6000u64 {
            let mut rng = Rng::new(seed);
            let (socket, session) = (text(&mut rng), text(&mut rng));
            let places = Places {
                hc_socket: rng.chance(3).then(|| PathBuf::from(text(&mut rng))),
                runtime_dir: rng.chance(2).then(|| PathBuf::from("/run/u")),
                run_user_dir: rng.chance(2).then(|| PathBuf::from("/run/user/1")),
                config_home: None,
                state_home: rng.chance(2).then(|| PathBuf::from("/s")),
            };
            let got = socket_path(rng.chance(2).then_some(socket.as_str()), &session, &places);
            if let Ok(p) = &got {
                assert!(!p.as_os_str().is_empty(), "seed {seed}");
            }
            // An explicit socket is absolute, short and has no NUL, or it is refused.
            if !socket.is_empty() && (!socket.starts_with('/') || socket.contains('\0')) {
                assert!(
                    socket_path(Some(&socket), "default", &places).is_err(),
                    "seed {seed}: {socket:?}"
                );
            }
            // A session that is a path component is never built into a path.
            if !is_session_name(&session) {
                assert!(
                    socket_path(None, &session, &places).is_err(),
                    "seed {seed}: {session:?}"
                );
            }
        }
    }
}
