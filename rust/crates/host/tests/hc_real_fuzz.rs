//! The coloured read against a real herdr-core: a differential fuzz. Programs
//! that print random text, colours, wide characters and cursor moves run in
//! terminals of random small sizes; what the app would read with colour, once
//! its colours are removed, must be what the core's own plain read says.
//!
//! Needs a core of its own, so it is `#[ignore]`d. Start one in a session
//! of its own (it shares nothing with the person's core) and name its socket:
//!
//! ```sh
//! HC_SESSION=hmfuzz hc server start
//! HC_FUZZ_SOCKET=/run/user/$(id -u)/herdr-core/hmfuzz.sock \
//!   cargo test -p host --test hc_real_fuzz -- --ignored --nocapture
//! HC_SESSION=hmfuzz hc server stop
//! ```
//!
//! `HC_FUZZ_SEEDS` (default 60) sets how many programs run, from seed `HC_FUZZ_FROM` (default 0);
//! a failure names its seed.

mod common;

use common::{client_hello, Rng};
use host::backend::hc::HcBackend;
use host::backend::Backend;
use serde_json::{json, Value};
use std::io::{BufRead, BufReader, Write};
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

fn rpc(socket: &Path, method: &str, params: &Value) -> Result<Value, String> {
    let stream = UnixStream::connect(socket).map_err(|e| e.to_string())?;
    stream
        .set_read_timeout(Some(Duration::from_secs(30)))
        .map_err(|e| e.to_string())?;
    let line = json!({"jsonrpc": "2.0", "id": 1, "method": method, "params": params});
    (&stream)
        .write_all(format!("{line}\n").as_bytes())
        .map_err(|e| e.to_string())?;
    let mut reply = String::new();
    BufReader::new(&stream)
        .read_line(&mut reply)
        .map_err(|e| e.to_string())?;
    let v: Value = serde_json::from_str(&reply).map_err(|e| format!("{e}: {reply}"))?;
    match v.get("error") {
        Some(e) => Err(e.to_string()),
        None => Ok(v["result"].clone()),
    }
}

const WORDS: &[&str] = &[
    "hello",
    "x",
    "wide",
    "\u{65e5}\u{672c}\u{8a9e}",
    "\u{e9}",
    "\u{1f44d}",
    "\u{ff57}\u{ff49}\u{ff44}\u{ff45}",
    "a\u{301}",
    "tab\there",
    " ",
    "  ",
    "-",
    "0123456789",
    "~",
    "\u{2588}\u{2588}",
    "\u{2500}\u{2500}\u{2500}",
];
// Not here: `CSI ? 7 l` (autowrap off). With it a character at the last column
// is a cell the core's text read and its paint do not agree on (seed 106 of the
// first run: a block the paint shows and the read does not), which is the
// core's, not the reader's.
// Not here: `CSI ? 7 l` (autowrap off). With it a character at the last column
// is a cell the core's text read and its paint do not agree on (a block the
// paint shows and the read does not), which is the core's, not the reader's.
const CONTROLS: &[&str] = &[
    "\r\n",
    "\r\n",
    "\n",
    "\r",
    "\x1b[31m",
    "\x1b[1;4;38;5;200m",
    "\x1b[0m",
    "\x1b[0m",
    "\x1b[48;2;10;20;30m",
    "\x1b[7m",
    "\x1b[27m",
    "\x1b[2m",
    "\x1b[9m",
    "\x1b[2A",
    "\x1b[3B",
    "\x1b[5C",
    "\x1b[4D",
    "\x1b[1;1H",
    "\x1b[5;9H",
    "\x1b[7G",
    "\x1b[2K",
    "\x1b[K",
    "\x1b[1K",
    "\x1b[J",
    "\x1b[3X",
    "\x1b[2@",
    "\x1b[2P",
    "\x1b[L",
    "\x1b[M",
    "\x1b[2;5r",
    "\x1b[r",
    "\x1bM",
    "\x1b7",
    "\x1b8",
    "\x1b[?25l",
    "\x1b[?25h",
    "\x1b]0;a title\x07",
    "\x1b[?7h",
    "\x1b[3J",
];

/// A program's output: runs of words and controls, now and then a full-screen
/// program's picture (the alternate screen).
fn program(rng: &mut Rng, rows: usize) -> Vec<u8> {
    let mut out = String::new();
    let alt_at = rng.chance(4).then(|| rng.below(40));
    for i in 0..rng.below(80) + 5 {
        if alt_at == Some(i) {
            out.push_str("\x1b[?1049h\x1b[2J");
        }
        if rng.chance(3) {
            out.push_str(rng.pick(CONTROLS));
        } else {
            out.push_str(rng.pick(WORDS));
        }
        if rng.chance(25) {
            // Enough lines to push things into the scrollback.
            for n in 0..rows + 3 {
                out.push_str(&format!("line {n}\r\n"));
            }
        }
    }
    if alt_at.is_some() && rng.chance(2) {
        out.push_str("\x1b[?1049l");
    }
    out.into_bytes()
}

/// The text of rows without colours or trailing blanks, and no blank rows at the end.
fn plain_rows(text: &str) -> Vec<String> {
    let mut rows: Vec<String> = text
        .split('\n')
        .map(|r| {
            let mut bare = String::new();
            let mut chars = r.trim_end_matches('\r').chars();
            while let Some(c) = chars.next() {
                if c == '\x1b' {
                    for n in chars.by_ref() {
                        if n == 'm' {
                            break;
                        }
                    }
                } else {
                    bare.push(c);
                }
            }
            bare.trim_end().to_string()
        })
        .collect();
    while rows.last().is_some_and(String::is_empty) {
        rows.pop();
    }
    rows
}

fn stable_screen(socket: &Path, terminal: &str) -> Result<String, String> {
    let deadline = Instant::now() + Duration::from_secs(10);
    let mut last = String::new();
    loop {
        let now = rpc(
            socket,
            "terminal.read",
            &json!({"terminal": terminal, "lines": 0}),
        )?;
        let text = now["text"].as_str().unwrap_or("").to_string();
        if text == last && !text.is_empty() {
            return Ok(text);
        }
        if Instant::now() > deadline {
            return Ok(text);
        }
        last = text;
        std::thread::sleep(Duration::from_millis(120));
    }
}

#[test]
#[ignore = "needs a herdr-core of its own: see the file's header"]
fn fuzz_the_coloured_read_says_what_the_cores_own_read_says() {
    let Some(socket) = std::env::var_os("HC_FUZZ_SOCKET").map(PathBuf::from) else {
        panic!("HC_FUZZ_SOCKET names the socket of a core made for this");
    };
    let seeds: u64 = std::env::var("HC_FUZZ_SEEDS")
        .ok()
        .and_then(|s| s.parse().ok())
        .unwrap_or(60);
    let backend = HcBackend::with_socket(&socket).bind(&client_hello(None));
    let dir = tempfile::tempdir().expect("dir");
    let mut checked = 0;
    let from: u64 = std::env::var("HC_FUZZ_FROM")
        .ok()
        .and_then(|s| s.parse().ok())
        .unwrap_or(0);
    for seed in from..from + seeds {
        let mut rng = Rng::new(seed + 1000);
        let (cols, rows) = (rng.below(50) + 12, rng.below(12) + 5);
        let bytes = program(&mut rng, rows);
        let file = dir.path().join(format!("p{seed}"));
        std::fs::write(&file, &bytes).expect("program");
        let run = rpc(
            &socket,
            "terminal.run",
            &json!({"argv": ["sh", "-c", format!("cat {}; sleep 600", file.display())],
                "size": {"cols": cols, "rows": rows}, "no_parent": true, "no_notify": true}),
        )
        .unwrap_or_else(|e| panic!("seed {seed}: run: {e}"));
        let address = run["address"].as_str().expect("address").to_string();
        let plain = stable_screen(&socket, &address).unwrap_or_else(|e| panic!("seed {seed}: {e}"));
        // The backend learns of the terminal by its event.
        let deadline = Instant::now() + Duration::from_secs(10);
        let ansi = loop {
            let a = backend
                .call(&json!({"id": 1, "method": "pane.read",
                    "params": {"pane_id": address, "source": "visible", "format": "ansi"}}))
                .expect("call");
            if a.get("error").is_none() {
                break a;
            }
            assert!(Instant::now() < deadline, "seed {seed}: {a}");
            std::thread::sleep(Duration::from_millis(50));
        };
        let read = &ansi["result"]["read"];
        assert_eq!(read["format"], "ansi", "seed {seed}: the core painted");
        // The core's plain read joins the rows of a wrapped line and the paint keeps
        // the screen's rows, so what must agree is the text itself, in order.
        let squeeze = |text: &str| -> String {
            plain_rows(text)
                .concat()
                .chars()
                .filter(|c| !c.is_whitespace())
                .collect()
        };
        let context = || {
            format!(
                "seed {seed} ({cols}x{rows}) program {:?}",
                String::from_utf8_lossy(&bytes)
            )
        };
        // What is on the screen is the end of what the plain read gives (it may
        // also bring the rows above, when the screen is not full).
        let (screen, got) = (
            squeeze(&plain),
            squeeze(read["text"].as_str().unwrap_or("")),
        );
        if !screen.ends_with(&got) {
            eprintln!(
                "PLAIN:\n{plain}\nANSI:\n{}",
                read["text"].as_str().unwrap_or("").replace('\x1b', "<E>")
            );
        }
        assert!(
            screen.ends_with(&got),
            "visible: {got:?} is not the end of {screen:?}: {}",
            context()
        );
        // With the history, both say the same, unless a full-screen program is up
        // (its picture is all the paint has).
        let all_plain = rpc(
            &socket,
            "terminal.read",
            &json!({"terminal": address, "lines": 500}),
        )
        .unwrap_or_else(|e| panic!("seed {seed}: {e}"));
        let all_ansi = backend
            .call(&json!({"id": 2, "method": "pane.read",
                "params": {"pane_id": address, "source": "recent", "lines": 500, "format": "ansi"}}))
            .expect("call");
        let (want, got) = (
            squeeze(all_plain["text"].as_str().unwrap_or("")),
            squeeze(all_ansi["result"]["read"]["text"].as_str().unwrap_or("")),
        );
        if want != got {
            eprintln!(
                "PLAIN:\n{}\nANSI:\n{}",
                all_plain["text"].as_str().unwrap_or(""),
                all_ansi["result"]["read"]["text"]
                    .as_str()
                    .unwrap_or("")
                    .replace('\x1b', "<E>")
            );
        }
        assert_eq!(got, want, "recent: {}", context());
        checked += 1;
        let _ = rpc(&socket, "terminal.kill", &json!({"terminal": address}));
        let _ = rpc(&socket, "terminal.rm", &json!({"terminal": address}));
    }
    eprintln!("{checked} programs: the coloured read agreed with the plain one");
}
