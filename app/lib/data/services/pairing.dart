import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

import '../models/pairing_payload.dart';
import 'key_generator.dart';
import 'ssh_transport.dart' show sshAlgorithms;

/// Why one address did not lead to a pairing.
enum PairingStep {
  /// Nothing answered, or not in time.
  unreachable,

  /// Something answered with a host key that is not the one in the code.
  wrongMachine,

  /// The machine refused the code's key: used, expired, or sshd does not read
  /// the file the code was added to.
  refused,
}

class PairingConnectException implements Exception {
  const PairingConnectException(this.step, [this.detail = '']);

  final PairingStep step;
  final String detail;
}

/// A login on the machine, as pairing needs it. A narrow seam, so the logic of
/// pairing is tested without a server; [openPairingSsh] is the real one.
abstract interface class PairingSession {
  /// Runs [command] with [stdin] and returns what it printed.
  Future<String> run(String command, String stdin);

  Future<void> close();
}

/// Opens a login to [host]:[port] as [username] with [key], accepting only a
/// host key whose fingerprint [trusted] approves, and tells which one it saw
/// through [seen]. Throws a [PairingConnectException].
typedef PairingOpen = Future<PairingSession> Function(
  String host,
  int port,
  String username,
  SSHKeyPair key,
  bool Function(String fingerprint) trusted,
  void Function(String fingerprint) seen,
);

/// A machine the phone is now allowed into.
class PairedMachine {
  const PairedMachine({
    required this.name,
    required this.host,
    required this.port,
    required this.username,
    required this.fingerprint,
    required this.privateKeyPem,
  });

  final String name;
  final String host;
  final int port;
  final String username;

  /// The host key that answered, `SHA256:<base64>`: what to pin.
  final String fingerprint;
  final String privateKeyPem;
}

/// A pairing that did not happen, with what the person can do next.
class PairingException implements Exception {
  const PairingException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Pairs this phone with the machine a code describes: connects with the code's
/// throwaway key, hands over a new key made here, and logs in with that key to
/// prove it works. The private key is returned, never sent.
Future<PairedMachine> pairWith(
  PairingPayload code, {
  required PairingOpen open,
  DateTime Function() now = DateTime.now,
  Duration answerTimeout = const Duration(seconds: 20),
}) async {
  if (code.expiredAt(now())) {
    throw const PairingException('This code has expired. Run “herdr-host pair” again for a new one.');
  }
  final throwaway = KeyGenerator.fromSeed(code.seed);
  final key = KeyGenerator.generate(label: code.name);
  final phoneKey = SSHKeyPair.fromPem(key.privateKeyPem).first;
  final known = code.fingerprints.toSet();
  var wrongMachine = false;
  var refused = false;
  for (final address in code.addresses) {
    String? seen;
    PairingSession? session;
    try {
      session = await open(address, code.port, code.username, throwaway, known.contains, (f) => seen = f);
      final reply = await session.run('pair-accept', '${key.publicKeyLine}\n').timeout(answerTimeout);
      _checkReply(reply);
    } on PairingConnectException catch (e) {
      wrongMachine |= e.step == PairingStep.wrongMachine;
      refused |= e.step == PairingStep.refused;
      continue;
    } on TimeoutException {
      continue;
    } finally {
      await session?.close();
    }
    // The key is on the machine. Using it is the only proof that it works.
    PairingSession? login;
    try {
      login = await open(address, code.port, code.username, phoneKey, known.contains, (f) => seen = f);
    } on PairingConnectException {
      throw PairingException(
        'The machine took the new key but would not let it in. Check ~/.ssh permissions on $address, then pair again.',
      );
    } finally {
      await login?.close();
    }
    return PairedMachine(
      name: code.name,
      host: address,
      port: code.port,
      username: code.username,
      fingerprint: seen ?? code.fingerprints.first,
      privateKeyPem: key.privateKeyPem,
    );
  }
  if (wrongMachine) {
    throw const PairingException(
      'A machine answered, but its host key is not the one in the code, so nothing was sent. '
      'If it is the right machine, run “herdr-host pair” again; otherwise something is in the way.',
    );
  }
  if (refused) {
    throw const PairingException(
      'The machine did not accept the code. It may have been used or expired: run “herdr-host pair” again. '
      'If that happens again, sshd may read keys from another file than ~/.ssh/authorized_keys.',
    );
  }
  throw PairingException(
    'Could not reach ${code.addresses.join(' or ')}. Is this phone on the same network (or VPN) as the computer?',
  );
}

/// Throws unless [reply] is the `{"ok":true}` line `herdr-host pair-accept` prints.
void _checkReply(String reply) {
  Object? json;
  try {
    json = jsonDecode(reply.trim().split('\n').last);
  } on FormatException {
    throw const PairingException(
      'The machine did not answer like herdr-host. Its helper may have been upgraded or removed: run “herdr-host pair” again.',
    );
  }
  if (json is Map && json['ok'] == true) return;
  final why = json is Map ? json['error'] : null;
  throw PairingException(switch (why) {
    'used' => 'This code was already used. Run “herdr-host pair” again, and check ~/.ssh/authorized_keys if you did not use it.',
    'expired' => 'This code has expired. Run “herdr-host pair” again for a new one.',
    'bad_key' => 'The machine did not take this phone’s key. Update herdr-host and try again.',
    _ => 'The machine could not save the key (${json is Map ? json['detail'] ?? why : 'no reason given'}).',
  });
}

/// [pairWith] over a real SSH connection, off the UI thread: the handshake and
/// the key work are the transport's kind of work.
Future<PairedMachine> pairInBackground(PairingPayload code) => Isolate.run(() => pairWith(code, open: openPairingSsh));

/// The real login: dartssh2, with the host key checked before anything is
/// sent. It is the only place the code's key is used.
Future<PairingSession> openPairingSsh(
  String host,
  int port,
  String username,
  SSHKeyPair key,
  bool Function(String fingerprint) trusted,
  void Function(String fingerprint) seen,
) async {
  var rejected = false;
  final SSHSocket socket;
  try {
    socket = await SSHSocket.connect(host, port, timeout: const Duration(seconds: 6));
  } on Object catch (e) {
    throw PairingConnectException(PairingStep.unreachable, '$e');
  }
  final client = SSHClient(
    socket,
    username: username,
    identities: [key],
    algorithms: sshAlgorithms,
    keepAliveInterval: null,
    onVerifyHostKey: (type, fingerprint) {
      final fp = utf8.decode(fingerprint);
      seen(fp);
      if (trusted(fp)) return true;
      rejected = true;
      return false;
    },
  );
  try {
    await client.authenticated.timeout(const Duration(seconds: 10));
  } on Object catch (e) {
    client.close();
    if (rejected) throw const PairingConnectException(PairingStep.wrongMachine);
    if (e is SSHAuthError) throw const PairingConnectException(PairingStep.refused);
    throw PairingConnectException(PairingStep.unreachable, '$e');
  }
  return _SshPairingSession(client);
}

class _SshPairingSession implements PairingSession {
  _SshPairingSession(this._client);

  final SSHClient _client;

  @override
  Future<String> run(String command, String stdin) async {
    final session = await _client.execute(command);
    session.stdin.add(Uint8List.fromList(utf8.encode(stdin)));
    await session.stdin.close();
    return session.stdout.cast<List<int>>().transform(utf8.decoder).join();
  }

  @override
  Future<void> close() async => _client.close();
}
