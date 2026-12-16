//! `machines`: the machines this computer's herdr-core knows (`hc machine add`),
//! so the phone can offer to add them instead of the person typing each one.
//!
//! Read-only and argument-free: the phone sends nothing that reaches a file
//! path or a command line. Two lists are read when they exist:
//!
//! - this machine's own, `$XDG_STATE_HOME/herdr-core/default/machines.json`
//!   (else `~/.local/state/…`), each target resolved with `ssh -G`;
//! - on WSL, the Windows user's, `%LOCALAPPDATA%\herdr-core\default\machines.json`,
//!   resolved with Windows' own `ssh.exe -G`, because its aliases live in the
//!   Windows `~/.ssh/config`. A Windows machine cannot run this helper, so a
//!   WSL distro on it is where the phone reads the desktop's list from.
//!
//! `ssh -G` only prints the configuration it would use; it connects nowhere.
//! A loopback host (a WSL distro behind the Windows host's forwarded port) is
//! returned as it is: the phone swaps in the address it reached this machine at.

use crate::backend::hc::Places;
use crate::service::{Class, MethodKind, MethodSpec, Service};
use crate::session::StreamCtx;
use serde_json::{json, Value};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};
use wire::{ClientHello, ErrorCode, ServiceStatus, WireError};

/// How long one `ssh -G` or `cmd.exe` may take: Windows interop can stall.
const RUN_TIMEOUT: Duration = Duration::from_secs(5);
const WIN_SSH: &str = "/mnt/c/Windows/System32/OpenSSH/ssh.exe";
const WIN_CMD: &str = "/mnt/c/Windows/System32/cmd.exe";
const WSL_INTEROP: &str = "/proc/sys/fs/binfmt_misc/WSLInterop";

static METHODS: &[MethodSpec] = &[MethodSpec {
    name: "list",
    kind: MethodKind::Call,
    class: Class::Interactive,
    summary: "The machines herdr-core on this computer knows (`hc machine ls`), each target resolved by `ssh -G` to host, port and user. Read from this machine's herdr-core state (`$XDG_STATE_HOME`, else `~/.local/state`, `herdr-core/default/machines.json`) and, on WSL, from the Windows user's (`%LOCALAPPDATA%\\herdr-core\\default\\machines.json`, resolved with Windows' `ssh.exe`); `from` says which (`here`|`windows`). `unsupported` is set, with the reason, for a machine reached through another (a herdr-core `via`, a ProxyJump or ProxyCommand) or whose target ssh could not resolve; host/port/user are then absent. A loopback host is returned as is. No args. An empty list when there is none.",
    args_example: "{}",
    result_example: r#"{"machines":[{"name":"rei","target":"rei","from":"windows","host":"127.0.0.1","port":2222,"user":"pawan"},{"name":"vps","target":"vps","from":"here","unsupported":"reached through another machine"}]}"#,
}];

/// The `machines` service.
#[derive(Debug, Default)]
pub struct MachinesService;

impl MachinesService {
    #[must_use]
    pub fn new() -> Self {
        Self
    }
}

impl Service for MachinesService {
    fn name(&self) -> &'static str {
        "machines"
    }

    fn methods(&self) -> &'static [MethodSpec] {
        METHODS
    }

    fn availability(&self, _: &ClientHello) -> ServiceStatus {
        ServiceStatus::available()
    }

    fn open(&self, method: &str, _: &StreamCtx) -> Result<Value, WireError> {
        match method {
            "list" => Ok(json!({ "machines": list() })),
            other => Err(WireError::new(
                ErrorCode::UnknownMethod,
                format!("machines has no method {other}"),
            )),
        }
    }
}

fn list() -> Vec<Value> {
    let mut out = Vec::new();
    if let Some(state) = Places::from_env().state_home {
        out.extend(read_list(
            &state.join("herdr-core/default/machines.json"),
            "here",
            "ssh",
        ));
    }
    if Path::new(WSL_INTEROP).exists() {
        if let Some(local) = windows_local_app_data() {
            let file = local.join("herdr-core/default/machines.json");
            out.extend(read_list(&file, "windows", WIN_SSH));
        }
    }
    out
}

/// The entries of one herdr-core `machines.json`, resolved with `ssh`.
fn read_list(file: &Path, from: &str, ssh: &str) -> Vec<Value> {
    let Ok(text) = std::fs::read_to_string(file) else {
        return Vec::new();
    };
    let Ok(Value::Array(rows)) = serde_json::from_str::<Value>(&text) else {
        return Vec::new();
    };
    // Resolved side by side: each `ssh -G` may take up to RUN_TIMEOUT through
    // Windows interop, and the phone waits for the whole list.
    std::thread::scope(|scope| {
        let jobs: Vec<_> = rows
            .iter()
            .map(|row| scope.spawn(move || entry(row, from, ssh)))
            .collect();
        jobs.into_iter()
            .filter_map(|job| job.join().ok().flatten())
            .collect()
    })
}

/// One `machines.json` row with its address, or why it has none.
fn entry(row: &Value, from: &str, ssh: &str) -> Option<Value> {
    let name = row.get("name")?.as_str()?;
    let target = row.get("target")?.as_str()?;
    let via = row
        .get("via")
        .is_some_and(|v| v.as_bool() != Some(false) && !v.is_null());
    let mut entry = json!({"name": name, "target": target, "from": from});
    match resolve(ssh, target, via) {
        Ok((host, port, user)) => {
            entry["host"] = json!(host);
            entry["port"] = json!(port);
            entry["user"] = json!(user);
        }
        Err(reason) => entry["unsupported"] = json!(reason),
    }
    Some(entry)
}

/// `target`'s host, port and user as `ssh -G` resolves them.
fn resolve(ssh: &str, target: &str, via: bool) -> Result<(String, u16, String), &'static str> {
    const THROUGH: &str = "reached through another machine";
    if via {
        return Err(THROUGH);
    }
    if !safe_target(target) {
        return Err("ssh could not resolve it");
    }
    let out =
        run(Command::new(ssh).args(["-G", "--", target])).ok_or("ssh could not resolve it")?;
    parse_ssh_g(&out)
        .ok_or("ssh could not resolve it")?
        .map_err(|()| THROUGH)
}

/// Whether `target` may reach `ssh -G`. It comes from a file, not the phone,
/// but it must not read as an option to ssh, nor carry shell characters into a
/// `Match exec` `%h` (older OpenSSH, Windows' among them, passes them through:
/// CVE-2023-51385).
fn safe_target(target: &str) -> bool {
    !target.is_empty()
        && !target.starts_with('-')
        && target
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || "._-@:/[]".contains(c))
}

/// `ssh -G` output to host, port and user; `Err` when the target goes through
/// another machine.
fn parse_ssh_g(out: &str) -> Option<Result<(String, u16, String), ()>> {
    let (mut host, mut port, mut user, mut through) = (None, None, None, false);
    for line in out.lines() {
        let Some((key, value)) = line.trim().split_once(' ') else {
            continue;
        };
        match key {
            "hostname" => host = Some(value.to_string()),
            "port" => port = value.parse::<u16>().ok(),
            "user" => user = Some(value.to_string()),
            "proxyjump" | "proxycommand" if value != "none" => through = true,
            _ => {}
        }
    }
    if through {
        return Some(Err(()));
    }
    Some(Ok((host?, port?, user?)))
}

/// `%LOCALAPPDATA%` of the Windows user this WSL distro runs under, as a WSL path.
fn windows_local_app_data() -> Option<PathBuf> {
    // From a Windows folder: cmd.exe started in a `\\wsl.localhost` one warns
    // and answers from `C:\Windows`.
    let out = run(Command::new(WIN_CMD)
        .args(["/c", "echo", "%LOCALAPPDATA%"])
        .current_dir("/mnt/c"))?;
    windows_to_wsl(out.trim())
}

/// `C:\Users\me\AppData\Local` to `/mnt/c/Users/me/AppData/Local`.
// shortcut: assumes WSL's default automount root `/mnt/`; read /etc/wsl.conf if someone moves it.
fn windows_to_wsl(path: &str) -> Option<PathBuf> {
    let (drive, rest) = path.split_once(":\\")?;
    let drive = drive
        .chars()
        .next()
        .filter(|c| c.is_ascii_alphabetic() && drive.len() == 1)?;
    Some(PathBuf::from(format!(
        "/mnt/{}/{}",
        drive.to_ascii_lowercase(),
        rest.replace('\\', "/")
    )))
}

/// `cmd`'s stdout when it exits 0 within [`RUN_TIMEOUT`]; the child is killed otherwise.
fn run(cmd: &mut Command) -> Option<String> {
    let mut child = cmd
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .ok()?;
    let stdout = child.stdout.take()?;
    // Read on a thread so a full pipe cannot stall the child past the deadline.
    let reader = std::thread::spawn(move || {
        let mut s = String::new();
        std::io::Read::read_to_string(&mut { stdout }, &mut s)
            .ok()
            .map(|_| s)
    });
    let deadline = Instant::now() + RUN_TIMEOUT;
    let status = loop {
        match child.try_wait() {
            Ok(Some(status)) => break status,
            Ok(None) if Instant::now() < deadline => std::thread::sleep(Duration::from_millis(20)),
            _ => {
                let _ = child.kill();
                let _ = child.wait();
                return None;
            }
        }
    };
    let out = reader.join().ok()??;
    status.success().then_some(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ssh_g_gives_host_port_user() {
        let out = "user pawan\r\nhostname 127.0.0.1\r\nport 2222\r\nproxyjump none\r\n";
        assert_eq!(
            parse_ssh_g(out),
            Some(Ok(("127.0.0.1".into(), 2222, "pawan".into())))
        );
    }

    #[test]
    fn ssh_g_with_a_jump_is_through_another_machine() {
        let out = "user me\nhostname box\nport 22\nproxyjump bastion\n";
        assert_eq!(parse_ssh_g(out), Some(Err(())));
        let out = "user me\nhostname box\nport 22\nproxycommand nc %h %p\n";
        assert_eq!(parse_ssh_g(out), Some(Err(())));
    }

    #[test]
    fn a_target_that_reads_as_an_option_never_reaches_ssh() {
        // `/bin/false` would fail anyway; the point is the early refusal.
        assert_eq!(
            resolve("/nonexistent-ssh", "-oProxyCommand=x", false),
            Err("ssh could not resolve it")
        );
        assert_eq!(
            resolve("/nonexistent-ssh", "a b", false),
            Err("ssh could not resolve it")
        );
        // The forms a real herdr-core list holds pass.
        for fine in ["rei", "pawan@192.168.1.100", "ssh://rei@m1:32222", "[::1]"] {
            assert!(safe_target(fine), "{fine}");
        }
        for evil in ["a;touch x", "$(id)", "`id`", "a|b", "a&b", "a'b"] {
            assert_eq!(
                resolve("/nonexistent-ssh", evil, false),
                Err("ssh could not resolve it")
            );
        }
        assert_eq!(
            resolve("/nonexistent-ssh", "rei", true),
            Err("reached through another machine")
        );
    }

    #[test]
    fn windows_paths_map_to_the_wsl_mount() {
        assert_eq!(
            windows_to_wsl(r"C:\Users\pawan\AppData\Local"),
            Some(PathBuf::from("/mnt/c/Users/pawan/AppData/Local"))
        );
        assert_eq!(windows_to_wsl("%LOCALAPPDATA%"), None);
    }

    #[test]
    fn a_herdr_core_list_resolves_each_target() {
        let dir = std::env::temp_dir().join(format!("machines-list-{}", std::process::id()));
        std::fs::create_dir_all(&dir).expect("test setup");
        let file = dir.join("machines.json");
        std::fs::write(
            &file,
            r#"[{"name":"rei","target":"rei","via":false},{"name":"far","target":"far","via":"rei"}]"#,
        )
        .expect("test setup");
        // A fake ssh that prints a fixed `-G` answer.
        let ssh = dir.join("ssh");
        std::fs::write(
            &ssh,
            "#!/bin/sh\nprintf 'hostname 127.0.0.1\\nport 2222\\nuser pawan\\n'\n",
        )
        .expect("test setup");
        std::fs::set_permissions(&ssh, std::os::unix::fs::PermissionsExt::from_mode(0o755))
            .expect("test setup");
        let got = read_list(&file, "here", ssh.to_str().expect("test setup"));
        std::fs::remove_dir_all(&dir).expect("test setup");
        assert_eq!(got[0]["host"], "127.0.0.1");
        assert_eq!(got[0]["port"], 2222);
        assert_eq!(got[1]["unsupported"], "reached through another machine");
        assert!(got[1].get("host").is_none());
    }
}
