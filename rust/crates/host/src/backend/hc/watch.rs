//! Keeping a person's screens current. The core has no output event on its
//! control plane, but a viewer attached to a terminal is sent every byte of its
//! output: for each pane read in the last 15 s (and while a subscriber asks for
//! `pane.updated`) one observing attach is held open, and output on it makes a
//! `pane_updated` at once, a hundred milliseconds of quiet later. An observer
//! never types or resizes, so the person's own view is left alone.
//!
//! A pane that cannot be streamed (an older core, a terminal waiting for its
//! shell, more than [`MAX_STREAMS`] panes at once) is polled instead: its screen
//! is read about once a second and a change of it is the same event. One thread
//! manages all of it, and only while someone looks (engineering principle 8).

use super::live::Live;
use super::read::revision;
use super::rpc::{self, Viewer};
use serde_json::json;
use std::collections::HashMap;
use std::net::Shutdown;
use std::os::unix::net::UnixStream;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Condvar, Mutex, MutexGuard, PoisonError, Weak};
use std::time::{Duration, Instant};

/// How many panes are streamed at once; the rest are polled.
const MAX_STREAMS: usize = 6;
/// How long a pane's output must be quiet before its update is sent.
const QUIET: Duration = Duration::from_millis(100);
/// How long a pane that could not be streamed is polled before it is tried again.
const RETRY: Duration = Duration::from_secs(5);
/// How often the manager looks when nothing is due: panes expire at this pace.
const TICK: Duration = Duration::from_millis(250);

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

enum Stream {
    /// No stream yet: one is opened when there is room.
    Idle,
    /// A reader thread is attaching (its generation).
    Opening(u64),
    /// Attached: the generation and a handle that ends the stream.
    Open(u64, UnixStream),
    /// Could not be streamed: polled until then.
    Retry(Instant),
}

struct Watched {
    read_at: Instant,
    stream: Stream,
    /// Output arrived on the stream at this time and has not been published.
    dirty_since: Option<Instant>,
    /// The last poll of this pane: when, and a hash of its screen.
    polled: Option<(Instant, u64)>,
}

#[derive(Default)]
struct State {
    panes: HashMap<String, Watched>,
    next_gen: u64,
}

/// The panes being watched and the thread that manages them.
pub struct Watching {
    state: Mutex<State>,
    nap: Condvar,
    running: AtomicBool,
}

impl Default for Watching {
    fn default() -> Self {
        Self {
            state: Mutex::new(State::default()),
            nap: Condvar::new(),
            running: AtomicBool::new(false),
        }
    }
}

impl Watching {
    /// Wakes the manager: something it waits for happened.
    pub fn wake(&self) {
        self.nap.notify_all();
    }
}

impl Live {
    /// A pane was read: its screen is watched for a while, so a change of it
    /// reaches a subscriber that asked for `pane.updated`.
    pub fn note_watch(self: &Arc<Self>, pane: &str) {
        {
            let mut st = lock(&self.watch.state);
            st.panes
                .entry(pane.to_string())
                .and_modify(|w| w.read_at = Instant::now())
                .or_insert_with(|| Watched {
                    read_at: Instant::now(),
                    stream: Stream::Idle,
                    dirty_since: None,
                    polled: None,
                });
        }
        self.watch.wake();
        self.ensure_manager();
    }

    fn watch_wanted(&self) -> bool {
        !lock(&self.watch.state).panes.is_empty() && !self.is_dead() && self.subs.wants_updates()
    }

    pub(super) fn ensure_manager(self: &Arc<Self>) {
        if !self.watch_wanted()
            || self
                .watch
                .running
                .compare_exchange(false, true, Ordering::SeqCst, Ordering::SeqCst)
                .is_err()
        {
            return;
        }
        let weak = Arc::downgrade(self);
        let spawned = std::thread::Builder::new()
            .name("hc-watch".into())
            .spawn(move || manager(&weak));
        if spawned.is_err() {
            self.watch.running.store(false, Ordering::SeqCst);
        }
    }

    /// Output arrived on the stream of generation `gen`.
    fn mark_dirty(&self, pane: &str, gen: u64) {
        let mut st = lock(&self.watch.state);
        if let Some(w) = st.panes.get_mut(pane) {
            if matches!(w.stream, Stream::Open(g, _) if g == gen) {
                w.dirty_since.get_or_insert_with(Instant::now);
                drop(st);
                self.watch.wake();
            }
        }
    }

    /// The stream of generation `gen` is over: the pane is polled for a while.
    fn stream_ended(&self, pane: &str, gen: u64, retry_in: Duration) {
        let mut st = lock(&self.watch.state);
        if let Some(w) = st.panes.get_mut(pane) {
            let mine = matches!(w.stream, Stream::Opening(g) | Stream::Open(g, _) if g == gen);
            if mine {
                w.stream = Stream::Retry(Instant::now() + retry_in);
                w.dirty_since = None;
            }
        }
        drop(st);
        self.watch.wake();
    }

    /// Publishes a change of a pane's screen.
    fn touch(&self, pane: &str) {
        let events = lock(&self.core).feed.touch(pane);
        if let Some(e) = events {
            self.subs.emit(&[e]);
        }
    }
}

/// What one round of the manager has to do once its lock is released.
#[derive(Default)]
struct Round {
    close: Vec<UnixStream>,
    open: Vec<(String, u64)>,
    touch: Vec<String>,
    poll: Vec<String>,
    /// When the next thing is due.
    next: Option<Instant>,
}

fn plan(live: &Live, now: Instant) -> Round {
    let mut round = Round::default();
    let mut st = lock(&live.watch.state);
    let keep = live.tuning.watch_for;
    st.panes.retain(|_, w| {
        if now.duration_since(w.read_at) < keep {
            return true;
        }
        if let Stream::Open(_, s) = &w.stream {
            round.close.extend(s.try_clone());
        }
        false
    });
    let mut streams = st
        .panes
        .values()
        .filter(|w| matches!(w.stream, Stream::Opening(_) | Stream::Open(..)))
        .count();
    let due = |at: Instant, round: &mut Round| {
        round.next = Some(round.next.map_or(at, |n| n.min(at)));
    };
    let addresses: Vec<String> = st.panes.keys().cloned().collect();
    for address in addresses {
        let gen = {
            st.next_gen += 1;
            st.next_gen
        };
        let Some(w) = st.panes.get_mut(&address) else {
            continue;
        };
        if matches!(w.stream, Stream::Retry(until) if now >= until) {
            w.stream = Stream::Idle;
        }
        if matches!(w.stream, Stream::Idle) && streams < MAX_STREAMS {
            w.stream = Stream::Opening(gen);
            streams += 1;
            round.open.push((address.clone(), gen));
        }
        match &w.stream {
            Stream::Open(..) | Stream::Opening(_) => {
                if let Some(since) = w.dirty_since {
                    if now.duration_since(since) >= QUIET {
                        w.dirty_since = None;
                        round.touch.push(address);
                    } else {
                        due(since + QUIET, &mut round);
                    }
                }
            }
            Stream::Idle | Stream::Retry(_) => {
                let at = w.polled.map_or(now, |(t, _)| t + live.tuning.poll_every);
                if at <= now {
                    w.polled = Some((now, w.polled.map_or(0, |(_, h)| h)));
                    round.poll.push(address);
                } else {
                    due(at, &mut round);
                }
                if let Stream::Retry(until) = w.stream {
                    due(until, &mut round);
                }
            }
        }
    }
    round
}

fn manager(weak: &Weak<Live>) {
    loop {
        let Some(live) = weak.upgrade() else {
            return;
        };
        if !live.watch_wanted() {
            // Say so first, then look again: a read or a subscription that came
            // between the two looks has seen `running` and started nothing.
            live.watch.running.store(false, Ordering::SeqCst);
            if live.watch_wanted() {
                if live
                    .watch
                    .running
                    .compare_exchange(false, true, Ordering::SeqCst, Ordering::SeqCst)
                    .is_ok()
                {
                    continue;
                }
                // Someone else just became the manager: the panes are theirs.
                return;
            }
            // Nothing looks at what is left: it is closed.
            let left: Vec<Watched> = lock(&live.watch.state)
                .panes
                .drain()
                .map(|(_, w)| w)
                .collect();
            for w in left {
                if let Stream::Open(_, s) = w.stream {
                    let _ = s.shutdown(Shutdown::Both);
                }
            }
            return;
        }
        let now = Instant::now();
        let round = plan(&live, now);
        for s in round.close {
            let _ = s.shutdown(Shutdown::Both);
        }
        for (pane, gen) in round.open {
            let weak = Arc::downgrade(&live);
            let name = pane.clone();
            let spawned = std::thread::Builder::new()
                .name("hc-stream".into())
                .spawn(move || stream_reader(&weak, &name, gen));
            if spawned.is_err() {
                live.stream_ended(&pane, gen, RETRY);
            }
        }
        for pane in round.touch {
            live.touch(&pane);
        }
        for pane in round.poll {
            poll(&live, &pane);
        }
        let wait = round
            .next
            .map_or(TICK, |at| {
                at.saturating_duration_since(Instant::now()).min(TICK)
            })
            .max(Duration::from_millis(5));
        let st = lock(&live.watch.state);
        let _ = live.watch.nap.wait_timeout(st, wait);
    }
}

/// Reads a pane's screen and publishes it when it is not what it was.
fn poll(live: &Live, pane: &str) {
    let Ok(read) = live.call("terminal.read", &json!({"terminal": pane, "lines": 0})) else {
        return;
    };
    let seen = revision(read["text"].as_str().unwrap_or(""));
    let before = lock(&live.watch.state)
        .panes
        .get_mut(pane)
        .and_then(|w| w.polled.as_mut())
        .map(|p| std::mem::replace(&mut p.1, seen));
    if before.is_some_and(|b| b != 0 && b != seen) {
        live.touch(pane);
    }
}

/// Holds one pane's observing attach open and says when its output arrives.
fn stream_reader(weak: &Weak<Live>, pane: &str, gen: u64) {
    let Some(live) = weak.upgrade() else {
        return;
    };
    let path = live.path.clone();
    let Some(rec) = live.record(pane) else {
        live.stream_ended(pane, gen, RETRY);
        return;
    };
    drop(live);
    let viewer = Viewer {
        cols: rec["cols"].as_u64().unwrap_or(80),
        rows: rec["rows"].as_u64().unwrap_or(24),
        observe: true,
        history: 0,
        resumed: false,
    };
    let attached = match rpc::attach(&path, pane, viewer) {
        Ok(a) => a.wait_forever().map(|()| a),
        Err(e) => Err(e.into()),
    };
    let Ok(mut attached) = attached else {
        if let Some(live) = weak.upgrade() {
            live.stream_ended(pane, gen, RETRY);
        }
        return;
    };
    let Some(live) = weak.upgrade() else {
        return;
    };
    {
        let mut st = lock(&live.watch.state);
        let ours = st
            .panes
            .get_mut(pane)
            .filter(|w| matches!(w.stream, Stream::Opening(g) if g == gen));
        match (ours, attached.closer()) {
            (Some(w), Ok(closer)) => w.stream = Stream::Open(gen, closer),
            (Some(w), Err(_)) => {
                w.stream = Stream::Retry(Instant::now() + RETRY);
                return;
            }
            // Not wanted any more (it expired while attaching): drop the attach.
            (None, _) => return,
        }
    }
    drop(live);
    let mut head: Vec<u8> = Vec::new();
    let mut painted = false;
    while let Ok(Some((kind, payload))) = attached.next() {
        if kind != 0 {
            break;
        }
        let rest = if painted {
            payload.len()
        } else {
            head.extend_from_slice(&payload);
            match super::vt::paint_end(&head) {
                Some(end) => {
                    painted = true;
                    // `CSI ? 9001 l` is seven bytes; what follows it is live output.
                    head.len().saturating_sub(end + 8)
                }
                // A paint that never ends is not worth holding in memory.
                None if head.len() > 32 << 20 => break,
                None => 0,
            }
        };
        if rest > 0 {
            let Some(live) = weak.upgrade() else {
                return;
            };
            live.mark_dirty(pane, gen);
        }
    }
    if let Some(live) = weak.upgrade() {
        live.stream_ended(pane, gen, Duration::from_secs(1));
    }
}
