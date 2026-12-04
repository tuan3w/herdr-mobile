// Renders what a machine that runs rex changes on screen to PNGs: the machine
// form with rex chosen (a 120-character socket path, the keyboard up) and the
// board with a rex machine holding an agent that is blocked on a permission with
// a 100-character message of its own, a working one and one nobody reports on
// (`unknown`). Light and dark at 412x892, and 320x640 at 1.6 text scale. Off by
// default; it writes files:
//
//   REX_SHOTS=1 flutter test test/ui/rex_shots_test.dart
//
// Output: $REX_SHOTS_DIR (default /dev/shm/rex_shots)/<case>-<light|dark>-<w>x<h>[-x1.6].png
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
import 'package:herdr_mobile/data/services/herdr_transport.dart';
import 'package:herdr_mobile/data/services/notifier.dart';
import 'package:herdr_mobile/ui/core/kit.dart';
import 'package:herdr_mobile/ui/features/machines/machine_form_screen.dart';
import 'package:herdr_mobile/ui/features/machines/machine_form_view_model.dart' show TransportFactory;
import 'package:herdr_mobile/ui/shell/home_shell.dart';
import 'package:provider/provider.dart';

import '../support/shot.dart' show loadAppFonts;
import 'ui_harness.dart';

HerdrTransport _noTransport(
  MachineProfile profile,
  MachineSecrets secrets,
  void Function(String) onPin,
  void Function(String) onNotice,
) => throw StateError('shots never open a connection');

const _socket120 =
    '/run/user/1000/rex/with/a/very/long/runtime/directory/name/that/a/container/or/a/test/rig/might/'
    'really/choose/for/its/server.sock';
const _message100 = 'approve Bash: rm -rf node_modules dist build && npm ci && npm run build --workspaces --if-present';

void main() {
  if (Platform.environment['REX_SHOTS'] == null) {
    test('rex shots are off (set REX_SHOTS=1)', () {}, skip: 'set REX_SHOTS=1 to render PNGs');
    return;
  }
  final out = Platform.environment['REX_SHOTS_DIR'] ?? '/dev/shm/rex_shots';
  setUpAll(() async {
    await loadAppFonts();
    Directory(out).createSync(recursive: true);
  });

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
    Brightness b,
    Size size,
    double scale, {
    required Future<UiHarness> Function() harness,
    required Widget Function(UiHarness h) home,
    double keyboard = 0,
    Future<void> Function(WidgetTester tester)? after,
  }) async {
    const dpr = 2.625;
    tester.view.physicalSize = size * dpr;
    tester.view.devicePixelRatio = dpr;
    tester.view.padding = const FakeViewPadding(top: 24 * dpr, bottom: 20 * dpr);
    tester.view.viewPadding = tester.view.padding;
    addTearDown(tester.view.reset);
    final h = await harness();
    final key = GlobalKey();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<TransportFactory>.value(value: _noTransport),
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
          restorationScopeId: 'shots',
          theme: AppTheme.light(),
          darkTheme: AppTheme.dark(),
          themeMode: b == Brightness.dark ? ThemeMode.dark : ThemeMode.light,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
            child: RepaintBoundary(key: key, child: child!),
          ),
          home: home(h),
        ),
      ),
    );
    await flush(tester);
    if (after != null) await after(tester);
    // The keyboard comes up after the taps: it would cover what they tap.
    tester.view.viewInsets = FakeViewPadding(bottom: keyboard * dpr);
    await flush(tester);
    final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final ui.Image image = await boundary.toImage(pixelRatio: 1.5);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final tag = '${size.width.toInt()}x${size.height.toInt()}${scale == 1 ? '' : '-x$scale'}';
      await File('$out/$name-${b.name}-$tag.png').writeAsBytes(data!.buffer.asUint8List());
    });
    expect(tester.takeException(), isNull, reason: '$name ${b.name} $size');
    await tester.pumpWidget(const SizedBox());
    h.dispose();
  }

  Future<UiHarness> rexBoard() async {
    final snapshot = snapshotWith(
      [
        (id: 'w1:p1', ws: 'w1', agent: 'claude', status: 'blocked'),
        (id: 'w1:p2', ws: 'w1', agent: 'claude', status: 'working'),
        (id: 'w1:p3', ws: 'w1', agent: 'omp', status: 'unknown'),
      ],
      workspaces: const [(id: 'w1', label: 'api')],
      title: (id) => switch (id) {
        'w1:p1' => 'Migrate the billing tables',
        'w1:p2' => 'Fix the flaky retry test',
        _ => 'Write the changelog',
      },
      cwd: (id) => '/home/dev/api',
    );
    for (final p in snapshot['panes'] as List) {
      final m = p as Map<String, dynamic>;
      if (m['pane_id'] == 'w1:p1') m['state_labels'] = {'blocked': _message100};
    }
    return UiHarness.create([
      (
        profile: const MachineProfile(
          id: 'rex',
          label: 'rex-box',
          host: 'rex.example',
          username: 'dev',
          auth: SshAuth.none,
          backend: Multiplexer.rex,
        ),
        snapshot: snapshot,
      ),
    ]);
  }

  Future<UiHarness> formHarness() => UiHarness.create(const []);

  Future<void> chooseRex(WidgetTester tester) async {
    Future<void> tap(Finder f) async {
      await tester.ensureVisible(f);
      await flush(tester);
      await tester.tap(f);
      await flush(tester);
    }

    await tester.enterText(find.byType(TextFormField).at(1), 'rex.example');
    await tester.enterText(find.byType(TextFormField).at(3), 'dev');
    await tap(find.text('Tailscale'));
    await tap(find.text('Advanced'));
    await tap(find.text('rex'));
    await tester.enterText(find.byType(TextFormField).last, _socket120);
    await flush(tester);
  }

  for (final (size, scale) in [(const Size(412, 892), 1.0), (const Size(320, 640), 1.6)]) {
    for (final b in Brightness.values) {
      final tag = '${b.name} ${size.width.toInt()}x${size.height.toInt()} x$scale';
      testWidgets('board $tag', (tester) async {
        await shoot(tester, 'board', b, size, scale, harness: rexBoard, home: (h) => const HomeShell());
      });
      testWidgets('form $tag', (tester) async {
        await shoot(
          tester,
          'form',
          b,
          size,
          scale,
          harness: formHarness,
          keyboard: 300,
          home: (h) => const MachineFormScreen(),
          after: chooseRex,
        );
      });
    }
  }
}
