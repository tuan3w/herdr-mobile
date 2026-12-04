//! A scripted stand-in for rex's control socket (`rex.control.v1`, API revision
//! 18), replaying what `tool/capture-rex.sh` recorded from a real server
//! (`rust/crates/host/tests/fixtures/rex/`, or `$FAKE_REX_FIXTURES`).
//!
//! It is strict where rex is strict, so a backend that gets the protocol wrong
//! fails here the way it would against rex: `hello` first and with
//! `api_revision` (without it `format` ignores `max_bytes`, as measured), args
//! in `payload` (not `params`), string ids, `block.method` with the short method
//! name and its own `args`.
//!
//! Serves `session.bootstrap`, `session.view`, `session.list`, `server.version`,
//! `block.method` (pwd, title, process, program_status, size, write, format,
//! blob_read), `client.key`, `block.event`, `block.close`, `session.new_window`,
//! `session.create`, `session.destroy`, `session.close_window` and the three
//! label setters. Every request is recorded.
//!
//! Test-only methods (any client):
//! - `fake.requests` answers `{requests: [{method, payload}]}` since the start;
//! - `fake.emit {event}` pushes `event` as an event frame to every attached client;
//! - `fake.set_screen {block_id, text}` replaces what `format` returns;
//! - `fake.set_records {block_id, records}` replaces `program_status` and emits
//!   the changed/removed events rex would;
//! - `fake.set_view {session_id, view}` replaces a session's view (and its list
//!   entry), without an event;
//! - `fake.handle_keys {on}` makes `client.key` answer `handled` (a Lua binding
//!   took the key, so the block got nothing);
//! - `fake.drop_clients` hangs up on every client.
//!
//! usage: fake-rex SOCKET_PATH   (prints READY when listening)

use serde_json::{json, Map, Value};
use std::collections::HashMap;
use std::io::Write;
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::PathBuf;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use wsio::{text_frame, Message, Role, SharedWriter, Ws};

const PROTOCOL: &str = "rex.control.v1";
const REVISION: u64 = 18;
const MAX_MESSAGE: usize = 1 << 20;
const BLOB_DEFAULT: usize = 49_152;
const BLOB_CAP: usize = 983_040;
const TERMINAL: &str = "com.superlogical.terminal";

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

type Reply = Result<Value, (&'static str, String)>;

fn fixtures_dir() -> PathBuf {
    std::env::var_os("FAKE_REX_FIXTURES").map_or_else(
        || {
            PathBuf::from(concat!(
                env!("CARGO_MANIFEST_DIR"),
                "/../host/tests/fixtures/rex"
            ))
        },
        PathBuf::from,
    )
}

fn fixture(name: &str) -> Option<Value> {
    let text = std::fs::read_to_string(fixtures_dir().join(name)).ok()?;
    serde_json::from_str(&text).ok()
}

fn must_fixture(name: &str) -> Value {
    fixture(name).unwrap_or_else(|| {
        eprintln!(
            "fake-rex: cannot read fixture {name} in {}",
            fixtures_dir().display()
        );
        std::process::exit(1);
    })
}

/// The length of `s` as a JSON string, quotes excluded: how rex counts `max_bytes`.
fn encoded_len(s: &str) -> usize {
    serde_json::to_string(s).map_or(s.len(), |e| e.len() - 2)
}

#[derive(Default)]
struct Block {
    records: Vec<Value>,
    text: String,
    vt: String,
    pwd: Option<Value>,
    title: Option<Value>,
}

struct Client {
    id: u64,
    writer: SharedWriter<UnixStream>,
    stream: UnixStream,
}

#[derive(Default)]
struct State {
    seq: u64,
    requests: Vec<Value>,
    /// (session id, label) in `session.list` order.
    sessions: Vec<(String, String)>,
    views: HashMap<String, Value>,
    blocks: HashMap<String, Block>,
    blobs: HashMap<u64, String>,
    next_blob: u64,
    next_id: u64,
    handled_keys: bool,
    attached: Vec<Client>,
}

struct Fake {
    state: Mutex<State>,
}

fn event_frame(seq: u64, payload: &Value) -> String {
    json!({"type": "event", "seq": seq, "payload": payload}).to_string()
}

fn block_event(session_id: &str, block_id: &str, name: &str, payload: &Value) -> Value {
    json!({"type": "session_event", "payload": {"session_id": session_id, "event": {
        "type": "block_event",
        "payload": {"block_id": block_id, "creator_name": TERMINAL, "name": name, "payload": payload}}}})
}

impl State {
    fn new_id(&mut self, kind: &str) -> String {
        self.next_id += 1;
        format!("{kind}:00000000-0000-7000-8000-{:012x}", self.next_id)
    }

    /// Where a block lives: (session id, window label).
    fn locate(&self, block_id: &str) -> Option<(String, String)> {
        for (sid, view) in &self.views {
            for w in view["windows"].as_array().into_iter().flatten() {
                for l in w["layers"].as_array().into_iter().flatten() {
                    for b in l["blocks"].as_array().into_iter().flatten() {
                        if b["block_id"] == block_id {
                            let label = w["label"].as_str().unwrap_or("").to_string();
                            return Some((sid.clone(), label));
                        }
                    }
                }
            }
        }
        None
    }

    /// The block's state, made from the fixtures named after its window the
    /// first time it is asked for.
    fn block(&mut self, block_id: &str) -> Option<&mut Block> {
        let (_, label) = self.locate(block_id)?;
        Some(self.blocks.entry(block_id.to_string()).or_insert_with(|| {
            let mut b = Block::default();
            if let Some(v) = fixture(&format!("program_status_{label}.json")) {
                b.records = v["records"].as_array().cloned().unwrap_or_default();
            }
            if label == "plain" {
                b.text = must_fixture("format_text.json")["content"]
                    .as_str()
                    .unwrap_or("")
                    .into();
                b.vt = must_fixture("format_vt.json")["content"]
                    .as_str()
                    .unwrap_or("")
                    .into();
                b.pwd = fixture("block_pwd.json");
                b.title = fixture("block_title.json");
            }
            b
        }))
    }

    fn broadcast(&mut self, payload: &Value) {
        self.seq += 1;
        let frame = text_frame(&event_frame(self.seq, payload), Role::Server);
        self.attached
            .retain(|c| c.writer.clone().write_all(&frame).is_ok());
    }
}

fn bad(msg: impl Into<String>) -> (&'static str, String) {
    ("bad_request", msg.into())
}

fn str_arg<'a>(p: &'a Value, key: &str) -> Result<&'a str, (&'static str, String)> {
    p.get(key)
        .and_then(Value::as_str)
        .ok_or_else(|| bad(format!("{key} is required")))
}

/// What `format` answers for `args`, with `max_bytes` honoured from revision 18.
fn format_reply(st: &mut State, block_id: &str, args: &Value, honour: bool) -> Reply {
    let vt = args.get("format").and_then(Value::as_str) == Some("vt");
    let content = {
        let b = st
            .block(block_id)
            .ok_or(("not_found", "no such block".to_string()))?;
        if vt {
            b.vt.clone()
        } else {
            b.text.clone()
        }
    };
    let max = if honour {
        args.get("max_bytes").and_then(Value::as_u64).unwrap_or(0) as usize
    } else {
        0
    };
    let max = max.min(BLOB_CAP);
    if max == 0 {
        if encoded_len(&content) > MAX_MESSAGE - 1024 {
            return Err(("too_large", "control response exceeds 1048576 bytes".into()));
        }
        return Ok(json!({"content": content}));
    }
    let total = content.len();
    let mut used = 0;
    let mut end = 0;
    for (i, c) in content.char_indices() {
        let mut buf = [0u8; 4];
        let n = encoded_len(c.encode_utf8(&mut buf));
        if used + n > max {
            break;
        }
        used += n;
        end = i + c.len_utf8();
    }
    if end == total {
        return Ok(json!({"content": content, "total": total, "eof": true}));
    }
    st.next_blob += 1;
    let id = st.next_blob;
    st.blobs.insert(id, content.clone());
    Ok(json!({"content": &content[..end], "id": id, "total": total, "eof": false}))
}

fn blob_read(st: &State, args: &Value) -> Reply {
    let id = args
        .get("id")
        .and_then(Value::as_u64)
        .filter(|i| *i > 0)
        .unwrap_or(st.next_blob);
    let blob = st
        .blobs
        .get(&id)
        .ok_or(("not_found", format!("no result {id}")))?;
    let offset = args.get("offset").and_then(Value::as_u64).unwrap_or(0) as usize;
    let max = match args.get("max_bytes").and_then(Value::as_u64) {
        None | Some(0) => BLOB_DEFAULT,
        Some(n) => (n as usize).min(BLOB_CAP),
    };
    let bytes = blob.as_bytes();
    let rest = String::from_utf8_lossy(bytes.get(offset..).unwrap_or(&[]));
    let mut used = 0;
    let mut end = 0;
    for (i, c) in rest.char_indices() {
        let mut buf = [0u8; 4];
        let n = encoded_len(c.encode_utf8(&mut buf));
        if used + n > max {
            break;
        }
        used += n;
        end = i + c.len_utf8();
    }
    Ok(json!({"id": id, "data": &rest[..end], "total": bytes.len(), "eof": end == rest.len()}))
}

fn block_method(st: &mut State, p: &Value, honour: bool) -> Reply {
    let sid = str_arg(p, "session_id")?;
    let bid = str_arg(p, "block_id")?;
    let method = str_arg(p, "method")?;
    let args = p.get("args").cloned().unwrap_or_else(|| json!({}));
    if !st.views.contains_key(sid) {
        return Err(("session_not_found", format!("no session {sid}")));
    }
    if st.block(bid).is_none() {
        return Err(("not_found", format!("block not found: {bid}")));
    }
    match method {
        "pwd" => Ok(st
            .block(bid)
            .and_then(|b| b.pwd.clone())
            .unwrap_or_else(|| json!({}))),
        "title" => Ok(st
            .block(bid)
            .and_then(|b| b.title.clone())
            .unwrap_or_else(|| json!({}))),
        "process" => Ok(must_fixture("block_process.json")),
        "size" => Ok(must_fixture("block_size.json")),
        "program_status" => {
            Ok(json!({"records": st.block(bid).map(|b| b.records.clone()).unwrap_or_default()}))
        }
        "write" => Ok(json!({"bytes_written": args["data"].as_str().map_or(0, str::len)})),
        "format" => format_reply(st, bid, &args, honour),
        "blob_read" => blob_read(st, &args),
        other => Err(("method_not_found", format!("method not found: \"{other}\""))),
    }
}

fn bootstrap(st: &State) -> Value {
    let mut out = must_fixture("bootstrap.json");
    let sessions: Vec<Value> = st
        .sessions
        .iter()
        .map(|(id, l)| json!({"session_id": id, "label": l}))
        .collect();
    out["attach_all"] = json!({"sessions": sessions});
    out["selected_session"] = match st.sessions.first() {
        Some((id, label)) => {
            json!({"session": {"session_id": id, "label": label}, "view": st.views[id]})
        }
        None => Value::Null,
    };
    out
}

fn new_window(st: &mut State, p: &Value) -> Reply {
    let sid = str_arg(p, "session_id")?;
    if !st.views.contains_key(sid) {
        return Err(("session_not_found", format!("no session {sid}")));
    }
    let (w, b) = (st.new_id("window"), st.new_id("block"));
    Ok(json!({"window_id": w, "block_ids": [b], "revision": 1}))
}

fn create_session(st: &mut State, p: &Value) -> Reply {
    let sid = st.new_id("session");
    let n = p["initial_windows"].as_array().map_or(0, Vec::len);
    let mut windows = Vec::new();
    for _ in 0..n {
        let (w, b) = (st.new_id("window"), st.new_id("block"));
        windows.push(json!({"window_id": w, "block_ids": [b], "revision": 1}));
    }
    Ok(json!({"session_id": sid, "initial_windows": windows}))
}

fn handle(fake: &Fake, client: &Client, rev: u64, method: &str, p: &Value) -> Reply {
    let mut st = lock(&fake.state);
    if method.starts_with("fake.") {
        return fake_method(&mut st, method, p);
    }
    st.requests.push(json!({"method": method, "payload": p}));
    let honour = rev >= REVISION;
    match method {
        "server.version" => Ok(must_fixture("server_version.json")),
        "session.bootstrap" => {
            if p.get("event_scope").and_then(Value::as_str).is_none() {
                return Err(bad("event_scope is required"));
            }
            let reply = bootstrap(&st);
            if !st.attached.iter().any(|c| c.id == client.id) {
                st.attached.push(Client {
                    id: client.id,
                    writer: client.writer.clone(),
                    stream: client
                        .stream
                        .try_clone()
                        .map_err(|e| ("internal", e.to_string()))?,
                });
            }
            Ok(reply)
        }
        _ if !st.attached.iter().any(|c| c.id == client.id) => {
            Err(("conflict", "stream is not attached".into()))
        }
        "session.list" => Ok(json!({"sessions": st.sessions.iter()
            .map(|(id, l)| json!({"session_id": id, "label": l})).collect::<Vec<_>>()})),
        "session.view" => {
            let sid = str_arg(p, "session_id")?;
            st.views
                .get(sid)
                .cloned()
                .ok_or(("session_not_found", format!("no session {sid}")))
        }
        "block.method" => block_method(&mut st, p, honour),
        "client.key" => {
            if p.get("session_id").is_none() || p.pointer("/key/key").is_none() {
                return Err(bad("session_id and key are required"));
            }
            Ok(json!({"handled": st.handled_keys}))
        }
        "block.event" => {
            if p.pointer("/event/type").is_none() {
                return Err(bad("event.type is required"));
            }
            Ok(json!({}))
        }
        "block.close" => {
            let bid = str_arg(p, "block_id")?.to_string();
            Ok(json!({"block_id": bid, "revision": 1}))
        }
        "session.new_window" => new_window(&mut st, p),
        "session.create" => create_session(&mut st, p),
        "session.destroy" => Ok(json!({})),
        "session.close_window"
        | "session.set_label"
        | "session.set_window_label"
        | "session.set_block_label" => Ok(json!({"revision": 1})),
        other => Err(("method_not_found", format!("method not found: \"{other}\""))),
    }
}

fn fake_method(st: &mut State, method: &str, p: &Value) -> Reply {
    match method {
        "fake.requests" => Ok(json!({"requests": st.requests})),
        "fake.emit" => {
            let event = p
                .get("event")
                .cloned()
                .ok_or_else(|| bad("event is required"))?;
            st.broadcast(&event);
            Ok(json!({}))
        }
        "fake.set_screen" => {
            let bid = str_arg(p, "block_id")?;
            let text = str_arg(p, "text")?.to_string();
            let b = st
                .block(bid)
                .ok_or(("not_found", "no such block".to_string()))?;
            b.vt = text.replace('\n', "\r\n");
            b.text = text;
            Ok(json!({}))
        }
        "fake.set_records" => {
            let bid = str_arg(p, "block_id")?.to_string();
            let (sid, _) = st
                .locate(&bid)
                .ok_or(("not_found", "no such block".to_string()))?;
            let mut next: Vec<Value> = p["records"].as_array().cloned().unwrap_or_default();
            for r in &mut next {
                if r.get("updated_at").is_none() {
                    r["updated_at"] = json!("2026-12-04T22:19:17.536650483+07:00");
                }
                if r.get("effective_app").is_none() {
                    if let Some(app) = r.get("app").cloned() {
                        r["effective_app"] = app;
                    }
                }
            }
            let old = st
                .block(&bid)
                .map(|b| std::mem::replace(&mut b.records, next.clone()));
            let id_of = |r: &Value| r["id"].as_str().unwrap_or("").to_string();
            let gone: Vec<String> = old
                .unwrap_or_default()
                .iter()
                .map(id_of)
                .filter(|id| !next.iter().any(|r| id_of(r) == *id))
                .collect();
            if !gone.is_empty() {
                let ev = block_event(
                    &sid,
                    &bid,
                    "program_status_removed",
                    &json!({"ids": gone, "reason": "clear"}),
                );
                st.broadcast(&ev);
            }
            for r in &next {
                let ev = block_event(
                    &sid,
                    &bid,
                    "program_status_changed",
                    &json!({"id": id_of(r), "record": r, "reason": "report"}),
                );
                st.broadcast(&ev);
            }
            Ok(json!({}))
        }
        "fake.set_view" => {
            let sid = str_arg(p, "session_id")?.to_string();
            let view = p
                .get("view")
                .cloned()
                .ok_or_else(|| bad("view is required"))?;
            let label = view["label"].as_str().unwrap_or("").to_string();
            match st.sessions.iter_mut().find(|(id, _)| *id == sid) {
                Some(entry) => entry.1 = label,
                None => st.sessions.push((sid.clone(), label)),
            }
            st.views.insert(sid, view);
            Ok(json!({}))
        }
        "fake.handle_keys" => {
            st.handled_keys = p["on"].as_bool().unwrap_or(true);
            Ok(json!({}))
        }
        "fake.drop_clients" => {
            for c in st.attached.drain(..) {
                let _ = c.stream.shutdown(std::net::Shutdown::Both);
            }
            Ok(json!({}))
        }
        other => Err(("method_not_found", format!("method not found: \"{other}\""))),
    }
}

fn respond(writer: &SharedWriter<UnixStream>, seq: u64, id: &Value, reply: Reply) {
    let mut out = Map::new();
    out.insert("type".into(), json!("response"));
    out.insert("id".into(), id.clone());
    out.insert("seq".into(), json!(seq));
    match reply {
        Ok(payload) => out.insert("payload".into(), payload),
        Err((code, message)) => out.insert(
            "error".into(),
            json!({"code": code, "message": message, "status": if code == "bad_request" { 400 } else { 404 }}),
        ),
    };
    let _ = writer
        .clone()
        .write_all(&text_frame(&Value::Object(out).to_string(), Role::Server));
}

fn serve(fake: &Fake, stream: UnixStream, conn_id: u64) {
    let (Ok(read), Ok(keep)) = (stream.try_clone(), stream.try_clone()) else {
        return;
    };
    let writer = SharedWriter::new(stream);
    let Ok(mut ws) = Ws::accept(read, writer.clone(), PROTOCOL) else {
        return;
    };
    let client = Client {
        id: conn_id,
        writer: writer.clone(),
        stream: keep,
    };
    let mut revision = None;
    while let Ok(Message::Text(text)) = ws.read_message() {
        let Ok(msg) = serde_json::from_str::<Value>(&text) else {
            break;
        };
        let Some(rev) = revision else {
            // The first message must be hello.
            if msg["type"] != "hello" {
                let _ = ws.write_text(
                    &json!({"type": "error", "error": {"code": "bad_request",
                    "message": "the first message must be hello"}})
                    .to_string(),
                );
                break;
            }
            let rev = msg["api_revision"].as_u64().unwrap_or(0);
            revision = Some(rev);
            let mut welcome = json!({"type": "welcome", "protocol": PROTOCOL,
                "limits": {"max_message_bytes": MAX_MESSAGE},
                "client": {"id": format!("client:{conn_id}"), "reconnect_token": "t"},
                "api_server_revision": REVISION});
            if rev > 0 {
                welcome["api_revision"] = json!(rev.min(REVISION));
            }
            if ws.write_text(&welcome.to_string()).is_err() {
                break;
            }
            continue;
        };
        if msg["type"] != "request" {
            continue;
        }
        let id = msg["id"].clone();
        let method = msg["method"].as_str().unwrap_or("").to_string();
        // rex reads `payload`; a `params` request would be decoded as empty.
        let payload = if msg.get("params").is_some() && msg.get("payload").is_none() {
            None
        } else {
            Some(msg.get("payload").cloned().unwrap_or_else(|| json!({})))
        };
        if !id.is_string() {
            continue;
        }
        let reply = match payload {
            Some(p) => handle(fake, &client, rev, &method, &p),
            None => Err(bad(
                "requests carry their arguments in `payload`, not `params`",
            )),
        };
        let seq = lock(&fake.state).seq;
        respond(&writer, seq, &id, reply);
    }
    lock(&fake.state).attached.retain(|c| c.id != conn_id);
}

fn main() {
    let Some(path) = std::env::args().nth(1) else {
        eprintln!("usage: fake-rex SOCKET_PATH");
        std::process::exit(1);
    };
    let _ = std::fs::remove_file(&path);
    let listener = match UnixListener::bind(&path) {
        Ok(l) => l,
        Err(e) => {
            eprintln!("fake-rex: cannot bind {path}: {e}");
            std::process::exit(1);
        }
    };
    let view = must_fixture("session_view.json");
    let sid = view["session_id"].as_str().unwrap_or("").to_string();
    let label = view["label"].as_str().unwrap_or("").to_string();
    let mut state = State::default();
    state.sessions.push((sid.clone(), label));
    state.views.insert(sid, view);
    let fake = Arc::new(Fake {
        state: Mutex::new(state),
    });
    {
        let mut out = std::io::stdout().lock();
        let _ = writeln!(out, "READY");
        let _ = out.flush();
    }
    for (n, conn) in listener.incoming().flatten().enumerate() {
        let fake = Arc::clone(&fake);
        std::thread::spawn(move || serve(&fake, conn, n as u64 + 1));
    }
}
