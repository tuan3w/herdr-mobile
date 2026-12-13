//! The first paint of `terminal.attach` as rows of coloured text.
//!
//! A fresh viewer is sent bytes that repaint the terminal: a soft reset and mode
//! switches, a clear, the scrollback asked for (main screen only), then the
//! screen as the core's own formatter writes it: rows ended `\r\n`, colours as
//! SGR, blank cells as `CSI n C`, erased ones as `CSI n X`, never a cursor
//! move inside the text. Last come the cursor, the title, and `CSI ? 9001 l|h`,
//! which ends the paint (measured on herdr-core 0.1.23: `docs/ARCHITECTURE.md`).
//! A paint is cut into its parts at the clears the core puts between them, and
//! each part is read as rows the way the app reads a herdr `ansi` read.

/// What ends a first paint: the core's report of the win32-input mode.
const PAINT_END: [&[u8]; 2] = [b"\x1b[?9001l", b"\x1b[?9001h"];
/// The clear that starts the paint, and again the screen after its history.
const CLEAR: &[u8] = b"\x1b[H\x1b[2J";
/// Entering the alternate screen: what follows is the whole picture, with no history.
const ALT_SCREEN: &[u8] = b"\x1b[?1049h";

/// The most blank cells one `CSI n C` is taken for (a terminal is at most 65535
/// wide, and a screen shows far less).
const MAX_BLANKS: usize = 1000;
/// The most text kept from one paint.
const MAX_ROWS_BYTES: usize = 64 << 20;

/// Where a first paint ends in `bytes`, if it has.
#[must_use]
pub fn paint_end(bytes: &[u8]) -> Option<usize> {
    PAINT_END
        .iter()
        .filter_map(|m| bytes.windows(m.len()).position(|w| w == *m))
        .min()
}

fn find(hay: &[u8], needle: &[u8]) -> Option<usize> {
    hay.windows(needle.len()).position(|w| w == needle)
}

fn rfind(hay: &[u8], needle: &[u8]) -> Option<usize> {
    hay.windows(needle.len()).rposition(|w| w == needle)
}

/// A paint's scrollback rows and screen rows, colours kept.
#[derive(Debug, Default, PartialEq, Eq)]
pub struct Painted {
    pub history: Vec<String>,
    pub screen: Vec<String>,
}

/// Cuts a paint (up to [`paint_end`]) into scrollback and screen.
#[must_use]
pub fn parse_paint(paint: &[u8]) -> Painted {
    // A full-screen program: its screen is the picture and nothing is above it.
    if let Some(alt) = rfind(paint, ALT_SCREEN) {
        return Painted {
            history: Vec::new(),
            screen: rows(cut_extras(&paint[alt + ALT_SCREEN.len()..])),
        };
    }
    let Some(first) = find(paint, CLEAR) else {
        return Painted {
            history: Vec::new(),
            screen: rows(cut_extras(paint)),
        };
    };
    let after_first = first + CLEAR.len();
    // With scrollback there is a second clear: the history, padded with blank
    // lines so it scrolls off, ends where the screen's own clear begins.
    match rfind(&paint[after_first..], CLEAR) {
        Some(second) => Painted {
            history: trim_blank_tail(rows(&paint[after_first..after_first + second])),
            screen: rows(cut_extras(&paint[after_first + second + CLEAR.len()..])),
        },
        None => Painted {
            history: Vec::new(),
            screen: rows(cut_extras(&paint[after_first..])),
        },
    }
}

/// The screen's rows without what the core adds after them: the scroll region
/// (`CSI t;b r`), the cursor (`CSI row;col H`) and, when the cursor sits past
/// the last column, the last character printed once more to say so. None of it
/// is on the screen, and none of it comes before a row's end.
fn cut_extras(screen: &[u8]) -> &[u8] {
    let mut i = 0;
    while i < screen.len() {
        if screen[i] == 0x1b && screen.get(i + 1) == Some(&b'[') {
            let mut j = i + 2;
            while j < screen.len() && (0x30..=0x3f).contains(&screen[j]) {
                j += 1;
            }
            let has_params = j > i + 2;
            while j < screen.len() && (0x20..=0x2f).contains(&screen[j]) {
                j += 1;
            }
            match screen.get(j) {
                Some(b'H' | b'f') if has_params => return &screen[..i],
                Some(b'r') => return &screen[..i],
                _ => {}
            }
            i = j.max(i + 1);
        } else {
            i += 1;
        }
    }
    screen
}

fn trim_blank_tail(mut rows: Vec<String>) -> Vec<String> {
    while rows.last().is_some_and(|r| is_blank(r)) {
        rows.pop();
    }
    rows
}

/// Whether a row shows nothing: no text but spaces, whatever its colours.
#[must_use]
pub fn is_blank(row: &str) -> bool {
    let mut chars = row.chars().peekable();
    while let Some(c) = chars.next() {
        if c == '\x1b' {
            // SGR only (`rows` keeps nothing else): skip to its final byte.
            for n in chars.by_ref() {
                if n.is_ascii_alphabetic() {
                    break;
                }
            }
        } else if !c.is_whitespace() {
            return false;
        }
    }
    true
}

/// Rows of text with SGR colours from formatter output; everything else the
/// formatter or the core wrote (modes, clears, tab stops, cursor moves, titles)
/// is dropped, `CSI n C` becomes n spaces and `CSI n X` goes.
fn rows(vt: &[u8]) -> Vec<String> {
    let mut out: Vec<u8> = Vec::with_capacity(vt.len());
    let mut i = 0;
    while i < vt.len() {
        let b = vt[i];
        match b {
            0x1b => i = escape(vt, i, &mut out),
            b'\r' | 0x18 => i += 1,
            _ => {
                out.push(b);
                i += 1;
            }
        }
    }
    // Text is text: a stray control character (a NUL, a bell, the one-byte CSI
    // of the C1 range) is something a renderer might act on, so none is kept.
    let text: String = String::from_utf8_lossy(&out)
        .chars()
        .filter(|c| !c.is_control() || matches!(c, '\n' | '\t' | '\x1b'))
        .collect();
    let mut rows: Vec<String> = text.split('\n').map(str::to_string).collect();
    // The text ends with the row's own end, not with an empty row of its own.
    if rows.last().is_some_and(String::is_empty) {
        rows.pop();
    }
    rows
}

/// Handles the escape sequence at `vt[i]` and returns where the next byte is.
fn escape(vt: &[u8], i: usize, out: &mut Vec<u8>) -> usize {
    match vt.get(i + 1) {
        // CSI: parameters, intermediates, one final byte.
        Some(b'[') => {
            let mut j = i + 2;
            while j < vt.len() && (0x30..=0x3f).contains(&vt[j]) {
                j += 1;
            }
            let params_end = j;
            while j < vt.len() && (0x20..=0x2f).contains(&vt[j]) {
                j += 1;
            }
            let Some(&last) = vt.get(j) else {
                return vt.len();
            };
            let params = &vt[i + 2..params_end];
            match last {
                b'm' if vt[params_end..j].is_empty() && !params.starts_with(b"?") => {
                    out.extend_from_slice(&vt[i..=j]);
                }
                b'C' if vt[params_end..j].is_empty() => {
                    let n: usize = std::str::from_utf8(params)
                        .ok()
                        .and_then(|s| s.parse().ok())
                        .unwrap_or(1);
                    // A cell count is the program's word, and a paint is only as
                    // long as the terminal is wide: more than a screen's width, or
                    // more output than any real paint, is not blank space to keep.
                    if out.len() < MAX_ROWS_BYTES {
                        out.extend(std::iter::repeat_n(b' ', n.min(MAX_BLANKS)));
                    }
                }
                _ => {}
            }
            j + 1
        }
        // OSC, DCS, APC, PM, SOS: a string ended by BEL or ST.
        Some(b']' | b'P' | b'_' | b'^' | b'X') => {
            let mut j = i + 2;
            while j < vt.len() {
                if vt[j] == 0x07 {
                    return j + 1;
                }
                if vt[j] == 0x1b && vt.get(j + 1) == Some(&b'\\') {
                    return j + 2;
                }
                j += 1;
            }
            vt.len()
        }
        // `ESC H` (tab stop), `ESC ( B` (charset): intermediates, then a final byte.
        Some(_) => {
            let mut j = i + 1;
            while j < vt.len() && (0x20..=0x2f).contains(&vt[j]) {
                j += 1;
            }
            (j + 1).min(vt.len())
        }
        None => vt.len(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const RESET: &str =
        "\x18\x1b[!p\x1b[?2026l\x1b[?1049l\x1b[H\x1b[2J\x1b[3g\x1b[9G\x1bH\x1b[17G\x1bH";

    fn paint(parts: &[&str]) -> Vec<u8> {
        parts.concat().into_bytes()
    }

    #[test]
    fn a_paint_without_history_is_its_screen_in_colour() {
        let p = paint(&[
            RESET,
            "\x1b[H\x1b[0m\x1b[38;5;1mred\x1b[0m plain\r\n\x1b[0m\x1b[1m\x1b[48;5;4mbold\x1b[0m\x1b[3C\x1b[4Xend",
            "\x1b[73;1H\x1b[0m\x1b]2;title\x1b\\\x1b[?9001l",
        ]);
        let end = paint_end(&p).expect("end");
        let painted = parse_paint(&p[..end]);
        assert!(painted.history.is_empty());
        assert_eq!(
            painted.screen,
            [
                "\x1b[0m\x1b[38;5;1mred\x1b[0m plain",
                "\x1b[0m\x1b[1m\x1b[48;5;4mbold\x1b[0m   end"
            ]
        );
    }

    #[test]
    fn scrollback_comes_before_the_screens_own_clear() {
        let p = paint(&[
            RESET,
            "old 1\r\nold 2\x1b[0m\r\n\n\n\n\n\x1b[H\x1b[2J",
            "\x1b[3g\x1b[9G\x1bH\x1b[Hnew 1\r\nnew 2\x1b[3;1H\x1b[?9001h",
        ]);
        let end = paint_end(&p).expect("end");
        let painted = parse_paint(&p[..end]);
        assert_eq!(painted.history, ["old 1", "old 2\x1b[0m"]);
        assert_eq!(painted.screen, ["new 1", "new 2"]);
    }

    #[test]
    fn a_full_screen_programs_picture_has_no_history_above_it() {
        let p = paint(&[
            RESET,
            "shell line\r\n\x1b[0m\r\n\n\x1b[H\x1b[2J",
            "\x1b[?1049h\x1b[!p\x1b[Hvim line\x1b[1;1H\x1b[?9001l",
        ]);
        let end = paint_end(&p).expect("end");
        let painted = parse_paint(&p[..end]);
        assert!(painted.history.is_empty());
        assert_eq!(painted.screen, ["vim line"]);
    }

    #[test]
    fn what_the_core_adds_after_the_rows_is_not_a_row() {
        // The cursor is past the last column: the core prints that character once more.
        let p = paint(&[
            RESET,
            "\x1b[Htab     here\x1b[2;5r\x1b[5;12He\x1b[0m\x1b]2;t\x1b\\\x1b[?9001l",
        ]);
        let end = paint_end(&p).expect("end");
        assert_eq!(parse_paint(&p[..end]).screen, ["tab     here"]);
        // A cursor move with no numbers is the paint's own start of the screen, not an end.
        assert_eq!(cut_extras(b"\x1b[Hab\x1b[3;1Hz"), b"\x1b[Hab");
    }

    #[test]
    fn a_paint_is_not_over_until_its_marker_and_live_output_after_it_is_not_part_of_it() {
        assert_eq!(paint_end(b"half a pai"), None);
        let both = b"paint\x1b[?9001lmore output";
        assert_eq!(paint_end(both), Some(5));
    }

    #[test]
    fn rows_that_show_nothing_are_blank_whatever_their_colour_codes() {
        assert!(is_blank("\x1b[0m   \x1b[48;5;4m \x1b[0m"));
        assert!(!is_blank("\x1b[0m a"));
    }

    #[test]
    fn wide_text_and_unicode_pass_through() {
        let p = paint(&[RESET, "h\u{e9}llo \u{4e0a}\u{1f600}\r\nx\x1b[?9001l"]);
        let end = paint_end(&p).expect("end");
        assert_eq!(
            parse_paint(&p[..end]).screen,
            ["h\u{e9}llo \u{4e0a}\u{1f600}", "x"]
        );
    }

    // ---- fuzz: the paint is the core's bytes, and a bad core must not take the helper down ----

    use crate::backend::testrng::Rng;

    /// Pieces that make a parser's life hard: escapes cut short, markers in the
    /// wrong place, bytes that are not UTF-8, huge counts.
    const PIECES: &[&[u8]] = &[
        b"\x1b",
        b"\x1b[",
        b"\x1b]",
        b"\x1bP",
        b"\x1b_",
        b"\x1b\\",
        b"\x07",
        b"\x18",
        b"\r",
        b"\n",
        b"\r\n",
        b"\x1b[H\x1b[2J",
        b"\x1b[?1049h",
        b"\x1b[?9001l",
        b"\x1b[?9001h",
        b"\x1b[0m",
        b"\x1b[1;38;5;208m",
        b"\x1b[48;2;1;2;3m",
        b"\x1b[999999999999C",
        b"\x1b[5C",
        b"\x1b[3X",
        b"\x1b[?25l",
        b"\x1bH",
        b"\x1b(B",
        b"\x1b[3;1H",
        b"\x1b[ q",
        b"\x1b[m",
        b"\x1b[;;m",
        b"\x1b[38:2::1:2:3m",
        b"[",
        b"]",
        b"m",
        b";",
        b"0",
        b"9",
        b"a",
        b"z",
        b" ",
        b"\xff",
        b"\xc3",
        b"\xe4\xb8",
        b"\xf0\x9f\x98\x80",
        b"h\xc3\xa9llo",
        b"\x00",
        b"\x7f",
    ];

    fn noise(rng: &mut Rng) -> Vec<u8> {
        let mut out = Vec::new();
        for _ in 0..rng.below(60) {
            if rng.chance(8) {
                out.push((rng.next() & 0xff) as u8);
            } else {
                out.extend_from_slice(rng.pick(PIECES));
            }
        }
        out
    }

    /// What a row may hold: text, and colour codes whole (`ESC [ params m`).
    fn row_is_clean(row: &str) -> Result<(), String> {
        let mut chars = row.chars().peekable();
        while let Some(c) = chars.next() {
            if c == '\x1b' {
                if chars.next() != Some('[') {
                    return Err("an escape that is not a CSI".into());
                }
                let mut closed = false;
                for n in chars.by_ref() {
                    if n == 'm' {
                        closed = true;
                        break;
                    }
                    if !(n.is_ascii_digit() || matches!(n, ';' | ':' | '<' | '=' | '>')) {
                        return Err(format!("{n:?} inside a colour code"));
                    }
                }
                if !closed {
                    return Err("a colour code that never ends".into());
                }
            } else if c.is_control() && c != '\t' {
                return Err(format!("control character {c:?}"));
            }
        }
        Ok(())
    }

    #[test]
    fn fuzz_any_bytes_become_clean_rows_and_never_a_panic() {
        for seed in 0..4000u64 {
            let mut rng = Rng::new(seed);
            let bytes = noise(&mut rng);
            let painted = parse_paint(&bytes);
            for row in painted.history.iter().chain(&painted.screen) {
                if let Err(why) = row_is_clean(row) {
                    panic!("seed {seed}: {why} in {row:?} from {bytes:?}");
                }
                // The blank test agrees with its oracle: nothing visible once the colours are gone.
                let bare: String = {
                    let mut out = String::new();
                    let mut it = row.chars();
                    while let Some(c) = it.next() {
                        if c == '\x1b' {
                            for n in it.by_ref() {
                                if n == 'm' {
                                    break;
                                }
                            }
                        } else {
                            out.push(c);
                        }
                    }
                    out
                };
                assert_eq!(
                    is_blank(row),
                    bare.trim().is_empty(),
                    "seed {seed}: {row:?}"
                );
            }
            // The end of a paint is one of the two markers, whichever comes first,
            // and what is cut at it is never longer than what came in.
            if let Some(end) = paint_end(&bytes) {
                assert!(end <= bytes.len());
                assert!(bytes[end..].starts_with(b"\x1b[?9001"), "seed {seed}");
                let _ = parse_paint(&bytes[..end]);
            }
        }
    }

    #[test]
    fn fuzz_a_paint_cut_anywhere_is_still_rows() {
        let whole = paint(&[
            RESET,
            "h\r\nistory\x1b[0m\r\n\n\x1b[H\x1b[2J\x1b[H\x1b[1mbold\x1b[0m\x1b[4C|\r\n\x1b[48;5;4mx\x1b[3;1H\x1b[?9001l",
        ]);
        for cut in 0..=whole.len() {
            let painted = parse_paint(&whole[..cut]);
            for row in painted.history.iter().chain(&painted.screen) {
                row_is_clean(row).unwrap_or_else(|why| panic!("cut {cut}: {why} in {row:?}"));
            }
        }
    }

    #[test]
    fn a_huge_blank_count_cannot_make_a_huge_paint() {
        let mut p = Vec::new();
        for _ in 0..200_000 {
            p.extend_from_slice(b"\x1b[99999C");
        }
        let painted = parse_paint(&p);
        let total: usize = painted.screen.iter().map(String::len).sum();
        assert!(total <= MAX_ROWS_BYTES + MAX_BLANKS, "{total}");
    }
}
