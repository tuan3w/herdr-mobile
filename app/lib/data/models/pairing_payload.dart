import 'dart:convert';
import 'dart:typed_data';

/// Why a scanned or pasted text is not a pairing code, in words for the person.
class PairingCodeException implements Exception {
  const PairingCodeException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// What `herdr-host pair` shows as a QR (`rust/crates/host/src/pair.rs`,
/// `payload`): `herdr-pair:1:name|user|port|addresses|fingerprints|id|seed|expiry`.
///
/// It holds a one-time credential, the [seed] of a key that can do one thing on
/// the machine: add this phone's key. Never log it, never store it.
class PairingPayload {
  const PairingPayload({
    required this.name,
    required this.username,
    required this.port,
    required this.addresses,
    required this.fingerprints,
    required this.id,
    required this.seed,
    required this.expiry,
  });

  static const _prefix = 'herdr-pair:';
  static const _version = '1';

  /// What the machine calls itself.
  final String name;
  final String username;
  final int port;

  /// Where to try, best first.
  final List<String> addresses;

  /// Host keys the machine may show, as `SHA256:<base64>`.
  final List<String> fingerprints;
  final String id;
  final Uint8List seed;
  final DateTime expiry;

  bool expiredAt(DateTime now) => !now.isBefore(expiry);

  static final _word = RegExp(r'^[A-Za-z0-9._:\-]{1,253}$');
  static final _user = RegExp(r'^[^\s|,\x00-\x1f\x7f]{1,64}$');
  static final _fingerprint = RegExp(r'^[A-Za-z0-9+/]{43}$');
  static final _id = RegExp(r'^[0-9a-f]{16}$');

  /// The payload in [text] (a QR's content, or what was pasted). Throws a
  /// [PairingCodeException] for anything else, and for a code made by a newer
  /// version of the helper.
  static PairingPayload parse(String text) {
    final t = text.trim();
    if (!t.startsWith(_prefix)) {
      throw const PairingCodeException(
        'That is not a herdr pairing code. Run “herdr-host pair” on the computer and scan its QR.',
      );
    }
    final rest = t.substring(_prefix.length);
    final colon = rest.indexOf(':');
    if (colon < 0 || rest.substring(0, colon) != _version) {
      throw const PairingCodeException('This code is from a newer herdr-host. Update the app, then scan it again.');
    }
    final f = rest.substring(colon + 1).split('|');
    const broken = PairingCodeException('The pairing code is damaged. Run “herdr-host pair” again.');
    if (f.length != 8) throw broken;
    final port = int.tryParse(f[2]);
    final addresses = f[3].split(',');
    final fingerprints = f[4].split(',');
    final seed = _seed(f[6]);
    final expiry = int.tryParse(f[7]);
    if (port == null || port < 1 || port > 65535 || !_user.hasMatch(f[1])) throw broken;
    if (addresses.isEmpty || addresses.length > 4 || !addresses.every(_word.hasMatch)) throw broken;
    if (fingerprints.isEmpty || fingerprints.length > 4 || !fingerprints.every(_fingerprint.hasMatch)) throw broken;
    if (!_id.hasMatch(f[5]) || seed == null || expiry == null) throw broken;
    return PairingPayload(
      name: f[0].trim(),
      username: f[1],
      port: port,
      addresses: addresses,
      fingerprints: [for (final fp in fingerprints) 'SHA256:$fp'],
      id: f[5],
      seed: seed,
      expiry: DateTime.fromMillisecondsSinceEpoch(expiry * 1000, isUtc: true),
    );
  }

  static Uint8List? _seed(String s) {
    try {
      final bytes = base64Url.decode(base64Url.normalize(s));
      return bytes.length == 32 ? Uint8List.fromList(bytes) : null;
    } on FormatException {
      return null;
    }
  }

  /// A short form of [fingerprint] for a confirmation: enough to recognise.
  static String shortFingerprint(String fingerprint) =>
      fingerprint.length > 18 ? '${fingerprint.substring(0, 18)}…' : fingerprint;

  @override
  String toString() => 'PairingPayload($name, $username@${addresses.first})';
}
