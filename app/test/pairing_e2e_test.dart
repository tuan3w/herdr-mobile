@Tags(['timing'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/data/models/pairing_payload.dart';
import 'package:herdr_mobile/data/services/key_generator.dart';
import 'package:herdr_mobile/data/services/pairing.dart';

import 'support/keeper_harness.dart' show eventually, hostBinary;

/// Pairing against a real sshd and the real `herdr-host pair`: the helper puts
/// its throwaway line in a temp home, the app's own code reads what it printed,
/// connects, hands over a key, and logs in with it. Nothing outside the temp directory is touched:
/// sshd runs as this user on a loopback port, reads keys from the temp home,
/// and `SetEnv HOME` makes the forced command use it.
/// The code in the helper's output (it is printed dim, so not at a line's start).
final _code = RegExp(r'herdr-pair:[^\s\x1b]+');

void main() {
  final sshd = [
    '/usr/sbin/sshd',
    '/usr/bin/sshd',
    '/usr/local/sbin/sshd',
  ].where((p) => File(p).existsSync()).firstOrNull;
  final skip = sshd == null ? 'sshd is not installed here' : false;

  late Directory tmp;
  late Directory home;
  Process? server;
  late int port;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('herdr-pair-e2e');
    home = Directory('${tmp.path}/home')..createSync();
    Directory('${home.path}/.ssh').createSync();
    await Process.run('chmod', ['700', home.path, '${home.path}/.ssh']);
    final hostKey = '${tmp.path}/hostkey';
    final made = await Process.run('ssh-keygen', ['-q', '-t', 'ed25519', '-N', '', '-f', hostKey]);
    expect(made.exitCode, 0, reason: '${made.stderr}');
    final probe = await ServerSocket.bind('127.0.0.1', 0);
    port = probe.port;
    await probe.close();
    File('${tmp.path}/sshd_config').writeAsStringSync(
      'Port $port\nListenAddress 127.0.0.1\nHostKey $hostKey\nPidFile ${tmp.path}/sshd.pid\n'
      'AuthorizedKeysFile ${home.path}/.ssh/authorized_keys\nStrictModes no\nUsePAM no\n'
      'PasswordAuthentication no\nSetEnv HOME=${home.path}\n',
    );
    server = await Process.start(sshd!, ['-D', '-e', '-f', '${tmp.path}/sshd_config']);
    unawaited(server!.stderr.drain<void>());
    unawaited(server!.stdout.drain<void>());
    await eventually(() async {
      try {
        (await Socket.connect('127.0.0.1', port)).destroy();
        return true;
      } on SocketException {
        return false;
      }
    }, what: 'sshd listening');
  });

  tearDown(() async {
    server?.kill();
    await server?.exitCode;
    tmp.deleteSync(recursive: true);
  });

  File keys() => File('${home.path}/.ssh/authorized_keys');

  /// `herdr-host pair` running on the temp home, its terminal being a pipe.
  Future<({Process process, String Function() output, PairingPayload code})> startPair() async {
    final process = await Process.start(
      hostBinary().path,
      ['pair', '--port', '$port', '--host', '127.0.0.1', '--ttl', '60'],
      environment: {'HOME': home.path},
    );
    final out = StringBuffer();
    process.stderr.transform(utf8.decoder).listen(out.write);
    unawaited(process.stdout.drain<void>());
    addTearDown(process.kill);
    String? line;
    await eventually(() {
      line = _code.firstMatch(out.toString())?.group(0);
      return line != null;
    }, what: 'the pairing code');
    return (process: process, output: out.toString, code: PairingPayload.parse(line!));
  }

  test('scan: the key is added, the throwaway line goes, the code works once', () async {
    final pair = await startPair();
    expect(pair.code.addresses, ['127.0.0.1']);
    expect(keys().readAsStringSync(), contains('pair-accept ${pair.code.id}'));

    final paired = await pairWith(pair.code, open: openPairingSsh);

    expect(paired.host, '127.0.0.1');
    expect(paired.fingerprint, pair.code.fingerprints.first);
    // The line is gone and the phone's key is there: the public half of what the app keeps.
    final after = keys().readAsStringSync();
    expect(after, isNot(contains('pair-accept')));
    expect(after.trim(), KeyGenerator.readPublicKey(paired.privateKeyPem).line);
    expect(await pair.process.exitCode.timeout(const Duration(seconds: 30)), 0);
    expect(pair.output(), contains('Paired: herdr-mobile@'));

    await expectLater(pairWith(pair.code, open: openPairingSsh), throwsA(isA<PairingException>()));
    expect(keys().readAsStringSync(), after);
  }, skip: skip);

  test('a code whose host key is not the machine’s sends nothing', () async {
    final pair = await startPair();
    final text = _code.firstMatch(pair.output())!.group(0)!.split('|');
    text[4] = 'B' * 43;
    final code = PairingPayload.parse(text.join('|'));
    final before = keys().readAsStringSync();
    await expectLater(
      pairWith(code, open: openPairingSsh),
      throwsA(isA<PairingException>().having((e) => e.message, 'message', contains('host key'))),
    );
    expect(keys().readAsStringSync(), before);
  }, skip: skip);

  test('an expired code is dead on the machine too, and its line is cleaned up', () async {
    final pair = await startPair();
    final text = keys().readAsStringSync();
    // The same line with its expiry in the past, as a `pair` killed long ago leaves it.
    final stale = text.replaceFirstMapped(RegExp(r'pair-accept (\w+) \d+'), (m) => 'pair-accept ${m[1]} 1');
    keys().writeAsStringSync(stale);
    final code = PairingPayload.parse(
      (_code.firstMatch(pair.output())!.group(0)!.split('|')
            ..[7] = '${DateTime.now().millisecondsSinceEpoch ~/ 1000 + 600}')
          .join('|'),
    );
    await expectLater(
      pairWith(code, open: openPairingSsh),
      throwsA(isA<PairingException>().having((e) => e.message, 'message', contains('expired'))),
    );
    expect(keys().readAsStringSync(), isNot(contains('pair-accept')));
  }, skip: skip);
}
