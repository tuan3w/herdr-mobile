// When the machine's multiplexer is killed it is reachable but not running:
// the board, the Machines list and the machine's own screen must say so and
// offer Start, not a vague "Reconnecting…" with a Retry that fails the same
// way. These tests prove the Start action is there, on the surfaces the person
// sees, and that it is the recovery (not Retry). A herdr machine, so the words
// and the button say "herdr".
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/data/models/machine_profile.dart';
import 'package:herdr_mobile/data/services/herdr_transport.dart';
import 'package:herdr_mobile/ui/core/kit.dart';
import 'package:herdr_mobile/ui/features/agents/agents_screen.dart';
import 'package:herdr_mobile/ui/features/machines/machine_screen.dart';
import 'package:herdr_mobile/ui/features/machines/machines_screen.dart';
import 'package:provider/provider.dart';

import '../support/shot.dart' show loadAppFonts;
import 'ui_harness.dart';

const _down = HerdrTransportException('no herdr socket at /home/u/.herdr/default.sock');

MachineProfile _m(String id, String label) =>
    MachineProfile(id: id, label: label, host: 'h.example', username: 'dev', auth: SshAuth.password);

Future<void> _flush(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    for (var j = 0; j < 30; j++) {
      await Future<void>.value();
    }
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// A harness whose machine's snapshots fail (the multiplexer's socket is gone)
/// and whose helper answers `herdrctl.status` with it not running, so the
/// connection probes and finds it down. [home] is the screen under test.
Future<UiHarness> _pump(WidgetTester tester, {Widget home = const MachinesScreen()}) async {
  final h = await UiHarness.create([(profile: _m('box', 'studio'), snapshot: snapshotWith(const []))]);
  final t = h.transports['box']!;
  t.failure = _down;
  t.onHostCall = (service, method, args) async {
    if (service == 'herdrctl' && method == 'status') {
      return {'running': false, 'socket': '/home/u/.herdr/default.sock'};
    }
    throw StateError('unexpected host call $service.$method');
  };
  h.fleet.connection('box')!.reconnect();
  tester.view
    ..physicalSize = const Size(360, 740) * 2
    ..devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: h.machines),
        ChangeNotifierProvider.value(value: h.fleet),
        attentionSetProvider(),
      ],
      child: MaterialApp(theme: AppTheme.light(), home: home),
    ),
  );
  await _flush(tester);
  return h;
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('a machine whose multiplexer is down offers Start, not Retry', (tester) async {
    final h = await _pump(tester);

    expect(h.fleet.connection('box')!.muxDown, isTrue, reason: 'the probe found it down');
    // The truth on the row, and the one action that answers it.
    expect(find.text('herdr isn’t running on this machine. Start it to bring the agents back.'), findsOneWidget);
    expect(find.text('Start herdr'), findsOneWidget);
    expect(find.text('Retry'), findsNothing, reason: 'retrying cannot bring it back');

    await tester.pumpWidget(const SizedBox());
    h.dispose();
  });

  testWidgets('the machine’s own screen offers Start too', (tester) async {
    final h = await _pump(tester);

    await tester.tap(find.text('studio'));
    await _flush(tester);
    expect(find.byType(MachineScreen), findsOneWidget);
    expect(find.text('herdr isn’t running on this machine. Start it to bring the agents back.'), findsOneWidget);
    expect(find.text('Start herdr'), findsOneWidget);
    expect(find.text('Retry'), findsNothing);

    await tester.pumpWidget(const SizedBox());
    h.dispose();
  });

  testWidgets('the board strip shows a sign-in link even while the multiplexer is down', (tester) async {
    // A stale muxDown must not hide the Approve action: the banner waits for a
    // person now, and it arrives while a retry is in flight.
    final h = await _pump(tester, home: const AgentsScreen());
    expect(h.fleet.connection('box')!.muxDown, isTrue, reason: 'down first');

    h.fleet.connection('box')!.onAuthNotice('visit: https://login.tailscale.com/a/l3503a0535f1bf');
    await settle(tester);

    expect(find.text('Open sign-in page'), findsOneWidget, reason: 'the approval wins over Start');
    expect(find.text('Start herdr'), findsNothing);

    await tester.pumpWidget(const SizedBox());
    h.dispose();
  });
}
