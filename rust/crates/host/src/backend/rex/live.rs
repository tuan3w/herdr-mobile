//! A live connection to one rex server and everything kept alive with it: the
//! model, the herdr-shaped view of it, the event subscribers and the activity
//! poller. Several streams of one machine share one `Live`, and so one
//! connection (engineering principle 4); it ends when rex hangs up, and the
//! next caller dials again.
//!
//! Threads: one reads the socket (answers to waiting requests, events to the
//! worker), one worker applies events to the model, which may need rex calls
//! (a new block's state), and an optional poller watches screens. Rule: no lock
//! is held while a rex call is in flight.

use super::conn::{CallError, Conn, Socket};
use super::model::{BlockState, Model, Need};
use super::translate::{render, Feed};
use crate::backend::{BackendError, EventSource};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{channel, Receiver, Sender};
use std::sync::{Arc, Condvar, Mutex, MutexGuard, PoisonError, Weak};
use std::time::{Duration, Instant};
use wsio::Message;

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

/// Timings of the activity poll; the defaults are the ones that ship.
#[derive(Clone, Copy, Debug)]
pub struct Tuning {
    /// The shortest wait between two rounds of probes.
    pub poll_min: Duration,
    /// How long a pane stays watched after its last `pane.read`.
    pub watch_for: Duration,
}

impl Default for Tuning {
    fn default() -> Self {
        Self {
            poll_min: Duration::from_millis(1000),
            watch_for: Duration::from_secs(15),
        }
    }
}

/// How many probe durations one round waits: the probe's cost is spent on the
/// host, so the polling rate follows what it costs (spike: 15-35 ms at 100,000
/// lines).
const POLL_COST_FACTOR: u32 = 20;

/// How much of the end of a screen a probe reads besides its length.
const PROBE_TAIL: u64 = 2048;

/// Where a pane lives, for the calls that need rex's ids.
#[derive(Clone, Debug)]
pub struct PaneLoc {
    pub pane_id: String,
    pub session_id: String,
    pub window_id: String,
    pub rows: u32,
}

pub enum Item {
    Event(Value),
    End,
}

struct SubSpec {
    /// `pane_updated`: the subscription type `pane.updated`, underscored.
    event: String,
    pane_id: Option<String>,
}

struct Sub {
    id: u64,
    tx: Sender<Item>,
    specs: Vec<SubSpec>,
}

#[derive(Default)]
struct Subs {
    next: u64,
    list: Vec<Sub>,
}

struct Core {
    model: Model,
    feed: Feed,
}

pub struct Live {
    pub conn: Arc<Conn>,
    pub version: String,
    core: Mutex<Core>,
    subs: Mutex<Subs>,
    dead: AtomicBool,
    tuning: Tuning,
    watched: Mutex<HashMap<String, Instant>>,
    last_total: Mutex<HashMap<String, u64>>,
    polling: AtomicBool,
    nap: (Mutex<bool>, Condvar),
}

fn event_pane(event: &Value) -> Option<&str> {
    event
        .pointer("/data/pane_id")
        .or_else(|| event.pointer("/data/pane/pane_id"))
        .and_then(Value::as_str)
}

impl Live {
    /// Connects, loads the model and starts the threads.
    ///
    /// # Errors
    /// [`BackendError`]: nothing listens, the handshake failed, rex is too old.
    pub fn dial(path: &std::path::Path, tuning: Tuning) -> Result<Arc<Self>, BackendError> {
        let (conn, socket, _welcome) = Conn::open(path)?;
        let conn = Arc::new(conn);
        let (tx, rx) = channel::<(u64, Value)>();
        {
            let conn = Arc::clone(&conn);
            std::thread::Builder::new()
                .name("rex-read".into())
                .spawn(move || reader(&conn, socket, &tx))
                .map_err(|e| BackendError::Failed(format!("cannot start the rex reader: {e}")))?;
        }
        Self::start(&conn, tuning, rx).inspect_err(|_| conn.close("could not start"))
    }

    /// Bootstraps, loads the model and starts the worker.
    fn start(
        conn: &Arc<Conn>,
        tuning: Tuning,
        rx: Receiver<(u64, Value)>,
    ) -> Result<Arc<Self>, BackendError> {
        let boot = conn.call_raw("session.bootstrap", &json!({"event_scope": "all"}))?;
        let barrier = boot.seq;
        boot.body
            .map_err(|e| BackendError::from(CallError::Rex(e)))?;
        let version = conn
            .call("server.version", &json!({}))?
            .get("rex_version")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string();
        let live = Arc::new(Self {
            conn: Arc::clone(conn),
            version,
            core: Mutex::new(Core {
                model: Model::default(),
                feed: Feed::default(),
            }),
            subs: Mutex::new(Subs::default()),
            dead: AtomicBool::new(false),
            tuning,
            watched: Mutex::new(HashMap::new()),
            last_total: Mutex::new(HashMap::new()),
            polling: AtomicBool::new(false),
            nap: (Mutex::new(false), Condvar::new()),
        });
        live.reload();
        live.refresh();
        let weak = Arc::downgrade(&live);
        std::thread::Builder::new()
            .name("rex-events".into())
            .spawn(move || worker(&weak, &rx, barrier))
            .map_err(|e| BackendError::Failed(format!("cannot start the rex worker: {e}")))?;
        Ok(live)
    }

    #[must_use]
    pub fn is_dead(&self) -> bool {
        self.dead.load(Ordering::SeqCst) || self.conn.is_closed()
    }

    // ---- loading ----

    /// Rebuilds the model from rex: the session list, every view, every block.
    fn reload(&self) {
        let Ok(list) = self.conn.call("session.list", &json!({})) else {
            return;
        };
        let sessions: Vec<(String, String)> = list["sessions"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|s| {
                Some((
                    s["session_id"].as_str()?.to_string(),
                    s["label"].as_str().unwrap_or("").to_string(),
                ))
            })
            .collect();
        lock(&self.core).model.set_sessions(&sessions);
        let ids: Vec<String> = sessions.into_iter().map(|(id, _)| id).collect();
        self.load_views(&ids);
        let blocks: Vec<(String, String)> = lock(&self.core)
            .model
            .panes
            .values()
            .map(|p| (p.session_id.clone(), p.block_id.clone()))
            .collect();
        self.load_blocks(&blocks);
    }

    /// `session.view` of each, pipelined, into the model; the blocks it shows
    /// that are new come back to be loaded by the caller (they are in the model
    /// unloaded, so [`load_blocks`](Self::load_blocks) is all that is left).
    fn load_views(&self, ids: &[String]) -> Vec<(String, String)> {
        let calls: Vec<(&str, Value)> = ids
            .iter()
            .map(|id| ("session.view", json!({"session_id": id})))
            .collect();
        let answers = self.conn.call_many(&calls);
        let mut fresh = Vec::new();
        let mut core = lock(&self.core);
        for (id, answer) in ids.iter().zip(answers) {
            match answer {
                Ok(view) => {
                    for need in core.model.set_view(&view) {
                        if let Need::Block { session, block } = need {
                            fresh.push((session, block));
                        }
                    }
                }
                Err(CallError::Rex(e)) if e.code == "session_not_found" => {
                    core.model.remove_session(id)
                }
                Err(_) => {}
            }
        }
        fresh
    }

    /// The five block calls of each block, all in flight at once.
    fn load_blocks(&self, blocks: &[(String, String)]) {
        const METHODS: [&str; 5] = ["pwd", "title", "process", "program_status", "size"];
        let calls: Vec<(&str, Value)> = blocks
            .iter()
            .flat_map(|(sid, bid)| {
                METHODS.iter().map(move |m| {
                    (
                        "block.method",
                        json!({"session_id": sid, "block_id": bid, "method": m, "args": {}}),
                    )
                })
            })
            .collect();
        let mut answers = self.conn.call_many(&calls).into_iter();
        let mut loaded = Vec::new();
        for (_, bid) in blocks {
            let mut next = || answers.next().and_then(Result::ok);
            loaded.push((
                bid.clone(),
                BlockState {
                    pwd: next(),
                    title: next(),
                    process: next(),
                    program_status: next(),
                    size: next(),
                },
            ));
        }
        let mut core = lock(&self.core);
        for (bid, st) in &loaded {
            core.model.load_block(bid, st);
        }
    }

    /// What the model lacks, fetched.
    fn fulfil(&self, needs: Vec<Need>) {
        if needs.is_empty() {
            return;
        }
        if needs.contains(&Need::Rebootstrap) {
            self.reload();
            return;
        }
        let mut views: Vec<String> = Vec::new();
        let mut blocks: Vec<(String, String)> = Vec::new();
        for n in needs {
            match n {
                Need::View(id) if !views.contains(&id) => views.push(id),
                Need::Block { session, block } if !blocks.iter().any(|(_, b)| *b == block) => {
                    blocks.push((session, block))
                }
                _ => {}
            }
        }
        for b in self.load_views(&views) {
            if !blocks.iter().any(|(_, x)| *x == b.1) {
                blocks.push(b);
            }
        }
        self.load_blocks(&blocks);
    }

    /// The model re-rendered and herdr's events for what changed sent on.
    pub fn refresh(&self) {
        let mut core = lock(&self.core);
        let view = render(&core.model);
        let events = core.feed.update(view);
        // Sent while the core is held: two refreshes never reorder their events.
        self.emit(&events);
    }

    /// Applies events from rex, answers what they need and publishes the change.
    fn process(&self, events: &[Value]) {
        let needs: Vec<Need> = {
            let mut core = lock(&self.core);
            events.iter().flat_map(|e| core.model.apply(e)).collect()
        };
        // A status change goes out before the calls that fill in a new block.
        self.refresh();
        if !needs.is_empty() {
            self.fulfil(needs);
            self.refresh();
        }
    }

    /// After a call that changed rex (a close, a rename, a create): the
    /// session's view as rex has it now, so the answer the app asks for next
    /// is already true.
    pub fn sync_session(&self, session: &str) {
        {
            let mut core = lock(&self.core);
            if core.model.session(session).is_none() {
                core.model.sessions.push(super::model::Session {
                    id: session.to_string(),
                    ..Default::default()
                });
            }
        }
        self.fulfil(vec![Need::View(session.to_string())]);
        self.refresh();
    }

    // ---- what methods read ----

    #[must_use]
    pub fn snapshot(&self) -> Value {
        lock(&self.core).feed.snapshot(&self.version)
    }

    #[must_use]
    pub fn pane_loc(&self, id: &str) -> Option<PaneLoc> {
        let core = lock(&self.core);
        let p = core.model.panes.get(id).filter(|p| p.loaded)?;
        Some(PaneLoc {
            pane_id: p.block_id.clone(),
            session_id: p.session_id.clone(),
            window_id: p.window_id.clone(),
            rows: p.rows,
        })
    }

    /// The status name and whether an agent reports in a pane, as the app sees them.
    #[must_use]
    pub fn pane_agent(&self, id: &str) -> Option<(String, bool)> {
        let core = lock(&self.core);
        let p = core.feed.pane(id)?;
        Some((p.status.name().to_string(), p.agent.is_some()))
    }

    #[must_use]
    pub fn pane_json(&self, id: &str) -> Option<Value> {
        lock(&self.core).feed.pane_json(id)
    }

    /// The workspace and tab JSON as the app lists them.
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

    /// The session a tab (a rex window) is in.
    #[must_use]
    pub fn tab_session(&self, id: &str) -> Option<String> {
        lock(&self.core).feed.workspace_of_tab(id)
    }

    /// `block.method` on a pane.
    ///
    /// # Errors
    /// See [`Conn::call`].
    pub fn block_method(
        &self,
        loc: &PaneLoc,
        method: &str,
        args: &Value,
    ) -> Result<Value, CallError> {
        self.conn.call(
            "block.method",
            &json!({"session_id": loc.session_id, "block_id": loc.pane_id, "method": method, "args": args}),
        )
    }

    // ---- subscribers ----

    fn emit(&self, events: &[Value]) {
        if events.is_empty() {
            return;
        }
        let subs = lock(&self.subs);
        for e in events {
            let name = e["event"].as_str().unwrap_or("");
            let pane = event_pane(e);
            for s in &subs.list {
                let wanted = s.specs.iter().any(|x| {
                    x.event == name && x.pane_id.as_deref().is_none_or(|p| Some(p) == pane)
                });
                if wanted {
                    let _ = s.tx.send(Item::Event(e.clone()));
                }
            }
        }
    }

    fn has_update_subs(&self) -> bool {
        lock(&self.subs)
            .list
            .iter()
            .any(|s| s.specs.iter().any(|x| x.event == "pane_updated"))
    }

    /// Opens a feed for `request` (`{"subscriptions": [...]}`).
    ///
    /// # Errors
    /// Never for a bad subscription: that is the acknowledgement, as herdr
    /// answers it.
    pub fn subscribe(self: &Arc<Self>, request: &Value) -> RexEvents {
        let ok = json!({"id": "events", "result": {"type": "subscription_started"}});
        let fail = |code: &str, message: String| {
            RexEvents::refused(json!({"id": "events", "error": {"code": code, "message": message}}))
        };
        let mut specs = Vec::new();
        for s in request["subscriptions"].as_array().into_iter().flatten() {
            let Some(kind) = s["type"].as_str().filter(|t| valid_event_type(t)) else {
                return fail(
                    "invalid_request",
                    format!("unknown subscription {}", s["type"]),
                );
            };
            let pane_id = s.get("pane_id").and_then(Value::as_str).map(str::to_string);
            if let Some(p) = &pane_id {
                if self.pane_loc(p).is_none() {
                    return fail("pane_not_found", format!("pane {p} not found"));
                }
            }
            specs.push(SubSpec {
                event: kind.replace('.', "_"),
                pane_id,
            });
        }
        let (tx, rx) = channel();
        let id = {
            let mut subs = lock(&self.subs);
            subs.next += 1;
            let id = subs.next;
            subs.list.push(Sub {
                id,
                tx: tx.clone(),
                specs,
            });
            id
        };
        // rex may have hung up between the caller's look and this push: nobody
        // would send this feed its end.
        if self.is_dead() {
            let _ = tx.send(Item::End);
        }
        self.ensure_poller();
        RexEvents {
            ack: ok,
            live: Some(Arc::clone(self)),
            id,
            tx,
            rx: Some(rx),
            done: false,
        }
    }

    fn unsubscribe(&self, id: u64) {
        lock(&self.subs).list.retain(|s| s.id != id);
    }

    /// rex hung up: every feed ends (the app resubscribes), the next call dials.
    fn ended(&self) {
        self.dead.store(true, Ordering::SeqCst);
        let subs = std::mem::take(&mut lock(&self.subs).list);
        for s in subs {
            let _ = s.tx.send(Item::End);
        }
        self.wake_poller();
    }

    // ---- the activity poll ----

    /// A pane was read: its screen is watched for a while, so a change of it
    /// reaches a subscriber that asked for `pane.updated`. rex has no output
    /// event on the control plane, so this is a poll (and only while someone
    /// looks, engineering principle 8).
    pub fn note_watch(self: &Arc<Self>, pane: &str) {
        lock(&self.watched).insert(pane.to_string(), Instant::now());
        self.ensure_poller();
    }

    #[must_use]
    pub fn poller_running(&self) -> bool {
        self.polling.load(Ordering::SeqCst)
    }

    fn wake_poller(&self) {
        *lock(&self.nap.0) = true;
        self.nap.1.notify_all();
    }

    fn poll_wanted(&self) -> bool {
        let mut w = lock(&self.watched);
        let keep = self.tuning.watch_for;
        w.retain(|_, at| at.elapsed() < keep);
        !w.is_empty() && !self.is_dead() && self.has_update_subs()
    }

    fn ensure_poller(self: &Arc<Self>) {
        if !self.poll_wanted()
            || self
                .polling
                .compare_exchange(false, true, Ordering::SeqCst, Ordering::SeqCst)
                .is_err()
        {
            return;
        }
        let weak = Arc::downgrade(self);
        let spawned = std::thread::Builder::new()
            .name("rex-poll".into())
            .spawn(move || poller(&weak));
        if spawned.is_err() {
            self.polling.store(false, Ordering::SeqCst);
        }
    }

    /// One round: a cheap probe of every watched pane. Returns the slowest
    /// probe.
    fn probe_round(&self) -> Duration {
        let watched: Vec<String> = lock(&self.watched).keys().cloned().collect();
        let mut slowest = Duration::ZERO;
        for pane in watched {
            let Some(loc) = self.pane_loc(&pane) else {
                continue;
            };
            let started = Instant::now();
            let reply = self.block_method(
                &loc,
                "format",
                &json!({"format": "text", "trim": true, "max_bytes": 1}),
            );
            slowest = slowest.max(started.elapsed());
            let Ok(reply) = reply else {
                continue;
            };
            // The length alone misses a redraw that keeps it (a spinner, a
            // counter in place): the last bytes of the output are read too.
            let total = reply["total"]
                .as_u64()
                .unwrap_or_else(|| reply["content"].as_str().map_or(0, |c| c.len() as u64));
            let tail = match reply["id"].as_u64() {
                Some(id) => {
                    let at = total.saturating_sub(PROBE_TAIL);
                    let piece = self.block_method(
                        &loc,
                        "blob_read",
                        &json!({"id": id, "offset": at, "max_bytes": PROBE_TAIL}),
                    );
                    slowest = slowest.max(started.elapsed());
                    piece
                        .ok()
                        .and_then(|p| p["data"].as_str().map(super::read::revision))
                }
                None => reply["content"].as_str().map(super::read::revision),
            };
            let seen = total.wrapping_mul(31).wrapping_add(tail.unwrap_or(0));
            let before = lock(&self.last_total).insert(pane.clone(), seen);
            if before.is_some_and(|b| b != seen) {
                let mut core = lock(&self.core);
                if let Some(e) = core.feed.touch(&pane) {
                    self.emit(&[e]);
                }
            }
        }
        slowest
    }

    fn sleep_poll(&self, d: Duration) {
        let (flag, cv) = &self.nap;
        let mut woke = lock(flag);
        if !*woke {
            woke = cv
                .wait_timeout(woke, d)
                .unwrap_or_else(PoisonError::into_inner)
                .0;
        }
        *woke = false;
    }
}

impl Drop for Live {
    fn drop(&mut self) {
        self.conn.close("closed");
    }
}

fn valid_event_type(t: &str) -> bool {
    let mut parts = t.split('.');
    let ok = |p: &str| !p.is_empty() && p.bytes().all(|b| b.is_ascii_lowercase() || b == b'_');
    matches!((parts.next(), parts.next(), parts.next()), (Some(a), Some(b), None) if ok(a) && ok(b))
}

fn poller(weak: &Weak<Live>) {
    loop {
        let Some(live) = weak.upgrade() else {
            return;
        };
        if !live.poll_wanted() {
            // Say so first, then look again: a read or a subscription that came
            // between the two looks has seen `polling` and started nothing.
            live.polling.store(false, Ordering::SeqCst);
            if !live.poll_wanted()
                || live
                    .polling
                    .compare_exchange(false, true, Ordering::SeqCst, Ordering::SeqCst)
                    .is_err()
            {
                return;
            }
        }
        let spent = live.probe_round();
        let wait = live.tuning.poll_min.max(spent * POLL_COST_FACTOR);
        live.sleep_poll(wait);
    }
}

fn reader(conn: &Conn, mut socket: Socket, events: &Sender<(u64, Value)>) {
    let why = loop {
        let text = match socket.read_message() {
            Ok(Message::Text(t)) => t,
            Ok(Message::Binary(_)) => continue,
            Ok(Message::Close) => break "rex closed the connection".to_string(),
            Err(e) => break format!("rex: {e}"),
        };
        let Ok(msg) = serde_json::from_str::<Value>(&text) else {
            continue;
        };
        match msg["type"].as_str() {
            Some("response") => conn.deliver(&msg),
            Some("event") => {
                let _ = events.send((msg["seq"].as_u64().unwrap_or(0), msg["payload"].clone()));
            }
            _ => {}
        }
    };
    conn.close(&why);
}

fn worker(weak: &Weak<Live>, rx: &Receiver<(u64, Value)>, barrier: u64) {
    // The reader's end of the channel is gone when the connection ended: the
    // loop below ends with it, after everything queued was handled.
    while let Ok(first) = rx.recv() {
        let mut batch = vec![first];
        while let Ok(more) = rx.try_recv() {
            batch.push(more);
        }
        // Events up to the bootstrap's own counter are in what it answered.
        let events: Vec<Value> = batch
            .into_iter()
            .filter(|(seq, _)| *seq > barrier)
            .map(|(_, e)| e)
            .collect();
        let Some(live) = weak.upgrade() else {
            return;
        };
        if !events.is_empty() {
            live.process(&events);
        }
    }
    if let Some(live) = weak.upgrade() {
        live.ended();
    }
}

/// A feed of herdr-shaped events from a [`Live`].
pub struct RexEvents {
    ack: Value,
    live: Option<Arc<Live>>,
    id: u64,
    tx: Sender<Item>,
    rx: Option<Receiver<Item>>,
    done: bool,
}

impl RexEvents {
    /// A feed that only carries the refusal.
    fn refused(ack: Value) -> Self {
        let (tx, _) = channel();
        Self {
            ack,
            live: None,
            id: 0,
            tx,
            rx: None,
            done: true,
        }
    }
}

impl EventSource for RexEvents {
    fn ack(&self) -> Value {
        self.ack.clone()
    }

    fn next_event(&mut self) -> Option<Result<Value, BackendError>> {
        if self.done {
            return None;
        }
        match self.rx.as_ref()?.recv() {
            Ok(Item::Event(e)) => Some(Ok(e)),
            Ok(Item::End) | Err(_) => {
                self.done = true;
                None
            }
        }
    }

    fn closer(&self) -> Box<dyn Fn() + Send + Sync> {
        let tx = self.tx.clone();
        Box::new(move || {
            let _ = tx.send(Item::End);
        })
    }
}

impl Drop for RexEvents {
    fn drop(&mut self) {
        if let Some(live) = self.live.take() {
            live.unsubscribe(self.id);
        }
    }
}

/// The ids this backend puts in a request: `block:`, `session:` or `window:` and
/// a UUID. Checked before an id is used for anything (an id never reaches rex
/// unvalidated).
#[must_use]
pub fn valid_id(kind: &str, id: &str) -> bool {
    id.strip_prefix(kind)
        .and_then(|r| r.strip_prefix(':'))
        .is_some_and(|u| {
            u.len() == 36
                && u.bytes()
                    .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f' | b'-'))
        })
}
