//! The real `herdr-host serve` binary with a fake herdr-core socket: the `core`
//! service offered in the HELLO according to whether the socket the machine
//! names is there, and `core.mux` answering through it.

mod common;

use common::hc::{terminal, Core};
use common::{client_hello, golden, Client};
use serde_json::json;
use std::process::{Child, ChildStdin, Command, Stdio};

fn serve(socket: &std::path::Path) -> (Child, Client<ChildStdin>) {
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
    (child, client)
}

fn finish(mut child: Child, client: Client<ChildStdin>) {
    drop(client);
    let _ = child.wait();
}

#[test]
fn the_core_service_is_offered_only_where_its_socket_is_and_says_why_not() {
    let core = Core::start(vec![], serde_json::Value::Null);
    let (child, client) = serve(&core.path());
    assert!(client.hello.services["core"].available);
    finish(child, client);

    let (child, client) = serve(std::path::Path::new("/nonexistent/hc.sock"));
    let status = &client.hello.services["core"];
    assert!(!status.available);
    // The app matches its message on the name: it must start with herdr-core.
    assert!(
        status
            .reason
            .as_deref()
            .is_some_and(|r| r.starts_with("herdr-core isn't running")),
        "{status:?}"
    );
    finish(child, client);
}

#[test]
fn core_mux_answers_a_snapshot_through_the_real_binary() {
    let core = Core::start(
        vec![terminal(
            "t1",
            &json!({"labels": {"herdr.space": "spA", "herdr.tab": "tbA"},
                "status": {"state": "blocked", "app": "omp"}, "reported": true}),
        )],
        serde_json::Value::Null,
    );
    let (child, mut client) = serve(&core.path());
    let golden = golden();
    let mux = client.open(
        "core",
        "mux",
        &json!({"projections": golden["args"]["projections"], "delta": golden["args"]["delta"]}),
        false,
    );
    assert_eq!(client.msg(mux), json!({"ready": true}));
    client.send_msg(
        mux,
        &json!({"id": "m1", "method": "session.snapshot", "params": {}}),
    );
    let answer = client.msg(mux);
    assert_eq!(answer["id"], "m1");
    let rows = answer["result"]["snapshot"]["rows"]
        .as_array()
        .expect("rows");
    let text = serde_json::to_string(rows).expect("json");
    assert!(text.contains("blocked") && text.contains("spA"), "{text}");
    finish(child, client);
}
