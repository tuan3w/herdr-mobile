import 'dart:async';

import 'package:flutter/foundation.dart';

import '../host/host_link.dart' show HostException;
import '../host/host_ports.dart' show HostUnsupported;
import '../models/work_record.dart';
import '../services/herdr_transport.dart' show HerdrTransportException;
import 'machine_connection.dart';

/// What one machine's `work feed` last said.
@immutable
class MachineWork {
  const MachineWork({required this.records, required this.readAt});

  final List<WorkRecord> records;

  /// When the phone got them.
  final DateTime readAt;
}

/// The work records of every machine (`work.feed`), for the board's work
/// line, the agent screen's chips, the work sheet and the Work tab. A pane is
/// joined to the record whose worktree holds its folder ([recordFor]).
///
/// Cost: one `work.feed` per live machine every [every] (the record's PR is
/// refreshed by its own hook at most every 120 s, so faster says nothing new),
/// none while [canRead] is false (the app is in the background) and none to a
/// machine that cannot answer (no helper, an older helper, no `work` with
/// `feed`): such a machine is asked again only after it reconnects.
///
/// Honest: what was read stays with its time ([MachineWork.readAt]), so a
/// machine that went away shows its records as read N minutes ago, never as
/// live. Listeners hear only when a record or the set of machines changed.
class WorkRecords extends ChangeNotifier {
  WorkRecords({
    required this._machines,
    required this._canRead,
    this.every = const Duration(minutes: 1),
    this._clock = DateTime.now,
  });

  final Iterable<MachineConnection> Function() _machines;
  final bool Function() _canRead;
  final DateTime Function() _clock;

  /// How often a machine is read.
  final Duration every;

  final Map<String, MachineWork> _read = {};
  final Set<String> _unsupported = {};
  final Set<String> _inFlight = {};
  final Map<String, DateTime> _asked = {};
  Timer? _timer;

  /// Bumped by [refresh]: a read that began before it is read again, and its
  /// "cannot answer" does not stick (a pull during a read was lost).
  int _gen = 0;
  bool _disposed = false;

  /// What [machineId] last said, or null when it never answered.
  MachineWork? of(String machineId) => _read[machineId];

  /// The record for a pane of [machineId] in [cwd], or null.
  WorkRecord? recordFor(String machineId, String? cwd) {
    final read = _read[machineId];
    return read == null ? null : workRecordFor(read.records, cwd);
  }

  /// Reads every machine again now, one that could not answer included (its
  /// helper or `work` may have been updated): pull to refresh.
  void refresh() {
    _gen++;
    _unsupported.clear();
    _asked.clear();
    sync();
  }

  /// Reads what is due, and plans the next read. Cheap; call it whenever the
  /// fleet changed or the app came back.
  void sync() {
    if (_disposed) return;
    _timer?.cancel();
    _timer = null;
    final machines = _machines().toList();
    final ids = {for (final m in machines) m.profile.id};
    final gone = _read.keys.where((id) => !ids.contains(id)).toList();
    for (final id in gone) {
      _read.remove(id);
    }
    _asked.removeWhere((id, _) => !ids.contains(id));
    if (gone.isNotEmpty) notifyListeners();
    if (!_canRead()) return;
    final now = _clock();
    DateTime? nextDue;
    for (final m in machines) {
      final id = m.profile.id;
      if (!m.isLive) {
        // A machine that comes back may have a newer helper or `work`.
        _unsupported.remove(id);
        continue;
      }
      if (_unsupported.contains(id) || _inFlight.contains(id)) continue;
      final due = _asked[id]?.add(every);
      if (due == null || !due.isAfter(now)) {
        unawaited(_load(m));
      } else if (nextDue == null || due.isBefore(nextDue)) {
        nextDue = due;
      }
    }
    if (nextDue != null) _timer = Timer(nextDue.difference(now), sync);
  }

  Future<void> _load(MachineConnection m) async {
    final id = m.profile.id;
    final gen = _gen;
    _inFlight.add(id);
    _asked[id] = _clock();
    try {
      final records = await m.work.feed();
      if (_disposed) return;
      final before = _read[id];
      _read[id] = MachineWork(records: records, readAt: _clock());
      if (before == null || !listEquals(before.records, records)) notifyListeners();
    } on HostUnsupported {
      if (gen == _gen) {
        _unsupported.add(id);
        if (_read.remove(id) != null && !_disposed) notifyListeners();
      }
    } on HostException {
      // Kept as read; asked again in [every].
    } on HerdrTransportException {
      // The link dropped; the next sync asks again.
    } finally {
      _inFlight.remove(id);
      if (gen != _gen) _asked.remove(id);
    }
    if (!_disposed) sync();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}
