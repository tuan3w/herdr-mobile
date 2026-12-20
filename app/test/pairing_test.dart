import 'dart:convert';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/data/models/machine_profile.dart';
import 'package:herdr_mobile/data/models/pairing_payload.dart';
import 'package:herdr_mobile/data/repositories/machine_repository.dart';
import 'package:herdr_mobile/data/services/key_generator.dart';
import 'package:herdr_mobile/data/services/pairing.dart';
import 'package:herdr_mobile/ui/features/machines/pair_view_model.dart';

import 'support/memory_stores.dart';

final _fp = 'A' * 43;
final _seed = base64Url.encode(List.filled(32, 9)).replaceAll('=', '');
final _future = DateTime.utc(2030).millisecondsSinceEpoch ~/ 1000;

String _code({
  String name = 'box',
  String user = 'me',
  String port = '22',
  String addresses = '10.0.0.5',
  String? fps,
  String id = '0011223344556677',
  String? seed,
  Object? expiry,
}) => 'herdr-pair:1:$name|$user|$port|$addresses|${fps ?? _fp}|$id|${seed ?? _seed}|${expiry ?? _future}';

class _Session implements PairingSession {
  _Session(this.onRun);

  final String Function(String stdin) onRun;
  bool closed = false;

  @override
  Future<String> run(String command, String stdin) async => onRun(stdin);

  @override
  Future<void> close() async => closed = true;
}

/// One entry per address: what happens when it is opened with a key.
class _Net {
  final opened = <(String, SSHKeyPair)>[];
  final sent = <String>[];
  final Map<String, PairingStep> down = {};
  String reply = '{"ok":true}';
  bool phoneKeyWorks = true;

  Future<PairingSession> open(
    String host,
    int port,
    String user,
    SSHKeyPair key,
    bool Function(String) trusted,
    void Function(String) seen,
  ) async {
    opened.add((host, key));
    final step = down[host];
    if (step != null) throw PairingConnectException(step);
    final isThrowaway = key.comment == null || !(key.comment ?? '').startsWith('herdr-mobile@');
    if (!isThrowaway && !phoneKeyWorks) throw const PairingConnectException(PairingStep.refused);
    expect(trusted('SHA256:$_fp'), isTrue);
    expect(trusted('SHA256:${'B' * 43}'), isFalse, reason: 'a host key outside the code is never trusted');
    seen('SHA256:$_fp');
    return _Session((stdin) {
      sent.add(stdin);
      return reply;
    });
  }
}

void main() {
  group('the code', () {
    test('reads every field and marks the fingerprints', () {
      final c = PairingPayload.parse(_code(addresses: '100.64.0.2,192.168.1.5', port: '2222'));
      expect((c.name, c.username, c.port), ('box', 'me', 2222));
      expect(c.addresses, ['100.64.0.2', '192.168.1.5']);
      expect(c.fingerprints, ['SHA256:$_fp']);
      expect(c.seed, Uint8List.fromList(List.filled(32, 9)));
      expect(c.expiredAt(DateTime.utc(2030)), isTrue);
      expect(c.expiredAt(DateTime.utc(2029)), isFalse);
    });

    test('anything that is not a whole, current code is refused with a reason', () {
      for (final bad in [
        'https://example.com',
        '',
        _code(port: '0'),
        _code(port: '70000'),
        _code(addresses: '10.0.0.5;rm -rf /'),
        _code(addresses: 'a b'),
        _code(addresses: '1.1.1.1,2.2.2.2,3.3.3.3,4.4.4.4,5.5.5.5'),
        _code(fps: 'short'),
        _code(seed: 'AAAA'),
        _code(id: 'zz11223344556677'),
        _code(user: 'a,b'),
        _code(expiry: 'soon'),
        '${_code()}|extra',
      ]) {
        expect(() => PairingPayload.parse(bad), throwsA(isA<PairingCodeException>()), reason: bad);
      }
      expect(
        () => PairingPayload.parse(_code().replaceFirst('herdr-pair:1:', 'herdr-pair:2:')),
        throwsA(isA<PairingCodeException>().having((e) => e.message, 'message', contains('Update the app'))),
      );
    });
  });

  group('pairing', () {
    final code = PairingPayload.parse(_code(addresses: '100.64.0.2,192.168.1.5'));

    test('goes on to the next address, sends only the public key, and proves the new key', () async {
      final net = _Net()..down['100.64.0.2'] = PairingStep.unreachable;
      final paired = await pairWith(code, open: net.open, now: () => DateTime.utc(2029));
      expect(paired.host, '192.168.1.5');
      expect(paired.fingerprint, 'SHA256:$_fp');
      // What went over the wire is the public half of the key it returns.
      final line = net.sent.single.trim();
      expect(line, startsWith('ssh-ed25519 '));
      expect(line, endsWith('herdr-mobile@box'));
      expect(KeyGenerator.readPublicKey(paired.privateKeyPem).line, line);
      expect(net.sent.single, isNot(contains('PRIVATE')));
      // The last login used the new key, not the code's.
      final last = net.opened.last.$2;
      expect(KeyGenerator.publicKeyLine(last), line);
    });

    test('a different machine at every address sends nothing', () async {
      final net = _Net()
        ..down.addAll({'100.64.0.2': PairingStep.wrongMachine, '192.168.1.5': PairingStep.wrongMachine});
      await expectLater(
        pairWith(code, open: net.open, now: () => DateTime.utc(2029)),
        throwsA(isA<PairingException>().having((e) => e.message, 'message', contains('host key'))),
      );
      expect(net.sent, isEmpty);
    });

    test('a refused code says to run pair again; an unreachable one says what to check', () async {
      final refused = _Net()..down.addAll({'100.64.0.2': PairingStep.refused, '192.168.1.5': PairingStep.refused});
      await expectLater(
        pairWith(code, open: refused.open, now: () => DateTime.utc(2029)),
        throwsA(isA<PairingException>().having((e) => e.message, 'message', contains('run “herdr-host pair” again'))),
      );
      final gone = _Net()..down.addAll({'100.64.0.2': PairingStep.unreachable, '192.168.1.5': PairingStep.unreachable});
      await expectLater(
        pairWith(code, open: gone.open, now: () => DateTime.utc(2029)),
        throwsA(isA<PairingException>().having((e) => e.message, 'message', contains('same network'))),
      );
    });

    test('what the machine answers is told in words', () async {
      for (final (reply, word) in [
        ('{"ok":false,"error":"used"}', 'already used'),
        ('{"ok":false,"error":"expired"}', 'expired'),
        ('{"ok":false,"error":"bad_key"}', 'Update herdr-host'),
        ('not json', 'did not answer like herdr-host'),
      ]) {
        final net = _Net()..reply = reply;
        await expectLater(
          pairWith(code, open: net.open, now: () => DateTime.utc(2029)),
          throwsA(isA<PairingException>().having((e) => e.message, 'message', contains(word))),
          reason: reply,
        );
      }
    });

    test('an expired code opens no connection', () async {
      final net = _Net();
      await expectLater(
        pairWith(code, open: net.open, now: () => DateTime.utc(2031)),
        throwsA(isA<PairingException>()),
      );
      expect(net.opened, isEmpty);
    });

    test('a key the machine took but then refuses is reported, not saved as working', () async {
      final net = _Net()..phoneKeyWorks = false;
      await expectLater(
        pairWith(code, open: net.open, now: () => DateTime.utc(2029)),
        throwsA(isA<PairingException>().having((e) => e.message, 'message', contains('would not let it in'))),
      );
    });
  });

  group('the screen’s model', () {
    late MachineRepository repo;
    setUp(() => repo = MachineRepository(profiles: MemoryProfileStore(), secrets: MemorySecretStore()));

    PairViewModel model(Future<PairedMachine> Function(PairingPayload) pair) =>
        PairViewModel(repo: repo, pair: pair, now: () => DateTime.utc(2029));

    test('saves the machine with the host key pinned and the new key', () async {
      final vm = model(
        (c) async => const PairedMachine(
          name: 'box',
          host: '192.168.1.5',
          port: 22,
          username: 'me',
          fingerprint: 'SHA256:pinned',
          privateKeyPem: 'PEM',
        ),
      );
      final code = vm.read(_code())!;
      expect(await vm.pair(code), isTrue);
      final saved = repo.machines.single;
      expect((saved.label, saved.host, saved.username, saved.auth), ('box', '192.168.1.5', 'me', SshAuth.key));
      expect(saved.hostKeyFingerprint, 'SHA256:pinned');
      expect((await repo.secretsFor(saved.id)).privateKeyPem, 'PEM');
    });

    test('a failure saves nothing and keeps the reason; a retry starts clean', () async {
      var fail = true;
      final vm = model((c) async {
        if (fail) throw const PairingException('no luck');
        return const PairedMachine(name: '', host: 'h', port: 22, username: 'u', fingerprint: 'f', privateKeyPem: 'k');
      });
      final code = vm.read(_code())!;
      expect(await vm.pair(code), isFalse);
      expect(vm.error, 'no luck');
      expect(repo.machines, isEmpty);
      fail = false;
      expect(await vm.pair(code), isTrue);
      expect(vm.error, isNull);
      expect(repo.machines.single.label, 'h', reason: 'a machine without a name is called by its address');
    });

    test('garbage and expired codes are refused before anything is asked', () {
      final vm = model((c) async => throw StateError('never'));
      expect(vm.read('hello'), isNull);
      expect(vm.error, contains('not a herdr pairing code'));
      expect(vm.read(_code(expiry: DateTime.utc(2028).millisecondsSinceEpoch ~/ 1000)), isNull);
      expect(vm.error, contains('expired'));
      expect(vm.read(_code()), isNotNull);
      expect(vm.error, isNull);
    });
  });
}
