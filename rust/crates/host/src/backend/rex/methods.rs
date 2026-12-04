//! herdr's requests answered by rex: `call` takes herdr's `{id, method, params}`
//! and answers herdr's `{id, result: {type, ...}}` or `{id, error: {code,
//! message}}`. Anything rex has no word for is answered the way herdr answers a
//! method it does not know, which the app already turns into "unsupported".

use super::conn::CallError;
use super::keys::key_object;
use super::live::{valid_id, Live, PaneLoc};
use super::read;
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
            CallError::Rex(e) => Fail::Api {
                code: e.code,
                message: e.message,
            },
            other => Fail::Backend(other.into()),
        }
    }
}

type R = Result<Value, Fail>;

fn str_param<'a>(p: &'a Value, key: &str) -> Result<&'a str, Fail> {
    p.get(key)
        .and_then(Value::as_str)
        .ok_or_else(|| api("invalid_request", format!("missing field `{key}`")))
}

fn pane_of(live: &Live, p: &Value) -> Result<PaneLoc, Fail> {
    pane_by_id(live, str_param(p, "pane_id")?)
}

fn pane_by_id(live: &Live, id: &str) -> Result<PaneLoc, Fail> {
    if valid_id("block", id) {
        if let Some(loc) = live.pane_loc(id) {
            return Ok(loc);
        }
    }
    Err(api("pane_not_found", format!("pane {id} not found")))
}

fn workspace_of(live: &Live, p: &Value) -> Result<String, Fail> {
    let id = str_param(p, "workspace_id")?;
    if valid_id("session", id) && live.has_workspace(id) {
        return Ok(id.to_string());
    }
    Err(api(
        "workspace_not_found",
        format!("workspace {id} not found"),
    ))
}

/// (session, window) of a tab.
fn tab_of(live: &Live, p: &Value) -> Result<(String, String), Fail> {
    let id = str_param(p, "tab_id")?;
    if valid_id("window", id) {
        if let Some(session) = live.tab_session(id) {
            return Ok((session, id.to_string()));
        }
    }
    Err(api("tab_not_found", format!("tab {id} not found")))
}

fn ok() -> Value {
    json!({"type": "ok"})
}

fn call(live: &Live, method: &str, payload: &Value) -> Result<Value, Fail> {
    live.conn.call(method, payload).map_err(Fail::from)
}

/// Text as the person typed it: a line is typed, several lines are pasted (so a
/// program that asked for bracketed paste does not run each one).
fn send_text(live: &Live, loc: &PaneLoc, text: &str) -> Result<(), Fail> {
    if text.contains('\n') {
        paste(live, loc, text)
    } else {
        live.block_method(loc, "write", &json!({"data": text}))?;
        Ok(())
    }
}

fn paste(live: &Live, loc: &PaneLoc, text: &str) -> Result<(), Fail> {
    call(
        live,
        "block.event",
        &json!({"session_id": loc.session_id, "block_id": loc.pane_id,
            "event": {"type": "paste", "payload": {"text": text}}}),
    )?;
    Ok(())
}

fn send_keys(live: &Live, loc: &PaneLoc, keys: &Value) -> Result<(), Fail> {
    let names: Vec<&str> = keys
        .as_array()
        .ok_or_else(|| api("invalid_request", "missing field `keys`"))?
        .iter()
        .map(|k| {
            k.as_str()
                .ok_or_else(|| api("invalid_request", "a key is not a string"))
        })
        .collect::<Result<_, _>>()?;
    // All of them are checked before one is sent: half a combo is worse than none.
    let objects: Vec<Value> = names
        .iter()
        .map(|n| key_object(n).ok_or_else(|| api("invalid_request", format!("unknown key `{n}`"))))
        .collect::<Result<_, _>>()?;
    for key in objects {
        let answer = call(
            live,
            "client.key",
            &json!({"session_id": loc.session_id, "block_id": loc.pane_id, "key": key}),
        )?;
        // A Lua binding of the person's own took the key and the pane got
        // nothing: send it to the block directly, as a keyboard that bypassed
        // the bindings would (`block.event` never reaches them).
        if answer["handled"].as_bool() == Some(true) {
            call(
                live,
                "block.event",
                &json!({"session_id": loc.session_id, "block_id": loc.pane_id,
                    "event": {"type": "key", "payload": key}}),
            )?;
        }
    }
    Ok(())
}

/// What rex labels a process by: `script`, else `argv0`, else the name (rex's
/// own advice); a login shell's leading `-` is not part of it.
fn process_label(p: &Value) -> String {
    let base = |s: &str| {
        s.rsplit('/')
            .next()
            .unwrap_or(s)
            .trim_start_matches('-')
            .to_string()
    };
    for k in ["script", "argv0"] {
        if let Some(s) = p.get(k).and_then(Value::as_str).filter(|s| !s.is_empty()) {
            return base(s);
        }
    }
    p.get("name")
        .and_then(Value::as_str)
        .unwrap_or("")
        .to_string()
}

fn process_info(live: &Live, loc: &PaneLoc) -> R {
    let p = live.block_method(loc, "process", &json!({}))?;
    let foreground: Vec<Value> = p
        .get("foreground")
        .filter(|f| f.is_object())
        .map(|f| {
            json!({"pid": f["pid"], "name": process_label(f), "argv0": f["argv0"], "cwd": f["cwd"]})
        })
        .into_iter()
        .collect();
    Ok(json!({"type": "pane_process_info", "process_info": {
        "pane_id": loc.pane_id, "foreground_processes": foreground,
        "shell_pid": p.pointer("/child/pid"), "tty": null}}))
}

/// The layout of one new shell block.
fn shell_layout(cwd: Option<&str>) -> Value {
    let mut options = Map::new();
    options.insert("login".into(), json!(true));
    if let Some(c) = cwd.filter(|c| !c.is_empty()) {
        options.insert("cwd".into(), json!(c));
    }
    json!({"block": {"flavor": "com.superlogical.terminal.shell", "options": options}})
}

/// `env` has no place in rex's shell options that the app could rely on.
fn refuse_env(p: &Value) -> Result<(), Fail> {
    match p.get("env") {
        Some(e) if e.as_object().is_some_and(|o| !o.is_empty()) => {
            Err(api("invalid_request", "unknown field `env`"))
        }
        _ => Ok(()),
    }
}

fn new_tab(live: &Arc<Live>, p: &Value) -> R {
    refuse_env(p)?;
    let session = workspace_of(live, p)?;
    let mut payload = json!({"session_id": session, "layout": shell_layout(p.get("cwd").and_then(Value::as_str))});
    if let Some(l) = p
        .get("label")
        .and_then(Value::as_str)
        .filter(|l| !l.is_empty())
    {
        payload["window_label"] = json!(l);
    }
    if let Some(f) = p.get("focus").and_then(Value::as_bool) {
        payload["focus"] = json!(f);
    }
    let r = call(live, "session.new_window", &payload)?;
    live.sync_session(&session);
    let tab = r["window_id"].as_str().unwrap_or("");
    let pane = r["block_ids"][0].as_str().unwrap_or("");
    Ok(json!({"type": "tab_created",
        "tab": live.listed("tab", tab).unwrap_or_else(|| json!({"tab_id": tab, "workspace_id": session})),
        "root_pane": live.pane_json(pane).unwrap_or_else(|| json!({"pane_id": pane}))}))
}

fn new_workspace(live: &Arc<Live>, p: &Value) -> R {
    refuse_env(p)?;
    let mut payload = json!({"initial_windows": [{"layout": shell_layout(p.get("cwd").and_then(Value::as_str))}]});
    if let Some(l) = p
        .get("label")
        .and_then(Value::as_str)
        .filter(|l| !l.is_empty())
    {
        payload["label"] = json!(l);
    }
    let r = call(live, "session.create", &payload)?;
    let session = r["session_id"].as_str().unwrap_or("").to_string();
    live.sync_session(&session);
    let tab = r["initial_windows"][0]["window_id"].as_str().unwrap_or("");
    let pane = r["initial_windows"][0]["block_ids"][0]
        .as_str()
        .unwrap_or("");
    Ok(json!({"type": "workspace_created",
        "workspace": live.listed("workspace", &session).unwrap_or_else(|| json!({"workspace_id": session})),
        "tab": live.listed("tab", tab).unwrap_or_else(|| json!({"tab_id": tab, "workspace_id": session})),
        "root_pane": live.pane_json(pane).unwrap_or_else(|| json!({"pane_id": pane}))}))
}

fn label_of(p: &Value) -> Result<&str, Fail> {
    p.get("label")
        .and_then(Value::as_str)
        .ok_or_else(|| api("invalid_request", "missing field `label`"))
}

fn run(live: &Arc<Live>, method: &str, p: &Value) -> R {
    match method {
        "ping" => {
            let v = call(live, "server.version", &json!({}))?;
            Ok(json!({"type": "pong", "version": v["rex_version"], "protocol": 0}))
        }
        "session.snapshot" => Ok(json!({"type": "session_snapshot", "snapshot": live.snapshot()})),
        "pane.read" => read::read(live, &pane_of(live, p)?, p),
        "pane.send_text" => {
            let loc = pane_of(live, p)?;
            send_text(live, &loc, str_param(p, "text")?)?;
            Ok(ok())
        }
        "pane.send_keys" => {
            let loc = pane_of(live, p)?;
            send_keys(live, &loc, p.get("keys").unwrap_or(&Value::Null))?;
            Ok(ok())
        }
        "pane.send_input" => {
            let loc = pane_of(live, p)?;
            if let Some(keys) = p.get("keys").filter(|k| !k.is_null()) {
                // Refused before the text goes out, not after.
                send_keys_check(keys)?;
            }
            // The text is a paste: rex orders pastes and keys on a connection,
            // and herdr types input as a bracketed paste when the pane asks.
            if let Some(t) = p
                .get("text")
                .and_then(Value::as_str)
                .filter(|t| !t.is_empty())
            {
                paste(live, &loc, t)?;
            }
            if let Some(keys) = p.get("keys").filter(|k| !k.is_null()) {
                send_keys(live, &loc, keys)?;
            }
            Ok(ok())
        }
        "agent.prompt" => agent_prompt(live, p),
        "pane.process_info" => process_info(live, &pane_of(live, p)?),
        "pane.close" => {
            let loc = pane_of(live, p)?;
            call(
                live,
                "block.close",
                &json!({"session_id": loc.session_id, "block_id": loc.pane_id}),
            )?;
            live.sync_session(&loc.session_id);
            Ok(ok())
        }
        "pane.rename" => {
            let loc = pane_of(live, p)?;
            let label = p.get("label").and_then(Value::as_str).unwrap_or("");
            call(
                live,
                "session.set_block_label",
                &json!({"session_id": loc.session_id, "block_id": loc.pane_id, "label": label}),
            )?;
            live.sync_session(&loc.session_id);
            Ok(ok())
        }
        "tab.rename" => {
            let (session, window) = tab_of(live, p)?;
            call(
                live,
                "session.set_window_label",
                &json!({"session_id": session, "window_id": window, "label": label_of(p)?}),
            )?;
            live.sync_session(&session);
            Ok(ok())
        }
        "tab.close" => {
            let (session, window) = tab_of(live, p)?;
            call(
                live,
                "session.close_window",
                &json!({"session_id": session, "window_id": window}),
            )?;
            live.sync_session(&session);
            Ok(ok())
        }
        "tab.create" => new_tab(live, p),
        "workspace.create" => new_workspace(live, p),
        "workspace.rename" => {
            let session = workspace_of(live, p)?;
            call(
                live,
                "session.set_label",
                &json!({"session_id": session, "label": label_of(p)?}),
            )?;
            live.sync_session(&session);
            Ok(ok())
        }
        "workspace.close" => {
            let session = workspace_of(live, p)?;
            call(live, "session.destroy", &json!({"session_id": session}))?;
            live.sync_session(&session);
            Ok(ok())
        }
        other => Err(api("invalid_request", format!("unknown variant `{other}`"))),
    }
}

/// How long herdr waits between typing a message and its Enter.
const PROMPT_ENTER_DELAY: std::time::Duration = std::time::Duration::from_millis(300);

/// A message to the agent in a pane, refused as herdr refuses it: not while the
/// agent waits for an answer (the Enter would accept a dialog's default), not
/// when no agent reports in the pane. rex knows the status itself, so the check
/// is made twice: before the text and again before the Enter.
fn agent_prompt(live: &Live, p: &Value) -> R {
    let loc = pane_by_id(live, str_param(p, "target")?)?;
    let text = str_param(p, "text")?;
    let check = || match live.pane_agent(&loc.pane_id) {
        Some((_, false)) => Err(api("agent_not_found", "no agent runs in that pane")),
        Some((status, _)) if status == "blocked" => {
            Err(api("agent_blocked", "the agent is waiting for an answer"))
        }
        _ => Ok(()),
    };
    check()?;
    paste(live, &loc, text)?;
    std::thread::sleep(PROMPT_ENTER_DELAY);
    check()?;
    send_keys(live, &loc, &json!(["enter"]))?;
    Ok(ok())
}

fn send_keys_check(keys: &Value) -> Result<(), Fail> {
    for k in keys.as_array().into_iter().flatten() {
        if let Some(n) = k.as_str() {
            if key_object(n).is_none() {
                return Err(api("invalid_request", format!("unknown key `{n}`")));
            }
        }
    }
    Ok(())
}

/// herdr's answer to a herdr request. The id is the first key, as herdr
/// writes it (the mux's projections rely on it).
///
/// # Errors
/// [`BackendError`] when rex could not be asked or did not answer.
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
            // rex says `not_found` for a thing that closed under the call; the
            // app tells "gone" by herdr's `<thing>_not_found`.
            let code = match (code.as_str(), method.split('.').next()) {
                ("not_found", Some("pane")) => "pane_not_found".to_string(),
                ("not_found", Some("tab")) => "tab_not_found".to_string(),
                ("not_found" | "session_not_found", Some("workspace")) => {
                    "workspace_not_found".to_string()
                }
                _ => code,
            };
            out.insert("error".into(), json!({"code": code, "message": message}));
        }
        Err(Fail::Backend(e)) => return Err(e),
    }
    Ok(Value::Object(out))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_process_is_labelled_by_script_then_argv0_then_name() {
        assert_eq!(
            process_label(
                &json!({"name": "node", "argv0": "node", "script": "/srv/app/server.js"})
            ),
            "server.js"
        );
        assert_eq!(
            process_label(&json!({"name": "dash", "argv0": "-sh"})),
            "sh"
        );
        assert_eq!(
            process_label(&json!({"name": "2.1.332", "argv0": "claude"})),
            "claude"
        );
        assert_eq!(process_label(&json!({"name": "vim"})), "vim");
    }
}
