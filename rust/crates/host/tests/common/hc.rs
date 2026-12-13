//! A fake herdr-core, shared by `hc_backend.rs` and `serve_hc.rs`: it speaks
//! the core's wire (JSON-RPC lines on a unix socket, framed mode for
//! `terminal.attach`), keeps terminals and the desktop app's layout document,
//! and pushes events.

use crate::client_hello;
use host::backend::hc::HcBackend;
use host::backend::Backend;
use serde_json::{json, Value};
use std::collections::HashMap;
use std::io::{BufRead, BufReader, Read, Write};
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::PathBuf;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

pub fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

#[derive(Default)]
pub struct State {
    pub terminals: Vec<Value>,
    pub layout: Value,
    pub layout_version: u64,
    /// The next `doc.set` finds the version moved on, as if the app had written.
    pub conflict_once: bool,
    pub screens: HashMap<String, String>,
    calls: Vec<(String, Value)>,
    pub typed: Vec<(String, Vec<u8>)>,
    /// The paint a viewer of this terminal is sent first; else its screen text.
    pub paints: HashMap<String, String>,
    /// The core refuses every attach (an older core).
    pub attach_fails: bool,
    /// Observing attaches: terminal, the connection, the channel.
    observers: Vec<(String, UnixStream, u32)>,
    subs: Vec<UnixStream>,
    next: u64,
}

pub struct Core {
    pub dir: tempfile::TempDir,
    pub state: Arc<Mutex<State>>,
}

pub fn terminal(address: &str, extra: &Value) -> Value {
    let mut t = json!({"address": address, "state": "live", "labels": {}, "turn": 0,
        "cwd": "/home/me/app", "title": "", "reported": false, "status": null,
        "cols": 100, "rows": 30, "pid": 1, "parent": null,
        "foreground": {"name": "zsh", "cwd": "/home/me/app", "pid": 2, "argv": ["zsh"]}});
    if let (Some(t), Some(e)) = (t.as_object_mut(), extra.as_object()) {
        for (k, v) in e {
            t.insert(k.clone(), v.clone());
        }
    }
    t
}

fn rpc_error(kind: &str, message: &str) -> Value {
    json!({"code": -32000, "message": message, "data": {"kind": kind}})
}

impl Core {
    pub fn start(terminals: Vec<Value>, layout: Value) -> Self {
        let dir = tempfile::tempdir().expect("dir");
        let listener = UnixListener::bind(dir.path().join("hc.sock")).expect("bind");
        let state = Arc::new(Mutex::new(State {
            terminals,
            layout,
            layout_version: 1,
            next: 100,
            ..State::default()
        }));
        let shared = Arc::clone(&state);
        std::thread::spawn(move || {
            for stream in listener.incoming().flatten() {
                let state = Arc::clone(&shared);
                std::thread::spawn(move || serve(&stream, &state));
            }
        });
        Self { dir, state }
    }

    pub fn path(&self) -> PathBuf {
        self.dir.path().join("hc.sock")
    }

    pub fn backend(&self) -> HcBackend {
        HcBackend::with_socket(self.path()).bind(&client_hello(None))
    }

    /// An event the core pushes to every subscriber.
    pub fn push(&self, kind: &str, terminal: Option<&str>, data: &Value) {
        let mut params = json!({"seq": 1, "type": kind, "data": data});
        if let Some(t) = terminal {
            params["terminal"] = json!(t);
        }
        let line = format!(
            "{}\n",
            json!({"jsonrpc": "2.0", "method": "event", "params": params})
        );
        for mut s in lock(&self.state).subs.iter() {
            let _ = s.write_all(line.as_bytes());
        }
    }

    pub fn calls(&self, method: &str) -> Vec<Value> {
        lock(&self.state)
            .calls
            .iter()
            .filter(|(m, _)| m == method)
            .map(|(_, p)| p.clone())
            .collect()
    }

    /// A line exactly as given, to every subscriber: for a core that speaks badly.
    pub fn push_raw(&self, line: &str) {
        for mut s in lock(&self.state).subs.iter() {
            let _ = s.write_all(format!("{line}\n").as_bytes());
        }
    }

    /// Output of a terminal, sent to every viewer that watches it.
    pub fn output(&self, terminal: &str, bytes: &[u8]) {
        let mut frame = 5u32.to_le_bytes().to_vec();
        frame.push(0);
        frame.extend((bytes.len() as u32).to_le_bytes());
        frame.extend(bytes);
        for (t, s, _) in lock(&self.state).observers.iter() {
            if t == terminal {
                let _ = (&*s).write_all(&frame);
            }
        }
    }

    pub fn hang_up(&self) {
        for s in lock(&self.state).subs.drain(..) {
            let _ = s.shutdown(std::net::Shutdown::Both);
        }
    }
}

fn serve(stream: &UnixStream, state: &Arc<Mutex<State>>) {
    let mut reader = BufReader::new(stream);
    let mut line = String::new();
    loop {
        line.clear();
        if reader.read_line(&mut line).unwrap_or(0) == 0 {
            return;
        }
        let Ok(req) = serde_json::from_str::<Value>(&line) else {
            continue;
        };
        let method = req["method"].as_str().unwrap_or("").to_string();
        let params = req["params"].clone();
        let reply = |body: Value| {
            let mut out = json!({"jsonrpc": "2.0", "id": req["id"]});
            if let (Some(o), Some(b)) = (out.as_object_mut(), body.as_object()) {
                for (k, v) in b {
                    o.insert(k.clone(), v.clone());
                }
            }
            let _ = (&*stream).write_all(format!("{out}\n").as_bytes());
        };
        if method == "hello" && params["framed"] == true {
            reply(json!({"result": {"framed": true, "version": "0.1.23"}}));
            framed(stream, &mut reader, state);
            return;
        }
        if method == "events.subscribe" {
            let mut st = lock(state);
            let live: Vec<Value> = st
                .terminals
                .iter()
                .filter(|t| t["state"] == "live")
                .cloned()
                .collect();
            reply(json!({"result": {"seq": 1, "channel": null, "terminals": live}}));
            if let Ok(s) = stream.try_clone() {
                st.subs.push(s);
            }
            // The connection now only carries notifications; keep it open.
            continue;
        }
        let answer = handle(state, &method, &params);
        reply(match answer {
            Ok(result) => json!({"result": result}),
            Err((kind, message)) => json!({"error": rpc_error(&kind, &message)}),
        });
    }
}

fn find<'a>(st: &'a mut State, address: &str) -> Option<&'a mut Value> {
    st.terminals.iter_mut().find(|t| t["address"] == address)
}

fn handle(state: &Arc<Mutex<State>>, method: &str, p: &Value) -> Result<Value, (String, String)> {
    let mut st = lock(state);
    st.calls.push((method.to_string(), p.clone()));
    let not_found = |a: &str| ("not_found".to_string(), format!("no terminal {a}"));
    let addr = p["terminal"].as_str().unwrap_or("").to_string();
    match method {
        "hello" => Ok(json!({"version": "0.1.23", "generation": 1})),
        "terminal.list" => Ok(json!({"terminals": st.terminals.iter()
            .filter(|t| t["state"] == "live").cloned().collect::<Vec<_>>(), "machines": []})),
        "doc.get" => Ok(json!({"value": st.layout.clone(), "version": st.layout_version})),
        "doc.set" => {
            if st.conflict_once {
                st.conflict_once = false;
                st.layout_version += 1;
                return Err(("conflict".into(), "version moved on".into()));
            }
            if p["version"] != json!(st.layout_version) {
                return Err(("conflict".into(), "version moved on".into()));
            }
            st.layout = p["value"].clone();
            st.layout_version += 1;
            Ok(json!({"version": st.layout_version}))
        }
        "terminal.read" => {
            if find(&mut st, &addr).is_none() {
                return Err(not_found(&addr));
            }
            Ok(
                json!({"text": st.screens.get(&addr).cloned().unwrap_or_default(),
                "complete": true, "how": "screen"}),
            )
        }
        "terminal.label" => {
            let t = find(&mut st, &addr).ok_or_else(|| not_found(&addr))?;
            if let Some(labels) = p["labels"].as_object() {
                for (k, v) in labels {
                    t["labels"][k] = v.clone();
                }
            }
            Ok(t.clone())
        }
        "server.status" => Ok(
            json!({"version": "0.1.23", "keeps_running_after_logout": false,
            "logout_linger_user": "me"}),
        ),
        "terminal.keys" => {
            if find(&mut st, &addr).is_none() {
                return Err(not_found(&addr));
            }
            Ok(json!({"status": null, "turn": 0}))
        }
        "terminal.send" => {
            let blocked = find(&mut st, &addr)
                .ok_or_else(|| not_found(&addr))?
                .pointer("/status/state")
                == Some(&json!("blocked"));
            if blocked && p["force"] != true {
                return Err(("blocked".into(), format!("{addr} is blocked")));
            }
            Ok(json!({"turn": 0, "started": null, "status": null}))
        }
        "terminal.kill" => {
            let t = find(&mut st, &addr).ok_or_else(|| not_found(&addr))?;
            t["state"] = json!("finished");
            Ok(json!({"state": "finished"}))
        }
        "terminal.run" => {
            st.next += 1;
            let address = format!("t{}", st.next);
            let record = terminal(
                &address,
                &json!({"labels": p["labels"].clone(), "cwd": p["cwd"].clone()}),
            );
            st.terminals.push(record.clone());
            Ok(record)
        }
        _ => Err(("usage".into(), format!("unknown method {method}"))),
    }
}

/// Framed mode: only what `terminal.attach` needs.
fn framed(stream: &UnixStream, reader: &mut BufReader<&UnixStream>, state: &Arc<Mutex<State>>) {
    let send = |channel: u32, kind: u8, payload: &[u8]| {
        let mut out = channel.to_le_bytes().to_vec();
        out.push(kind);
        out.extend((payload.len() as u32).to_le_bytes());
        out.extend(payload);
        let _ = (&*stream).write_all(&out);
    };
    let mut attached = String::new();
    loop {
        let mut header = [0u8; 9];
        if reader.read_exact(&mut header).is_err() {
            return;
        }
        let channel = u32::from_le_bytes([header[0], header[1], header[2], header[3]]);
        let len = u32::from_le_bytes([header[5], header[6], header[7], header[8]]) as usize;
        let mut payload = vec![0; len];
        if reader.read_exact(&mut payload).is_err() {
            return;
        }
        match (channel, header[4]) {
            (0, 0) => {
                let req: Value = serde_json::from_slice(&payload).expect("request");
                assert_eq!(req["method"], "terminal.attach");
                lock(state)
                    .calls
                    .push(("terminal.attach".into(), req["params"].clone()));
                attached = req["params"]["terminal"].as_str().unwrap_or("").to_string();
                if lock(state).attach_fails {
                    let reply = json!({"jsonrpc": "2.0", "id": req["id"],
                        "error": rpc_error("unavailable", "no attach here")});
                    send(0, 0, reply.to_string().as_bytes());
                    continue;
                }
                let reply = json!({"jsonrpc": "2.0", "id": req["id"], "result": {"channel": 5}});
                send(0, 0, reply.to_string().as_bytes());
                let paint = {
                    let mut st = lock(state);
                    if req["params"]["observe"] == true {
                        if let Ok(s) = stream.try_clone() {
                            st.observers.push((attached.clone(), s, 5));
                        }
                    }
                    st.paints.get(&attached).cloned().unwrap_or_else(|| {
                        let screen = st.screens.get(&attached).cloned().unwrap_or_default();
                        format!(
                            "\x18\x1b[!p\x1b[H\x1b[2J{}\x1b[1;1H\x1b[0m",
                            screen.replace('\n', "\r\n")
                        )
                    })
                };
                // The paint ends with the core's report of the win32-input mode.
                send(5, 0, format!("{paint}\x1b[?9001l").as_bytes());
            }
            (5, 0) => lock(state).typed.push((attached.clone(), payload)),
            (5, 2) => {
                send(5, 2, &[]);
                return;
            }
            _ => {}
        }
    }
}
