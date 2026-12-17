import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../data/models/herdr_models.dart' show AgentStatus;
import '../../../data/repositories/close_work.dart';
import '../../../data/repositories/fleet_repository.dart';
import '../../../data/repositories/machine_connection.dart';
import '../../../data/models/work_record.dart';

import 'package:herdr_mobile/ui/core/kit.dart';

import 'agents_grouping.dart';
import 'batch_actions_sheet.dart' show BatchTargetRow;
import 'board_selection.dart' show paneRef, resolveBatchTargets;

/// The close plan of a work group, from the fleet as it is now: its sessions,
/// and every record of it (members', the base's and the lanes').
CloseWorkPlan groupClosePlan(FleetRepository fleet, WorkGroup group) {
  final rows = [for (final a in fleet.agents) agentRow(a, showMachine: false)];
  final members = group.members.toSet();
  return CloseWorkPlan.group(resolveBatchTargets(refs: {for (final k in group.members) paneRef(k)}, fleet: fleet), [
    group.base,
    for (final l in group.lanes) ?l.record,
    for (final r in rows)
      if (members.contains(r.key)) ?r.work,
  ]);
}

/// The close plan of one session row; [group] says who else uses its record.
CloseWorkPlan rowClosePlan(FleetRepository fleet, AgentRowData row, WorkGroup? group) {
  final slug = row.work?.slug;
  final shared =
      slug != null &&
      group != null &&
      [for (final a in fleet.agents) agentRow(a, showMachine: false)]
          .any((r) => r.key != row.key && group.members.contains(r.key) && r.work?.slug == slug);
  final targets = resolveBatchTargets(refs: {paneRef(row.key)}, fleet: fleet);
  return CloseWorkPlan.row(targets.first, row.work, shared: shared);
}

/// The confirm sheet (the one confirm step) and what follows it: marks, then
/// closes, one toast, and the work records read again. [planOf] is asked on
/// every build, so the sheet stays current while it is open.
Future<void> showCloseWork(
  BuildContext context, {
  required MachineConnection machine,
  required String title,
  required CloseWorkPlan Function(FleetRepository fleet) planOf,
}) {
  final toaster = Toaster.of(context);
  final fleet = context.read<FleetRepository>();
  Future<void> run(CloseWorkPlan plan) async {
    final result = await runCloseWork(plan, mark: (r) => machine.work.done(r.slug));
    fleet.work.refresh();
    toaster.show(result.summary, kind: result.ok ? ToastKind.success : ToastKind.failed, duration: Dwell.batchResult);
  }

  return showAppSheet<void>(
    context,
    builder: (_) => CloseWorkSheet(title: title, planOf: planOf, run: run),
  );
}

/// Public for tests.
class CloseWorkSheet extends StatefulWidget {
  const CloseWorkSheet({super.key, required this.title, required this.planOf, required this.run});

  /// `Close <work title>` or `Close <session name>`.
  final String title;
  final CloseWorkPlan Function(FleetRepository fleet) planOf;
  final Future<void> Function(CloseWorkPlan plan) run;

  @override
  State<CloseWorkSheet> createState() => _CloseWorkSheetState();
}

class _CloseWorkSheetState extends State<CloseWorkSheet> {
  bool _running = false;

  Future<void> _confirm(CloseWorkPlan plan) async {
    setState(() => _running = true);
    await widget.run(plan);
    if (mounted) Navigator.of(context).pop();
  }

  static String _titles(List<WorkRecord> rs) => rs.map((r) => r.title).join(', ');

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final fleet = context.watch<FleetRepository>();
    final plan = widget.planOf(fleet);
    final n = plan.sessions.length;
    final refusal = plan.refusal;
    final viewport = MediaQuery.sizeOf(context).height;
    final large = MediaQuery.textScalerOf(context).scale(1) > 1.3;
    Widget line(String text, {Color? color}) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: Gap.gutter, vertical: Gap.xs),
      child: Text(text, style: Type.compact.copyWith(color: color ?? ds.textSecondary)),
    );
    return SheetScaffold(
      title: widget.title,
      kind: SheetKind.form,
      bleed: true,
      actions: [
        AppButton(
          label: n == 1 ? 'Close session' : 'Close $n sessions',
          kind: AppButtonKind.danger,
          expand: true,
          loading: _running,
          onPressed: n > 0 && refusal == null ? () => unawaited(_confirm(plan)) : null,
        ),
        AppButton(
          label: 'Cancel',
          kind: AppButtonKind.secondary,
          expand: true,
          onPressed: _running ? null : () => Navigator.of(context).pop(),
        ),
      ],
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: viewport * (large ? 0.3 : 0.5)),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              line('Whatever runs in them stops. This can’t be undone.'),
              SectionLabel(label: 'Will be closed', count: n),
              for (final t in plan.sessions) BatchTargetRow(target: t, noteColor: ds.textMuted),
              if (refusal != null) line('Not now: a session is $refusal.', color: ds.blockedText),
              const SizedBox(height: Gap.sm),
              line(plan.marks.isEmpty ? 'No record is marked done' : 'Marks done: ${_titles(plan.marks)}'),
              if (plan.stays.isNotEmpty) line('Stays open for work resume: ${_titles(plan.stays)}'),
            ],
          ),
        ),
      ),
    );
  }
}

// A long title would push the sheet's list out at large text.
String _short(String t) => t.length > 28 ? '${t.substring(0, 27)}…' : t;

bool _closable(AgentStatus status, MachineConnection machine) =>
    machine.isLive && status != AgentStatus.working && status != AgentStatus.blocked;

/// The swipe's Close for a work group's header, or null when it is not
/// offered: the board is picking, the machine is offline, or a session of the
/// group is working or waiting for an answer.
VoidCallback? groupClose(BuildContext context, WorkGroup group, {required bool picking}) =>
    picking || !_closable(group.status, group.machine)
    ? null
    : () => unawaited(
        showCloseWork(
          context,
          machine: group.machine,
          title: 'Close ${_short(group.base.title)}',
          planOf: (fleet) => groupClosePlan(fleet, group),
        ),
      );

/// The same for one member row of [group].
VoidCallback? rowClose(BuildContext context, AgentRowData row, WorkGroup group, String name, {required bool picking}) =>
    picking || row.stale || !_closable(row.status, row.machine)
    ? null
    : () => unawaited(
        showCloseWork(
          context,
          machine: row.machine,
          title: 'Close ${_short(name)}',
          planOf: (fleet) => rowClosePlan(fleet, row, group),
        ),
      );
