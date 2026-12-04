//! The app's key names (`esc`, `ctrl+c`, `shift+tab`, `3`) as rex's `client.key`
//! key objects. Why `client.key` and not a `write` of raw bytes: it respects the
//! terminal's current key modes (application cursor keys, the kitty protocol)
//! the way a keyboard would.
//!
//! Measured on rex 0.1.0-preview.21 (docs/research/rex/spike.md): rex names
//! keys the W3C way (`arrow_up`, `key_g`, `digit_1`); a printable key needs
//! its `text` or it types nothing; a key with ctrl or alt carries no `text`
//! and its unshifted code point.

use serde_json::{json, Value};

/// A named key: rex's name and the character it types, if any.
fn named(name: &str) -> Option<(&'static str, &'static str, u32)> {
    Some(match name {
        "esc" | "escape" => ("escape", "", 27),
        "enter" | "return" => ("enter", "", 13),
        "tab" => ("tab", "", 9),
        "backspace" => ("backspace", "", 8),
        "space" => ("space", " ", 32),
        "up" => ("arrow_up", "", 0),
        "down" => ("arrow_down", "", 0),
        "left" => ("arrow_left", "", 0),
        "right" => ("arrow_right", "", 0),
        "home" => ("home", "", 0),
        "end" => ("end", "", 0),
        "pageup" | "page_up" => ("page_up", "", 0),
        "pagedown" | "page_down" => ("page_down", "", 0),
        "delete" | "del" => ("delete", "", 0),
        "insert" => ("insert", "", 0),
        "f1" => ("f1", "", 0),
        "f2" => ("f2", "", 0),
        "f3" => ("f3", "", 0),
        "f4" => ("f4", "", 0),
        "f5" => ("f5", "", 0),
        "f6" => ("f6", "", 0),
        "f7" => ("f7", "", 0),
        "f8" => ("f8", "", 0),
        "f9" => ("f9", "", 0),
        "f10" => ("f10", "", 0),
        "f11" => ("f11", "", 0),
        "f12" => ("f12", "", 0),
        _ => return None,
    })
}

/// A single printable character: (rex key, shifted?).
fn printable(c: char) -> Option<(String, bool)> {
    let punct = |k: &str, shifted: bool| Some((k.to_string(), shifted));
    match c {
        'a'..='z' => Some((format!("key_{c}"), false)),
        'A'..='Z' => Some((format!("key_{}", c.to_ascii_lowercase()), true)),
        '0'..='9' => Some((format!("digit_{c}"), false)),
        '-' => punct("minus", false),
        '=' => punct("equal", false),
        '[' => punct("bracket_left", false),
        ']' => punct("bracket_right", false),
        '\\' => punct("backslash", false),
        ';' => punct("semicolon", false),
        '\'' => punct("quote", false),
        ',' => punct("comma", false),
        '.' => punct("period", false),
        '/' => punct("slash", false),
        '`' => punct("backquote", false),
        _ => None,
    }
}

/// The `key` object of `client.key` for the app's key name, or `None` for a
/// name rex cannot be told. `mods` are `+`-joined in rex's order (shift, ctrl,
/// alt, super).
#[must_use]
pub fn key_object(name: &str) -> Option<Value> {
    let parts: Vec<&str> = if name == "+" {
        vec!["+"]
    } else {
        name.split('+').collect()
    };
    let (last, mods) = parts.split_last()?;
    let (mut shift, mut ctrl, mut alt, mut sup) = (false, false, false, false);
    for m in mods {
        match m.to_ascii_lowercase().as_str() {
            "shift" => shift = true,
            "ctrl" | "control" => ctrl = true,
            "alt" | "option" | "meta" => alt = true,
            "super" | "cmd" | "win" => sup = true,
            _ => return None,
        }
    }
    let lower = last.to_ascii_lowercase();
    let (key, mut text, unshifted): (String, String, u32) = if let Some((k, t, cp)) = named(&lower)
    {
        (k.to_string(), t.to_string(), cp)
    } else {
        let mut chars = last.chars();
        let c = chars.next().filter(|_| chars.next().is_none())?;
        let (k, upper) = printable(c)?;
        shift |= upper;
        (k, c.to_string(), c.to_ascii_lowercase() as u32)
    };
    // A held modifier (other than shift) types no character of its own.
    if ctrl || alt || sup {
        text.clear();
    }
    if key == "tab" && shift {
        text.clear();
    }
    let mods: Vec<&str> = [
        (shift, "shift"),
        (ctrl, "ctrl"),
        (alt, "alt"),
        (sup, "super"),
    ]
    .into_iter()
    .filter_map(|(on, n)| on.then_some(n))
    .collect();
    Some(json!({
        "key": key, "mods": mods.join("+"), "consumed_mods": "", "text": text,
        "unshifted_codepoint": unshifted, "composing": false, "action": "press",
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn k(name: &str) -> Value {
        key_object(name).unwrap_or_else(|| panic!("no key for {name}"))
    }

    #[test]
    fn the_keys_the_app_sends_all_resolve() {
        for name in [
            "esc",
            "up",
            "down",
            "left",
            "right",
            "enter",
            "space",
            "tab",
            "shift+tab",
            "ctrl+c",
            "ctrl+d",
            "ctrl+u",
            "1",
            "9",
            "y",
            "alt+b",
            "backspace",
            "pageup",
            "f5",
        ] {
            assert!(key_object(name).is_some(), "{name}");
        }
    }

    #[test]
    fn shapes_match_what_rex_typed_in_the_spike() {
        assert_eq!(k("esc")["key"], "escape");
        assert_eq!(k("up")["key"], "arrow_up");
        assert_eq!(k("up")["text"], "");
        assert_eq!(k("shift+tab")["key"], "tab");
        assert_eq!(k("shift+tab")["mods"], "shift");
        assert_eq!(k("3")["key"], "digit_3");
        assert_eq!(k("3")["text"], "3");
        assert_eq!(k("space")["text"], " ");
        let c = k("ctrl+c");
        assert_eq!(
            (c["key"].clone(), c["mods"].clone(), c["text"].clone()),
            (json!("key_c"), json!("ctrl"), json!(""))
        );
        assert_eq!(c["unshifted_codepoint"], 99);
    }

    #[test]
    fn a_capital_is_shifted_and_types_itself() {
        let g = k("G");
        assert_eq!(
            (g["key"].clone(), g["mods"].clone(), g["text"].clone()),
            (json!("key_g"), json!("shift"), json!("G"))
        );
        assert_eq!(g["unshifted_codepoint"], 103);
    }

    #[test]
    fn modifiers_join_in_rexs_order() {
        assert_eq!(k("alt+ctrl+shift+x")["mods"], "shift+ctrl+alt");
    }

    #[test]
    fn an_unknown_key_has_no_object() {
        assert!(key_object("hyper+x").is_none());
        assert!(key_object("ctrl+").is_none());
        assert!(key_object("").is_none());
        assert!(key_object("ab").is_none());
    }
}
