// Records the walkthrough clip of the release being prepared: the real widgets
// going through the release's change list, as frames plus touches.json for
// make_clip.sh (skill herdr-changelog). Rewrite the script below each release;
// git keeps the old ones. Off by default; it writes files:
//
//   RELEASE_CLIP=1 flutter test test/ui/release_clip_test.dart
//
// Output: $RELEASE_CLIP_DIR (default /tmp/release_clip)/frames/*.png and
// touches.json.
//
// 0.1.72, on the invented demo fleet (screenshot_test/demo_fleet.dart), dark
// theme, 412x892:
//   1. a needs-you agent opens at once on its saved screen, `stale · 12s`
//      until the live one lands (the link is slow: the read is held back, as
//      the radio does; the saved screen is as old as the board's last read);
//   2. a dark terminal drawn with the colours TUIs paint with;
//   3. a permission request keeps its answers in reach while its diff scrolls;
//   4. a machine drops and returns: the connection strip opens and closes;
//   5. Files search keeps the matched part of a long name in view.
// Left out: the chat of an agent in a terminal (`Connecting…`, then it fills
// in) needs a log source the demo fleet has no machine for.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/data/acp/acp_models.dart';
import 'package:herdr_mobile/data/acp/session_state.dart';
import 'package:herdr_mobile/data/models/machine_profile.dart';
import 'package:herdr_mobile/data/services/herdr_transport.dart';
import 'package:herdr_mobile/ui/features/agent_session/agent_session_screen.dart';
import 'package:herdr_mobile/ui/shell/home_shell.dart';

import '../../screenshot_test/demo_fleet.dart';
import '../support/clip_recorder.dart';
import '../support/fake_agent_session.dart';
import '../support/fake_webview.dart' show emptyFleet, withFleet;
import '../support/shot.dart';
import 'ui_harness.dart' show UiTransport;

const _esc = '\x1b';
String _sgr(String codes, String text) => '$_esc[${codes}m$text$_esc[0m';

/// What a TUI really paints (the same chart as terminal_ansi_shots_test.dart):
/// every ANSI foreground, a status line on black, dim black, a black frame,
/// the 232-255 grey ramp, truecolour near black.
final _colours = [
  _sgr('2', r'$ ./scripts/term-colors.sh'),
  '',
  _sgr('1', 'foreground 0-7 / 8-15'),
  [for (var i = 0; i < 8; i++) _sgr('${30 + i}', 'c$i ')].join(),
  [for (var i = 0; i < 8; i++) _sgr('${90 + i}', 'c${8 + i}${i < 2 ? ' ' : ''} ')].join(),
  '',
  _sgr('1', 'status line (black bg, default text)'),
  _sgr('40', '  main  ~/work/app  claude  ready        '),
  _sgr('40;37', '  white on black                        '),
  '',
  _sgr('1', 'dim and black'),
  '${_sgr('2;30', 'dim black text')}  ${_sgr('2', 'dim default')}  ${_sgr('2;31', 'dim red')}',
  '${_sgr('30', 'black text')}  ${_sgr('30;40', 'black on black')}  ${_sgr('30;41', 'black on red')}',
  '${_sgr('30;7', ' reverse black ')}  ${_sgr('7', ' reverse default ')}',
  '',
  _sgr('1', 'shapes (not text)'),
  _sgr('30', '┌──────────┐ ████ ▓▓▓▓ ░░░░'),
  _sgr('30', '│ ') + _sgr('30', 'in frame') + _sgr('30', ' │ ') + _sgr('90', '▀▀▀▀'),
  _sgr('30', '└──────────┘'),
  '',
  _sgr('1', '256 greys 232-255 as text'),
  [for (var i = 232; i < 244; i++) _sgr('38;5;$i', '$i ')].join(),
  [for (var i = 244; i < 256; i++) _sgr('38;5;$i', '$i ')].join(),
  '',
  _sgr('1', 'truecolour near the page'),
  '${_sgr('38;2;20;22;30', 'rgb 20 22 30')}  ${_sgr('38;2;40;48;64', 'rgb 40 48 64')}  ${_sgr('38;2;90;60;60', 'rgb 90 60 60')}',
].join('\r\n');

/// studio-mac's herdr with a slow link: a read of a pane's tail (300 rows)
/// waits for [gate] while one is set.
class _SlowStudio extends UiTransport {
  _SlowStudio(super.snapshot);

  Completer<void>? gate;

  @override
  Future<Map<String, dynamic>> request(String method, [Map<String, dynamic> params = const {}]) async {
    if (method == 'pane.read' && params['lines'] == 300) {
      final held = gate;
      if (held != null) await held.future;
    }
    return super.request(method, params);
  }
}

/// Puts a slow studio-mac in the demo fleet: same snapshot, panes and files,
/// connected again through the held-back transport.
Future<_SlowStudio> _slowStudio(DemoFleet h) async {
  final old = h.transports['a']!;
  final slow = _SlowStudio(old.snapshot)
    ..fs = old.fs
    ..paneTexts.addAll(old.paneTexts);
  final profile = h.machines.machines.firstWhere((m) => m.id == 'a');
  await h.machines.remove('a');
  h.transports['a'] = slow;
  await h.machines.save(profile, secrets: const MachineSecrets(password: 'x'));
  await h.fleet.settled();
  return slow;
}

FakeAgentSession _permission() => FakeAgentSession(
  title: 'payments-api',
  state: stateWith(
    items: [
      userMsg('u1', 'Fix the rounding in the ledger export and add a test.'),
      toolItem('t0', title: 'Read services/ledger/export.go', kind: ToolKind.read),
      agentMsg('a1', 'I will round half up when the amounts are written, and add a regression test.'),
    ],
    turnActive: true,
    pending: [
      PendingPermission(
        7,
        permissionRequest(
          title: 'Edit services/ledger/export.go',
          kind: ToolKind.edit,
          rawInput: {
            'file_path': 'services/ledger/export.go',
            'old_string': 'round(x)',
            'new_string': 'roundHalfUp(x)',
          },
          content: [
            {
              'type': 'diff',
              'path': 'services/ledger/export.go',
              'oldText':
                  '${[for (var i = 0; i < 30; i++) 'rows[$i] = format(entries[$i])'].join('\n')}\namount := round(x)\n',
              'newText':
                  '${[for (var i = 0; i < 30; i++) 'rows[$i] = format(entries[$i])'].join('\n')}\namount := roundHalfUp(x)\nfunc roundHalfUp(x float64) int64 { return int64(x + 0.5) }\n',
            },
            {
              'type': 'diff',
              'path': 'services/ledger/export_test.go',
              'newText':
                  'func TestRoundHalfUp(t *testing.T) {\n\tif roundHalfUp(2.5) != 3 {\n\t\tt.Fatal("2.5")\n\t}\n}\n',
            },
          ],
        ),
      ),
    ],
  ),
);

void main() {
  if (Platform.environment['RELEASE_CLIP'] == null) {
    test('release clip is off (set RELEASE_CLIP=1)', () {}, skip: 'set RELEASE_CLIP=1 to record frames');
    return;
  }
  final dir = Platform.environment['RELEASE_CLIP_DIR'] ?? '/tmp/release_clip';
  late final ClipRecorder rec;
  setUpAll(() async {
    await loadAppFonts();
    Directory(dir).createSync(recursive: true);
    rec = ClipRecorder(dir);
  });
  tearDownAll(() => rec.finish());

  const step = Duration(milliseconds: 500);

  // The first read of a new fleet, so the chapters start on a settled board.
  Future<void> settle(WidgetTester t, DemoFleet h) async {
    await h.ageStatuses(t);
    for (var i = 0; i < 40; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('0.1.72 walkthrough: the board and the terminals', (tester) async {
    final h = await DemoFleet.create(timed: true);
    final studio = await _slowStudio(h);
    studio.paneTexts['a2:p1'] = _colours;
    // The board is left alone for a while before the tap, in real time (the
    // saved screen's age is wall-clock): the pane says how old it is.
    await shoot(
      tester,
      const HomeShell(),
      '$dir/last-1.png',
      brightness: Brightness.dark,
      wrap: (app) => demoProviders(h)(rec.wrap(app)),
      pump: (t) async {
        await settle(t, h);
        await t.runAsync(() => Future<void>.delayed(const Duration(seconds: 10)));
        await rec.hold(t, const Duration(milliseconds: 1000));

        // 1. Opening an agent is instant.
        rec.chapter(1, 5, 'Opening an agent is instant');
        studio.gate = Completer<void>();
        await rec.tap(t, find.text('Approve migration for payments ledger'), 'Tap the agent that needs you');
        await rec.hold(t, const Duration(milliseconds: 1500));
        studio.gate!.complete();
        studio.gate = null;
        await rec.hold(t, const Duration(milliseconds: 700));
        await rec.tap(t, find.byTooltip('Back'), 'Back');
        await rec.hold(t, const Duration(milliseconds: 600));

        // 2. A terminal you can read.
        rec.chapter(2, 5, 'A terminal you can read');
        await rec.tap(t, find.text('Upgrade Flutter and fix analyzer warnings'), 'Open an agent in a dark terminal');
        await rec.hold(t, const Duration(milliseconds: 2200));
        await rec.tap(t, find.byTooltip('Back'), 'Back');
        await rec.hold(t, step);
      },
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
    h.dispose();
  });

  testWidgets('0.1.72 walkthrough: answers stay in reach', (tester) async {
    final fleet = emptyFleet();
    addTearDown(fleet.dispose);
    final session = _permission();
    await shoot(
      tester,
      AgentSessionScreen(key: ObjectKey(session), session: session),
      '$dir/last-2.png',
      brightness: Brightness.dark,
      wrap: (app) => withFleet(fleet, rec.wrap(app)),
      pump: (t) async {
        rec.chapter(3, 5, 'Answers stay in reach', top: true);
        await rec.hold(t, const Duration(milliseconds: 1200));
        await rec.drag(
          t,
          const Offset(206, 480),
          const Offset(0, -120),
          'Scroll the diff: Allow once stays',
          over: const Duration(milliseconds: 1000),
        );
        await rec.hold(t, const Duration(milliseconds: 900));
      },
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('0.1.72 walkthrough: a machine drops, Files search', (tester) async {
    final h = await DemoFleet.create(timed: true);
    h.transports['a']!.fs!.addFile(
      '$projectDir/docs/ledger-reconciliation-notes-for-the-quarterly-audit-with-the-finance-team.md',
      'x',
    );
    await shoot(
      tester,
      const HomeShell(),
      '$dir/last-3.png',
      brightness: Brightness.dark,
      wrap: (app) => demoProviders(h)(rec.wrap(app)),
      pump: (t) async {
        await settle(t, h);
        await rec.hold(t, const Duration(milliseconds: 600));

        // 4. The connection strip opens and closes smoothly.
        rec.chapter(4, 5, 'A machine drops and comes back', top: true);
        final transport = h.transports['b']!;
        transport.failure = const HerdrTransportException('The connection was lost');
        h.fleet.connection('b')!.reconnect();
        await rec.hold(t, const Duration(milliseconds: 1800));
        transport.failure = null;
        await rec.tap(t, find.text('Retry'), 'Retry');
        await rec.hold(t, const Duration(milliseconds: 1200));

        // 5. Files search keeps the matched part of a long name.
        rec.chapter(5, 5, 'Find a file by a word in its name');
        await rec.tap(t, find.text('Fix flaky retry test in checkout'), 'Open an agent');
        await rec.hold(t, const Duration(milliseconds: 700));
        await rec.tap(t, find.byTooltip('Browse files'), 'Browse files');
        await rec.hold(t, const Duration(milliseconds: 700));
        await rec.tap(t, find.byTooltip('Search in payments-api'), 'Search');
        await rec.hold(t, const Duration(milliseconds: 500));
        for (final typed in const ['l', 'le', 'led', 'ledg', 'ledge', 'ledger']) {
          await t.enterText(find.byType(TextField), typed);
          await rec.hold(t, const Duration(milliseconds: 150));
        }
        await rec.hold(t, const Duration(milliseconds: 1800));
      },
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
    h.dispose();
  });
}
