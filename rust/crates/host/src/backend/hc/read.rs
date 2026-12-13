//! `pane.read` on herdr-core: the screen, or the screen and its history, as text.
//!
//! The core answers `terminal.read` with plain text: the screen's rows (blank
//! ones at the end included) under `lines` rows of history. herdr's answer is
//! the last rows, each ended `\r\n`, so the rows are cut to the wanted number
//! from the end and the blank tail dropped. There is no colour: the core's
//! read has none. An ANSI read is the first paint of an observing attach
//! instead (`vt.rs`), so colours are kept; a core that cannot paint answers it
//! as plain, and `format` says which. The core cannot unwrap a line, so
//! `recent_unwrapped` is `recent`: rows are as wide as the terminal.

use super::live::Live;
use super::methods::{api, Fail};
use super::rpc::{self, CallError};
use super::vt;
use serde_json::{json, Value};
use std::sync::Arc;

const DEFAULT_LINES: usize = 1000;
const MAX_LINES: usize = 10_000;

/// FNV-1a 64 of `text`, cut to 52 bits so it survives a JSON number in any
/// client: the revision of a read, which only has to differ when the text does.
#[must_use]
pub fn revision(text: &str) -> u64 {
    let mut h: u64 = 0xcbf2_9ce4_8422_2325;
    for b in text.bytes() {
        h ^= u64::from(b);
        h = h.wrapping_mul(0x0100_0000_01b3);
    }
    h & ((1 << 52) - 1)
}

/// The last `n` rows of `text`, without the blank rows that end a screen, and
/// whether rows above them were cut.
fn last_rows(text: &str, n: usize) -> (Vec<&str>, bool) {
    let mut rows: Vec<&str> = text.split('\n').map(|r| r.trim_end_matches('\r')).collect();
    while rows.last().is_some_and(|r| r.trim().is_empty()) {
        rows.pop();
    }
    let dropped = rows.len().saturating_sub(n);
    (rows.split_off(dropped), dropped > 0)
}

/// The rows of a terminal with their colours, from the first paint the core
/// gives a viewer: `None` when the core cannot paint it (an older core, a
/// terminal that is waiting for its shell), so the read falls back to text.
fn coloured_rows(
    live: &Live,
    address: &str,
    history: usize,
) -> Result<Option<(Vec<String>, usize)>, Fail> {
    let Some(rec) = live.record(address) else {
        return Err(api("pane_not_found", format!("pane {address} not found")));
    };
    let (cols, rows) = (
        rec["cols"].as_u64().unwrap_or(80),
        rec["rows"].as_u64().unwrap_or(24),
    );
    let bytes = match rpc::paint(&live.path, address, cols, rows, history) {
        Ok(bytes) => bytes,
        Err(CallError::Rpc { kind, message })
            if matches!(kind.as_str(), "not_found" | "finished") =>
        {
            return Err(Fail::Api {
                code: kind,
                message,
            })
        }
        Err(_) => return Ok(None),
    };
    let painted = vt::parse_paint(&bytes);
    let screen = painted.screen.len();
    let mut all = painted.history;
    all.extend(painted.screen);
    Ok(Some((all, screen)))
}

/// Answers `pane.read`.
///
/// # Errors
/// [`Fail`]: a bad parameter, or the core failing.
pub fn read(live: &Arc<Live>, address: &str, params: &Value) -> Result<Value, Fail> {
    let source = params
        .get("source")
        .and_then(Value::as_str)
        .unwrap_or("recent");
    if !matches!(source, "visible" | "recent" | "recent_unwrapped") {
        return Err(api(
            "invalid_request",
            format!("unknown variant `{source}`"),
        ));
    }
    let lines = if source == "visible" {
        0
    } else {
        params
            .get("lines")
            .and_then(Value::as_i64)
            .filter(|l| *l > 0)
            .map_or(DEFAULT_LINES, |l| usize::try_from(l).unwrap_or(MAX_LINES))
            .min(MAX_LINES)
    };
    let ansi = params.get("format").and_then(Value::as_str) == Some("ansi");
    let screen_rows = live
        .record(address)
        .and_then(|r| r["rows"].as_u64())
        .map_or(0, |r| usize::try_from(r).unwrap_or(0));
    let rows_wanted = if source == "visible" {
        usize::MAX
    } else {
        // The screen is part of what `lines` of history sit above.
        lines + screen_rows
    };
    let (text, cut, format, complete) = match ansi
        .then(|| coloured_rows(live, address, lines))
        .transpose()?
        .flatten()
    {
        Some((mut all, screen)) => {
            // `visible` is the screen alone: the paint's history is not asked for then.
            if source == "visible" && all.len() > screen {
                all.drain(..all.len() - screen);
            }
            while all.last().is_some_and(|r| vt::is_blank(r)) {
                all.pop();
            }
            let dropped = all.len().saturating_sub(rows_wanted);
            let mut text = String::from("\x1b[0m");
            for r in &all[dropped..] {
                text.push_str(r);
                text.push_str("\r\n");
            }
            (text, dropped > 0, "ansi", true)
        }
        None => {
            let answer = live.call(
                "terminal.read",
                &json!({"terminal": address, "lines": lines}),
            )?;
            let raw = answer["text"].as_str().unwrap_or("");
            let (rows, cut) = last_rows(raw, rows_wanted);
            let mut text = String::with_capacity(raw.len() + rows.len());
            for r in &rows {
                text.push_str(r);
                text.push_str("\r\n");
            }
            (
                text,
                cut,
                "plain",
                answer["complete"].as_bool() != Some(false),
            )
        }
    };
    // `complete` false: part of what was asked for may be missing.
    let truncated = source != "visible" && (cut || !complete);
    let (workspace, tab) = live.pane_place(address).unwrap_or_default();
    live.note_watch(address);
    Ok(json!({"type": "pane_read", "read": {
        "pane_id": address, "workspace_id": workspace, "tab_id": tab,
        "source": source, "format": format,
        "revision": revision(&text), "text": text, "truncated": truncated,
    }}))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_blank_rows_that_end_a_screen_are_dropped_and_the_last_rows_kept() {
        let (rows, cut) = last_rows("a\nb\nc\nd\n\n  \n", 2);
        assert_eq!((rows, cut), (vec!["c", "d"], true));
        let (rows, cut) = last_rows("a\n\nb", 5);
        assert_eq!((rows, cut), (vec!["a", "", "b"], false));
        assert_eq!(last_rows("", 5), (vec![], false));
    }

    #[test]
    fn the_revision_changes_with_the_text_and_fits_53_bits() {
        assert_ne!(revision("a"), revision("b"));
        assert_eq!(revision("a"), revision("a"));
        assert!(revision("anything at all") < 1 << 53);
    }
}
