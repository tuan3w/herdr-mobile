import '../models/machine_profile.dart' show Multiplexer;
import '../services/herdr_transport.dart';
import 'host_link.dart';
import 'host_ports.dart' show HostUnsupported;

// Is the machine's multiplexer running, and start it when it is not: the
// `herdrctl` service of the agent helper (`herdr-host serve`). Typed wrapper
// over the generic host calls; `docs/host-api.json` lists the methods and
// `rust/crates/host/src/svc/herdrctl.rs` is the reference.
//
// This is the one host feature that works *while the multiplexer is down*: the
// helper link (`serve`) is up exactly then, and bringing it back is its job.
// The `herdr` (or `rex`) mux service says it is unavailable; this service can
// answer and can start it. Which one is the machine's [Multiplexer], passed to
// every call: the host's HELLO carries no backend, so this is how it knows.

/// The state of herdr on one machine, as the helper reported it.
class HerdrState {
  const HerdrState({required this.running, required this.socket});

  /// Whether herdr's socket exists and is a socket right now.
  final bool running;

  /// The socket path the machine's session names (the one `status` looked at).
  final String socket;

  factory HerdrState.fromJson(Map<String, Object?> json) =>
      HerdrState(running: json['running'] == true, socket: json['socket'] as String? ?? '');
}

/// The result of [HerdrControl.start].
class HerdrStart {
  const HerdrStart({required this.running, required this.started, required this.socket});

  /// Whether herdr is running after the call (it is, unless the start failed).
  final bool running;

  /// Whether this call started it (false when herdr was already running).
  final bool started;

  /// The socket path the session names.
  final String socket;

  factory HerdrStart.fromJson(Map<String, Object?> json) => HerdrStart(
    running: json['running'] == true,
    started: json['started'] == true,
    socket: json['socket'] as String? ?? '',
  );
}

/// Is herdr running on this machine, and start it when it is not, asked of the
/// agent helper through the machine's transport. Every method throws
/// [HostUnsupported] when the helper is not there, [HostException] for anything
/// else the host answered, [HostLinkLost] when the connection dropped.
class HerdrControl {
  HerdrControl(this._transport, this._backend);

  final HerdrTransport _transport;

  /// Which multiplexer this machine runs ([Multiplexer]), passed to `herdrctl`
  /// so the host probes and starts the right one. The HELLO carries no backend,
  /// so this is how the host knows.
  final Multiplexer _backend;

  /// Whether the machine's multiplexer is running, and the socket path.
  Future<HerdrState> status() => _supported(() async {
    final answer = await _transport.hostCall('herdrctl', 'status', {'backend': _backend.name});
    if (answer is! Map) throw const HostException('bad_response', 'herdrctl.status answered something else');
    return HerdrState.fromJson(answer.cast<String, Object?>());
  });

  /// Starts the machine's multiplexer and waits for its socket (up to 15 s on
  /// the host). [HerdrStart.started] is false when it was already running.
  Future<HerdrStart> start() => _supported(() async {
    final answer = await _transport.hostCall('herdrctl', 'start', {
      'backend': _backend.name,
    }, const Duration(seconds: 20));
    if (answer is! Map) throw const HostException('bad_response', 'herdrctl.start answered something else');
    return HerdrStart.fromJson(answer.cast<String, Object?>());
  });
}

/// Runs [body]; a host that cannot serve (`unavailable`) becomes [HostUnsupported].
/// Any other [HostException] (and [HostLinkLost]) stays what it is.
Future<T> _supported<T>(Future<T> Function() body) async {
  try {
    return await body();
  } on HostException catch (e) {
    if (e.code == 'unavailable') throw HostUnsupported(e.message);
    rethrow;
  }
}
