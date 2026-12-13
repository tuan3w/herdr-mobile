//! herdr's requests answered by herdr-core: `call` takes herdr's
//! `{id, method, params}` and answers herdr's `{id, result: {type, ...}}` or
//! `{id, error: {code, message}}`. Anything the core has no word for is
//! answered the way herdr answers a method it does not know, which the app
//! already turns into "unsupported".

use super::live::Live;
use super::read;
use super::rpc::{self, CallError};
use crate::backend::BackendError;
use serde_json::{json, Map, Value};
use std::sync::Arc;

/// Why a request did not get its answer.
#[derive(Debug)]
pub enum Fail {
    /// An answer, in herdr's words: `error: {code, message}`.
    Api { code: String, message: String },
    /// The exchange itself failed (the connection, a timeout).
    Backend(BackendError),
}

#[must_use]
pub fn api(code: &str, message: impl Into<String>) -> Fail {
    Fail::Api {
        code: code.to_string(),
        message: message.into(),
    }
}

impl From<CallError> for Fail {
    fn from(e: CallError) -> Self {
        match e {
            CallError::Rpc { kind, message } => Fail::Api {
                code: kind,
                message,
            },
            CallError::Backend(b) => Fail::Backend(b),
        }
    }
}

type R = Result<Value, Fail>;

fn str_param<'a>(p: &'a Value, key: &str) -> Result<&'a str, Fail> {
    p.get(key)
        .and_then(Value::as_str)
        .ok_or_else(|| api("invalid_request", format!("missing field `{key}`")))
}

fn ok() -> Value {
    json!({"type": "ok"})
}

/// A live terminal of this core: its address and record.
fn pane_by_id(live: &Live, id: &str) -> Result<(String, Value), Fail> {
    live.record(id)
        .map(|r| (id.to_string(), r))
        .ok_or_else(|| api("pane_not_found", format!("pane {id} not found")))
}

fn workspace_of(live: &Live, p: &Value) -> Result<String, Fail> {
    let id = str_param(p, "workspace_id")?;
    if live.has_workspace(id) {
        return Ok(id.to_string());
    }
    Err(api(
        "workspace_not_found",
        format!("workspace {id} not found"),
    ))
}

/// (workspace, tab) of a tab.
fn tab_of(live: &Live, p: &Value) -> Result<(String, String), Fail> {
    let id = str_param(p, "tab_id")?;
    live.tab_workspace(id)
        .map(|w| (w, id.to_string()))
        .ok_or_else(|| api("tab_not_found", format!("tab {id} not found")))
}

fn label_of(p: &Value) -> Result<&str, Fail> {
    p.get("label")
        .and_then(Value::as_str)
        .ok_or_else(|| api("invalid_request", "missing field `label`"))
}

// ---- keys and text ----

/// The app's key name as the core spells it: the core lowercases a name, so a
/// capital letter is `shift+` its lowercase; `page_up` is `pageup`.
fn core_key(name: &str) -> String {
    let (mods, last) = name.rsplit_once('+').map_or(("", name), |(m, l)| (m, l));
    // `ctrl++` is the plus key itself: the core has no name for it.
    let last = match last {
        "page_up" => "pageup",
        "page_down" => "pagedown",
        other => other,
    };
    let mut chars = last.chars();
    let shifted = matches!((chars.next(), chars.next()), (Some(c), None) if c.is_ascii_uppercase());
    let mut out = String::new();
    if !mods.is_empty() {
        out.push_str(mods);
        out.push('+');
    }
    if shifted {
        out.push_str("shift+");
        out.push_str(&last.to_ascii_lowercase());
    } else {
        out.push_str(last);
    }
    out
}

fn key_list(keys: &Value) -> Result<Vec<String>, Fail> {
    keys.as_array()
        .ok_or_else(|| api("invalid_request", "missing field `keys`"))?
        .iter()
        .map(|k| {
            k.as_str()
                .map(core_key)
                .ok_or_else(|| api("invalid_request", "a key is not a string"))
        })
        .collect()
}

fn send_keys(live: &Live, address: &str, keys: &Value) -> Result<(), Fail> {
    let keys = key_list(keys)?;
    if keys.is_empty() {
        return Ok(());
    }
    live.call("terminal.keys", &json!({"terminal": address, "keys": keys}))?;
    Ok(())
}

/// Text as a keyboard types it: a line is typed, several lines are pasted
/// (bracketed, so a program that asked for it does not run each one).
fn send_text(live: &Live, address: &str, rec: &Value, text: &str) -> Result<(), Fail> {
    let bytes = if text.contains('\n') {
        let body = text.replace("\r\n", "\r").replace('\n', "\r");
        format!("\x1b[200~{body}\x1b[201~").into_bytes()
    } else {
        text.as_bytes().to_vec()
    };
    rpc::type_bytes(
        &live.path,
        address,
        rec["cols"].as_u64().unwrap_or(80),
        rec["rows"].as_u64().unwrap_or(24),
        &bytes,
    )?;
    Ok(())
}

/// A line of text and its Enter: the core's own message (a paste, then Enter
/// when the person's draft is out of the way), forced because the app also
/// answers a dialog this way.
fn send_line(live: &Live, address: &str, text: &str) -> Result<(), Fail> {
    live.call(
        "terminal.send",
        &json!({"terminal": address, "text": text, "force": true}),
    )?;
    Ok(())
}

/// How long herdr waits between typing a message and its Enter is the core's
/// business (`terminal.send`); this refuses what herdr refuses.
fn agent_prompt(live: &Live, p: &Value) -> R {
    let (address, _) = pane_by_id(live, str_param(p, "target")?)?;
    let text = str_param(p, "text")?;
    match live.pane_agent(&address) {
        Some((_, false)) | None => Err(api("agent_not_found", "no agent runs in that pane")),
        Some((status, _)) if status == "blocked" => {
            Err(api("agent_blocked", "the agent is waiting for an answer"))
        }
        Some(_) => {
            // `blocked` is refused by the core too, should it block meanwhile.
            live.call("terminal.send", &json!({"terminal": address, "text": text}))?;
            Ok(ok())
        }
    }
}

fn send_input(live: &Live, p: &Value) -> R {
    let (address, rec) = pane_by_id(live, str_param(p, "pane_id")?)?;
    let keys = p.get("keys").filter(|k| !k.is_null());
    let names = keys.map(key_list).transpose()?;
    let text = p
        .get("text")
        .and_then(Value::as_str)
        .filter(|t| !t.is_empty());
    match (text, names.as_deref()) {
        (Some(t), Some([only])) if only == "enter" => send_line(live, &address, t)?,
        (text, _) => {
            if let Some(t) = text {
                send_text(live, &address, &rec, t)?;
            }
            if let Some(keys) = keys {
                send_keys(live, &address, keys)?;
            }
        }
    }
    Ok(ok())
}

fn process_info(live: &Live, p: &Value) -> R {
    let (address, rec) = pane_by_id(live, str_param(p, "pane_id")?)?;
    let foreground: Vec<Value> = rec
        .get("foreground")
        .filter(|f| f.is_object())
        .map(|f| {
            let argv0 = f["argv"][0].as_str();
            json!({"pid": f["pid"], "name": f["name"], "argv0": argv0, "cwd": f["cwd"]})
        })
        .into_iter()
        .collect();
    Ok(json!({"type": "pane_process_info", "process_info": {
        "pane_id": address, "foreground_processes": foreground,
        "shell_pid": rec["pid"], "tty": null}}))
}

// ---- structure ----

fn kill_all(live: &Live, addresses: &[String]) -> Result<(), Fail> {
    for a in addresses {
        match live.call("terminal.kill", &json!({"terminal": a})) {
            // Already gone, or ended with a parent killed before it.
            Err(CallError::Rpc { kind, .. })
                if matches!(kind.as_str(), "not_found" | "finished") => {}
            other => {
                other?;
            }
        }
    }
    live.resync();
    Ok(())
}

/// New ids in the desktop app's form: two letters and 32 hex digits.
fn new_id(prefix: &str) -> Result<String, Fail> {
    let mut bytes = [0u8; 16];
    std::fs::File::open("/dev/urandom")
        .and_then(|mut f| std::io::Read::read_exact(&mut f, &mut bytes))
        .map_err(|e| api("internal", format!("cannot make an id: {e}")))?;
    let hex: String = bytes.iter().map(|b| format!("{b:02x}")).collect();
    Ok(format!("{prefix}{hex}"))
}

/// A shell in a new terminal of `space` and `tab`: the labels are how the
/// desktop app finds it (it adopts the terminal into its layout), and
/// `herdr.seen=0` is how a client says it started it.
fn start_shell(live: &Live, space: &str, tab: &str, p: &Value) -> Result<Value, Fail> {
    let mut params = Map::new();
    params.insert("no_parent".into(), json!(true));
    params.insert("keep".into(), json!(true));
    params.insert(
        "labels".into(),
        json!({"herdr.space": space, "herdr.tab": tab, "herdr.seen": "0"}),
    );
    if let Some(c) = p
        .get("cwd")
        .and_then(Value::as_str)
        .filter(|c| !c.is_empty())
    {
        params.insert("cwd".into(), json!(c));
    }
    if let Some(env) = p
        .get("env")
        .filter(|e| e.as_object().is_some_and(|o| !o.is_empty()))
    {
        params.insert("env".into(), env.clone());
    }
    let record = live.call("terminal.run", &Value::Object(params))?;
    live.adopt(&record);
    Ok(record)
}

fn created(live: &Live, record: &Value, space: &str, tab: &str, kind: &str) -> Value {
    let address = record["address"].as_str().unwrap_or("");
    let mut out = json!({"type": kind,
        "tab": live.listed("tab", tab).unwrap_or_else(|| json!({"tab_id": tab, "workspace_id": space})),
        "root_pane": live.pane_json(address).unwrap_or_else(|| json!({"pane_id": address}))});
    if kind == "workspace_created" {
        out["workspace"] = live
            .listed("workspace", space)
            .unwrap_or_else(|| json!({"workspace_id": space}));
    }
    out
}

fn new_workspace(live: &Arc<Live>, p: &Value) -> R {
    let (space, tab) = (new_id("sp")?, new_id("tb")?);
    let record = start_shell(live, &space, &tab, p)?;
    Ok(created(live, &record, &space, &tab, "workspace_created"))
}

fn new_tab(live: &Arc<Live>, p: &Value) -> R {
    let space = workspace_of(live, p)?;
    // The board's own heading for terminals no space owns is not a space: a shell
    // labelled with it would make the desktop app invent one.
    if space == super::model::OTHER_SPACE {
        return Err(api(
            "invalid_request",
            "these terminals belong to no workspace: start a new workspace instead",
        ));
    }
    let tab = new_id("tb")?;
    // The new tab starts where the workspace's first pane is, as herdr's does.
    let mut params = p.clone();
    if params["cwd"].as_str().is_none_or(str::is_empty) {
        let first = live.panes_in(&space, None).into_iter().next();
        if let Some(cwd) = first
            .and_then(|a| live.record(&a))
            .and_then(|r| r.pointer("/foreground/cwd").or(r.get("cwd")).cloned())
        {
            params["cwd"] = cwd;
        }
    }
    let record = start_shell(live, &space, &tab, &params)?;
    Ok(created(live, &record, &space, &tab, "tab_created"))
}

/// Edits the layout document the desktop app keeps: `f` changes the value and
/// says whether it found what it was to change. A write the app made in the
/// meantime is a conflict and is retried on what it wrote.
fn edit_layout(live: &Live, f: impl Fn(&mut Value) -> bool, missing: Fail) -> Result<(), Fail> {
    for _ in 0..3 {
        let doc = live.call("doc.get", &json!({"name": super::model::LAYOUT_DOC}))?;
        let mut value = doc["value"].clone();
        if value.is_null() || !f(&mut value) {
            return Err(missing);
        }
        let set = live.call(
            "doc.set",
            &json!({"name": super::model::LAYOUT_DOC, "value": value, "version": doc["version"]}),
        );
        match set {
            Ok(_) => {
                live.reload_layout();
                return Ok(());
            }
            Err(CallError::Rpc { kind, .. }) if kind == "conflict" => {}
            Err(e) => return Err(e.into()),
        }
    }
    Err(api("conflict", "the layout keeps changing; try again"))
}

fn rename_space(live: &Live, space: &str, label: &str) -> Result<(), Fail> {
    edit_layout(
        live,
        |doc| {
            doc["spaces"]
                .as_array_mut()
                .and_then(|s| s.iter_mut().find(|s| s["id"] == space))
                .is_some_and(|s| {
                    s["name"] = json!(label);
                    true
                })
        },
        api(
            "not_in_layout",
            "the desktop app has not placed that workspace in its layout yet",
        ),
    )
}

fn rename_tab(live: &Live, space: &str, tab: &str, label: &str) -> Result<(), Fail> {
    edit_layout(
        live,
        |doc| {
            doc["spaces"]
                .as_array_mut()
                .and_then(|s| s.iter_mut().find(|s| s["id"] == space))
                .and_then(|s| s["tabs"].as_array_mut())
                .and_then(|t| t.iter_mut().find(|t| t["id"] == tab))
                .is_some_and(|t| {
                    t["name"] = json!(label);
                    true
                })
        },
        api(
            "not_in_layout",
            "the desktop app has not placed that tab in its layout yet",
        ),
    )
}

/// Records that the person looked at a pane, or marks it unread. The core
/// shares one number between its clients, the last turn anyone looked at
/// (`herdr.seen`, docs/labels.md of herdr-app): looking only raises it, and an
/// unread mark is the one lower write (the turn before the last). A terminal
/// that has not finished a turn has nothing to mark.
fn mark_seen(live: &Live, p: &Value) -> R {
    let (address, rec) = pane_by_id(live, str_param(p, "pane_id")?)?;
    let seen = p.get("seen").and_then(Value::as_bool).unwrap_or(true);
    let turn = rec["turn"].as_u64().unwrap_or(0);
    let current = rec
        .pointer("/labels/herdr.seen")
        .and_then(Value::as_str)
        .and_then(|s| s.parse::<u64>().ok());
    let write = if seen {
        // Also when the label is missing, so a terminal started elsewhere joins.
        (current.is_none_or(|c| c < turn)).then_some(turn)
    } else {
        (turn > 0 && current != Some(turn - 1)).then(|| turn - 1)
    };
    if let Some(n) = write {
        let record = live.call(
            "terminal.label",
            &json!({"terminal": address, "labels": {"herdr.seen": n.to_string()}}),
        )?;
        live.set_labels(&address, &record["labels"]);
    }
    Ok(ok())
}

/// What the core says about itself that a phone should know: whether its
/// programs outlive the last login (a core that stops at logout takes the
/// agents with it).
fn server_status(live: &Live) -> R {
    let s = live.call("server.status", &json!({}))?;
    Ok(json!({"type": "server_status", "version": s["version"],
        "keeps_running_after_logout": s["keeps_running_after_logout"],
        "logout_linger_user": s["logout_linger_user"]}))
}

fn run(live: &Arc<Live>, method: &str, p: &Value) -> R {
    match method {
        "pane.mark_seen" => mark_seen(live, p),
        "server.status" => server_status(live),
        "ping" => Ok(json!({"type": "pong", "version": live.version, "protocol": 0})),
        "session.snapshot" => Ok(json!({"type": "session_snapshot", "snapshot": live.snapshot()})),
        "pane.read" => {
            let (address, _) = pane_by_id(live, str_param(p, "pane_id")?)?;
            read::read(live, &address, p)
        }
        "pane.send_text" => {
            let (address, rec) = pane_by_id(live, str_param(p, "pane_id")?)?;
            send_text(live, &address, &rec, str_param(p, "text")?)?;
            Ok(ok())
        }
        "pane.send_keys" => {
            let (address, _) = pane_by_id(live, str_param(p, "pane_id")?)?;
            send_keys(live, &address, p.get("keys").unwrap_or(&Value::Null))?;
            Ok(ok())
        }
        "pane.send_input" => send_input(live, p),
        "agent.prompt" => agent_prompt(live, p),
        "pane.process_info" => process_info(live, p),
        "pane.close" => {
            let (address, _) = pane_by_id(live, str_param(p, "pane_id")?)?;
            kill_all(live, &[address])?;
            Ok(ok())
        }
        "tab.rename" => {
            let (space, tab) = tab_of(live, p)?;
            rename_tab(live, &space, &tab, label_of(p)?)?;
            Ok(ok())
        }
        "tab.close" => {
            let (space, tab) = tab_of(live, p)?;
            kill_all(live, &live.panes_in(&space, Some(&tab)))?;
            Ok(ok())
        }
        "tab.create" => new_tab(live, p),
        "workspace.create" => new_workspace(live, p),
        "workspace.rename" => {
            let space = workspace_of(live, p)?;
            rename_space(live, &space, label_of(p)?)?;
            Ok(ok())
        }
        "workspace.close" => {
            let space = workspace_of(live, p)?;
            kill_all(live, &live.panes_in(&space, None))?;
            Ok(ok())
        }
        other => Err(api("invalid_request", format!("unknown variant `{other}`"))),
    }
}

/// herdr's answer to a herdr request. The id is the first key, as herdr
/// writes it (the mux's projections rely on it).
///
/// # Errors
/// [`BackendError`] when the core could not be asked or did not answer.
pub fn dispatch(live: &Arc<Live>, request: &Value) -> Result<Value, BackendError> {
    let id = request.get("id").cloned().unwrap_or(Value::Null);
    let method = request.get("method").and_then(Value::as_str).unwrap_or("");
    let params = match request.get("params") {
        Some(p) if p.is_object() => p.clone(),
        _ => json!({}),
    };
    let mut out = Map::new();
    out.insert("id".into(), id);
    match run(live, method, &params) {
        Ok(result) => {
            out.insert("result".into(), result);
        }
        Err(Fail::Api { code, message }) => {
            out.insert(
                "error".into(),
                json!({"code": herdr_code(&code, method), "message": message}),
            );
        }
        Err(Fail::Backend(e)) => return Err(e),
    }
    Ok(Value::Object(out))
}

/// The core's error kind as herdr's code: the app tells "gone" by herdr's
/// `<thing>_not_found`, and a refused message by `agent_blocked`.
fn herdr_code(kind: &str, method: &str) -> String {
    match (kind, method.split('.').next()) {
        ("not_found" | "finished", Some("pane")) => "pane_not_found".to_string(),
        ("not_found", Some("tab")) => "tab_not_found".to_string(),
        ("not_found", Some("workspace")) => "workspace_not_found".to_string(),
        ("blocked", _) => "agent_blocked".to_string(),
        ("invalid_params" | "usage", _) => "invalid_request".to_string(),
        _ => kind.to_string(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn key_names_become_the_cores() {
        assert_eq!(core_key("esc"), "esc");
        assert_eq!(core_key("ctrl+c"), "ctrl+c");
        assert_eq!(core_key("G"), "shift+g");
        assert_eq!(core_key("alt+G"), "alt+shift+g");
        assert_eq!(core_key("page_up"), "pageup");
        assert_eq!(core_key("shift+tab"), "shift+tab");
        assert_eq!(core_key("3"), "3");
    }

    #[test]
    fn the_cores_kinds_become_herdrs_codes() {
        assert_eq!(herdr_code("not_found", "pane.read"), "pane_not_found");
        assert_eq!(
            herdr_code("not_found", "workspace.rename"),
            "workspace_not_found"
        );
        assert_eq!(herdr_code("blocked", "agent.prompt"), "agent_blocked");
        assert_eq!(herdr_code("unavailable", "pane.send_keys"), "unavailable");
    }

    // ---- fuzz ----

    use crate::backend::testrng::Rng;

    #[test]
    fn fuzz_any_key_name_is_one_the_core_can_read_or_passed_on_whole() {
        let parts = [
            "ctrl",
            "alt",
            "shift",
            "+",
            "a",
            "Z",
            "esc",
            "page_up",
            "pageup",
            "",
            "\u{e9}",
            "\u{1f600}",
            "F5",
            "7",
            "++",
            "tab",
        ];
        for seed in 0..6000u64 {
            let mut rng = Rng::new(seed);
            let name: String = (0..rng.below(6)).map(|_| *rng.pick(&parts)).collect();
            let key = core_key(&name);
            // No capital reaches the core (it lowercases a name, which would drop the shift).
            let last = key.rsplit('+').next().unwrap_or("");
            assert!(
                !(last.chars().count() == 1 && last.chars().all(|c| c.is_ascii_uppercase())),
                "seed {seed}: {name:?} -> {key:?}"
            );
            // Idempotent: a name the core already reads is not changed again.
            assert_eq!(core_key(&key), key, "seed {seed}: {name:?}");
        }
    }

    #[test]
    fn fuzz_a_key_list_is_all_names_or_an_error_never_a_panic() {
        let values = [
            json!(["esc", "G"]),
            json!([1]),
            json!("esc"),
            Value::Null,
            json!([]),
            json!([null]),
            json!({}),
        ];
        for v in &values {
            let r = key_list(v);
            if let Ok(list) = r {
                assert!(v.is_array() && list.len() == v.as_array().map_or(0, Vec::len));
            }
        }
    }
}
