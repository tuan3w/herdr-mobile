import 'package:flutter/foundation.dart';

import '../../../data/acp/session_state.dart' show AgentPhase;
import '../../../data/models/herdr_models.dart';
import '../../../data/models/pane_name.dart';
import '../../../data/models/status_time.dart';
import '../../../data/models/work_record.dart';
import '../../../data/repositories/agent_session.dart';
import '../../../data/repositories/attention_set.dart';
import '../../../data/repositories/fleet_repository.dart';
import '../../../data/repositories/machine_connection.dart';
import '../../../data/words/agent_names.dart';
import '../../../data/words/elapsed.dart';

import 'package:herdr_mobile/ui/core/kit.dart' show AgentStatusColor;

/// The board's sections, top to bottom ([boardLayout]): what needs the
/// person, then what is running, then what finished and awaits a look, then
/// what is at rest. Why this order (owner decision, 0.1.48): asked which
/// order finds an agent fastest, the owner chose status sections, "Needs you,
/// then working, then finished (to review), then idle", after trying a board
/// grouped by project in start order on the phone and not being able to tell
/// what to look at. A rank of its own: [AgentStatus]'s order sorts the
/// fleet's flat list, so it stays as it is. Terminal agents and agent
/// sessions share the sections.
const boardOrder = [AgentStatus.blocked, AgentStatus.working, AgentStatus.done, AgentStatus.idle, AgentStatus.unknown];

/// A section's name on the board: the status's, but `To review` for what
/// finished, the words of the status line's `3 to review` that selects them.
String sectionLabel(AgentStatus status) => status == AgentStatus.done ? 'To review' : status.label;

/// The state a row is in, as a word for screen readers: the visible label
/// says it with the glyph and the time's colour. Empty for "unknown".
String stateWord(AgentStatus status) => switch (status) {
  AgentStatus.blocked => 'needs you',
  AgentStatus.working => 'working',
  AgentStatus.done => 'done',
  AgentStatus.idle => 'idle',
  AgentStatus.unknown => '',
};

/// "12m", "<1m"; with a bound (the change was found after a gap and its start
/// is not known) "≤ 25m": at most that long. The time only: the row's glyph
/// already says the state (DESIGN.md Hierarchy 5). Empty for an agent whose
/// state has no useful word ("unknown").
String timeInState(AgentStatus status, Duration d, {bool exact = true}) {
  if (status == AgentStatus.unknown) return '';
  if (exact) return Elapsed.compact(d, seconds: false);
  // A bound is a gap of at least a minute; never "<1m" for one.
  return '≤ ${Elapsed.compact(d < _minute ? _minute : d, seconds: false)}';
}

/// What [timeInState] says, in words: "needs you, 4 minutes", "done, at most
/// 2 hours". Empty for "unknown".
String timeInStateWords(AgentStatus status, Duration d, {bool exact = true}) {
  final word = stateWord(status);
  if (word.isEmpty) return '';
  if (exact) return d < _minute ? '$word, under a minute' : '$word, ${Elapsed.words(d)}';
  return '$word, at most ${Elapsed.words(d < _minute ? _minute : d)}';
}

// design-lint: allow(raw-duration) a unit of the label, not a timer or an animation
const _minute = Duration(minutes: 1);

/// The board's status of an agent session: the same five shapes the terminal
/// rows use. A turn that finished and was not looked at is "done".
AgentStatus boardStatus(AgentSessionView s) => AttentionSet.sessionBlocked(s)
    ? AgentStatus.blocked
    : AttentionSet.sessionToReview(s)
    ? AgentStatus.done
    : s.phase == AgentPhase.working
    ? AgentStatus.working
    : AgentStatus.idle;

/// Everything one agent row shows. A record, so two equal rows compare equal
/// and the screen can tell that nothing it draws has changed.
typedef AgentRowData = ({
  // Stable across refreshes: machine id and pane id.
  String key,
  MachineConnection machine,
  String paneId,
  AgentStatus status,
  String title,

  // Second line: which feature it is, `repo · branch · agent`, then the
  // machine when there are several ([agentWhere]). Last items are the first
  // to be cut off.
  String subtitle,

  // The agent's and its workspace's own report (state label, pane tokens,
  // workspace tokens), empty when there is none ([metaLine]).
  String meta,
  bool stale,

  // When the state began, as far as known: sorts a section newest first
  // ([compareNewestFirst]).
  StatusTime? since,

  // Whole minutes a working agent has been quiet, as of the machine's last
  // refresh and 0 below its threshold: the row says `quiet 14m`.
  int quietMinutes,

  // Pinned on the machine (herdr-core): first in its section.
  bool pinned,

  // The work record of the pane's worktree (PR, CI, phases, tasks), or null:
  // the row then looks as it always did.
  WorkRecord? work,
});

/// A machine that is not connected, and why.
typedef TroubledMachine = ({
  MachineConnection machine,
  String label,
  LinkState state,
  String? error,
  String? approvalUrl,
  bool muxDown,
});

/// What the board needs from the fleet, and nothing more.
@immutable
class AgentsOverview {
  const AgentsOverview({
    required this.machineCount,
    required this.agents,
    required this.troubled,
    required this.enabledCount,
    this.branches = const [],
    this.records = const {},
  });

  factory AgentsOverview.of(FleetRepository fleet) => AgentsOverview.from(
    fleet.connections,
    fleet.agents,
    records: {
      for (final c in fleet.connections)
        if (fleet.work.of(c.profile.id) case final read?) c.profile.id: read.records,
    },
  );

  factory AgentsOverview.from(
    List<MachineConnection> connections,
    List<FleetAgent> agents, {
    Map<String, List<WorkRecord>> records = const {},
  }) {
    final several = connections.length > 1;
    return AgentsOverview(
      records: records,
      machineCount: connections.length,
      enabledCount: connections.where((c) => c.state != LinkState.disabled).length,
      agents: [for (final a in agents) agentRow(a, showMachine: several)],
      branches: [for (final c in connections) c.branchesVersion],
      troubled: [
        for (final c in connections)
          // A machine the person switched off is not a problem to fix.
          if (c.state != LinkState.online && c.state != LinkState.disabled)
            (
              machine: c,
              label: c.profile.label,
              state: c.state,
              error: c.error,
              approvalUrl: c.approvalUrl,
              muxDown: c.muxDown,
            ),
      ],
    );
  }

  final int machineCount;

  /// Machines that are switched on: the ones home's header counts.
  final int enabledCount;
  final List<AgentRowData> agents;
  final List<TroubledMachine> troubled;

  /// Each machine's [MachineConnection.branchesVersion]: the board names rows
  /// by branch (agent sessions' too, which [agents] does not hold), so a
  /// branch read changes what it shows.
  final List<int> branches;

  /// Each machine's work records, by machine id: a group's base record and
  /// its lanes ([boardLayout]) need the ones no pane is in.
  final Map<String, List<WorkRecord>> records;

  @override
  bool operator ==(Object other) =>
      other is AgentsOverview &&
      other.machineCount == machineCount &&
      other.enabledCount == enabledCount &&
      listEquals(other.agents, agents) &&
      listEquals(other.troubled, troubled) &&
      listEquals(other.branches, branches) &&
      other.records.length == records.length &&
      records.entries.every((e) => listEquals(other.records[e.key], e.value));

  @override
  int get hashCode => Object.hash(
    machineCount,
    enabledCount,
    Object.hashAll(agents),
    Object.hashAll(troubled),
    Object.hashAll(branches),
    Object.hashAll(records.keys),
  );
}

AgentRowData agentRow(FleetAgent a, {required bool showMachine}) {
  final pane = a.pane;
  final kind = agentLabelOf(pane);
  // A pane whose own title says nothing (omp's `π > <folder>`) is named by what
  // its session log says, when that was read (`PaneSessionNames`).
  final named = a.betterTitle;
  final title = named ?? (pane.title.isNotEmpty ? pane.title : kind);
  // herdr gives no status timestamps, so a pane that was already idle when the
  // app first looked has no time of its own, or only a bound. The file its agent
  // writes says when it last did: the end of its last turn, the moment it went
  // idle (`PaneSessionNames`).
  var since = a.machine.statusTime(pane.id);
  final active = a.lastActive;
  if (pane.status == AgentStatus.idle && active != null && (since == null || !since.exact)) {
    since = StatusTime.exact(active);
  }
  final subtitle = agentWhere(a.machine, pane.cwd, agent: kind, title: title, showMachine: showMachine);
  return (
    key: '${a.machine.profile.id}/${pane.id}',
    machine: a.machine,
    paneId: pane.id,
    status: pane.status,
    // A pane with no title is named after its agent.
    title: title,
    subtitle: subtitle,
    meta: metaLine(a, title: title, subtitle: subtitle),
    stale: a.stale,
    since: since,
    quietMinutes: pane.status == AgentStatus.working ? a.machine.quietMinutes(pane.id) : 0,
    pinned: pane.pinned,
    work: a.work,
  );
}

/// The quiet third line of a terminal agent's row: what its hook and its
/// workspace report about themselves, `🤖 building 24/165 · some-feature`.
/// The hook's word for the current state first (herdr's `state_labels` keys
/// are [AgentStatus] names), then the pane's tokens, then the workspace's, in
/// key order. A value the [title] or a part of the [subtitle] already says is
/// left out, and so is one said already; empty when nothing is left. Agent
/// sessions get none: a session has no herdr workspace to read it from.
String metaLine(FleetAgent a, {required String title, required String subtitle}) {
  final said = {title.trim().toLowerCase(), for (final part in subtitle.split(' · ')) part.trim().toLowerCase()};
  final parts = <String>[];
  for (final value in [
    ?a.pane.stateLabels[a.pane.status.name],
    ...a.pane.tokens.values,
    ...?a.workspace?.tokens.values,
  ]) {
    if (said.add(value.toLowerCase())) parts.add(value);
  }
  return parts.join(' · ');
}

/// Where an agent runs and which feature it works on, on the line under its
/// title: `iki › rei · herdr-mobile · fix/login · omp`, the machine's place
/// ([MachineProfile.place]) first when [showMachine] (the board spans several
/// machines), then the repo, the branch checked out where it works, the agent
/// kind. Why (owner decisions): rows named only by task and agent could not be
/// told apart when one repo runs several features, and with several machines
/// every row says where it lives first (redesign 2026-12, board B).
///
/// The repo is herdr's name for it ([PlaceIndex.of]), else the folder's last
/// part. The branch is what [MachineConnection.branchOf] read
/// (`loadBranchesOnce`, once per machine per app run); until then, and for a
/// checkout no branch was read for, the checkout's folder, which is left out
/// when it is the repo's own name. A part the [title] already says is left
/// out, and so is one said already. Never empty while there is anything to
/// say.
String agentWhere(
  MachineConnection machine,
  String? cwd, {
  required String agent,
  String? title,
  bool showMachine = false,
}) {
  final place = machine.places.of(cwd);
  final repo = place?.repoName ?? paneFolder(cwd);
  final branch = place == null ? null : machine.branchOf(place.checkoutPath);
  final checkout = branch ?? place?.checkoutName ?? '';
  final parts = <String>[];
  for (final part in [if (showMachine) machine.profile.place, repo, checkout, agent]) {
    final p = part.trim();
    if (p.isEmpty || p == '/') continue;
    final low = p.toLowerCase();
    if (title != null && low == title.trim().toLowerCase()) continue;
    if (parts.any((q) => q.toLowerCase() == low)) continue;
    parts.add(p);
  }
  return parts.join(' · ');
}

/// [agentWhere] for an agent session.
String sessionWhereOnBoard(AgentSessionView s, {bool showMachine = false}) =>
    agentWhere(s.machine, s.cwd, agent: s.agentLabel, title: s.title, showMachine: showMachine);

/// The line under a board row's title ([agentWhere]): a terminal agent's
/// [AgentRowData.subtitle], or an agent session's.
String whereOfItem(BoardItem item, {bool showMachine = false}) => switch (item) {
  PaneItem(:final row) => row.subtitle,
  SessionItem(:final session) => sessionWhereOnBoard(session, showMachine: showMachine),
};

/// Agents by status in [boardOrder], empty groups left out. Inside a group:
/// Needs you longest waiting first (a bound counts as when it begins; unknown
/// last), Working, To review and Idle newest first ([compareNewestFirst]),
/// then machine, then pane; Unknown, which has no state to date, by machine
/// and pane. [now] is the moment recency is measured from.
Map<AgentStatus, List<AgentRowData>> groupByStatus(Iterable<AgentRowData> agents, {DateTime? now}) {
  final at = now ?? DateTime.now();
  final groups = <AgentStatus, List<AgentRowData>>{};
  for (final a in agents) {
    groups.putIfAbsent(a.status, () => []).add(a);
  }
  return {
    for (final s in boardOrder)
      if (groups[s] case final list?) s: list..sort(_within(s, at)),
  };
}

/// Pinned agents first, then [order].
Comparator<AgentRowData> _pinnedFirst(Comparator<AgentRowData> order) => (a, b) {
  if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
  return order(a, b);
};

Comparator<AgentRowData> _within(AgentStatus status, DateTime now) => _pinnedFirst(_order(status, now));

Comparator<AgentRowData> _order(AgentStatus status, DateTime now) => switch (status) {
  AgentStatus.blocked => _longestWaiting,
  // No state to date.
  AgentStatus.unknown => _byPlace,
  _ => (a, b) {
    final byTime = compareNewestFirst(a.since?.at, b.since?.at, now);
    return byTime != 0 ? byTime : _byPlace(a, b);
  },
};

int _byPlace(AgentRowData a, AgentRowData b) {
  final byMachine = a.machine.profile.label.compareTo(b.machine.profile.label);
  if (byMachine != 0) return byMachine;
  final byPane = a.paneId.compareTo(b.paneId);
  return byPane != 0 ? byPane : a.key.compareTo(b.key);
}

int _longestWaiting(AgentRowData a, AgentRowData b) {
  final x = a.since?.at;
  final y = b.since?.at;
  if (x != null && y != null) {
    final byAge = x.compareTo(y);
    if (byAge != 0) return byAge;
  } else if (x != null || y != null) {
    return x != null ? -1 : 1;
  }
  return _byPlace(a, b);
}

/// What counts as recent: past it an agent's time is old news, and one with
/// no known time is placed above it ([compareNewestFirst]).
const recentWindow = Duration(hours: 24);

/// Newest first, in three groups: a state that began within [recentWindow]
/// (newest first), then those with no known time, then those that began
/// longer ago (newest first). An agent the app has no date for was in its
/// state before it first looked, and may be 3 minutes old or 3 months; it
/// cannot be placed among the dated ones, so it sits between "known recent"
/// and "known old": above the agent whose file says 3 days, below the one
/// that stopped an hour ago. Put last, as it was first, it buried the
/// person's own recent agents under other machines' dated old ones. 0 for two
/// agents the same time does not tell apart.
int compareNewestFirst(DateTime? a, DateTime? b, DateTime now) {
  int bucket(DateTime? t) => t == null
      ? 1
      : now.difference(t) < recentWindow
      ? 0
      : 2;
  final byBucket = bucket(a).compareTo(bucket(b));
  if (byBucket != 0) return byBucket;
  return a != null && b != null ? b.compareTo(a) : 0;
}

/// A board row's status: a terminal agent's, or an agent session's
/// ([boardStatus]).
AgentStatus statusOfItem(BoardItem item) => switch (item) {
  PaneItem(:final row) => row.status,
  SessionItem(:final session) => boardStatus(session),
};

/// Whether a row can be acted on now: its machine (and a session's link) is
/// up. One that cannot is listed as last known, dimmed.
bool _reachable(BoardItem item) => switch (item) {
  PaneItem(:final row) => !row.stale,
  SessionItem(:final session) => AttentionSet.sessionReachable(session),
};

/// When a row's state began, as far as known: a terminal agent's
/// [AgentRowData.since]; an agent session's turn start while it works (its
/// last activity moves with every event, and the row would move with it),
/// else when it last did anything, by the host's clock.
DateTime? _timeOf(BoardItem item) => switch (item) {
  PaneItem(:final row) => row.since?.at,
  SessionItem(:final session) =>
    boardStatus(session) == AgentStatus.working
        ? session.phaseSince ?? session.lastActivity
        : session.lastActivity ?? session.phaseSince,
};

/// One section of the board: its rows in order, how many of them count, and
/// how many are listed but out of reach.
@immutable
class BoardSection {
  const BoardSection(this.status, this.items, {required this.count, this.offline = 0, this.groups = const {}});

  final AgentStatus status;
  final List<BoardItem> items;

  /// The work groups among [items], by member row key ([WorkGroup.members],
  /// which sit together in [items]).
  final Map<String, WorkGroup> groups;

  /// What the section counts. For Needs you and To review it is the
  /// [AttentionSet]'s (what can be reached), the number the status line and
  /// the triage sheet show; for the others, every row.
  final int count;

  /// Needs you and To review: rows listed (last known) whose machine or link
  /// is down. Not in [count].
  final int offline;
}

/// What the board lists, top to bottom: one [BoardSection] per status in
/// [boardOrder], empty ones left out.
@immutable
class BoardLayout {
  const BoardLayout({this.sections = const []});

  final List<BoardSection> sections;

  /// The section of [status], if the board has one.
  BoardSection? section(AgentStatus status) => sections.where((s) => s.status == status).firstOrNull;

  /// Needs you's waiting rows, in [AttentionSet]'s order (the triage
  /// walk's): not the other rows of a work group listed there.
  List<BoardItem> get needsYou => [
    ...?section(AgentStatus.blocked)?.items.where((i) => statusOfItem(i) == AgentStatus.blocked),
  ];

  /// What Needs you counts: the [AttentionSet]'s (what can be answered), the
  /// number the status line and the triage sheet show.
  int get needsYouCount => section(AgentStatus.blocked)?.count ?? 0;

  /// Waiting agents listed (last known) whose machine or link is down. Not in
  /// [needsYouCount]; the header says "N offline".
  int get needsYouOffline => section(AgentStatus.blocked)?.offline ?? 0;

  /// Finished agents not reviewed that can be marked ([AttentionSet.toReview]),
  /// and those out of reach: the status line's `3 to review`.
  int get toReviewCount => section(AgentStatus.done)?.count ?? 0;
  int get toReviewOffline => section(AgentStatus.done)?.offline ?? 0;

  /// Every row, in the board's order.
  Iterable<BoardItem> get items sync* {
    for (final s in sections) {
      yield* s.items;
    }
  }

  /// How many agents are working, as the status line says: wherever their
  /// work group lists them.
  int get working => items.where((i) => statusOfItem(i) == AgentStatus.working).length;
}

/// The board's layout: terminal agents ([rows]) and agent sessions
/// ([sessions]) together in one section per status ([boardOrder]), so a
/// status means one place whatever started the agent.
///
/// Needs you follows [attention]: what can be answered first, longest waiting
/// first, panes and sessions mixed (the order the triage sheet walks and the
/// decision card in front keeps its place by: a new waiter joins below it),
/// then what is out of reach. Every other section is newest first, by when
/// its state began ([compareNewestFirst]), so the agent that just finished
/// or just started is on top of its section (owner decision: "newest first
/// within each"). To review lists what can be marked before what is out of
/// reach, as the status line counts it. Ties keep machine and pane order.
/// [now] is the moment recency is measured from.
BoardLayout boardLayout(
  List<AgentRowData> rows,
  List<AgentSessionView> sessions,
  AttentionSet attention, {
  DateTime? now,
  Map<String, List<WorkRecord>> records = const {},
}) {
  final at = now ?? DateTime.now();
  final groups = workGroups(rows, records);
  final byStatus = <AgentStatus, List<BoardItem>>{};
  // Panes by place first, so equal times keep a stable order. A group's rows
  // go to the section of its loudest one.
  for (final group in groupByStatus(rows, now: at).values) {
    for (final r in group) {
      final g = groups[r.key];
      if (g != null && g.handedOff.contains(r.key)) continue;
      byStatus.putIfAbsent(g?.status ?? r.status, () => []).add(PaneItem(r));
    }
  }
  for (final s in sessions) {
    byStatus.putIfAbsent(boardStatus(s), () => []).add(SessionItem(s));
  }

  // [attention]'s order; anything it does not list keeps its own order, last.
  List<BoardItem> inAttentionOrder(List<BoardItem> items, List<AttentionItem> order) {
    final rank = {for (final (i, item) in order.indexed) item.key: i};
    int rankOf(BoardItem b) =>
        rank[switch (b) {
          PaneItem(:final row) => row.key,
          SessionItem(:final session) => 'session/${session.key}',
        }] ??
        order.length;
    final indexed = items.indexed.toList()
      ..sort((a, b) {
        final byRank = rankOf(a.$2).compareTo(rankOf(b.$2));
        return byRank != 0 ? byRank : a.$1.compareTo(b.$1);
      });
    return [for (final (_, item) in indexed) item];
  }

  List<BoardItem> newestFirst(List<BoardItem> items, {bool reachableFirst = false}) {
    final indexed = items.indexed.toList()
      ..sort((a, b) {
        final byPin = (_pinned(a.$2) ? 0 : 1).compareTo(_pinned(b.$2) ? 0 : 1);
        if (byPin != 0) return byPin;
        if (reachableFirst) {
          final byReach = (_reachable(a.$2) ? 0 : 1).compareTo(_reachable(b.$2) ? 0 : 1);
          if (byReach != 0) return byReach;
        }
        final byTime = compareNewestFirst(_timeOf(a.$2), _timeOf(b.$2), at);
        return byTime != 0 ? byTime : a.$1.compareTo(b.$1);
      });
    return [for (final (_, item) in indexed) item];
  }

  // A group's rows together, where its first row is, loudest first: its
  // waiting row leads, so it can be the card in front of Needs you.
  List<BoardItem> together(List<BoardItem> items) {
    final out = <BoardItem>[];
    final placed = <String>{};
    for (final item in items) {
      final g = item is PaneItem ? groups[item.row.key] : null;
      if (g == null) {
        out.add(item);
      } else if (placed.add(g.key)) {
        final mine =
            [
              for (final (i, m) in items.indexed)
                if (m is PaneItem && groups[m.row.key] == g) (i, m),
            ]..sort((a, b) {
              final byStatus = boardOrder.indexOf(a.$2.row.status).compareTo(boardOrder.indexOf(b.$2.row.status));
              return byStatus != 0 ? byStatus : a.$1.compareTo(b.$1);
            });
        out.addAll(mine.map((m) => m.$2));
      }
    }
    return out;
  }

  BoardSection section(AgentStatus status, List<BoardItem> items) {
    final s = switch (status) {
      AgentStatus.blocked => BoardSection(
        status,
        inAttentionOrder(items, [...attention.needsYou, ...attention.offlineNeedsYou]),
        count: attention.needsYou.length,
        offline: attention.offlineNeedsYou.length,
      ),
      AgentStatus.done => BoardSection(
        status,
        newestFirst(items, reachableFirst: true),
        count: attention.toReview.length,
        offline: attention.offlineToReview.length,
      ),
      // No state to date: panes by place, then sessions.
      AgentStatus.unknown => BoardSection(status, items, count: items.length),
      _ => BoardSection(status, newestFirst(items), count: items.length),
    };
    if (groups.isEmpty) return s;
    // The counts stay per session: a group is a way of listing, not a count.
    final mine = {
      for (final item in s.items)
        if (item is PaneItem && groups[item.row.key] != null) item.row.key: groups[item.row.key]!,
    };
    return BoardSection(status, together(s.items), count: s.count, offline: s.offline, groups: mine);
  }

  return BoardLayout(
    sections: [
      for (final status in boardOrder)
        if (byStatus[status] case final items?) section(status, items),
    ],
  );
}

/// Terminal agents on one piece of work of one machine ([workGroupKey]),
/// listed together under one header, as the desktop sidebar does. Only when
/// it says something: two sessions or more, or lanes still to run; a lone
/// session keeps its own row.
@immutable
class WorkGroup {
  const WorkGroup({
    required this.key,
    required this.machine,
    required this.base,
    required this.members,
    required this.lead,
    this.handedOff = const [],
    required this.names,
    required this.lanes,
    required this.status,
  });

  /// Machine id and [workGroupKey].
  final String key;
  final MachineConnection machine;

  /// The record the header is about ([workGroupBase]).
  final WorkRecord base;

  /// The member rows' keys.
  final List<String> members;

  /// The member a tap on the header opens: the first in [status].
  final AgentRowData lead;

  /// Row keys of tabs whose session handed off to a newer one ([handedOffRow]):
  /// not listed, as the desktop does not list them; the header counts them.
  final List<String> handedOff;

  /// What each member's row says, by row key: a lane's phase, else its own
  /// record's title, else the pane's, without the words they all share.
  final Map<String, String> names;

  /// Lanes no member runs: `waiting` for a session, or `merged`.
  final List<WorkLane> lanes;

  /// The loudest member's status, in [boardOrder]: the section it is in.
  final AgentStatus status;

  /// Sessions, the header's count. Lanes without one are not sessions: the
  /// desktop counts them too, the phone says only what runs.
  int get count => members.length;
}

/// The work groups of [rows], by member row key. [records]: each machine's
/// work records, by machine id, for the base record and the lanes.
Map<String, WorkGroup> workGroups(List<AgentRowData> rows, Map<String, List<WorkRecord>> records) {
  final byKey = <String, List<AgentRowData>>{};
  final gone = <String, List<String>>{};
  for (final r in rows) {
    final k = workGroupKey(r.work);
    // Hidden only under a group that lists the newer session; else a row as usual.
    if (k != null && handedOffRow(r)) {
      gone.putIfAbsent('${r.machine.profile.id}|$k', () => []).add(r.key);
      continue;
    }
    if (k != null) byKey.putIfAbsent('${r.machine.profile.id}|$k', () => []).add(r);
  }
  final out = <String, WorkGroup>{};
  for (final MapEntry(key: key, value: members) in byKey.entries) {
    final all = records[members.first.machine.profile.id] ?? const <WorkRecord>[];
    final recs = {for (final m in members) m.work!}.toList();
    final base = workGroupBase(recs, all);
    final lanes = [
      for (final l in workLanesOf(all, base))
        if (l.record == null || !recs.contains(l.record)) l,
    ];
    final handedOff = gone[key] ?? const <String>[];
    if (members.length + handedOff.length < 2 && lanes.isEmpty) continue;
    final said = [
      for (final m in members)
        m.work!.laneParent != null && m.work!.laneName.isNotEmpty
            ? phaseTitleOf(m.work!.laneName)
            : m.work != base
            ? m.work!.title
            : m.title,
    ];
    final cut = sharedLead(said);
    final status = boardOrder.firstWhere((s) => members.any((m) => m.status == s));
    final group = WorkGroup(
      key: key,
      machine: members.first.machine,
      base: base,
      members: [for (final m in members) m.key],
      lead: members.firstWhere((m) => m.status == status),
      handedOff: handedOff,
      names: {for (final (i, m) in members.indexed) m.key: withoutLead(said[i], cut)},
      lanes: lanes,
      status: status,
    );
    for (final k in [for (final m in members) m.key, ...handedOff]) {
      out[k] = group;
    }
  }
  return out;
}

/// Whether [r]'s agent session handed off to a newer session (`work handoff`,
/// its record's `handed_off`) and its tab is only left open: the desktop does
/// not list it. One that waits for the person is still listed: attention wins.
bool handedOffRow(AgentRowData r) {
  final gone = r.work?.handedOff ?? const <String>[];
  if (gone.isEmpty || r.status == AgentStatus.blocked) return false;
  final s = r.machine.paneById(r.paneId)?.session;
  if (s == null) return false;
  // A `path` session is the transcript, named after the session id.
  final id = s.kind == 'path' ? s.value.split('/').last.replaceFirst(RegExp(r'\.jsonl$'), '') : s.value;
  return gone.contains(id);
}

/// Whether the person pinned this agent on its machine (herdr-core): pinned
/// agents lead their section, then the usual order. Needs you keeps the
/// attention order, which the triage sheet and the decision card walk.
bool _pinned(BoardItem item) => item is PaneItem && item.row.pinned;

/// One line of the agents list.
sealed class AgentEntry {
  const AgentEntry();

  /// What identifies this line across rebuilds, so a line keeps its element
  /// (and any animation in flight) when others come and go around it.
  Key get key;
}

/// A section's header: its name ([sectionLabel]) and, but for Needs you, a
/// tap that folds it.
class AgentHeader extends AgentEntry {
  const AgentHeader(this.section, {required this.expanded});

  final BoardSection section;
  final bool expanded;

  AgentStatus get status => section.status;

  /// Whether the person can fold this section. Needs you never folds: a fold
  /// is kept across launches, and a folded Needs you would hide the one loud
  /// section the board exists for.
  bool get collapsible => status != AgentStatus.blocked;

  @override
  Key get key => ValueKey('header/${status.name}');
}

/// A row stays in the list while its section is folded so that it can
/// animate away; it costs one empty box, not a built row.
class AgentLine extends AgentEntry {
  const AgentLine(this.agent, {required this.open, required this.last, this.front = false, this.name, this.group});

  final AgentRowData agent;
  final bool open;
  final bool last;

  /// In a [WorkGroup]: what its one-line row says ([WorkGroup.names]).
  final String? name;

  /// The group [name] belongs to.
  final WorkGroup? group;

  /// The first row of Needs you: the one decision in front, drawn as a card
  /// with its answers. Every other agent is a row: the other waiting agents
  /// are named in rows under it, so one question is in front and the rest are
  /// known, not stacked as cards the thumb has to scroll past.
  final bool front;

  @override
  Key get key => ValueKey(agent.key);
}

/// A [WorkGroup]'s header, above its rows: the work it is on, and how many
/// sessions and lanes it holds.
class WorkGroupLine extends AgentEntry {
  const WorkGroupLine(this.group, {required this.open, this.expanded = false});

  final WorkGroup group;
  final bool open;

  /// Its session rows are shown ([boardEntries]'s `openGroups`).
  final bool expanded;

  @override
  Key get key => ValueKey('group/${group.key}');
}

/// The place a card held until a moment ago, shrinking to nothing: an agent
/// that stopped waiting leaves Needs you, and the rows below glide up into
/// the gap instead of jumping by a whole card. Only the board adds these, for
/// a fraction of a second; they are not agents and nothing selects them.
class AgentFolding extends AgentEntry {
  const AgentFolding(this.agentKey, this.height);

  final String agentKey;

  /// What the card measured when it left.
  final double height;

  @override
  Key get key => ValueKey('folding/$agentKey');
}

/// How many Idle rows show before the older ones fold behind [AgentMore].
/// Idle is inventory, not a decision: a board with 27 of them buried
/// everything else.
const idleShown = 5;

/// The line that stands for the rows of a section that are folded away ("22
/// more idle", with the names of the first two, so what is inside is not a
/// guess) and opens them in place. It sits after the section's last row;
/// open, it reads "Show less".
class AgentMore extends AgentEntry {
  const AgentMore(this.status, this.hidden, this.names, {required this.open});

  final AgentStatus status;

  /// How many rows the fold holds.
  final int hidden;

  /// The titles of the first rows it holds, to say what is inside.
  final List<String> names;
  final bool open;

  @override
  Key get key => ValueKey('more/${status.name}');
}

/// A session's line, in the section of its status. The board only tells
/// about it (answers are given in the session). [where] is its line under
/// the title ([sessionWhereOnBoard]).
class SessionLine extends AgentEntry {
  const SessionLine(this.session, {required this.open, required this.last, required this.where});

  final AgentSessionView session;
  final bool open;
  final bool last;
  final String where;

  @override
  Key get key => ValueKey('session/${session.key}');
}

/// One row of the board: a terminal agent or an agent session.
sealed class BoardItem {
  const BoardItem();
}

final class PaneItem extends BoardItem {
  const PaneItem(this.row);
  final AgentRowData row;
}

final class SessionItem extends BoardItem {
  const SessionItem(this.session);
  final AgentSessionView session;
}

/// The lines to list: each section's header, then its rows. Needs you never
/// folds, whatever [collapsed] holds ([AgentHeader.collapsible]), and its
/// first row that can be answered is the one in front ([AgentLine.front]).
/// [showMachine]: the board spans several machines, so a session's line says
/// its machine (a terminal agent's [AgentRowData.subtitle] already does).
///
/// Idle shows its newest [idleShown] rows and folds the older ones behind one
/// [AgentMore] line after its rows (opened by [idleOpen]), unless folding
/// would hide a single row; with [idleFold], exactly those rows
/// ([idleFoldFor]: never one the person has seen during this look). The rows
/// are in the list either way, closed, so that they animate away.
List<AgentEntry> boardEntries(
  BoardLayout layout, {
  Set<AgentStatus> collapsed = const {},
  bool idleOpen = false,
  bool showMachine = false,
  Set<String>? idleFold,
  Set<String> openGroups = const {},
}) {
  bool expanded(AgentStatus s) => s == AgentStatus.blocked || !collapsed.contains(s);
  return [
    for (final section in layout.sections) ...[
      AgentHeader(section, expanded: expanded(section.status)),
      ..._sectionLines(
        section,
        open: expanded(section.status),
        foldOpen: idleOpen,
        fold: idleFold,
        showMachine: showMachine,
        openGroups: openGroups,
      ),
    ],
  ];
}

/// The folded sections kept across a reclaimed process: one status name per
/// line ([foldedSectionsText]). A name this version does not know (a project
/// key kept by 0.1.47, a status that went) is ignored, and Needs you never
/// folds, so no restored text can fold it or throw.
Set<AgentStatus> foldedSectionsOf(String text) {
  final names = text.split('\n').toSet();
  return {
    for (final s in AgentStatus.values)
      if (s != AgentStatus.blocked && names.contains(s.name)) s,
  };
}

/// [sections] as [foldedSectionsOf] reads them.
String foldedSectionsText(Set<AgentStatus> sections) => [
  for (final s in AgentStatus.values)
    if (sections.contains(s)) s.name,
].join('\n');

/// The rows the person has seen on the board during this look, by item key
/// ([idleFoldFor]). The board drops it when it is looked at afresh (shown
/// again, the app back from the background).
typedef SeenRows = Set<String>;

String _itemKey(BoardItem item) => switch (item) {
  PaneItem(:final row) => 'p:${row.key}',
  SessionItem(:final session) => 's:${session.key}',
};

String _titleOf(BoardItem item) => switch (item) {
  PaneItem(:final row) => row.title,
  SessionItem(:final session) => session.title,
};

/// The rows the fold would hold now, by index: Idle's rows but the newest
/// [idleShown]. None when folding would hide a single row.
///
/// A work group counts as one row and folds whole.
Set<int> _foldNow(BoardSection section) {
  if (section.status != AgentStatus.idle) return const {};
  final units = <List<int>>[];
  WorkGroup? last;
  for (final (i, item) in section.items.indexed) {
    final g = item is PaneItem ? section.groups[item.row.key] : null;
    if (g != null && g == last) {
      units.last.add(i);
    } else {
      units.add([i]);
    }
    last = g;
  }
  return units.length > idleShown + 1 ? {for (final u in units.skip(idleShown)) ...u} : const {};
}

/// What the Idle fold holds now, by item key: Idle's rows past the newest
/// [idleShown], but never one in [seen], and nothing when that would hide a
/// single row. Adds to [seen] every row of [layout] that it leaves in view.
/// The board calls it on every build and drops [seen] when it is looked at
/// afresh (shown again, the app back from the background).
///
/// Why (owner decision, a predictable board): a fold worked out on every
/// build hid a row the moment another agent went idle, under the person's
/// eyes. A row the person has seen (in Idle or anywhere else) stays in view
/// until the next look; a row they never saw, such as a machine's agents
/// arriving after the board opened, folds as usual.
Set<String> idleFoldFor(BoardLayout layout, SeenRows seen) {
  final idle = layout.section(AgentStatus.idle);
  final hidden = idle == null
      ? <String>{}
      : {
          for (final i in _foldNow(idle))
            if (!seen.contains(_itemKey(idle.items[i]))) _itemKey(idle.items[i]),
        };
  final fold = hidden.length > 1 ? hidden : const <String>{};
  for (final item in layout.items) {
    final key = _itemKey(item);
    if (!fold.contains(key)) seen.add(key);
  }
  return fold;
}

/// The rows of [section] its fold holds, by index: with [fold], those whose
/// key it holds; without, the fold as it would be now.
Set<int> _folded(BoardSection section, Set<String>? fold) {
  if (section.status != AgentStatus.idle) return const {};
  if (fold == null) return _foldNow(section);
  return {
    for (final (i, item) in section.items.indexed)
      if (fold.contains(_itemKey(item))) i,
  };
}

List<AgentEntry> _sectionLines(
  BoardSection section, {
  required bool open,
  required bool foldOpen,
  required bool showMachine,
  Set<String>? fold,
  Set<String> openGroups = const {},
}) {
  final items = section.items;
  final hidden = _folded(section, fold);
  final foldable = hidden.isNotEmpty;
  final folded = foldable && !foldOpen;
  final blocked = section.status == AgentStatus.blocked;

  WorkGroup? groupAt(int i) => switch (items[i]) {
    PaneItem(:final row) => section.groups[row.key],
    _ => null,
  };
  bool inView(int i) => open && (!folded || !hidden.contains(i));
  // A group is one row, as on the desktop: its sessions show when the person
  // opens it, but one that waits for them always does (attention wins).
  bool shownAt(int i) =>
      inView(i) &&
      switch ((groupAt(i), items[i])) {
        (final g?, PaneItem(:final row)) => openGroups.contains(g.key) || row.status == AgentStatus.blocked,
        _ => true,
      };

  AgentEntry line(int i) {
    final shown = shownAt(i);
    final group = groupAt(i);
    // A group's rows run on without a rule; its last one closes it.
    final last = i == items.length - 1 || (group != null && groupAt(i + 1) == group);
    return switch (items[i]) {
      PaneItem(:final row) => AgentLine(
        row,
        open: shown,
        last: last,
        front: blocked && i == 0 && !row.stale,
        name: group?.names[row.key],
        group: group,
      ),
      SessionItem(:final session) => SessionLine(
        session,
        open: shown,
        last: last,
        where: sessionWhereOnBoard(session, showMachine: showMachine),
      ),
    };
  }

  AgentMore more() {
    final inFold = [for (final i in hidden) items[i]];
    return AgentMore(section.status, inFold.length, [
      for (final item in inFold.take(2)) _titleOf(item),
    ], open: foldOpen);
  }

  return [
    for (var i = 0; i < items.length; i++) ...[
      if (groupAt(i) case final g? when i == 0 || groupAt(i - 1) != g)
        WorkGroupLine(
          g,
          open: [for (var j = i; j < items.length && groupAt(j) == g; j++) inView(j)].any((s) => s),
          expanded: openGroups.contains(g.key),
        ),
      line(i),
    ],
    // After the section's rows, open ("Show less") or closed ("12 more idle").
    if (foldable && open) more(),
  ];
}

/// Entry key to its index, for `findChildIndexCallback`.
Map<Key, int> entryIndexes(List<AgentEntry> entries) => {for (final (i, e) in entries.indexed) e.key: i};

/// The state that most needs the person, to colour a summary of several
/// machines: something to fix, then something to approve, then waiting.
LinkState worstLinkState(Iterable<LinkState> states) {
  const order = [
    LinkState.attention,
    LinkState.approval,
    LinkState.reconnecting,
    LinkState.connecting,
    LinkState.offline,
  ];
  return states.reduce((a, b) => order.indexOf(b) < order.indexOf(a) ? b : a);
}
