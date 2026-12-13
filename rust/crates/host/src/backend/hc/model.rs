//! herdr-core's world in herdr's words. The core knows flat terminals and
//! opaque documents; the Herdr desktop app keeps its spaces, tabs and splits in
//! the document `herdr-app` and tags each terminal with the labels
//! `herdr.space` and `herdr.tab` (docs/labels.md of herdr-app). This module
//! keeps the terminals the core reports, applies its events, and renders both
//! as a [`View`] for the shared [`Feed`](crate::backend::feed::Feed).
//!
//! Mapping: workspace = space, tab = tab, pane = terminal (its address, `t7`).
//! A terminal's place is its `herdr.space`/`herdr.tab` labels, else where the
//! document puts it, else its parent's (a worker an agent started), else the
//! workspace of terminals that belong to no space. Status is the program's own
//! OSC 7501 word, never read from the screen; a terminal no program reports on
//! is `unknown`.

use super::session;
use crate::backend::feed::{app_name, rollup, PaneView, Status, View, AGENT_PROCESSES};
use serde_json::{json, Map, Value};
use std::collections::{BTreeMap, HashMap, HashSet};

/// The document the desktop app keeps its layout in.
pub const LAYOUT_DOC: &str = "herdr-app";

/// The workspace of terminals that no space owns, and its one tab.
pub const OTHER_SPACE: &str = "hc:other";
const OTHER_TAB: &str = "hc:other:tab";

/// An address as a sort key: `t2` before `t10`, a child (`t1b`) after its parent.
fn address_key(address: &str) -> (u64, String) {
    let rest = address.strip_prefix('t').unwrap_or(address);
    let digits: String = rest.chars().take_while(char::is_ascii_digit).collect();
    let suffix = rest[digits.len()..].to_string();
    (digits.parse().unwrap_or(u64::MAX), suffix)
}

/// A terminal of this core. One of another machine the core has added
/// (`box/t3`) is reached by the phone's own connection to that machine.
#[must_use]
pub fn is_local(address: &str) -> bool {
    !address.is_empty() && !address.contains('/')
}

/// What changed after an event.
#[derive(Debug, PartialEq, Eq)]
pub enum Applied {
    /// Nothing the app can see.
    Nothing,
    Changed,
    /// The layout document changed: read it again.
    Layout,
}

#[derive(Default)]
pub struct Model {
    terminals: BTreeMap<(u64, String), Value>,
    /// The layout document's value (`{"spaces": [...]}`), or null.
    pub layout: Value,
    /// How this machine lists a process's open files, when it can: an agent's
    /// session log is found in the files its process holds open (`session.rs`).
    /// None looks nowhere.
    pub finder: Option<session::Finder>,
}

/// Takes the named fields of an event's `data` into the record. Only those: an
/// event's `data` is not a terminal record, and a word in it can mean
/// something else than the same word there (`turn` carries a `state`, the
/// word the turn ended on, which is not the terminal's own `state`).
fn take(record: &mut Value, data: &Value, fields: &[&str]) {
    if let (Some(r), Some(d)) = (record.as_object_mut(), data.as_object()) {
        for f in fields {
            if let Some(v) = d.get(*f) {
                r.insert((*f).to_string(), v.clone());
            }
        }
    }
}

/// What a terminal that ended or was lost says about it.
const ENDING: &[&str] = &["reason", "exit_code", "signal", "finished_ms"];

fn set(record: &mut Value, key: &str, value: Value) {
    if let Some(r) = record.as_object_mut() {
        r.insert(key.to_string(), value);
    }
}

fn unset(record: &mut Value, key: &str) {
    if let Some(r) = record.as_object_mut() {
        r.remove(key);
    }
}

impl Model {
    /// Replaces every terminal by `list` (a snapshot).
    pub fn set_terminals(&mut self, list: &[Value]) {
        self.terminals.clear();
        for t in list {
            self.upsert(t);
        }
    }

    /// Adds or replaces one terminal record; another machine's is ignored.
    pub fn upsert(&mut self, record: &Value) {
        if let Some(a) = record["address"].as_str().filter(|a| is_local(a)) {
            let mut record = record.clone();
            if let Some(finder) = &mut self.finder {
                session::link(&mut record, finder);
            }
            self.terminals.insert(address_key(a), record);
        }
    }

    /// Takes a terminal the model does not know yet. One it knows is left as
    /// the events made it: a record fetched a moment ago may be older than them.
    pub fn insert_new(&mut self, record: &Value) {
        if let Some(a) = record["address"].as_str().filter(|a| is_local(a)) {
            self.terminals
                .entry(address_key(a))
                .or_insert_with(|| record.clone());
        }
    }

    /// Takes the labels a terminal has now.
    pub fn set_labels(&mut self, address: &str, labels: &Value) {
        if let Some(t) = self.terminals.get_mut(&address_key(address)) {
            if t["address"] == address {
                set(t, "labels", labels.clone());
            }
        }
    }

    /// Takes a listing of the live terminals after a change the core made
    /// (an end, a start): the ones missing from it are gone, the ones it has
    /// that the model has not are new; a record the model has stays as its
    /// events left it.
    pub fn reconcile(&mut self, list: &[Value]) {
        let listed: HashSet<&str> = list.iter().filter_map(|t| t["address"].as_str()).collect();
        self.terminals
            .retain(|_, t| t["address"].as_str().is_some_and(|a| listed.contains(a)));
        for t in list {
            self.insert_new(t);
        }
    }

    #[must_use]
    pub fn terminal(&self, address: &str) -> Option<&Value> {
        self.terminals
            .get(&address_key(address))
            .filter(|t| t["address"] == address && t["state"] == "live")
    }

    /// The live terminals' addresses in order.
    pub fn live(&self) -> impl Iterator<Item = &Value> {
        self.terminals.values().filter(|t| t["state"] == "live")
    }

    /// Applies one `event` notification's `params` (herdr-core's schema/README.md, "Events").
    pub fn apply(&mut self, params: &Value) -> Applied {
        let kind = params["type"].as_str().unwrap_or("");
        if kind == "doc" {
            // Another machine's document arrives with its `machine`.
            let ours = params.get("machine").is_none_or(Value::is_null)
                && params.pointer("/data/name").and_then(Value::as_str) == Some(LAYOUT_DOC);
            return if ours {
                Applied::Layout
            } else {
                Applied::Nothing
            };
        }
        let data = &params["data"];
        let Some(address) = params["terminal"].as_str().filter(|a| is_local(a)) else {
            return Applied::Nothing;
        };
        if matches!(kind, "created" | "restarted") {
            self.upsert(data);
            return Applied::Changed;
        }
        let key = address_key(address);
        if kind == "removed" {
            return if self.terminals.remove(&key).is_some() {
                Applied::Changed
            } else {
                Applied::Nothing
            };
        }
        let finder = self.finder.as_mut();
        let Some(record) = self.terminals.get_mut(&key) else {
            return Applied::Nothing;
        };
        match kind {
            "lost" => {
                take(record, data, ENDING);
                set(record, "pid", Value::Null);
                set(record, "foreground", Value::Null);
                unset(record, "agent_session");
            }
            "finished" => {
                take(record, data, ENDING);
                set(record, "state", json!("finished"));
                set(record, "foreground", Value::Null);
                unset(record, "agent_session");
            }
            "keep" => take(record, data, &["keep"]),
            "turn" => take(record, data, &["turn"]),
            "title" => take(record, data, &["title"]),
            "size" => take(record, data, &["cols", "rows"]),
            "labels" => {
                // A terminal that newly matches a filter comes whole (and is the
                // terminal the event names, or it is not to be believed).
                match data
                    .get("record")
                    .filter(|r| r["address"] == address && r["state"].is_string())
                {
                    Some(whole) => {
                        // The core knows nothing of the session: keep the one
                        // found (a throttled look would not find it again).
                        let found = record.get("agent_session").cloned();
                        *record = whole.clone();
                        if let Some(found) = found {
                            set(record, "agent_session", found);
                        }
                    }
                    None => take(record, data, &["labels"]),
                }
            }
            "status" => take(
                record,
                data,
                &["status", "records", "reported", "status_ms"],
            ),
            "foreground" => set(record, "foreground", data.clone()),
            _ => return Applied::Nothing,
        }
        // An agent opens another file when its session changes: look again
        // whenever the terminal's program, status or turn moves.
        if let (Some(finder), "foreground" | "status" | "turn" | "labels") = (finder, kind) {
            session::link(record, finder);
        }
        Applied::Changed
    }
}

/// What a terminal's status says.
#[derive(Clone, Debug, PartialEq)]
pub struct Derived {
    pub status: Status,
    pub agent: Option<String>,
    /// `state_labels`: the program's message, under the status it set.
    pub labels: BTreeMap<String, String>,
    /// The program's own name for what it does.
    pub title: Option<String>,
    /// For a finished terminal, a number that stays the same across reconnects
    /// (the review dedupe of the app needs one): when the status last changed.
    pub completion_ms: Option<i64>,
}

fn foreground_name(record: &Value) -> Option<&str> {
    record
        .pointer("/foreground/name")
        .and_then(Value::as_str)
        .filter(|n| !n.is_empty())
}

/// The words a status report says about itself, for the board's quiet line:
/// the message (`Failed: ` before an error's), else what kind of answer it
/// wants (`permission`, `question`, `auth`); a progress follows (`· 42%`).
fn describe(report: &Value) -> Option<String> {
    let word = report["state"].as_str()?;
    let said = |k: &str| report[k].as_str().filter(|s| !s.is_empty());
    let mut text = match (said("msg"), said("kind")) {
        (Some(msg), _) if word == "error" => format!("Failed: {msg}"),
        (Some(msg), _) => msg.to_string(),
        (None, Some(kind)) if word == "blocked" => kind.to_string(),
        _ => String::new(),
    };
    if let Some(p) = report["progress"]
        .as_u64()
        .filter(|_| matches!(word, "working" | "blocked"))
    {
        if !text.is_empty() {
            text.push_str(" \u{b7} ");
        }
        text.push_str(&format!("{}%", p.min(100)));
    }
    (!text.is_empty()).then_some(text)
}

/// What a child report (`build/test`, a tool or sub-agent the program runs)
/// is called: its own title, else the last part of its id.
fn child_name(id: &str, report: &Value) -> String {
    report["title"]
        .as_str()
        .filter(|t| !t.is_empty())
        .unwrap_or_else(|| id.rsplit('/').next().unwrap_or(id))
        .to_string()
}

/// Status, agent and labels of a terminal.
///
/// The root report gives the word: `blocked` is needs-you and `working` is
/// working. Any other word (`idle`, `done`) is *done* when the terminal's
/// `turn` is past the turn a person last looked at (`herdr.seen`, shared by
/// every client), else *idle*; without that label the word itself says. An
/// `error` needs the person, as the desktop app and the shared labels say
/// (`blocked` or `error`: needs you): the agent stopped, and the line says why
/// (`Failed: <message>`).
///
/// The core does not roll child reports up, so it is done here: a child that
/// is blocked makes the terminal blocked (a person's answer is waiting, whoever
/// asks), a child that is working makes it working, and the line names the
/// child (`test: run rm -rf dist?`). The strongest wins; the root on a tie.
#[must_use]
pub fn derive(record: &Value) -> Derived {
    let root = &record["status"];
    let turn = record["turn"].as_u64().unwrap_or(0);
    let seen = record
        .pointer("/labels/herdr.seen")
        .and_then(Value::as_str)
        .and_then(|s| s.parse::<u64>().ok());
    let root_status = match root["state"].as_str() {
        None => Status::Unknown,
        Some("blocked") => Status::Blocked,
        Some("working") => Status::Working,
        Some("error") => Status::Blocked,
        Some(w) => {
            if seen.map_or(w == "done", |s| turn > s) {
                Status::Done
            } else {
                Status::Idle
            }
        }
    };
    // (status, the report it came from, the child's name)
    let mut winner: (Status, &Value, Option<String>) = (root_status, root, None);
    for (id, child) in record["records"].as_object().into_iter().flatten() {
        let status = match child["state"].as_str() {
            Some("blocked") => Status::Blocked,
            Some("working") => Status::Working,
            Some("error") => Status::Blocked,
            _ => continue,
        };
        if status.pane_rank() > winner.0.pane_rank() {
            winner = (status, child, Some(child_name(id, child)));
        }
    }
    let (state, report, child) = winner;
    let agent = [root, report]
        .iter()
        .find_map(|r| r["app"].as_str().filter(|a| !a.is_empty()))
        .map(app_name)
        .or_else(|| {
            foreground_name(record)
                .filter(|n| AGENT_PROCESSES.contains(n))
                .map(str::to_string)
        });
    let mut labels = BTreeMap::new();
    if let Some(text) = describe(report) {
        let text = match child {
            Some(name) => format!("{name}: {text}"),
            None => text,
        };
        labels.insert(state.name().to_string(), text);
    }
    let completion_ms = (state == Status::Done)
        .then(|| {
            record["status_ms"]
                .as_i64()
                .or_else(|| i64::try_from(turn).ok())
        })
        .flatten();
    Derived {
        status: state,
        agent,
        labels,
        title: root["title"]
            .as_str()
            .filter(|t| !t.is_empty())
            .map(str::to_string),
        completion_ms,
    }
}

/// Whether the person pinned the terminal on any client (`herdr.pinned`, present and non-empty).
fn pinned(record: &Value) -> bool {
    record
        .pointer("/labels/herdr.pinned")
        .and_then(Value::as_str)
        .is_some_and(|p| !p.is_empty())
}

fn cwd_of(record: &Value) -> (Option<String>, Option<String>) {
    let text = |p: &str| {
        record
            .pointer(p)
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
            .map(str::to_string)
    };
    let fg = text("/foreground/cwd");
    let cwd = text("/cwd").or_else(|| fg.clone());
    (cwd, fg.or_else(|| text("/cwd")))
}

fn pane_view(space: &str, tab: &str, record: &Value) -> Option<PaneView> {
    let address = record["address"].as_str()?;
    let d = derive(record);
    let (cwd, fg_cwd) = cwd_of(record);
    let title = record["title"]
        .as_str()
        .filter(|t| !t.is_empty())
        .or_else(|| foreground_name(record))
        .unwrap_or("")
        .to_string();
    let mut j = Map::new();
    j.insert("pane_id".into(), json!(address));
    j.insert("terminal_id".into(), json!(address));
    j.insert("workspace_id".into(), json!(space));
    j.insert("tab_id".into(), json!(tab));
    j.insert("focused".into(), json!(false));
    j.insert("cwd".into(), json!(cwd));
    j.insert("foreground_cwd".into(), json!(fg_cwd));
    j.insert("agent".into(), json!(d.agent));
    j.insert("terminal_title".into(), json!(title));
    j.insert("terminal_title_stripped".into(), json!(title));
    j.insert("agent_status".into(), json!(d.status.name()));
    j.insert("label".into(), Value::Null);
    if pinned(record) {
        j.insert("pinned".into(), json!(true));
    }
    if let Some(session) = record.get("agent_session").filter(|s| s.is_object()) {
        j.insert("agent_session".into(), session.clone());
    }
    if let Some(t) = &d.title {
        j.insert("title".into(), json!(t));
    }
    if !d.labels.is_empty() {
        j.insert("state_labels".into(), json!(d.labels));
    }
    Some(PaneView {
        id: address.to_string(),
        workspace_id: space.to_string(),
        tab_id: tab.to_string(),
        json: Value::Object(j),
        status: d.status,
        agent: d.agent,
        labels: d.labels,
        title: d.title,
        completion_ms: d.completion_ms,
        exited: false,
        focused: false,
        bells: 0,
    })
}

// ---- layout ----

/// Every terminal a layout node shows, in the order the layout shows them.
fn terminals_of(node: &Value, out: &mut Vec<String>) {
    if let Some(t) = node.pointer("/content/terminal").and_then(Value::as_str) {
        out.push(t.to_string());
    }
    for key in ["children", "floating"] {
        for child in node[key].as_array().into_iter().flatten() {
            terminals_of(child, out);
        }
    }
}

fn text<'a>(v: &'a Value, key: &str) -> Option<&'a str> {
    v[key].as_str().filter(|s| !s.is_empty())
}

fn basename(path: &str) -> &str {
    path.trim_end_matches('/')
        .rsplit('/')
        .next()
        .unwrap_or(path)
}

struct TabAcc {
    id: String,
    name: Option<String>,
    /// (order in the layout, address): terminals the layout does not show come last.
    panes: Vec<(usize, String)>,
}

struct SpaceAcc {
    id: String,
    name: Option<String>,
    folder: Option<String>,
    tabs: Vec<TabAcc>,
}

/// Where the layout document puts each terminal: space, tab and position.
fn layout_places(layout: &Value) -> HashMap<String, (String, String, usize)> {
    let mut places = HashMap::new();
    let mut order = 0;
    for space in layout["spaces"].as_array().into_iter().flatten() {
        let (Some(sid), tabs) = (text(space, "id"), space["tabs"].as_array()) else {
            continue;
        };
        for tab in tabs.into_iter().flatten() {
            let Some(tid) = text(tab, "id") else { continue };
            let mut found = Vec::new();
            terminals_of(&tab["root"], &mut found);
            for t in found {
                places
                    .entry(t)
                    .or_insert((sid.to_string(), tid.to_string(), order));
                order += 1;
            }
        }
    }
    places
}

/// The tab a label-only terminal of `space` is in when no tab label says.
fn default_tab(space: &str) -> String {
    format!("{space}:tab")
}

/// The whole model as herdr would list it.
#[must_use]
pub fn render(model: &Model) -> View {
    let layout_places = layout_places(&model.layout);
    let mut spaces: Vec<SpaceAcc> = Vec::new();
    // The layout's spaces and tabs first, in its order, so the board follows the desktop's.
    for space in model.layout["spaces"].as_array().into_iter().flatten() {
        let Some(id) = text(space, "id") else {
            continue;
        };
        // An id names one space: a layout that says it twice means the first.
        if spaces.iter().any(|s| s.id == id) {
            continue;
        }
        let mut tab_ids = HashSet::new();
        spaces.push(SpaceAcc {
            id: id.to_string(),
            name: text(space, "name").map(str::to_string),
            folder: text(space, "folder").map(str::to_string),
            tabs: space["tabs"]
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(|t| {
                    let id = text(t, "id").filter(|id| tab_ids.insert(*id))?;
                    Some(TabAcc {
                        id: id.to_string(),
                        name: text(t, "name").map(str::to_string),
                        panes: Vec::new(),
                    })
                })
                .collect(),
        });
    }
    let records: HashMap<&str, &Value> = model
        .live()
        .filter_map(|t| Some((t["address"].as_str()?, t)))
        .collect();
    let label = |t: &Value, k: &str| {
        t.pointer(&format!("/labels/{k}"))
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
            .map(str::to_string)
    };
    // A terminal's own labels, else the layout's word, else its parent's place.
    let place_of = |address: &str| -> (String, String, usize) {
        let mut at = address;
        for _ in 0..32 {
            let Some(t) = records.get(at) else { break };
            if let Some(space) = label(t, "herdr.space") {
                let tab = label(t, "herdr.tab").unwrap_or_else(|| default_tab(&space));
                let order = layout_places.get(at).map_or(usize::MAX, |p| p.2);
                return (space, tab, order);
            }
            if let Some(p) = layout_places.get(at) {
                return p.clone();
            }
            match t["parent"].as_str() {
                Some(parent) if is_local(parent) => at = parent,
                _ => break,
            }
        }
        (OTHER_SPACE.to_string(), OTHER_TAB.to_string(), usize::MAX)
    };
    for t in model.live() {
        let Some(address) = t["address"].as_str() else {
            continue;
        };
        let (space, tab, order) = place_of(address);
        let si = match spaces.iter().position(|s| s.id == space) {
            Some(i) => i,
            None => {
                spaces.push(SpaceAcc {
                    id: space.clone(),
                    name: None,
                    folder: None,
                    tabs: Vec::new(),
                });
                spaces.len() - 1
            }
        };
        let tabs = &mut spaces[si].tabs;
        let ti = match tabs.iter().position(|x| x.id == tab) {
            Some(i) => i,
            None => {
                tabs.push(TabAcc {
                    id: tab,
                    name: None,
                    panes: Vec::new(),
                });
                tabs.len() - 1
            }
        };
        tabs[ti].panes.push((order, address.to_string()));
    }
    // The terminals that belong to no space come last, whatever the order they arrived in.
    if let Some(i) = spaces.iter().position(|s| s.id == OTHER_SPACE) {
        let other = spaces.remove(i);
        spaces.push(other);
    }
    let mut view = View::default();
    let mut number = 0;
    // A tab id names one tab on the board, whatever space the labels or the
    // layout put it in: the second to say an id is told apart by its space.
    let mut used_tab_ids: HashSet<String> = HashSet::new();
    for mut space in spaces {
        space.tabs.retain(|t| !t.panes.is_empty());
        if space.tabs.is_empty() {
            continue;
        }
        number += 1;
        let mut statuses = Vec::new();
        let mut pane_count = 0;
        let mut first_tab = None;
        let tab_count = space.tabs.len();
        let mut first_cwd = None;
        let mut tab_views = Vec::new();
        for (ti, mut tab) in space.tabs.into_iter().enumerate() {
            tab.panes.sort_by_key(|(order, a)| (*order, address_key(a)));
            let mut tab_key = tab.id.clone();
            if used_tab_ids.contains(&tab_key) {
                tab_key = format!("{}/{}", space.id, tab.id);
                while used_tab_ids.contains(&tab_key) {
                    tab_key.push('#');
                }
            }
            used_tab_ids.insert(tab_key.clone());
            let mut tab_statuses = Vec::new();
            let mut count = 0;
            for (_, address) in &tab.panes {
                let Some(pv) = records
                    .get(address.as_str())
                    .and_then(|r| pane_view(&space.id, &tab_key, r))
                else {
                    continue;
                };
                if first_cwd.is_none() {
                    first_cwd = pv.json["cwd"].as_str().map(str::to_string);
                }
                tab_statuses.push(pv.status);
                count += 1;
                view.panes.push(pv);
            }
            pane_count += count;
            let status = rollup(tab_statuses.iter());
            statuses.extend(tab_statuses);
            first_tab.get_or_insert_with(|| tab_key.clone());
            let label = if tab.id == OTHER_TAB {
                "terminals".to_string()
            } else {
                tab.name.unwrap_or_else(|| (ti + 1).to_string())
            };
            tab_views.push((
                tab_key.clone(),
                json!({"tab_id": tab_key, "workspace_id": space.id, "number": ti + 1, "label": label,
                       "focused": false, "pane_count": count, "agent_status": status.name()}),
            ));
        }
        let label = if space.id == OTHER_SPACE {
            "Other terminals".to_string()
        } else {
            space
                .name
                .or_else(|| space.folder.as_deref().map(|f| basename(f).to_string()))
                .or_else(|| first_cwd.as_deref().map(|f| basename(f).to_string()))
                .filter(|l| !l.is_empty())
                .unwrap_or_else(|| space.id.clone())
        };
        view.workspaces.push((
            space.id.clone(),
            json!({"workspace_id": space.id, "number": number, "label": label, "focused": false,
                   "pane_count": pane_count, "tab_count": tab_count,
                   "active_tab_id": first_tab, "agent_status": rollup(statuses.iter()).name()}),
        ));
        view.tabs.extend(tab_views);
    }
    view
}

#[cfg(test)]
mod tests {
    use super::*;

    fn term(address: &str, extra: &Value) -> Value {
        let mut t = json!({"address": address, "state": "live", "labels": {}, "turn": 0,
            "cwd": "/home/me/app", "title": "", "reported": false, "status": null});
        if let (Some(t), Some(e)) = (t.as_object_mut(), extra.as_object()) {
            for (k, v) in e {
                t.insert(k.clone(), v.clone());
            }
        }
        t
    }

    fn model(terminals: &[Value], layout: Value) -> Model {
        let mut m = Model::default();
        m.set_terminals(terminals);
        m.layout = layout;
        m
    }

    #[test]
    fn a_terminal_no_program_reports_on_is_unknown_not_idle() {
        let d = derive(&term("t1", &json!({})));
        assert_eq!(d.status, Status::Unknown);
        assert_eq!(d.agent, None);
    }

    #[test]
    fn blocked_and_working_are_the_programs_word() {
        let blocked = term(
            "t1",
            &json!({"status": {"state": "blocked", "app": "claude-code", "msg": "run rm -rf dist?"}}),
        );
        let d = derive(&blocked);
        assert_eq!(d.status, Status::Blocked);
        assert_eq!(d.agent.as_deref(), Some("claude"));
        assert_eq!(d.labels["blocked"], "run rm -rf dist?");
        let working = term("t2", &json!({"status": {"state": "working", "app": "omp"}}));
        assert_eq!(derive(&working).status, Status::Working);
    }

    #[test]
    fn a_stopped_agent_is_done_until_the_turn_it_ended_is_seen() {
        let idle = |turn: u64, seen: Option<&str>| {
            let labels = seen.map_or(json!({}), |s| json!({"herdr.seen": s}));
            derive(&term(
                "t1",
                &json!({"status": {"state": "idle", "app": "omp"}, "turn": turn, "labels": labels,
                    "status_ms": 1234}),
            ))
        };
        // Turn 3 ended; the person last looked at turn 2.
        let d = idle(3, Some("2"));
        assert_eq!(d.status, Status::Done);
        assert_eq!(d.completion_ms, Some(1234));
        assert_eq!(idle(3, Some("3")).status, Status::Idle);
        // No client shares a seen turn yet: the word decides, and idle is idle.
        assert_eq!(idle(3, None).status, Status::Idle);
        let done_word = term("t1", &json!({"status": {"state": "done"}, "turn": 1}));
        assert_eq!(derive(&done_word).status, Status::Done);
    }

    #[test]
    fn an_error_needs_the_person_and_says_why() {
        let d = derive(&term(
            "t1",
            &json!({"status": {"state": "error", "msg": "tool crashed"}, "labels": {"herdr.seen": "9"}}),
        ));
        assert_eq!(d.status, Status::Blocked);
        assert_eq!(d.labels["blocked"], "Failed: tool crashed");
        // A child's error is the same, and only a stronger word outranks it.
        let t = term(
            "t1",
            &json!({"status": {"state": "working"}, "records": {"a/lint": {"state": "error", "msg": "bad"}}}),
        );
        assert_eq!(derive(&t).labels["blocked"], "lint: Failed: bad");
    }

    #[test]
    fn a_blocked_child_makes_the_terminal_blocked_and_names_itself() {
        let t = term(
            "t1",
            &json!({"status": {"state": "working", "app": "claude-code"}, "reported": true,
                "records": {"build/test": {"state": "blocked", "msg": "run rm -rf dist?", "title": "test"},
                            "build/lint": {"state": "working"}}}),
        );
        let d = derive(&t);
        assert_eq!(d.status, Status::Blocked);
        assert_eq!(d.labels["blocked"], "test: run rm -rf dist?");
        assert_eq!(d.agent.as_deref(), Some("claude"));
        // A child with no title is named by the last part of its id.
        let t = term(
            "t1",
            &json!({"status": {"state": "idle", "app": "omp"}, "turn": 1, "labels": {"herdr.seen": "1"},
                "records": {"a/deploy": {"state": "working", "msg": "pushing"}}}),
        );
        let d = derive(&t);
        assert_eq!(
            (d.status, d.labels["working"].as_str()),
            (Status::Working, "deploy: pushing")
        );
        // Finished or idle children change nothing.
        let t = term(
            "t1",
            &json!({"status": {"state": "working"}, "records": {"x": {"state": "done"}, "y": {"state": "idle"}}}),
        );
        assert_eq!(derive(&t).status, Status::Working);
        // The root wins a tie, so its own message is not replaced by a child's.
        let t = term(
            "t1",
            &json!({"status": {"state": "blocked", "msg": "root asks"},
                "records": {"x": {"state": "blocked", "msg": "child asks"}}}),
        );
        assert_eq!(derive(&t).labels["blocked"], "root asks");
    }

    #[test]
    fn what_kind_of_answer_is_waited_for_and_how_far_along_it_is_are_said() {
        let blocked = |report: Value| derive(&term("t1", &json!({"status": report})));
        // The message says more than the kind does.
        assert_eq!(
            blocked(json!({"state": "blocked", "kind": "permission", "msg": "Write x"})).labels
                ["blocked"],
            "Write x"
        );
        assert_eq!(
            blocked(json!({"state": "blocked", "kind": "auth"})).labels["blocked"],
            "auth"
        );
        assert_eq!(
            blocked(json!({"state": "working", "msg": "building", "progress": 42})).labels
                ["working"],
            "building \u{b7} 42%"
        );
        assert_eq!(
            blocked(json!({"state": "working", "progress": 7})).labels["working"],
            "7%"
        );
        assert!(blocked(json!({"state": "working"})).labels.is_empty());
    }

    #[test]
    fn a_pinned_terminal_says_so_and_an_unpinned_one_does_not() {
        let pane = |labels: Value| {
            pane_view("sp", "tb", &term("t1", &json!({"labels": labels})))
                .expect("pane")
                .json
        };
        assert_eq!(pane(json!({"herdr.pinned": "1"}))["pinned"], true);
        assert!(pane(json!({"herdr.pinned": ""})).get("pinned").is_none());
        assert!(pane(json!({})).get("pinned").is_none());
    }

    #[test]
    fn the_foreground_names_an_agent_only_from_the_known_list() {
        let t = |name: &str| term("t1", &json!({"foreground": {"name": name, "cwd": "/srv"}}));
        assert_eq!(derive(&t("claude")).agent.as_deref(), Some("claude"));
        assert_eq!(derive(&t("vim")).agent, None);
    }

    #[test]
    fn labels_place_terminals_and_the_layout_names_and_orders_them() {
        let layout = json!({"spaces": [
            {"id": "spB", "name": "backend", "folder": "/srv/b", "tabs": [
                {"id": "tb1", "name": "", "root": {"type": "row", "children": [
                    {"type": "block", "content": {"terminal": "t3"}},
                    {"type": "block", "content": {"terminal": "t1"}}]}}]},
            {"id": "spA", "name": "", "folder": "/home/me/api", "tabs": [
                {"id": "tb2", "name": "logs", "root": {"type": "block", "content": {"terminal": "t2"}}}]}]});
        let labelled = |sp: &str, tb: &str| json!({"labels": {"herdr.space": sp, "herdr.tab": tb}});
        let m = model(
            &[
                term("t1", &labelled("spB", "tb1")),
                term("t2", &labelled("spA", "tb2")),
                term("t3", &labelled("spB", "tb1")),
            ],
            layout,
        );
        let v = render(&m);
        let ws: Vec<(&str, &str)> = v
            .workspaces
            .iter()
            .map(|(id, j)| (id.as_str(), j["label"].as_str().unwrap_or("")))
            .collect();
        // Layout order; a space with no name takes its folder's.
        assert_eq!(ws, [("spB", "backend"), ("spA", "api")]);
        // Inside a tab the layout's order wins over the address order.
        let panes: Vec<&str> = v
            .panes
            .iter()
            .filter(|p| p.tab_id == "tb1")
            .map(|p| p.id.as_str())
            .collect();
        assert_eq!(panes, ["t3", "t1"]);
        assert_eq!(v.tabs[0].1["label"], "1");
        assert_eq!(v.tabs[1].1["label"], "logs");
    }

    #[test]
    fn a_workers_place_is_its_parents_and_a_stray_goes_to_the_other_workspace() {
        let m = model(
            &[
                term(
                    "t1",
                    &json!({"labels": {"herdr.space": "sp1", "herdr.tab": "tb1"}}),
                ),
                term("t1b", &json!({"parent": "t1"})),
                term("t9", &json!({})),
                term("t10", &json!({"state": "finished"})),
            ],
            Value::Null,
        );
        let v = render(&m);
        let place = |id: &str| {
            v.panes
                .iter()
                .find(|p| p.id == id)
                .map(|p| (p.workspace_id.clone(), p.tab_id.clone()))
        };
        assert_eq!(place("t1b"), Some(("sp1".into(), "tb1".into())));
        assert_eq!(place("t9"), Some((OTHER_SPACE.into(), OTHER_TAB.into())));
        // Finished terminals are not on the board.
        assert_eq!(place("t10"), None);
        // The stray workspace is last.
        assert_eq!(v.workspaces[1].0, OTHER_SPACE);
        assert_eq!(v.workspaces[1].1["label"], "Other terminals");
    }

    #[test]
    fn other_machines_terminals_are_not_ours() {
        let mut m = Model::default();
        m.upsert(&term("box/t3", &json!({})));
        assert_eq!(m.live().count(), 0);
    }

    #[test]
    fn an_omp_terminal_reaches_the_board_with_its_session_log_like_herdrs() {
        let log = "/home/me/.omp/agent/sessions/--work--/2026-12-13T10-02-27-631Z_01a2.jsonl";
        let procfs = tempfile::tempdir().expect("tempdir");
        let fd = procfs.path().join("42/fd");
        std::fs::create_dir_all(&fd).expect("fd dir");
        std::os::unix::fs::symlink(log, fd.join("9")).expect("symlink");
        let mut m = Model {
            finder: Some(session::Finder::Procfs(procfs.path().to_path_buf())),
            ..Model::default()
        };
        m.upsert(&term("t1", &json!({})));
        let session = |m: &Model| render(m).panes[0].json["agent_session"].clone();
        assert_eq!(session(&m), Value::Null);
        let omp = json!({"pid": 42, "name": "omp", "argv": ["omp"], "cwd": "/work"});
        m.apply(&json!({"type": "foreground", "terminal": "t1", "data": omp}));
        assert_eq!(
            session(&m),
            json!({"source": "herdr-mobile", "agent": "omp", "kind": "path", "value": log})
        );
        let shell = json!({"pid": 42, "name": "bash", "argv": ["bash"]});
        m.apply(&json!({"type": "foreground", "terminal": "t1", "data": shell}));
        assert_eq!(session(&m), Value::Null);
    }

    #[test]
    fn a_session_survives_a_whole_record_but_not_the_terminal_being_lost_or_finished() {
        let log = "/home/me/.omp/agent/sessions/--work--/2026-12-13T10-02-27-631Z_01a2.jsonl";
        let procfs = tempfile::tempdir().expect("tempdir");
        let fd = procfs.path().join("42/fd");
        std::fs::create_dir_all(&fd).expect("fd dir");
        std::os::unix::fs::symlink(log, fd.join("9")).expect("symlink");
        let omp = json!({"pid": 42, "name": "omp", "argv": ["omp"]});
        let session = |m: &Model| {
            render(m)
                .panes
                .first()
                .map_or(Value::Null, |p| p.json["agent_session"]["value"].clone())
        };
        for ending in ["lost", "finished"] {
            let mut m = Model::default();
            m.upsert(&term("t1", &json!({"foreground": omp})));
            // Found once; a core that cannot be asked again (`Lsof` within its
            // pause) must not lose it when the core sends the whole record.
            m.finder = Some(session::Finder::Procfs(procfs.path().to_path_buf()));
            m.apply(&json!({"type": "foreground", "terminal": "t1", "data": omp}));
            assert_eq!(session(&m), json!(log));
            m.finder = Some(session::Finder::Procfs("/nonexistent".into()));
            let whole = term(
                "t1",
                &json!({"foreground": omp, "labels": {"herdr.pinned": "1"}}),
            );
            m.apply(&json!({"type": "labels", "terminal": "t1", "data": {"record": whole}}));
            assert_eq!(session(&m), json!(log), "{ending}");
            m.apply(&json!({"type": ending, "terminal": "t1", "data": {}}));
            assert_eq!(session(&m), Value::Null, "{ending}");
        }
    }

    #[test]
    fn events_keep_the_model_current() {
        let mut m = model(
            &[term("t2", &json!({})), term("t10", &json!({}))],
            Value::Null,
        );
        let ev = |kind: &str, terminal: &str, data: Value| json!({"seq": 1, "type": kind, "terminal": terminal, "data": data});
        assert_eq!(
            m.apply(&ev(
                "status",
                "t2",
                json!({"status": {"state": "working", "app": "omp"}, "records": {}, "reported": true, "status_ms": 5})
            )),
            Applied::Changed
        );
        assert_eq!(
            derive(m.terminal("t2").expect("t2")).status,
            Status::Working
        );
        m.apply(&ev("title", "t2", json!({"title": "building"})));
        assert_eq!(m.terminal("t2").expect("t2")["title"], "building");
        m.apply(&ev(
            "foreground",
            "t2",
            json!({"name": "claude", "cwd": "/x", "pid": 1, "argv": []}),
        ));
        assert_eq!(
            m.terminal("t2").expect("t2")["foreground"]["name"],
            "claude"
        );
        m.apply(&ev(
            "finished",
            "t2",
            json!({"reason": "exited", "exit_code": 0, "signal": null, "finished_ms": 9}),
        ));
        assert!(m.terminal("t2").is_none());
        m.apply(&ev("removed", "t10", json!({})));
        assert_eq!(m.live().count(), 0);
        m.apply(&ev("created", "t11", term("t11", &json!({}))));
        assert!(m.terminal("t11").is_some());
        // The layout changed; another machine's did not.
        assert_eq!(
            m.apply(&json!({"seq": 2, "type": "doc", "data": {"name": "herdr-app", "version": 2}})),
            Applied::Layout
        );
        assert_eq!(
            m.apply(&json!({"seq": 3, "type": "doc", "machine": "box", "data": {"name": "herdr-app", "version": 2}})),
            Applied::Nothing
        );
    }

    #[test]
    fn a_listing_taken_earlier_does_not_undo_what_events_said_since() {
        let mut m = model(
            &[term("t1", &json!({})), term("t2", &json!({}))],
            Value::Null,
        );
        // An event says t1 is blocked; a listing the core made just before it does not.
        m.apply(&json!({"type": "status", "terminal": "t1",
            "data": {"status": {"state": "blocked"}, "records": {}, "reported": true, "status_ms": 5}}));
        m.reconcile(&[term("t1", &json!({})), term("t3", &json!({}))]);
        assert_eq!(
            derive(m.terminal("t1").expect("t1")).status,
            Status::Blocked
        );
        assert!(m.terminal("t2").is_none(), "gone from the listing");
        assert!(m.terminal("t3").is_some(), "new in the listing");
        // The same for a terminal just started and one whose labels were just written.
        m.insert_new(&term("t1", &json!({"status": null})));
        assert_eq!(
            derive(m.terminal("t1").expect("t1")).status,
            Status::Blocked
        );
        m.set_labels("t1", &json!({"herdr.seen": "4"}));
        let t1 = m.terminal("t1").expect("t1");
        assert_eq!(t1["labels"]["herdr.seen"], "4");
        assert_eq!(derive(t1).status, Status::Blocked);
    }

    #[test]
    fn a_turn_ends_without_ending_the_terminal() {
        // The turn event's `state` is the word the turn ended on, not the terminal's own.
        let mut m = model(&[term("t1", &json!({"turn": 1}))], Value::Null);
        m.apply(&json!({"type": "turn", "terminal": "t1", "data": {"turn": 2, "state": "idle"}}));
        let t = m.terminal("t1").expect("still live");
        assert_eq!(
            (t["turn"].clone(), t["state"].clone()),
            (json!(2), json!("live"))
        );
    }

    #[test]
    fn addresses_sort_by_number_not_text() {
        assert!(address_key("t2") < address_key("t10"));
        assert!(address_key("t1") < address_key("t1b"));
        assert!(address_key("t1b") < address_key("t2"));
    }

    // ---- fuzz ----

    use crate::backend::testrng::Rng;
    use std::collections::HashSet;

    const WORDS: &[&str] = &[
        "idle", "working", "done", "blocked", "error", "clear", "", "WORKING", "\u{0}", "x y",
    ];
    const IDS: &[&str] = &[
        "spA",
        "spB",
        "tbA",
        "tbB",
        "tbC",
        "hc:other",
        "hc:other:tab",
        "",
        "a/b",
        "\u{1f600}",
        "spA:tab",
    ];

    fn maybe_garbage(rng: &mut Rng, good: Value) -> Value {
        if !rng.chance(12) {
            return good;
        }
        rng.pick(&[
            Value::Null,
            json!(7),
            json!(-1.5),
            json!([1, "a"]),
            json!({"x": []}),
            json!(true),
            json!(u64::MAX),
            json!("t1"),
        ])
        .clone()
    }

    /// `good`, or now and then something of the wrong type. The value is made
    /// first, so it can use the generator itself.
    macro_rules! mg {
        ($rng:expr, $good:expr $(,)?) => {{
            let good = $good;
            maybe_garbage($rng, good)
        }};
    }

    fn address(rng: &mut Rng) -> String {
        match rng.below(12) {
            0 => format!("box/t{}", rng.below(5)),
            1 => String::new(),
            2 => format!("t{}b", rng.below(5)),
            3 => "t99999999999999999999".to_string(),
            _ => format!("t{}", rng.below(6)),
        }
    }

    fn record(rng: &mut Rng, addr: &str) -> Value {
        let mut labels = Map::new();
        if rng.chance(2) {
            labels.insert("herdr.space".into(), json!(rng.pick(IDS)));
        }
        if rng.chance(2) {
            labels.insert("herdr.tab".into(), json!(rng.pick(IDS)));
        }
        if rng.chance(4) {
            labels.insert("herdr.seen".into(), json!(rng.below(5).to_string()));
        }
        if rng.chance(5) {
            labels.insert("herdr.pinned".into(), json!(rng.pick(&["", "1"])));
        }
        let mut t = json!({
            "address": addr,
            "state": mg!(rng, json!(rng.pick(&["live", "live", "live", "finished", "weird"]))),
            "labels": mg!(rng, Value::Object(labels)),
            "turn": mg!(rng, json!(rng.below(6))),
            "cwd": mg!(rng, json!(rng.pick(&["/a/b", "/", "", "rel"]))),
            "title": mg!(rng, json!(rng.pick(&["", "t", "\u{1b}[31mred"]))),
            "parent": mg!(rng, if rng.chance(3) { json!(address(rng)) } else { Value::Null }),
            "foreground": mg!(rng, json!({"name": rng.pick(&["omp", "zsh", ""]), "cwd": "/x", "argv": []})),
            "status": mg!(rng, if rng.chance(2) {
                json!({"state": rng.pick(WORDS), "app": rng.pick(&["omp", "claude-code", ""]),
                    "msg": rng.pick(&["", "m", "line\nbreak"]), "kind": rng.pick(&["permission", ""]),
                    "progress": mg!(rng, json!(rng.below(400))), "title": ""})
            } else { Value::Null }),
            "records": mg!(rng, if rng.chance(3) {
                json!({"a/b": {"state": rng.pick(WORDS), "msg": "c"}, "x": mg!(rng, json!({"state": "blocked"}))})
            } else { json!({}) }),
            "status_ms": mg!(rng, json!(rng.below(100))),
            "cols": 80, "rows": 24,
        });
        if rng.chance(10) {
            t.as_object_mut().map(|o| o.remove("labels"));
        }
        t
    }

    fn layout(rng: &mut Rng) -> Value {
        if rng.chance(5) {
            return mg!(rng, Value::Null);
        }
        let spaces: Vec<Value> = (0..rng.below(4))
            .map(|_| {
                let tabs: Vec<Value> = (0..rng.below(3))
                    .map(|_| {
                        let blocks: Vec<Value> = (0..rng.below(4))
                            .map(|_| json!({"type": "block", "content": {"terminal": address(rng)}}))
                            .collect();
                        mg!(
                            rng,
                            json!({"id": rng.pick(IDS), "name": rng.pick(&["", "n"]),
                                "root": {"type": "row", "children": blocks}}),
                        )
                    })
                    .collect();
                mg!(
                    rng,
                    json!({"id": rng.pick(IDS), "name": rng.pick(&["", "api"]), "folder": rng.pick(&["", "/home/me/app/", "/"]),
                        "tabs": tabs}),
                )
            })
            .collect();
        mg!(rng, json!({"spaces": spaces}))
    }

    fn event(rng: &mut Rng) -> Value {
        let kind = *rng.pick(&[
            "created",
            "restarted",
            "removed",
            "finished",
            "lost",
            "status",
            "turn",
            "title",
            "labels",
            "size",
            "keep",
            "foreground",
            "doc",
            "nonsense",
            "",
        ]);
        let addr = address(rng);
        let data = match kind {
            "created" | "restarted" => record(rng, &addr),
            "labels" => {
                let r = record(rng, &addr);
                if rng.chance(3) {
                    json!({"labels": r["labels"].clone(), "record": r})
                } else {
                    json!({"labels": r["labels"].clone()})
                }
            }
            "status" => json!({"status": record(rng, &addr)["status"].clone(),
                "records": record(rng, &addr)["records"].clone(), "reported": true, "status_ms": 3}),
            "doc" => json!({"name": rng.pick(&["herdr-app", "other"]), "version": 2}),
            _ => mg!(
                rng,
                json!({"title": "x", "turn": 2, "state": "idle", "cols": 5, "rows": 5,
                "reason": "exited", "keep": true, "name": "omp", "cwd": "/z", "pid": 1, "argv": []}),
            ),
        };
        let mut params = json!({"seq": 1, "type": kind, "data": data});
        if kind != "doc" || rng.chance(2) {
            params["terminal"] = mg!(rng, json!(addr));
        }
        if kind == "doc" && rng.chance(3) {
            params["machine"] = json!("box");
        }
        mg!(rng, params)
    }

    /// What every view must hold, whatever the core and the layout said.
    fn check_view(model: &Model, seed: u64, step: usize) {
        let v = render(model);
        let at = format!("seed {seed} step {step}");
        let live: HashSet<String> = model
            .live()
            .filter_map(|t| t["address"].as_str().map(str::to_string))
            .collect();
        // Every live local terminal is one pane, and nothing else is.
        let mut seen = HashSet::new();
        for p in &v.panes {
            assert!(seen.insert(p.id.clone()), "{at}: pane {} twice", p.id);
            assert!(live.contains(&p.id), "{at}: pane {} is not live", p.id);
        }
        assert_eq!(seen, live, "{at}: panes and live terminals differ");
        // Ids name one thing each.
        let ws: Vec<&str> = v.workspaces.iter().map(|(id, _)| id.as_str()).collect();
        let tabs: Vec<&str> = v.tabs.iter().map(|(id, _)| id.as_str()).collect();
        assert_eq!(
            ws.iter().collect::<HashSet<_>>().len(),
            ws.len(),
            "{at}: workspace ids {ws:?}"
        );
        assert_eq!(
            tabs.iter().collect::<HashSet<_>>().len(),
            tabs.len(),
            "{at}: tab ids {tabs:?}"
        );
        // Every pane is in a tab that is in its workspace; the counts add up.
        for p in &v.panes {
            let tab = v.tabs.iter().find(|(id, _)| *id == p.tab_id);
            let tab = tab.unwrap_or_else(|| panic!("{at}: pane {} has no tab {}", p.id, p.tab_id));
            assert_eq!(tab.1["workspace_id"], json!(p.workspace_id), "{at}");
            assert!(ws.contains(&p.workspace_id.as_str()), "{at}");
        }
        for (id, j) in &v.tabs {
            let n = v.panes.iter().filter(|p| p.tab_id == *id).count();
            assert!(n > 0, "{at}: empty tab {id}");
            assert_eq!(j["pane_count"], json!(n), "{at}: tab {id}");
        }
        for (i, (id, j)) in v.workspaces.iter().enumerate() {
            let n = v.panes.iter().filter(|p| p.workspace_id == *id).count();
            let t = v
                .tabs
                .iter()
                .filter(|(_, t)| t["workspace_id"] == json!(id))
                .count();
            assert_eq!(
                (j["pane_count"].clone(), j["tab_count"].clone()),
                (json!(n), json!(t)),
                "{at}"
            );
            assert_eq!(j["number"], json!(i + 1), "{at}");
            assert!(
                j["label"].as_str().is_some_and(|l| !l.is_empty()),
                "{at}: unnamed workspace {id}"
            );
            assert!(
                v.tabs
                    .iter()
                    .any(|(tid, _)| j["active_tab_id"] == json!(tid)),
                "{at}"
            );
        }
        // A pane's status is one of the app's words and agrees with its row.
        for p in &v.panes {
            assert_eq!(p.json["agent_status"], json!(p.status.name()), "{at}");
        }
    }

    #[test]
    fn fuzz_whatever_the_core_says_the_view_is_consistent() {
        for seed in 0..600u64 {
            let mut rng = Rng::new(seed);
            let mut m = Model::default();
            let terminals: Vec<Value> = (0..rng.below(7))
                .map(|_| {
                    let a = address(&mut rng);
                    record(&mut rng, &a)
                })
                .collect();
            m.set_terminals(&terminals);
            m.layout = layout(&mut rng);
            check_view(&m, seed, 0);
            for step in 1..=40 {
                if rng.chance(8) {
                    m.layout = layout(&mut rng);
                } else {
                    let _ = m.apply(&event(&mut rng));
                }
                check_view(&m, seed, step);
            }
        }
    }

    #[test]
    fn fuzz_derive_never_panics_and_says_what_it_derived() {
        for seed in 0..3000u64 {
            let mut rng = Rng::new(seed);
            let a = address(&mut rng);
            let r = record(&mut rng, &a);
            let d = derive(&r);
            for (k, v) in &d.labels {
                assert_eq!(k, d.status.name(), "seed {seed}");
                assert!(!v.is_empty(), "seed {seed}");
            }
            if d.status != Status::Done {
                assert_eq!(d.completion_ms, None, "seed {seed}");
            }
        }
    }

    /// The core's own bookkeeping, in the spec's words, for the events it would send.
    #[test]
    fn fuzz_events_applied_one_by_one_equal_the_snapshot_taken_after_them() {
        for seed in 0..300u64 {
            let mut rng = Rng::new(seed);
            let mut core: Vec<Value> = Vec::new();
            let mut m = Model::default();
            for step in 0..60 {
                let n = core.len();
                let pick = (n > 0).then(|| rng.below(n));
                let ev = match (rng.below(9), pick) {
                    (0, _) | (_, None) => {
                        let addr = format!("t{}", step + 1);
                        let mut r = record(&mut rng, &addr);
                        r["state"] = json!("live");
                        core.push(r.clone());
                        Some(json!({"type": "created", "terminal": addr, "data": r}))
                    }
                    (1, Some(i)) => {
                        let a = core[i]["address"].clone();
                        core.remove(i);
                        Some(json!({"type": "removed", "terminal": a, "data": {}}))
                    }
                    (2, Some(i)) => {
                        let st = json!({"state": rng.pick(WORDS), "app": "omp"});
                        core[i]["status"] = st.clone();
                        core[i]["reported"] = json!(true);
                        core[i]["status_ms"] = json!(step);
                        let a = core[i]["address"].clone();
                        Some(
                            json!({"type": "status", "terminal": a, "data": {"status": st, "records": core[i]["records"].clone(),
                            "reported": true, "status_ms": step}}),
                        )
                    }
                    (3, Some(i)) => {
                        let labels = json!({"herdr.space": rng.pick(IDS), "herdr.seen": rng.below(4).to_string()});
                        core[i]["labels"] = labels.clone();
                        let a = core[i]["address"].clone();
                        Some(json!({"type": "labels", "terminal": a, "data": {"labels": labels}}))
                    }
                    (4, Some(i)) => {
                        core[i]["title"] = json!(format!("title {step}"));
                        let a = core[i]["address"].clone();
                        Some(
                            json!({"type": "title", "terminal": a, "data": {"title": format!("title {step}")}}),
                        )
                    }
                    (5, Some(i)) => {
                        let fg =
                            json!({"name": "claude", "cwd": "/q", "pid": 3, "argv": ["claude"]});
                        core[i]["foreground"] = fg.clone();
                        let a = core[i]["address"].clone();
                        Some(json!({"type": "foreground", "terminal": a, "data": fg}))
                    }
                    (6, Some(i)) => {
                        core[i]["turn"] = json!(step);
                        let a = core[i]["address"].clone();
                        Some(
                            json!({"type": "turn", "terminal": a, "data": {"turn": step, "state": "idle"}}),
                        )
                    }
                    (7, Some(i)) => {
                        // The core says a terminal finished, and its status is cleared first.
                        let a = core[i]["address"].clone();
                        core[i]["state"] = json!("finished");
                        core[i]["foreground"] = Value::Null;
                        Some(
                            json!({"type": "finished", "terminal": a, "data": {"reason": "exited", "exit_code": 0,
                            "signal": null, "finished_ms": step}}),
                        )
                    }
                    (_, Some(i)) => {
                        let mut r = core[i].clone();
                        r["pid"] = json!(step);
                        core[i] = r.clone();
                        let a = r["address"].clone();
                        Some(json!({"type": "restarted", "terminal": a, "data": r}))
                    }
                };
                let last = format!("{ev:?}");
                if let Some(ev) = ev {
                    let _ = m.apply(&ev);
                }
                let mut fresh = Model::default();
                fresh.set_terminals(&core);
                m.layout = Value::Null;
                let (a, b) = (render(&m), render(&fresh));
                let flat = |v: &View| {
                    json!({"w": v.workspaces.iter().map(|x| x.1.clone()).collect::<Vec<_>>(),
                        "t": v.tabs.iter().map(|x| x.1.clone()).collect::<Vec<_>>(),
                        "p": v.panes.iter().map(|p| p.json.clone()).collect::<Vec<_>>()})
                };
                assert_eq!(flat(&a), flat(&b), "seed {seed} step {step}: {last}");
            }
        }
    }
}
