import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../host/host_machines.dart';
import '../models/machine_profile.dart';
import 'fleet_repository.dart';
import 'machine_connection.dart';
import 'machine_repository.dart';

/// One machine a source machine's herdr-core knows, at the address the phone
/// would use.
class OfferedMachine {
  const OfferedMachine({required this.name, this.host = '', this.port = 22, this.user = '', this.reason});

  final String name;
  final String host;
  final int port;
  final String user;

  /// Why it cannot be added from here; null when it can.
  final String? reason;

  /// Identity for duplicates and declines: the same user, host and port.
  String get key => addressKey(user, host, port);

  /// `pawan@iki:2222`, the port only when it is not 22.
  String get address => '$user@$host${port == 22 ? '' : ':$port'}';
}

String addressKey(String user, String host, int port) => '$user@${host.toLowerCase()}:$port';

/// What one machine offers: the machines its herdr-core knows that this phone
/// does not have yet ([machines]), the ones the person turned down before
/// ([declined], still reachable, offered unticked) and the ones it cannot add
/// ([unavailable]).
class MachineOffer {
  const MachineOffer({
    required this.source,
    required this.machines,
    required this.unavailable,
    this.declined = const [],
  });

  final MachineProfile source;
  final List<OfferedMachine> machines;
  final List<OfferedMachine> declined;
  final List<OfferedMachine> unavailable;
}

/// Offers the machines a connected machine's herdr-core lists, so the person
/// adds them in one go instead of typing each. Asked once each time a machine
/// comes online (one helper call, nothing while it stays online). Nothing is
/// ever added without the person's tap; what they leave unticked when they add
/// is remembered and no longer ticked, but stays reachable to add later.
class MachineOffers extends ChangeNotifier {
  MachineOffers(this._machines) {
    _machines.addListener(notifyListeners);
    _loaded = _loadDeclined();
  }

  final MachineRepository _machines;
  final Map<String, List<HostMachine>> _lists = {};
  Set<String> _declined = {};
  late final Future<void> _loaded;
  final _watched = Expando<VoidCallback>();
  var _disposed = false;
  FleetRepository? _fleet;

  static const _declinedKey = 'machineOffers.declined.v1';

  /// Asks each of [fleet]'s machines for its list when it comes online.
  void watch(FleetRepository fleet) {
    _fleet = fleet;
    fleet.addListener(_watchNew);
    _watchNew();
  }

  void _watchNew() {
    for (final c in _fleet?.connections ?? const <MachineConnection>[]) {
      if (_watched[c] != null) continue;
      var wasOnline = false;
      void check() {
        final online = c.state == LinkState.online;
        if (online && !wasOnline) unawaited(_ask(c));
        wasOnline = online;
      }

      _watched[c] = check;
      c.addListener(check);
      check();
    }
  }

  Future<void> _ask(MachineConnection c) async {
    if (c.profile.auth != SshAuth.key) return; // the new machines borrow its key
    try {
      final list = await c.hostMachines.list();
      await _loaded; // else a declined machine shows ticked until the saved list loads
      if (!_disposed) heard(c.profile.id, list);
    } on Object {
      // Best effort: an old helper or a dropped link offers nothing; asked
      // again at the next connect.
    }
  }

  /// [sourceId]'s herdr-core lists [machines] (its helper said so).
  @visibleForTesting
  void heard(String sourceId, List<HostMachine> machines) {
    _lists[sourceId] = machines;
    notifyListeners();
  }

  /// The machines on offer, one entry per source with something to add. A
  /// machine two sources list is offered under the first.
  List<MachineOffer> get offers {
    final have = {for (final m in _machines.machines) addressKey(m.username, m.host, m.port)};
    final taken = {...have};
    final names = {for (final m in _machines.machines) m.label.toLowerCase()};
    final out = <MachineOffer>[];
    for (final source in _machines.machines) {
      final list = _lists[source.id];
      if (list == null || source.auth != SshAuth.key) continue;
      final add = <OfferedMachine>[];
      final skipped = <OfferedMachine>[];
      final unavailable = <OfferedMachine>[];
      for (final m in list) {
        if (m.unsupported != null || m.host == null || m.user == null || m.port == null) {
          unavailable.add(OfferedMachine(name: m.name, host: m.target, reason: m.unsupported ?? 'no address'));
          continue;
        }
        final o = OfferedMachine(name: m.name, host: _reachable(m.host!, source), port: m.port!, user: m.user!);
        // A name the phone already has is likely the same computer at another
        // address (a tailnet name, an IP): offered, but not ticked.
        final held = _declined.contains(o.key) || names.contains(m.name.toLowerCase()) || _homeOnly(o.host);
        if (taken.add(o.key)) (held ? skipped : add).add(o);
      }
      if (add.isNotEmpty || skipped.isNotEmpty) {
        out.add(MachineOffer(source: source, machines: add, declined: skipped, unavailable: unavailable));
      }
    }
    return out;
  }

  /// A private LAN address (192.168.x, 10.x, 172.16-31.x) only works on
  /// that network, and the phone is mostly away from it: offered, not ticked.
  static bool _homeOnly(String host) {
    final ip = InternetAddress.tryParse(host);
    if (ip == null || ip.type != InternetAddressType.IPv4) return false;
    final [a, b, ..._] = ip.rawAddress;
    return a == 10 || (a == 172 && b >= 16 && b <= 31) || (a == 192 && b == 168);
  }

  /// A loopback host is the source machine's own computer (a WSL distro
  /// behind its forwarded port): the phone reaches it where it reached the source.
  static String _reachable(String host, MachineProfile source) {
    // ssh -G prints an IPv6 literal in brackets ([::1]).
    final ip = InternetAddress.tryParse(host.replaceAll(RegExp(r'^\[|\]$'), ''));
    return host == 'localhost' || (ip?.isLoopback ?? false) ? source.host : host;
  }

  /// Adds [picked] from [offer] with the source's key, as herdr-core machines,
  /// and stops ticking the rest of [offer]. Returns how many were added.
  Future<int> add(MachineOffer offer, Set<String> picked) async {
    final secrets = await _machines.secretsFor(offer.source.id);
    final key = secrets.privateKeyPem;
    if (key == null) throw StateError('${offer.source.label} has no saved key');
    var added = 0;
    for (final m in [...offer.machines, ...offer.declined].where((m) => picked.contains(m.key))) {
      await _machines.save(
        MachineProfile(
          id: _machines.newId(),
          label: m.name,
          host: m.host,
          port: m.port,
          username: m.user,
          // herdr-core lists only machines it runs on.
          backend: Multiplexer.core,
        ),
        secrets: MachineSecrets(privateKeyPem: key, passphrase: secrets.passphrase),
      );
      added++;
    }
    await decline([
      for (final m in offer.machines)
        if (!picked.contains(m.key)) m.key,
    ]);
    return added;
  }

  /// Stops ticking the machines at [keys] (they stay reachable, unticked).
  Future<void> decline(Iterable<String> keys) async {
    if (keys.isEmpty) return;
    _declined = {..._declined, ...keys};
    notifyListeners();
    await (await SharedPreferences.getInstance()).setStringList(_declinedKey, _declined.toList());
  }

  Future<void> _loadDeclined() async {
    final List<String>? saved;
    try {
      saved = (await SharedPreferences.getInstance()).getStringList(_declinedKey);
    } on Object {
      return; // no store: everything is offered, which only costs a tap
    }
    if (saved == null || _disposed) return;
    _declined = {..._declined, ...saved};
    notifyListeners();
  }

  @override
  void dispose() {
    _machines.removeListener(notifyListeners);
    _fleet?.removeListener(_watchNew);
    for (final c in _fleet?.connections ?? const <MachineConnection>[]) {
      final check = _watched[c];
      if (check != null) c.removeListener(check);
    }
    _disposed = true;
    super.dispose();
  }
}
