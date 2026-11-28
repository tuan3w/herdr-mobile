// The real Agents board over a fake fleet, with agent sessions (fake keepers)
// and observed chats (a fake log source) and the board's chat preload on top:
// what the board-preload tests, the first-frame shots and the radio tests
// drive. Virtual time only.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/data/models/machine_profile.dart';
import 'package:herdr_mobile/data/services/network_monitor.dart' show NetworkState;
import 'package:herdr_mobile/data/observed/omp_kind.dart';
import 'package:herdr_mobile/data/repositories/agent_session.dart';
import 'package:herdr_mobile/data/repositories/agent_session_repository.dart';
import 'package:herdr_mobile/data/repositories/chat_preload.dart';
import 'package:herdr_mobile/data/repositories/observed_sessions.dart';
import 'package:herdr_mobile/ui/core/kit.dart';
import 'package:herdr_mobile/ui/shell/home_shell.dart';
import 'package:provider/provider.dart';

import '../support/fake_agent_host.dart';
import '../support/fake_log_source.dart';
import '../support/fake_network.dart';
import 'board_support.dart';
import 'ui_harness.dart';

/// What one machine of the rig runs: observed omp panes and agent sessions.
typedef RigMachine = ({int observed, int sessions});

class PreloadRig {
  PreloadRig._(this.h, this.hosts, this.source, this.repo, this.observed, this.preload, this.network);

  final BoardHarness h;
  final Map<String, FakeAgentHost> hosts;
  final FakeLogSource source;
  final AgentSessionRepository repo;
  final ObservedSessions observed;
  final ChatPreload? preload;

  /// What the preload reads the link from (the fleet has its own).
  final FakeNetwork network;

  /// Attaches the hosts were asked for, over every machine.
  int get attaches => hosts.values.fold(0, (n, host) => n + host.attachCalls);

  /// Channels to keepers open now.
  int get openLinks => hosts.values.fold(0, (n, host) => n + host.openLinks);

  /// The log follows the host was asked for.
  int get follows => source.calls.length;

  /// Follows that are still open (not closed by the session).
  int get followsOpen => source.streams.length - source.cancelled.length;

  /// Row title of observed pane [n] on [machine].
  static String paneTitle(String machine, int n) => '$machine task $n';

  /// Row title of agent session [n] on [machine].
  static String sessionTitle(String machine, int n) => 'Fix login $machine$n';

  /// What the keeper's replay says last, and the observed log's last message.
  static String sessionSays(String machine, int n) => 'Fixed the login $machine$n.';
  static const observedSays = 'Fixed it.';

  /// Hands every held tail out (a host that answers a while after the follow
  /// started: [pumpPreloadBoard] with `holdTails`).
  Future<void> deliverTails(WidgetTester tester) async {
    for (var i = 0; i < source.streams.length; i++) {
      final c = source.streams[i];
      if (c.isClosed || c.hasListener == false) continue;
      for (final batch in source.tailOf(null)) {
        c.add(batch);
      }
    }
    await tester.pump(const Duration(milliseconds: 100));
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 30));
    preload?.dispose();
    observed.dispose();
    repo.dispose();
    h.dispose();
    await tester.pump(const Duration(seconds: 1));
  }

  /// The board's row of [title].
  Finder row(String title) => find.text(title);

  /// The app's lifecycle, fed to what the app feeds it to.
  void lifecycle(AppLifecycleState state) {
    observed.onLifecycleState(state);
    repo.onLifecycleState(state);
    preload?.onLifecycleState(state);
  }

  /// The link to the keepers answers (see `slowAttach`).
  void openAttachGates() {
    for (final host in hosts.values) {
      if (host.attachGate case final gate? when !gate.isCompleted) gate.complete();
    }
  }
}

/// Pumps the board of [machines] (name -> what runs there). With [preload]
/// false the app has no [ChatPreload] (the board as it was): the control of a
/// test that shows the preload makes the difference. [recentAttached] 0 leaves
/// the repository's own recency rule out, so only the preload (and a finger)
/// attaches. [holdTails]: a slow host, see [PreloadRig.deliverTails].
Future<PreloadRig> pumpPreloadBoard(
  WidgetTester tester, {
  Map<String, RigMachine> machines = const {'a': (observed: 2, sessions: 1)},
  bool preload = true,
  bool holdTails = false,
  String paneStatus = 'idle',
  int recentAttached = 0,
  Size size = const Size(412, 1800),
  double pixelRatio = 2,
  Brightness brightness = Brightness.light,
  Duration coverGrace = const Duration(seconds: 6),
  int maxWorking = ChatPreload.defaultMaxWorking,
  String network = 'wifi',
  bool slowAttach = false,
  int turns = 14,
  bool sessionsUnseen = false,
  bool startPaused = false,
  bool settle = true,
  double textScale = 1,
  GlobalKey? boundary,
}) async {
  tester.view
    ..physicalSize = size * pixelRatio
    ..devicePixelRatio = pixelRatio;
  addTearDown(tester.view.reset);
  final h = await BoardHarness.create([
    for (final MapEntry(key: id, value: m) in machines.entries)
      (
        profile: MachineProfile(id: id, label: 'box-$id', host: '$id.example', username: 'dev'),
        snapshot: _snapshot(id, m.observed, paneStatus),
      ),
  ]);
  final net = FakeNetwork(NetworkState(online: true, signature: network));
  final source = FakeLogSource()
    ..holdTails = holdTails
    ..write([
      sessionLine(),
      for (var t = 0; t < turns; t++) ...[
        userLine('u$t', 'question $t about the build'),
        assistantLine('a$t', t == turns - 1 ? PreloadRig.observedSays : 'The answer to question $t, in a sentence.'),
      ],
    ]);
  final hosts = <String, FakeAgentHost>{};
  for (final MapEntry(key: id, value: m) in machines.entries) {
    final host = hosts[id] = FakeAgentHost();
    if (slowAttach) host.attachGate = Completer<void>();
    for (var i = 1; i <= m.sessions; i++) {
      final keeper = host.add(
        id: 'k$i',
        title: PreloadRig.sessionTitle(id, i),
        cwd: '/home/u/api$id$i',
        sessionId: 's$id$i',
      );
      for (var t = 0; t < turns; t++) {
        keeper.update(userChunk('question $t about the login', messageId: 'u$t'));
        keeper.update(
          agentChunk(
            t == turns - 1 ? PreloadRig.sessionSays(id, i) : 'The answer to question $t, in a sentence.',
            messageId: 'a$t',
          ),
        );
      }
      keeper.update(idleUpdate('end_turn'));
      keeper.unseenDone = sessionsUnseen;
    }
  }
  final repo = AgentSessionRepository(
    fleet: h.fleet,
    hostFor: (c) => hosts.putIfAbsent(c.profile.id, FakeAgentHost.new),
    recentAttached: recentAttached,
  );
  final observed = ObservedSessions(
    fleet: h.fleet,
    previews: h.previews,
    sourceFor: (_) => source,
    kinds: {'omp': ompKind},
  );
  final chats = preload
      ? ChatPreload(sessions: repo, observed: observed, network: net, coverGrace: coverGrace, maxWorking: maxWorking)
      : null;
  final rig = PreloadRig._(h, hosts, source, repo, observed, chats, net);
  if (startPaused) rig.lifecycle(AppLifecycleState.paused);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ...h.providers,
        ListenableProvider<AgentSessions>.value(value: repo),
        ChangeNotifierProvider.value(value: observed),
        if (chats != null) Provider<ChatPreload>.value(value: chats),
        attentionSetProvider(),
      ],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: brightness == Brightness.dark ? AppTheme.dark() : AppTheme.light(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: boundary == null ? child! : RepaintBoundary(key: boundary, child: child!),
        ),
        home: const HomeShell(),
      ),
    ),
  );
  if (settle) {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }
  return rig;
}

Map<String, dynamic> _snapshot(String machine, int observed, String status) {
  final snapshot = snapshotWith([
    for (var i = 1; i <= observed; i++) (id: 'w1:p$i', ws: 'w1', agent: 'omp', status: status),
  ], title: (id) => PreloadRig.paneTitle(machine, int.parse(id.split('p').last)));
  for (final p in (snapshot['panes'] as List).cast<Map<String, dynamic>>()) {
    p['agent_session'] = {'agent': 'omp', 'kind': 'path', 'value': ompLog};
  }
  return snapshot;
}

/// The first frame of a pushed route the person can see: the route is built
/// off screen once, to be measured, and shown from the frame after.
Future<void> firstFrameOfRoute(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 16));
}
