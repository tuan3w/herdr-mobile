//! A running `fake-rex` (testkit) and a connection to its test-only methods,
//! shared by `rex_backend.rs` and `serve_rex.rs`.

use serde_json::{json, Value};
use std::collections::HashMap;
use std::os::unix::net::UnixStream;
use std::process::{Child, Command, Stdio};
use std::sync::Mutex;
use wsio::{Message, SharedWriter, Ws};

/// A running `fake-rex` and a connection to its test-only methods.
pub struct Fake {
    child: Child,
    _dir: tempfile::TempDir,
    pub path: std::path::PathBuf,
    ctl: Mutex<(Ws<UnixStream, SharedWriter<UnixStream>>, u64)>,
    blocks: HashMap<String, String>,
}

impl Fake {
    pub fn start() -> Self {
        let dir = tempfile::tempdir().expect("tempdir");
        let path = dir.path().join("rex.sock");
        let mut child = Command::new(testkit::bin("fake-rex"))
            .arg(&path)
            .stdout(Stdio::piped())
            .spawn()
            .expect("spawn fake-rex");
        let mut ready = String::new();
        std::io::BufRead::read_line(
            &mut std::io::BufReader::new(child.stdout.take().expect("stdout")),
            &mut ready,
        )
        .expect("READY");
        assert_eq!(ready.trim(), "READY");
        let stream = UnixStream::connect(&path).expect("connect");
        let mut ws = Ws::connect(
            stream.try_clone().expect("clone"),
            SharedWriter::new(stream),
            "/api/control",
            "rex.control.v1",
        )
        .expect("upgrade");
        ws.write_text(
            &json!({"type": "hello", "client": {"kind": "test", "name": "t", "version": "0"},
            "api_revision": 18, "api_min_revision": 18})
            .to_string(),
        )
        .expect("hello");
        assert!(matches!(
            ws.read_message().expect("welcome"),
            Message::Text(_)
        ));
        let view: Value = serde_json::from_str(
            &std::fs::read_to_string(concat!(
                env!("CARGO_MANIFEST_DIR"),
                "/tests/fixtures/rex/session_view.json"
            ))
            .expect("fixture"),
        )
        .expect("json");
        let blocks = view["windows"]
            .as_array()
            .expect("windows")
            .iter()
            .map(|w| {
                (
                    w["label"].as_str().expect("label").to_string(),
                    w["focused_block_id"].as_str().expect("id").to_string(),
                )
            })
            .collect();
        Self {
            child,
            _dir: dir,
            path,
            ctl: Mutex::new((ws, 0)),
            blocks,
        }
    }

    pub fn block(&self, scene: &str) -> &str {
        &self.blocks[scene]
    }

    pub fn session(&self) -> String {
        let view: Value = serde_json::from_str(
            &std::fs::read_to_string(concat!(
                env!("CARGO_MANIFEST_DIR"),
                "/tests/fixtures/rex/session_view.json"
            ))
            .expect("fixture"),
        )
        .expect("json");
        view["session_id"].as_str().expect("session").to_string()
    }

    /// A `fake.*` method.
    pub fn ctl(&self, method: &str, payload: &Value) -> Value {
        let mut guard = self.ctl.lock().expect("ctl");
        guard.1 += 1;
        let id = format!("c{}", guard.1);
        guard
            .0
            .write_text(
                &json!({"type": "request", "id": id, "method": method, "payload": payload})
                    .to_string(),
            )
            .expect("send");
        loop {
            let Message::Text(t) = guard.0.read_message().expect("answer") else {
                panic!("closed");
            };
            let v: Value = serde_json::from_str(&t).expect("json");
            if v["id"] == id.as_str() {
                assert!(v.get("error").is_none(), "{method}: {v}");
                return v["payload"].clone();
            }
        }
    }

    pub fn requests(&self) -> Vec<Value> {
        self.ctl("fake.requests", &json!({}))["requests"]
            .as_array()
            .cloned()
            .unwrap_or_default()
    }

    pub fn count(&self, method: &str) -> usize {
        self.requests()
            .iter()
            .filter(|r| r["method"] == method)
            .count()
    }

    /// Requests of `block.method` with this short method name.
    pub fn block_calls(&self, name: &str, block: Option<&str>) -> Vec<Value> {
        self.requests()
            .into_iter()
            .filter(|r| r["method"] == "block.method" && r["payload"]["method"] == name)
            .filter(|r| block.is_none_or(|b| r["payload"]["block_id"] == b))
            .collect()
    }
}

impl Drop for Fake {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}
