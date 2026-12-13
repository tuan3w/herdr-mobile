//! The real `herdr-host serve` binary and its `herdrctl` service: `status`
//! reports whether the HELLO's socket exists, `start` runs a `herdr` binary
//! (here: `HERDR_MOBILE_HERDR`, a script that binds the socket) and waits for
//! it. The service is offered in the HELLO even while the `herdr` mux service
//! says herdr is down, because bringing it back is the point.

mod common;

use common::{client_hello, Client};
use serde_json::json;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, Command, Stdio};
use std::time::{Duration, Instant};
use wire::ErrorCode;

struct Serve {
    child: Child,
    client: Client<ChildStdin>,
}

/// Spawns `herdr-host serve` with `HOME`/`XDG_CONFIG_HOME` in `home`/`xdg` and
/// `HERDR_MOBILE_HERDR` at `herdr` (when given), for session `session`. With
/// `empty_path` the process gets an empty `PATH`, so the herdr search finds
/// nothing (a machine with a real herdr installed must not make the
/// "no binary" test pass or fail by accident).
fn serve(
    home: &Path,
    xdg: &Path,
    session: &str,
    herdr: Option<&Path>,
    empty_path: bool,
    socket: Option<&str>,
) -> Serve {
    let mut command = Command::new(env!("CARGO_BIN_EXE_herdr-host"));
    command
        .arg("serve")
        .env("HOME", home)
        .env("XDG_CONFIG_HOME", xdg)
        .env_remove("HERDR_SOCKET_PATH")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::inherit());
    if empty_path {
        command.env("PATH", "");
    }
    match herdr {
        Some(h) => {
            command.env("HERDR_MOBILE_HERDR", h);
        }
        None => {
            command.env_remove("HERDR_MOBILE_HERDR");
        }
    }
    let mut child = command.spawn().expect("spawn herdr-host serve");
    let stdin = child.stdin.take().expect("stdin");
    let stdout = child.stdout.take().expect("stdout");
    let mut hello = client_hello(None);
    hello.herdr.session = session.to_string();
    hello.herdr.socket = socket.map(str::to_string);
    let client = Client::connect(stdout, stdin, &hello);
    Serve { child, client }
}

impl Serve {
    /// Closes stdin, stops the detached fake the start tests spawned (its pid
    /// is in `pidfile`), and returns the exit code, killing the process (our
    /// own child) if it does not leave within the deadline.
    fn finish(self, pidfile: Option<&Path>) -> Option<i32> {
        let Self { mut child, client } = self;
        drop(client);
        stop_fake(pidfile);
        let deadline = Instant::now() + Duration::from_secs(10);
        loop {
            if let Some(status) = child.try_wait().expect("wait") {
                return status.code();
            }
            if Instant::now() > deadline {
                let _ = child.kill();
                let _ = child.wait();
                return None;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
    }
}

/// Stops the detached fake the start tests spawned, by the pid its script
/// wrote. It is a process the test caused (spawned detached on purpose, to
/// prove the detach), so the test owns stopping it; leaving it would orphan a
/// process holding a socket in a deleted temp dir on every run.
fn stop_fake(pidfile: Option<&Path>) {
    let Some(pidfile) = pidfile else { return };
    let Ok(text) = std::fs::read_to_string(pidfile) else {
        return;
    };
    let pid = text.trim();
    if pid.is_empty() || !pid.bytes().all(|b| b.is_ascii_digit()) {
        return;
    }
    // Our own child (the fake the test caused); a stale pid reused by another
    // process is not ours to kill, so the signal is best-effort and ignored.
    let _ = Command::new("kill").arg(pid).status();
    let _ = std::fs::remove_file(pidfile);
}

/// A `herdr` stand-in: `server` binds `SOCKET` (the path the HELLO names) and
/// stays; any other call exits 0. Written executable; returns its path. With
/// `pidfile`, the script writes the pid of the process it binds (so the test
/// can stop it: it is spawned detached, to prove the detach).
fn fake_herdr(dir: &Path, socket: &Path, pidfile: Option<&Path>) -> PathBuf {
    let path = dir.join("herdr");
    let pid = match pidfile {
        Some(p) => format!("echo $$ > {}\n  ", p.display()),
        None => String::new(),
    };
    let script = format!(
        "#!/bin/sh\n# fake herdr for the herdrctl test\nif [ \"$1\" = server ]; then\n  {pid}exec {} {}\nfi\nexit 0\n",
        testkit::bin("fake-herdr").display(),
        socket.display()
    );
    std::fs::write(&path, script).expect("write the fake herdr");
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).expect("chmod");
    path
}

/// A `rex` stand-in: `server run` binds `$REX_RUNTIME_DIR/server.sock` and
/// stays; any other call exits 0. Written executable; returns its path. This is
/// what a bare `rex server run` does (bind the derived socket), so the start
/// test proves the start lands where the rex backend looks. With `pidfile`,
/// the script writes the pid of the process it binds.
fn fake_rex(dir: &Path, pidfile: Option<&Path>) -> PathBuf {
    let path = dir.join("rex");
    let pid = match pidfile {
        Some(p) => format!("echo $$ > {}\n  ", p.display()),
        None => String::new(),
    };
    let script = format!(
        "#!/bin/sh\n# fake rex for the herdrctl test\nif [ \"$1\" = server ]; then\n  d=\"${{REX_RUNTIME_DIR:-}}\"\n  [ -n \"$d\" ] || exit 1\n  mkdir -p \"$d\"\n  {pid}exec {} \"$d/server.sock\"\nfi\nexit 0\n",
        testkit::bin("fake-rex").display()
    );
    std::fs::write(&path, script).expect("write the fake rex");
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).expect("chmod");
    path
}

/// Spawns `herdr-host serve` with `REX_RUNTIME_DIR` at `runtime` so the rex
/// backend looks for `<runtime>/server.sock` (the path a bare `rex server run`
/// binds), `PATH` at `path` (where a fake `rex` stands), and `rex_socket` as the
/// machine's pinned socket (when set, in the HELLO).
fn serve_rex(home: &Path, runtime: &Path, path: &str, rex_socket: Option<&str>) -> Serve {
    let mut command = Command::new(env!("CARGO_BIN_EXE_herdr-host"));
    command
        .arg("serve")
        .env("HOME", home)
        .env("XDG_CONFIG_HOME", home.join("xdg"))
        .env("REX_RUNTIME_DIR", runtime)
        .env("PATH", path)
        .env_remove("HERDR_SOCKET_PATH")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::inherit());
    let mut child = command.spawn().expect("spawn herdr-host serve");
    let stdin = child.stdin.take().expect("stdin");
    let stdout = child.stdout.take().expect("stdout");
    let mut hello = client_hello(None);
    hello.herdr.socket = rex_socket.map(str::to_string);
    let client = Client::connect(stdout, stdin, &hello);
    Serve { child, client }
}

#[test]
fn rex_status_says_running_false_with_the_derived_socket_when_rex_is_down() {
    let home = tempfile::tempdir().expect("home");
    let runtime = tempfile::tempdir().expect("runtime");
    // Empty PATH: nothing to find, and rex is not running (no socket).
    let mut s = serve_rex(home.path(), runtime.path(), "", None);
    let id = s
        .client
        .open("herdrctl", "status", &json!({"backend": "rex"}), false);
    let answer = s.client.msg(id);
    s.client.ended(id).expect("clean end");
    assert_eq!(answer["running"], json!(false));
    assert_eq!(
        answer["socket"],
        json!(runtime.path().join("server.sock").display().to_string()),
        "the derived socket the rex backend looks for"
    );
    assert_eq!(s.finish(None), Some(0));
}

#[test]
fn rex_status_says_running_true_when_the_derived_socket_exists() {
    let home = tempfile::tempdir().expect("home");
    let runtime = tempfile::tempdir().expect("runtime");
    let socket = runtime.path().join("server.sock");
    // A rex already listening on the derived socket.
    let mut fake = Command::new(testkit::bin("fake-rex"))
        .arg(&socket)
        .stdout(Stdio::piped())
        .spawn()
        .expect("spawn fake rex");
    let deadline = Instant::now() + Duration::from_secs(10);
    while !socket.exists() {
        assert!(Instant::now() < deadline, "the fake rex never bound");
        std::thread::sleep(Duration::from_millis(10));
    }
    let mut s = serve_rex(home.path(), runtime.path(), "", None);
    let id = s
        .client
        .open("herdrctl", "status", &json!({"backend": "rex"}), false);
    let answer = s.client.msg(id);
    s.client.ended(id).expect("clean end");
    assert_eq!(answer["running"], json!(true));
    assert_eq!(answer["socket"], json!(socket.display().to_string()));
    assert_eq!(s.finish(None), Some(0));
    let _ = fake.kill();
    let _ = fake.wait();
}

#[test]
fn rex_start_runs_the_rex_binary_and_waits_for_its_socket() {
    let dir = tempfile::tempdir().expect("dir");
    let home = tempfile::tempdir().expect("home");
    let runtime = tempfile::tempdir().expect("runtime");
    let socket = runtime.path().join("server.sock");
    assert!(!socket.exists(), "no socket before the start");
    let pidfile = dir.path().join("rex.pid");
    fake_rex(dir.path(), Some(&pidfile));
    let mut s = serve_rex(
        home.path(),
        runtime.path(),
        dir.path().to_str().expect("path"),
        None,
    );
    let id = s
        .client
        .open("herdrctl", "start", &json!({"backend": "rex"}), false);
    let answer = s.client.msg(id);
    s.client.ended(id).expect("clean end");
    assert_eq!(answer["running"], json!(true));
    assert_eq!(answer["started"], json!(true));
    assert_eq!(answer["socket"], json!(socket.display().to_string()));
    assert!(socket.exists(), "the socket appeared");
    assert_eq!(s.finish(Some(&pidfile)), Some(0));
}

#[test]
fn rex_start_without_a_rex_binary_is_unavailable() {
    let home = tempfile::tempdir().expect("home");
    let runtime = tempfile::tempdir().expect("runtime");
    // Empty PATH: no `rex` to find, so the start cannot run anything.
    let mut s = serve_rex(home.path(), runtime.path(), "", None);
    let id = s
        .client
        .open("herdrctl", "start", &json!({"backend": "rex"}), false);
    let err = s.client.ended(id).expect_err("unavailable");
    assert_eq!(err.code, ErrorCode::Unavailable);
    assert!(
        err.message.contains("not installed"),
        "the message says what is missing: {}",
        err.message
    );
    assert_eq!(s.finish(None), Some(0));
}

#[test]
fn rex_start_on_a_pinned_socket_is_refused_not_started_elsewhere() {
    let home = tempfile::tempdir().expect("home");
    let runtime = tempfile::tempdir().expect("runtime");
    // The machine pins an explicit socket: a bare `rex server run` would bind
    // the derived socket instead, so the start is refused with the reason.
    let mut s = serve_rex(
        home.path(),
        runtime.path(),
        "",
        Some("/somewhere/else/rex.sock"),
    );
    let id = s
        .client
        .open("herdrctl", "start", &json!({"backend": "rex"}), false);
    let err = s.client.ended(id).expect_err("refused");
    assert_eq!(err.code, ErrorCode::BadRequest);
    assert!(
        err.message.contains("pins a rex socket"),
        "the message says why: {}",
        err.message
    );
    assert_eq!(s.finish(None), Some(0));
}

/// An `hc` stand-in: `server start` binds `$HC_SOCKET`, else
/// `$XDG_RUNTIME_DIR/herdr-core/default.sock` (what the real core derives) and
/// stays; any other call exits 0. The folder of the socket is the test's to
/// make (the script has no `PATH` but its own folder). With `pidfile`, the
/// script writes the pid of the process it binds.
fn fake_hc(dir: &Path, pidfile: Option<&Path>) -> PathBuf {
    let path = dir.join("hc");
    let pid = match pidfile {
        Some(p) => format!("echo $$ > {}\n  ", p.display()),
        None => String::new(),
    };
    let script = format!(
        "#!/bin/sh\n# fake hc for the herdrctl test\nif [ \"$1 $2\" = \"server start\" ]; then\n  s=\"${{HC_SOCKET:-$XDG_RUNTIME_DIR/herdr-core/${{HC_SESSION:-default}}.sock}}\"\n  {pid}exec {} \"$s\"\nfi\nexit 0\n",
        testkit::bin("fake-herdr").display()
    );
    std::fs::write(&path, script).expect("write the fake hc");
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).expect("chmod");
    path
}

/// `herdr-host serve` for a machine on herdr-core: the core's runtime folder is
/// `runtime`, `PATH` is `path` (where a fake `hc` stands), `hc_socket` is the
/// machine's pinned socket (in the HELLO).
fn serve_core(
    home: &Path,
    runtime: &Path,
    path: &str,
    hc_socket: Option<&str>,
    session: &str,
) -> Serve {
    let mut command = Command::new(env!("CARGO_BIN_EXE_herdr-host"));
    command
        .arg("serve")
        .env("HOME", home)
        .env("XDG_CONFIG_HOME", home.join("xdg"))
        .env("XDG_RUNTIME_DIR", runtime)
        .env("PATH", path)
        .env_remove("HC_SOCKET")
        .env_remove("HC_SESSION")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::inherit());
    let mut child = command.spawn().expect("spawn herdr-host serve");
    let stdin = child.stdin.take().expect("stdin");
    let stdout = child.stdout.take().expect("stdout");
    let mut hello = client_hello(None);
    hello.herdr.socket = hc_socket.map(str::to_string);
    hello.herdr.session = session.to_string();
    let client = Client::connect(stdout, stdin, &hello);
    Serve { child, client }
}

#[test]
fn core_status_looks_where_the_core_listens_and_start_runs_hc_server_start() {
    let dir = tempfile::tempdir().expect("dir");
    let home = tempfile::tempdir().expect("home");
    let runtime = tempfile::tempdir().expect("runtime");
    let socket = runtime.path().join("herdr-core/default.sock");
    std::fs::create_dir(runtime.path().join("herdr-core")).expect("the core's folder");
    let pidfile = dir.path().join("hc.pid");
    fake_hc(dir.path(), Some(&pidfile));
    let mut s = serve_core(
        home.path(),
        runtime.path(),
        dir.path().to_str().expect("path"),
        None,
        "default",
    );
    let id = s
        .client
        .open("herdrctl", "status", &json!({"backend": "core"}), false);
    let answer = s.client.msg(id);
    s.client.ended(id).expect("clean end");
    assert_eq!(answer["running"], json!(false));
    assert_eq!(answer["socket"], json!(socket.display().to_string()));
    let id = s
        .client
        .open("herdrctl", "start", &json!({"backend": "core"}), false);
    let answer = s.client.msg(id);
    s.client.ended(id).expect("clean end");
    assert_eq!(answer["running"], json!(true));
    assert_eq!(answer["started"], json!(true));
    assert!(socket.exists(), "the core bound where the app looks");
    // Running now: a second start starts nothing.
    let id = s
        .client
        .open("herdrctl", "start", &json!({"backend": "core"}), false);
    assert_eq!(s.client.msg(id)["started"], json!(false));
    s.client.ended(id).expect("clean end");
    assert_eq!(s.finish(Some(&pidfile)), Some(0));
}

#[test]
fn core_start_on_a_pinned_socket_binds_that_socket() {
    let dir = tempfile::tempdir().expect("dir");
    let home = tempfile::tempdir().expect("home");
    let runtime = tempfile::tempdir().expect("runtime");
    std::fs::create_dir(dir.path().join("pinned")).expect("the pinned folder");
    let pinned = dir.path().join("pinned/hc.sock");
    let pidfile = dir.path().join("hc.pid");
    fake_hc(dir.path(), Some(&pidfile));
    let mut s = serve_core(
        home.path(),
        runtime.path(),
        dir.path().to_str().expect("path"),
        pinned.to_str(),
        "default",
    );
    let id = s
        .client
        .open("herdrctl", "start", &json!({"backend": "core"}), false);
    let answer = s.client.msg(id);
    s.client.ended(id).expect("clean end");
    assert_eq!(answer["socket"], json!(pinned.display().to_string()));
    assert!(pinned.exists(), "the pinned socket, not the derived one");
    assert!(!runtime.path().join("herdr-core/default.sock").exists());
    assert_eq!(s.finish(Some(&pidfile)), Some(0));
}

#[test]
fn a_named_core_session_is_looked_for_and_started_under_its_own_name() {
    let dir = tempfile::tempdir().expect("dir");
    let home = tempfile::tempdir().expect("home");
    let runtime = tempfile::tempdir().expect("runtime");
    std::fs::create_dir(runtime.path().join("herdr-core")).expect("the core's folder");
    let socket = runtime.path().join("herdr-core/scratch.sock");
    let pidfile = dir.path().join("hc.pid");
    fake_hc(dir.path(), Some(&pidfile));
    let mut s = serve_core(
        home.path(),
        runtime.path(),
        dir.path().to_str().expect("path"),
        None,
        "scratch",
    );
    let id = s
        .client
        .open("herdrctl", "start", &json!({"backend": "core"}), false);
    let answer = s.client.msg(id);
    s.client.ended(id).expect("clean end");
    assert_eq!(answer["socket"], json!(socket.display().to_string()));
    assert!(socket.exists(), "the session's socket, not default.sock");
    assert_eq!(s.finish(Some(&pidfile)), Some(0));
}

#[test]
fn core_start_without_hc_installed_is_unavailable() {
    let home = tempfile::tempdir().expect("home");
    let runtime = tempfile::tempdir().expect("runtime");
    let mut s = serve_core(home.path(), runtime.path(), "", None, "default");
    let id = s
        .client
        .open("herdrctl", "start", &json!({"backend": "core"}), false);
    let err = s.client.ended(id).expect_err("unavailable");
    assert_eq!(err.code, ErrorCode::Unavailable);
    assert!(
        err.message.contains("herdr-core is not installed"),
        "{}",
        err.message
    );
    assert_eq!(s.finish(None), Some(0));
}

/// The default session's socket path under `xdg`.
fn default_socket(xdg: &Path) -> PathBuf {
    xdg.join("herdr").join("herdr.sock")
}

#[test]
fn the_herdrctl_service_is_offered_even_when_herdr_is_down() {
    let home = tempfile::tempdir().expect("home");
    let xdg = home.path().join("xdg");
    // No herdr socket: the `herdr` mux service is unavailable, but `herdrctl`
    // is there, because bringing herdr back is its job.
    let s = serve(home.path(), &xdg, "default", None, false, None);
    let herdr = &s.client.hello.services["herdr"];
    assert!(!herdr.available, "herdr is down: {herdr:?}");
    let ctl = &s.client.hello.services["herdrctl"];
    assert!(ctl.available, "herdrctl is always available: {ctl:?}");
    assert_eq!(s.finish(None), Some(0));
}

#[test]
fn status_says_running_false_with_the_socket_path_when_herdr_is_down() {
    let home = tempfile::tempdir().expect("home");
    let xdg = home.path().join("xdg");
    let mut s = serve(home.path(), &xdg, "default", None, false, None);
    let id = s.client.open("herdrctl", "status", &json!({}), false);
    let answer = s.client.msg(id);
    s.client.ended(id).expect("clean end");
    assert_eq!(answer["running"], json!(false));
    assert_eq!(
        answer["socket"],
        json!(default_socket(&xdg).display().to_string())
    );
    assert_eq!(s.finish(None), Some(0));
}

#[test]
fn status_says_running_true_when_the_socket_exists() {
    let home = tempfile::tempdir().expect("home");
    let xdg = home.path().join("xdg");
    let socket = default_socket(&xdg);
    std::fs::create_dir_all(socket.parent().expect("dir")).expect("socket dir");
    // A real herdr socket (the fake one binds and serves).
    let mut fake = Command::new(testkit::bin("fake-herdr"))
        .arg(&socket)
        .stdout(Stdio::piped())
        .spawn()
        .expect("spawn fake herdr");
    // Wait for the socket to appear.
    let deadline = Instant::now() + Duration::from_secs(10);
    while !socket.exists() {
        assert!(Instant::now() < deadline, "the fake herdr never bound");
        std::thread::sleep(Duration::from_millis(10));
    }
    let mut s = serve(home.path(), &xdg, "default", None, false, None);
    let id = s.client.open("herdrctl", "status", &json!({}), false);
    let answer = s.client.msg(id);
    s.client.ended(id).expect("clean end");
    assert_eq!(answer["running"], json!(true));
    assert_eq!(answer["socket"], json!(socket.display().to_string()));
    assert_eq!(s.finish(None), Some(0));
    let _ = fake.kill();
    let _ = fake.wait();
}

#[test]
fn start_runs_the_herdr_binary_and_waits_for_its_socket() {
    let dir = tempfile::tempdir().expect("dir");
    let home = tempfile::tempdir().expect("home");
    let xdg = home.path().join("xdg");
    let socket = default_socket(&xdg);
    std::fs::create_dir_all(socket.parent().expect("dir")).expect("socket dir");
    assert!(!socket.exists(), "no socket before the start");
    let pidfile = dir.path().join("herdr.pid");
    let herdr = fake_herdr(dir.path(), &socket, Some(&pidfile));
    let mut s = serve(home.path(), &xdg, "default", Some(&herdr), false, None);
    let id = s.client.open("herdrctl", "start", &json!({}), false);
    let answer = s.client.msg(id);
    s.client.ended(id).expect("clean end");
    assert_eq!(answer["running"], json!(true));
    assert_eq!(answer["started"], json!(true));
    assert_eq!(answer["socket"], json!(socket.display().to_string()));
    assert!(socket.exists(), "the socket appeared");
    assert_eq!(s.finish(Some(&pidfile)), Some(0));
}

#[test]
fn start_on_a_running_herdr_reports_started_false_and_starts_nothing() {
    let dir = tempfile::tempdir().expect("dir");
    let home = tempfile::tempdir().expect("home");
    let xdg = home.path().join("xdg");
    let socket = default_socket(&xdg);
    std::fs::create_dir_all(socket.parent().expect("dir")).expect("socket dir");
    // A herdr already listening.
    let mut fake = Command::new(testkit::bin("fake-herdr"))
        .arg(&socket)
        .stdout(Stdio::piped())
        .spawn()
        .expect("spawn fake herdr");
    let deadline = Instant::now() + Duration::from_secs(10);
    while !socket.exists() {
        assert!(Instant::now() < deadline, "the fake herdr never bound");
        std::thread::sleep(Duration::from_millis(10));
    }
    let herdr = fake_herdr(dir.path(), &socket, None);
    let mut s = serve(home.path(), &xdg, "default", Some(&herdr), false, None);
    let id = s.client.open("herdrctl", "start", &json!({}), false);
    let answer = s.client.msg(id);
    s.client.ended(id).expect("clean end");
    assert_eq!(answer["running"], json!(true));
    assert_eq!(answer["started"], json!(false), "it was already running");
    assert_eq!(s.finish(None), Some(0));
    let _ = fake.kill();
    let _ = fake.wait();
}

#[test]
fn start_without_a_herdr_binary_is_unavailable() {
    let home = tempfile::tempdir().expect("home");
    let xdg = home.path().join("xdg");
    // HERDR_MOBILE_HERDR names a path that is not an executable, and there is
    // no `herdr` on the search path: the start cannot run anything.
    let mut s = serve(
        home.path(),
        &xdg,
        "default",
        Some(Path::new("/nonexistent/herdr")),
        true,
        None,
    );
    let id = s.client.open("herdrctl", "start", &json!({}), false);
    let err = s.client.ended(id).expect_err("unavailable");
    assert_eq!(err.code, ErrorCode::Unavailable);
    assert!(
        err.message.contains("not installed"),
        "the message says what is missing: {}",
        err.message
    );
    assert_eq!(s.finish(None), Some(0));
}

#[test]
fn herdr_start_on_a_pinned_socket_is_refused_not_started_elsewhere() {
    let home = tempfile::tempdir().expect("home");
    let xdg = home.path().join("xdg");
    // The machine pins an explicit socket: `herdr server` would bind the
    // default socket instead (a stray server the app never looks at), then
    // the wait for the pinned one would time out. Refused with the reason.
    let mut s = serve(
        home.path(),
        &xdg,
        "default",
        None,
        false,
        Some("/somewhere/else/herdr.sock"),
    );
    let id = s.client.open("herdrctl", "start", &json!({}), false);
    let err = s.client.ended(id).expect_err("refused");
    assert_eq!(err.code, ErrorCode::BadRequest);
    assert!(
        err.message.contains("pins a herdr socket"),
        "the message says why: {}",
        err.message
    );
    assert_eq!(s.finish(None), Some(0));
}
