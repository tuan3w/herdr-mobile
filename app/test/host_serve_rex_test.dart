@TestOn('linux || mac-os')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/data/app_info.dart';
import 'package:herdr_mobile/data/host/host_channels.dart';
import 'package:herdr_mobile/data/host/host_link.dart';
import 'package:herdr_mobile/data/models/herdr_models.dart';
import 'package:herdr_mobile/data/models/machine_profile.dart';
import 'package:herdr_mobile/data/repositories/fleet_agent.dart';
import 'package:herdr_mobile/data/repositories/machine_connection.dart';
import 'package:herdr_mobile/data/services/bridge_command.dart';
import 'package:herdr_mobile/data/services/herdr_api.dart';
import 'package:herdr_mobile/data/services/herdr_transport.dart' show HerdrApiException;
import 'package:herdr_mobile/data/services/mux_client.dart';
import 'package:herdr_mobile/data/services/ssh_transport.dart';

import 'support/fake_host.dart' show until;
import 'support/host_serve.dart' show hostBinary, hostBinarySkip;
import 'support/process_host.dart';

// The rex backend as the app uses it, against the REAL `herdr-host serve` and
// testkit's `fake-rex`, which replays what a real rex answered
// (tool/capture-rex.sh). The Rust side is tested in rust/crates/host/tests
// (rex_backend, serve_rex). Needs both binaries:
// `cd rust && cargo build --release -p host -p testkit`.

File _fakeRex() {
  final dir = Platform.environment['HERDR_TESTKIT_DIR'];
  return File('${dir != null && dir.isNotEmpty ? dir : hostBinary().parent.path}/fake-rex');
}

/// A `fake-rex` of this test, stopped by its pid when the test ends.
class _FakeRex {
  _FakeRex._(this.process, this.socket);

  final Process process;
  final String socket;

  static Future<_FakeRex> start(String socket) async {
    final p = await Process.start(_fakeRex().path, [socket]);
    final ready = Completer<void>();
    p.stdout.transform(utf8.decoder).listen((t) {
      if (t.contains('READY') && !ready.isCompleted) ready.complete();
    });
    await ready.future.timeout(const Duration(seconds: 10));
    return _FakeRex._(p, socket);
  }

  void stop() => process.kill();
}

/// The SSH connection the transport insists on having: nothing here uses it,
/// the helper's channel is [ProcessHostProcess] and there is no bridge.
class _Client implements SSHClient {
  final _done = Completer<void>();
  var _closed = false;

  @override
  bool get isClosed => _closed;

  @override
  Future<void> get done => _done.future;

  @override
  Future<void> ping() async {}

  @override
  Future<void> close() async {
    _closed = true;
    if (!_done.isCompleted) _done.complete();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final skip =
      hostBinarySkip() ??
      (_fakeRex().existsSync() ? null : 'build the fake first: cd rust && cargo build --release -p testkit');
  late Directory home;
  late String socket;
  final hosts = <HostProcess>[];
  final fakes = <_FakeRex>[];

  setUp(() {
    home = Directory.systemTemp.createTempSync('host_serve_rex');
    socket = '${home.path}/rex.sock';
  });

  tearDown(() {
    for (final h in hosts) {
      h.close();
    }
    hosts.clear();
    for (final f in fakes) {
      f.stop();
    }
    fakes.clear();
    home.deleteSync(recursive: true);
  });

  Future<HostProcess> serve() async {
    final p = await ProcessHostProcess.start(
      hostBinary().path,
      ['serve'],
      environment: {'HOME': home.path, 'PATH': '/usr/bin:/bin'},
      workingDirectory: home.path,
    );
    hosts.add(p);
    return p;
  }

  Future<_FakeRex> fake() async {
    final f = await _FakeRex.start(socket);
    fakes.add(f);
    return f;
  }

  test('the helper offers rex when the socket the machine names is there, and says why when it is not', () async {
    final missing = await HostLink.connect(await serve(), version: appVersion, herdrSocket: '${home.path}/none.sock');
    expect(missing.hello.has('rex'), isFalse);
    expect(missing.hello.services['rex']!.reason, "rex isn't running (no socket at ${home.path}/none.sock)");

    await fake();
    final link = await HostLink.connect(await serve(), version: appVersion, herdrSocket: socket);
    expect(link.hello.has('rex'), isTrue);
  }, skip: skip);

  test('rex.mux answers the board in herdr\'s words: a blocked agent with what it asks', () async {
    await fake();
    final link = await HostLink.connect(await serve(), version: appVersion, herdrSocket: socket);
    final mux = await MuxClient.connect(
      HostMuxChannel(
        link.open('rex', 'mux', {
          'projections': muxProjections,
          'delta': {
            'min_chars': muxDeltaMin,
            'max_rows': muxDeltaRows,
            'keep': muxDeltaKeep,
            'keep_chars': muxDeltaChars,
          },
        }, true),
      ),
      name: 'rex',
    );
    addTearDown(mux.close);

    expect((await mux.request('ping'))['version'], '0.1.0-preview.21');
    final snap = Snapshot.fromJson((await mux.request('session.snapshot'))['snapshot']! as Map<String, dynamic>);
    expect(snap.workspaces.single.label, 'work');
    final blocked = snap.panes.singleWhere((p) => p.stateLabels['blocked'] == 'run rm -rf dist?');
    expect(blocked.status, AgentStatus.blocked);
    expect(blocked.agent, 'claude');
    // A herdr-only request is "unsupported", as a herdr too old for it would say.
    await expectLater(
      mux.request('worktree.list', const {}),
      throwsA(isA<HerdrApiException>().having((e) => e.message, 'message', contains('unknown variant'))),
    );
  }, skip: skip);

  test('a machine that runs rex lists the blocked agent as needing you, through the app\'s own transport', () async {
    await fake();
    final host = await serve();
    final transport = SshTransport(
      profile: MachineProfile(
        id: 'r',
        label: 'rex box',
        host: 'h',
        username: 'u',
        backend: Multiplexer.rex,
        socketPath: socket,
      ),
      secrets: const MachineSecrets(),
      onPinHostKey: (_) {},
      connectClient: (_) async => _Client(),
      openHostProcess: (command) async => host,
    );
    addTearDown(transport.close);
    final machine = MachineConnection(
      profile: MachineProfile(
        id: 'r',
        label: 'rex box',
        host: 'h',
        username: 'u',
        backend: Multiplexer.rex,
        socketPath: socket,
      ),
      api: HerdrApi(transport),
    );
    addTearDown(machine.dispose);

    machine.start();
    await until(
      () => machine.isLive && machine.snapshot.panes.isNotEmpty,
      what: 'the board',
      timeout: const Duration(seconds: 10),
    );
    final needing = [
      for (final p in machine.agentPanes)
        if (FleetAgent(machine: machine, pane: p, workspace: machine.snapshot.workspace(p.workspaceId)).needsYou) p,
    ];
    expect(needing, isNotEmpty);
    expect(needing.map((p) => p.stateLabels['blocked']), contains('run rm -rf dist?'));
    expect(machine.snapshot.version, '0.1.0-preview.21');
  }, skip: skip);
}
