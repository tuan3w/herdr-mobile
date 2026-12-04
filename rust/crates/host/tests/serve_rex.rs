//! The real `herdr-host serve` binary with a fake rex socket: the `rex` service
//! offered in the HELLO according to whether the socket the machine names is
//! there, and `rex.mux` / `rex.events` answering through it.

mod common;

use common::rex::Fake;
use common::{client_hello, golden, Client};
use serde_json::{json, Value};
use std::process::{Child, ChildStdin, Command, Stdio};
use std::time::{Duration, Instant};
use wire::ErrorCode;

struct Serve {
    child: Child,
    client: Client<ChildStdin>,
}

/// `herdr-host serve` for a client whose machine names `socket` as its rex socket.
fn serve(socket: &std::path::Path) -> Serve {
    let mut child = Command::new(env!("CARGO_BIN_EXE_herdr-host"))
        .arg("serve")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::inherit())
        .spawn()
        .expect("spawn herdr-host serve");
    let stdin = child.stdin.take().expect("stdin");
    let stdout = child.stdout.take().expect("stdout");
    let client = Client::connect(stdout, stdin, &client_hello(Some(socket)));
    Serve { child, client }
}

impl Serve {
    /// Closes stdin and returns the exit code; kills the process (our own child)
    /// if it does not leave in time.
    fn finish(self) -> Option<i32> {
        let Self { mut child, client } = self;
        drop(client);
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

#[test]
fn rex_mux_and_events_work_through_the_real_binary() {
    let fake = Fake::start();
    let mut s = serve(&fake.path);
    let status = &s.client.hello.services["rex"];
    assert!(status.available, "{status:?}");

    let golden = golden();
    let c = &mut s.client;
    let mux = c.open(
        "rex",
        "mux",
        &json!({"projections": golden["args"]["projections"], "delta": golden["args"]["delta"]}),
        false,
    );
    assert_eq!(c.msg(mux), json!({"ready": true}));
    c.send_msg(
        mux,
        &json!({"id": "m1", "method": "session.snapshot", "params": {}}),
    );
    let answer = c.msg(mux);
    assert_eq!(answer["id"], "m1");
    // The mux turns the snapshot into rows: a version row, then workspaces, tabs, panes.
    let rows = answer["result"]["snapshot"]["rows"]
        .as_array()
        .expect("rows");
    assert!(
        rows[0]
            .as_str()
            .is_some_and(|r| r.starts_with("v0.1.0-preview.21")),
        "{rows:?}"
    );
    let blocked = fake.block("blocked");
    let row = rows
        .iter()
        .filter_map(Value::as_str)
        .find(|r| r.starts_with('p') && r.contains(blocked))
        .expect("the blocked pane's row");
    assert!(row.contains("\"agent_status\":\"blocked\""), "{row}");
    assert!(row.contains("run rm -rf dist?"), "{row}");

    // A herdr-only method answers herdr's `unknown variant`, which the app maps to "unsupported".
    c.send_msg(
        mux,
        &json!({"id": "m2", "method": "worktree.list", "params": {}}),
    );
    let answer = c.msg(mux);
    assert_eq!(
        answer["error"]["message"],
        "unknown variant `worktree.list`"
    );

    // The events stream: the first MSG is the ack, then a status change.
    let idle = fake.block("idle").to_string();
    let feed = c.open(
        "rex",
        "events",
        &json!({"subscriptions": [{"type": "pane.agent_status_changed", "pane_id": idle}],
            "projection": {"event": true, "data": {"pane_id": true, "agent_status": true, "agent": true}}}),
        true,
    );
    assert_eq!(
        c.msg(feed),
        json!({"id": "events", "result": {"type": "subscription_started"}})
    );
    fake.ctl(
        "fake.set_records",
        &json!({"block_id": idle, "records": [{"state": "blocked", "kind": "permission", "app": "claude-code", "msg": "approve?"}]}),
    );
    let e = c.msg(feed);
    assert_eq!(
        e,
        json!({"event": "pane_agent_status_changed",
        "data": {"pane_id": idle, "agent_status": "blocked", "agent": "claude"}})
    );

    // rex hangs up: the feed ends with a retryable error that names rex, not herdr.
    fake.ctl("fake.drop_clients", &json!({}));
    let err = c.ended(feed).expect_err("the feed ends");
    assert_eq!(err.code, ErrorCode::Failed);
    assert_eq!(err.message, "rex closed the event stream");
    assert!(err.retryable);
    assert_eq!(s.finish(), Some(0));
}

#[test]
fn with_no_rex_socket_the_hello_says_why_and_the_mux_is_unavailable() {
    let dir = tempfile::tempdir().expect("dir");
    let missing = dir.path().join("rex/server.sock");
    let mut s = serve(&missing);
    let reason = {
        let status = &s.client.hello.services["rex"];
        assert!(!status.available);
        status.reason.clone().expect("a reason")
    };
    assert_eq!(
        reason,
        format!("rex isn't running (no socket at {})", missing.display())
    );
    let id = s.client.open("rex", "mux", &json!({}), false);
    let err = s.client.ended(id).expect_err("unavailable");
    assert_eq!(err.code, ErrorCode::Unavailable);
    assert_eq!(err.message, reason);
    assert_eq!(s.finish(), Some(0));
}

#[test]
fn a_socket_path_that_is_not_absolute_is_refused_with_a_reason() {
    let mut s = serve(std::path::Path::new("rex.sock"));
    let status = &s.client.hello.services["rex"];
    assert!(!status.available);
    assert_eq!(
        status.reason.as_deref(),
        Some("rex socket path must be absolute")
    );
    let id = s
        .client
        .open("rex", "events", &json!({"subscriptions": []}), false);
    assert_eq!(
        s.client.ended(id).expect_err("unavailable").code,
        ErrorCode::Unavailable
    );
    assert_eq!(s.finish(), Some(0));
}
