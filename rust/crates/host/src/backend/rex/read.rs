//! `pane.read` on rex: the last rows of a terminal's screen and scrollback.
//!
//! rex's `format` has no line limit: it renders the whole scrollback (up to
//! ~100,000 lines). The answer is read from the tail: `format` with a small
//! `max_bytes` stores the whole output server-side and answers `id` and
//! `total` (bytes), and `blob_read` takes the last bytes from
//! `offset = total - want`. The first line of such a tail may be cut in the
//! middle (and begin with U+FFFD), so it is dropped. Spike numbers:
//! docs/research/rex/spike.md.

use super::conn::CallError;
use super::live::{Live, PaneLoc};
use super::methods::{api, Fail};
use serde_json::{json, Value};
use std::sync::Arc;

/// rex's cap on one `max_bytes` (and one reply).
const CAP: usize = 983_040;
/// What is fetched first, in bytes of text: a screen is a few KiB, `lines` rows
/// of a recent read tens.
const FIRST_VISIBLE: usize = 64 << 10;
const FIRST_RECENT: usize = 256 << 10;
/// Pieces one tail may arrive in (rex counts `max_bytes` on the escaped text,
/// so a read can end short of the end).
const MAX_PIECES: usize = 16;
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

/// rex's `vt` as plain rows of text with colours: lines end `\n`, `CSI n X`
/// (erase) is dropped and `CSI n C` (n blank cells) becomes n spaces, which
/// are all rex writes besides colours (spike, question c).
#[must_use]
pub fn normalize_vt(vt: &str) -> String {
    let b = vt.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'\r' && b.get(i + 1) == Some(&b'\n') {
            i += 1;
            continue;
        }
        if b[i] == 0x1b && b.get(i + 1) == Some(&b'[') {
            let mut j = i + 2;
            while j < b.len() && (b[j].is_ascii_digit() || b[j] == b';') {
                j += 1;
            }
            match b.get(j) {
                Some(b'X') => {
                    i = j + 1;
                    continue;
                }
                Some(b'C') => {
                    let n: usize = std::str::from_utf8(&b[i + 2..j])
                        .ok()
                        .and_then(|s| s.parse().ok())
                        .unwrap_or(1);
                    out.extend(std::iter::repeat_n(b' ', n.min(1000)));
                    i = j + 1;
                    continue;
                }
                _ => {}
            }
        }
        out.push(b[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

struct Tail {
    text: String,
    /// Bytes of the output above `text`: nonzero means `text` starts mid-line.
    offset: usize,
}

fn call_failed(e: CallError) -> Fail {
    e.into()
}

/// How many bytes of the output a piece of `blob_read` stands for. An offset
/// inside a character makes rex write U+FFFD (3 bytes here) for each stray byte
/// (1 byte there): counting `data.len()` would start the next piece late and lose
/// bytes. Only the first piece can start inside a character.
fn consumed(data: &str, first: bool) -> usize {
    let stray = if first {
        data.chars().take_while(|c| *c == '\u{fffd}').count()
    } else {
        0
    };
    data.len() - 2 * stray
}

/// The tail of the blob `id` (`total` bytes), `want` bytes of it.
fn read_tail(
    live: &Live,
    loc: &PaneLoc,
    id: u64,
    total: usize,
    want: usize,
) -> Result<Tail, CallError> {
    let offset = total.saturating_sub(want);
    let mut text = String::new();
    let mut at = offset;
    for _ in 0..MAX_PIECES {
        let piece = live.block_method(
            loc,
            "blob_read",
            &json!({"id": id, "offset": at, "max_bytes": CAP}),
        )?;
        let data = piece["data"].as_str().unwrap_or("");
        text.push_str(data);
        if piece["eof"].as_bool().unwrap_or(true) || data.is_empty() {
            break;
        }
        at += consumed(data, at == offset);
    }
    Ok(Tail { text, offset })
}

/// `lines` rows or the screen's rows: the last `n` lines of `text`, rows joined
/// with `\r\n` as herdr's are.
fn last_lines(text: &str, n: usize, cut_front: bool) -> (Vec<&str>, bool) {
    let mut lines: Vec<&str> = text.split('\n').collect();
    // The output ends without a newline, or with one: no empty row at the end.
    if lines.last() == Some(&"") {
        lines.pop();
    }
    if cut_front && !lines.is_empty() {
        lines.remove(0);
    }
    let dropped = lines.len().saturating_sub(n);
    (lines.split_off(dropped), dropped > 0)
}

/// The text of the tail of the output and how many bytes of it lie above.
fn fetch(
    live: &Live,
    loc: &PaneLoc,
    args: &Value,
    ansi: bool,
    n: usize,
    mut want: usize,
) -> Result<(String, usize), CallError> {
    let first = live.block_method(loc, "format", args)?;
    let content = first["content"].as_str().unwrap_or("").to_string();
    let Some(id) = first["id"].as_u64() else {
        // No `id`: the whole output fitted in the first reply.
        return Ok((content, 0));
    };
    let total = usize::try_from(first["total"].as_u64().unwrap_or(0)).unwrap_or(usize::MAX);
    let mut tail = read_tail(live, loc, id, total, want)?;
    // Too few lines in what came: ask for more of the tail, up to rex's cap.
    loop {
        let text = if ansi {
            normalize_vt(&tail.text)
        } else {
            tail.text.clone()
        };
        let found = last_lines(&text, n + 1, tail.offset > 0).0.len();
        if found > n || tail.offset == 0 || want >= CAP {
            break;
        }
        want = (want * 4).min(CAP);
        tail = read_tail(live, loc, id, total, want)?;
    }
    Ok((tail.text, tail.offset))
}

/// Answers `pane.read`.
///
/// # Errors
/// [`Fail`]: a bad parameter, or rex failing.
pub fn read(live: &Arc<Live>, loc: &PaneLoc, params: &Value) -> Result<Value, Fail> {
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
    let ansi = params.get("format").and_then(Value::as_str) == Some("ansi");
    let n = if source == "visible" {
        loc.rows.max(1) as usize
    } else {
        params
            .get("lines")
            .and_then(Value::as_i64)
            .filter(|l| *l > 0)
            .map_or(DEFAULT_LINES, |l| usize::try_from(l).unwrap_or(MAX_LINES))
            .min(MAX_LINES)
    };
    let want = if source == "visible" {
        FIRST_VISIBLE
    } else {
        FIRST_RECENT
    };
    let args = json!({"format": if ansi { "vt" } else { "text" }, "trim": true,
        "unwrap": source == "recent_unwrapped", "max_bytes": want});
    // rex keeps a few big results and drops the oldest: when the blob went
    // between the two calls, ask again once.
    let (raw, offset) = match fetch(live, loc, &args, ansi, n, want) {
        Err(CallError::Rex(e)) if e.code == "not_found" => {
            fetch(live, loc, &args, ansi, n, want).map_err(call_failed)?
        }
        other => other.map_err(call_failed)?,
    };
    let text = if ansi { normalize_vt(&raw) } else { raw };
    let (lines, dropped) = last_lines(&text, n, offset > 0);
    // Rows above what is returned: cut off the front, or beyond the tail read.
    // The screen has no "above": `visible` is never truncated.
    let truncated = source != "visible" && (dropped || offset > 0);
    let mut out = String::with_capacity(text.len() + 8);
    if ansi {
        out.push_str("\x1b[0m");
    }
    for l in &lines {
        out.push_str(l);
        out.push_str("\r\n");
    }
    live.note_watch(&loc.pane_id);
    Ok(json!({"type": "pane_read", "read": {
        "pane_id": loc.pane_id, "workspace_id": loc.session_id, "tab_id": loc.window_id,
        "source": source, "format": if ansi { "ansi" } else { "plain" },
        "revision": revision(&out), "text": out, "truncated": truncated,
    }}))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stray_bytes_at_the_start_of_a_tail_are_counted_as_the_bytes_they_were() {
        // Two stray bytes of a character are two U+FFFD (6 bytes) for two on the wire.
        assert_eq!(consumed("\u{fffd}\u{fffd}abc", true), 5);
        assert_eq!(consumed("abc", true), 3);
        // Only the first piece starts inside a character.
        assert_eq!(consumed("\u{fffd}abc", false), 6);
    }

    #[test]
    fn vt_becomes_rows_of_text_and_colour() {
        let vt = "\x1b[0m\x1b[44m      \x1b[0m|\r\n\x1b[0m\x1b[48;5;236m  bg  \x1b[74X\x1b[74C\x1b[0m\r\nend\x1b[51C  ";
        let n = normalize_vt(vt);
        assert!(!n.contains('\r') && !n.contains("\x1b[74X") && !n.contains("\x1b[51C"));
        let rows: Vec<&str> = n.split('\n').collect();
        assert_eq!(rows.len(), 3);
        assert_eq!(
            rows[1],
            format!("\x1b[0m\x1b[48;5;236m  bg  {}\x1b[0m", " ".repeat(74))
        );
        assert_eq!(rows[2], format!("end{}  ", " ".repeat(51)));
    }

    #[test]
    fn colours_survive_untouched() {
        let s = "\x1b[0m\x1b[1m\x1b[38;5;2mok\x1b[0m";
        assert_eq!(normalize_vt(s), s);
    }

    #[test]
    fn the_last_rows_are_kept_and_a_cut_front_row_is_dropped() {
        let (rows, dropped) = last_lines("a\nb\nc\nd", 2, false);
        assert_eq!((rows, dropped), (vec!["c", "d"], true));
        let (rows, dropped) = last_lines("rtial\nb\nc\n", 5, true);
        assert_eq!((rows, dropped), (vec!["b", "c"], false));
    }

    #[test]
    fn the_revision_changes_with_the_text_and_fits_53_bits() {
        assert_ne!(revision("a"), revision("b"));
        assert_eq!(revision("a"), revision("a"));
        assert!(revision("anything at all") < 1 << 53);
    }
}
