# Desktop agent setup: what the phone should match (2026-12-17)

Sources: `D` = `/mnt/c/tools/dotfiles`; `docs/` below is `D/docs`; `mods/` is `D/windows/.config/herdr-app/mods`; `skill` = `/mnt/c/tools/skills`.
Read in full: herdr-iki.md, herdr-plan.md, herdr-mesh.md, herdr-iki-redesign-brief.md, herdr-redesign/{direction,decisions,build}.md, work.md (sections to Parallel lanes), client-workspace.md, the `work` and `den` skills, host-side/work-board `RECIPE.md`, `keys.json`; the screenshot `herdr-redesign/herdr-current.png`. Live: `work ls`, `hc ls`, `hc machine ls` (read-only; only the `ubuntu` core answers from this distro, `hc machine ls` is empty here, so the other machines were read from docs and mod code, not live). The `herdr` binary is not on this PATH; the CLI here is `hc` (herdr-core).

## 1. Hierarchy and names

herdr's own tree is **machine > space > tab > pane/terminal (agent)** (docs/herdr-iki-redesign-brief.md:11-31). `hc ls` shows only a flat `AGENT / WHERE / STATUS` table where WHERE = `<repo folder> / <session title>` (live output; `--json` adds `cwd`, `status`, `turn`, `hidden_finished`).

- **Machine** = one herdr-core (a computer or distro). Core names are unique: `pc`, `ubuntu`, `rei`, `ichi`, `m1`, `m1-rei`, `m1-ichi`, `niri` (docs/herdr-mesh.md:75-87; build.md:123-134).
- **Space** = a place on one machine, named after its repo/folder (`setup`, `r`, `if`). Tabs of one repo share a space (work.md "Desktop tabs").
- **Tab** = one piece of work = one **session** (one Claude agent in one folder). Tab status is the most urgent of its terminals: blocked > done > working > idle (brief:22).
- **Sub-agent** = a paneless terminal started with `hc run`; belongs to the parent tab (brief:23). Not a row of its own on the desktop.
- Our own words on top (brief:32; build.md): **host/device** = physical computer (`iki` PC, `m1`, `niri`), a herdr-less concept; **shell** = machine shown by a short role name; **session** = tab with Claude.

The By-machine layout the owner runs (build.md:75-134, mods `host-side`, `host-bar`, `work-panel`, `work-board`) shows:

```
host (picker: iki | m1 | niri)            <- one host at a time, Ctrl+1..9
  machine header  (psh / sh / rei / ichi / zsh) + kind
    group = ONE PIECE OF WORK (one OpenSpec change, else one worktree)
      session rows (tab title, state)  + lane rows (parallel phases)
limits at the foot per ACCOUNT (rei, ichi, personal)
```

The **work group** is the key rule: `gk = c:<openspec change> | r:<worktree> | g:<repo|branch> | f:<cwd>` (mods/host-side/main.js:505-511). Every tab whose record shares a change or worktree lands in one group, so a handoff, a lane and the original session sit together. A group with one session collapses to a single row (`single`, main.js:521). A multi-session group header shows `N sessions` or `needs you`, and a meta line `branch ↑n ↓n #PR ✓ phase p/n tasks d/t TICKET` (main.js:524-536). Group order and `agent.next` follow the sidebar (`setAgentOrder`).

Window title bar (build.md:107-109): `N waiting · Ctrl J` (jump to the longest `blocked`), a task bar for the focused record, Terminal | Board switch, Files / Changes / Work panel.

The **Board** (mods/work-board/RECIPE.md:7-13): one card per work record on every machine, five columns **Needs you** (oldest first) / **In progress** / **Idle** / **Review** (PR open + tasks done, or status review) / **Done (7 days)**. Card = `host · machine · branch` header, age, title, `phase 5/8 · tasks 14/35 · verified 3`, next or handoff note, `#PR CI · review · ticket`. Needs-you cards get Answer and Open session. Lanes are one line on the base card (`Lanes: 1. Models reviewing · 2. Ui running · 3. Api waiting`), not cards. The owner chose a board over a status-column sidebar; direction.md:33 would put it on a shared phase axis grouped by machine.

Needs-you is shown once: top of the sidebar for other hosts as an amber pill `host · machine · title · age` (main.js:589-595), no separate card (decisions.md:57). The question text is not in any API, so rows show the title only (build.md:103).

## 2. Which machine, which host

Structure, not colour (the iki brief constraint, brief:92; relaxed for the redesign in decisions.md:54 but the built sidebar is still structural).
- Host picker at the top; the picked host lists its machines; each machine is a header with name + kind (`rei wsl`, `ichi orbstack`, `zsh macos`).
- Shown names come from a map: pc/own computer=`psh` on iki, ubuntu=`sh`, rei=`rei`, ichi=`ichi`, m1=`zsh`, m1-rei=`rei` (host m1), m1-ichi=`ichi` (host m1), niri=`zsh` (mods/host-side/main.js:12-25; decisions.md:63-74). The same short name exists on two hosts (rei on iki and rei on m1), so **the pair host + short name is the identity**; phone labels follow `<device> · <shell>`, e.g. `iki · rei` (herdr-mesh.md:61).
- Machine-less hosts: unknown machine shows under its own name as its own host.
- Account = the Claude login (personal / rei / ichi). Limits are per account, not per machine (build.md:136-138; decisions.md:50).
- Wherever a session appears away from its machine (Needs you, Board, search) it carries `host · machine` as a prefix; inside its machine group it does not repeat it.
- Offline: a muted line `offline 2h` / `seen 2d ago`; unreachable machines collapse into the footer (`<hosts> unreachable`). Empty machine: `no sessions`.

## 3. What the desktop hides, and the rule

- **Finished terminals**: `hc ls` hides them (live: `36 finished hidden (--all)`).
- **Put away (settle)**: `tab.settle` hides a tab but keeps it running; it comes back when shown or when its agent needs you (brief:19; herdr-iki.md:12). Was in the removed iki layout; not in the By-machine sidebar.
- **Done work is closed explicitly, not auto-hidden**: hovering a group shows a cross; first click arms (red, 4 s), second runs `work set <slug> status=done` for finished records (PR merged/closed, status review, all tasks ticked) and `tab.close` on the group's tabs. Never offered while a session in the group is working or needs you; a record that refuses `done` (openspec validate) keeps its tabs and shows "not closed" (host-side/RECIPE.md:16).
- **Handoff / helper sessions are not hidden, they are merged**: `work handoff` opens a fresh tab in the same worktree, parks the record, removes the old session from `sessions` (work.md Lifecycle step 4). With `--close-chat` the old terminal is killed ~4 s later (`hc kill $HC_TERMINAL_ID`). Net effect: one record, one group, normally one live session; the group row shows `handoff` as the state word while a handoff is pending (herdr-iki.md:67).
- **Sub-agents and their commands**: no rows in the sidebar; live in the expandable activity list (`2 agents · 1 running`) and `work activity` (herdr-iki.md:62-64, brief:56).
- **Records not shown**: trunk branches (main/master/develop/dev), non-git folders and hub roots get no record (work.md "Who fills what"). `work ls` hides `done` unless `--all` (live `work ls` here: `2 active, 2 idle`).
- **Hover-only controls** (cross, `+`, New) reserve a 20px slot so nothing shifts (host-side/RECIPE.md:21).
- **Limits are loud only from 80%** (amber), red from 95% (main.js:610).
- Not shown by design: ticket state (e.g. In progress) is not in records (build.md:105).

## 4. `work` records, sessions, OpenSpec

A record is one JSON per feature **branch** (slug `<repo>--<branch>`), not per session (work.md:3). Fields the agent writes: `title`, `summary` (1-3 lines), `next`, `notes`, `status` (`active | idle | parked | review | blocked | done`). The hook fills `repo, branch, worktree, machine, sessions[], tickets, pr (state, CI, review, conflict), openspec[], progress`. Extras: `brief` (path to `handoff.md`), `handoff {from, at, for, picked_up, phase}`, `handoff_policy` (auto|ask|off), `handoff_tokens` (default 150000), `verified {task: ok}`, `lane`, `activity`, `log` (events started/left/handoff/picked_up/resumed/done).

Mapping to herdr (build.md:99-105): no session id lives on a tab, so a tab joins its record by **(machine, worktree path)**, longest prefix wins (herdr-iki.md:60). Session state = herdr agent status (`blocked` = needs you, `working`, `idle`, `done`) + age; title = the record's `title`, else the tab name. Two tabs in one worktree share one record. A tab outside any worktree has no record; it is grouped by git branch or folder.

Lifecycle (work.md): `work new "<title>" --ticket X` (branch `feature/<words>-<ticket>`, worktree via `wt`, record, a herdr tab with Claude; `--brief` saved as `handoff.md`) > work > Stop hook logs `left` > `work handoff` (brief + new tab, `--close-chat`) > pickup logged at next SessionStart > `work resume [--run]`. At the end of each OpenSpec phase the Stop hook blocks the session until it hands off (policy `auto`, 2 tries) so agents run unattended; the human is involved only on a real decision. `work run --unattended` continues without a user; `work lanes` runs phases in parallel, one lane record + branch + session each (`phase (after 1, 2)`).

Where it lives: in a den (hub) the durable part is in `<hub>/openspec/changes/<change>/` or `<hub>/openspec/work/<slug>/` (`work.json`, `handoff.md`, `log.<machine>.jsonl`), synced hourly by `hub sync`; local `<hub>/work/<slug>.json` holds sessions/activity/progress. Outside a den: `~/.claude/work/`.

OpenSpec relation: a record links to a change in `openspec/changes/<name>/` (`proposal.md`, `design.md`, `tasks.md`, delta specs; `openspec validate --strict`). `tasks.md` `##` headings are **phases**, `- [ ]`/`- [x]` lines are tasks; each task ends in ``verify: `cmd` `` and `work verify` records pass/fail. `progress` = `{change, phase p, phases n, phase_name, done, total, first_open}`; shown as `phase 2/4 · tasks 7/12 · verified 5`. A task counts as done only when ticked and its last verify passed (work.md "Evidence for done"). `next` defaults to the first open task. A done phase with all done = `review`. Specs (`openspec/specs/`) are the merged capabilities after `openspec archive`; the desktop never shows them (no spec UI at all). Policy for client repos: every change goes through a validated OpenSpec change; a small fix gets a `tasks.md` only (client-workspace.md OpenSpec section). `den` = the client hub (renamed from hub 2026-12-13): `~/src/wrk/<ws>`, `projects/<repo>/<branch>/` worktrees, `scripts/hub` for sync and `wip take` to continue another machine's branch (skill den). The desktop does not show den/hub as a level; it shows only the machines inside (rei, ichi). Handoff-ready state is the `work` record, not den.

Desktop Work panel (build.md:111-113): title, summary, PR / Ticket / Branch / Progress rows, OpenSpec phases with the current phase's tasks and verified marks, running now, next, handoff rule and context size, buttons Verify tasks, Hand off, Open tasks.md. Verify and Hand off run via `hc run --bg` and `hc wait --timeout 50`.

## 5. Input ergonomics on the desktop

- Real terminal in the pane; the keyboard is the whole input. Approvals are Claude's own prompts answered inline by typing: Enter/number/arrows and Esc (screenshot status line: `bypass permissions on (shift+tab to cycle) · esc to interrupt`). herdr adds nothing between you and the prompt; there is no approval modal.
- Interrupt: Esc in the pane. In scripts `hc interrupt <t>` ("press the stop key, report what happened"), `hc keys <t> enter esc up ctrl+c`, `hc send <t> <text>` (paste + enter), `hc wait <t>` (until it stops working), `hc read <t>` (screen and history).
- Jump: `Ctrl+J` goes to the longest `blocked`; `Alt+Up/Down` = `agent.prev/next` in sidebar order; `Ctrl+1..9` pick the host; `Ctrl+Tab`, `Ctrl+PgUp/PgDn` = tabs; `Ctrl+Shift+1..9` = spaces; `Ctrl+Shift+P` palette; `Ctrl+Shift+K` picker; `F2` rename tab (keys.json). Word moves in the terminal: `Ctrl+Left/Right` send `ESC b/f`, `Ctrl+Backspace` deletes a word.
- Paste: `Ctrl+V` pastes an image (`terminal.paste_image`), `Ctrl+Shift+V` text; `Ctrl+Shift+F` terminal search.
- Notifications: the window carries the needs-you state itself (the amber pill, `N waiting` button); no push channel on the desktop.
- Not on the desktop: a way to see the question outside the terminal; an approval that never shows the command (you read the prompt in the terminal first).

## 6. What the phone should mirror

1. Group by **work item**: a set of sessions sharing one OpenSpec change or worktree is one row group (`c:<change>`, else worktree, else repo+branch, else cwd). One session = one flat row; more = header `N sessions` plus child rows. Handoff and lane sessions go into the same group, never as separate top-level rows.
2. Identity of a place is **host + shell** (`iki · rei`, `m1 · rei`); the two `rei`s are different machines. Show it as a prefix only where the item is away from its machine (Needs you, board, search), as the machine header inside the host list.
3. Hierarchy in the list: host (picker or section) > machine header (name + kind) > work group > session. Machines with nothing: one quiet line `no sessions`; offline: `offline 2h`, collapse unreachable ones.
4. A **Needs you** slot at the top, shown once, oldest first, `host · machine · title · age`; no second card for the same session. Tapping goes to the terminal. The desktop cannot show the question; the phone can (`hc read`) and should, with the command.
5. A **Board** with the five desktop columns (Needs you / In progress / Idle / Review / Done this week) as the alternate view, one card per work record, not per session; card shows `host · machine · branch`, title, `phase p/n · tasks d/t · verified v`, next or handoff note, `#PR CI · review · ticket`. Same column rule (build/board RECIPE:13).
6. Task strip: one tick per task, grouped by phase, verified solid / checked dim / open hairline, current task taller (direction.md:25).
7. Per-account limits at the foot of the list (`5h · 7d`, amber from 80, red from 95), not per machine.
8. States: only `needs you` is loud; working/idle are quiet words; age beside it. Sub-agents and commands behind a tap (`2 agents · 1 running`), not rows.
9. Hide the same things: finished terminals (provide an "all" toggle, like `hc ls --all`), trunk branches without record, handoff-parked old sessions (they disappear when the new tab opens), done work only after an explicit close with arm-then-confirm and never while working or blocked.
10. `handoff` as a state word on a group with a pending handoff; the Work panel facts (summary, next, handoff rule, context size) in one detail view with Verify and Hand off as actions that run through `hc run --bg`.
11. Keys on the phone = the same verbs: jump to the longest blocked (Ctrl+J), next/previous agent in list order (Alt+Up/Down), interrupt (Esc / `hc interrupt`), send text, send keys (enter, esc, up, ctrl+c).
12. Reserve slots so nothing shifts (hover controls become the held cross slot); 4px grid; no machine colours or status dots; structure tells machines apart.
13. Copy the vocabulary: host, machine/shell, space/tab/session, work (record), phase, task, verified, lane, handoff, needs you.

## Gaps and unverified

- Live herdr state was not read: only the `ubuntu` core answers here. The By-machine layout may differ on the owner's PC; the image `herdr-current.png` shows the older stock sidebar (`Spaces` by machine, `Agents` grouped Working / Idle, Files panel). This doc describes the built layout from `build.md` and the mod source, not a screenshot of it.
- Put-away/settle is documented for the removed iki layout; whether the By-machine layout still exposes it was not checked.
- No desktop UI exists for openspec specs, den status, or the hub sync state beyond the SessionStart notice.
