//! `work`: the machine's work records (PR, CI, branch, phases and tasks), read
//! from the `work` command's `feed`. The phone joins a record to a pane by its
//! worktree; this service only reads, but for `done`.
//!
//! `work <word>` on a copy that predates `feed` starts an unattended agent
//! session, so the script is never run before its text shows it has `cmd_feed`,
//! and never with any subcommand but `feed`, plus `set <slug> status=done`:
//! the one write, only for a slug `feed` listed, in that record's worktree.

use crate::service::{Class, MethodKind, MethodSpec, Service};
use crate::session::StreamCtx;
use serde_json::{json, Value};
use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitStatus, Stdio};
use std::sync::mpsc::channel;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use wire::{ClientHello, ErrorCode, ServiceStatus, WireError};

/// What `feed` may take; it answers in about 50 ms on a dozen records.
const FEED_TIMEOUT: Duration = Duration::from_secs(10);
/// The most output kept; a dozen records are about 50 KB.
const MAX_OUTPUT: u64 = 8 << 20;
/// What `set <slug> status=done` may take (it validates the record's spec).
const DONE_TIMEOUT: Duration = Duration::from_secs(20);
/// The marker of a `work` that has `feed`.
const FEED_MARKER: &[u8] = b"cmd_feed";

static METHODS: &[MethodSpec] = &[MethodSpec {
    name: "feed",
    kind: MethodKind::Call,
    class: Class::Interactive,
    summary: "every work record this machine sees (`work feed`), with the time it was read",
    args_example: "{}",
    result_example: "{\"read_at_ms\":1700000000000,\"records\":[{\"slug\":\"app--feat-x\",\"status\":\"active\",\"branch\":\"feat/x\",\"worktree\":\"/home/u/src/app.feat-x\",\"pr\":{\"number\":7,\"state\":\"open\",\"ci\":\"running\",\"checked_at\":\"2026-12-15T10:00:00+0000\"},\"progress\":{\"phase\":2,\"phases\":4,\"phase_name\":\"2. Build\",\"done\":5,\"total\":9,\"first_open\":\"2.3 writer\",\"grid\":[\"222\",\"210\"]}}]}",
}, MethodSpec {
    name: "done",
    kind: MethodKind::Call,
    class: Class::Interactive,
    summary: "mark one work record done (`work set <slug> status=done` in its worktree)",
    args_example: "{\"slug\":\"app--feat-x\"}",
    result_example: "{\"ok\":true}",
}];

pub struct WorkService;

impl WorkService {
    #[must_use]
    pub fn new() -> Self {
        Self
    }
}

impl Default for WorkService {
    fn default() -> Self {
        Self::new()
    }
}

impl Service for WorkService {
    fn name(&self) -> &'static str {
        "work"
    }

    fn methods(&self) -> &'static [MethodSpec] {
        METHODS
    }

    fn availability(&self, _: &ClientHello) -> ServiceStatus {
        match locate(&home_dir()) {
            Ok(_) => ServiceStatus::available(),
            Err(e) => ServiceStatus::unavailable(e.message),
        }
    }

    fn open(&self, method: &str, ctx: &StreamCtx) -> Result<Value, WireError> {
        match method {
            "feed" => feed(ctx.home(), FEED_TIMEOUT),
            "done" => {
                let slug = ctx.args()["slug"].as_str().unwrap_or_default();
                done(ctx.home(), slug, DONE_TIMEOUT)
            }
            other => Err(WireError::new(
                ErrorCode::UnknownMethod,
                format!("work has no method {other}"),
            )),
        }
    }
}

fn home_dir() -> PathBuf {
    std::env::var_os("HOME").map_or_else(|| PathBuf::from("/"), PathBuf::from)
}

fn unavailable(message: impl Into<String>) -> WireError {
    WireError::new(ErrorCode::Unavailable, message)
}

/// `~/.local/bin/work`, resolved, if its text has `feed`. SSH runs `serve`
/// with a non-login PATH, so the folder is named rather than searched.
fn locate(home: &Path) -> Result<PathBuf, WireError> {
    let link = home.join(".local/bin/work");
    let script = std::fs::canonicalize(&link)
        .map_err(|_| unavailable("no work command in ~/.local/bin on this machine"))?;
    let mut text = Vec::new();
    std::fs::File::open(&script)
        .and_then(|f| f.take(4 << 20).read_to_end(&mut text))
        .map_err(|e| unavailable(format!("cannot read the work command: {e}")))?;
    if text.windows(FEED_MARKER.len()).any(|w| w == FEED_MARKER) {
        Ok(script)
    } else {
        Err(unavailable(
            "this machine's work command is too old to have feed; update it",
        ))
    }
}

/// Runs `cmd` with stdin closed and returns its stdout, stderr and status;
/// the child is killed when it outlives `timeout`. `what` names it in errors.
fn run(
    mut cmd: Command,
    what: &str,
    timeout: Duration,
) -> Result<(Vec<u8>, Vec<u8>, ExitStatus), WireError> {
    let failed = |why: String| WireError::new(ErrorCode::Failed, why);
    let mut child = cmd
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| failed(format!("cannot run work: {e}")))?;
    let (Some(stdout), Some(stderr)) = (child.stdout.take(), child.stderr.take()) else {
        let _ = child.kill();
        let _ = child.wait();
        return Err(failed("work gave no output pipe".into()));
    };
    let reader = |pipe: Box<dyn Read + Send>| {
        let (tx, rx) = channel();
        std::thread::spawn(move || {
            let mut text = Vec::new();
            let _ = pipe.take(MAX_OUTPUT).read_to_end(&mut text);
            let _ = tx.send(text);
        });
        rx
    };
    let (out_rx, err_rx) = (reader(Box::new(stdout)), reader(Box::new(stderr)));
    let deadline = Instant::now() + timeout;
    let left = || deadline.saturating_duration_since(Instant::now());
    let (Ok(out), Ok(err)) = (out_rx.recv_timeout(left()), err_rx.recv_timeout(left())) else {
        let _ = child.kill();
        let _ = child.wait();
        return Err(
            failed(format!("{what} did not answer in {} s", timeout.as_secs())).retryable(),
        );
    };
    let status = child
        .wait()
        .map_err(|e| failed(format!("cannot wait for work: {e}")))?;
    Ok((out, err, status))
}

/// Runs `work feed` in `home` and answers its records; the child is killed
/// when it outlives `timeout`.
fn feed(home: &Path, timeout: Duration) -> Result<Value, WireError> {
    let script = locate(home)?;
    let mut cmd = Command::new(&script);
    cmd.arg("feed").current_dir(home);
    let (text, _, status) = run(cmd, "work feed", timeout)?;
    let records: Value = serde_json::from_slice(&text).map_err(|e| {
        let why = if status.success() {
            format!("work feed printed something else than JSON: {e}")
        } else {
            format!("work feed failed ({status})")
        };
        WireError::new(ErrorCode::Failed, why)
    })?;
    if !records.is_array() {
        return Err(WireError::new(
            ErrorCode::Failed,
            "work feed printed something else than a list",
        ));
    }
    let read_at_ms = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| i64::try_from(d.as_millis()).unwrap_or(i64::MAX));
    Ok(json!({"read_at_ms": read_at_ms, "records": records}))
}

/// A record slug is a word: the phone's text reaches `work set` as one argument.
fn check_slug(slug: &str) -> Result<(), WireError> {
    let ok = !slug.is_empty()
        && slug.len() <= 200
        && !slug.starts_with('-')
        && slug
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'_' | b'-'));
    if ok {
        Ok(())
    } else {
        Err(WireError::new(
            ErrorCode::BadRequest,
            "slug must be 1-200 characters of letters, digits, . _ - and not start with -",
        ))
    }
}

/// The last two non-empty lines of `text`, joined by a space, capped.
fn tail(text: &[u8]) -> String {
    let text = String::from_utf8_lossy(text);
    let lines: Vec<&str> = text
        .lines()
        .map(str::trim)
        .filter(|l| !l.is_empty())
        .collect();
    let joined = lines[lines.len().saturating_sub(2)..].join(" ");
    joined.chars().take(300).collect()
}

/// Marks the record `slug` done: `work set <slug> status=done` in the worktree
/// `feed` lists for it. The phone names the slug only, never a path.
fn done(home: &Path, slug: &str, timeout: Duration) -> Result<Value, WireError> {
    check_slug(slug)?;
    let script = locate(home)?;
    let listed = feed(home, FEED_TIMEOUT)?;
    let record = listed["records"]
        .as_array()
        .and_then(|r| r.iter().find(|r| r["slug"] == slug))
        .ok_or_else(|| {
            WireError::new(
                ErrorCode::Failed,
                format!("no work record {slug} on this machine"),
            )
        })?;
    let worktree = record["worktree"]
        .as_str()
        .map(PathBuf::from)
        .filter(|p| p.is_dir())
        .ok_or_else(|| {
            WireError::new(
                ErrorCode::Failed,
                format!("{slug} has no worktree on this machine"),
            )
        })?;
    let mut cmd = Command::new(&script);
    cmd.args(["set", slug, "status=done"]).current_dir(worktree);
    let (out, err, status) = run(cmd, "work set", timeout)?;
    if status.success() {
        return Ok(json!({"ok": true}));
    }
    let mut why = tail(&err);
    if why.is_empty() {
        why = tail(&out);
    }
    if why.is_empty() {
        why = format!("work set failed ({status})");
    }
    Err(WireError::new(ErrorCode::Failed, why))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::PermissionsExt;

    /// A home whose `~/.local/bin/work` is a link to `body`, as denkit installs it.
    fn home_with(body: &str) -> tempfile::TempDir {
        let home = tempfile::tempdir().expect("home");
        let real = home.path().join("denkit-work");
        std::fs::write(&real, body).expect("write");
        std::fs::set_permissions(&real, std::fs::Permissions::from_mode(0o755)).expect("chmod");
        std::fs::create_dir_all(home.path().join(".local/bin")).expect("mkdir");
        std::os::unix::fs::symlink(&real, home.path().join(".local/bin/work")).expect("link");
        home
    }

    #[test]
    fn the_catalog_example_is_json() {
        for m in METHODS {
            let _: Value = serde_json::from_str(m.args_example).expect("args");
            let _: Value = serde_json::from_str(m.result_example).expect("result");
        }
    }

    #[test]
    fn feed_answers_the_records_work_prints() {
        let home = home_with(
            "#!/bin/sh\n# cmd_feed\n[ \"$1\" = feed ] || exit 9\necho '[{\"slug\":\"a\",\"pr\":null}]'\n",
        );
        let out = feed(home.path(), FEED_TIMEOUT).expect("feeds");
        assert_eq!(out["records"], json!([{"slug": "a", "pr": null}]));
        assert!(out["read_at_ms"].as_i64().expect("time") > 1_000_000_000_000);
    }

    #[test]
    fn a_work_without_feed_is_never_run() {
        let home = tempfile::tempdir().expect("ran");
        let marker = home.path().join("ran");
        let old = home_with(&format!(
            "#!/bin/sh\ntouch '{}'\necho '[]'\n",
            marker.display()
        ));
        let e = feed(old.path(), FEED_TIMEOUT).expect_err("refused");
        assert_eq!(e.code, ErrorCode::Unavailable);
        assert!(!marker.exists(), "the old work ran");
    }

    #[test]
    fn no_work_command_is_unavailable() {
        let home = tempfile::tempdir().expect("home");
        let e = feed(home.path(), FEED_TIMEOUT).expect_err("none");
        assert_eq!(e.code, ErrorCode::Unavailable);
    }

    #[test]
    fn a_feed_that_hangs_is_killed_and_retryable() {
        let home = home_with("#!/bin/sh\n# cmd_feed\nexec sleep 30\n");
        let e = feed(home.path(), Duration::from_millis(200)).expect_err("timed out");
        assert_eq!(e.code, ErrorCode::Failed);
        assert!(e.retryable);
    }

    #[test]
    fn output_that_is_not_a_list_fails() {
        for body in ["echo nope", "echo '{}'", "echo '[]'; exit 3"] {
            let home = home_with(&format!("#!/bin/sh\n# cmd_feed\n{body}\n"));
            let out = feed(home.path(), FEED_TIMEOUT);
            if body.contains("exit 3") {
                // A list is a list; the exit status alone does not throw records away.
                assert!(out.is_ok());
            } else {
                assert_eq!(out.expect_err(body).code, ErrorCode::Failed, "{body}");
            }
        }
    }

    /// A home whose work answers `feed` with one record in a worktree, logs
    /// `set` calls as "argv @ cwd" to `log`, and runs `set_body` for them.
    fn done_home(set_body: &str) -> (tempfile::TempDir, tempfile::TempDir, PathBuf) {
        let wt = tempfile::tempdir().expect("worktree");
        let log = wt.path().join("set.log");
        let home = home_with(&format!(
            "#!/bin/sh\n# cmd_feed\n[ \"$1\" = feed ] && {{ echo '[{{\"slug\":\"a-1\",\"worktree\":\"{wt}\"}},{{\"slug\":\"gone\",\"worktree\":\"/nope/x\"}}]'; exit 0; }}\necho \"$*\" @ $(pwd) >> '{log}'\n{set_body}\n",
            wt = wt.path().display(),
            log = log.display(),
        ));
        (home, wt, log)
    }

    #[test]
    fn done_sets_the_status_in_the_worktree() {
        let (home, wt, log) = done_home("exit 0");
        let out = done(home.path(), "a-1", DONE_TIMEOUT).expect("done");
        assert_eq!(out, json!({"ok": true}));
        let ran = std::fs::read_to_string(&log).expect("log");
        let cwd = std::fs::canonicalize(wt.path()).expect("cwd");
        assert_eq!(
            ran.trim(),
            format!("set a-1 status=done @ {}", cwd.display())
        );
    }

    #[test]
    fn done_refuses_unknown_slugs_and_missing_worktrees_without_a_set() {
        let (home, _wt, log) = done_home("exit 0");
        for (slug, want) in [
            ("nope", "no work record nope"),
            ("gone", "gone has no worktree"),
        ] {
            let e = done(home.path(), slug, DONE_TIMEOUT).expect_err(slug);
            assert_eq!(e.code, ErrorCode::Failed);
            assert!(e.message.contains(want), "{}", e.message);
        }
        assert!(!log.exists(), "set ran");
    }

    #[test]
    fn done_refuses_a_bad_slug_without_running_work() {
        let (home, _wt, log) = done_home("exit 0");
        let long = "a".repeat(201);
        for slug in ["-x", "a b", "a;rm", "", long.as_str()] {
            let e = done(home.path(), slug, DONE_TIMEOUT).expect_err(slug);
            assert_eq!(e.code, ErrorCode::BadRequest, "{slug:?}");
        }
        assert!(!log.exists(), "work ran");
    }

    #[test]
    fn a_failing_set_says_why() {
        let (home, _wt, _log) = done_home("echo 'openspec validate: missing spec' >&2; exit 1");
        let e = done(home.path(), "a-1", DONE_TIMEOUT).expect_err("fails");
        assert_eq!(e.code, ErrorCode::Failed);
        assert_eq!(e.message, "openspec validate: missing spec");
    }

    #[test]
    fn a_set_that_hangs_is_killed_and_retryable() {
        let (home, _wt, _log) = done_home("exec sleep 30");
        let e = done(home.path(), "a-1", Duration::from_millis(300)).expect_err("timed out");
        assert!(e.retryable);
        assert!(
            e.message.contains("work set did not answer"),
            "{}",
            e.message
        );
    }
}
