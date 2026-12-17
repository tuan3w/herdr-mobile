// The machines tab, one machine's workspaces, and the add/edit form: worst-case
// data at phone widths, every connection state, and the flows a person uses.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/data/models/machine_profile.dart';
import 'package:herdr_mobile/data/repositories/agent_session.dart';
import 'package:herdr_mobile/data/repositories/machine_connection.dart';
import 'package:herdr_mobile/data/repositories/machine_repository.dart';
import 'package:herdr_mobile/data/services/herdr_api.dart';
import 'package:herdr_mobile/data/services/herdr_transport.dart';
import 'package:herdr_mobile/ui/core/kit.dart';
import 'package:herdr_mobile/ui/features/agent_session/agent_session_screen.dart';
import 'package:herdr_mobile/ui/features/machines/machine_form_screen.dart';
import 'package:herdr_mobile/ui/features/machines/machine_form_view_model.dart' show TransportFactory;
import 'package:herdr_mobile/ui/features/machines/machine_screen.dart';
import 'package:herdr_mobile/ui/features/machines/machines_screen.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../support/shot.dart' show loadAppFonts;
import '../support/fake_agent_session.dart';
import '../support/fake_transport.dart';
import '../support/memory_stores.dart';
import '../support/worktree_fixtures.dart';
import 'hold_support.dart';
import 'ui_harness.dart';

HerdrTransport _noTransport(
  MachineProfile profile,
  MachineSecrets secrets,
  void Function(String) onPin,
  void Function(String) onNotice,
) => throw StateError('this test never opens a connection');

const _fatal = HerdrTransportException('Permission denied (publickey).', fatal: true);
const _longLabel = 'build-server-eu-west-2-production-primary-gpu-cluster-0042';
const _longHost = 'bartholomew.fitzgerald@northwind-industries-holdings.example.com';

MachineProfile _m(
  String id,
  String label, {
  String host = 'h.example',
  String user = 'dev',
  bool enabled = true,
  int port = 22,
  SshAuth auth = SshAuth.password,
}) => MachineProfile(id: id, label: label, host: host, username: user, enabled: enabled, port: port, auth: auth);

List<Pane> _agents(int n, {String ws = 'w1', String status = 'working', int blocked = 0}) => [
  for (var i = 0; i < n; i++) (id: '$ws:p$i', ws: ws, agent: 'claude', status: i < blocked ? 'blocked' : status),
];

/// Lets async connection work and animations finish.
Future<void> _flush(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    for (var j = 0; j < 30; j++) {
      await Future<void>.value();
    }
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _pump(
  WidgetTester tester,
  Widget home, {
  UiHarness? fleet,
  MachineRepository? repo,
  AgentSessions? sessions,
  double width = 360,
  double height = 740,
  double scale = 1,
}) async {
  tester.view
    ..physicalSize = Size(width, height) * 2
    ..devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider<TransportFactory>.value(value: _noTransport),
        if (fleet != null) ...[
          ChangeNotifierProvider.value(value: fleet.machines),
          ChangeNotifierProvider.value(value: fleet.fleet),
          attentionSetProvider(),
        ] else
          ChangeNotifierProvider.value(value: repo!),
        if (sessions != null) ListenableProvider<AgentSessions>.value(value: sessions),
      ],
      child: MaterialApp(
        restorationScopeId: 'test',
        theme: AppTheme.dark(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: home,
      ),
    ),
  );
  await _flush(tester);
}

/// Scrolls [finder] into view (the pinned header can cover it otherwise) and taps it.
Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await _flush(tester);
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await _flush(tester);
}

Future<void> _tearDown(WidgetTester tester, [UiHarness? h]) async {
  await tester.pumpWidget(const SizedBox());
  h?.dispose();
}

/// One machine per connection state the machines tab can show.
Future<UiHarness> _everyState() async {
  final h = await UiHarness.create([
    (profile: _m('online', 'workstation', host: '192.168.110.60'), snapshot: snapshotWith(_agents(3, blocked: 2))),
    (profile: _m('offline', 'laptop'), snapshot: snapshotWith(_agents(1))),
    (profile: _m('attention', 'staging'), snapshot: snapshotWith(_agents(1))),
    (profile: _m('reconnecting', 'flaky'), snapshot: snapshotWith(_agents(1))),
    (profile: _m('approval', 'tailnet', auth: SshAuth.none), snapshot: snapshotWith(_agents(1))),
    (profile: _m('disabled', 'sleepy', enabled: false), snapshot: snapshotWith(const [])),
  ]);
  h.fleet.connection('offline')!.goOffline();
  h.transports['attention']!.failure = _fatal;
  h.fleet.connection('attention')!.reconnect();
  h.transports['reconnecting']!.failure = const HerdrTransportException('Connection reset by peer');
  h.fleet.connection('reconnecting')!.reconnect();
  h.transports['approval']!.failure = const HerdrTransportException('waiting');
  h.fleet.connection('approval')!.reconnect();
  return h;
}

Future<void> _approve(WidgetTester tester, UiHarness h) async {
  await _flush(tester);
  h.fleet.connection('approval')!.onAuthNotice('visit: https://login.tailscale.com/a/l3503a0535f1bf');
  await tester.pump();
}

void main() {
  // The address line measures text to cut it in the middle, so it needs the
  // app's fonts, loaded here rather than borrowed from another file in a shard.
  setUpAll(loadAppFonts);

  group('machines tab', () {
    for (final (width, scale) in [(360.0, 1.0), (320.0, 1.0), (320.0, 2.0)]) {
      testWidgets('every connection state is said in words at ${width.toInt()}dp ${scale}x', (tester) async {
        final h = await _everyState();
        await _pump(tester, const MachinesScreen(), fleet: h, width: width, height: 3000, scale: scale);
        await _approve(tester, h);

        expect(find.text('workstation'), findsOneWidget);
        expect(find.textContaining('agent'), findsWidgets, reason: 'online meta line');
        expect(find.textContaining(RegExp(r'\boffline\b')), findsOneWidget);
        expect(find.textContaining(RegExp(r'\battention\b')), findsOneWidget);
        expect(find.text('Permission denied (publickey).'), findsOneWidget, reason: 'the reason, not just the state');
        expect(find.textContaining(RegExp(r'\breconnecting\b')), findsOneWidget);
        expect(
          find.textContaining(RegExp(r'\bapprove\b')),
          findsWidgets,
          reason: 'the word and the panel that asks for it',
        );
        expect(find.text('Open sign-in page'), findsOneWidget);
        expect(
          find.textContaining(RegExp(r'\boff\b')),
          findsOneWidget,
          reason: 'a disabled machine says why it is quiet',
        );
        expect(find.text('Not connected'), findsOneWidget, reason: 'machines that are down have their own section');
        expect(find.text('Retry'), findsNWidgets(2), reason: 'attention and reconnecting offer a retry');
        expect(
          find.text('3 machines not connected'),
          findsOneWidget,
          reason: 'one band for the enabled machines that are down; the switched-off one is not counted',
        );
        expect(find.text('Retry all'), findsOneWidget);
        await _tearDown(tester, h);
      });
    }

    testWidgets('worst-case names stay in their lane and counts are never cut', (tester) async {
      final h = await UiHarness.create([
        (
          profile: _m(
            'a',
            _longLabel,
            host: 'ip-10-0-143-201.eu-west-2.compute.internal',
            user: 'bartholomew.fitzgerald',
          ),
          snapshot: snapshotWith(_agents(120, blocked: 120)),
        ),
        (profile: _m('b', 'x', host: 'a', user: 'u'), snapshot: snapshotWith(_agents(1))),
        (
          profile: _m('c', 'Tuấn Nguyễn', host: 'nguyễn.example', user: 'Tuấn'),
          snapshot: snapshotWith(const [], workspaces: const []),
        ),
        (profile: _m('d', '$_longHost-staging', host: _longHost), snapshot: snapshotWith(_agents(2, blocked: 2))),
      ]);
      for (final (width, scale) in [(360.0, 1.0), (320.0, 2.0)]) {
        await _pump(tester, const MachinesScreen(), fleet: h, width: width, scale: scale);
        expect(find.text('99+'), findsOneWidget, reason: 'attention count is never cut: past 99 the badge says 99+');
        expect(find.text('Tuấn Nguyễn'), findsOneWidget);
        expect(find.text('x'), findsOneWidget);
        // A machine with no agents says so rather than "0 agents".
        if (scale == 1) expect(find.textContaining('No agents'), findsOneWidget);
      }
      await _tearDown(tester, h);
    });

    testWidgets('a long address is cut in its middle, so the host\'s end stays readable', (tester) async {
      final h = await UiHarness.create([
        (
          profile: _m('d', 'staging', host: 'ip-10-0-143-201.eu-west-2.compute.internal'),
          snapshot: snapshotWith(_agents(2)),
        ),
      ]);
      // The row shares one line with the count, so a phone-width screen cuts it.
      await _pump(tester, const MachinesScreen(), fleet: h, width: 320);

      final line = find.textContaining('2 agents', findRichText: true);
      expect(line, findsOneWidget, reason: 'the count is never cut');
      final shown = tester.widget<RichText>(line).text.toPlainText();
      expect(shown, contains('2 agents · dev@'), reason: 'the start of the address');
      expect(shown, endsWith('…ute.internal'), reason: 'the end, right after the cut: no gap before it');
      expect(tester.takeException(), isNull);
      await _tearDown(tester, h);
    });

    test('the middle cut keeps as much of the start as fits, and the end whole', () {
      double width(String s) => s.length.toDouble();
      expect(middleCut('dev@studio.ts.net', 40, width, tailKept: 6), 'dev@studio.ts.net', reason: 'fits: whole');
      expect(middleCut('maya@studio-mac.tail1a2b.ts.net', 20, width, tailKept: 12), 'maya@st…l1a2b.ts.net');
      expect(middleCut('maya@studio-mac.tail1a2b.ts.net', 20, width, tailKept: 12)!.length, 20, reason: 'no gap');
      expect(middleCut('maya@studio-mac.tail1a2b.ts.net', 12, width, tailKept: 12), isNull, reason: 'not even the end');
    });

    testWidgets('the link is a word on the right: quiet when healthy, loud only when it needs the person', (
      tester,
    ) async {
      final h = await _everyState();
      await _pump(tester, const MachinesScreen(), fleet: h, height: 3000);
      await _approve(tester, h);
      final ds = tester.element(find.byType(MachinesScreen)).ds;
      Text word(String label, String w) =>
          tester.widget<Text>(find.descendant(of: find.widgetWithText(PressRow, label), matching: find.text(w)));
      double top(String text) => tester.getTopLeft(find.text(text)).dy;

      expect(word('workstation', 'live').style!.color, ds.textMuted, reason: 'healthy is not news');
      expect(word('flaky', 'reconnecting').style!.color, ds.working);
      expect(word('laptop', 'offline').style!.color, ds.textTertiary);
      expect(word('sleepy', 'off').style!.color, ds.textTertiary);
      expect(word('staging', 'attention').style!.color, ds.blockedText);
      expect(word('tailnet', 'approve').style!.color, ds.blockedText);

      // Reconnecting stays with Online: it comes back on its own.
      for (final up in ['workstation', 'flaky']) {
        expect(top(up), lessThan(top('Not connected')), reason: '$up is online');
      }
      for (final down in ['laptop', 'sleepy', 'staging', 'tailnet']) {
        expect(top(down), greaterThan(top('Not connected')), reason: '$down is not connected');
      }
      await _tearDown(tester, h);
    });

    testWidgets('no machines: inviting empty state whose button opens the form', (tester) async {
      final h = await UiHarness.create(const []);
      await _pump(tester, const MachinesScreen(), fleet: h);

      expect(find.text('None yet'), findsOneWidget);
      expect(find.text('No machines yet'), findsOneWidget);
      await tester.tap(find.widgetWithText(AppButton, 'Add machine'));
      await _flush(tester);
      expect(find.byType(MachineFormScreen), findsOneWidget);
      await _tearDown(tester, h);
    });

    testWidgets('one machine is counted in the singular', (tester) async {
      final h = await UiHarness.create([(profile: _m('a', 'solo'), snapshot: snapshotWith(_agents(1)))]);
      await _pump(tester, const MachinesScreen(), fleet: h);

      expect(find.text('1 machine'), findsOneWidget);
      expect(find.textContaining('1 agent'), findsOneWidget);
      expect(find.textContaining('herdr '), findsNothing, reason: 'the version is on the machine screen, not the row');
      await _tearDown(tester, h);
    });

    testWidgets('tapping a machine opens it; a disabled machine offers its menu instead', (tester) async {
      final h = await UiHarness.create([
        (profile: _m('a', 'solo'), snapshot: snapshotWith(_agents(1))),
        (profile: _m('b', 'sleepy', enabled: false), snapshot: snapshotWith(const [])),
      ]);
      await _pump(tester, const MachinesScreen(), fleet: h);

      await tester.tap(find.text('sleepy'));
      await _flush(tester);
      expect(find.byType(MachineScreen), findsNothing);
      expect(find.text('Enable'), findsWidgets, reason: 'the menu leads with the way back');
      await tester.tapAt(const Offset(10, 10)); // the scrim
      await _flush(tester);

      await tester.tap(find.text('solo'));
      await _flush(tester);
      expect(find.byType(MachineScreen), findsOneWidget);
      await _tearDown(tester, h);
    });

    testWidgets('a disabled machine is a quiet state with a one-tap Enable, not an error', (tester) async {
      final h = await UiHarness.create([
        (profile: _m('b', 'sleepy', enabled: false), snapshot: snapshotWith(_agents(1))),
      ]);
      await _pump(tester, const MachinesScreen(), fleet: h);

      expect(find.text('Retry'), findsNothing);
      expect(find.text('attention'), findsNothing);
      await tester.tap(find.widgetWithText(AppButton, 'Enable'));
      await _flush(tester);

      expect(h.machines.machines.single.enabled, isTrue);
      expect(find.widgetWithText(AppButton, 'Enable'), findsNothing);
      await _tearDown(tester, h);
    });

    testWidgets('a change on one machine rebuilds only that machine\'s row', (tester) async {
      final h = await UiHarness.create([
        for (final id in ['a', 'b', 'c']) (profile: _m(id, 'box $id'), snapshot: snapshotWith(_agents(1))),
      ]);
      await _pump(tester, const MachinesScreen(), fleet: h);
      expect(find.byType(PressRow), findsNWidgets(3));

      var rowsRebuilt = 0;
      debugOnRebuildDirtyWidget = (element, _) {
        if (element.widget is PressRow) rowsRebuilt++;
      };
      addTearDown(() => debugOnRebuildDirtyWidget = null);

      h.transports['b']!.snapshot = snapshotWith(_agents(2));
      await h.fleet.connection('b')!.refresh();
      await tester.pump();

      expect(find.textContaining('2 agents'), findsOneWidget, reason: 'the row did update');
      expect(rowsRebuilt, 1, reason: 'only the machine that changed');
      await _tearDown(tester, h);
    });

    testWidgets('the menu edits, disables and removes (with a confirmation)', (tester) async {
      final h = await UiHarness.create([
        (profile: _m('a', 'solo'), snapshot: snapshotWith(_agents(1))),
        (profile: _m('b', 'other'), snapshot: snapshotWith(_agents(1))),
      ]);
      await _pump(tester, const MachinesScreen(), fleet: h);

      // Disable through the ellipsis button.
      await tester.tap(find.byTooltip('More options for solo'));
      await _flush(tester);
      await tester.tap(find.text('Disable'));
      await _flush(tester);
      expect(h.machines.machines.firstWhere((m) => m.id == 'a').enabled, isFalse);
      expect(find.text('off'), findsOneWidget);

      // Long-press opens the same sheet; cancelling keeps the machine.
      await tester.longPress(find.text('solo'));
      await _flush(tester);
      expect(find.text('Enable'), findsNWidgets(2), reason: 'the row button and the menu action');
      await tester.tap(find.text('Remove'));
      await _flush(tester);
      expect(find.text('Remove solo?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await _flush(tester);
      expect(h.machines.machines.map((m) => m.id), ['a', 'b']);

      // Confirming removes it.
      await tester.longPress(find.text('solo'));
      await _flush(tester);
      await tester.tap(find.text('Remove'));
      await _flush(tester);
      // Credentials are deleted for good: a tap only says to hold.
      await tester.tap(find.descendant(of: find.byType(HoldToConfirm), matching: find.text('Remove')));
      await _flush(tester);
      expect(h.machines.machines.map((m) => m.id), ['a', 'b'], reason: 'a tap does not remove');
      await holdFor(tester, find.byType(HoldToConfirm));
      await _flush(tester);
      expect(h.machines.machines.map((m) => m.id), ['b']);
      expect(find.text('solo'), findsNothing);

      // Edit opens the form for that machine.
      await tester.tap(find.byTooltip('More options for other'));
      await _flush(tester);
      await tester.tap(find.text('Edit'));
      await _flush(tester);
      expect(find.text('Edit machine'), findsWidgets);
      await _tearDown(tester, h);
    });

    testWidgets('Retry gets a machine out of attention once the problem is fixed', (tester) async {
      final h = await UiHarness.create([(profile: _m('a', 'staging'), snapshot: snapshotWith(_agents(1)))]);
      h.transports['a']!.failure = _fatal;
      h.fleet.connection('a')!.reconnect();
      await _pump(tester, const MachinesScreen(), fleet: h);
      expect(find.text('attention'), findsOneWidget);

      h.transports['a']!.failure = null;
      await tester.tap(find.text('Retry'));
      await _flush(tester);

      expect(h.fleet.connection('a')!.state, LinkState.online);
      expect(find.text('attention'), findsNothing);
      expect(find.text('live'), findsOneWidget, reason: 'back in Online');
      expect(find.text('Retry'), findsNothing);
      await _tearDown(tester, h);
    });
  });

  group('one machine', () {
    Map<String, dynamic> manyPanes(int n) => snapshotWith(
      _agents(n),
      workspaces: const [(id: 'w1', label: 'payments-api-gateway-v2-migration-branch-feature-flags-rollout')],
    );

    for (final (width, scale) in [(360.0, 1.0), (320.0, 2.0)]) {
      testWidgets('a workspace with 40 panes and a 60-char name at ${width.toInt()}dp ${scale}x', (tester) async {
        final h = await UiHarness.create([(profile: _m('a', _longLabel), snapshot: manyPanes(40))]);
        await _pump(
          tester,
          MachineScreen(machine: h.fleet.connection('a')!),
          fleet: h,
          width: width,
          scale: scale,
        );

        expect(find.textContaining('payments-api-gateway'), findsOneWidget);
        expect(find.text('40'), findsOneWidget, reason: 'pane count is shown in full');
        for (var i = 0; i < 12; i++) {
          await tester.drag(find.byType(CustomScrollView), const Offset(0, -500));
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(find.text('title w1:p39'), findsNothing, reason: 'past the cap the rest sits behind "Show all"');
        await _tapVisible(tester, find.text('Show all 40 panes'));
        for (var i = 0; i < 12; i++) {
          await tester.drag(find.byType(CustomScrollView), const Offset(0, -500));
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(find.text('title w1:p39'), findsOneWidget, reason: 'the last pane is reachable');
        await _tearDown(tester, h);
      });
    }

    testWidgets('a workspace with 120 panes builds a screenful, not all of them', (tester) async {
      final h = await UiHarness.create([(profile: _m('a', 'box'), snapshot: manyPanes(120))]);
      await _pump(tester, MachineScreen(machine: h.fleet.connection('a')!), fleet: h, height: 3000);

      expect(find.byType(ListRow).evaluate().length, lessThanOrEqualTo(30));
      expect(find.text('120'), findsOneWidget, reason: 'the workspace still says how many there are');
      await _tearDown(tester, h);
    });

    testWidgets('folding a workspace keeps its rows on screen while it animates shut', (tester) async {
      final h = await UiHarness.create([(profile: _m('a', 'box'), snapshot: manyPanes(3))]);
      await _pump(tester, MachineScreen(machine: h.fleet.connection('a')!), fleet: h);
      expect(find.text('title w1:p0'), findsOneWidget);

      await tester.tap(find.textContaining('payments-api-gateway'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.text('title w1:p0'), findsOneWidget, reason: 'rows do not vanish on the first frame');

      await _flush(tester);
      expect(find.text('title w1:p0'), findsNothing, reason: 'and are gone once it is shut');
      await _tearDown(tester, h);
    });

    testWidgets('a pane row and a machine row are each read out once', (tester) async {
      final handle = tester.ensureSemantics();
      final h = await UiHarness.create([(profile: _m('a', 'solo'), snapshot: manyPanes(2))]);
      await _pump(tester, MachineScreen(machine: h.fleet.connection('a')!), fleet: h);

      final pane = tester.getSemantics(find.text('title w1:p0'));
      expect('title w1:p0'.allMatches(pane.label).length, 1, reason: pane.label);
      await _tearDown(tester, h);

      final h2 = await UiHarness.create([(profile: _m('a', 'solo'), snapshot: snapshotWith(_agents(1)))]);
      await _pump(tester, const MachinesScreen(), fleet: h2);
      final machine = tester.getSemantics(find.text('solo'));
      expect('solo'.allMatches(machine.label).length, 1, reason: machine.label);
      await _tearDown(tester, h2);
      handle.dispose();
    });

    testWidgets('tapping a workspace folds it away and back, and the choice survives scrolling', (tester) async {
      final h = await UiHarness.create([(profile: _m('a', 'box'), snapshot: manyPanes(3))]);
      await _pump(tester, MachineScreen(machine: h.fleet.connection('a')!), fleet: h);
      expect(find.text('title w1:p0'), findsOneWidget);

      await tester.tap(find.textContaining('payments-api-gateway'));
      await _flush(tester);
      expect(find.text('title w1:p0'), findsNothing);

      await tester.tap(find.textContaining('payments-api-gateway'));
      await _flush(tester);
      expect(find.text('title w1:p0'), findsOneWidget);
      await _tearDown(tester, h);
    });

    testWidgets('the pane a phone session shows in opens that session\'s chat, not the terminal', (tester) async {
      final h = await UiHarness.create([(profile: _m('a', 'box'), snapshot: manyPanes(2))]);
      final machine = h.fleet.connection('a')!;
      machine.setKeeperPanes({'w1:p0': 'a/k1'});
      final sessions = FakeAgentSessions([FakeAgentSession(key: 'a/k1', title: 'Fix the login test')]);
      await _pump(
        tester,
        MachineScreen(machine: machine),
        fleet: h,
        sessions: sessions,
      );

      await _tapVisible(tester, find.text('title w1:p0'));
      expect(find.byType(AgentSessionScreen), findsOneWidget);
      expect(find.text('Fix the login test'), findsOneWidget);
      await _tearDown(tester, h);
    });

    testWidgets('with many workspaces only the ones that need you start open', (tester) async {
      final h = await UiHarness.create([
        (
          profile: _m('a', 'box'),
          snapshot: () {
            final j = snapshotWith(
              [for (var i = 1; i <= 6; i++) (id: 'w$i:p1', ws: 'w$i', agent: 'claude', status: 'idle')],
              workspaces: [for (var i = 1; i <= 6; i++) (id: 'w$i', label: 'space $i')],
            );
            ((j['workspaces'] as List)[2] as Map<String, dynamic>)['agent_status'] = 'blocked';
            return j;
          }(),
        ),
      ]);
      await _pump(tester, MachineScreen(machine: h.fleet.connection('a')!), fleet: h, height: 1200);

      expect(find.text('title w3:p1'), findsOneWidget, reason: 'the blocked workspace is open');
      expect(find.text('title w1:p1'), findsNothing, reason: 'idle ones are folded');
      await tester.tap(find.text('space 1'));
      await _flush(tester);
      expect(find.text('title w1:p1'), findsOneWidget);
      await _tearDown(tester, h);
    });

    group('a repo with worktrees', () {
      const primary = '/home/u/workspace/herdr-mobile';
      const linked = '/home/u/.herdr/worktrees/herdr-mobile/worktree-a';

      Map<String, dynamic> repoSnapshot() {
        final j = snapshotWith(
          [
            (id: 'w1:p0', ws: 'w1', agent: 'claude', status: 'blocked'),
            (id: 'w2:p0', ws: 'w2', agent: 'omp', status: 'working'),
            (id: 'w3:p0', ws: 'w3', agent: 'omp', status: 'working'),
          ],
          workspaces: const [
            (id: 'w1', label: 'herdr-mobile'),
            (id: 'w2', label: 'worktree-a'),
            (id: 'w3', label: 'Phone sessions'),
          ],
          cwd: (id) => switch (id) {
            'w1:p0' => primary,
            'w2:p0' => '$linked/app',
            _ => '$linked/lib',
          },
        );
        final ws = j['workspaces'] as List;
        (ws[0] as Map<String, dynamic>)['worktree'] = wirePrimaryWorktree;
        (ws[1] as Map<String, dynamic>)['worktree'] = {...wireLinkedWorktree, 'checkout_path': linked};
        return j;
      }

      testWidgets('lists the checkouts under one repo header, with branches, and a phone session under its checkout', (
        tester,
      ) async {
        final h = await UiHarness.create([(profile: _m('a', 'box'), snapshot: repoSnapshot())]);
        h.transports['a']!.answers['worktree.list'] = {
          'type': 'worktree_list',
          'worktrees': [
            {
              'path': primary,
              'label': 'x',
              'branch': 'main',
              'is_linked_worktree': false,
              'is_detached': false,
              'is_bare': false,
              'is_prunable': false,
            },
            {
              'path': linked,
              'label': 'x',
              'branch': 'feat/login',
              'is_linked_worktree': true,
              'is_detached': false,
              'is_bare': false,
              'is_prunable': false,
            },
          ],
        };
        final machine = h.fleet.connection('a')!;
        machine.setKeeperPanes({'w3:p0': 'a/k1'});
        await _pump(tester, MachineScreen(machine: machine), fleet: h, height: 1200);

        expect(find.text('herdr-mobile'), findsOneWidget, reason: 'one header for the repo');
        expect(find.text('Main checkout'), findsNothing, reason: 'the title carries the branch in one rich text');
        expect(find.textContaining('Main checkout', findRichText: true), findsOneWidget);
        expect(
          find.textContaining('worktree-a', findRichText: true),
          findsOneWidget,
          reason: 'the checkout is a header, not a section of its own',
        );
        expect(find.text('Phone sessions'), findsNothing, reason: 'its only session moved under its checkout');
        expect(find.text('title w3:p0'), findsOneWidget);
        expect(
          find.textContaining('feat/login', findRichText: true),
          findsOneWidget,
          reason: 'the branch is read once on arrival',
        );
        expect(find.text('3'), findsOneWidget, reason: 'the repo counts the rows under it');
        await _tearDown(tester, h);
      });

      testWidgets('offline, the repo keeps its rows and its buttons are off', (tester) async {
        final h = await UiHarness.create([(profile: _m('a', 'box'), snapshot: repoSnapshot())]);
        final machine = h.fleet.connection('a')!;
        machine.goOffline();
        await _pump(tester, MachineScreen(machine: machine), fleet: h, height: 1200);

        expect(machine.isLive, isFalse);
        expect(find.textContaining('Main checkout', findRichText: true), findsOneWidget);
        final plus = tester.widget<CircleButton>(find.widgetWithIcon(CircleButton, LucideIcons.plus).last);
        final dots = tester.widget<CircleButton>(find.widgetWithIcon(CircleButton, LucideIcons.ellipsis).first);
        expect((plus.onPressed, dots.onPressed), (null, null));
        await _tearDown(tester, h);
      });
    });

    testWidgets('tab names appear on panes only when a workspace has several tabs', (tester) async {
      final j = snapshotWith(_agents(2));
      (j['tabs'] as List).add({
        'tab_id': 'w1:t2',
        'workspace_id': 'w1',
        'number': 2,
        'label': 'logs',
        'focused': false,
        'pane_count': 1,
        'agent_status': 'idle',
      });
      ((j['panes'] as List).last as Map<String, dynamic>)['tab_id'] = 'w1:t2';
      final h = await UiHarness.create([(profile: _m('a', 'box'), snapshot: j)]);
      await _pump(tester, MachineScreen(machine: h.fleet.connection('a')!), fleet: h);

      expect(find.textContaining('Claude Code · logs'), findsOneWidget);
      expect(find.textContaining('Claude Code · 1'), findsOneWidget, reason: 'the first tab is labelled too');
      await _tearDown(tester, h);
    });

    // A session started from the phone opens a tab at the end of its
    // workspace: in herdr's order the one just started, and the ones still
    // working, sat at the bottom under every finished one.
    testWidgets('a workspace lists its newest tab first', (tester) async {
      final j = snapshotWith(_agents(2));
      (j['tabs'] as List).add({
        'tab_id': 'w1:t2',
        'workspace_id': 'w1',
        'number': 2,
        'label': 'newer',
        'focused': false,
        'pane_count': 1,
        'agent_status': 'idle',
      });
      ((j['panes'] as List).last as Map<String, dynamic>)['tab_id'] = 'w1:t2';
      final h = await UiHarness.create([(profile: _m('a', 'box'), snapshot: j)]);
      await _pump(tester, MachineScreen(machine: h.fleet.connection('a')!), fleet: h);

      expect(
        tester.getTopLeft(find.text('title w1:p1')).dy,
        lessThan(tester.getTopLeft(find.text('title w1:p0')).dy),
        reason: 'tab 2 (newer) above tab 1',
      );
      await _tearDown(tester, h);
    });

    testWidgets('a machine with no workspaces says so', (tester) async {
      final h = await UiHarness.create([
        (profile: _m('a', 'box'), snapshot: snapshotWith(const [], workspaces: const [])),
      ]);
      await _pump(tester, MachineScreen(machine: h.fleet.connection('a')!), fleet: h);

      expect(find.text('No workspaces'), findsOneWidget);
      await _tearDown(tester, h);
    });

    testWidgets('offline keeps the last known panes and says it is offline', (tester) async {
      final h = await UiHarness.create([(profile: _m('a', 'box'), snapshot: manyPanes(3))]);
      h.fleet.connection('a')!.goOffline();
      await _pump(tester, MachineScreen(machine: h.fleet.connection('a')!), fleet: h);

      expect(find.textContaining('Offline'), findsOneWidget);
      expect(find.text('title w1:p0'), findsOneWidget);
      expect(find.text('No workspaces'), findsNothing);
      await _tearDown(tester, h);
    });

    testWidgets('a failed connection shows the reason with Retry; approval shows the sign-in', (tester) async {
      final h = await UiHarness.create([(profile: _m('a', 'box', auth: SshAuth.none), snapshot: manyPanes(1))]);
      h.transports['a']!.failure = _fatal;
      h.fleet.connection('a')!.reconnect();
      await _pump(tester, MachineScreen(machine: h.fleet.connection('a')!), fleet: h);
      expect(find.text('Permission denied (publickey).'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);

      h.fleet.connection('a')!.onAuthNotice('visit: https://login.tailscale.com/a/l3503a0535f1bf');
      await _flush(tester);
      expect(find.text('Open sign-in page'), findsOneWidget);
      await _tearDown(tester, h);
    });

    testWidgets('a connection that is still connecting reads "Connecting…"', (tester) async {
      final conn = MachineConnection(
        profile: _m('a', 'box'),
        api: HerdrApi(FakeTransport()),
        backoff: (_) => const Duration(hours: 1),
      );
      final repo = MachineRepository(profiles: MemoryProfileStore(), secrets: MemorySecretStore());
      await _pump(tester, MachineScreen(machine: conn), repo: repo);

      expect(find.textContaining('Connecting'), findsOneWidget);
      await _tearDown(tester);
      conn.dispose();
    });
  });

  group('machine form', () {
    Future<MachineRepository> repoWith([List<MachineProfile> saved = const []]) async {
      final repo = MachineRepository(profiles: MemoryProfileStore(), secrets: MemorySecretStore());
      await repo.load();
      for (final p in saved) {
        await repo.save(p, secrets: const MachineSecrets(password: 'old-secret'));
      }
      return repo;
    }

    Finder field(int i) => find.byType(TextFormField).at(i);

    // Name 0, Host 1, Port 2, Username 3, then the auth fields.
    Future<void> fillBasics(WidgetTester tester) async {
      await tester.enterText(field(1), 'workbox.local');
      await tester.enterText(field(3), 'dev');
    }

    Future<void> tapButton(WidgetTester tester, String label) async {
      final b = find.widgetWithText(AppButton, label);
      await tester.ensureVisible(b);
      await _flush(tester); // typing also scrolls the caret into view
      await tester.ensureVisible(b);
      await tester.pump();
      await tester.tap(b);
      await _flush(tester);
    }

    testWidgets('empty form: every missing required field is called out and nothing is saved', (tester) async {
      final repo = await repoWith();
      await _pump(tester, const MachineFormScreen(), repo: repo);

      await tapButton(tester, 'Add machine');

      expect(find.text('Required'), findsNWidgets(2), reason: 'host and username');
      expect(find.text('Paste your private key'), findsOneWidget);
      expect(repo.machines, isEmpty);
      await _tearDown(tester);
    });

    testWidgets('port must be a real port', (tester) async {
      final repo = await repoWith();
      await _pump(tester, const MachineFormScreen(), repo: repo);
      await fillBasics(tester);
      await tester.enterText(field(4), '-----BEGIN OPENSSH PRIVATE KEY-----');
      await tester.enterText(field(2), '70000');

      await tapButton(tester, 'Add machine');
      expect(find.text('Invalid'), findsOneWidget);
      expect(repo.machines, isEmpty);

      await tester.enterText(field(2), '2222');
      await tapButton(tester, 'Add machine');
      expect(find.text('Invalid'), findsNothing);
      expect(repo.machines.single.port, 2222);
      expect(repo.machines.single.label, 'workbox.local', reason: 'a blank name falls back to the host');
      await _tearDown(tester);
    });

    testWidgets('the plus on the machines tab opens the form and Back returns', (tester) async {
      final h = await UiHarness.create([(profile: _m('a', 'existing'), snapshot: snapshotWith(_agents(1)))]);
      await _pump(tester, const MachinesScreen(), fleet: h);

      await tester.tap(find.byTooltip('Add machine'));
      await _flush(tester);
      expect(find.byType(MachineFormScreen), findsOneWidget);

      await tester.tap(find.byTooltip('Back'));
      await _flush(tester);
      await tester.pump(const Duration(seconds: 1)); // the page slide takes longer than _flush
      expect(find.byType(MachineFormScreen), findsNothing);
      expect(find.byType(MachinesScreen), findsOneWidget);
      await _tearDown(tester, h);
    });

    testWidgets('Back on a form with unsaved input asks before discarding it', (tester) async {
      final repo = await repoWith();
      await _pump(
        tester,
        Builder(
          builder: (context) => Center(
            child: AppButton(label: 'Open form', onPressed: () => openMachineForm(context)),
          ),
        ),
        repo: repo,
      );
      await tester.tap(find.text('Open form'));
      await _flush(tester);
      await tester.pump(const Duration(seconds: 1));
      await tester.enterText(field(1), 'box.local');
      await _flush(tester);

      await tester.tap(find.byTooltip('Back'));
      await _flush(tester);
      await tapButton(tester, 'Cancel');
      expect(find.byType(MachineFormScreen), findsOneWidget);
      expect(find.text('box.local'), findsOneWidget, reason: 'nothing entered was lost');

      // The system back (and Android's predictive gesture) asks the same.
      await tester.binding.handlePopRoute();
      await _flush(tester);
      expect(find.byType(MachineFormScreen), findsOneWidget);
      await tapButton(tester, 'Discard');
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(MachineFormScreen), findsNothing);
      await _tearDown(tester);
    });

    testWidgets('a save the phone cannot store says why and keeps everything entered', (tester) async {
      final repo = MachineRepository(profiles: MemoryProfileStore(), secrets: _RefusingSecrets());
      await repo.load();
      await _pump(tester, const MachineFormScreen(), repo: repo);
      await fillBasics(tester);
      await tester.enterText(field(4), 'PASTED-KEY');

      await tapButton(tester, 'Add machine');

      expect(find.textContaining('keystore is full'), findsOneWidget, reason: 'the reason is in the panel');
      expect(find.text('workbox.local'), findsOneWidget);
      expect(find.text('PASTED-KEY'), findsOneWidget);
      expect(repo.machines, isEmpty);
      await _tearDown(tester);
    });

    testWidgets('password auth: required when adding, optional when editing', (tester) async {
      final repo = await repoWith();
      await _pump(tester, const MachineFormScreen(), repo: repo);
      await _tapVisible(tester, find.text('Password'));
      await _flush(tester);
      await fillBasics(tester);

      await tapButton(tester, 'Add machine');
      expect(find.text('Required'), findsOneWidget, reason: 'password');
      expect(repo.machines, isEmpty);
      await _tearDown(tester);

      final saved = await repoWith([_m('p', 'box', host: 'h.example')]);
      await _pump(tester, MachineFormScreen(existing: saved.machines.single), repo: saved);
      expect(find.text('Leave blank to keep the saved password'), findsOneWidget);
      await tester.enterText(field(0), 'renamed');
      await tapButton(tester, 'Save');
      expect(saved.machines.single.label, 'renamed');
      expect((await saved.secretsFor('p')).password, 'old-secret', reason: 'a blank password keeps the saved one');
      await _tearDown(tester);
    });

    testWidgets('editing a key machine keeps the saved key without asking again', (tester) async {
      final repo = await repoWith([_m('k', 'box', auth: SshAuth.key)]);
      await _pump(tester, MachineFormScreen(existing: repo.machines.single), repo: repo);

      expect(find.text('Leave blank to keep the saved key'), findsOneWidget);
      await tapButton(tester, 'Save');
      expect(find.text('Paste your private key'), findsNothing);
      await _tearDown(tester);
    });

    testWidgets('Tailscale needs no secret', (tester) async {
      final repo = await repoWith();
      await _pump(tester, const MachineFormScreen(), repo: repo);
      await _tapVisible(tester, find.text('Tailscale'));
      await _flush(tester);

      expect(find.textContaining('Nothing is stored'), findsOneWidget);
      expect(find.byType(TextFormField), findsNWidgets(4), reason: 'no key or password fields');
      await fillBasics(tester);
      await tapButton(tester, 'Add machine');
      expect(repo.machines.single.auth, SshAuth.none);
      await _tearDown(tester);
    });

    testWidgets('a bad session name hidden in "Advanced" is not silently accepted', (tester) async {
      final repo = await repoWith([_m('s', 'box', auth: SshAuth.none)]);
      await _pump(tester, MachineFormScreen(existing: repo.machines.single), repo: repo);
      expect(find.text('herdr session'), findsNothing, reason: 'advanced starts folded');

      // Open it, break the name, fold it, and save: the form must open it again.
      await _tapVisible(tester, find.text('Advanced'));
      await tester.enterText(find.byType(TextFormField).at(4), 'bad name!');
      await _tapVisible(tester, find.text('Advanced'));
      await tapButton(tester, 'Save');

      expect(find.text('Letters, digits, . _ - only'), findsOneWidget);
      expect(repo.machines.single.session, 'default');
      await _tearDown(tester);
    });

    testWidgets('a good connection test shows the host key and goes stale as soon as a field changes', (tester) async {
      final repo = await repoWith([_m('t', 'box', auth: SshAuth.none)]);
      await _pump(
        tester,
        MachineFormScreen(
          existing: repo.machines.single,
          transportFactory: (profile, secrets, pin, notice) {
            pin('SHA256:abc');
            return FakeTransport(snapshotWith(_agents(1)));
          },
        ),
        repo: repo,
      );

      await tapButton(tester, 'Test connection');
      expect(find.textContaining('Connected · herdr 9.9.9'), findsOneWidget);
      expect(find.textContaining('Host key SHA256:abc'), findsOneWidget);
      // The one moment the person must read the key to the machine's owner: it can be selected and copied.
      expect(
        tester.widget<SelectableText>(find.byType(SelectableText)).data,
        contains('Host key SHA256:abc'),
        reason: 'a fingerprint to compare is selectable, not just painted',
      );

      await tester.enterText(field(1), 'other.example');
      await _flush(tester);
      expect(find.textContaining('Connected'), findsNothing, reason: 'the result no longer describes the form');
      await _tearDown(tester);
    });

    testWidgets('a failed test says why', (tester) async {
      final repo = await repoWith([_m('t', 'box', auth: SshAuth.none)]);
      await _pump(
        tester,
        MachineFormScreen(
          existing: repo.machines.single,
          transportFactory: (profile, secrets, pin, notice) =>
              FakeTransport()..failure = const HerdrTransportException('Connection refused by 10.0.0.5:22'),
        ),
        repo: repo,
      );

      await tapButton(tester, 'Test connection');
      expect(find.text('Couldn’t connect'), findsOneWidget);
      expect(find.text('Connection refused by 10.0.0.5:22'), findsOneWidget);
      await _tearDown(tester);
    });

    testWidgets('a test waiting on a Tailscale check offers the sign-in link and a busy button', (tester) async {
      final repo = await repoWith([_m('t', 'box', auth: SshAuth.none)]);
      final gate = Completer<void>();
      await _pump(
        tester,
        MachineFormScreen(
          existing: repo.machines.single,
          transportFactory: (profile, secrets, pin, notice) {
            notice('visit: https://login.tailscale.com/a/l3503a0535f1bf');
            return _Gated(gate.future);
          },
        ),
        repo: repo,
      );

      await tapButton(tester, 'Test connection');
      expect(find.text('Approve this sign-in'), findsOneWidget);
      expect(find.text('Open sign-in page'), findsOneWidget);
      expect(find.text('Connecting…'), findsOneWidget);

      gate.complete();
      await _flush(tester);
      expect(find.text('Approve this sign-in'), findsNothing);
      expect(find.textContaining('Connected'), findsOneWidget);
      await _tearDown(tester);
    });

    testWidgets('Test and Save do not run together: each waits while the other is busy', (tester) async {
      final repo = await repoWith([_m('t', 'box', auth: SshAuth.none)]);
      final gate = Completer<void>();
      await _pump(
        tester,
        MachineFormScreen(
          existing: repo.machines.single,
          transportFactory: (profile, secrets, pin, notice) => _Gated(gate.future),
        ),
        repo: repo,
      );
      AppButton button(String label) => tester.widget<AppButton>(find.widgetWithText(AppButton, label));

      await tapButton(tester, 'Test connection');
      expect(button('Save').onPressed, isNull, reason: 'a save would read a test that is still out');

      gate.complete();
      await _flush(tester);
      expect(button('Save').onPressed, isNotNull);
      expect(button('Test connection').onPressed, isNotNull);
      await _tearDown(tester);
    });

    testWidgets('the actions stay pinned while the form scrolls and ride above the keyboard', (tester) async {
      final repo = await repoWith();
      await _pump(tester, const MachineFormScreen(), repo: repo, height: 700);
      final add = find.widgetWithText(AppButton, 'Add machine');
      final resting = tester.getRect(add);

      await tester.drag(find.byType(CustomScrollView), const Offset(0, -600));
      await _flush(tester);
      expect(tester.getRect(add), resting, reason: 'not part of the scrolling content');

      tester.view.viewInsets = const FakeViewPadding(bottom: 600); // 300dp keyboard at 2x
      await tester.tap(field(3));
      await _flush(tester);
      expect(tester.getRect(add).bottom, lessThanOrEqualTo(700 - 300), reason: 'above the keyboard');
      expect(
        tester.getRect(field(3)).bottom,
        lessThanOrEqualTo(tester.getRect(add).top),
        reason: 'the focused field is not hidden behind the bar',
      );
      await _tearDown(tester);
    });

    testWidgets('validation messages do not move the fields below them', (tester) async {
      final repo = await repoWith();
      await _pump(tester, const MachineFormScreen(), repo: repo, height: 900);
      final before = [
        for (final i in [1, 2, 3, 4]) tester.getTopLeft(field(i)),
      ];

      await tapButton(tester, 'Add machine');
      expect(find.text('Required'), findsNWidgets(2));

      expect([
        for (final i in [1, 2, 3, 4]) tester.getTopLeft(field(i)),
      ], before);
      await _tearDown(tester);
    });

    testWidgets('plain fields come back after the process is reclaimed; secrets do not', (tester) async {
      final repo = await repoWith();
      await _pump(
        tester,
        Builder(
          builder: (context) => Center(
            child: AppButton(label: 'Open form', onPressed: () => openMachineForm(context)),
          ),
        ),
        repo: repo,
      );
      await tester.tap(find.text('Open form'));
      await _flush(tester);
      await tester.pump(const Duration(seconds: 1));

      await tester.enterText(field(0), 'Build box');
      await tester.enterText(field(1), 'box.local');
      await tester.enterText(field(4), 'SECRET-KEY-MATERIAL');
      await _tapVisible(tester, find.text('Tailscale'));

      await tester.restartAndRestore();
      await _flush(tester);

      expect(find.byType(MachineFormScreen), findsOneWidget);
      expect(find.text('Build box'), findsOneWidget);
      expect(find.text('box.local'), findsOneWidget);
      expect(find.textContaining('Nothing is stored'), findsOneWidget, reason: 'the auth choice came back');

      await _tapVisible(tester, find.text('Private key'));
      expect(find.text('SECRET-KEY-MATERIAL'), findsNothing, reason: 'secrets are never written to restoration state');
      await _tearDown(tester);
    });

    for (final (width, scale) in [(320.0, 1.0), (320.0, 2.0)]) {
      testWidgets('the whole form fits at ${width.toInt()}dp ${scale}x without overflow', (tester) async {
        final repo = await repoWith([
          _m('w', _longLabel, host: _longHost, user: 'bartholomew.fitzgerald', auth: SshAuth.key),
        ]);
        await _pump(
          tester,
          MachineFormScreen(existing: repo.machines.single),
          repo: repo,
          width: width,
          scale: scale,
        );
        for (var i = 0; i < 6; i++) {
          await tester.drag(find.byType(CustomScrollView), const Offset(0, -500));
          await tester.pump(const Duration(milliseconds: 50));
        }
        await _tapVisible(tester, find.text('Password'));
        expect(find.text('Password'), findsWidgets);
        await _tearDown(tester);
      });
    }
  });
}

/// A transport whose requests wait for [gate].
class _Gated extends FakeTransport {
  _Gated(this.gate) : super(snapshotJson(panes: const []));
  final Future<void> gate;

  @override
  Future<Map<String, dynamic>> request(String method, [Map<String, dynamic> params = const {}]) async {
    await gate;
    return super.request(method, params);
  }
}

/// A keychain that refuses every write.
class _RefusingSecrets extends MemorySecretStore {
  @override
  Future<void> write(String id, MachineSecrets s) async =>
      throw PlatformException(code: 'KeyStore', message: 'The keystore is full');
}
