import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/data/host/herdr_control.dart';
import 'package:herdr_mobile/data/host/host_link.dart';
import 'package:herdr_mobile/data/host/host_ports.dart' show HostUnsupported;
import 'package:herdr_mobile/data/models/machine_profile.dart' show Multiplexer;

import 'support/fake_transport.dart';

/// The `herdrctl` client: it answers whether the machine's multiplexer runs and
/// starts it when it does not. The one host feature that works while the
/// multiplexer is down, so its contract (what it parses, what it throws when the
/// helper cannot answer) is what a phone recovers on. The backend it asks about
/// is the machine's [Multiplexer], passed in every call.
void main() {
  group('HerdrControl.status', () {
    test('reads running and the socket from the helper', () async {
      final t = FakeTransport()
        ..onHostCall = (service, method, args) async {
          expect(service, 'herdrctl');
          expect(method, 'status');
          expect(args, {'backend': 'herdr'}, reason: 'the machine\'s backend is asked about');
          return {'running': false, 'socket': '/home/u/.herdr/default.sock'};
        };
      final state = await HerdrControl(t, Multiplexer.herdr).status();
      expect(state.running, isFalse);
      expect(state.socket, '/home/u/.herdr/default.sock');
      expect(t.hostCalls, ['herdrctl.status']);
    });

    test('a herdr-core machine is asked about as core', () async {
      final t = FakeTransport()
        ..onHostCall = (service, method, args) async {
          expect(args, {'backend': 'core'});
          return {'running': true, 'socket': '/run/user/1000/herdr-core/default.sock'};
        };
      final state = await HerdrControl(t, Multiplexer.core).status();
      expect(state.socket, '/run/user/1000/herdr-core/default.sock');
    });

    test('a rex machine is asked about as rex', () async {
      final t = FakeTransport()
        ..onHostCall = (service, method, args) async {
          expect(args, {'backend': 'rex'});
          return {'running': false, 'socket': '/run/user/1000/rex/server.sock'};
        };
      final state = await HerdrControl(t, Multiplexer.rex).status();
      expect(state.socket, '/run/user/1000/rex/server.sock');
    });

    test('a missing running reads as not running, a missing socket as empty', () async {
      final t = FakeTransport()..onHostCall = (_, _, _) async => const <String, Object?>{};
      final state = await HerdrControl(t, Multiplexer.herdr).status();
      expect(state.running, isFalse);
      expect(state.socket, '');
    });

    test('a host that cannot serve becomes HostUnsupported', () async {
      final t = FakeTransport()
        ..onHostCall = (_, _, _) async => throw const HostException('unavailable', 'no helper here');
      await expectLater(HerdrControl(t, Multiplexer.herdr).status(), throwsA(isA<HostUnsupported>()));
    });

    test('any other host failure stays what it is', () async {
      final t = FakeTransport()
        ..onHostCall = (_, _, _) async => throw const HostException('failed', 'herdr did not start', retryable: true);
      await expectLater(HerdrControl(t, Multiplexer.herdr).status(), throwsA(isA<HostException>()));
    });

    test('a link that dropped stays HostLinkLost', () async {
      final t = FakeTransport()..onHostCall = (_, _, _) async => throw const HostLinkLost('connection dropped');
      await expectLater(HerdrControl(t, Multiplexer.herdr).status(), throwsA(isA<HostLinkLost>()));
    });
  });

  group('HerdrControl.start', () {
    test('reads started and the socket from the helper', () async {
      final t = FakeTransport()
        ..onHostCall = (service, method, args) async {
          expect(service, 'herdrctl');
          expect(method, 'start');
          expect(args, {'backend': 'herdr'});
          return {'running': true, 'started': true, 'socket': '/home/u/.herdr/default.sock'};
        };
      final start = await HerdrControl(t, Multiplexer.herdr).start();
      expect(start.running, isTrue);
      expect(start.started, isTrue);
      expect(start.socket, '/home/u/.herdr/default.sock');
      expect(t.hostCalls, ['herdrctl.start']);
    });

    test('already running reads as started false', () async {
      final t = FakeTransport()
        ..onHostCall = (_, _, _) async => const {'running': true, 'started': false, 'socket': '/s'};
      final start = await HerdrControl(t, Multiplexer.herdr).start();
      expect(start.started, isFalse);
    });

    test('a host that cannot serve becomes HostUnsupported', () async {
      final t = FakeTransport()
        ..onHostCall = (_, _, _) async => throw const HostException('unavailable', 'no helper here');
      await expectLater(HerdrControl(t, Multiplexer.herdr).start(), throwsA(isA<HostUnsupported>()));
    });
  });
}
