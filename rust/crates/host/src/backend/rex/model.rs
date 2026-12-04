//! What the host knows of one rex server: sessions, windows and the terminal
//! blocks in them, with the state each block last reported. Pure: it is fed
//! rex's answers and events and never calls rex; what is missing is reported
//! as a [`Need`] for the caller to fetch.
//!
//! Only blocks of the terminal creator are panes (`com.superlogical.terminal`);
//! others (the onboarding walkthrough) are not something an agent runs in.

use serde_json::Value;
use std::collections::HashMap;

pub const TERMINAL: &str = "com.superlogical.terminal";

/// One `program_status` record (OSC 7501). The root record has id `""`.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Record {
    pub id: String,
    pub state: String,
    pub kind: Option<String>,
    pub app: Option<String>,
    pub effective_app: Option<String>,
    pub title: Option<String>,
    pub msg: Option<String>,
    pub updated_at: Option<String>,
}

fn text(v: &Value, key: &str) -> Option<String> {
    v.get(key)
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
        .map(str::to_string)
}

impl Record {
    /// A record from rex's JSON; `id` is the key the record is stored under
    /// (the `id` of an event is always present, the record's own is not).
    #[must_use]
    pub fn from_json(id: &str, v: &Value) -> Self {
        Self {
            id: id.to_string(),
            state: v
                .get("state")
                .and_then(Value::as_str)
                .unwrap_or("idle")
                .to_string(),
            kind: text(v, "kind"),
            app: text(v, "app"),
            effective_app: text(v, "effective_app"),
            title: text(v, "title"),
            msg: text(v, "msg"),
            updated_at: text(v, "updated_at"),
        }
    }
}

/// A terminal block: one pane.
#[derive(Clone, Debug, Default)]
pub struct Pane {
    pub block_id: String,
    pub session_id: String,
    pub window_id: String,
    /// The block's label in the view (`shell` until somebody renames it).
    pub label: String,
    /// The directory a program reported (OSC 7), as a path.
    pub pwd: Option<String>,
    pub title: String,
    /// The foreground process (`process.foreground` / `process_changed`).
    pub foreground: Option<Value>,
    pub columns: u32,
    pub rows: u32,
    pub records: Vec<Record>,
    pub exit_code: Option<i64>,
    /// Bells rung; a bell changes nothing else a phone shows, so it counts.
    pub bells: u64,
    /// False until the five block calls answered: an unloaded pane is not shown.
    pub loaded: bool,
}

#[derive(Clone, Debug, Default)]
pub struct Window {
    pub id: String,
    pub label: String,
    pub focused_block: Option<String>,
    /// Terminal blocks, in layer order.
    pub blocks: Vec<String>,
}

#[derive(Clone, Debug, Default)]
pub struct Session {
    pub id: String,
    pub label: String,
    /// `session.view`'s revision: an event older than it is already in the view.
    pub revision: u64,
    pub active_window: Option<String>,
    pub windows: Vec<Window>,
}

/// What the model cannot know without asking rex.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Need {
    /// `session.view` of this session.
    View(String),
    /// The five block calls of this block of this session.
    Block { session: String, block: String },
    /// Everything: events were dropped, so what the model holds may be stale.
    Rebootstrap,
}

/// The answers to the five block calls; `None` where a call failed.
#[derive(Debug, Default)]
pub struct BlockState {
    pub pwd: Option<Value>,
    pub title: Option<Value>,
    pub process: Option<Value>,
    pub program_status: Option<Value>,
    pub size: Option<Value>,
}

#[derive(Debug, Default)]
pub struct Model {
    pub sessions: Vec<Session>,
    pub panes: HashMap<String, Pane>,
}

/// A `pwd` as a path: `file://host/a%20b` and `file:///a%20b` are `/a b`; a
/// plain path (OSC 9;9 style) is left as it is.
#[must_use]
pub fn pwd_path(pwd: &str) -> String {
    let Some(rest) = pwd.strip_prefix("file://") else {
        return pwd.to_string();
    };
    let path = match rest.find('/') {
        Some(i) => &rest[i..],
        None => rest,
    };
    percent_decode(path)
}

fn percent_decode(s: &str) -> String {
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'%' && i + 2 < b.len() {
            let hex = std::str::from_utf8(&b[i + 1..i + 3])
                .ok()
                .and_then(|h| u8::from_str_radix(h, 16).ok());
            if let Some(byte) = hex {
                out.push(byte);
                i += 3;
                continue;
            }
        }
        out.push(b[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

fn terminal_blocks(window: &Value) -> Vec<(String, String)> {
    let mut out = Vec::new();
    for layer in window["layers"].as_array().into_iter().flatten() {
        for b in layer["blocks"].as_array().into_iter().flatten() {
            if b["creator_name"].as_str() == Some(TERMINAL) {
                if let Some(id) = b["block_id"].as_str() {
                    out.push((
                        id.to_string(),
                        b["label"].as_str().unwrap_or("").to_string(),
                    ));
                }
            }
        }
    }
    out
}

impl Model {
    #[must_use]
    pub fn session(&self, id: &str) -> Option<&Session> {
        self.sessions.iter().find(|s| s.id == id)
    }

    /// Replaces the session list (`session.list`, or the bootstrap's): new
    /// sessions are added empty and in rex's order, gone ones removed.
    pub fn set_sessions(&mut self, list: &[(String, String)]) {
        let gone: Vec<String> = self
            .sessions
            .iter()
            .filter(|s| !list.iter().any(|(id, _)| *id == s.id))
            .map(|s| s.id.clone())
            .collect();
        for id in gone {
            self.remove_session(&id);
        }
        let mut next = Vec::with_capacity(list.len());
        for (id, label) in list {
            let mut s = self
                .sessions
                .iter()
                .find(|s| s.id == *id)
                .cloned()
                .unwrap_or_else(|| Session {
                    id: id.clone(),
                    ..Session::default()
                });
            s.label.clone_from(label);
            next.push(s);
        }
        self.sessions = next;
    }

    pub fn remove_session(&mut self, id: &str) {
        self.panes.retain(|_, p| p.session_id != id);
        self.sessions.retain(|s| s.id != id);
    }

    /// Takes a `session.view`. Returns the blocks that appeared (to be loaded);
    /// panes of blocks that are gone are dropped.
    pub fn set_view(&mut self, view: &Value) -> Vec<Need> {
        let Some(sid) = view["session_id"].as_str() else {
            return Vec::new();
        };
        // Two fetches can overtake each other: an older view never replaces a
        // newer one (a closed pane would come back).
        let revision = view["revision"].as_u64().unwrap_or(0);
        if self.session(sid).is_some_and(|s| revision < s.revision) {
            return Vec::new();
        }
        let mut needs = Vec::new();
        let mut windows = Vec::new();
        let mut present: Vec<String> = Vec::new();
        for w in view["windows"].as_array().into_iter().flatten() {
            let blocks = terminal_blocks(w);
            for (bid, label) in &blocks {
                present.push(bid.clone());
                let window_id = w["window_id"].as_str().unwrap_or("").to_string();
                match self.panes.get_mut(bid) {
                    Some(p) => {
                        p.window_id = window_id;
                        p.label.clone_from(label);
                    }
                    None => {
                        self.panes.insert(
                            bid.clone(),
                            Pane {
                                block_id: bid.clone(),
                                session_id: sid.to_string(),
                                window_id,
                                label: label.clone(),
                                columns: 80,
                                rows: 24,
                                ..Pane::default()
                            },
                        );
                        needs.push(Need::Block {
                            session: sid.to_string(),
                            block: bid.clone(),
                        });
                    }
                }
            }
            windows.push(Window {
                id: w["window_id"].as_str().unwrap_or("").to_string(),
                label: w["label"].as_str().unwrap_or("").to_string(),
                focused_block: text(w, "focused_block_id"),
                blocks: blocks.into_iter().map(|(id, _)| id).collect(),
            });
        }
        self.panes
            .retain(|id, p| p.session_id != sid || present.contains(id));
        let label = view["label"].as_str().map(str::to_string);
        let revision = view["revision"].as_u64().unwrap_or(0);
        let active = text(view, "active_window_id");
        if let Some(s) = self.sessions.iter_mut().find(|s| s.id == sid) {
            if let Some(l) = label {
                s.label = l;
            }
            s.revision = revision;
            s.active_window = active;
            s.windows = windows;
        }
        needs
    }

    /// Fills a block from the five calls; marks it loaded.
    pub fn load_block(&mut self, block: &str, st: &BlockState) {
        let Some(p) = self.panes.get_mut(block) else {
            return;
        };
        if let Some(v) = &st.pwd {
            p.pwd = text(v, "pwd").map(|s| pwd_path(&s));
        }
        if let Some(v) = &st.title {
            p.title = v
                .get("title")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_string();
        }
        if let Some(v) = &st.process {
            p.foreground = v.get("foreground").filter(|f| f.is_object()).cloned();
            p.exit_code = v.pointer("/last_exit/exit_code").and_then(Value::as_i64);
        }
        if let Some(v) = &st.program_status {
            p.records = v["records"]
                .as_array()
                .into_iter()
                .flatten()
                .map(|r| Record::from_json(r["id"].as_str().unwrap_or(""), r))
                .collect();
        }
        if let Some(v) = &st.size {
            set_size(p, v);
        }
        p.loaded = true;
    }

    /// Applies one event; the follow-up rex calls it needs come back as needs.
    pub fn apply(&mut self, event: &Value) -> Vec<Need> {
        let payload = &event["payload"];
        match event["type"].as_str() {
            Some("session_created") => {
                let Some(id) = payload
                    .pointer("/session/session_id")
                    .and_then(Value::as_str)
                else {
                    return Vec::new();
                };
                if self.session(id).is_none() {
                    let label = payload
                        .pointer("/session/label")
                        .and_then(Value::as_str)
                        .unwrap_or("");
                    self.sessions.push(Session {
                        id: id.to_string(),
                        label: label.to_string(),
                        ..Session::default()
                    });
                }
                vec![Need::View(id.to_string())]
            }
            Some("session_destroyed") => {
                if let Some(id) = payload["session_id"].as_str() {
                    self.remove_session(id);
                }
                Vec::new()
            }
            // An event lost, or sessions reordered (their numbers changed).
            Some("event_dropped" | "session_moved") => vec![Need::Rebootstrap],
            Some("session_event") => self.apply_session_event(payload),
            _ => Vec::new(),
        }
    }

    fn apply_session_event(&mut self, payload: &Value) -> Vec<Need> {
        let Some(sid) = payload["session_id"].as_str() else {
            return Vec::new();
        };
        let inner = &payload["event"];
        match inner["type"].as_str() {
            Some("session_view_changed") => {
                let rev = inner
                    .pointer("/payload/revision")
                    .and_then(Value::as_u64)
                    .unwrap_or(u64::MAX);
                match self.session(sid) {
                    Some(s) if rev <= s.revision => Vec::new(),
                    _ => vec![Need::View(sid.to_string())],
                }
            }
            Some("block_event") => {
                self.apply_block_event(&inner["payload"]);
                Vec::new()
            }
            _ => Vec::new(),
        }
    }

    fn apply_block_event(&mut self, e: &Value) {
        if e["creator_name"].as_str() != Some(TERMINAL) {
            return;
        }
        let Some(p) = e["block_id"].as_str().and_then(|id| self.panes.get_mut(id)) else {
            return;
        };
        let body = &e["payload"];
        match e["name"].as_str() {
            Some("program_status_changed") => {
                let id = body["id"].as_str().unwrap_or("");
                let mut record = Record::from_json(id, &body["record"]);
                match p.records.iter_mut().find(|r| r.id == id) {
                    Some(r) => {
                        // A second `done` (Claude Code sends two) is not a new
                        // finish: the first one's time names the completion, or
                        // a reviewed pane would come back as unreviewed.
                        let finished = |s: &str| matches!(s, "done" | "error");
                        if r.state == record.state && finished(&r.state) {
                            record.updated_at.clone_from(&r.updated_at);
                        }
                        *r = record;
                    }
                    None => p.records.push(record),
                }
            }
            Some("program_status_removed") => {
                let ids: Vec<&str> = body["ids"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter_map(Value::as_str)
                    .collect();
                p.records.retain(|r| !ids.contains(&r.id.as_str()));
            }
            Some("title_changed") => {
                p.title = body["title"].as_str().unwrap_or("").to_string();
            }
            Some("pwd_changed") => {
                p.pwd = text(body, "pwd").map(|s| pwd_path(&s));
            }
            Some("process_changed") => {
                p.foreground = body.get("foreground").filter(|f| f.is_object()).cloned();
            }
            Some("size_changed") => set_size(p, body),
            Some("child_exited") => {
                p.exit_code = Some(body["exit_code"].as_i64().unwrap_or(-1));
            }
            Some("bell") => p.bells += 1,
            _ => {}
        }
    }
}

fn set_size(p: &mut Pane, v: &Value) {
    let dim = |k: &str| {
        v.get(k)
            .and_then(Value::as_u64)
            .and_then(|n| u32::try_from(n).ok())
            .filter(|n| *n > 0)
    };
    if let Some(c) = dim("columns") {
        p.columns = c;
    }
    if let Some(r) = dim("rows") {
        p.rows = r;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn pwd_urls_become_paths() {
        assert_eq!(pwd_path("file://host/home/u/my%20dir"), "/home/u/my dir");
        assert_eq!(pwd_path("file:///srv/x"), "/srv/x");
        assert_eq!(pwd_path("/plain/path"), "/plain/path");
        assert_eq!(pwd_path("file://host/bad%zz%4"), "/bad%zz%4");
        assert_eq!(pwd_path("file://host/caf%C3%A9"), "/café");
    }

    fn view(rev: u64, blocks: &[&str]) -> Value {
        json!({"session_id": "session:s", "label": "work", "revision": rev, "active_window_id": "window:w",
            "windows": [{"window_id": "window:w", "label": "w", "focused_block_id": blocks.first(),
                "layers": [{"blocks": blocks.iter().map(|b| json!({"block_id": b, "label": "shell", "creator_name": TERMINAL})).collect::<Vec<_>>()}]}]})
    }

    fn model_with(blocks: &[&str]) -> Model {
        let mut m = Model::default();
        m.set_sessions(&[("session:s".into(), "work".into())]);
        m.set_view(&view(1, blocks));
        m
    }

    #[test]
    fn a_view_reports_new_blocks_once_and_drops_gone_ones() {
        let mut m = model_with(&["block:a"]);
        assert_eq!(
            m.set_view(&view(2, &["block:a", "block:b"])),
            vec![Need::Block {
                session: "session:s".into(),
                block: "block:b".into()
            }]
        );
        m.set_view(&view(3, &["block:b"]));
        assert!(!m.panes.contains_key("block:a"));
    }

    #[test]
    fn only_terminal_blocks_are_panes() {
        let mut v = view(1, &["block:a"]);
        if let Some(blocks) = v["windows"][0]["layers"][0]["blocks"].as_array_mut() {
            blocks.push(json!({"block_id": "block:o", "label": "x", "creator_name": "com.superlogical.onboarding"}));
        }
        let mut m = Model::default();
        m.set_sessions(&[("session:s".into(), "work".into())]);
        m.set_view(&v);
        assert_eq!(m.panes.len(), 1);
    }

    #[test]
    fn an_older_view_never_replaces_a_newer_one() {
        let mut m = model_with(&["block:a"]);
        m.set_view(&view(5, &["block:a", "block:b"]));
        m.set_view(&view(3, &["block:a"]));
        assert!(m.panes.contains_key("block:b"), "the old answer came last");
        assert_eq!(m.session("session:s").map(|s| s.revision), Some(5));
    }

    #[test]
    fn a_second_done_keeps_the_time_of_the_first() {
        let mut m = model_with(&["block:a"]);
        let done = |at: &str| {
            json!({"type": "session_event", "payload": {"session_id": "session:s", "event": {"type": "block_event",
                "payload": {"block_id": "block:a", "creator_name": TERMINAL, "name": "program_status_changed",
                    "payload": {"id": "", "record": {"state": "done", "updated_at": at}}}}}})
        };
        m.apply(&done("2026-12-04T10:00:00Z"));
        m.apply(&done("2026-12-04T10:00:05Z"));
        assert_eq!(
            m.panes["block:a"].records[0].updated_at.as_deref(),
            Some("2026-12-04T10:00:00Z")
        );
    }

    #[test]
    fn sessions_moved_or_events_dropped_rebuild_everything() {
        let mut m = Model::default();
        assert_eq!(
            m.apply(&json!({"type": "session_moved", "payload": {}})),
            vec![Need::Rebootstrap]
        );
        assert_eq!(
            m.apply(&json!({"type": "event_dropped", "payload": {}})),
            vec![Need::Rebootstrap]
        );
    }

    #[test]
    fn an_old_view_revision_is_not_refetched() {
        let mut m = model_with(&["block:a"]);
        let ev = |rev: u64| {
            json!({"type": "session_event", "payload": {"session_id": "session:s",
                "event": {"type": "session_view_changed", "payload": {"revision": rev}}}})
        };
        assert!(m.apply(&ev(1)).is_empty());
        assert_eq!(m.apply(&ev(2)), vec![Need::View("session:s".into())]);
    }

    #[test]
    fn status_records_are_keyed_by_id() {
        let mut m = model_with(&["block:a"]);
        let ev = |name: &str, payload: Value| {
            json!({"type": "session_event", "payload": {"session_id": "session:s", "event": {"type": "block_event",
                "payload": {"block_id": "block:a", "creator_name": TERMINAL, "name": name, "payload": payload}}}})
        };
        m.apply(&ev(
            "program_status_changed",
            json!({"id": "", "record": {"state": "working"}}),
        ));
        m.apply(&ev("program_status_changed", json!({"id": "build/test", "record": {"id": "build/test", "state": "blocked", "msg": "x"}})));
        m.apply(&ev(
            "program_status_changed",
            json!({"id": "", "record": {"state": "idle"}}),
        ));
        assert_eq!(m.panes["block:a"].records.len(), 2);
        assert_eq!(m.panes["block:a"].records[0].state, "idle");
        m.apply(&ev(
            "program_status_removed",
            json!({"ids": ["build/test"], "reason": "prompt"}),
        ));
        assert_eq!(m.panes["block:a"].records.len(), 1);
    }
}
