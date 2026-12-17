/// How to prove who we are to the machine.
///
/// [none] stores no credentials: Tailscale SSH already knows the phone's
/// identity from the tailnet and, in check mode, asks for a browser approval.
enum SshAuth { key, password, none }

/// What a machine's agents run in. herdr is the default; rex replaces it on a
/// machine where agents run directly in rex blocks; herdr-core is what the
/// Herdr desktop app runs on. The host speaks the same vocabulary for all
/// (`<service>.mux`, `<service>.events`), so this picks the service and the
/// words, nothing else. Append only: the index is persisted by the machine form.
enum Multiplexer {
  herdr,
  rex,
  core;

  /// The host service name (`herdr`, `rex`, `core`).
  String get service => name;

  /// What the person calls it, in messages.
  String get label => this == core ? 'herdr-core' : name;

  /// [label] where a sentence starts.
  String get sentenceLabel => this == rex ? 'Rex' : label;

  /// Whether the host can fall back to `herdr remote-api-bridge` and herdr's
  /// session and socket words apply. Only herdr: rex and herdr-core have no
  /// bridge, one optional socket path, and do not say which session an agent
  /// runs.
  bool get hasBridge => this == herdr;

  static Multiplexer parse(Object? raw) => Multiplexer.values.asNameMap()[raw] ?? Multiplexer.herdr;
}

/// A saved remote machine running herdr, rex or herdr-core. Secrets (private key, passphrase, password)
/// are never stored here; see `SecretStore`.
class MachineProfile {
  const MachineProfile({
    required this.id,
    required this.label,
    required this.host,
    required this.username,
    this.port = 22,
    this.auth = SshAuth.key,
    this.session = 'default',
    this.socketPath,
    this.hostKeyFingerprint,
    this.enabled = true,
    this.backend = Multiplexer.herdr,
  });

  factory MachineProfile.fromJson(Map<String, dynamic> j) => MachineProfile(
    id: j['id'] as String,
    label: j['label'] as String,
    host: j['host'] as String,
    username: j['username'] as String,
    port: (j['port'] as num?)?.toInt() ?? 22,
    auth: SshAuth.values.asNameMap()[j['auth']] ?? SshAuth.key,
    session: (j['session'] as String?) ?? 'default',
    socketPath: j['socketPath'] as String?,
    hostKeyFingerprint: j['hostKeyFingerprint'] as String?,
    enabled: j['enabled'] != false,
    backend: Multiplexer.parse(j['backend']),
  );

  /// [fromJson] for a stored row that may be anything: null when [row] is not
  /// a machine this app can read (not an object, a field of another type, an
  /// id or host missing).
  static MachineProfile? tryParse(Object? row) {
    if (row is! Map) return null;
    try {
      return MachineProfile.fromJson(Map<String, dynamic>.from(row));
    } on Object {
      return null;
    }
  }

  final String id;
  final String label;
  final String host;
  final int port;
  final String username;
  final SshAuth auth;

  /// herdr session name on the remote host. Unused for rex and herdr-core.
  final String session;

  /// Optional absolute path of the multiplexer's API socket: herdr's, used only
  /// when the remote herdr lacks `remote-api-bridge` and the session is not
  /// `default`; rex's, needed only where rex is not at its default location
  /// (and always on macOS, where rex documents none); herdr-core's, needed only
  /// where it is not at its default location.
  final String? socketPath;

  /// Pinned `SHA256:<base64>` host key (trust on first use).
  final String? hostKeyFingerprint;
  final bool enabled;

  /// What the agents run in. Unknown or absent in a stored row is herdr.
  final Multiplexer backend;

  MachineProfile copyWith({
    String? label,
    String? host,
    int? port,
    String? username,
    SshAuth? auth,
    String? session,
    String? socketPath,
    bool clearSocketPath = false,
    String? hostKeyFingerprint,
    bool clearHostKey = false,
    bool? enabled,
    Multiplexer? backend,
  }) => MachineProfile(
    id: id,
    label: label ?? this.label,
    host: host ?? this.host,
    port: port ?? this.port,
    username: username ?? this.username,
    auth: auth ?? this.auth,
    session: session ?? this.session,
    socketPath: clearSocketPath ? null : socketPath ?? this.socketPath,
    hostKeyFingerprint: clearHostKey ? null : hostKeyFingerprint ?? this.hostKeyFingerprint,
    enabled: enabled ?? this.enabled,
    backend: backend ?? this.backend,
  );

  /// The computer this machine runs on, by name: [host]'s first DNS label
  /// (`iki` of `iki.tail1234.ts.net`). Null for an address (`100.64.0.3`,
  /// `::1`), which names no computer a person knows. Several machines on one
  /// computer (WSL distros on their own ports) share it.
  String? get computer {
    final h = host.trim().toLowerCase();
    if (h.isEmpty || h.contains(':') || RegExp(r'^[\d.]+$').hasMatch(h)) return null;
    return h.split('.').first;
  }

  /// Where a row's agent runs: `iki › rei`, the computer then the machine;
  /// just the machine's name when it is the computer's or the computer has
  /// no name ([computer]).
  String get place {
    final c = computer;
    return c == null || c == label.trim().toLowerCase() ? label : '$c › $label';
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'label': label,
    'host': host,
    'port': port,
    'username': username,
    'auth': auth.name,
    'session': session,
    if (socketPath != null) 'socketPath': socketPath,
    if (hostKeyFingerprint != null) 'hostKeyFingerprint': hostKeyFingerprint,
    'enabled': enabled,
    // Only when it is not the default: a stored herdr machine stays as it was.
    if (backend != Multiplexer.herdr) 'backend': backend.name,
  };
}

/// Secrets for one machine.
class MachineSecrets {
  const MachineSecrets({this.privateKeyPem, this.passphrase, this.password});

  final String? privateKeyPem;
  final String? passphrase;
  final String? password;
}
