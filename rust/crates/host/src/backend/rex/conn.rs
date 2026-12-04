//! One control connection to a rex server: `rex.control.v1`, JSON over a
//! WebSocket on rex's unix socket. Requests are matched to answers by id, so
//! any number can be in flight; the reader thread (see `live.rs`) hands every
//! `response` to [`Conn::deliver`].

use super::super::BackendError;
use serde_json::{json, Value};
use std::collections::HashMap;
use std::io;
use std::os::unix::net::UnixStream;
use std::path::Path;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc::{channel, Receiver, RecvTimeoutError, Sender};
use std::sync::{Mutex, MutexGuard, PoisonError};
use std::time::Duration;
use wsio::{Message, SharedWriter, Ws};

/// How long rex may take to answer one request (herdr's `ANSWER_TIMEOUT`).
pub const ANSWER_TIMEOUT: Duration = Duration::from_secs(30);
/// How long connecting and the handshake may take.
const CONNECT_TIMEOUT: Duration = Duration::from_secs(5);
/// The oldest API revision this backend speaks: the one `max_bytes` on `format`,
/// `blob_read` and `session.bootstrap` were measured on.
pub const API_REVISION: u64 = 18;
const PROTOCOL: &str = "rex.control.v1";

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

/// An error answer from rex.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RexError {
    pub code: String,
    pub message: String,
}

#[derive(Debug)]
pub enum CallError {
    Rex(RexError),
    /// The connection is gone (or was never usable).
    Closed(String),
    Timeout,
}

impl From<CallError> for BackendError {
    fn from(e: CallError) -> Self {
        match e {
            CallError::Rex(e) => Self::Failed(format!("rex: {} ({})", e.message, e.code)),
            CallError::Closed(m) => Self::Failed(m),
            CallError::Timeout => Self::Failed("rex did not answer in time".to_string()),
        }
    }
}

/// An answer: rex's event counter when it was made, and the payload or error.
pub struct Reply {
    pub seq: u64,
    pub body: Result<Value, RexError>,
}

#[derive(Default)]
struct State {
    pending: HashMap<String, Sender<Reply>>,
    /// Why the connection ended, once it has.
    closed: Option<String>,
}

pub struct Conn {
    writer: SharedWriter<UnixStream>,
    stream: UnixStream,
    next: AtomicU64,
    state: Mutex<State>,
}

/// What the handshake learned.
pub struct Welcome {
    pub api_server_revision: u64,
}

pub type Socket = Ws<UnixStream, SharedWriter<UnixStream>>;

fn io_failed(e: &io::Error) -> BackendError {
    match e.kind() {
        io::ErrorKind::WouldBlock | io::ErrorKind::TimedOut => {
            BackendError::Failed("rex did not answer in time".into())
        }
        _ => BackendError::Failed(format!("rex: {e}")),
    }
}

impl Conn {
    /// Connects, upgrades and says hello. The returned socket is for the one
    /// thread that reads.
    ///
    /// # Errors
    /// `Unavailable` when nothing listens; `Failed` for a refused handshake or a
    /// rex older than [`API_REVISION`].
    pub fn open(path: &Path) -> Result<(Self, Socket, Welcome), BackendError> {
        let stream = UnixStream::connect(path).map_err(|e| {
            BackendError::Unavailable(format!("cannot reach rex at {}: {e}", path.display()))
        })?;
        stream
            .set_read_timeout(Some(CONNECT_TIMEOUT))
            .map_err(|e| io_failed(&e))?;
        stream
            .set_write_timeout(Some(ANSWER_TIMEOUT))
            .map_err(|e| io_failed(&e))?;
        let read = stream.try_clone().map_err(|e| io_failed(&e))?;
        let keep = stream.try_clone().map_err(|e| io_failed(&e))?;
        let writer = SharedWriter::new(stream);
        let mut ws = Ws::connect(read, writer.clone(), "/api/control", PROTOCOL)
            .map_err(|e| io_failed(&e))?;
        let hello = json!({
            "type": "hello",
            "client": {"kind": "app", "name": "herdr-mobile", "version": env!("CARGO_PKG_VERSION")},
            // Without these rex treats the client as revision 0 and ignores
            // `max_bytes` (spike, docs/research/rex/spike.md).
            "api_revision": API_REVISION,
            "api_min_revision": API_REVISION,
        });
        ws.write_text(&hello.to_string())
            .map_err(|e| io_failed(&e))?;
        let welcome = match ws.read_message().map_err(|e| io_failed(&e))? {
            Message::Text(t) => serde_json::from_str::<Value>(&t).map_err(|e| {
                BackendError::Failed(format!("rex sent a welcome that is not JSON: {e}"))
            })?,
            _ => {
                return Err(BackendError::Failed(
                    "rex hung up during the handshake".into(),
                ))
            }
        };
        if welcome["type"] != "welcome" {
            let why = welcome
                .pointer("/error/message")
                .and_then(Value::as_str)
                .unwrap_or("it did not welcome us");
            return Err(BackendError::Failed(format!(
                "rex refused the connection: {why}"
            )));
        }
        let revision = welcome["api_server_revision"].as_u64().unwrap_or(0);
        if welcome["protocol"] != PROTOCOL || revision < API_REVISION {
            return Err(BackendError::Failed(format!(
                "this rex is too old (API revision {revision}, need {API_REVISION} or newer)"
            )));
        }
        // From here the reader blocks until rex speaks; liveness is the socket's.
        keep.set_read_timeout(None).map_err(|e| io_failed(&e))?;
        let conn = Self {
            writer,
            stream: keep,
            next: AtomicU64::new(0),
            state: Mutex::new(State::default()),
        };
        Ok((
            conn,
            ws,
            Welcome {
                api_server_revision: revision,
            },
        ))
    }

    fn send(&self, method: &str, payload: &Value) -> Result<(String, Receiver<Reply>), CallError> {
        let id = format!("r{}", self.next.fetch_add(1, Ordering::SeqCst) + 1);
        let (tx, rx) = channel();
        {
            let mut st = lock(&self.state);
            if let Some(why) = &st.closed {
                return Err(CallError::Closed(why.clone()));
            }
            st.pending.insert(id.clone(), tx);
        }
        // `payload`, not `params`: rex reads params as empty.
        let text =
            json!({"type": "request", "id": id, "method": method, "payload": payload}).to_string();
        if let Err(e) = self.writer.clone().write_frame(&text) {
            // A frame may be half written: nothing after it can be read right.
            self.close(&format!("rex: {e}"));
            return Err(CallError::Closed(format!("rex: {e}")));
        }
        Ok((id, rx))
    }

    /// Waits for the answer to request `id` until `deadline`; a request that
    /// timed out is forgotten, so a late answer finds nobody.
    fn wait(
        &self,
        id: &str,
        rx: &Receiver<Reply>,
        deadline: std::time::Instant,
    ) -> Result<Reply, CallError> {
        let left = deadline.saturating_duration_since(std::time::Instant::now());
        match rx.recv_timeout(left) {
            Ok(r) => Ok(r),
            Err(RecvTimeoutError::Timeout) => {
                lock(&self.state).pending.remove(id);
                Err(CallError::Timeout)
            }
            Err(RecvTimeoutError::Disconnected) => {
                Err(CallError::Closed("rex closed the connection".into()))
            }
        }
    }

    /// One request; the answer with the event counter it was made at.
    ///
    /// # Errors
    /// [`CallError`]: rex's own error, a closed connection or a timeout.
    pub fn call_raw(&self, method: &str, payload: &Value) -> Result<Reply, CallError> {
        let (id, rx) = self.send(method, payload)?;
        self.wait(&id, &rx, std::time::Instant::now() + ANSWER_TIMEOUT)
    }

    /// One request; its payload.
    ///
    /// # Errors
    /// See [`call_raw`](Self::call_raw).
    pub fn call(&self, method: &str, payload: &Value) -> Result<Value, CallError> {
        self.call_raw(method, payload)?.body.map_err(CallError::Rex)
    }

    /// Many requests in flight at once; the answers in the order asked.
    pub fn call_many(&self, calls: &[(&str, Value)]) -> Vec<Result<Value, CallError>> {
        // One deadline for the batch: a wedged block costs 30 s, not 30 s each.
        let deadline = std::time::Instant::now() + ANSWER_TIMEOUT;
        let sent: Vec<Result<(String, Receiver<Reply>), CallError>> =
            calls.iter().map(|(m, p)| self.send(m, p)).collect();
        sent.into_iter()
            .map(|r| {
                r.and_then(|(id, rx)| self.wait(&id, &rx, deadline))
                    .and_then(|reply| reply.body.map_err(CallError::Rex))
            })
            .collect()
    }

    /// Hands an answer to whoever asked.
    pub fn deliver(&self, msg: &Value) {
        let Some(id) = msg["id"].as_str() else {
            return;
        };
        let Some(tx) = lock(&self.state).pending.remove(id) else {
            return;
        };
        let body = match msg.get("error") {
            Some(e) => Err(RexError {
                code: e["code"].as_str().unwrap_or("error").to_string(),
                message: e["message"].as_str().unwrap_or("").to_string(),
            }),
            None => Ok(msg.get("payload").cloned().unwrap_or(Value::Null)),
        };
        let _ = tx.send(Reply {
            seq: msg["seq"].as_u64().unwrap_or(0),
            body,
        });
    }

    /// The connection ended: every request waiting is told, later ones fail.
    pub fn close(&self, why: &str) {
        let pending = {
            let mut st = lock(&self.state);
            if st.closed.is_none() {
                st.closed = Some(why.to_string());
            }
            std::mem::take(&mut st.pending)
        };
        // Dropping the senders wakes the waiters with `Closed`.
        drop(pending);
        let _ = self.stream.shutdown(std::net::Shutdown::Both);
    }

    #[must_use]
    pub fn is_closed(&self) -> bool {
        lock(&self.state).closed.is_some()
    }
}

trait WriteFrame {
    fn write_frame(&mut self, text: &str) -> io::Result<()>;
}

impl WriteFrame for SharedWriter<UnixStream> {
    fn write_frame(&mut self, text: &str) -> io::Result<()> {
        use std::io::Write;
        self.write_all(&wsio::text_frame(text, wsio::Role::Client))
    }
}
