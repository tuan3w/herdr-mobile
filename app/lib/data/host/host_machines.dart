import '../services/herdr_transport.dart';
import 'host_link.dart';

// The machines a computer's herdr-core knows (`hc machine add`): the
// `machines` service of the agent helper. `docs/host-api.json` lists it and
// `rust/crates/host/src/svc/machines.rs` is the reference.

/// One machine in a herdr-core list, its target resolved by the host's ssh.
class HostMachine {
  const HostMachine({required this.name, required this.target, this.host, this.port, this.user, this.unsupported});

  factory HostMachine.fromJson(Map<String, Object?> j) => HostMachine(
    name: j['name'] as String? ?? '',
    target: j['target'] as String? ?? '',
    host: j['host'] as String?,
    port: (j['port'] as num?)?.toInt(),
    user: j['user'] as String?,
    unsupported: j['unsupported'] as String?,
  );

  final String name;

  /// What the desktop typed (`rei`, `pavan@m1`, `ssh://rei@m1:32222`).
  final String target;
  final String? host;
  final int? port;
  final String? user;

  /// Why the phone cannot reach it this way (through another machine, or the
  /// host's ssh could not resolve it); host, port and user are then null.
  final String? unsupported;
}

/// The machines this computer's herdr-core knows, asked of the agent helper.
/// Throws [HostException] (an old helper: `unknown_service`) or [HostLinkLost].
class HostMachines {
  HostMachines(this._transport);

  final HerdrTransport _transport;

  Future<List<HostMachine>> list() async {
    final answer = await _transport.hostCall('machines', 'list');
    final rows = answer is Map ? answer['machines'] : null;
    if (rows is! List) throw const HostException('bad_response', 'machines.list answered something else');
    return [
      for (final r in rows)
        if (r is Map) HostMachine.fromJson(r.cast<String, Object?>()),
    ];
  }
}
