// Renders the work-record surfaces to PNGs with worst-case records: the board
// (card work line, compact row's line, the Work footer), the Work page, the
// work sheet and the session bar's chips. Dark at 412x892, and
// 320x640 at 1.6 text scale. Off by default; it writes files:
//
//   WORK_SHOTS=1 flutter test test/ui/work_shots_test.dart
//
// Output: $WORK_SHOTS_DIR (default /dev/shm/work_shots)/<case>-dark-<w>x<h>[-x1.6].png
@TestOn('vm')
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/data/models/machine_profile.dart';
import 'package:herdr_mobile/data/repositories/notification_settings.dart';
import 'package:herdr_mobile/data/repositories/pane_previews.dart';
import 'package:herdr_mobile/data/services/notifier.dart';
import 'package:herdr_mobile/ui/core/kit.dart';
import 'package:herdr_mobile/ui/features/work/work_views.dart';
import 'package:herdr_mobile/ui/shell/home_shell.dart';
import 'package:provider/provider.dart';

import '../support/shot.dart' show loadAppFonts;
import 'ui_harness.dart';

List<Map<String, Object?>> _phases(List<String> grid) => [
  for (var p = 0; p < grid.length; p++)
    {
      'id': '${p + 1}',
      'name':
          '${p + 1}. ${['Schema and migrations for the export pipeline', 'Build', 'Đồng bộ dữ liệu giữa các máy', 'Ship'][p % 4]}',
      'tasks': [
        for (var t = 0; t < grid[p].length; t++)
          {
            'id': '${p + 1}.${t + 1}',
            'text': t == 0
                ? 'Stream rows to the CSV writer without holding the whole result set in memory, then backfill the old exports'
                : 'Task ${t + 1}',
            'checked': grid[p][t] != '0',
            if (grid[p][t] == '2') 'v': 'ok',
            if (p == 1 && t == 2) 'v': 'fail',
          },
      ],
    },
];

Map<String, Object?> _record(
  String slug,
  String worktree, {
  required String title,
  Map<String, Object?>? pr,
  List<String> grid = const [],
  String status = 'active',
  String? running,
}) => {
  'slug': slug,
  'title': title,
  'summary':
      'Export the audit log as CSV from the phone and the desktop, with filters, for the compliance review due Friday.',
  'next': 'Fix the failing CI job, then hand off for review',
  'status': status,
  'repo': 'herdr-mobile',
  'branch': 'feature/export-audit-log-as-csv-with-filters-for-compliance',
  'worktree': worktree,
  'machine': 'build-box',
  'updated': '2026-12-16T10:00:00+0000',
  'tickets': [
    {'id': 'ENG-4127'},
  ],
  'pr': ?pr,
  if (grid.isNotEmpty)
    'progress': {
      'phase': 2,
      'phases': grid.length,
      'phase_name': '2. Build',
      'done': grid.join().replaceAll('0', '').length,
      'total': grid.join().length,
      'first_open': '2.3 Stream rows to the CSV writer without holding the whole result set in memory',
      'grid': grid,
    },
  if (grid.isNotEmpty) 'phases': _phases(grid),
  if (running != null)
    'activity': {
      'master': {
        'commands': [
          {'state': 'running', 'text': running},
        ],
      },
      'subagents': [{}, {}],
    },
};

final _records = [
  _record(
    'app--export',
    '/home/dev/src/app.export',
    title: 'Export the audit log as CSV with filters, date ranges and a progress toast for large accounts',
    pr: {
      'number': 12412,
      'state': 'open',
      'ci': 'fail',
      'review': 'changes_requested',
      'conflict': true,
      'checked_at': '2026-12-16T09:58:00+0000',
    },
    grid: ['2222222222', '22110000000000', '000000', '0', '00000000', '000'],
    running: 'pnpm test --filter @app/export -- --run --reporter=verbose',
  ),
  _record(
    'app--x',
    '/home/dev/src/app.x',
    title: 'X',
    pr: {'number': 7, 'state': 'open', 'draft': true, 'ci': 'running'},
    grid: ['1', '0'],
  ),
  _record(
    'app--nopr',
    '/home/dev/src/app.nopr',
    title: 'Đồng bộ dữ liệu giữa các máy chủ',
    grid: const [],
    status: 'idle',
  ),
  _record(
    'app--merged',
    '/home/dev/src/app.merged',
    title: 'Fix the reconnect loop',
    pr: {'number': 380, 'state': 'merged', 'ci': 'pass'},
    grid: ['22', '22'],
    status: 'done',
  ),
];

// One change run as lanes: the base record and a lane record per phase, the
// way `work lanes` writes them. Board groups: [_groupRecords] with
// [_groupPanes] sessions on it.
const _laneNames = [
  'Unit: schema and migrations for the export pipeline',
  'Unit: build',
  'Unit: đồng bộ dữ liệu giữa các máy',
  'Unit: ship',
  'Unit: x',
];

// [calm]: nothing works or waits (the group can be closed) and the first lane
// is in review (finished), the rest still open.
List<Map<String, Object?>> _groupRecords(int lanes, {bool calm = false}) => [
  {
    ..._record(
      'app--export',
      '/home/dev/src/app.export',
      title: 'Export the audit log as CSV with filters, date ranges and a progress toast for large accounts',
      pr: {'number': 12412, 'state': 'open', 'ci': 'running'},
      grid: ['22', '1000', '000', '00', '0', '0'],
    ),
    'openspec': ['export-csv'],
    'lanes': 'on',
  },
  for (var i = 1; i <= lanes; i++)
    {
      ..._record('app--export--p$i', '/home/dev/src/app.export--p$i', title: 'lane $i'),
      if (calm && i == 1) 'status': 'review',
      'lane': {
        'parent': 'app--export',
        'change': 'export-csv',
        'phases': ['$i'],
        'name': '$i. ${_laneNames[(i - 1) % _laneNames.length]}',
        'state': i == 1 ? 'merged' : 'running',
      },
    },
  _record('app--x', '/home/dev/src/app.x', title: 'X', pr: {'number': 7, 'state': 'open', 'ci': 'pass'}),
];

void main() {
  if (Platform.environment['WORK_SHOTS'] == null) {
    test('work shots are off (set WORK_SHOTS=1)', () {}, skip: 'set WORK_SHOTS=1 to render PNGs');
    return;
  }
  final out = Platform.environment['WORK_SHOTS_DIR'] ?? '/dev/shm/work_shots';
  setUpAll(() async {
    await loadAppFonts();
    Directory(out).createSync(recursive: true);
  });

  // [group]: how many sessions run on the lanes change (0: the usual board).
  Future<UiHarness> harness({int group = 0, bool calm = false}) async {
    if (group > 0) {
      final h = await UiHarness.create([
        (
          profile: MachineProfile(id: 'a', label: 'build-box', host: 'a.example', username: 'dev'),
          snapshot: snapshotWith(
            [
              // Lane 3 waits on the person; the base and the other lanes work or rest.
              for (var i = 0; i < group; i++)
                (
                  id: 'w1:p$i',
                  ws: 'w1',
                  agent: 'claude',
                  status: calm ? 'idle' : (group > 3 ? 'working' : ['blocked', 'working', 'idle'][i % 3]),
                ),
              (id: 'w1:px', ws: 'w1', agent: 'codex', status: 'working'),
            ],
            cwd: (id) => switch (id) {
              'w1:px' => '/home/dev/src/app.x',
              'w1:p0' when group <= 3 => '/home/dev/src/app.export--p3',
              'w1:p1' when group <= 3 => '/home/dev/src/app.export/lib',
              _ => '/home/dev/src/app.export--p${int.parse(id.substring(4)) + 2}',
            },
          ),
        ),
      ]);
      h.transports['a']!.onHostCall = (svc, method, args) async => {
        'records': _groupRecords(group > 3 ? group + 1 : 4, calm: calm),
      };
      h.fleet.work.refresh();
      return h;
    }
    final h = await UiHarness.create([
      (
        profile: MachineProfile(id: 'a', label: 'build-box', host: 'a.example', username: 'dev'),
        snapshot: snapshotWith(
          [
            (id: 'w1:p1', ws: 'w1', agent: 'claude', status: 'blocked'),
            (id: 'w1:p2', ws: 'w1', agent: 'codex', status: 'working'),
            (id: 'w1:p3', ws: 'w1', agent: 'claude', status: 'idle'),
            (id: 'w1:p4', ws: 'w1', agent: 'claude', status: 'done'),
            (id: 'w1:p5', ws: 'w1', agent: 'claude', status: 'idle'),
          ],
          cwd: (id) => switch (id) {
            'w1:p1' => '/home/dev/src/app.export/lib',
            'w1:p2' => '/home/dev/src/app.x',
            'w1:p3' => '/home/dev/src/app.nopr',
            'w1:p4' => '/home/dev/src/app.merged',
            _ => '/home/dev/elsewhere',
          },
        ),
      ),
    ]);
    h.transports['a']!.onHostCall = (svc, method, args) async => {'records': _records};
    h.fleet.work.refresh();
    return h;
  }

  Future<void> flush(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      for (var j = 0; j < 30; j++) {
        await Future<void>.value();
      }
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> shoot(
    WidgetTester tester,
    String name,
    Size size,
    double scale,
    Widget Function(UiHarness h) home, {
    Future<void> Function(WidgetTester tester, UiHarness h)? after,
    int group = 0,
    bool calm = false,
  }) async {
    const dpr = 2.625;
    tester.view.physicalSize = size * dpr;
    tester.view.devicePixelRatio = dpr;
    tester.view.padding = const FakeViewPadding(top: 24 * dpr, bottom: 20 * dpr);
    tester.view.viewPadding = tester.view.padding;
    addTearDown(tester.view.reset);
    final h = (await tester.runAsync(() => harness(group: group, calm: calm)))!;
    final key = GlobalKey();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: h.machines),
          ChangeNotifierProvider.value(value: h.fleet),
          ChangeNotifierProvider.value(value: h.terminalSettings),
          ChangeNotifierProvider.value(value: h.appSettings),
          ChangeNotifierProvider.value(value: h.agentScreens),
          Provider<PanePreviews>.value(value: h.previews),
          ChangeNotifierProvider(create: (_) => NotificationSettings(MemoryNotificationStore())),
          Provider<Notifier>.value(value: const NullNotifier()),
          attentionSetProvider(),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.dark(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
            child: RepaintBoundary(key: key, child: child!),
          ),
          home: home(h),
        ),
      ),
    );
    await flush(tester);
    if (after != null) {
      await after(tester, h);
      await flush(tester);
    }
    final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final ui.Image image = await boundary.toImage(pixelRatio: 1.5);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final tag = '${size.width.toInt()}x${size.height.toInt()}${scale == 1 ? '' : '-x$scale'}';
      await File('$out/$name-$tag.png').writeAsBytes(data!.buffer.asUint8List());
    });
    expect(tester.takeException(), isNull, reason: '$name $size');
    await tester.pumpWidget(const SizedBox());
    h.dispose();
  }

  Widget chips(UiHarness h) => Scaffold(
    body: SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(Gap.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final cwd in [
              '/home/dev/src/app.export',
              '/home/dev/src/app.x',
              '/home/dev/src/app.nopr',
              '/home/dev/src/app.merged',
            ])
              Padding(
                padding: const EdgeInsets.only(bottom: Gap.md),
                child: Wrap(
                  children: [WorkChips(machine: h.fleet.connection('a')!, cwd: cwd)],
                ),
              ),
          ],
        ),
      ),
    ),
  );

  final cases = <String, (Widget Function(UiHarness), Future<void> Function(WidgetTester, UiHarness)?)>{
    'board': ((h) => const HomeShell(), null),
    'board-end': (
      (h) => const HomeShell(),
      (tester, h) async {
        await tester.drag(find.byType(Scrollable).first, const Offset(0, -3000));
      },
    ),
    'work-page': ((h) => const WorkScreen(), null),
    'work-sheet': (
      (h) => Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => showWorkSheet(context, h.fleet.connection('a')!, 'app--export'),
              child: const Text('open'),
            ),
          ),
        ),
      ),
      (tester, h) async {
        await tester.tap(find.text('open'));
      },
    ),
    'chips': (chips, null),
  };

  for (final (name, group) in [('board-group', 3), ('board-group14', 14)]) {
    for (final (size, scale) in [(const Size(412, 892), 1.0), (const Size(320, 640), 1.6)]) {
      testWidgets('$name ${size.width.toInt()}x${size.height.toInt()} x$scale', (tester) async {
        await shoot(tester, name, size, scale, (h) => const HomeShell(), group: group);
      });
    }
  }

  // Close done work: the header swiped open on its Close button, then the confirm sheet.
  for (final sheet in [false, true]) {
    for (final (size, scale) in [(const Size(412, 892), 1.0), (const Size(320, 640), 1.6)]) {
      testWidgets('close ${sheet ? 'sheet' : 'reveal'} ${size.width.toInt()}x${size.height.toInt()} x$scale', (
        tester,
      ) async {
        await shoot(
          tester,
          sheet ? 'close-sheet' : 'close-reveal',
          size,
          scale,
          (h) => const HomeShell(),
          group: 3,
          calm: true,
          after: (tester, h) async {
            await tester.drag(find.textContaining('Export the audit log').first, const Offset(160, 0));
            await tester.pump(const Duration(seconds: 1));
            if (sheet) await tester.tap(find.text('Close').first);
          },
        );
      });
    }
  }

  for (final MapEntry(key: name, value: (home, after)) in cases.entries) {
    for (final (size, scale) in [(const Size(412, 892), 1.0), (const Size(320, 640), 1.6)]) {
      testWidgets('$name ${size.width.toInt()}x${size.height.toInt()} x$scale', (tester) async {
        await shoot(tester, name, size, scale, home, after: after);
      });
    }
  }
}
