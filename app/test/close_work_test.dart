import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/data/host/host_link.dart';
import 'package:herdr_mobile/data/host/host_ports.dart';
import 'package:herdr_mobile/data/models/herdr_models.dart';
import 'package:herdr_mobile/data/models/work_record.dart';
import 'package:herdr_mobile/data/repositories/batch_actions.dart';
import 'package:herdr_mobile/data/repositories/close_work.dart';

WorkRecord rec(String slug, String status, {Map<String, Object?> extra = const {}}) =>
    WorkRecord.tryParse({'slug': slug, 'title': 'T $slug', 'status': status, ...extra})!;

void main() {
  final closed = <String>[];
  final marked = <String>[];

  BatchTarget pane(String id, {AgentStatus status = AgentStatus.idle}) => BatchTarget(
    key: 'm/$id',
    kind: BatchKind.terminal,
    machineId: 'm',
    machineLabel: 'm',
    title: id,
    agent: 'claude',
    status: status,
    stop: () async {},
    message: (_) async {},
    close: () async => closed.add(id),
  );

  setUp(() {
    closed.clear();
    marked.clear();
  });

  test('finished: done, review, merged or closed PR, every task ticked', () {
    expect(rec('a', 'done').finished, isTrue);
    expect(rec('a', 'review').finished, isTrue);
    expect(
      rec(
        'a',
        'active',
        extra: {
          'pr': {'number': 1, 'state': 'MERGED'},
        },
      ).finished,
      isTrue,
    );
    expect(
      rec(
        'a',
        'active',
        extra: {
          'pr': {'number': 1, 'state': 'closed'},
        },
      ).finished,
      isTrue,
    );
    expect(
      rec(
        'a',
        'active',
        extra: {
          'pr': {'number': 1, 'state': 'open'},
        },
      ).finished,
      isFalse,
    );
    expect(
      rec(
        'a',
        'active',
        extra: {
          'progress': {'done': 3, 'total': 3},
        },
      ).finished,
      isTrue,
    );
    expect(
      rec(
        'a',
        'active',
        extra: {
          'progress': {'done': 2, 'total': 3},
        },
      ).finished,
      isFalse,
    );
    expect(
      rec(
        'a',
        'active',
        extra: {
          'progress': {'done': 0, 'total': 0},
        },
      ).finished,
      isFalse,
    );
  });

  test('a group marks only finished records not yet done, then closes every pane', () async {
    final plan = CloseWorkPlan.group(
      [pane('p1'), pane('p2')],
      [rec('fin', 'review'), rec('was', 'done'), rec('open', 'active')],
    );
    expect([for (final r in plan.marks) r.slug], ['fin']);
    expect([for (final r in plan.stays) r.slug], ['open']);
    final r = await runCloseWork(plan, mark: (r) async => marked.add(r.slug));
    expect(marked, ['fin']);
    expect(closed, ['p1', 'p2']);
    expect(r.summary, 'Closed 2 · marked 1 done');
  });

  test('one row marks its record only when finished and not shared', () {
    final fin = rec('fin', 'review');
    expect(CloseWorkPlan.row(pane('p'), fin, shared: false).marks, [fin]);
    expect(CloseWorkPlan.row(pane('p'), fin, shared: true).marks, isEmpty);
    expect(CloseWorkPlan.row(pane('p'), rec('x', 'done'), shared: false).marks, isEmpty);
    final open = rec('open', 'active');
    final plan = CloseWorkPlan.row(pane('p'), open, shared: false);
    expect(plan.marks, isEmpty);
    expect(plan.stays, [open]);
  });

  test('a refused mark closes nothing and says why', () async {
    final plan = CloseWorkPlan.group([pane('p1')], [rec('fin', 'review')]);
    final r = await runCloseWork(plan, mark: (_) async => throw const HostException('failed', 'validate failed'));
    expect(closed, isEmpty);
    expect(r.summary, 'Not closed: T fin: validate failed');
  });

  test('an old helper reads as too old', () async {
    final plan = CloseWorkPlan.group([pane('p1')], [rec('fin', 'review')]);
    final r = await runCloseWork(plan, mark: (_) async => throw const HostUnsupported('x'));
    expect(closed, isEmpty);
    expect(r.notClosed!.reason, contains('too old'));
  });

  test('working or waiting sessions refuse the close', () {
    expect(
      CloseWorkPlan(
        sessions: [
          pane('a'),
          pane('b', status: AgentStatus.working),
        ],
      ).refusal,
      'still working',
    );
    expect(CloseWorkPlan(sessions: [pane('a', status: AgentStatus.done)]).refusal, isNull);
  });
}
