//! The rex backend against `fake-rex`, which replays what a real rex server
//! answered (`tool/capture-rex.sh`) and is as strict as rex about the protocol.
//! The backend speaks herdr's words, so these tests read like the app does:
//! `session.snapshot`, `pane.read`, `pane.send_keys`, and an `events` feed.

mod common;

use common::client_hello;
use common::rex::Fake;
use host::backend::rex::RexBackend;
use host::backend::Backend;
use serde_json::{json, Value};
use std::sync::mpsc::{channel, Receiver};
use std::time::{Duration, Instant};
use wsio::{SharedWriter, Ws};

const WAIT: Duration = Duration::from_secs(10);

fn backend(fake: &Fake) -> RexBackend {
    RexBackend::with_socket(&fake.path).bind(&client_hello(None))
}

fn call(b: &RexBackend, method: &str, params: &Value) -> Value {
    b.call(&json!({"id": "t", "method": method, "params": params}))
        .expect("backend call")
}

fn result(answer: &Value) -> &Value {
    assert!(answer.get("error").is_none(), "{answer}");
    &answer["result"]
}

fn snapshot(b: &RexBackend) -> Value {
    result(&call(b, "session.snapshot", &json!({})))["snapshot"].clone()
}

fn pane<'a>(snap: &'a Value, id: &str) -> &'a Value {
    snap["panes"]
        .as_array()
        .expect("panes")
        .iter()
        .find(|p| p["pane_id"] == id)
        .unwrap_or_else(|| panic!("no pane {id}"))
}

/// Events of a feed on a reader thread, so a test waits with a deadline.
struct Feed {
    rx: Receiver<Option<Value>>,
    ack: Value,
    close: Box<dyn Fn() + Send + Sync>,
}

impl Drop for Feed {
    /// The reader thread owns the source: ending it is what unsubscribes.
    fn drop(&mut self) {
        (self.close)();
    }
}

fn feed(b: &RexBackend, subscriptions: &Value) -> Feed {
    let mut source = b
        .subscribe(&json!({"subscriptions": subscriptions}))
        .expect("subscribe");
    let ack = source.ack();
    let close = source.closer();
    let (tx, rx) = channel();
    std::thread::spawn(move || loop {
        match source.next_event() {
            Some(Ok(e)) => {
                if tx.send(Some(e)).is_err() {
                    return;
                }
            }
            _ => {
                let _ = tx.send(None);
                return;
            }
        }
    });
    Feed { rx, ack, close }
}

impl Feed {
    /// The next event satisfying `want`; `None` when the feed ended.
    fn next_where(&self, want: impl Fn(&Value) -> bool) -> Option<Value> {
        let deadline = Instant::now() + WAIT;
        loop {
            let left = deadline
                .checked_duration_since(Instant::now())
                .expect("no matching event in time");
            match self.rx.recv_timeout(left).expect("no event in time") {
                Some(e) if want(&e) => return Some(e),
                Some(_) => {}
                None => return None,
            }
        }
    }
}

fn until(what: &str, mut cond: impl FnMut() -> bool) {
    let deadline = Instant::now() + WAIT;
    while !cond() {
        assert!(Instant::now() < deadline, "timed out waiting for {what}");
        std::thread::sleep(Duration::from_millis(5));
    }
}

fn schema_def(name: &str) -> Value {
    let text = std::fs::read_to_string(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../../docs/herdr-api.schema.json"
    ))
    .expect("schema");
    let schema: Value = serde_json::from_str(&text).expect("json");
    fn find(v: &Value, name: &str) -> Option<Value> {
        match v {
            Value::Object(m) => m
                .get(name)
                .filter(|d| d.get("properties").is_some())
                .cloned()
                .or_else(|| m.values().find_map(|c| find(c, name))),
            Value::Array(a) => a.iter().find_map(|c| find(c, name)),
            _ => None,
        }
    }
    find(&schema, name).unwrap_or_else(|| panic!("no {name} in the schema"))
}

/// Every required field of herdr's definition is there, and nothing herdr does not define.
fn conforms(row: &Value, def: &str) {
    let d = schema_def(def);
    let obj = row
        .as_object()
        .unwrap_or_else(|| panic!("{def} is not an object"));
    for r in d["required"].as_array().expect("required") {
        assert!(
            obj.contains_key(r.as_str().expect("name")),
            "{def} lacks {r}: {row}"
        );
    }
    let props = d["properties"].as_object().expect("properties");
    for k in obj.keys() {
        assert!(
            props.contains_key(k),
            "{def} has {k}, which herdr does not define: {row}"
        );
    }
}

#[test]
fn rex_snapshot_has_herdr_shape() {
    let fake = Fake::start();
    let b = backend(&fake);
    let snap = snapshot(&b);
    conforms(&snap, "SessionSnapshot");
    assert_eq!(snap["workspaces"].as_array().expect("w").len(), 1);
    assert_eq!(snap["workspaces"][0]["label"], "work");
    assert_eq!(snap["workspaces"][0]["number"], 1);
    for w in snap["workspaces"].as_array().expect("w") {
        conforms(w, "WorkspaceInfo");
        assert_eq!(w["focused"], false);
    }
    for t in snap["tabs"].as_array().expect("t") {
        conforms(t, "TabInfo");
    }
    let panes = snap["panes"].as_array().expect("p");
    assert_eq!(panes.len(), 7, "one pane per window of the fixture");
    for p in panes {
        conforms(p, "PaneInfo");
    }
    for a in snap["agents"].as_array().expect("a") {
        conforms(a, "AgentInfo");
    }
    // The workspace shows what needs the person.
    assert_eq!(snap["workspaces"][0]["agent_status"], "blocked");
    // Exactly one tab is focused: the active window.
    assert_eq!(
        snap["tabs"]
            .as_array()
            .expect("t")
            .iter()
            .filter(|t| t["focused"] == true)
            .count(),
        1
    );
    // Panes keep stable ids across snapshots, with revisions that do not move by themselves.
    assert_eq!(
        pane(&snapshot(&b), fake.block("plain"))["revision"],
        pane(&snap, fake.block("plain"))["revision"]
    );
}

#[test]
fn a_blocked_program_status_is_what_needs_you() {
    let fake = Fake::start();
    let b = backend(&fake);
    let idle = fake.block("idle").to_string();
    assert_eq!(pane(&snapshot(&b), &idle)["agent_status"], "idle");

    let feed = feed(
        &b,
        &json!([{"type": "pane.agent_status_changed", "pane_id": idle}]),
    );
    assert_eq!(
        feed.ack,
        json!({"id": "events", "result": {"type": "subscription_started"}})
    );
    fake.ctl(
        "fake.set_records",
        &json!({"block_id": idle, "records": [{"state": "blocked", "kind": "permission", "app": "claude-code", "msg": "run rm -rf dist?"}]}),
    );
    let e = feed
        .next_where(|e| e["event"] == "pane_agent_status_changed")
        .expect("event");
    assert_eq!(e["data"]["pane_id"], idle.as_str());
    assert_eq!(e["data"]["agent_status"], "blocked");
    assert_eq!(e["data"]["agent"], "claude");
    assert_eq!(e["data"]["state_labels"]["blocked"], "run rm -rf dist?");
    let p = pane(&snapshot(&b), &idle).clone();
    assert_eq!(p["state_labels"]["blocked"], "run rm -rf dist?");
    assert_eq!(p["agent"], "claude");
}

#[test]
fn a_blocked_subagent_rolls_up_to_its_pane_with_its_name() {
    let fake = Fake::start();
    let b = backend(&fake);
    // The fixture's `tree` scene: a working root and `build/test` blocked.
    let p = pane(&snapshot(&b), fake.block("tree")).clone();
    assert_eq!(p["agent_status"], "blocked");
    assert_eq!(p["state_labels"]["blocked"], "test: run rm -rf dist?");
    // And live, with a child that has no title: named by its last id segment.
    let work = fake.block("working").to_string();
    fake.ctl(
        "fake.set_records",
        &json!({"block_id": work, "records": [
            {"state": "working", "app": "claude-code"},
            {"id": "build/test", "state": "blocked", "kind": "permission", "msg": "push?"}]}),
    );
    until("the roll-up", || {
        pane(&snapshot(&b), &work)["agent_status"] == "blocked"
    });
    assert_eq!(
        pane(&snapshot(&b), &work)["state_labels"]["blocked"],
        "test: push?"
    );
}

#[test]
fn a_pane_nobody_reports_on_is_unknown_not_idle() {
    let fake = Fake::start();
    let b = backend(&fake);
    let p = pane(&snapshot(&b), fake.block("plain")).clone();
    assert_eq!(p["agent_status"], "unknown");
    assert!(p["agent"].is_null());
    assert!(p.get("state_labels").is_none());
}

#[test]
fn a_finished_pane_carries_a_stable_completion_seq() {
    let fake = Fake::start();
    let b = backend(&fake);
    let done = fake.block("done").to_string();
    let a = |snap: &Value| {
        snap["agents"]
            .as_array()
            .expect("agents")
            .iter()
            .find(|a| a["pane_id"] == done.as_str())
            .cloned()
            .expect("agent row")
    };
    let first = a(&snapshot(&b));
    assert_eq!(first["agent_status"], "done");
    let seq = first["completion_seq"].as_i64().expect("completion_seq");
    // A reconnect rebuilds the model from rex: the number must not change.
    fake.ctl("fake.drop_clients", &json!({}));
    until("a redial", || {
        b.live_for_tests().is_ok_and(|l| !l.is_dead()) && fake.count("session.bootstrap") >= 2
    });
    assert_eq!(a(&snapshot(&b))["completion_seq"].as_i64(), Some(seq));
}

fn rows(from: usize, to: usize) -> String {
    (from..=to)
        .map(|n| format!("row {n} café 日本"))
        .collect::<Vec<_>>()
        .join("\n")
}

#[test]
fn pane_read_returns_the_tail_without_a_cut_row() {
    let fake = Fake::start();
    let b = backend(&fake);
    let plain = fake.block("plain").to_string();

    // Small: the whole output fits in the first reply.
    fake.ctl(
        "fake.set_screen",
        &json!({"block_id": plain, "text": rows(1, 5000)}),
    );
    let r = call(
        &b,
        "pane.read",
        &json!({"pane_id": plain, "source": "recent", "lines": 300}),
    );
    let read = &result(&r)["read"];
    let text = read["text"].as_str().expect("text");
    let lines: Vec<&str> = text.split("\r\n").filter(|l| !l.is_empty()).collect();
    assert_eq!(lines.len(), 300);
    assert_eq!(lines[0], "row 4701 café 日本");
    assert_eq!(lines[299], "row 5000 café 日本");
    assert_eq!(read["truncated"], true);
    assert_eq!(read["format"], "plain");

    // Large: rex stores it and the tail is read from `total - N`; the cut
    // front row (and a cut character) is dropped.
    fake.ctl(
        "fake.set_screen",
        &json!({"block_id": plain, "text": rows(1, 40_000)}),
    );
    let r = call(
        &b,
        "pane.read",
        &json!({"pane_id": plain, "source": "recent", "lines": 300}),
    );
    let text = result(&r)["read"]["text"]
        .as_str()
        .expect("text")
        .to_string();
    let lines: Vec<&str> = text.split("\r\n").filter(|l| !l.is_empty()).collect();
    assert_eq!(lines.len(), 300);
    assert_eq!(lines[0], "row 39701 café 日本");
    assert_eq!(lines[299], "row 40000 café 日本");
    assert!(!text.contains('\u{fffd}'));

    // `visible` is the terminal's rows.
    let r = call(
        &b,
        "pane.read",
        &json!({"pane_id": plain, "source": "visible"}),
    );
    let text = result(&r)["read"]["text"]
        .as_str()
        .expect("text")
        .to_string();
    assert_eq!(
        text.split("\r\n").filter(|l| !l.is_empty()).count(),
        24,
        "the fixture's terminal has 24 rows"
    );

    // A read never asks rex for more than its cap.
    for r in fake
        .block_calls("format", None)
        .iter()
        .chain(fake.block_calls("blob_read", None).iter())
    {
        assert!(
            r["payload"]["args"]["max_bytes"]
                .as_u64()
                .is_none_or(|m| m <= 983_040),
            "{r}"
        );
    }
    // A short output is not "truncated".
    fake.ctl(
        "fake.set_screen",
        &json!({"block_id": plain, "text": rows(1, 10)}),
    );
    let r = call(
        &b,
        "pane.read",
        &json!({"pane_id": plain, "source": "recent", "lines": 300}),
    );
    assert_eq!(result(&r)["read"]["truncated"], false);
}

#[test]
fn an_ansi_read_is_colour_and_rows_of_text() {
    let fake = Fake::start();
    let b = backend(&fake);
    let plain = fake.block("plain").to_string();
    // The fixture's vt screen: SGR, blanks as cursor moves, `\r\n` rows.
    let r = call(
        &b,
        "pane.read",
        &json!({"pane_id": plain, "source": "recent", "lines": 3, "format": "ansi", "strip_ansi": false}),
    );
    let read = &result(&r)["read"];
    assert_eq!(read["format"], "ansi");
    let text = read["text"].as_str().expect("text");
    assert!(text.starts_with("\x1b[0m"));
    assert!(
        text.contains("line 399 \x1b[0m\x1b[1m\x1b[38;5;2mok"),
        "{text:?}"
    );
    assert_eq!(text.matches("\r\n").count(), 3);
}

#[test]
fn keys_and_text_reach_the_pane_as_a_keyboard_would() {
    let fake = Fake::start();
    let b = backend(&fake);
    let plain = fake.block("plain").to_string();
    result(&call(
        &b,
        "pane.send_keys",
        &json!({"pane_id": plain, "keys": ["ctrl+c", "enter"]}),
    ));
    let keys: Vec<Value> = fake
        .requests()
        .into_iter()
        .filter(|r| r["method"] == "client.key")
        .collect();
    assert_eq!(keys.len(), 2);
    assert_eq!(keys[0]["payload"]["block_id"], plain.as_str());
    assert_eq!(keys[0]["payload"]["session_id"], fake.session().as_str());
    assert_eq!(keys[0]["payload"]["key"]["key"], "key_c");
    assert_eq!(keys[0]["payload"]["key"]["mods"], "ctrl");
    assert_eq!(keys[1]["payload"]["key"]["key"], "enter");

    // An unknown key is refused before any key is sent.
    let before = fake.count("client.key");
    let r = call(
        &b,
        "pane.send_keys",
        &json!({"pane_id": plain, "keys": ["enter", "hyper+x"]}),
    );
    assert_eq!(r["error"]["code"], "invalid_request");
    assert_eq!(r["error"]["message"], "unknown key `hyper+x`");
    assert_eq!(fake.count("client.key"), before);

    // One line is typed, several are pasted.
    result(&call(
        &b,
        "pane.send_text",
        &json!({"pane_id": plain, "text": "ls"}),
    ));
    let writes = fake.block_calls("write", Some(&plain));
    assert_eq!(
        writes.last().expect("a write")["payload"]["args"]["data"],
        "ls"
    );
    result(&call(
        &b,
        "pane.send_text",
        &json!({"pane_id": plain, "text": "a\nb"}),
    ));
    let paste = fake
        .requests()
        .into_iter()
        .rfind(|r| r["method"] == "block.event")
        .expect("a paste");
    assert_eq!(
        paste["payload"]["event"],
        json!({"type": "paste", "payload": {"text": "a\nb"}})
    );

    // Text then keys keep their order: the paste goes before the keys.
    let before = fake.requests().len();
    result(&call(
        &b,
        "pane.send_input",
        &json!({"pane_id": plain, "text": "y", "keys": ["enter"]}),
    ));
    let sent: Vec<String> = fake.requests()[before..]
        .iter()
        .map(|r| r["method"].as_str().unwrap_or("").to_string())
        .collect();
    assert_eq!(sent, ["block.event", "client.key"]);
}

#[test]
fn an_id_is_checked_before_it_is_sent_anywhere() {
    let fake = Fake::start();
    let b = backend(&fake);
    let evil = "block:x'; rm -rf /";
    for (method, params) in [
        ("pane.read", json!({"pane_id": evil})),
        (
            "pane.send_keys",
            json!({"pane_id": evil, "keys": ["enter"]}),
        ),
        ("pane.send_text", json!({"pane_id": evil, "text": "x"})),
        ("pane.close", json!({"pane_id": evil})),
        ("tab.close", json!({"tab_id": "window:../../etc"})),
        ("workspace.close", json!({"workspace_id": "session:1"})),
    ] {
        let r = call(&b, method, &params);
        assert!(
            r["error"]["code"]
                .as_str()
                .is_some_and(|c| c.ends_with("_not_found")),
            "{method}: {r}"
        );
    }
    // A well-formed id that rex does not have is refused the same way, without asking rex.
    let r = call(
        &b,
        "pane.read",
        &json!({"pane_id": "block:00000000-0000-7000-8000-000000000000"}),
    );
    assert_eq!(r["error"]["code"], "pane_not_found");
    let seen = serde_json::to_string(&fake.requests()).expect("json");
    assert!(
        !seen.contains("rm -rf /") && !seen.contains("../"),
        "{seen}"
    );
}

#[test]
fn what_rex_cannot_do_is_herdrs_unknown_variant() {
    let fake = Fake::start();
    let b = backend(&fake);
    for m in [
        "worktree.list",
        "server.agent_manifests",
        "integration.install",
        "pane.split",
    ] {
        let r = call(&b, m, &json!({}));
        assert_eq!(r["error"]["code"], "invalid_request", "{m}");
        assert_eq!(
            r["error"]["message"],
            format!("unknown variant `{m}`"),
            "{m}"
        );
    }
    let r = call(
        &b,
        "workspace.create",
        &json!({"cwd": "/tmp", "env": {"A": "1"}}),
    );
    assert_eq!(r["error"]["message"], "unknown field `env`");
    assert_eq!(fake.count("session.create"), 0);
    // An empty env is no env.
    result(&call(
        &b,
        "workspace.create",
        &json!({"cwd": "/tmp", "env": {}}),
    ));
    assert_eq!(fake.count("session.create"), 1);
}

#[test]
fn creating_and_closing_go_through_rex_with_a_login_shell_in_the_folder() {
    let fake = Fake::start();
    let b = backend(&fake);
    let r = call(
        &b,
        "workspace.create",
        &json!({"cwd": "/srv/app", "label": "app", "focus": false}),
    );
    let res = result(&r);
    assert!(res["root_pane"]["pane_id"]
        .as_str()
        .is_some_and(|p| p.starts_with("block:")));
    assert!(res["tab"]["tab_id"]
        .as_str()
        .is_some_and(|p| p.starts_with("window:")));
    let create = fake
        .requests()
        .into_iter()
        .find(|r| r["method"] == "session.create")
        .expect("create");
    assert_eq!(create["payload"]["label"], "app");
    let block = &create["payload"]["initial_windows"][0]["layout"]["block"];
    assert_eq!(block["flavor"], "com.superlogical.terminal.shell");
    assert_eq!(block["options"], json!({"login": true, "cwd": "/srv/app"}));

    let plain = fake.block("plain").to_string();
    result(&call(
        &b,
        "pane.rename",
        &json!({"pane_id": plain, "label": "logs"}),
    ));
    let rename = fake
        .requests()
        .into_iter()
        .find(|r| r["method"] == "session.set_block_label")
        .expect("rename");
    assert_eq!(rename["payload"]["label"], "logs");
    assert_eq!(rename["payload"]["block_id"], plain.as_str());
    result(&call(&b, "pane.close", &json!({"pane_id": plain})));
    assert_eq!(fake.count("block.close"), 1);
}

#[test]
fn process_info_is_labelled_the_way_rex_advises() {
    let fake = Fake::start();
    let b = backend(&fake);
    let r = call(
        &b,
        "pane.process_info",
        &json!({"pane_id": fake.block("plain")}),
    );
    let info = &result(&r)["process_info"];
    let fg = &info["foreground_processes"][0];
    assert_eq!(fg["name"], "sleep");
    assert!(fg["pid"].is_u64());
    assert!(info["shell_pid"].is_u64());
}

#[test]
fn the_connection_redials_after_it_drops_and_open_feeds_end() {
    let fake = Fake::start();
    let b = backend(&fake);
    let live = b.live_for_tests().expect("live");
    let feed = feed(&b, &json!([{"type": "pane.updated"}]));
    assert_eq!(fake.count("session.bootstrap"), 1);
    fake.ctl("fake.drop_clients", &json!({}));
    assert!(
        feed.next_where(|_| true).is_none(),
        "the feed ends when rex hangs up"
    );
    until("the connection to be seen as dead", || live.is_dead());
    // The next call dials again and answers.
    let snap = snapshot(&b);
    assert_eq!(snap["panes"].as_array().expect("p").len(), 7);
    assert_eq!(fake.count("session.bootstrap"), 2);
}

#[test]
fn a_view_change_adds_the_new_block_with_its_state() {
    let fake = Fake::start();
    let b = backend(&fake);
    let feed = feed(
        &b,
        &json!([{"type": "pane.created"}, {"type": "layout.updated"}]),
    );
    let sid = fake.session();
    let mut view: Value = serde_json::from_str(
        &std::fs::read_to_string(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/tests/fixtures/rex/session_view.json"
        ))
        .expect("fixture"),
    )
    .expect("json");
    let new_block = "block:00000000-0000-7000-8000-0000000000aa";
    view["revision"] = json!(99);
    view["windows"].as_array_mut().expect("w").push(json!({
        "window_id": "window:00000000-0000-7000-8000-0000000000bb", "label": "extra", "focused_block_id": new_block,
        "layers": [{"layer_id": "layer:1", "kind": "tiled", "blocks": [{"block_id": new_block, "label": "shell",
            "creator_name": "com.superlogical.terminal", "flavor": "com.superlogical.terminal.shell"}]}]}));
    fake.ctl("fake.set_view", &json!({"session_id": sid, "view": view}));
    fake.ctl(
        "fake.emit",
        &json!({"event": {"type": "session_event", "payload": {"session_id": sid,
            "event": {"type": "session_view_changed", "payload": {"revision": 99}}}}}),
    );
    let e = feed
        .next_where(|e| e["event"] == "pane_created")
        .expect("pane_created");
    assert_eq!(e["data"]["pane"]["pane_id"], new_block);
    feed.next_where(|e| e["event"] == "layout_updated")
        .expect("layout_updated");
    assert_eq!(pane(&snapshot(&b), new_block)["agent_status"], "unknown");
}

#[test]
fn the_screen_is_polled_only_while_it_is_watched_and_someone_listens() {
    use host::backend::rex::Tuning;
    let fake = Fake::start();
    let b = RexBackend::with_socket(&fake.path)
        .with_tuning(Tuning {
            poll_min: Duration::from_millis(10),
            watch_for: Duration::from_secs(60),
        })
        .bind(&client_hello(None));
    let live = b.live_for_tests().expect("live");
    let plain = fake.block("plain").to_string();
    let idle = fake.block("idle").to_string();
    let probes = |block: &str| {
        fake.block_calls("format", Some(block))
            .iter()
            .filter(|r| r["payload"]["args"]["max_bytes"] == 1)
            .count()
    };

    // Read, but nobody asked for `pane.updated`: nothing polls.
    result(&call(
        &b,
        "pane.read",
        &json!({"pane_id": plain, "source": "visible"}),
    ));
    assert!(!live.poller_running());
    // The background profile asks for status only: still nothing.
    let background = feed(
        &b,
        &json!([{"type": "pane.agent_status_changed", "pane_id": plain}]),
    );
    assert!(!live.poller_running());
    drop(background);

    // The foreground profile asks for `pane.updated`: the watched pane is probed, the other is not.
    let fg = feed(&b, &json!([{"type": "pane.updated"}]));
    assert!(live.poller_running());
    until("three probes of the watched pane", || probes(&plain) >= 3);
    assert_eq!(probes(&idle), 0, "a pane nobody read is never probed");

    // A change of the screen reaches the subscriber with a newer revision.
    let before = pane(&snapshot(&b), &plain)["revision"]
        .as_u64()
        .expect("revision");
    fake.ctl(
        "fake.set_screen",
        &json!({"block_id": plain, "text": "something new on the screen"}),
    );
    let e = fg
        .next_where(|e| {
            e["event"] == "pane_updated" && e["data"]["pane"]["pane_id"] == plain.as_str()
        })
        .expect("pane_updated");
    assert!(e["data"]["pane"]["revision"].as_u64().expect("revision") > before);

    // A redraw in place keeps the length (a spinner, a counter): still seen.
    let before = e["data"]["pane"]["revision"].as_u64().expect("revision");
    fake.ctl(
        "fake.set_screen",
        &json!({"block_id": plain, "text": "something NEW on the screen"}),
    );
    let e = fg
        .next_where(|e| {
            e["event"] == "pane_updated"
                && e["data"]["pane"]["pane_id"] == plain.as_str()
                && e["data"]["pane"]["revision"].as_u64() > Some(before)
        })
        .expect("pane_updated for a same-length redraw");
    assert!(e["data"]["pane"]["revision"].as_u64().expect("revision") > before);

    // The last listener leaves: the poller stops.
    drop(fg);
    until("the poller to stop", || !live.poller_running());
}

#[test]
fn a_subscription_naming_a_missing_pane_is_refused_in_the_ack() {
    let fake = Fake::start();
    let b = backend(&fake);
    let mut source = b
        .subscribe(&json!({"subscriptions": [{"type": "pane.agent_status_changed", "pane_id": "block:00000000-0000-7000-8000-000000000000"}]}))
        .expect("subscribe");
    assert_eq!(source.ack()["error"]["code"], "pane_not_found");
    assert!(source.next_event().is_none());
}

#[test]
fn closing_one_feed_leaves_the_connection_and_the_other_feeds() {
    let fake = Fake::start();
    let b = backend(&fake);
    let mut a = b
        .subscribe(&json!({"subscriptions": [{"type": "pane.exited"}]}))
        .expect("a");
    let other = feed(
        &b,
        &json!([{"type": "pane.agent_status_changed", "pane_id": fake.block("idle")}]),
    );
    (a.closer())();
    assert!(a.next_event().is_none());
    fake.ctl(
        "fake.set_records",
        &json!({"block_id": fake.block("idle"), "records": [{"state": "working", "app": "claude-code"}]}),
    );
    let e = other
        .next_where(|e| e["event"] == "pane_agent_status_changed")
        .expect("event");
    assert_eq!(e["data"]["agent_status"], "working");
    assert_eq!(
        fake.count("session.bootstrap"),
        1,
        "one connection for both"
    );
}

#[test]
fn a_rex_that_predates_the_protocol_revision_is_refused_with_a_reason() {
    // A server that welcomes with revision 17 is refused, and says why.
    let dir = tempfile::tempdir().expect("dir");
    let path = dir.path().join("old.sock");
    let listener = std::os::unix::net::UnixListener::bind(&path).expect("bind");
    std::thread::spawn(move || {
        if let Ok((s, _)) = listener.accept() {
            let w = SharedWriter::new(s.try_clone().expect("clone"));
            let mut ws = Ws::accept(s, w, "rex.control.v1").expect("accept");
            let _ = ws.read_message();
            let _ = ws.write_text(
                &json!({"type": "welcome", "protocol": "rex.control.v1", "api_server_revision": 17}).to_string(),
            );
        }
    });
    let b = RexBackend::with_socket(&path).bind(&client_hello(None));
    let err = b
        .call(&json!({"id": "t", "method": "ping"}))
        .expect_err("too old");
    assert_eq!(
        err.to_string(),
        "this rex is too old (API revision 17, need 18 or newer)"
    );
}

#[test]
fn a_key_a_rex_binding_took_still_reaches_the_pane() {
    let fake = Fake::start();
    let b = backend(&fake);
    let plain = fake.block("plain").to_string();
    fake.ctl("fake.handle_keys", &json!({"on": true}));
    result(&call(
        &b,
        "pane.send_keys",
        &json!({"pane_id": plain, "keys": ["enter"]}),
    ));
    let sent: Vec<Value> = fake
        .requests()
        .into_iter()
        .filter(|r| r["method"] == "client.key" || r["method"] == "block.event")
        .collect();
    assert_eq!(sent.len(), 2, "{sent:?}");
    assert_eq!(sent[1]["method"], "block.event");
    assert_eq!(sent[1]["payload"]["event"]["type"], "key");
    assert_eq!(sent[1]["payload"]["event"]["payload"]["key"], "enter");
}

#[test]
fn a_message_to_an_agent_is_refused_while_it_waits_for_an_answer() {
    let fake = Fake::start();
    let b = backend(&fake);
    // `blocked` waits for an answer, `plain` has no agent, `idle` is at its prompt.
    let r = call(
        &b,
        "agent.prompt",
        &json!({"target": fake.block("blocked"), "text": "hello"}),
    );
    assert_eq!(r["error"]["code"], "agent_blocked");
    let r = call(
        &b,
        "agent.prompt",
        &json!({"target": fake.block("plain"), "text": "hello"}),
    );
    assert_eq!(r["error"]["code"], "agent_not_found");
    assert_eq!(fake.count("block.event"), 0, "nothing was typed");
    assert_eq!(fake.count("client.key"), 0);

    result(&call(
        &b,
        "agent.prompt",
        &json!({"target": fake.block("idle"), "text": "hello"}),
    ));
    let sent: Vec<String> = fake
        .requests()
        .iter()
        .filter(|r| r["method"] == "block.event" || r["method"] == "client.key")
        .map(|r| r["method"].as_str().unwrap_or("").to_string())
        .collect();
    assert_eq!(sent, ["block.event", "client.key"], "the text, then Enter");
}
