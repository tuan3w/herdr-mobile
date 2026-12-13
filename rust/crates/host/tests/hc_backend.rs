//! The herdr-core backend against `common::hc`'s fake core. The backend answers
//! in herdr's words, so these tests read like the app does:
//! `session.snapshot`, `pane.read`, `pane.send_keys`, and an `events` feed.

mod common;

use common::client_hello;
use common::hc::{lock, terminal, Core};
use host::backend::hc::HcBackend;
use host::backend::Backend;
use serde_json::{json, Value};
use std::sync::mpsc::{channel, Receiver};
use std::time::{Duration, Instant};

const WAIT: Duration = Duration::from_secs(10);

fn call(b: &HcBackend, method: &str, params: &Value) -> Value {
    b.call(&json!({"id": "t", "method": method, "params": params}))
        .expect("backend call")
}

fn result(answer: &Value) -> &Value {
    assert!(answer.get("error").is_none(), "{answer}");
    &answer["result"]
}

fn snapshot(b: &HcBackend) -> Value {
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

fn feed(b: &HcBackend, subscriptions: &Value) -> Feed {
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
    /// The next event named `name`; others pass by. `None` when the feed ended.
    fn next(&self, name: &str) -> Option<Value> {
        let deadline = Instant::now() + WAIT;
        loop {
            let left = deadline.saturating_duration_since(Instant::now());
            match self.rx.recv_timeout(left).expect("no event in time") {
                Some(e) if e["event"] == name => return Some(e),
                Some(_) => {}
                None => return None,
            }
        }
    }
}

fn layout() -> Value {
    json!({"spaces": [{"id": "spA", "name": "", "folder": "/home/me/app", "tabs": [
        {"id": "tbA", "name": "", "root": {"type": "row", "children": [
            {"type": "block", "content": {"terminal": "t2"}},
            {"type": "block", "content": {"terminal": "t1"}}]}}]}]})
}

fn labelled() -> Value {
    json!({"labels": {"herdr.space": "spA", "herdr.tab": "tbA"}})
}

fn agent_core() -> Core {
    let working = terminal(
        "t1",
        &json!({"labels": {"herdr.space": "spA", "herdr.tab": "tbA", "herdr.seen": "0"},
            "status": {"state": "working", "app": "omp"}, "reported": true, "status_ms": 50}),
    );
    let mut shell = terminal("t2", &labelled());
    shell["foreground"] =
        json!({"name": "zsh", "cwd": "/home/me/app/src", "pid": 3, "argv": ["zsh"]});
    Core::start(vec![working, shell], layout())
}

fn wait_until(what: &str, mut f: impl FnMut() -> bool) {
    let deadline = Instant::now() + WAIT;
    while !f() {
        assert!(Instant::now() < deadline, "timed out: {what}");
        std::thread::sleep(Duration::from_millis(10));
    }
}

#[test]
fn the_snapshot_is_the_desktop_apps_spaces_tabs_and_terminals_in_herdrs_words() {
    let core = agent_core();
    let b = core.backend();
    let snap = snapshot(&b);
    assert_eq!(snap["version"], "0.1.23");
    let ws = &snap["workspaces"][0];
    assert_eq!(ws["workspace_id"], "spA");
    // The space has no name: its folder names it.
    assert_eq!(ws["label"], "app");
    assert_eq!(ws["agent_status"], "working");
    assert_eq!(snap["tabs"][0]["tab_id"], "tbA");
    // The layout's order wins over the address order.
    let order: Vec<&str> = snap["panes"]
        .as_array()
        .expect("panes")
        .iter()
        .filter_map(|p| p["pane_id"].as_str())
        .collect();
    assert_eq!(order, ["t2", "t1"]);
    let agent = pane(&snap, "t1");
    assert_eq!(agent["agent"], "omp");
    assert_eq!(agent["agent_status"], "working");
    assert_eq!(pane(&snap, "t2")["agent_status"], "unknown");
    assert_eq!(pane(&snap, "t2")["foreground_cwd"], "/home/me/app/src");
    assert_eq!(snap["agents"].as_array().map(Vec::len), Some(1));
}

#[test]
fn a_terminal_with_no_space_is_listed_under_other_terminals() {
    let core = Core::start(vec![terminal("t7", &json!({}))], Value::Null);
    let snap = snapshot(&core.backend());
    assert_eq!(snap["workspaces"][0]["label"], "Other terminals");
    assert_eq!(pane(&snap, "t7")["workspace_id"], "hc:other");
}

#[test]
fn pane_read_is_plain_rows_without_the_blank_tail_and_asks_for_history_only_when_recent() {
    let core = agent_core();
    lock(&core.state)
        .screens
        .insert("t1".into(), "one\ntwo\nthree\n\n\n".into());
    let b = core.backend();
    let visible = call(
        &b,
        "pane.read",
        &json!({"pane_id": "t1", "source": "visible"}),
    );
    let read = &result(&visible)["read"];
    assert_eq!(read["text"], "one\r\ntwo\r\nthree\r\n");
    assert_eq!(read["format"], "plain");
    assert_eq!(read["truncated"], false);
    assert_eq!(read["workspace_id"], "spA");
    let recent = call(
        &b,
        "pane.read",
        &json!({"pane_id": "t1", "source": "recent", "lines": 2}),
    );
    // Two rows of history above the screen are the core's `lines`; the answer
    // is cut to them and the screen.
    assert_eq!(result(&recent)["read"]["text"], "one\r\ntwo\r\nthree\r\n");
    let asked: Vec<Value> = core.calls("terminal.read");
    assert_eq!(asked[0]["lines"], 0);
    assert_eq!(asked[1]["lines"], 2);
    // A revision follows the text.
    let again = call(
        &b,
        "pane.read",
        &json!({"pane_id": "t1", "source": "visible"}),
    );
    assert_eq!(result(&again)["read"]["revision"], read["revision"]);
}

#[test]
fn keys_reach_the_core_by_its_names_and_a_capital_is_shifted() {
    let core = agent_core();
    let b = core.backend();
    let sent = call(
        &b,
        "pane.send_keys",
        &json!({"pane_id": "t1", "keys": ["esc", "G", "page_up", "ctrl+c"]}),
    );
    assert_eq!(result(&sent)["type"], "ok");
    assert_eq!(
        core.calls("terminal.keys")[0],
        json!({"terminal": "t1", "keys": ["esc", "shift+g", "pageup", "ctrl+c"]})
    );
    let gone = call(
        &b,
        "pane.send_keys",
        &json!({"pane_id": "t99", "keys": ["esc"]}),
    );
    assert_eq!(gone["error"]["code"], "pane_not_found");
}

#[test]
fn a_line_is_the_cores_message_and_text_without_enter_is_typed_raw() {
    let core = agent_core();
    let b = core.backend();
    call(
        &b,
        "pane.send_input",
        &json!({"pane_id": "t1", "text": "go on", "keys": ["enter"]}),
    );
    // Forced: the app answers a dialog this way too.
    assert_eq!(
        core.calls("terminal.send")[0],
        json!({"terminal": "t1", "text": "go on", "force": true})
    );
    call(
        &b,
        "pane.send_text",
        &json!({"pane_id": "t1", "text": "ls -l"}),
    );
    call(
        &b,
        "pane.send_text",
        &json!({"pane_id": "t1", "text": "a\nb"}),
    );
    let typed = lock(&core.state).typed.clone();
    assert_eq!(typed[0], ("t1".to_string(), b"ls -l".to_vec()));
    // Lines are a bracketed paste, so a program that asked for it runs none of them.
    assert_eq!(typed[1].1, b"\x1b[200~a\rb\x1b[201~".to_vec());
    // The attach names the terminal's own size, so typing never resizes it.
    let attach = &core.calls("terminal.attach")[0];
    assert_eq!(
        (attach["cols"].clone(), attach["rows"].clone()),
        (json!(100), json!(30))
    );
}

#[test]
fn a_message_to_an_agent_is_refused_while_it_waits_for_an_answer() {
    let blocked = terminal(
        "t1",
        &json!({"labels": {"herdr.space": "spA", "herdr.tab": "tbA"},
            "status": {"state": "blocked", "app": "claude-code", "msg": "run it?"}, "reported": true}),
    );
    let idle = terminal(
        "t2",
        &json!({"labels": {"herdr.space": "spA", "herdr.tab": "tbA"},
            "status": {"state": "idle", "app": "omp"}, "reported": true}),
    );
    let core = Core::start(vec![blocked, idle, terminal("t3", &labelled())], layout());
    let b = core.backend();
    let refused = call(&b, "agent.prompt", &json!({"target": "t1", "text": "hi"}));
    assert_eq!(refused["error"]["code"], "agent_blocked");
    assert_eq!(
        call(&b, "agent.prompt", &json!({"target": "t3", "text": "hi"}))["error"]["code"],
        "agent_not_found"
    );
    assert!(core.calls("terminal.send").is_empty(), "nothing was typed");
    let sent = call(&b, "agent.prompt", &json!({"target": "t2", "text": "hi"}));
    assert_eq!(result(&sent)["type"], "ok");
    assert_eq!(core.calls("terminal.send")[0]["text"], "hi");
}

#[test]
fn a_status_event_becomes_herdrs_status_change_and_a_finished_terminal_is_a_closed_pane() {
    let core = agent_core();
    let b = core.backend();
    snapshot(&b);
    let f = feed(
        &b,
        &json!([{"type": "pane.agent_status_changed"}, {"type": "pane.closed"}]),
    );
    assert_eq!(f.ack["result"]["type"], "subscription_started");
    core.push(
        "status",
        Some("t1"),
        &json!({"status": {"state": "blocked", "app": "omp", "msg": "delete it?"}, "records": {},
            "reported": true, "status_ms": 60}),
    );
    let e = f.next("pane_agent_status_changed").expect("event");
    assert_eq!(e["data"]["pane_id"], "t1");
    assert_eq!(e["data"]["agent_status"], "blocked");
    assert_eq!(e["data"]["state_labels"]["blocked"], "delete it?");
    core.push(
        "finished",
        Some("t1"),
        &json!({"reason": "exited", "exit_code": 0, "finished_ms": 9}),
    );
    assert_eq!(
        f.next("pane_closed").expect("event")["data"]["pane_id"],
        "t1"
    );
    assert!(snapshot(&b)["panes"]
        .as_array()
        .expect("panes")
        .iter()
        .all(|p| p["pane_id"] != "t1"));
}

#[test]
fn a_changed_layout_document_is_read_again() {
    let core = agent_core();
    let b = core.backend();
    snapshot(&b);
    let f = feed(&b, &json!([{"type": "workspace.renamed"}]));
    {
        let mut st = lock(&core.state);
        st.layout["spaces"][0]["name"] = json!("backend");
        st.layout_version += 1;
    }
    core.push("doc", None, &json!({"name": "herdr-app", "version": 2}));
    let e = f.next("workspace_renamed").expect("event");
    assert_eq!(e["data"]["label"], "backend");
    assert_eq!(snapshot(&b)["workspaces"][0]["label"], "backend");
}

#[test]
fn a_core_that_cannot_stream_is_polled_and_a_changed_screen_is_a_pane_update() {
    let core = agent_core();
    {
        let mut st = lock(&core.state);
        st.screens.insert("t1".into(), "one".into());
        st.attach_fails = true;
    }
    let backend = HcBackend::with_socket(core.path())
        .with_tuning(host::backend::hc::Tuning {
            poll_every: Duration::from_millis(20),
            watch_for: Duration::from_secs(30),
        })
        .bind(&client_hello(None));
    let f = feed(
        &backend,
        &json!([{"type": "pane.updated", "pane_id": "t1"}]),
    );
    call(
        &backend,
        "pane.read",
        &json!({"pane_id": "t1", "source": "visible"}),
    );
    // The poll has seen "one"; now the screen changes.
    std::thread::sleep(Duration::from_millis(150));
    lock(&core.state).screens.insert("t1".into(), "two".into());
    let e = f.next("pane_updated").expect("event");
    assert_eq!(e["data"]["pane"]["pane_id"], "t1");
}

#[test]
fn when_the_core_hangs_up_every_feed_ends_and_the_next_call_dials_again() {
    let core = agent_core();
    let b = core.backend();
    snapshot(&b);
    let f = feed(&b, &json!([{"type": "pane.updated"}]));
    core.hang_up();
    assert!(f.next("never").is_none(), "the feed ends");
    wait_until("a fresh subscription", || {
        b.call(&json!({"id": "t", "method": "ping", "params": {}}))
            .is_ok_and(|a| a["result"]["type"] == "pong")
    });
    assert_eq!(result(&call(&b, "ping", &json!({})))["version"], "0.1.23");
}

#[test]
fn closing_a_pane_ends_its_terminal_and_closing_a_tab_ends_all_of_them() {
    let core = Core::start(
        vec![
            terminal("t1", &labelled()),
            terminal("t2", &labelled()),
            terminal("t3", &labelled()),
        ],
        layout(),
    );
    let b = core.backend();
    assert_eq!(
        result(&call(&b, "pane.close", &json!({"pane_id": "t3"})))["type"],
        "ok"
    );
    assert_eq!(core.calls("terminal.kill"), [json!({"terminal": "t3"})]);
    assert!(snapshot(&b)["panes"]
        .as_array()
        .expect("panes")
        .iter()
        .all(|p| p["pane_id"] != "t3"));
    call(&b, "tab.close", &json!({"tab_id": "tbA"}));
    let snap = snapshot(&b);
    assert_eq!(snap["panes"].as_array().map(Vec::len), Some(0));
    assert_eq!(snap["workspaces"].as_array().map(Vec::len), Some(0));
    let gone = call(&b, "tab.close", &json!({"tab_id": "tbA"}));
    assert_eq!(gone["error"]["code"], "tab_not_found");
}

#[test]
fn a_new_workspace_is_a_labelled_shell_the_desktop_app_adopts() {
    let core = agent_core();
    let b = core.backend();
    let made = call(
        &b,
        "workspace.create",
        &json!({"cwd": "/srv/api", "focus": false}),
    );
    let r = result(&made);
    assert_eq!(r["type"], "workspace_created");
    let run = &core.calls("terminal.run")[0];
    assert_eq!(run["cwd"], "/srv/api");
    assert_eq!(run["keep"], true);
    let space = run["labels"]["herdr.space"].as_str().expect("space label");
    let tab = run["labels"]["herdr.tab"].as_str().expect("tab label");
    assert!(space.starts_with("sp") && space.len() == 34, "{space}");
    assert_eq!(run["labels"]["herdr.seen"], "0");
    // The answer names what the app lists, under the ids the labels carry.
    assert_eq!(r["workspace"]["workspace_id"], space);
    assert_eq!(r["tab"]["tab_id"], tab);
    let root = r["root_pane"]["pane_id"].as_str().expect("pane");
    assert_eq!(pane(&snapshot(&b), root)["workspace_id"], space);
    // A tab in an existing workspace starts where its first pane is.
    let tab = call(&b, "tab.create", &json!({"workspace_id": "spA"}));
    assert_eq!(result(&tab)["type"], "tab_created");
    assert_eq!(
        core.calls("terminal.run")[1]["labels"]["herdr.space"],
        "spA"
    );
    assert_eq!(core.calls("terminal.run")[1]["cwd"], "/home/me/app/src");
}

#[test]
fn renaming_edits_the_desktop_apps_layout_and_retries_a_write_the_app_beat_it_to() {
    let core = agent_core();
    lock(&core.state).conflict_once = true;
    let b = core.backend();
    snapshot(&b);
    let renamed = call(
        &b,
        "workspace.rename",
        &json!({"workspace_id": "spA", "label": "api"}),
    );
    assert_eq!(result(&renamed)["type"], "ok");
    assert_eq!(lock(&core.state).layout["spaces"][0]["name"], "api");
    assert_eq!(
        core.calls("doc.set").len(),
        2,
        "the first write found the version moved"
    );
    assert_eq!(snapshot(&b)["workspaces"][0]["label"], "api");
    call(&b, "tab.rename", &json!({"tab_id": "tbA", "label": "logs"}));
    assert_eq!(
        lock(&core.state).layout["spaces"][0]["tabs"][0]["name"],
        "logs"
    );
    assert_eq!(snapshot(&b)["tabs"][0]["label"], "logs");
}

#[test]
fn what_the_desktop_app_has_not_placed_says_so_and_the_other_workspace_takes_no_new_tab() {
    // A terminal in a space the layout does not have, and one in no space.
    let core = Core::start(
        vec![
            terminal(
                "t1",
                &json!({"labels": {"herdr.space": "spZ", "herdr.tab": "tbZ"}}),
            ),
            terminal("t3", &json!({})),
        ],
        layout(),
    );
    let b = core.backend();
    for (method, params) in [
        (
            "workspace.rename",
            json!({"workspace_id": "spZ", "label": "x"}),
        ),
        ("tab.rename", json!({"tab_id": "tbZ", "label": "x"})),
    ] {
        let a = call(&b, method, &params);
        // Not a code the app words as "that is gone": the host's own sentence is the answer.
        assert_eq!(a["error"]["code"], "not_in_layout", "{method}");
        assert!(a["error"]["message"]
            .as_str()
            .is_some_and(|m| m.contains("layout")));
    }
    let a = call(&b, "tab.create", &json!({"workspace_id": "hc:other"}));
    assert_eq!(a["error"]["code"], "invalid_request");
    assert!(
        core.calls("terminal.run").is_empty(),
        "nothing was started under a made-up space"
    );
}

#[test]
fn what_the_core_cannot_do_is_unsupported_the_way_herdr_says_it() {
    let core = agent_core();
    let b = core.backend();
    for method in [
        "worktree.list",
        "pane.split",
        "pane.rename",
        "integration.install",
    ] {
        let a = call(&b, method, &json!({"pane_id": "t1"}));
        assert_eq!(a["error"]["code"], "invalid_request", "{method}");
        assert!(a["error"]["message"]
            .as_str()
            .is_some_and(|m| m.contains("unknown variant")));
    }
}

#[test]
fn an_unreachable_core_is_unavailable_not_a_hang() {
    let dir = tempfile::tempdir().expect("dir");
    let b = HcBackend::with_socket(dir.path().join("none.sock")).bind(&client_hello(None));
    assert!(matches!(
        b.call(&json!({"id": "t", "method": "ping", "params": {}})),
        Err(host::backend::BackendError::Unavailable(_))
    ));
}

#[test]
fn looking_raises_the_shared_seen_turn_once_and_unread_lowers_it() {
    let finished = terminal(
        "t1",
        &json!({"labels": {"herdr.space": "spA", "herdr.tab": "tbA", "herdr.seen": "1"}, "turn": 3,
            "status": {"state": "idle", "app": "omp"}, "reported": true}),
    );
    let fresh = terminal("t2", &labelled());
    let core = Core::start(vec![finished, fresh], layout());
    let b = core.backend();
    let seen = |a: &Value| a["result"]["type"] == "ok";
    assert!(seen(&call(&b, "pane.mark_seen", &json!({"pane_id": "t1"}))));
    let labels = core.calls("terminal.label");
    assert_eq!(
        labels,
        [json!({"terminal": "t1", "labels": {"herdr.seen": "3"}})]
    );
    // Seen already: nothing more is written, and a pane's status is idle now.
    call(&b, "pane.mark_seen", &json!({"pane_id": "t1"}));
    assert_eq!(core.calls("terminal.label").len(), 1);
    assert_eq!(pane(&snapshot(&b), "t1")["agent_status"], "idle");
    // Unread is the one lower write: the turn before the last.
    call(
        &b,
        "pane.mark_seen",
        &json!({"pane_id": "t1", "seen": false}),
    );
    assert_eq!(core.calls("terminal.label")[1]["labels"]["herdr.seen"], "2");
    assert_eq!(pane(&snapshot(&b), "t1")["agent_status"], "done");
    // A terminal that never finished a turn has nothing to mark either way.
    call(
        &b,
        "pane.mark_seen",
        &json!({"pane_id": "t2", "seen": false}),
    );
    assert_eq!(core.calls("terminal.label").len(), 2);
    // Looking joins a terminal that no client has marked yet.
    call(&b, "pane.mark_seen", &json!({"pane_id": "t2"}));
    assert_eq!(core.calls("terminal.label")[2]["labels"]["herdr.seen"], "0");
}

#[test]
fn a_pinned_terminal_is_marked_and_the_cores_logout_warning_is_passed_on() {
    let pinned = terminal(
        "t1",
        &json!({"labels": {"herdr.space": "spA", "herdr.tab": "tbA", "herdr.pinned": "1"}}),
    );
    let core = Core::start(vec![pinned, terminal("t2", &labelled())], layout());
    let b = core.backend();
    let snap = snapshot(&b);
    assert_eq!(pane(&snap, "t1")["pinned"], true);
    assert!(pane(&snap, "t2").get("pinned").is_none());
    let status = result(&call(&b, "server.status", &json!({}))).clone();
    assert_eq!(status["keeps_running_after_logout"], false);
    assert_eq!(status["logout_linger_user"], "me");
}

#[test]
fn a_blocked_sub_agent_turns_up_on_the_board_through_a_status_event() {
    let core = agent_core();
    let b = core.backend();
    snapshot(&b);
    let f = feed(&b, &json!([{"type": "pane.agent_status_changed"}]));
    core.push(
        "status",
        Some("t1"),
        &json!({"status": {"state": "working", "app": "omp"}, "reported": true, "status_ms": 70,
            "records": {"review/security": {"state": "blocked", "kind": "permission", "msg": "run curl?"}}}),
    );
    let e = f.next("pane_agent_status_changed").expect("event");
    assert_eq!(e["data"]["agent_status"], "blocked");
    assert_eq!(e["data"]["state_labels"]["blocked"], "security: run curl?");
}

#[test]
fn an_ansi_read_keeps_the_colours_of_the_cores_paint_and_a_core_that_cannot_paint_answers_plain() {
    let core = agent_core();
    {
        let mut st = lock(&core.state);
        st.paints.insert(
            "t1".into(),
            "\x18\x1b[!p\x1b[H\x1b[2Jold\x1b[0m\r\n\n\n\x1b[H\x1b[2J\x1b[3g\x1b[H\x1b[0m\x1b[38;5;1mred\x1b[0m ok\r\nline2\x1b[3;1H\x1b[0m"
                .into(),
        );
        st.screens.insert("t1".into(), "red ok\nline2\n\n".into());
    }
    let b = core.backend();
    let read = |params: Value| call(&b, "pane.read", &params);
    let r = read(json!({"pane_id": "t1", "source": "recent", "lines": 5, "format": "ansi"}));
    let r = &result(&r)["read"];
    assert_eq!(r["format"], "ansi");
    assert_eq!(
        r["text"],
        "\x1b[0mold\x1b[0m\r\n\x1b[0m\x1b[38;5;1mred\x1b[0m ok\r\nline2\r\n"
    );
    // The core was asked as a watcher, for the history that was wanted.
    let attach = &core.calls("terminal.attach")[0];
    assert_eq!(
        (attach["observe"].clone(), attach["history"].clone()),
        (json!(true), json!(5))
    );
    // The screen alone is not the history above it.
    let r = read(json!({"pane_id": "t1", "source": "visible", "format": "ansi"}));
    assert_eq!(
        result(&r)["read"]["text"],
        "\x1b[0m\x1b[0m\x1b[38;5;1mred\x1b[0m ok\r\nline2\r\n"
    );
    // A core that cannot paint: the plain screen, and the answer says so.
    lock(&core.state).attach_fails = true;
    let r = read(json!({"pane_id": "t1", "source": "visible", "format": "ansi"}));
    assert_eq!(result(&r)["read"]["format"], "plain");
    assert_eq!(result(&r)["read"]["text"], "red ok\r\nline2\r\n");
    // A pane that is gone is gone, not a plain read of nothing.
    let r = read(json!({"pane_id": "t99", "source": "visible", "format": "ansi"}));
    assert_eq!(r["error"]["code"], "pane_not_found");
}

#[test]
fn output_on_a_watched_terminal_is_a_pane_update_at_once_without_polling() {
    let core = agent_core();
    let b = core.backend();
    let f = feed(&b, &json!([{"type": "pane.updated", "pane_id": "t1"}]));
    // A coloured read is itself an attach (the paint); the watcher's is the second.
    call(
        &b,
        "pane.read",
        &json!({"pane_id": "t1", "source": "visible", "format": "ansi"}),
    );
    wait_until("the watcher attached", || {
        core.calls("terminal.attach").len() >= 2
    });
    std::thread::sleep(Duration::from_millis(100));
    let started = Instant::now();
    core.output("t1", b"new output");
    let e = f.next("pane_updated").expect("event");
    assert_eq!(e["data"]["pane"]["pane_id"], "t1");
    assert!(
        started.elapsed() < Duration::from_millis(900),
        "an event, not the one-second poll: {:?}",
        started.elapsed()
    );
    // A burst is one update, not one per write.
    let before = e["data"]["pane"]["revision"].as_u64().expect("revision");
    for _ in 0..5 {
        core.output("t1", b"x");
    }
    let e = f.next("pane_updated").expect("event");
    assert!(e["data"]["pane"]["revision"].as_u64().expect("revision") > before);
    assert!(
        core.calls("terminal.read").is_empty(),
        "no screen was polled: {:?}",
        core.calls("terminal.read")
    );
}

// ---- fuzz ----

fn garbage(rng: &mut common::Rng) -> Value {
    rng.pick(&[
        Value::Null,
        json!(0),
        json!(-1),
        json!(u64::MAX),
        json!(1.5),
        json!(true),
        json!(""),
        json!("x"),
        json!("t1"),
        json!("t2"),
        json!("t404"),
        json!("spA"),
        json!("tbA"),
        json!("box/t1"),
        json!("\u{1f600}"),
        json!("a\nb"),
        json!([]),
        json!(["esc", "G", "ctrl+c"]),
        json!(["nope"]),
        json!([1, null]),
        json!({}),
        json!({"a": [1]}),
    ])
    .clone()
}

fn params(rng: &mut common::Rng) -> Value {
    let mut p = serde_json::Map::new();
    for key in [
        "pane_id",
        "target",
        "tab_id",
        "workspace_id",
        "text",
        "keys",
        "label",
        "source",
        "lines",
        "format",
        "cwd",
        "env",
        "seen",
        "focus",
        "subscriptions",
    ] {
        if rng.chance(3) {
            p.insert(key.into(), garbage(rng));
        }
    }
    if rng.chance(2) {
        p.insert("pane_id".into(), json!(*rng.pick(&["t1", "t2", "t3"])));
    }
    if rng.chance(8) {
        return garbage(rng);
    }
    Value::Object(p)
}

/// What a board must hold after anything: one pane per live terminal, panes in tabs in workspaces.
fn consistent(b: &HcBackend, at: &str) {
    let snap = snapshot(b);
    let panes = snap["panes"].as_array().expect("panes");
    let mut seen = std::collections::HashSet::new();
    for p in panes {
        assert!(
            seen.insert(p["pane_id"].as_str().expect("id").to_string()),
            "{at}: pane twice"
        );
        assert!(
            snap["tabs"]
                .as_array()
                .expect("tabs")
                .iter()
                .any(|t| t["tab_id"] == p["tab_id"]),
            "{at}: a pane with no tab"
        );
    }
}

#[test]
fn fuzz_any_request_is_answered_in_herdrs_shape_and_leaves_a_consistent_board() {
    let methods = [
        "ping",
        "session.snapshot",
        "pane.read",
        "pane.send_text",
        "pane.send_keys",
        "pane.send_input",
        "agent.prompt",
        "pane.process_info",
        "pane.close",
        "pane.mark_seen",
        "pane.rename",
        "pane.split",
        "tab.rename",
        "tab.close",
        "tab.create",
        "workspace.create",
        "workspace.rename",
        "workspace.close",
        "server.status",
        "server.agent_manifests",
        "worktree.list",
        "",
        "a.b.c",
        "\u{1f600}",
    ];
    for seed in 0..40u64 {
        let mut rng = common::Rng::new(seed);
        let core = Core::start(
            vec![
                terminal(
                    "t1",
                    &json!({"labels": {"herdr.space": "spA", "herdr.tab": "tbA"}, "turn": 2,
                    "status": {"state": "idle", "app": "omp"}, "reported": true}),
                ),
                terminal("t2", &labelled()),
                terminal("t3", &json!({})),
            ],
            layout(),
        );
        let b = core.backend();
        for step in 0..60 {
            let method = *rng.pick(&methods);
            let p = params(&mut rng);
            let at = format!("seed {seed} step {step}: {method} {p}");
            let answer = b
                .call(&json!({"id": step, "method": method, "params": p}))
                .unwrap_or_else(|e| panic!("{at}: {e}"));
            let first = answer.as_object().and_then(|o| o.keys().next().cloned());
            assert_eq!(first.as_deref(), Some("id"), "{at}: {answer}");
            assert_eq!(answer["id"], json!(step), "{at}");
            match (answer.get("result"), answer.get("error")) {
                (Some(_), None) => {}
                (None, Some(e)) => {
                    assert!(
                        e["code"].as_str().is_some_and(|c| !c.is_empty()),
                        "{at}: {answer}"
                    );
                    assert!(e["message"].is_string(), "{at}: {answer}");
                }
                _ => panic!("{at}: neither one result nor one error: {answer}"),
            }
            if step % 10 == 9 {
                consistent(&b, &format!("seed {seed} step {step}"));
            }
        }
    }
}

#[test]
fn fuzz_a_core_that_speaks_badly_does_not_end_the_feed_or_the_board() {
    let junk = [
        "", "{", "}", "null", "[]", "42", "\"s\"", "{\"method\":\"event\"}", "{\"method\":\"event\",\"params\":null}",
        "{\"method\":\"event\",\"params\":{\"type\":5,\"terminal\":7,\"data\":[]}}",
        "{\"method\":\"event\",\"params\":{\"type\":\"status\",\"terminal\":\"t1\",\"data\":{\"status\":5,\"records\":\"x\"}}}",
        "{\"method\":\"event\",\"params\":{\"type\":\"labels\",\"terminal\":\"t1\",\"data\":{\"labels\":null,\"record\":{\"address\":3}}}}",
        "{\"method\":\"event\",\"params\":{\"type\":\"created\",\"terminal\":\"t9\",\"data\":{\"address\":\"../../x\"}}}",
        "{\"method\":\"missed\",\"params\":{\"terminals\":\"no\"}}",
        "{\"method\":\"heartbeat\"}", "\u{0}\u{1}", "{\"a\":1e999}",
    ];
    for seed in 0..30u64 {
        let mut rng = common::Rng::new(seed);
        let core = agent_core();
        let b = core.backend();
        snapshot(&b);
        let f = feed(&b, &json!([{"type": "pane.agent_status_changed"}]));
        for _ in 0..rng.below(25) + 1 {
            core.push_raw(rng.pick(&junk));
        }
        // After it all, an honest event still arrives and the board is whole.
        core.push(
            "status",
            Some("t1"),
            &json!({"status": {"state": "blocked", "app": "omp"}, "records": {}, "reported": true, "status_ms": 9}),
        );
        let e = f
            .next("pane_agent_status_changed")
            .expect("the feed survived");
        assert_eq!(e["data"]["pane_id"], "t1", "seed {seed}");
        consistent(&b, &format!("seed {seed}"));
    }
}

fn many(n: usize) -> Core {
    let terminals = (1..=n)
        .map(|i| terminal(&format!("t{i}"), &labelled()))
        .collect();
    Core::start(terminals, Value::Null)
}

fn tuned(core: &Core, watch_for: Duration) -> HcBackend {
    HcBackend::with_socket(core.path())
        .with_tuning(host::backend::hc::Tuning {
            poll_every: Duration::from_millis(40),
            watch_for,
        })
        .bind(&client_hello(None))
}

/// The panes a feed says were updated, until `want` of them or the time runs out.
fn updated(f: &Feed, want: usize, within: Duration) -> std::collections::BTreeSet<String> {
    let mut seen = std::collections::BTreeSet::new();
    let deadline = Instant::now() + within;
    while seen.len() < want {
        let left = deadline.saturating_duration_since(Instant::now());
        match f.rx.recv_timeout(left) {
            Ok(Some(e)) if e["event"] == "pane_updated" => {
                if let Some(p) = e["data"]["pane"]["pane_id"].as_str() {
                    seen.insert(p.to_string());
                }
            }
            Ok(Some(_)) => {}
            _ => break,
        }
    }
    seen
}

#[test]
fn more_watched_panes_than_streams_are_all_kept_current_the_rest_by_polling() {
    let core = many(10);
    let b = tuned(&core, Duration::from_secs(30));
    let f = feed(&b, &json!([{"type": "pane.updated"}]));
    for i in 1..=10 {
        call(
            &b,
            "pane.read",
            &json!({"pane_id": format!("t{i}"), "source": "visible", "format": "ansi"}),
        );
        lock(&core.state)
            .screens
            .insert(format!("t{i}"), "one".into());
    }
    // Let the watchers attach and the pollers take their first reading.
    wait_until("six streams", || {
        core.calls("terminal.attach").len() >= 10 + 6
    });
    std::thread::sleep(Duration::from_millis(300));
    for i in 1..=10 {
        lock(&core.state)
            .screens
            .insert(format!("t{i}"), "two".into());
        core.output(&format!("t{i}"), b"two");
    }
    let seen = updated(&f, 10, Duration::from_secs(5));
    assert_eq!(seen.len(), 10, "{seen:?}");
}

#[test]
fn a_pane_nobody_reads_any_more_is_let_go() {
    // The watch lasts 600 ms and a slow runner can need longer than that to open a
    // stream, so each try reads the pane again (which keeps it watched) and sends output
    // (the core's observer may register just after its attach was counted).
    let nudge = |core: &Core, b: &HcBackend, f: &Feed| -> bool {
        (0..25).any(|_| {
            call(
                b,
                "pane.read",
                &json!({"pane_id": "t1", "source": "visible", "format": "ansi"}),
            );
            std::thread::sleep(Duration::from_millis(50));
            core.output("t1", b"x");
            !updated(f, 1, Duration::from_millis(100)).is_empty()
        })
    };
    let core = many(1);
    let b = tuned(&core, Duration::from_millis(600));
    let f = feed(&b, &json!([{"type": "pane.updated"}]));
    call(
        &b,
        "pane.read",
        &json!({"pane_id": "t1", "source": "visible", "format": "ansi"}),
    );
    assert!(nudge(&core, &b, &f), "a watched pane is news");
    // Unread for longer than the watch lasts: the stream is closed, output is no news.
    std::thread::sleep(Duration::from_millis(2000));
    while f.rx.try_recv().is_ok() {}
    core.output("t1", b"y");
    assert!(updated(&f, 1, Duration::from_millis(500)).is_empty());
    // Read again: watched again.
    call(
        &b,
        "pane.read",
        &json!({"pane_id": "t1", "source": "visible", "format": "ansi"}),
    );
    assert!(nudge(&core, &b, &f), "a pane read again is watched again");
}

#[test]
fn fuzz_reads_hang_ups_and_output_in_any_order_never_stall_or_panic() {
    for seed in 0..12u64 {
        let mut rng = common::Rng::new(seed);
        let core = many(4);
        let b = tuned(&core, Duration::from_millis(100 + rng.below(300) as u64));
        let f = feed(
            &b,
            &json!([{"type": "pane.updated"}, {"type": "pane.closed"}]),
        );
        for step in 0..80 {
            let pane = format!("t{}", rng.below(5) + 1);
            match rng.below(6) {
                0 | 1 => {
                    let ansi = rng.chance(2);
                    let mut p = json!({"pane_id": pane, "source": "visible"});
                    if ansi {
                        p["format"] = json!("ansi");
                    }
                    let _ = b.call(&json!({"id": step, "method": "pane.read", "params": p}));
                }
                2 => core.output(&pane, b"data"),
                3 => lock(&core.state)
                    .screens
                    .insert(pane, format!("s{step}"))
                    .map(|_| ())
                    .unwrap_or(()),
                4 => std::thread::sleep(Duration::from_millis(rng.below(60) as u64)),
                _ => lock(&core.state).attach_fails = rng.chance(2),
            }
        }
        // Whatever happened, the board answers and a watched pane still reports.
        lock(&core.state).attach_fails = false;
        consistent(&b, &format!("seed {seed}"));
        while f.rx.try_recv().is_ok() {}
    }
}
