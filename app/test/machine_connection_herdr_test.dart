import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/data/host/host_link.dart';
import 'package:herdr_mobile/data/models/machine_profile.dart';
import 'package:herdr_mobile/data/repositories/machine_connection.dart';
import 'package:herdr_mobile/data/services/herdr_api.dart';
import 'package:herdr_mobile/data/services/herdr_transport.dart';

import 'support/fake_transport.dart';

/// A machine whose snapshots fail (the multiplexer's socket is gone) and whose
/// helper answers `herdrctl` as scripted. [muxRunning] is what `status` reports;
/// [snapshotOk] flips it once the multiplexer is back. [startFailure] makes
/// `start` fail. [backend] is the machine's [Multiplexer], which the probe asks
/// the helper about.
class _Machine extends FakeTransport {
  _Machine(this.now, {this.backend = Multiplexer.herdr});

  final DateTime Function() now;
  final Multiplexer backend;
  bool muxRunning = false;
  bool snapshotOk = false;

  /// How `herdrctl.start` answers; set to make a start fail.
  Object? startFailure;
  int starts = 0;

  /// The helper link is down too: every host call fails, so nothing is known.
  bool helperDown = false;

  /// A fatal link failure (bad credentials, host key changed): every snapshot
  /// fails with this until cleared.
  HerdrTransportException? fatalFailure;

  @override
  Future<Map<String, dynamic>> request(String method, [Map<String, dynamic> params = const {}]) {
    calls.add((method, params));
    if (method == 'session.snapshot') {
      if (fatalFailure != null) return Future.error(fatalFailure!);
      if (snapshotOk) return super.request(method, params);
      return Future.error(HerdrTransportException('no ${backend.name} socket at /home/u/.herdr/default.sock'));
    }
    return super.request(method, params);
  }

  @override
  Future<Object?> hostCall(String service, String method, [Map<String, Object?> args = const {}, Duration? timeout]) {
    hostCalls.add('$service.$method');
    if (helperDown) return Future.error(const HostLinkLost('the connection dropped'));
    if (service != 'herdrctl') return Future.error(const HostException('unavailable', 'no such service'));
    if (method == 'status') {
      return Future.value({'running': muxRunning, 'socket': '/home/u/.herdr/default.sock'});
    }
    if (method == 'start') {
      starts++;
      if (startFailure != null) return Future.error(startFailure!);
      muxRunning = true;
      snapshotOk = true;
      return Future.value({'running': true, 'started': true, 'socket': '/home/u/.herdr/default.sock'});
    }
    return Future.error(const HostException('unavailable', 'no such method'));
  }
}

/// When the machine's multiplexer is killed, the machine is still reachable but
/// its socket is gone: every snapshot fails and the board would say "check it's
/// online" — a lie, and no way back. The connection probes the helper
/// (`herdrctl.status`), knows it is down, and offers Start. These tests pin that
/// behaviour: what is detected, what is not, and that Start reconnects. Both
/// backends are probed; the helper answers for whichever one the machine runs.
void main() {
  final herdrProfile = MachineProfile(id: 'm', label: 'box', host: 'h', username: 'u');

  DateTime Function() fakeNow(FakeAsync async) => async.getClock(DateTime(2026)).now;

  MachineConnection connection(_Machine t, FakeAsync async, {MachineProfile? profile}) => MachineConnection(
    profile: profile ?? herdrProfile,
    api: HerdrApi(t),
    clock: fakeNow(async),
    backoff: (_) => const Duration(seconds: 1),
    pollInterval: const Duration(hours: 1),
  );

  test('a failed refresh whose helper says the multiplexer is down sets muxDown', () {
    fakeAsync((async) {
      final t = _Machine(fakeNow(async));
      final c = connection(t, async)..start();
      async.elapse(const Duration(milliseconds: 50));

      expect(c.state, LinkState.reconnecting);
      expect(c.muxDown, isTrue, reason: 'the helper said the socket is gone');
      expect(t.hostCalls, contains('herdrctl.status'));
      c.dispose();
    });
  });

  test('the multiplexer up clears muxDown after a good refresh', () {
    fakeAsync((async) {
      final t = _Machine(fakeNow(async));
      final c = connection(t, async)..start();
      async.elapse(const Duration(milliseconds: 50));
      expect(c.muxDown, isTrue);

      // It comes back: the next refresh succeeds. The loop is asleep for the
      // back-off (1 s), so elapse past it to the retry.
      t.snapshotOk = true;
      t.muxRunning = true;
      async.elapse(const Duration(seconds: 2));

      expect(c.state, LinkState.online);
      expect(c.muxDown, isFalse);
      c.dispose();
    });
  });

  test('a helper that cannot answer leaves muxDown unknown, not down', () {
    fakeAsync((async) {
      final t = _Machine(fakeNow(async));
      // The helper link is down too: status throws, so nothing is claimed.
      t.helperDown = true;
      final c = connection(t, async)..start();
      async.elapse(const Duration(milliseconds: 50));

      expect(c.state, LinkState.reconnecting);
      expect(c.muxDown, isFalse, reason: 'cannot tell is not down: no Start on a guess');
      c.dispose();
    });
  });

  test('a rex machine is probed too, so it can be down and started', () {
    fakeAsync((async) {
      final rex = MachineProfile(id: 'r', label: 'rex box', host: 'h', username: 'u', backend: Multiplexer.rex);
      final t = _Machine(fakeNow(async), backend: Multiplexer.rex);
      final c = connection(t, async, profile: rex)..start();
      async.elapse(const Duration(milliseconds: 50));

      expect(c.muxDown, isTrue, reason: 'rex is down too, and the helper said so');
      expect(t.hostCalls, contains('herdrctl.status'));
      c.dispose();
    });
  });

  test('startMux starts the multiplexer, clears the flag and reconnects', () async {
    // Real async here: startMux awaits the host, then the loop reconnects.
    final t = _Machine(DateTime.now);
    final c = MachineConnection(
      profile: herdrProfile,
      api: HerdrApi(t),
      backoff: (_) => const Duration(milliseconds: 5),
      pollInterval: const Duration(hours: 1),
    )..start();
    addTearDown(c.dispose);

    await eventually(() => c.muxDown, reason: 'down detected');
    expect(c.state, LinkState.reconnecting);

    await c.startMux();

    expect(t.starts, 1, reason: 'the host was asked to start it once');
    expect(c.muxDown, isFalse);
    await eventually(() => c.isLive, reason: 'reconnected after it came up');
  });

  test('a failed startMux throws and leaves muxDown for the caller to show', () async {
    final t = _Machine(DateTime.now)
      ..startFailure = const HostException('failed', 'herdr did not start', retryable: true);
    final c = MachineConnection(
      profile: herdrProfile,
      api: HerdrApi(t),
      backoff: (_) => const Duration(milliseconds: 5),
      pollInterval: const Duration(hours: 1),
    )..start();
    addTearDown(c.dispose);

    await eventually(() => c.muxDown, reason: 'down detected');
    await expectLater(c.startMux(), throwsA(isA<HostException>()));
    // The flag stays: it is still down, the next probe re-confirms it.
    expect(c.muxDown, isTrue);
  });

  test('a fatal link failure after a mux-down clears the flag, so the error shows', () {
    // The link fails fatally (bad credentials, host key changed): every surface
    // shows muxDown first, so a stale "down" would put Start over the error's
    // own fix (Remove, re-pin). The flag must not outlive the failure.
    fakeAsync((async) {
      final t = _Machine(fakeNow(async));
      final c = connection(t, async)..start();
      async.elapse(const Duration(milliseconds: 50));
      expect(c.muxDown, isTrue, reason: 'down detected first');

      t.fatalFailure = const HerdrTransportException('The host key changed.', fatal: true);
      async.elapse(const Duration(seconds: 2));

      expect(c.state, LinkState.attention);
      expect(c.muxDown, isFalse, reason: 'unknown, not down: the fatal error is the truth now');
      c.dispose();
    });
  });

  test('going offline drops the claim, which this device cannot make offline', () {
    fakeAsync((async) {
      final t = _Machine(fakeNow(async));
      final c = connection(t, async)..start();
      async.elapse(const Duration(milliseconds: 50));
      expect(c.muxDown, isTrue);

      c.goOffline();

      expect(c.state, LinkState.offline);
      expect(c.muxDown, isFalse, reason: 'a reachability claim dies with the loop');
      c.dispose();
    });
  });
}
