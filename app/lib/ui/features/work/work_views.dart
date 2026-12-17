import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../../data/models/work_record.dart';
import '../../../data/repositories/fleet_repository.dart';
import '../../../data/repositories/machine_connection.dart';
import '../../../data/repositories/work_records.dart';
import '../../core/kit.dart';
import '../../../data/words/plural.dart';
import '../../support/open_link.dart';

// What `work` records say about a pane's feature branch (PR, CI, phases,
// tasks), drawn where the person already looks: a line on the board, chips in
// the agent screen, a sheet one tap down, and the Work page. Design:
// docs/design/work/project/*.dc.html. Quiet by rule: nothing here is louder
// than an agent that needs the person; colour only names a state (CI, a task).

/// A PR's freshness limit: the record's hook looks it up at most every 120 s
/// while an agent works, so older than this says the hook stopped.
// design-lint: allow(raw-duration) an age threshold for a label, not a timer or an animation
const _prStaleAfter = Duration(minutes: 10);

/// A machine whose records were read longer ago than this is stale.
// design-lint: allow(raw-duration) an age threshold for a label, not a timer or an animation
const _readStaleAfter = Duration(minutes: 3);

/// `CI pass`, `CI fail`, `CI running`, `no checks`; `merged`, `closed` once the PR is.
/// A PR the Stop hook has not looked up yet (no `ci`, seen on rei) is `not checked`,
/// never `no checks`, which would claim something unknown.
String ciWord(WorkPr pr) => switch ((pr.state, pr.ci)) {
  ('merged', _) => 'merged',
  ('closed', _) => 'closed',
  (_, 'pass') => 'CI pass',
  (_, 'fail') => 'CI fail',
  (_, 'running') => 'CI running',
  (_, '') => 'not checked',
  _ => 'no checks',
};

Color ciInk(Ds ds, WorkPr pr) => switch ((pr.state, pr.ci)) {
  ('merged', _) => ds.done,
  ('closed', _) => ds.textMuted,
  (_, 'pass') => ds.done,
  (_, 'fail') => ds.dangerText,
  (_, 'running') => ds.accentText,
  _ => ds.textMuted,
};

/// `phase 2/4 Build`, or the record's status when no change is planned.
String phaseWord(WorkProgress p) => 'phase ${p.phase}/${p.phases}${p.phaseTitle.isEmpty ? '' : ' ${p.phaseTitle}'}';

/// `just now`, `4m ago`, `2h ago`, `3d ago`.
String agoWord(Duration d) => d.inMinutes < 1
    ? 'just now'
    : d.inHours < 1
    ? '${d.inMinutes}m ago'
    : d.inDays < 2
    ? '${d.inHours}h ago'
    : '${d.inDays}d ago';

/// The ruler: one 4 dp vertical tick per task across the full width (verified,
/// ticked, open), the task the work is on taller and in the working colour,
/// phases a wider gap apart. Owner pick (2026-12-17, Antialgorithm's ruler):
/// tall ticks read at a glance where 4 dp segments blurred into a line. A plan
/// too long for the width thins its ticks rather than overflow.
class WorkBar extends StatelessWidget {
  const WorkBar({super.key, required this.progress});

  final WorkProgress progress;

  static const _tick = Gap.xs;
  static const _low = 10.0;
  static const height = 18.0;

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final grid = progress.grid;
    final current = progress.current;
    Color ink(int p, int t) => current == (p, t)
        ? ds.working
        : switch (grid[p][t]) {
            WorkMark.verified => ds.done,
            WorkMark.ticked => Color.lerp(ds.done, ds.surface, .5)!,
            WorkMark.open => ds.border,
          };
    final tasks = grid.fold(0, (n, p) => n + p.length);
    return ExcludeSemantics(
      child: SizedBox(
        height: height,
        child: LayoutBuilder(
          builder: (context, box) {
            // At most half of each task's share, so a tick never touches the next.
            final room = box.maxWidth - Gap.sm * (grid.length - 1);
            final w = tasks == 0 ? _tick : (room / tasks / 2).clamp(1.0, _tick);
            return Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                for (var p = 0; p < grid.length; p++) ...[
                  if (p > 0) const SizedBox(width: Gap.sm),
                  Expanded(
                    flex: grid[p].isEmpty ? 1 : grid[p].length,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        for (var t = 0; t < grid[p].length; t++)
                          SizedBox(
                            width: w,
                            height: current == (p, t) ? height : _low,
                            child: ColoredBox(color: ink(p, t)),
                          ),
                      ],
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

/// The board's work line: `#412 CI running · phase 2/4 Build 5/9`, the task
/// bar, and (with [showNow]) `Now 2.4 …`. A tap opens the work sheet.
class WorkLine extends StatelessWidget {
  const WorkLine({super.key, required this.record, required this.machine, this.showNow = true});

  final WorkRecord record;
  final MachineConnection machine;
  final bool showNow;

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final pr = record.pr;
    final p = record.progress;
    final caption = Type.caption.copyWith(color: ds.textMuted);
    final now = p?.firstOpen ?? (record.next.isEmpty ? null : record.next);
    final said = [
      if (pr != null) '#${pr.number} ${ciWord(pr)}' else 'no PR',
      if (p != null && p.total > 0) '${phaseWord(p)}, ${p.done} of ${p.total} tasks',
      if (showNow && now != null) 'now $now',
    ].join(', ');
    return Semantics(
      button: true,
      label: 'Work: $said',
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => unawaited(showWorkSheet(context, machine, record.slug)),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: Gap.sm),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  if (pr != null) ...[
                    Text('#${pr.number}', style: Mono.small.copyWith(color: ds.textSecondary)),
                    const SizedBox(width: Gap.sm),
                    Text(ciWord(pr), style: caption.copyWith(color: ciInk(ds, pr))),
                  ] else
                    Text('no PR', style: caption),
                  const Spacer(),
                  if (p != null && p.total > 0) ...[
                    Flexible(
                      child: Text(phaseWord(p), maxLines: 1, overflow: TextOverflow.ellipsis, style: caption),
                    ),
                    const SizedBox(width: Gap.sm),
                    Text('${p.done}/${p.total}', style: Mono.small.copyWith(color: ds.textSecondary)),
                  ],
                ],
              ),
              if (p != null && p.grid.isNotEmpty) ...[const SizedBox(height: Gap.sm), WorkBar(progress: p)],
              if (showNow && now != null) ...[
                const SizedBox(height: Gap.xs + Gap.hair),
                Text.rich(
                  TextSpan(
                    text: 'Now ',
                    children: [
                      TextSpan(
                        text: now,
                        // design-lint: allow(raw-type) colour only, the size and weight come from the line
                        style: TextStyle(color: ds.text),
                      ),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: caption,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// The agent screen's status block, between hairlines under the bar
/// (Unslop's Agent): what it is on now, the big task count and the PR's
/// word, the ruler, and the phase. One line (`Work · active`, the PR) when the
/// record has no plan. A tap opens the work sheet. Nothing when the folder
/// has no record.
class WorkStatus extends StatelessWidget {
  const WorkStatus({super.key, required this.machine, required this.cwd});

  final MachineConnection machine;
  final String? cwd;

  @override
  Widget build(BuildContext context) {
    // A session hosted without the fleet (a preview, a test) has no records to show.
    final work = context.read<FleetRepository?>()?.work;
    if (work == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: work,
      builder: (context, _) {
        final r = work.recordFor(machine.profile.id, cwd);
        return r == null ? const SizedBox.shrink() : _block(context, r);
      },
    );
  }

  Widget _block(BuildContext context, WorkRecord r) {
    final ds = context.ds;
    final pr = r.pr;
    final p = r.progress;
    final planned = p != null && p.total > 0;
    final caption = Type.caption.copyWith(color: ds.textSecondary);
    final now = p?.firstOpen ?? (r.next.isEmpty ? null : r.next);
    final head = planned && now != null ? now : (r.status.isEmpty ? 'Work' : 'Work · ${r.status}');
    // On the count row when there is one, so the task gets the whole width at 320 dp and large text.
    final prWord = Text(
      pr == null ? 'no PR' : '#${pr.number} ${ciWord(pr)}',
      style: Mono.fact.copyWith(color: pr == null ? ds.textMuted : ciInk(ds, pr)),
    );
    final said = [
      head,
      if (pr != null) 'pull request ${pr.number}, ${ciWord(pr)}',
      if (planned) '${p.done} of ${p.total} tasks, ${phaseWord(p)}',
    ].join(', ');
    return Semantics(
      button: true,
      label: said,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => unawaited(showWorkSheet(context, machine, r.slug)),
        child: Container(
          margin: const EdgeInsets.fromLTRB(Gap.gutter, Gap.sm, Gap.gutter, 0),
          padding: const EdgeInsets.symmetric(vertical: Gap.md),
          decoration: BoxDecoration(
            border: Border.symmetric(horizontal: BorderSide(color: ds.hairline)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Expanded(
                    child: Text(
                      head,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Type.row.copyWith(color: ds.text, fontWeight: FontWeight.w600),
                    ),
                  ),
                  if (!planned) ...[const SizedBox(width: Gap.sm), prWord],
                ],
              ),
              if (planned) ...[
                const SizedBox(height: Gap.xs),
                // The PR word moves under the count when both do not fit (320 dp, large text), never cut.
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.end,
                  spacing: Gap.sm,
                  children: [
                    Text.rich(
                      TextSpan(
                        text: '${p.done}',
                        style: Mono.count.copyWith(color: ds.text),
                        children: [
                          TextSpan(
                            text: ' of ${p.total} tasks',
                            style: Mono.fact.copyWith(color: ds.textSecondary),
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(bottom: Gap.hair),
                      child: prWord,
                    ),
                  ],
                ),
                if (p.grid.isNotEmpty) ...[const SizedBox(height: Gap.sm), WorkBar(progress: p)],
                const SizedBox(height: Gap.sm),
                Text(
                  'Phase ${p.phase} of ${p.phases}${p.phaseTitle.isEmpty ? '' : ', ${p.phaseTitle}'}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: caption,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// The record [slug] of [machine], kept current while the sheet is open.
Future<void> showWorkSheet(BuildContext context, MachineConnection machine, String slug) {
  final work = context.read<FleetRepository>().work;
  return showAppSheet<void>(
    context,
    builder: (ctx) => ListenableBuilder(
      listenable: work,
      builder: (context, _) {
        final read = work.of(machine.profile.id);
        final r = read?.records.where((x) => x.slug == slug).firstOrNull;
        if (r == null) {
          return const SheetScaffold(
            kind: SheetKind.list,
            child: EmptyState.inline('This work record is gone from the machine.'),
          );
        }
        final url = r.pr?.url;
        // No sheet title: the body leads with the desktop work panel's header
        // ('Work · machine', then the title large), where a list sheet's
        // title is a small grey label.
        return SheetScaffold(
          kind: SheetKind.list,
          actions: [
            if (url != null && url.startsWith('https://'))
              AppButton(
                label: 'Open PR',
                icon: LucideIcons.gitPullRequest,
                kind: AppButtonKind.secondary,
                onPressed: () => unawaited(openInBrowser(url)),
              ),
          ],
          child: _WorkSheetBody(record: r, machine: machine, read: read!),
        );
      },
    ),
  );
}

class _WorkSheetBody extends StatefulWidget {
  const _WorkSheetBody({required this.record, required this.machine, required this.read});

  final WorkRecord record;
  final MachineConnection machine;
  final MachineWork read;

  @override
  State<_WorkSheetBody> createState() => _WorkSheetBodyState();
}

class _WorkSheetBodyState extends State<_WorkSheetBody> {
  /// The phase shown open: the current one until the person picks.
  String? _open;
  bool _picked = false;

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final r = widget.record;
    final pr = r.pr;
    final p = r.progress;
    final now = DateTime.now();
    final phases = r.phases;
    final currentPhase = phases.where((ph) => ph.tasks.any((t) => !t.checked)).firstOrNull?.id;
    final open = _picked ? _open : currentPhase;
    final readAge = now.difference(widget.read.readAt);
    final label = Type.secondary.copyWith(color: ds.textMuted);
    final value = Type.secondary.copyWith(color: ds.text);

    Widget field(String name, Widget v) => Padding(
      padding: const EdgeInsets.only(bottom: Gap.sm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: Gap.xxl * 2 + Gap.sm,
            child: Text(name, style: label),
          ),
          const SizedBox(width: Gap.md),
          Expanded(child: v),
        ],
      ),
    );

    final checked = pr?.checkedAt;
    final prAge = checked == null ? null : now.difference(checked);
    final running = [...r.running, if (r.subagents > 0) r.subagents == 1 ? '1 subagent' : '${r.subagents} subagents'];
    // The sheet's own inset (4) plus 16 puts the header and rows on the
    // 20 gutter its actions use.
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Gap.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  'Work · ${widget.machine.profile.label}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Type.caption.copyWith(color: ds.textMuted),
                ),
              ),
              const SizedBox(width: Gap.md),
              Text(
                [r.status, if (readAge > _readStaleAfter) 'read ${agoWord(readAge)}'].join(' · '),
                style: Type.captionStrong.copyWith(color: r.status == 'blocked' ? ds.blockedText : ds.textSecondary),
              ),
            ],
          ),
          const SizedBox(height: Gap.xs),
          Semantics(
            header: true,
            child: Text(r.title, style: Type.title.copyWith(color: ds.text)),
          ),
          if (r.summary.isNotEmpty) ...[
            const SizedBox(height: Gap.xs),
            Text(r.summary, style: Type.secondary.copyWith(color: ds.textSecondary)),
          ],
          const SizedBox(height: Gap.lg),
          field(
            'PR',
            pr == null
                ? Text('no PR', style: label)
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: '#${pr.number}',
                              style: Mono.small.copyWith(color: ds.text),
                            ),
                            TextSpan(text: ' ${pr.draft ? 'draft' : pr.state} · '),
                            TextSpan(
                              text: ciWord(pr),
                              // design-lint: allow(raw-type) colour only, the size and weight come from the line
                              style: TextStyle(color: ciInk(ds, pr)),
                            ),
                            if (pr.review.isNotEmpty) TextSpan(text: ' · ${pr.review.replaceAll('_', ' ')}'),
                            if (pr.conflict)
                              TextSpan(
                                text: ' · conflict',
                                // design-lint: allow(raw-type) colour only, the size and weight come from the line
                                style: TextStyle(color: ds.dangerText),
                              ),
                          ],
                        ),
                        style: value,
                      ),
                      if (prAge != null)
                        Text(
                          prAge > _prStaleAfter ? 'stale · checked ${agoWord(prAge)}' : 'checked ${agoWord(prAge)}',
                          style: Type.caption.copyWith(color: prAge > _prStaleAfter ? ds.blockedText : ds.textMuted),
                        ),
                    ],
                  ),
          ),
          field(
            'Ticket',
            r.tickets.isEmpty
                ? Text('none', style: label)
                : Text(r.tickets.join(', '), style: Mono.small.copyWith(color: ds.text)),
          ),
          if (r.branch.isNotEmpty) field('Branch', Text(r.branch, style: Mono.small.copyWith(color: ds.text))),
          field(
            'Progress',
            p == null
                ? Text('no OpenSpec change', style: label)
                : Text(
                    'phase ${p.phase}/${p.phases} · tasks ${p.done}/${p.total}'
                    '${p.verified > 0 ? ' · verified ${p.verified}' : ''}',
                    style: value,
                  ),
          ),
          if (phases.isNotEmpty) ...[
            const SizedBox(height: Gap.sm),
            Text(
              p?.change == null ? 'Phases' : 'OpenSpec · ${p!.change}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Type.labelStrong.copyWith(color: ds.textMuted),
            ),
            const SizedBox(height: Gap.xs),
            for (final ph in phases) ...[
              _PhaseRow(
                phase: ph,
                current: ph.id == currentPhase,
                open: ph.id == open,
                onTap: () => setState(() {
                  _picked = true;
                  _open = open == ph.id ? null : ph.id;
                }),
              ),
              if (ph.id == open) _PhaseTasks(phase: ph),
            ],
          ],
          const SizedBox(height: Gap.md),
          if (p?.firstOpen != null || r.next.isNotEmpty) field('Next', Text(p?.firstOpen ?? r.next, style: value)),
          if (running.isNotEmpty)
            field('Running', Text(running.join(' · '), style: Mono.small.copyWith(color: ds.text))),
          if (r.pending && r.handoffFor != null)
            field('Handoff', Text('waiting: ${r.handoffFor}', style: value))
          else if (r.handoffPolicy == 'auto')
            field(
              'Handoff',
              Text(
                r.handoffTokens == null
                    ? 'auto at phase end'
                    : 'auto at phase end or ${r.handoffTokens! ~/ 1000}k tokens',
                style: value,
              ),
            ),
          const SizedBox(height: Gap.md),
        ],
      ),
    );
  }
}

class _PhaseRow extends StatelessWidget {
  const _PhaseRow({required this.phase, required this.current, required this.open, required this.onTap});

  final WorkPhase phase;
  final bool current;
  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final complete = phase.tasks.isNotEmpty && phase.done == phase.tasks.length;
    return Semantics(
      button: true,
      expanded: open,
      child: PressBuilder(
        onTap: onTap,
        builder: (context, pressed) => Container(
          constraints: const BoxConstraints(minHeight: kMinTap),
          padding: const EdgeInsets.symmetric(horizontal: Gap.md),
          decoration: BoxDecoration(
            color: pressed ? ds.fillPressed : (current ? ds.accentWash : ds.fill),
            borderRadius: BorderRadius.circular(Radii.xs),
          ),
          margin: const EdgeInsets.only(bottom: Gap.xs),
          child: Row(
            children: [
              // The desktop work panel's phase mark: a tick when done, the
              // working dot on the current phase, a ring for the rest. No
              // number: the phase name carries it.
              SizedBox(
                width: IconSize.row,
                child: Center(
                  child: complete
                      ? Icon(LucideIcons.check, size: IconSize.inline, color: ds.done)
                      : Container(
                          width: Gap.sm,
                          height: Gap.sm,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: current ? ds.working : null,
                            border: current ? null : Border.all(color: ds.textTertiary),
                          ),
                        ),
                ),
              ),
              const SizedBox(width: Gap.sm),
              Expanded(
                child: Text(
                  phase.name,
                  style: (current ? Type.secondaryStrong : Type.secondary).copyWith(
                    color: complete || current ? ds.text : ds.textSecondary,
                  ),
                ),
              ),
              Text('${phase.done}/${phase.tasks.length}', style: Mono.small.copyWith(color: ds.textMuted)),
            ],
          ),
        ),
      ),
    );
  }
}

class _PhaseTasks extends StatelessWidget {
  const _PhaseTasks({required this.phase});

  final WorkPhase phase;

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final current = phase.tasks.where((t) => !t.checked).firstOrNull;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.md, Gap.xs, Gap.md, Gap.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final t in phase.tasks)
            Padding(
              padding: const EdgeInsets.only(bottom: Gap.xs + Gap.hair),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: Gap.lg,
                    child: Text(
                      t == current ? '›' : (t.checked ? '✓' : '○'),
                      style: Mono.small.copyWith(
                        color: t == current
                            ? ds.working
                            : t.failed
                            ? ds.dangerText
                            : t.verified
                            ? ds.done
                            : t.checked
                            ? Color.lerp(ds.done, ds.surface, .5)
                            : ds.textTertiary,
                      ),
                    ),
                  ),
                  const SizedBox(width: Gap.sm),
                  Text(t.id, style: Mono.small.copyWith(color: ds.textMuted)),
                  const SizedBox(width: Gap.sm),
                  Expanded(
                    child: Text(
                      t.text,
                      style: Type.secondary.copyWith(
                        color: t == current ? ds.text : (t.checked ? ds.textSecondary : ds.textMuted),
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Every machine's records, by machine: status, branch, PR and CI, phase and
/// tasks, and the lanes of a change run in parallel. Opened from the board's
/// footer; a record opens its sheet.
class WorkScreen extends StatelessWidget {
  const WorkScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final fleet = context.read<FleetRepository>();
    return Scaffold(
      backgroundColor: ds.bg,
      body: ListenableBuilder(
        listenable: fleet.work,
        builder: (context, _) {
          final now = DateTime.now();
          final machines = [
            for (final c in fleet.connections)
              if (fleet.work.of(c.profile.id) case final read?) (c, read),
          ];
          final all = [for (final (_, read) in machines) ...read.records.where((r) => r.laneParent == null)];
          final active = all.where((r) => r.status == 'active' || r.status == 'blocked').length;
          final review = all.where((r) => r.status == 'review').length;
          return CustomScrollView(
            slivers: [
              SliverLargeTitle.back(
                title: 'Work',
                subtitle: Text(
                  [
                    if (active > 0) '$active active',
                    if (review > 0) '$review review',
                    if (active + review == 0) countOf(all.length, 'record'),
                  ].join(' · '),
                  style: Type.secondary.copyWith(color: ds.textSecondary),
                ),
              ),
              if (machines.isEmpty)
                const SliverFillRemaining(
                  hasScrollBody: false,
                  child: EmptyState(
                    title: 'No work records',
                    message: 'Machines whose work command has feed show their records here.',
                  ),
                ),
              for (final (machine, read) in machines) ...[
                SliverToBoxAdapter(
                  child: SectionLabel(
                    label: machine.profile.label,
                    trailing: Text(
                      !machine.isLive || now.difference(read.readAt) > _readStaleAfter
                          ? 'stale · read ${agoWord(now.difference(read.readAt))}'
                          : 'read ${agoWord(now.difference(read.readAt))}',
                      style: Type.caption.copyWith(
                        color: !machine.isLive || now.difference(read.readAt) > _readStaleAfter
                            ? ds.blockedText
                            : ds.textMuted,
                      ),
                    ),
                  ),
                ),
                SliverList.list(
                  children: [
                    for (final r in _ordered(read.records))
                      _WorkRow(
                        record: r,
                        machine: machine,
                        lanes: read.records.where((l) => l.laneParent == r.slug).toList(),
                      ),
                  ],
                ),
              ],
              SliverToBoxAdapter(child: SizedBox(height: MediaQuery.paddingOf(context).bottom + Gap.xl)),
            ],
          );
        },
      ),
    );
  }

  /// Parents only, what needs a person first: blocked, review, active, idle, done.
  static List<WorkRecord> _ordered(List<WorkRecord> records) {
    const rank = {'blocked': 0, 'review': 1, 'active': 2, 'idle': 3};
    return records.where((r) => r.laneParent == null).toList()
      ..sort((a, b) => (rank[a.status] ?? 4).compareTo(rank[b.status] ?? 4));
  }
}

class _WorkRow extends StatelessWidget {
  const _WorkRow({required this.record, required this.machine, required this.lanes});

  final WorkRecord record;
  final MachineConnection machine;
  final List<WorkRecord> lanes;

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final r = record;
    final pr = r.pr;
    final p = r.progress;
    final caption = Type.caption.copyWith(color: ds.textMuted);
    return PressRow(
      onTap: () => unawaited(showWorkSheet(context, machine, r.slug)),
      padding: const EdgeInsets.symmetric(horizontal: Gap.gutter - PressRow.inset, vertical: Gap.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  r.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Type.row.copyWith(color: ds.text),
                ),
              ),
              const SizedBox(width: Gap.sm),
              // The state is a fact, in Martian like every fact in the ledger; what is moving is bright.
              Text(
                r.status,
                style: Mono.fact.copyWith(
                  color: switch (r.status) {
                    'blocked' => ds.blockedText,
                    'active' => ds.text,
                    _ => ds.textMuted,
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: Gap.hair),
          // Outcome only: the branch is one tap down, in the sheet (beside the PR it was squeezed to `fe…`).
          Row(
            children: [
              Flexible(
                child: Text(
                  pr != null ? '#${pr.number} ${ciWord(pr)}' : 'no PR',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: pr != null ? caption.copyWith(color: ciInk(ds, pr)) : caption,
                ),
              ),
              if (p != null && p.total > 0) ...[
                const SizedBox(width: Gap.sm),
                Text(
                  p.phases > 1 ? '${p.phase}/${p.phases} · ${p.done}/${p.total}' : '${p.done}/${p.total}',
                  style: Mono.fact.copyWith(color: ds.textSecondary),
                ),
              ],
            ],
          ),
          for (final l in lanes)
            Padding(
              padding: const EdgeInsets.only(left: Gap.md, top: Gap.hair),
              child: Row(
                children: [
                  Text('p${l.lanePhases.join(',')}', style: Mono.small.copyWith(color: ds.textSecondary)),
                  const SizedBox(width: Gap.sm),
                  Expanded(
                    child: Text(
                      l.progress?.phaseTitle ?? l.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: caption,
                    ),
                  ),
                  Text(l.laneState, style: caption.copyWith(color: l.laneState == 'merged' ? ds.done : ds.textMuted)),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// The header of the board's rows on one piece of work (a work group): the
/// work's title, how many sessions are on it, its branch and ticket, and its
/// work line. A tap shows the work.
class WorkGroupHeader extends StatelessWidget {
  const WorkGroupHeader({super.key, required this.record, required this.machine, required this.count});

  final WorkRecord record;
  final MachineConnection machine;
  final int count;

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    return ListRow(
      leading: Icon(LucideIcons.gitBranch, size: IconSize.lead, color: ds.textSecondary),
      title: record.title,
      // The title is the only name of the work: one line cut it to a stub at
      // 320 dp and large text.
      titleMaxLines: 2,
      // The count leads the line, not a trailing slot: on a 320 dp phone at
      // large text a trailing word squeezed the work line under it to nothing.
      // The branch goes last: it is long and often the title's slug, so it is
      // what gets cut, not the ticket.
      subtitle: [
        countOf(count, 'session'),
        ...record.tickets.take(1),
        if (record.branch.isNotEmpty) record.branch,
      ].join(' · '),
      below: WorkLine(record: record, machine: machine, showNow: false),
      onTap: () => unawaited(showWorkSheet(context, machine, record.slug)),
    );
  }
}

/// A lane of a work group that no session runs: its phase, `waiting` or
/// `merged`, dimmed. A tap shows the work.
class WorkLaneRow extends StatelessWidget {
  const WorkLaneRow({super.key, required this.lane, required this.record, required this.machine});

  final WorkLane lane;

  /// The group's record, the one the sheet shows.
  final WorkRecord record;
  final MachineConnection machine;

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final merged = lane.state == 'merged';
    return ListRow(
      // A waiting lane draws no ring, like an idle session: its word says it.
      leading: merged
          ? Icon(LucideIcons.gitMerge, size: IconSize.lead, color: ds.done)
          : const SizedBox.square(dimension: IconSize.lead),
      title: phaseTitleOf(lane.name),
      titleMaxLines: 1,
      trailing: Text(lane.state, style: Type.caption.copyWith(color: ds.textMuted)),
      dim: !merged,
      onTap: () => unawaited(showWorkSheet(context, machine, record.slug)),
    );
  }
}

/// The board's last row: `Work · 4 active · 1 review`, opening the Work page.
/// Nothing while no machine has records, so a board without `work` looks as
/// it always did.
class WorkFooter extends StatelessWidget {
  const WorkFooter({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final fleet = context.read<FleetRepository>();
    return ListenableBuilder(
      listenable: fleet.work,
      builder: (context, _) {
        final all = [
          for (final c in fleet.connections)
            ...?fleet.work.of(c.profile.id)?.records.where((r) => r.laneParent == null),
        ];
        if (all.isEmpty) return const SizedBox.shrink();
        final active = all.where((r) => r.status == 'active' || r.status == 'blocked').length;
        final review = all.where((r) => r.status == 'review').length;
        return Padding(
          padding: const EdgeInsets.only(top: Gap.md),
          child: ListRow(
            title: 'Work',
            subtitle: [
              if (active > 0) '$active active',
              if (review > 0) '$review review',
              if (active + review == 0) countOf(all.length, 'record'),
            ].join(' · '),
            leading: Icon(LucideIcons.listChecks, size: IconSize.lead, color: context.ds.textSecondary),
            onTap: onTap,
          ),
        );
      },
    );
  }
}
