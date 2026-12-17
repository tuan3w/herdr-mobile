# Board work group: two owner-reported bugs (2026-12-17)

Read-only trace on branch `feat/unslop-redesign`. Nothing was run on a phone or against a live herdr, so the data-dependent half of bug 2 is a ranked hypothesis, not a reproduction. Paths are under `app/`.

## Bug 1: tapping the "company lifecycle" work group row does not show the chat

### What the tap does
- The row is `WorkGroupHeader` (`lib/ui/features/work/work_views.dart:850-888`). Its only handler is
  `onTap: () => unawaited(showWorkSheet(context, machine, record.slug))` (line 885).
- `showWorkSheet` (`work_views.dart:327`) opens a bottom sheet with the work record: PR, CI, phases, tasks. It has no session list and no path to a pane or chat.
- The header is built in `lib/ui/features/agents/agents_screen.dart:487-507`. The `SwipeToReview` and `ReviewAction` wrappers around it have `enabled: false`, so the only live gestures are the tap and the close swipe.
- Only the member rows (`AgentCompactRow`, `agent_card.dart:715`) call `openAgent(context, PaneAgent(machineId, paneId))` (`agent_navigation.dart:47`), which opens the chat.

### Root cause
This is a missing behaviour rather than a broken one. The header was designed as "the work" (a work-sheet entry), and nothing connects it to a session. `WorkGroup` (`agents_grouping.dart:610-646`) keeps `members` as row keys but has no lead or primary session. So the owner taps the biggest, loudest row of the group and gets a PR and phase sheet where they expected the agent.

### Expected target
A group with a single member (or a clearly leading one) should open that member's chat. The lead is the loudest member, the one that put the group in its section (`WorkGroup.status`, `agents_grouping.dart:679`). For a group with several members a tap on the header should either open the lead's chat or expand and collapse the group. The work sheet then moves to a secondary affordance, such as the work line under the title or a long-press. This is a product call for the owner: `herdr-design` rule 2 says "bring the action to the information", and today the header has the information with no action.

### Minimal fix (sketch)
```dart
// agents_grouping.dart: WorkGroup gets the lead's member key
final String lead; // first member whose status == status, else members.first
// workGroups(): lead: (members.firstWhere((m) => m.status == status, orElse: () => members.first)).key

// agents_screen.dart:498, pass the lead row's agent to the header
WorkGroupHeader(
  record: g.group.base, machine: g.group.machine, count: g.group.count, waiting: ...,
  onTap: () => openAgent(context, PaneAgent(g.group.machine.profile.id, leadPaneId)),
  onTapWork: () => showWorkSheet(context, g.group.machine, g.group.base.slug), // the WorkLine, or long-press
)
```
`WorkGroupHeader.onTap` becomes a parameter. `leadPaneId` comes from the `AgentRowData` of `lead`, so `workGroups` should keep that row (or `AgentRef`), not only its key. Use `PreconnectTap` as the rows do (`agent_card.dart:631`), so the chat attach starts on pointer-down (product principle 5).

### Test that would catch it
Widget test next to `test/work_groups_test.dart`. Pump the board with two panes sharing one work record, tap the `WorkGroupHeader` and expect `openAgent` to run for the lead's `PaneAgent` (a navigator observer sees the agent route), and that `showWorkSheet` does not. Also a pure test that `workGroups(...)[key].lead` is the blocked member when one is blocked. No test references `WorkGroupHeader` today (`grep -rn WorkGroupHeader test` is empty), so the tap was never specified.

## Bug 2: "lifecycle" and "lifecycle handoff" rows appear under the group but not in herdr desktop

### How the phone builds a group's rows
1. Every row is a terminal agent pane: `MachineConnection.agentPanes` (`machine_connection.dart:459`, from `Snapshot.agentPanes`, `herdr_models.dart:668`, which is every pane with an `agent`). Sessions made by the keeper are excluded.
2. Each pane gets a work record by folder only: `WorkRecords.recordFor` (`work_records.dart:67`) calls `workRecordFor` (`work_record.dart:309`), the longest `worktree` path that is a prefix of the pane's cwd.
3. `workGroups` (`agents_grouping.dart:648`) buckets rows by `workGroupKey` (`work_record.dart:347`): `c:<openspec change>` when the record has `lane.change` or `openspec[0]`, else `r:<worktree>`. This is an exact key, not a name prefix or substring match.
4. A row's text is the lane phase title, else its record's title, else the pane's title (`agents_grouping.dart:665-671`). `sharedLead` / `withoutLead` (`work_record.dart:396-408`) then strip the leading words every member shares. That is why the rows read "lifecycle" and "lifecycle handoff" under a header called "company lifecycle". These are the panes' own titles or record titles with "company" cut as the shared lead.

So both rows are real agent panes (or records) whose folder resolves to the same change or worktree as the group. The grouping logic matches the desktop's (`host-side/main.js:499-521` uses the same `c:` / `r:` key, with the same base-record rule). The difference is in which items are listed.

### Why desktop does not show them (ranked)
`C:\tools\dotfiles\windows\.config\herdr-app\mods\host-side\main.js:203-215` (`contexts`) builds one entry per tab, and the sidebar lists tabs. The phone lists panes. Three consequences:
1. **Settled (put-away) tabs.** Desktop `tab.settle` hides a tab from the lists ("lists hide it or fold it", `host-bar/gpui-kit.d.ts:22484`; `herdr-iki.md:11`, `herdr-iki-redesign-brief.md:19`). It is per desktop screen state. It is not in the herdr API snapshot the phone reads (`Tab` has only id, label, focused, pane_count, status, `herdr_models.dart:231`; `docs/herdr-api.schema.json` has no settle or hidden field). The phone cannot know, so it lists them. Most likely for a "handoff" row: a helper session that was put away, or is still running after its handoff to the next session. Desktop folds it, the phone shows it.
2. **Several agent panes in one tab.** Desktop picks one pane per tab (`main.js:207`: first agent pane). The phone makes one row per agent pane, so a second pane (a handoff helper split beside the main agent) is an extra row.
3. **Records:** the work group's own record titles are used as row text when `m.work != base` (`agents_grouping.dart:668`), so a pane in a handoff worktree whose record carries the same openspec change joins the group. Desktop does the same, so that one is not a difference.

Which of the first two applies to "lifecycle" and "lifecycle handoff" was not verified: I did not query the live herdr (a read-only `workspace.list` plus `tab.list` would show the tab and pane counts). The snapshot cannot distinguish them from a normal tab.

### Minimal fix (sketch)
There is no `settled` field to read, so there are two options:
- **A (small, correct on case 2):** list one pane per tab, the first agent pane, as the desktop does. In `workGroups` (or one level up, in the rows builder in `fleet_repository.dart:199-215`), drop any agent pane whose `tabId` already has a listed agent pane. Hidden extras stay reachable inside the chat's pane switcher.
- **B (case 1, needs herdr):** ask herdr to expose `settled` on `tab.list` (herdr-app is the client that owns it), then filter or dim these tabs on the phone: "Unavailable things stay, dimmed, with their reason" (principle 7). Until then, say nothing wrong: do not claim these rows match the desktop.

```dart
// fleet_repository.dart agents / board rows: one agent pane per tab
final seen = <String>{};
for (final p in c.agentPanes) { if (!seen.add('${c.profile.id}/${p.tabId}')) continue; ... }
```
Do not add name filters ("handoff"): the grouping is by record fields, and name matching is what `work_record.dart:~340` says it must never do.

### Test that would catch it
- A `work_groups_test.dart` case: two agent panes in one tab with the same cwd produce one member, not two.
- Once herdr exposes `settled`: a snapshot with a settled tab yields a dimmed row, or none, and the group count reads 1 session.
- A fleet-level test with the real-shaped snapshot of the owner's case (capture it with `tool/capture-*` style, not hand-written): the tab and pane counts for "company lifecycle" should equal the desktop sidebar's rows.

## Open
- Owner decision for bug 1: header tap = lead chat, expand, or work sheet.
- Bug 2 needs one read-only snapshot from the owner's machine to tell settled tabs from extra panes.
- Recent commits touching the board (`cda0383`, `1f15b8a`, `f715534`, `847bcd1`, `4f246e3`, `ef259a9`, `317781b`) changed wording and layout. None changed the tap or the pane/tab matching. The grouping came in `a5df84e` and `317781b`.
