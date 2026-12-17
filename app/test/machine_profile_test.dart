import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/data/models/machine_profile.dart';

void main() {
  group('what a machine runs', () {
    test('a stored machine from before rex is a herdr machine, and is written back as it was', () {
      final profile = MachineProfile.fromJson({'id': 'a', 'label': 'box', 'host': 'h', 'username': 'u'});
      expect(profile.backend, Multiplexer.herdr);
      expect(profile.toJson().containsKey('backend'), isFalse, reason: 'old rows stay readable by an older app');
    });

    test('rex survives a round trip, with its socket', () {
      const rex = MachineProfile(
        id: 'a',
        label: 'box',
        host: 'h',
        username: 'u',
        backend: Multiplexer.rex,
        socketPath: '/run/user/1000/rex/server.sock',
      );
      final back = MachineProfile.fromJson(rex.toJson());
      expect(back.backend, Multiplexer.rex);
      expect(back.socketPath, rex.socketPath);
      expect(back.copyWith(label: 'x').backend, Multiplexer.rex, reason: 'an edit keeps what the machine runs');
      expect(back.copyWith(backend: Multiplexer.herdr).backend, Multiplexer.herdr);
    });

    test('a value this app does not know is herdr, not a crash', () {
      final profile = MachineProfile.fromJson({
        'id': 'a',
        'label': 'box',
        'host': 'h',
        'username': 'u',
        'backend': 'tmux',
      });
      expect(profile.backend, Multiplexer.herdr);
    });

    test('the service and the word follow the choice', () {
      expect(Multiplexer.herdr.service, 'herdr');
      expect(Multiplexer.rex.service, 'rex');
      expect(Multiplexer.rex.label, 'rex');
      expect(Multiplexer.core.service, 'core');
      expect(Multiplexer.core.label, 'herdr-core');
      expect(Multiplexer.parse('core'), Multiplexer.core);
      expect(Multiplexer.parse('nonsense'), Multiplexer.herdr);
    });

    test('herdr-core survives a round trip, with its socket', () {
      const core = MachineProfile(
        id: 'c',
        label: 'c',
        host: 'h',
        username: 'u',
        backend: Multiplexer.core,
        socketPath: '/run/user/1000/herdr-core/default.sock',
      );
      final back = MachineProfile.fromJson(core.toJson());
      expect(back.backend, Multiplexer.core);
      expect(back.socketPath, core.socketPath);
    });
  });

  group('where a machine lives', () {
    MachineProfile at(String host, String label) => MachineProfile(id: label, label: label, host: host, username: 'u');

    test('distros of one computer share it, named by the host\'s first label', () {
      expect(at('iki', 'rei').place, 'iki › rei');
      expect(at('iki.tail1234.ts.net', 'ichi').computer, 'iki');
      expect(at('IKI', 'ubuntu').computer, at('iki', 'rei').computer);
    });

    test('a machine named after its computer is said once', () => expect(at('m1.local', 'm1').place, 'm1'));

    test('an address names no computer', () {
      expect(at('100.64.0.3', 'vps').computer, isNull);
      expect(at('fe80::1', 'box').place, 'box');
    });
  });
}
