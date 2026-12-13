//! rex's world in herdr's words. The app speaks herdr's vocabulary
//! (`session.snapshot`, `pane_updated`, ...), so the rex backend renders its
//! model as herdr would have, and everything after this file is unchanged
//! app code. Pure: a [`Model`] in, JSON and events out.
//!
//! Mapping: workspace = rex session, tab = window, pane = terminal block.
//! Status comes from the program's own OSC 7501 records, never from the screen.

use super::model::{Model, Pane, Record};
use crate::backend::feed::{app_name, rollup, PaneView, Status, View, AGENT_PROCESSES};
use serde_json::{json, Map, Value};
use std::collections::BTreeMap;

/// `2026-12-04T22:19:17.536650483+07:00` as Unix milliseconds.
#[must_use]
pub fn parse_rfc3339_ms(s: &str) -> Option<i64> {
    let b = s.as_bytes();
    let num = |from: usize, len: usize| -> Option<i64> {
        std::str::from_utf8(b.get(from..from + len)?)
            .ok()?
            .parse()
            .ok()
    };
    if b.len() < 20 || b[4] != b'-' || b[7] != b'-' || !matches!(b[10], b'T' | b't' | b' ') {
        return None;
    }
    let (y, m, d) = (num(0, 4)?, num(5, 2)?, num(8, 2)?);
    let (hh, mm, ss) = (num(11, 2)?, num(14, 2)?, num(17, 2)?);
    let mut i = 19;
    let mut millis = 0;
    if b.get(i) == Some(&b'.') {
        let digits: String = s[i + 1..]
            .chars()
            .take_while(char::is_ascii_digit)
            .collect();
        let padded = format!("{digits:0<3}");
        millis = padded[..3].parse::<i64>().ok()?;
        i += 1 + digits.len();
    }
    let offset = match b.get(i)? {
        b'Z' | b'z' => 0,
        sign @ (b'+' | b'-') => {
            let (oh, om) = (num(i + 1, 2)?, num(i + 4, 2)?);
            let secs = oh * 3600 + om * 60;
            if *sign == b'+' {
                secs
            } else {
                -secs
            }
        }
        _ => return None,
    };
    // Days from civil (Howard Hinnant).
    let y = if m <= 2 { y - 1 } else { y };
    let era = y.div_euclid(400);
    let yoe = y - era * 400;
    let doy = (153 * (if m > 2 { m - 3 } else { m + 9 }) + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    let days = era * 146_097 + doe - 719_468;
    Some(((days * 86_400 + hh * 3600 + mm * 60 + ss - offset) * 1000) + millis)
}

/// What a pane's records say.
#[derive(Clone, Debug, PartialEq)]
pub struct Derived {
    pub status: Status,
    pub agent: Option<String>,
    /// `state_labels`: the winning record's word, under the status it set.
    pub labels: BTreeMap<String, String>,
    /// The root record's `title`: the program's own name for what it does.
    pub title: Option<String>,
    /// Set for a finished pane: when the newest finished record arrived. Stable
    /// across reconnects, which the app's review dedupe needs.
    pub completion_ms: Option<i64>,
}

/// The newest by time, compared as times: rex's RFC 3339 trims trailing zeros,
/// so as text `...44.12Z` would sort after `...44.123Z`.
fn newest<'a>(records: impl Iterator<Item = &'a Record>) -> Option<&'a Record> {
    let at = |r: &Record| r.updated_at.as_deref().and_then(parse_rfc3339_ms);
    records.max_by(|a, b| (at(a), &a.id).cmp(&(at(b), &b.id)))
}

fn foreground_name(p: &Pane) -> Option<&str> {
    p.foreground.as_ref()?.get("name")?.as_str()
}

/// Status, agent and labels of a pane from its records.
#[must_use]
pub fn derive(p: &Pane) -> Derived {
    let status = p
        .records
        .iter()
        .map(|r| Status::of_record(&r.state))
        .max_by_key(|s| s.pane_rank())
        .unwrap_or(Status::Unknown);
    let winner = (status != Status::Unknown)
        .then(|| {
            newest(
                p.records
                    .iter()
                    .filter(|r| Status::of_record(&r.state) == status),
            )
        })
        .flatten();
    let root = p.records.iter().find(|r| r.id.is_empty());
    let record_agent = winner
        .and_then(|r| r.effective_app.as_deref().or(r.app.as_deref()))
        .or_else(|| root.and_then(|r| r.effective_app.as_deref().or(r.app.as_deref())))
        .map(app_name);
    let agent = record_agent.or_else(|| {
        foreground_name(p)
            .filter(|n| AGENT_PROCESSES.contains(n))
            .map(str::to_string)
    });
    let mut labels = BTreeMap::new();
    if let Some(w) = winner {
        if let Some(msg) = &w.msg {
            let mut text = String::new();
            if w.state == "error" {
                text.push_str("Failed: ");
            }
            if !w.id.is_empty() {
                let name = w
                    .title
                    .clone()
                    .unwrap_or_else(|| w.id.rsplit('/').next().unwrap_or("").to_string());
                text.push_str(&name);
                text.push_str(": ");
            }
            text.push_str(msg);
            labels.insert(status.name().to_string(), text);
        }
    }
    let completion_ms = (status == Status::Done)
        .then(|| {
            winner
                .and_then(|w| w.updated_at.as_deref())
                .and_then(parse_rfc3339_ms)
        })
        .flatten();
    Derived {
        status,
        agent,
        labels,
        title: root.and_then(|r| r.title.clone()),
        completion_ms,
    }
}

/// A block label herdr would show as no name: rex's own default.
fn default_label(label: &str) -> bool {
    label.is_empty()
        || label == "shell"
        || label
            .strip_prefix("Block ")
            .is_some_and(|h| h.len() == 8 && h.bytes().all(|b| b.is_ascii_hexdigit()))
}

fn cwd_of(p: &Pane) -> (Option<String>, Option<String>) {
    let fg = p
        .foreground
        .as_ref()
        .and_then(|f| f.get("cwd"))
        .and_then(Value::as_str)
        .map(str::to_string);
    let cwd = p.pwd.clone().or_else(|| fg.clone());
    (cwd, fg.or_else(|| p.pwd.clone()))
}

fn pane_view(session: &str, window: &str, focused: bool, p: &Pane) -> PaneView {
    let d = derive(p);
    let (cwd, fg_cwd) = cwd_of(p);
    let title = if p.title.is_empty() {
        foreground_name(p).unwrap_or("").to_string()
    } else {
        p.title.clone()
    };
    let mut j = Map::new();
    j.insert("pane_id".into(), json!(p.block_id));
    j.insert("terminal_id".into(), json!(p.block_id));
    j.insert("workspace_id".into(), json!(session));
    j.insert("tab_id".into(), json!(window));
    j.insert("focused".into(), json!(focused));
    j.insert("cwd".into(), json!(cwd));
    j.insert("foreground_cwd".into(), json!(fg_cwd));
    j.insert("agent".into(), json!(d.agent));
    j.insert("terminal_title".into(), json!(title));
    j.insert("terminal_title_stripped".into(), json!(title));
    j.insert("agent_status".into(), json!(d.status.name()));
    j.insert(
        "label".into(),
        if default_label(&p.label) {
            Value::Null
        } else {
            json!(p.label)
        },
    );
    if let Some(t) = &d.title {
        j.insert("title".into(), json!(t));
    }
    if !d.labels.is_empty() {
        j.insert("state_labels".into(), json!(d.labels));
    }
    PaneView {
        id: p.block_id.clone(),
        workspace_id: session.to_string(),
        tab_id: window.to_string(),
        json: Value::Object(j),
        status: d.status,
        agent: d.agent,
        labels: d.labels,
        title: d.title,
        completion_ms: d.completion_ms,
        exited: p.exit_code.is_some(),
        focused,
        bells: p.bells,
    }
}

/// The whole model as herdr would list it.
#[must_use]
pub fn render(model: &Model) -> View {
    let mut view = View::default();
    for (si, s) in model.sessions.iter().enumerate() {
        let mut session_statuses = Vec::new();
        let mut session_panes = 0;
        for (wi, w) in s.windows.iter().enumerate() {
            let active = s.active_window.as_deref() == Some(w.id.as_str());
            let mut statuses = Vec::new();
            let mut count = 0;
            for bid in &w.blocks {
                let Some(p) = model.panes.get(bid).filter(|p| p.loaded) else {
                    continue;
                };
                let focused = active && w.focused_block.as_deref() == Some(bid.as_str());
                let pv = pane_view(&s.id, &w.id, focused, p);
                statuses.push(pv.status);
                count += 1;
                view.panes.push(pv);
            }
            session_panes += count;
            let status = rollup(statuses.iter());
            session_statuses.extend(statuses);
            view.tabs.push((
                w.id.clone(),
                json!({"tab_id": w.id, "workspace_id": s.id, "number": wi + 1, "label": w.label,
                       "focused": active, "pane_count": count, "agent_status": status.name()}),
            ));
        }
        view.workspaces.push((
            s.id.clone(),
            json!({"workspace_id": s.id, "number": si + 1, "label": s.label, "focused": false,
                   "pane_count": session_panes, "tab_count": s.windows.len(),
                   "active_tab_id": s.active_window, "agent_status": rollup(session_statuses.iter()).name()}),
        ));
    }
    view
}

#[cfg(test)]
mod tests {
    use super::*;

    fn rec(id: &str, state: &str, msg: &str) -> Record {
        Record {
            id: id.into(),
            state: state.into(),
            msg: (!msg.is_empty()).then(|| msg.into()),
            effective_app: Some("claude-code".into()),
            ..Record::default()
        }
    }

    fn pane(records: Vec<Record>) -> Pane {
        Pane {
            block_id: "block:a".into(),
            records,
            loaded: true,
            ..Pane::default()
        }
    }

    #[test]
    fn a_blocked_child_makes_the_parent_blocked_and_names_itself() {
        let d = derive(&pane(vec![
            rec("", "working", ""),
            Record {
                title: Some("test".into()),
                ..rec("build/test", "blocked", "run rm -rf dist?")
            },
        ]));
        assert_eq!(d.status, Status::Blocked);
        assert_eq!(d.labels["blocked"], "test: run rm -rf dist?");
        assert_eq!(d.agent.as_deref(), Some("claude"));
    }

    #[test]
    fn a_child_without_a_title_is_named_by_its_last_segment() {
        let d = derive(&pane(vec![rec("build/deploy", "blocked", "push?")]));
        assert_eq!(d.labels["blocked"], "deploy: push?");
    }

    #[test]
    fn the_newest_record_is_newest_by_time_not_by_text() {
        // `.12Z` sorts after `.123Z` as text and is the earlier time.
        let at = |s: &str| Some(s.to_string());
        let d = derive(&pane(vec![
            Record {
                updated_at: at("2026-12-04T10:00:44.123Z"),
                ..rec("a", "blocked", "newer")
            },
            Record {
                updated_at: at("2026-12-04T10:00:44.12Z"),
                ..rec("b", "blocked", "older")
            },
        ]));
        assert_eq!(d.labels["blocked"], "a: newer");
    }

    #[test]
    fn root_records_carry_no_prefix() {
        let d = derive(&pane(vec![rec("", "blocked", "approve Write: x")]));
        assert_eq!(d.labels["blocked"], "approve Write: x");
    }

    #[test]
    fn no_records_is_unknown_not_idle() {
        let d = derive(&pane(vec![]));
        assert_eq!(d.status, Status::Unknown);
        assert!(d.labels.is_empty());
        assert_eq!(d.agent, None);
    }

    #[test]
    fn an_error_is_finished_work_with_its_reason() {
        let d = derive(&pane(vec![Record {
            updated_at: Some("2026-12-04T22:19:17.536650483+07:00".into()),
            ..rec("", "error", "tool crashed")
        }]));
        assert_eq!(d.status, Status::Done);
        assert_eq!(d.labels["done"], "Failed: tool crashed");
        assert_eq!(d.completion_ms, Some(1_796_397_557_536));
    }

    #[test]
    fn working_beats_done_inside_a_pane_but_blocked_beats_working() {
        let working = derive(&pane(vec![rec("a", "done", ""), rec("b", "working", "")]));
        assert_eq!(working.status, Status::Working);
        let blocked = derive(&pane(vec![
            rec("a", "working", ""),
            rec("b", "blocked", ""),
        ]));
        assert_eq!(blocked.status, Status::Blocked);
    }

    #[test]
    fn the_foreground_process_names_the_agent_only_from_the_known_list() {
        let mut p = pane(vec![]);
        p.foreground = Some(json!({"name": "claude"}));
        assert_eq!(derive(&p).agent.as_deref(), Some("claude"));
        p.foreground = Some(json!({"name": "vim"}));
        assert_eq!(derive(&p).agent, None);
    }

    #[test]
    fn rfc3339_handles_offsets_and_fractions() {
        assert_eq!(parse_rfc3339_ms("1970-01-01T00:00:00Z"), Some(0));
        assert_eq!(parse_rfc3339_ms("1970-01-01T01:00:00.5+01:00"), Some(500));
        assert_eq!(
            parse_rfc3339_ms("2000-03-01T00:00:00-02:00"),
            Some(951_868_800_000 + 7_200_000)
        );
        assert_eq!(parse_rfc3339_ms("nonsense"), None);
    }
}
