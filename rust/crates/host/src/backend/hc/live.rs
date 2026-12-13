//! A live view of one herdr-core: a subscription connection that keeps the
//! model current (the core pushes every change of every terminal and of the
//! documents), the herdr-shaped view of it, the feeds of subscribers and the
//! screen poll. Several streams of one machine share one `Live`, and so one
//! subscription (engineering principle 4); it ends when the core hangs up, and
//! the next caller dials again.
//!
//! Threads: one reads the subscription, applies each event and publishes what
//! changed; an optional poller watches the screens a person is looking at (the
//! core has no output event: `pane_updated` for a screen change is made here).
//! Rule: no lock is held while a core call is in flight.

use super::model::{render, Applied, Model, LAYOUT_DOC};
use super::rpc::{self, CallError};
use super::session::Finder;
use super::watch::Watching;
use crate::backend::feed::{EventFeed, Feed, Subscribers};
use crate::backend::BackendError;
use serde_json::{json, Value};
use std::io::{BufReader, Write};
use std::net::Shutdown;
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError, Weak};
use std::time::Duration;

/// How long a core may take to answer while the connection is being made: a core
/// that does not answer this fast is not one a phone should wait on (every
/// stream of the machine waits behind the dial).
const DIAL_TIMEOUT: Duration = Duration::from_secs(10);

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

/// Timings of the screen poll; the defaults are the ones that ship.
#[derive(Clone, Copy, Debug)]
pub struct Tuning {
    /// The wait between two rounds of probes.
    pub poll_every: Duration,
    /// How long a pane stays watched after its last `pane.read`.
    pub watch_for: Duration,
}

impl Default for Tuning {
    fn default() -> Self {
        Self {
            poll_every: Duration::from_millis(1000),
            watch_for: Duration::from_secs(15),
        }
    }
}

pub(super) struct Core {
    pub(super) model: Model,
    pub(super) feed: Feed,
}

pub struct Live {
    pub path: PathBuf,
    pub version: String,
    pub(super) core: Mutex<Core>,
    pub(super) subs: Arc<Subscribers>,
    dead: AtomicBool,
    /// The subscription connection, to hang up on when this is dropped.
    line: Mutex<Option<UnixStream>>,
    pub(super) tuning: Tuning,
    pub(super) watch: Watching,
}

/// The terminals a `terminal.list` or a subscription snapshot carries.
fn terminals_of(v: &Value) -> Vec<Value> {
    v["terminals"].as_array().cloned().unwrap_or_default()
}

impl Live {
    /// Subscribes, loads the model and starts the reader.
    ///
    /// # Errors
    /// [`BackendError`]: nothing listens, or the core did not take the subscription.
    pub fn dial(path: &Path, tuning: Tuning) -> Result<Arc<Self>, BackendError> {
        let stream = rpc::connect_within(path, DIAL_TIMEOUT)?;
        let io = |e: std::io::Error| BackendError::Failed(e.to_string());
        (&stream)
            .write_all(&rpc::request_line(1, "events.subscribe", &json!({})))
            .map_err(io)?;
        let mut reader = BufReader::new(stream.try_clone().map_err(io)?);
        // The snapshot is the answer to the subscription; nothing precedes it.
        let snapshot = loop {
            let line = rpc::read_line(&mut reader)?.ok_or_else(|| {
                BackendError::Failed("herdr-core closed the connection without answering".into())
            })?;
            let Ok(reply) = serde_json::from_slice::<Value>(&line) else {
                continue;
            };
            if reply.get("id") == Some(&json!(1)) {
                break match reply.get("error") {
                    Some(e) => {
                        return Err(BackendError::Failed(format!(
                            "herdr-core refused the subscription: {}",
                            e["message"].as_str().unwrap_or("")
                        )))
                    }
                    None => reply["result"].clone(),
                };
            }
        };
        // Events are as rare as the person's work (the core beats every 15 s):
        // the deadline of an answer does not apply to the wait for one.
        stream.set_read_timeout(None).map_err(io)?;
        let version = rpc::call_within(path, "hello", &json!({}), DIAL_TIMEOUT)
            .ok()
            .and_then(|h| h["version"].as_str().map(str::to_string))
            .unwrap_or_default();
        let mut model = Model::default();
        model.finder = Finder::for_this_machine();
        model.set_terminals(&terminals_of(&snapshot));
        // After subscribing: a snapshot holds terminals only, and a change made
        // from here on arrives as an event.
        model.layout = read_layout(path).unwrap_or(Value::Null);
        let live = Arc::new(Self {
            path: path.to_path_buf(),
            version,
            core: Mutex::new(Core {
                model,
                feed: Feed::default(),
            }),
            subs: Arc::new(Subscribers::default()),
            dead: AtomicBool::new(false),
            line: Mutex::new(Some(stream)),
            tuning,
            watch: Watching::default(),
        });
        live.refresh();
        let weak = Arc::downgrade(&live);
        std::thread::Builder::new()
            .name("hc-events".into())
            .spawn(move || reader_loop(&weak, reader))
            .map_err(|e| {
                BackendError::Failed(format!("cannot start the herdr-core reader: {e}"))
            })?;
        Ok(live)
    }

    #[must_use]
    pub fn is_dead(&self) -> bool {
        self.dead.load(Ordering::SeqCst)
    }

    /// One call to the core.
    ///
    /// # Errors
    /// See [`rpc::call`].
    pub fn call(&self, method: &str, params: &Value) -> Result<Value, CallError> {
        rpc::call(&self.path, method, params)
    }

    // ---- publishing ----

    /// The model rendered again, and herdr's events for what changed sent on.
    pub fn refresh(&self) {
        let mut core = lock(&self.core);
        let view = render(&core.model);
        let events = core.feed.update(view);
        // Sent while the core is held: two refreshes never reorder their events.
        self.subs.emit(&events);
    }

    /// Takes the terminals the core lists now, for after a call that changed
    /// them (a close, a create): the answer the app asks for next is already true.
    pub fn resync(&self) {
        if let Ok(list) = self.call("terminal.list", &json!({})) {
            lock(&self.core).model.reconcile(&terminals_of(&list));
        }
        self.refresh();
    }

    /// A terminal the core just made, before its event arrives.
    pub fn adopt(&self, record: &Value) {
        lock(&self.core).model.insert_new(record);
        self.refresh();
    }

    /// The labels the core says a terminal has now (what `terminal.label` answered).
    pub fn set_labels(&self, address: &str, labels: &Value) {
        lock(&self.core).model.set_labels(address, labels);
        self.refresh();
    }

    /// The layout document, read again.
    pub fn reload_layout(&self) {
        if let Ok(layout) = read_layout(&self.path) {
            lock(&self.core).model.layout = layout;
        }
        self.refresh();
    }

    // ---- what methods read ----

    #[must_use]
    pub fn snapshot(&self) -> Value {
        lock(&self.core).feed.snapshot(&self.version)
    }

    /// A live terminal's record.
    #[must_use]
    pub fn record(&self, address: &str) -> Option<Value> {
        lock(&self.core).model.terminal(address).cloned()
    }

    /// Where a pane is on the board: its workspace and tab.
    #[must_use]
    pub fn pane_place(&self, address: &str) -> Option<(String, String)> {
        let core = lock(&self.core);
        let p = core.feed.pane(address)?;
        Some((p.workspace_id.clone(), p.tab_id.clone()))
    }

    /// The status name and whether an agent reports in a pane, as the app sees them.
    #[must_use]
    pub fn pane_agent(&self, address: &str) -> Option<(String, bool)> {
        let core = lock(&self.core);
        let p = core.feed.pane(address)?;
        Some((p.status.name().to_string(), p.agent.is_some()))
    }

    #[must_use]
    pub fn pane_json(&self, address: &str) -> Option<Value> {
        lock(&self.core).feed.pane_json(address)
    }

    /// The workspace or tab JSON as the app lists it.
    #[must_use]
    pub fn listed(&self, kind: &str, id: &str) -> Option<Value> {
        let snap = lock(&self.core).feed.snapshot(&self.version);
        let (list, key) = if kind == "tab" {
            ("tabs", "tab_id")
        } else {
            ("workspaces", "workspace_id")
        };
        snap[list]
            .as_array()?
            .iter()
            .find(|x| x[key] == id)
            .cloned()
    }

    #[must_use]
    pub fn has_workspace(&self, id: &str) -> bool {
        lock(&self.core).feed.has_workspace(id)
    }

    /// The workspace a tab is in.
    #[must_use]
    pub fn tab_workspace(&self, id: &str) -> Option<String> {
        lock(&self.core).feed.workspace_of_tab(id)
    }

    /// The panes of a workspace (`tab` none) or of one tab, as addresses.
    #[must_use]
    pub fn panes_in(&self, workspace: &str, tab: Option<&str>) -> Vec<String> {
        let snap = lock(&self.core).feed.snapshot(&self.version);
        snap["panes"]
            .as_array()
            .into_iter()
            .flatten()
            .filter(|p| p["workspace_id"] == workspace && tab.is_none_or(|t| p["tab_id"] == t))
            .filter_map(|p| p["pane_id"].as_str().map(str::to_string))
            .collect()
    }

    // ---- subscribers ----

    /// Opens a feed for `request` (`{"subscriptions": [...]}`).
    ///
    /// Never an error for a bad subscription: that is the acknowledgement, as
    /// herdr answers it.
    pub fn subscribe(self: &Arc<Self>, request: &Value) -> EventFeed {
        let live = Arc::clone(self);
        let feed = self.subs.open(
            request,
            |p| lock(&self.core).feed.pane(p).is_some(),
            move || drop(live),
        );
        // The core may have hung up between the caller's look and this push:
        // nobody would send this feed its end.
        if self.is_dead() {
            feed.end();
        }
        self.ensure_manager();
        feed
    }

    /// The core hung up: every feed ends (the app resubscribes), the next call dials.
    fn ended(&self) {
        self.dead.store(true, Ordering::SeqCst);
        self.subs.end_all();
        self.watch.wake();
    }
}

impl Drop for Live {
    fn drop(&mut self) {
        if let Some(line) = lock(&self.line).take() {
            let _ = line.shutdown(Shutdown::Both);
        }
    }
}

/// The layout document's value, or null when the desktop app never wrote one.
fn read_layout(path: &Path) -> Result<Value, CallError> {
    Ok(
        rpc::call_within(path, "doc.get", &json!({"name": LAYOUT_DOC}), DIAL_TIMEOUT)?["value"]
            .clone(),
    )
}

/// Reads the subscription until the core hangs up.
fn reader_loop(weak: &Weak<Live>, mut reader: BufReader<UnixStream>) {
    let mut dirty = false;
    while let Ok(Some(line)) = rpc::read_line(&mut reader) {
        let Some(live) = weak.upgrade() else {
            return;
        };
        if let Ok(msg) = serde_json::from_slice::<Value>(&line) {
            let params = &msg["params"];
            let applied = match msg["method"].as_str() {
                Some("event") => lock(&live.core).model.apply(params),
                // A subscriber that fell behind gets a fresh snapshot (one without
                // a list is not one, and must not empty the board).
                Some("missed") if params["terminals"].is_array() => {
                    lock(&live.core).model.set_terminals(&terminals_of(params));
                    Applied::Layout
                }
                _ => Applied::Nothing,
            };
            match applied {
                Applied::Nothing => {}
                Applied::Changed => dirty = true,
                Applied::Layout => {
                    if let Ok(layout) = read_layout(&live.path) {
                        lock(&live.core).model.layout = layout;
                    }
                    dirty = true;
                }
            }
        }
        // A burst is published once: a busy agent's title changes many times a second.
        if dirty && reader.buffer().is_empty() {
            live.refresh();
            dirty = false;
        }
    }
    if let Some(live) = weak.upgrade() {
        live.ended();
    }
}
