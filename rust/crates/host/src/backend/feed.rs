//! What a multiplexer backend renders for the app, in herdr's words: the
//! statuses, the view of workspaces, tabs and panes, and the [`Feed`] that
//! turns each new view into herdr's events and `session.snapshot`. A backend
//! (rex, herdr-core) builds a [`View`] from its own model; everything after
//! that is shared, so the app has one board model.

use super::{BackendError, EventSource};
use serde_json::{json, Value};
use std::collections::{BTreeMap, HashMap};
use std::sync::mpsc::{channel, Receiver, Sender};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

/// Foreground process names that are an agent when no record says so.
pub const AGENT_PROCESSES: [&str; 7] = [
    "claude", "codex", "omp", "pi", "opencode", "gemini", "crush",
];

/// The app's statuses; `Unknown` is a pane no program reports on (honest, not idle).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Status {
    Blocked,
    Working,
    Done,
    Idle,
    Unknown,
}

impl Status {
    #[must_use]
    pub fn name(self) -> &'static str {
        match self {
            Self::Blocked => "blocked",
            Self::Working => "working",
            Self::Done => "done",
            Self::Idle => "idle",
            Self::Unknown => "unknown",
        }
    }

    /// `AgentStatus.rollupRank` in the app: what a workspace shows of its panes.
    pub fn rollup_rank(self) -> u8 {
        match self {
            Self::Blocked => 4,
            Self::Done => 3,
            Self::Working => 2,
            Self::Idle => 1,
            Self::Unknown => 0,
        }
    }

    /// How a record's state ranks inside one pane: a program waiting for the
    /// person beats everything, then running work, then finished work. `error`
    /// is finished work: it failed and stopped, so there is something to review
    /// and nothing to answer.
    pub fn of_record(state: &str) -> Self {
        match state {
            "blocked" => Self::Blocked,
            "working" => Self::Working,
            "done" | "error" => Self::Done,
            _ => Self::Idle,
        }
    }

    pub fn pane_rank(self) -> u8 {
        match self {
            Self::Blocked => 4,
            Self::Working => 3,
            Self::Done => 2,
            Self::Idle => 1,
            Self::Unknown => 0,
        }
    }
}

pub fn app_name(app: &str) -> String {
    if app == "claude-code" {
        "claude".to_string()
    } else {
        app.to_string()
    }
}

pub fn rollup<'a>(statuses: impl Iterator<Item = &'a Status>) -> Status {
    statuses
        .copied()
        .max_by_key(|s| s.rollup_rank())
        .unwrap_or(Status::Unknown)
}

/// One pane as the app reads it, before its revision.
pub struct PaneView {
    pub id: String,
    pub workspace_id: String,
    pub tab_id: String,
    pub json: Value,
    pub status: Status,
    pub agent: Option<String>,
    pub labels: BTreeMap<String, String>,
    pub title: Option<String>,
    pub completion_ms: Option<i64>,
    pub exited: bool,
    pub focused: bool,
    pub bells: u64,
}

#[derive(Default)]
pub struct View {
    pub workspaces: Vec<(String, Value)>,
    pub tabs: Vec<(String, Value)>,
    pub panes: Vec<PaneView>,
}

fn event(name: &str, data: Value) -> Value {
    let mut data = data;
    if let Some(o) = data.as_object_mut() {
        o.insert("type".into(), json!(name));
    }
    json!({"event": name, "data": data})
}

/// The last rendered view, the revision of each pane and what changed since:
/// the one place herdr's events are made from.
#[derive(Default)]
pub struct Feed {
    last: View,
    revs: HashMap<String, u64>,
}

impl Feed {
    /// A pane as the app reads it, with its revision.
    #[must_use]
    pub fn pane_json(&self, id: &str) -> Option<Value> {
        let pv = self.last.panes.iter().find(|p| p.id == id)?;
        Some(self.with_revision(pv))
    }

    fn with_revision(&self, pv: &PaneView) -> Value {
        let mut j = pv.json.clone();
        if let Some(o) = j.as_object_mut() {
            o.insert(
                "revision".into(),
                json!(self.revs.get(&pv.id).copied().unwrap_or(1)),
            );
        }
        j
    }

    #[must_use]
    pub fn pane(&self, id: &str) -> Option<&PaneView> {
        self.last.panes.iter().find(|p| p.id == id)
    }

    /// The session a tab (a window) is in.
    #[must_use]
    pub fn workspace_of_tab(&self, tab: &str) -> Option<String> {
        self.last
            .tabs
            .iter()
            .find(|(id, _)| id == tab)
            .and_then(|(_, j)| j["workspace_id"].as_str().map(str::to_string))
    }

    #[must_use]
    pub fn has_workspace(&self, id: &str) -> bool {
        self.last.workspaces.iter().any(|(w, _)| w == id)
    }

    /// `session.snapshot`'s `snapshot`.
    #[must_use]
    pub fn snapshot(&self, version: &str) -> Value {
        let panes: Vec<Value> = self
            .last
            .panes
            .iter()
            .map(|p| self.with_revision(p))
            .collect();
        let agents: Vec<Value> = self
            .last
            .panes
            .iter()
            .filter(|p| p.agent.is_some())
            .map(|p| {
                let mut a = json!({
                    "terminal_id": p.id, "agent": p.agent, "agent_status": p.status.name(),
                    "workspace_id": p.workspace_id, "tab_id": p.tab_id, "pane_id": p.id,
                    "focused": p.focused, "revision": self.revs.get(&p.id).copied().unwrap_or(1),
                    "terminal_title": p.json["terminal_title"], "terminal_title_stripped": p.json["terminal_title_stripped"],
                    "cwd": p.json["cwd"], "foreground_cwd": p.json["foreground_cwd"],
                });
                if let Some(ms) = p.completion_ms {
                    a["completion_seq"] = json!(ms);
                }
                if !p.labels.is_empty() {
                    a["state_labels"] = json!(p.labels);
                }
                if let Some(t) = &p.title {
                    a["title"] = json!(t);
                }
                a
            })
            .collect();
        json!({
            "version": version, "protocol": 0,
            "workspaces": self.last.workspaces.iter().map(|(_, j)| j.clone()).collect::<Vec<_>>(),
            "tabs": self.last.tabs.iter().map(|(_, j)| j.clone()).collect::<Vec<_>>(),
            "panes": panes, "layouts": [], "agents": agents,
        })
    }

    /// Bumps a pane's revision: something the app should re-read changed
    /// without its JSON changing (the screen). The `pane_updated` for it.
    pub fn touch(&mut self, id: &str) -> Option<Value> {
        self.pane(id)?;
        *self.revs.entry(id.to_string()).or_insert(1) += 1;
        Some(event("pane_updated", json!({"pane": self.pane_json(id)?})))
    }

    /// Takes a new rendering and returns herdr's events for what changed:
    /// structure first (created, closed, renamed, layout), then panes.
    pub fn update(&mut self, now: View) -> Vec<Value> {
        let mut out = Vec::new();
        let old = std::mem::replace(&mut self.last, now);
        let new = &self.last;
        let find = |list: &[(String, Value)], id: &str| {
            list.iter().find(|(i, _)| i == id).map(|(_, j)| j.clone())
        };

        for (id, j) in &new.workspaces {
            match find(&old.workspaces, id) {
                None => out.push(event("workspace_created", json!({"workspace": j}))),
                Some(before) => {
                    if before["label"] != j["label"] {
                        out.push(event(
                            "workspace_renamed",
                            json!({"workspace_id": id, "label": j["label"]}),
                        ));
                    }
                    if before != *j {
                        out.push(event("workspace_updated", json!({"workspace": j})));
                    }
                }
            }
        }
        for (id, _) in &old.workspaces {
            if find(&new.workspaces, id).is_none() {
                out.push(event("workspace_closed", json!({"workspace_id": id})));
            }
        }
        let mut layouts: Vec<&str> = Vec::new();
        for (id, j) in &new.tabs {
            match find(&old.tabs, id) {
                None => {
                    out.push(event("tab_created", json!({"tab": j})));
                    layouts.push(id);
                }
                Some(before) => {
                    if before["label"] != j["label"] {
                        out.push(event("tab_renamed", json!({"tab_id": id, "workspace_id": j["workspace_id"], "label": j["label"]})));
                    }
                }
            }
        }
        for (id, j) in &old.tabs {
            if find(&new.tabs, id).is_none() {
                out.push(event(
                    "tab_closed",
                    json!({"tab_id": id, "workspace_id": j["workspace_id"]}),
                ));
            }
        }
        let before_panes: HashMap<&str, &PaneView> =
            old.panes.iter().map(|p| (p.id.as_str(), p)).collect();
        for p in &new.panes {
            if !before_panes.contains_key(p.id.as_str()) {
                self.revs.insert(p.id.clone(), 1);
                if !layouts.contains(&p.tab_id.as_str()) {
                    layouts.push(&p.tab_id);
                }
            }
        }
        for p in &old.panes {
            if !new.panes.iter().any(|n| n.id == p.id)
                && !layouts.contains(&p.tab_id.as_str())
                && find(&new.tabs, &p.tab_id).is_some()
            {
                layouts.push(&p.tab_id);
            }
        }
        for p in &new.panes {
            if !before_panes.contains_key(p.id.as_str()) {
                out.push(event(
                    "pane_created",
                    json!({"pane": self.with_revision(p)}),
                ));
                if p.agent.is_some() {
                    out.push(event(
                        "pane_agent_detected",
                        json!({"pane_id": p.id, "workspace_id": p.workspace_id, "agent": p.agent}),
                    ));
                }
            }
        }
        for p in &old.panes {
            if !new.panes.iter().any(|n| n.id == p.id) {
                self.revs.remove(&p.id);
                out.push(event(
                    "pane_closed",
                    json!({"pane_id": p.id, "workspace_id": p.workspace_id}),
                ));
            }
        }
        for tab_id in layouts {
            if let Some((_, tab)) = new.tabs.iter().find(|(id, _)| id == tab_id) {
                let panes: Vec<Value> = new
                    .panes
                    .iter()
                    .filter(|p| p.tab_id == tab_id)
                    .map(|p| {
                        json!({"pane_id": p.id, "focused": p.focused,
                        "rect": {"x": 0, "y": 0, "width": 0, "height": 0}})
                    })
                    .collect();
                let focused = new
                    .panes
                    .iter()
                    .find(|p| p.tab_id == tab_id && p.focused)
                    .or_else(|| new.panes.iter().find(|p| p.tab_id == tab_id));
                out.push(event(
                    "layout_updated",
                    json!({"layout": {"workspace_id": tab["workspace_id"], "tab_id": tab_id, "zoomed": false,
                        "area": {"x": 0, "y": 0, "width": 0, "height": 0},
                        "focused_pane_id": focused.map(|p| p.id.clone()).unwrap_or_default(),
                        "panes": panes, "splits": []}}),
                ));
            }
        }
        // Panes that stayed: what changed in them.
        let mut changed: Vec<usize> = Vec::new();
        for (i, p) in self.last.panes.iter().enumerate() {
            if let Some(b) = before_panes.get(p.id.as_str()) {
                if b.json != p.json || b.bells != p.bells || b.exited != p.exited {
                    changed.push(i);
                }
            }
        }
        for i in changed {
            let p = &self.last.panes[i];
            let b = before_panes[p.id.as_str()];
            *self.revs.entry(p.id.clone()).or_insert(1) += 1;
            out.push(event(
                "pane_updated",
                json!({"pane": self.with_revision(p)}),
            ));
            if b.status != p.status || b.agent != p.agent {
                let mut data = json!({"pane_id": p.id, "workspace_id": p.workspace_id,
                    "agent_status": p.status.name(), "agent": p.agent});
                if !p.labels.is_empty() {
                    data["state_labels"] = json!(p.labels);
                }
                if let Some(t) = &p.title {
                    data["title"] = json!(t);
                }
                if b.agent.is_none() && p.agent.is_some() {
                    out.push(event(
                        "pane_agent_detected",
                        json!({"pane_id": p.id, "workspace_id": p.workspace_id, "agent": p.agent}),
                    ));
                }
                out.push(event("pane_agent_status_changed", data));
            }
            if !b.exited && p.exited {
                out.push(event(
                    "pane_exited",
                    json!({"pane_id": p.id, "workspace_id": p.workspace_id}),
                ));
            }
        }
        out
    }
}

// ---- subscribers ----

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

/// What a subscriber's channel carries.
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

/// The pane an event is about, for a subscription that names one.
fn event_pane(event: &Value) -> Option<&str> {
    event
        .pointer("/data/pane_id")
        .or_else(|| event.pointer("/data/pane/pane_id"))
        .and_then(Value::as_str)
}

/// `pane.updated`: two lowercase words with an underscore allowed in each.
fn valid_event_type(t: &str) -> bool {
    let mut parts = t.split('.');
    let ok = |p: &str| !p.is_empty() && p.bytes().all(|b| b.is_ascii_lowercase() || b == b'_');
    matches!((parts.next(), parts.next(), parts.next()), (Some(a), Some(b), None) if ok(a) && ok(b))
}

/// The feeds of one connection's events: who asked for what, and the events
/// sent to each.
#[derive(Default)]
pub struct Subscribers {
    subs: Mutex<Subs>,
}

impl Subscribers {
    /// Sends each event to the feeds that asked for its type (and its pane).
    pub fn emit(&self, events: &[Value]) {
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

    /// Whether a feed asks for `pane_updated`, the event only a screen poll can make.
    #[must_use]
    pub fn wants_updates(&self) -> bool {
        lock(&self.subs)
            .list
            .iter()
            .any(|s| s.specs.iter().any(|x| x.event == "pane_updated"))
    }

    /// Opens a feed for `request` (`{"subscriptions": [...]}`). `has_pane`
    /// says whether a named pane exists. A bad subscription is not an error:
    /// the feed carries herdr's refusal as its acknowledgement and no events.
    ///
    /// `release` runs when the feed is dropped.
    pub fn open(
        self: &Arc<Self>,
        request: &Value,
        has_pane: impl Fn(&str) -> bool,
        release: impl FnOnce() + Send + 'static,
    ) -> EventFeed {
        let fail = |code: &str, message: String| {
            EventFeed::refused(json!({"id": "events", "error": {"code": code, "message": message}}))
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
                if !has_pane(p) {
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
        let me = Arc::clone(self);
        EventFeed {
            ack: json!({"id": "events", "result": {"type": "subscription_started"}}),
            tx,
            rx: Some(rx),
            done: false,
            release: Some(Box::new(move || {
                lock(&me.subs).list.retain(|s| s.id != id);
                release();
            })),
        }
    }

    /// Ends every feed: the connection the events came from is gone.
    pub fn end_all(&self) {
        let subs = std::mem::take(&mut lock(&self.subs).list);
        for s in subs {
            let _ = s.tx.send(Item::End);
        }
    }
}

/// A feed of herdr-shaped events.
pub struct EventFeed {
    ack: Value,
    tx: Sender<Item>,
    rx: Option<Receiver<Item>>,
    done: bool,
    release: Option<Box<dyn FnOnce() + Send>>,
}

impl EventFeed {
    /// A feed that only carries the refusal.
    fn refused(ack: Value) -> Self {
        let (tx, _) = channel();
        Self {
            ack,
            tx,
            rx: None,
            done: true,
            release: None,
        }
    }

    /// Ends the feed at once (the connection it came from is already dead).
    pub fn end(&self) {
        let _ = self.tx.send(Item::End);
    }
}

impl EventSource for EventFeed {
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

impl Drop for EventFeed {
    fn drop(&mut self) {
        if let Some(release) = self.release.take() {
            release();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::backend::testrng::Rng;

    fn view(rng: &mut Rng) -> View {
        let mut v = View::default();
        for w in 0..rng.below(3) {
            let wid = format!("w{w}");
            v.workspaces.push((
                wid.clone(),
                json!({"workspace_id": wid, "label": format!("l{}", rng.below(2)), "agent_status": "idle"}),
            ));
            for t in 0..=rng.below(2) {
                let tid = format!("{wid}t{t}");
                v.tabs.push((
                    tid.clone(),
                    json!({"tab_id": tid, "workspace_id": wid, "label": format!("l{}", rng.below(2))}),
                ));
                for p in 0..rng.below(3) {
                    let id = format!("{tid}p{p}");
                    let status = *rng.pick(&[
                        Status::Idle,
                        Status::Working,
                        Status::Blocked,
                        Status::Done,
                        Status::Unknown,
                    ]);
                    let agent = rng.chance(2).then(|| "omp".to_string());
                    v.panes.push(PaneView {
                        id: id.clone(),
                        workspace_id: wid.clone(),
                        tab_id: tid.clone(),
                        json: json!({"pane_id": id, "workspace_id": wid, "tab_id": tid,
                            "agent_status": status.name(), "terminal_title": format!("t{}", rng.below(3)),
                            "agent": agent, "cwd": "/x", "foreground_cwd": "/x",
                            "terminal_title_stripped": "", "focused": false}),
                        status,
                        agent,
                        labels: BTreeMap::new(),
                        title: None,
                        completion_ms: None,
                        exited: false,
                        focused: false,
                        bells: 0,
                    });
                }
            }
        }
        v
    }

    fn ids(feed: &Feed) -> Vec<String> {
        let snap = feed.snapshot("v");
        snap["panes"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|p| p["pane_id"].as_str().map(str::to_string))
            .collect()
    }

    #[test]
    fn fuzz_a_feed_says_what_changed_exactly_once() {
        for seed in 0..800u64 {
            let mut rng = Rng::new(seed);
            let mut feed = Feed::default();
            let mut known: Vec<String> = Vec::new();
            for step in 0..12 {
                let now = view(&mut rng);
                let want: Vec<String> = now.panes.iter().map(|p| p.id.clone()).collect();
                let events = feed.update(now);
                let at = format!("seed {seed} step {step}");
                let created: Vec<&str> = events
                    .iter()
                    .filter(|e| e["event"] == "pane_created")
                    .filter_map(|e| e["data"]["pane"]["pane_id"].as_str())
                    .collect();
                let closed: Vec<&str> = events
                    .iter()
                    .filter(|e| e["event"] == "pane_closed")
                    .filter_map(|e| e["data"]["pane_id"].as_str())
                    .collect();
                // Created are exactly the panes that were not there, closed the ones that went.
                let mut expect_new: Vec<&str> = want
                    .iter()
                    .filter(|p| !known.contains(p))
                    .map(String::as_str)
                    .collect();
                let mut expect_gone: Vec<&str> = known
                    .iter()
                    .filter(|p| !want.contains(p))
                    .map(String::as_str)
                    .collect();
                let (mut c, mut g) = (created.clone(), closed.clone());
                for list in [&mut expect_new, &mut expect_gone, &mut c, &mut g] {
                    list.sort_unstable();
                }
                assert_eq!(c, expect_new, "{at}");
                assert_eq!(g, expect_gone, "{at}");
                // The snapshot is the view, in order.
                assert_eq!(ids(&feed), want, "{at}");
                // The same view again is no news.
                assert!(
                    feed.update(feed_view_again(&feed)).is_empty(),
                    "{at}: repeated view made events"
                );
                known = want;
            }
        }
    }

    /// The feed's last view, rebuilt from its snapshot, to say it again.
    fn feed_view_again(feed: &Feed) -> View {
        View {
            workspaces: feed.last.workspaces.clone(),
            tabs: feed.last.tabs.clone(),
            panes: feed
                .last
                .panes
                .iter()
                .map(|p| PaneView {
                    id: p.id.clone(),
                    workspace_id: p.workspace_id.clone(),
                    tab_id: p.tab_id.clone(),
                    json: p.json.clone(),
                    status: p.status,
                    agent: p.agent.clone(),
                    labels: p.labels.clone(),
                    title: p.title.clone(),
                    completion_ms: p.completion_ms,
                    exited: p.exited,
                    focused: p.focused,
                    bells: p.bells,
                })
                .collect(),
        }
    }

    #[test]
    fn fuzz_subscriptions_are_answered_never_panicked_at() {
        let subs = Arc::new(Subscribers::default());
        let types = [
            "pane.updated",
            "pane.agent_status_changed",
            "x",
            "",
            "a.b.c",
            "PANE.updated",
            "pane.",
            ".x",
            "\u{1f600}.x",
        ];
        for seed in 0..2000u64 {
            let mut rng = Rng::new(seed);
            let list: Vec<Value> = (0..rng.below(4))
                .map(|_| {
                    let mut s = json!({"type": *rng.pick(&types)});
                    if rng.chance(3) {
                        s["pane_id"] = json!(*rng.pick(&["p1", "", "missing"]));
                    }
                    if rng.chance(8) {
                        s["type"] = json!(rng.below(5));
                    }
                    s
                })
                .collect();
            let request = if rng.chance(10) {
                json!({"subscriptions": "nope"})
            } else {
                json!({"subscriptions": list})
            };
            let feed = subs.open(&request, |p| p == "p1", || {});
            let ack = feed.ack();
            assert!(
                ack["result"]["type"] == "subscription_started" || ack["error"]["code"].is_string(),
                "seed {seed}: {ack}"
            );
            drop(feed);
        }
        // Nobody is left listening: an event goes nowhere and breaks nothing.
        subs.emit(&[json!({"event": "pane_updated", "data": {"pane": {"pane_id": "p1"}}})]);
        assert!(!subs.wants_updates());
    }
}
