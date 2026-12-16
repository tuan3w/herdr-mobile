//! `work`: the machine's work records (PR, CI, branch, phases and tasks), read
//! from the `work` command's `feed`. The phone joins a record to a pane by its
//! worktree; this service only reads.
//!
//! `work <word>` on a copy that predates `feed` starts an unattended agent
//! session, so the script is never run before its text shows it has `cmd_feed`,
//! and never with any subcommand but `feed`. The phone supplies no argument.

use crate::service::{Class, MethodKind, MethodSpec, Service};
use crate::session::StreamCtx;
use serde_json::{json, Value};
use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::mpsc::{channel, RecvTimeoutError};
use std::time::{Duration, SystemTime, UNIX_EPOCH};
use wire::{ClientHello, ErrorCode, ServiceStatus, WireError};

/// What `feed` may take; it answers in about 50 ms on a dozen records.
const FEED_TIMEOUT: Duration = Duration::from_secs(10);
/// The most output kept; a dozen records are about 50 KB.
const MAX_OUTPUT: u64 = 8 << 20;
/// The marker of a `work` that has `feed`.
const FEED_MARKER: &[u8] = b"cmd_feed";

static METHODS: &[MethodSpec] = &[MethodSpec {
    name: "feed",
    kind: MethodKind::Call,
    class: Class::Interactive,
    summary: "every work record this machine sees (`work feed`), with the time it was read",
    args_example: "{}",
    result_example: "{\"read_at_ms\":1700000000000,\"records\":[{\"slug\":\"app--feat-x\",\"status\":\"active\",\"branch\":\"feat/x\",\"worktree\":\"/home/u/src/app.feat-x\",\"pr\":{\"number\":7,\"state\":\"open\",\"ci\":\"running\",\"checked_at\":\"2026-12-15T10:00:00+0000\"},\"progress\":{\"phase\":2,\"phases\":4,\"phase_name\":\"2. Build\",\"done\":5,\"total\":9,\"first_open\":\"2.3 writer\",\"grid\":[\"222\",\"210\"]}}]}",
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

/// Runs `work feed` in `home` and answers its records; the child is killed
/// when it outlives `timeout`.
fn feed(home: &Path, timeout: Duration) -> Result<Value, WireError> {
    let script = locate(home)?;
    let mut child = Command::new(&script)
        .arg("feed")
        .current_dir(home)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|e| WireError::new(ErrorCode::Failed, format!("cannot run work: {e}")))?;
    let Some(stdout) = child.stdout.take() else {
        let _ = child.kill();
        let _ = child.wait();
        return Err(WireError::new(
            ErrorCode::Failed,
            "work gave no output pipe",
        ));
    };
    let (tx, rx) = channel();
    std::thread::spawn(move || {
        let mut text = Vec::new();
        let _ = stdout.take(MAX_OUTPUT).read_to_end(&mut text);
        let _ = tx.send(text);
    });
    let text = match rx.recv_timeout(timeout) {
        Ok(text) => text,
        Err(RecvTimeoutError::Timeout | RecvTimeoutError::Disconnected) => {
            let _ = child.kill();
            let _ = child.wait();
            return Err(WireError::new(
                ErrorCode::Failed,
                format!("work feed did not answer in {} s", timeout.as_secs()),
            )
            .retryable());
        }
    };
    let status = child.wait();
    let records: Value = serde_json::from_slice(&text).map_err(|e| {
        let why = match status {
            Ok(s) if !s.success() => format!("work feed failed ({s})"),
            _ => format!("work feed printed something else than JSON: {e}"),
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
        let _: Value = serde_json::from_str(METHODS[0].args_example).expect("args");
        let _: Value = serde_json::from_str(METHODS[0].result_example).expect("result");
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
}
