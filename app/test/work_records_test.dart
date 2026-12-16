// Work records from `work feed`: how a pane finds its record, and when the
// phone asks the machine.
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/data/host/host_link.dart';
import 'package:herdr_mobile/data/models/machine_profile.dart';
import 'package:herdr_mobile/data/models/work_record.dart';
import 'package:herdr_mobile/ui/features/work/work_views.dart';

import 'ui/ui_harness.dart';

WorkRecord _rec(
  String slug,
  String? worktree, {
  String updated = '2026-12-15T10:00:00+0000',
  Map<String, Object?> extra = const {},
}) => WorkRecord.tryParse({'slug': slug, 'worktree': worktree, 'updated': updated, ...extra})!;

Map<String, Object?> _feedRecord(String worktree) => {
  'slug': 'app--feat-x',
  'title': 'Export as CSV',
  'status': 'active',
  'branch': 'feat/x',
  'worktree': worktree,
  'pr': {'number': 412, 'state': 'open', 'ci': 'running', 'checked_at': '2026-12-15T10:00:00+0000'},
  'progress': {
    'phase': 2,
    'phases': 4,
    'phase_name': '2. Build',
    'done': 5,
    'total': 9,
    'first_open': '2.4 Stream rows',
    'grid': ['222', '2110', '00', '0'],
  },
};

void main() {
  group('a pane finds the record of its worktree', () {
    test('the longest worktree holding the folder wins', () {
      final recs = [_rec('repo', '/src/app'), _rec('feature', '/src/app/.wt/feat-x'), _rec('other', '/src/apple')];
      expect(workRecordFor(recs, '/src/app/.wt/feat-x/lib')?.slug, 'feature');
      expect(workRecordFor(recs, '/src/app/lib')?.slug, 'repo');
      expect(workRecordFor(recs, '/src/app')?.slug, 'repo');
      expect(workRecordFor(recs, '/src/apple-pie'), isNull, reason: 'a prefix of the name is not a folder');
      expect(workRecordFor(recs, null), isNull);
      expect(workRecordFor([_rec('none', null)], '/src'), isNull);
    });

    test('Windows and WSL spellings of one folder match', () {
      final recs = [_rec('win', r'C:\Src\App\')];
      expect(workRecordFor(recs, '/mnt/c/src/app/lib')?.slug, 'win');
      expect(workRecordFor(recs, 'c:/SRC/app')?.slug, 'win');
      expect(normWorkPath('/home/u/Src/'), '/home/u/Src', reason: 'a Linux path keeps its case');
    });

    test('on a tie the newer record wins', () {
      final recs = [
        _rec('old', '/src/app', updated: '2026-12-14T10:00:00+0000'),
        _rec('new', '/src/app', updated: '2026-12-15T10:00:00+0000'),
      ];
      expect(workRecordFor(recs, '/src/app')?.slug, 'new');
    });
  });

  test('progress names the current task and counts what is verified', () {
    final p = WorkRecord.tryParse(_feedRecord('/src/app'))!.progress!;
    expect(p.phaseTitle, 'Build');
    expect(p.current, (1, 3));
    expect(p.verified, 4);
    expect(
      WorkProgress.tryParse({
        'grid': ['22', '11'],
      })!.current,
      isNull,
    );
  });

  test('a PR never looked up says so, not that it has no checks', () {
    expect(ciWord(WorkPr.tryParse({'number': 26})!), 'not checked');
    expect(ciWord(WorkPr.tryParse({'number': 26, 'state': 'open', 'ci': 'none'})!), 'no checks');
  });

  test('records differ only by what is shown', () {
    final a = _rec(
      'x',
      '/src',
      extra: {
        'activity': {
          'master': {
            'commands': [
              {'state': 'done', 'text': 'ls'},
            ],
          },
        },
      },
    );
    final b = _rec('x', '/src', updated: '2026-12-16T10:00:00+0000');
    final c = _rec(
      'x',
      '/src',
      extra: {
        'activity': {
          'master': {
            'commands': [
              {'state': 'running', 'text': 'pnpm test'},
            ],
          },
        },
      },
    );
    expect(a, b);
    expect(c, isNot(a));
    expect(c.running, ['pnpm test']);
    expect(WorkRecord.tryParse({'title': 'no slug'}), isNull);
  });

  group('the fleet', () {
    late UiHarness h;

    setUp(() async {
      h = await UiHarness.create([
        (
          profile: MachineProfile(id: 'a', label: 'rei', host: 'a.example', username: 'dev'),
          snapshot: snapshotWith([
            (id: 'w1:p1', ws: 'w1', agent: 'claude', status: 'working'),
          ], cwd: (_) => '/home/dev/src/app.feat-x/lib'),
        ),
      ]);
    });

    tearDown(() => h.dispose());

    test('joins a pane to its record, and an older helper shows nothing', () async {
      final t = h.transports['a']!;
      t.onHostCall = (svc, method, args) async => {
        'read_at_ms': 0,
        'records': [_feedRecord('/home/dev/src/app.feat-x')],
      };
      h.fleet.work.refresh();
      await pumpEventQueue(times: 50);
      final work = h.fleet.agents.single.work;
      expect(work?.pr?.number, 412);
      expect(work?.progress?.done, 5);
      expect(t.hostCalls.where((c) => c == 'work.feed'), isNotEmpty);

      t.hostCalls.clear();
      h.fleet.work.sync();
      await pumpEventQueue(times: 20);
      expect(t.hostCalls, isEmpty, reason: 'read again only after a minute');
    });

    test('a machine without work feed is not asked again until it reconnects', () async {
      final t = h.transports['a']!;
      t.onHostCall = (svc, method, args) async => throw const HostException('unknown_service', 'no service work');
      h.fleet.work.refresh();
      await pumpEventQueue(times: 50);
      expect(h.fleet.agents.single.work, isNull);
      t.hostCalls.clear();
      h.fleet.work.sync();
      await pumpEventQueue(times: 20);
      expect(t.hostCalls, isEmpty);
    });
  });

  testWidgets('the board row of a pane with a record carries its work line; one without looks as before', (
    tester,
  ) async {
    final h = await UiHarness.create([
      (
        profile: MachineProfile(id: 'a', label: 'rei', host: 'a.example', username: 'dev'),
        snapshot: snapshotWith([
          (id: 'w1:p1', ws: 'w1', agent: 'claude', status: 'working'),
          (id: 'w1:p2', ws: 'w1', agent: 'claude', status: 'working'),
        ], cwd: (id) => id == 'w1:p1' ? '/home/dev/src/app.feat-x' : '/home/dev/elsewhere'),
      ),
    ]);
    h.transports['a']!.onHostCall = (svc, method, args) async => {
      'records': [_feedRecord('/home/dev/src/app.feat-x')],
    };
    h.fleet.work.refresh();
    await pumpUi(tester, h);

    expect(find.text('#412'), findsOneWidget);
    expect(find.text('CI running'), findsOneWidget);
    expect(find.text('5/9'), findsOneWidget);
    expect(find.text('no PR'), findsNothing, reason: 'the other pane has no record and no line');
    await teardownUi(tester, h);
  });
}
