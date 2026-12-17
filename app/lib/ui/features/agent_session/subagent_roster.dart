import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../data/acp/subagents/subagent_run.dart';
import '../../../data/repositories/agent_session.dart';
import '../../../data/words/plural.dart';

import 'package:herdr_mobile/ui/core/kit.dart';

import 'agent_session_navigation.dart';
import 'observed_roster.dart' show showObservedSubagents;
import 'session_select.dart';
import 'subagent_card.dart';
import 'subagent_format.dart';

class _ChipSnap {
  const _ChipSnap(this.summary, this.blocked, this.live, this.observedTotal, this.observedRunning, this.partial);

  final SubagentSummary summary;
  final int blocked;
  final bool live;
  final int observedTotal;
  final int observedRunning;

  /// The phone has read only the end of the log: the observed total is of that
  /// part.
  final bool partial;

  @override
  bool operator ==(Object other) =>
      other is _ChipSnap &&
      other.summary == summary &&
      other.blocked == blocked &&
      other.live == live &&
      other.observedTotal == observedTotal &&
      other.observedRunning == observedRunning &&
      other.partial == partial;

  @override
  int get hashCode => Object.hash(summary, blocked, live, observedTotal, observedRunning, partial);
}

_ChipSnap _chipSnap(AgentSessionView s) => _ChipSnap(
  s.subagentSummary,
  blockedRunIds(s.state).length,
  // A log-followed session has no runs: its words are as live as its link.
  s.subagents.isNotEmpty ? s.link == AgentLink.live : runsAreLive(s.state, linkLive: s.link == AgentLink.live),
  s.subagents.length,
  s.subagents.where((e) => e.state == SubagentState.running).length,
  s.earlier != EarlierHistory.none,
);

/// What the roster's way in says: `3 subagents`, `1 of 3 running`, `1 needs
/// you`, `1 of 3 failed`; for a session followed through its log `6 running`
/// (the total is in the sheet) or `66+ subagents` (the `+`: only the end of
/// the log is read). [loud] when it needs the person or something failed.
/// Null without subagents.
({String label, bool loud, bool failed})? _chipWords(_ChipSnap v) {
  final observed = v.observedTotal > 0;
  final total = observed ? v.observedTotal : v.summary.total;
  if (total == 0) return null;
  final running = observed ? v.observedRunning : v.summary.active;
  if (!observed && v.live && v.blocked > 0) return (label: needYou(v.blocked), loud: true, failed: false);
  if (running > 0 && v.live) {
    return (label: observed ? '$running running' : '$running of $total running', loud: false, failed: false);
  }
  if (!observed && v.summary.failed > 0) {
    return (label: '${v.summary.failed} of $total failed', loud: true, failed: true);
  }
  final label = observed ? '$total${v.partial ? '+' : ''} ${plural(total, 'subagent')}' : countOf(total, 'subagent');
  return (label: label, loud: false, failed: false);
}

/// The chip under the bar that opens the roster, the index of every subagent
/// of the session, for an agent that talks ACP (their [SubagentRun]s) and for
/// one followed through its log (the observed roster). Under the bar it shows
/// only when a subagent needs the person or failed ([attentionOnly]): a
/// count of running subagents took a row of every busy chat, and the ⋯ sheet
/// holds it ([SubagentsOption]; owner, 2026-12-17). Takes no room otherwise.
class SubagentsChip extends StatelessWidget {
  const SubagentsChip({super.key, required this.session, this.attentionOnly = false});

  final AgentSessionView session;
  final bool attentionOnly;

  @override
  Widget build(BuildContext context) => SessionSelect<_ChipSnap>(
    session: session,
    select: _chipSnap,
    builder: (context, v) {
      final ds = context.ds;
      final words = _chipWords(v);
      if (words == null || (attentionOnly && !words.loud)) return const SizedBox.shrink();
      final tint = !words.loud
          ? null
          : words.failed
          ? ds.dangerText
          : ds.blockedText;
      return Padding(
        padding: const EdgeInsets.only(bottom: Gap.hair),
        child: AppChip(
          label: words.label,
          tint: tint,
          leading: Icon(HerdrIcons.agents, size: IconSize.inline, color: tint ?? ds.textSecondary),
          onTap: () => showSubagents(context, session),
        ),
      );
    },
  );
}

/// The roster's row in the session's ⋯ sheet: `Subagents`, with what the
/// chip would say. Takes no room without subagents. [onTap] closes the sheet
/// first.
class SubagentsOption extends StatelessWidget {
  const SubagentsOption({super.key, required this.session, required this.onTap});

  final AgentSessionView session;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => SessionSelect<_ChipSnap>(
    session: session,
    select: _chipSnap,
    builder: (context, v) {
      final words = _chipWords(v);
      if (words == null) return const SizedBox.shrink();
      return SheetActionRow(
        action: SheetAction(label: 'Subagents \u00b7 ${words.label}', icon: HerdrIcons.agents, onTap: onTap),
        onTap: onTap,
      );
    },
  );
}

/// The roster as a sheet. An observed session lists its subagents from the
/// log; an ACP session lists its runs, grouped Waiting, Running, Finished.
Future<void> showSubagents(BuildContext context, AgentSessionView session) {
  if (session.isObserved || session.subagents.isNotEmpty) {
    return showObservedSubagents(context, session);
  }
  return showAppSheet<void>(context, builder: (ctx) => SubagentRoster(session: session));
}

class _RosterSnap {
  const _RosterSnap(this.runs, this.blocked, this.live);

  final List<SubagentRun> runs;
  final Set<String> blocked;
  final bool live;

  bool sameAs(_RosterSnap o) => identical(runs, o.runs) && live == o.live && setEquals(blocked, o.blocked);
}

/// Up to this many lines the sheet is as tall as its lines; past it, it is
/// as tall as a list sheet grows and the list is lazy.
const _shrinkWrapUntil = 8;

/// Every subagent of an ACP session, grouped: Waiting (the ones that need the
/// person first), Running, Finished (failed first). A row is the same card as
/// in the work log; a tap opens the run. Virtualized past [_shrinkWrapUntil]
/// lines, so 25 subagents cost what the ones on screen cost.
class SubagentRoster extends StatelessWidget {
  const SubagentRoster({super.key, required this.session});

  final AgentSessionView session;

  void _open(BuildContext context, String runId) {
    final navigator = Navigator.of(context)..pop();
    // ignore: use_build_context_synchronously
    unawaited(openSubagentRun(navigator.context, session, runId));
  }

  @override
  Widget build(BuildContext context) => SessionSelect<_RosterSnap>(
    session: session,
    select: (s) =>
        _RosterSnap(s.subagentRuns, blockedRunIds(s.state), runsAreLive(s.state, linkLive: s.link == AgentLink.live)),
    same: (a, b) => a.sameAs(b),
    builder: (context, snap) {
      final ds = context.ds;
      final items = rosterOf(snap.runs, blocked: snap.blocked, live: snap.live);
      final summary = SubagentSummary.of(snap.runs);
      final list = ListView.builder(
        shrinkWrap: items.length <= _shrinkWrapUntil,
        padding: const EdgeInsets.only(left: Gap.sm, right: Gap.sm, bottom: Gap.sm),
        itemCount: items.length,
        itemBuilder: (context, i) => switch (items[i]) {
          RosterHeader(:final section, :final count) => Padding(
            padding: const EdgeInsets.fromLTRB(Gap.xs, Gap.md, Gap.xs, Gap.xs),
            child: Semantics(
              header: true,
              child: Text(
                '${section.title} · $count',
                style: Type.labelStrong.copyWith(color: ds.textSecondary, fontFeatures: Type.tabular),
              ),
            ),
          ),
          RosterEntry(:final run, :final tone) => Padding(
            padding: const EdgeInsets.only(bottom: Gap.xs),
            child: SubagentCard(
              key: ValueKey(run.id),
              session: session,
              run: run,
              tone: tone,
              onOpen: () => _open(context, run.id),
            ),
          ),
        },
      );
      return SheetScaffold(
        title: summary.total == 0 ? 'Subagents' : 'Subagents · ${summary.total}',
        kind: SheetKind.list,
        scrolls: items.isNotEmpty,
        child: items.isEmpty
            ? const EmptyState.inline(
                'No subagents yet.',
                padding: EdgeInsets.only(left: Gap.lg, right: Gap.lg, bottom: Gap.sm),
              )
            : list,
      );
    },
  );
}
