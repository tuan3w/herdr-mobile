import 'package:flutter/foundation.dart';

import '../../../data/models/machine_profile.dart';
import '../../../data/models/pairing_payload.dart';
import '../../../data/repositories/machine_repository.dart';
import '../../../data/services/pairing.dart';

/// Pairs with a machine from a scanned or pasted code and saves it.
class PairViewModel extends ChangeNotifier {
  PairViewModel({required this._repo, Future<PairedMachine> Function(PairingPayload)? pair, DateTime Function()? now})
    : _pair = pair ?? pairInBackground,
      _now = now ?? DateTime.now;

  final MachineRepository _repo;
  final Future<PairedMachine> Function(PairingPayload) _pair;
  final DateTime Function() _now;

  bool _working = false;
  String? _error;
  bool _disposed = false;

  /// Pairing is running: the code is in use and nothing else can start.
  bool get working => _working;

  /// Why the last attempt stopped and what to do, until the next one.
  String? get error => _error;

  /// The code in [text], or null with [error] set (not ours, damaged, newer,
  /// expired). The caller shows what it describes before [pair] runs.
  PairingPayload? read(String text) {
    if (_working) return null;
    try {
      final code = PairingPayload.parse(text);
      if (code.expiredAt(_now())) {
        throw const PairingCodeException('This code has expired. Run “herdr-host pair” again for a new one.');
      }
      if (_error != null) {
        _error = null;
        notifyListeners();
      }
      return code;
    } on PairingCodeException catch (e) {
      _error = e.message;
      notifyListeners();
      return null;
    }
  }

  /// Pairs, saves the machine with its host key pinned and the new key, and
  /// returns whether it is saved.
  Future<bool> pair(PairingPayload code) async {
    if (_working) return false;
    _working = true;
    _error = null;
    notifyListeners();
    try {
      final machine = await _pair(code);
      await _repo.save(
        MachineProfile(
          id: _repo.newId(),
          label: machine.name.isEmpty ? machine.host : machine.name,
          host: machine.host,
          port: machine.port,
          username: machine.username,
          hostKeyFingerprint: machine.fingerprint,
        ),
        secrets: MachineSecrets(privateKeyPem: machine.privateKeyPem),
      );
      return true;
    } on PairingException catch (e) {
      _error = e.message;
      return false;
    } on Object catch (e) {
      // The isolate's own failures (and a keystore that refused) arrive here.
      _error = 'Pairing stopped: $e. Run “herdr-host pair” again for a new code.';
      return false;
    } finally {
      _working = false;
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
