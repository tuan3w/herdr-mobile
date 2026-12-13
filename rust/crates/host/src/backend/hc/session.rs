//! The session log of an omp or Codex terminal, found the way herdr's hook would report it.
//!
//! herdr learns an agent's session from the agent itself (`pane.report_agent_session`);
//! herdr-core has no such channel, so the phone would see a bare pane and could not
//! offer its chat. Both agents keep their session file open for writing, so the open
//! files of the foreground process name it:
//!
//! - omp: `<agent dir>/sessions/<cwd folder>/<time>_<id>.jsonl`. Files of subagents sit
//!   one folder deeper (`<time>_<id>/<Name>.jsonl`) and are not the pane's chat.
//! - Codex: `<codex home>/sessions/YYYY/MM/DD/rollout-<time>-<id>.jsonl`.
//!
//! Linux reads `/proc/<pid>/fd`; macOS, which has no `/proc`, asks `lsof`.

use serde_json::{json, Value};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

/// The `source` of a session this host found, as herdr's own hooks name theirs.
const SOURCE: &str = "herdr-mobile";

/// How soon `lsof` may be asked again about one terminal: it takes tens of
/// milliseconds, and the events that ask come in bursts.
const LSOF_EVERY: Duration = Duration::from_secs(3);

/// How the open files of a process are listed.
pub enum Finder {
    /// `/proc` of this machine, or a stand-in for tests.
    Procfs(PathBuf),
    /// `lsof -p`: when each terminal was last asked about.
    Lsof(HashMap<String, Instant>),
}

impl Finder {
    /// The way this machine lists a process's open files, if it has one.
    #[must_use]
    pub fn for_this_machine() -> Option<Self> {
        if Path::new("/proc/self/fd").is_dir() {
            Some(Self::Procfs(PathBuf::from("/proc")))
        } else if cfg!(target_os = "macos") {
            Some(Self::Lsof(HashMap::new()))
        } else {
            None
        }
    }

    /// The files process `pid` holds open. None: it could not be asked just now.
    fn open_files(&mut self, address: &str, pid: u64) -> Option<Vec<PathBuf>> {
        match self {
            Self::Procfs(root) => {
                let fds = std::fs::read_dir(root.join(pid.to_string()).join("fd")).ok()?;
                Some(
                    fds.filter_map(Result::ok)
                        .filter_map(|fd| std::fs::read_link(fd.path()).ok())
                        .collect(),
                )
            }
            Self::Lsof(asked) => {
                let now = Instant::now();
                if asked
                    .get(address)
                    .is_some_and(|at| now.duration_since(*at) < LSOF_EVERY)
                {
                    return None;
                }
                asked.insert(address.to_string(), now);
                Some(parse_lsof(&run_lsof(pid)?))
            }
        }
    }
}

/// The longest `lsof` is waited for: the core's events wait behind it.
const LSOF_DEADLINE: Duration = Duration::from_secs(2);

/// What `lsof -Fn -p <pid>` prints, or None when it is missing, fails or is too slow
/// (it is then killed: it is a process this started).
fn run_lsof(pid: u64) -> Option<String> {
    let mut child = Command::new("lsof")
        .args(["-nP", "-Fn", "-p", &pid.to_string()])
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .ok()?;
    let mut stdout = child.stdout.take()?;
    let (tx, rx) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        let mut out = Vec::new();
        let _ = std::io::Read::read_to_end(&mut stdout, &mut out);
        let _ = tx.send(out);
    });
    let out = rx.recv_timeout(LSOF_DEADLINE);
    if out.is_err() {
        let _ = child.kill();
    }
    let _ = child.wait();
    Some(String::from_utf8_lossy(&out.ok()?).into_owned())
}

/// The file names of `lsof -Fn` output: one `n<path>` line each.
fn parse_lsof(out: &str) -> Vec<PathBuf> {
    out.lines()
        .filter_map(|l| l.strip_prefix('n'))
        .map(PathBuf::from)
        .collect()
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Agent {
    Omp,
    Codex,
}

impl Agent {
    fn name(self) -> &'static str {
        match self {
            Self::Omp => "omp",
            Self::Codex => "codex",
        }
    }

    /// Which of these agents the foreground program of a terminal is.
    fn of(foreground: &Value) -> Option<Self> {
        let base = |s: &str| s.rsplit('/').next().unwrap_or(s).to_string();
        [foreground["name"].as_str(), foreground["argv"][0].as_str()]
            .into_iter()
            .flatten()
            .find_map(|s| match base(s).as_str() {
                "omp" => Some(Self::Omp),
                "codex" => Some(Self::Codex),
                _ => None,
            })
    }

    /// Whether `path` is this agent's own session log (not a subagent's).
    fn is_log(self, path: &Path) -> bool {
        if !path.is_absolute() || !path.extension().is_some_and(|e| e == "jsonl") {
            return false;
        }
        let named = |p: &Path, n: &str| p.file_name().is_some_and(|f| f == n);
        let up = |n: usize| path.ancestors().nth(n);
        match self {
            // sessions/<folder>/<file>.jsonl
            Self::Omp => up(2).is_some_and(|p| named(p, "sessions")),
            // sessions/YYYY/MM/DD/rollout-*.jsonl
            Self::Codex => {
                path.file_name()
                    .and_then(|f| f.to_str())
                    .is_some_and(|f| f.starts_with("rollout-"))
                    && up(4).is_some_and(|p| named(p, "sessions"))
            }
        }
    }
}

/// Sets or clears the `agent_session` of a terminal `record` from what its
/// foreground process holds open. Runs on every change of the terminal's
/// foreground, status or turn: an agent opens another file when its session
/// changes (`/new`, resume), and a terminal that runs neither has none.
///
/// A process that could not be asked just now (throttled, or gone) leaves the
/// session as it was.
pub fn link(record: &mut Value, finder: &mut Finder) {
    let address = record["address"].as_str().unwrap_or("").to_string();
    let found = Agent::of(&record["foreground"]).zip(record["foreground"]["pid"].as_u64());
    let session = match found {
        None => None,
        Some((agent, pid)) => {
            let Some(files) = finder.open_files(&address, pid) else {
                return;
            };
            // A Codex subagent has a rollout file of its own, named later than the
            // main session's: the earliest is the chat. omp's newest is the live one.
            let logs = files.into_iter().filter(|p| agent.is_log(p));
            match agent {
                Agent::Omp => logs.max(),
                Agent::Codex => logs.min(),
            }
            .and_then(|p| p.to_str().map(str::to_string))
                .map(|value| {
                    json!({"source": SOURCE, "agent": agent.name(), "kind": "path", "value": value})
                })
        }
    };
    let Some(record) = record.as_object_mut() else {
        return;
    };
    match session {
        Some(s) => {
            record.insert("agent_session".into(), s);
        }
        None => {
            record.remove("agent_session");
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::symlink;

    /// A fake `/proc` where process `pid` holds `files` open.
    fn proc_with(pid: u64, files: &[&str]) -> (tempfile::TempDir, Finder) {
        let root = tempfile::tempdir().expect("tempdir");
        let fd = root.path().join(pid.to_string()).join("fd");
        std::fs::create_dir_all(&fd).expect("fd dir");
        for (i, f) in files.iter().enumerate() {
            symlink(f, fd.join(i.to_string())).expect("symlink");
        }
        let finder = Finder::Procfs(root.path().to_path_buf());
        (root, finder)
    }

    fn terminal(pid: u64, program: &str) -> Value {
        json!({"address": "t1", "foreground": {"pid": pid, "name": program, "argv": [program]}})
    }

    const OMP: &str = "/home/me/.omp/agent/sessions/--work--/2026-12-13T10-02-27-631Z_01a2.jsonl";
    const CODEX: &str =
        "/home/me/.codex/sessions/2026/12/13/rollout-2026-12-13T10-02-27-0190aa.jsonl";

    #[test]
    fn the_session_file_omp_holds_open_is_the_chat_and_a_subagents_is_not() {
        let (_root, mut finder) = proc_with(
            7,
            &[
                "/dev/null",
                "/home/me/.omp/agent/sessions/--work--/2026-12-13T10-02-27-631Z_01a2/Driver.jsonl",
                OMP,
            ],
        );
        let mut t = terminal(7, "omp");
        link(&mut t, &mut finder);
        assert_eq!(
            t["agent_session"],
            json!({"source": "herdr-mobile", "agent": "omp", "kind": "path", "value": OMP})
        );
    }

    #[test]
    fn the_rollout_file_codex_holds_open_is_the_chat() {
        let (_root, mut finder) = proc_with(7, &[OMP, CODEX, "/home/me/.codex/log/codex-tui.log"]);
        let mut t = terminal(7, "codex");
        link(&mut t, &mut finder);
        assert_eq!(
            t["agent_session"],
            json!({"source": "herdr-mobile", "agent": "codex", "kind": "path", "value": CODEX})
        );
    }

    #[test]
    fn a_new_session_replaces_the_old_and_a_program_that_is_neither_has_none() {
        let mut t = terminal(7, "omp");
        link(&mut t, &mut proc_with(7, &[OMP]).1);
        let newer = "/home/me/.omp/agent/sessions/--work--/2026-12-14T09-00-00-000Z_01b3.jsonl";
        link(&mut t, &mut proc_with(7, &[newer]).1);
        assert_eq!(t["agent_session"]["value"], newer);

        t["foreground"] = json!({"pid": 7, "name": "bash", "argv": ["bash"]});
        link(&mut t, &mut proc_with(7, &[OMP]).1);
        assert!(t.get("agent_session").is_none());
    }

    #[test]
    fn an_agent_that_has_not_opened_a_session_yet_or_is_gone_has_none() {
        let mut t = terminal(7, "omp");
        link(&mut t, &mut proc_with(7, &["/dev/null"]).1);
        assert!(t.get("agent_session").is_none());
        link(&mut t, &mut proc_with(8, &[OMP]).1);
        assert!(t.get("agent_session").is_none());
    }

    #[test]
    fn a_terminal_that_cannot_be_asked_just_now_keeps_its_session() {
        let mut t = terminal(7, "omp");
        link(&mut t, &mut proc_with(7, &[OMP]).1);
        let mut asked = HashMap::new();
        asked.insert("t1".to_string(), Instant::now());
        link(&mut t, &mut Finder::Lsof(asked));
        assert_eq!(t["agent_session"]["value"], OMP);
    }

    #[test]
    fn codex_chat_is_the_main_rollout_not_a_subagents_later_one() {
        let sub = "/home/me/.codex/sessions/2026/12/13/rollout-2026-12-13T10-30-00-0190bb.jsonl";
        let (_root, mut finder) = proc_with(7, &[sub, CODEX]);
        let mut t = terminal(7, "codex");
        link(&mut t, &mut finder);
        assert_eq!(t["agent_session"]["value"], CODEX);
    }

    #[test]
    fn lsof_output_gives_the_open_files() {
        let out = "p4242\nfcwd\nn/work\nf9\nn/home/me/.omp/agent/sessions/--work--/a_b.jsonl\nf10\nn(deleted)\n";
        assert_eq!(
            parse_lsof(out),
            [
                PathBuf::from("/work"),
                PathBuf::from("/home/me/.omp/agent/sessions/--work--/a_b.jsonl"),
                PathBuf::from("(deleted)"),
            ]
        );
        assert!(Agent::Omp.is_log(Path::new("/home/me/.omp/agent/sessions/--work--/a_b.jsonl")));
        assert!(!Agent::Omp.is_log(Path::new("(deleted)")));
    }
}
