import '../models/herdr_models.dart';
import '../models/worktrees.dart';
import 'herdr_transport.dart';
import 'remote_files.dart';

enum ReadSource {
  visible('visible'),
  recent('recent'),
  recentUnwrapped('recent_unwrapped');

  const ReadSource(this.wire);
  final String wire;
}

enum SplitDirection {
  right('right'),
  down('down');

  const SplitDirection(this.wire);
  final String wire;
}

/// This herdr is too old for the request (an unknown method, or a parameter it
/// does not know). A [HerdrApiException], so existing handlers still catch it.
class HerdrUnsupportedException extends HerdrApiException {
  const HerdrUnsupportedException(this.method) : super('unsupported', 'herdr does not support $method');

  final String method;
}

extension HerdrApiExceptionX on HerdrApiException {
  /// The workspace, tab or pane is already gone (closed on the desktop in the
  /// meantime).
  bool get isNotFound => code.endsWith('_not_found');
}

/// Typed herdr socket API over any [HerdrTransport].
class HerdrApi {
  HerdrApi(this._transport, {this.machineId = ''});

  final HerdrTransport _transport;

  /// The machine this API talks to, for keys that must not collide across
  /// machines (the disk cache). Empty when it is not a saved machine.
  final String machineId;

  /// The transport itself, for what is not a herdr request: the exec channels
  /// of agent sessions (`SshAgentHost`). Repositories only; widgets never
  /// touch it.
  HerdrTransport get transport => _transport;

  /// File access over the same connection (SFTP), for the file viewer.
  late final RemoteFiles files = RemoteFiles(_transport, machineId: machineId);

  Future<String> ping() async => (await _transport.request('ping'))['version'] as String? ?? '';

  Future<Snapshot> snapshot() async {
    final r = await _transport.request('session.snapshot');
    return Snapshot.fromJson(r['snapshot'] as Map<String, dynamic>);
  }

  Future<PaneRead> readPane(
    String paneId, {
    ReadSource source = ReadSource.recent,
    int? lines,
    bool ansi = false,
  }) async {
    final r = await _transport.request('pane.read', {
      'pane_id': paneId,
      'source': source.wire,
      'lines': ?lines,
      if (ansi) 'format': 'ansi',
      'strip_ansi': !ansi,
    });
    return PaneRead.fromJson(r['read'] as Map<String, dynamic>);
  }

  /// Types [text] into the pane without pressing enter.
  Future<void> sendText(String paneId, String text) =>
      _transport.request('pane.send_text', {'pane_id': paneId, 'text': text});

  /// Sends herdr key-combo strings, e.g. `enter`, `esc`, `ctrl+c`.
  Future<void> sendKeys(String paneId, List<String> keys) =>
      _transport.request('pane.send_keys', {'pane_id': paneId, 'keys': keys});

  /// Types [text] then presses enter.
  Future<void> sendLine(String paneId, String text) => _transport.request('pane.send_input', {
    'pane_id': paneId,
    'text': text,
    'keys': ['enter'],
  });

  /// Types [text] (as a bracketed paste when the pane asks for one), then
  /// presses [keys]; either may be empty.
  Future<void> sendInput(String paneId, String text, {List<String> keys = const []}) => _transport.request(
    'pane.send_input',
    {'pane_id': paneId, if (text.isNotEmpty) 'text': text, if (keys.isNotEmpty) 'keys': keys},
  );

  /// Types [text] into the agent in [paneId] as a message and presses enter,
  /// through `agent.prompt`: herdr refuses, checked as it types, when the
  /// agent is waiting for an answer (`agent_blocked`), not at its prompt yet
  /// or no longer the pane's program (`agent_not_ready`), or gone
  /// (`agent_not_found`), and waits 300 ms before the enter. Without that
  /// check a stale send's enter lands on a dialog and accepts its default.
  /// For a message to an agent only: an answer to a dialog uses [sendLine] or
  /// [sendInput]. A herdr that predates the method gets [sendLine].
  Future<void> prompt(String paneId, String text) async {
    try {
      await _call('agent.prompt', {'target': paneId, 'text': text});
    } on HerdrUnsupportedException {
      await sendLine(paneId, text);
    }
  }

  /// Creates a workspace (with one tab and one pane) running a login shell in
  /// [cwd]. Never focuses it unless asked: [focus] moves the desktop user's
  /// view, which a phone has no business doing.
  ///
  /// `cwd` in the result is where the shell really started: herdr quietly
  /// falls back to the home directory when the folder does not exist.
  Future<({String workspaceId, String tabId, String rootPaneId, String? cwd})> createWorkspace({
    String? cwd,
    String? label,
    bool focus = false,
    Map<String, String> env = const {},
  }) async {
    final r = await _call('workspace.create', {
      'cwd': ?cwd,
      if (label != null && label.isNotEmpty) 'label': label,
      'focus': focus,
      if (env.isNotEmpty) 'env': env,
    });
    return (
      workspaceId: _id(r, 'workspace', 'workspace_id'),
      tabId: _id(r, 'tab', 'tab_id'),
      rootPaneId: _id(r, 'root_pane', 'pane_id'),
      cwd: switch (r['root_pane']) {
        {'cwd': final String cwd} => cwd,
        _ => null,
      },
    );
  }

  /// The checkouts of the repo that [cwd] (a folder in it) or [workspaceId]
  /// belongs to, including ones herdr has not opened. Throws when the folder
  /// is not in a git repo, or on a herdr that predates worktrees
  /// ([HerdrUnsupportedException]).
  Future<List<WorktreeInfo>> listWorktrees({String? cwd, String? workspaceId}) async {
    final r = await _call('worktree.list', {'cwd': ?cwd, 'workspace_id': ?workspaceId});
    return WorktreeInfo.parseList(r['worktrees']);
  }

  /// Adds a linked worktree to the repo of [cwd] and opens a shell workspace in
  /// it (never focused: the desktop's view is not the phone's to move). With no
  /// [branch] herdr names branch and folder itself. herdr runs the owner's
  /// `worktree.created` hooks.
  Future<CreatedWorktree> createWorktree({required String cwd, String? branch}) async {
    final r = await _call('worktree.create', {
      'cwd': cwd,
      if (branch != null && branch.isNotEmpty) 'branch': branch,
      'focus': false,
    });
    final info = WorktreeInfo.tryParse(r['worktree']);
    if (info == null) {
      throw const HerdrTransportException('Unexpected response from herdr', fatal: false);
    }
    return CreatedWorktree(
      worktree: info,
      workspaceId: _id(r, 'workspace', 'workspace_id'),
      tabId: _id(r, 'tab', 'tab_id'),
      rootPaneId: _id(r, 'root_pane', 'pane_id'),
    );
  }

  /// Opens the existing checkout at [path] as a shell workspace (never
  /// focused: the desktop's view is not the phone's to move); [alreadyOpen]
  /// when herdr had it open. Removing a checkout herdr has closed needs this
  /// first: `worktree.remove` takes a workspace id only. [repoPath] is the
  /// repo's main checkout: herdr starts open (and new) worktree actions from
  /// the repo's parent workspace, refuses a linked folder
  /// (`linked_worktree_source`) and cannot find [path] without it
  /// (`worktree_not_found`), as measured on herdr 0.9.5. It also opens the
  /// main checkout's workspace when that was closed.
  Future<({String workspaceId, bool alreadyOpen})> openWorktree({
    required String repoPath,
    required String path,
  }) async {
    final r = await _call('worktree.open', {'cwd': repoPath, 'path': path, 'focus': false});
    return (workspaceId: _id(r, 'workspace', 'workspace_id'), alreadyOpen: r['already_open'] == true);
  }

  /// Removes the linked worktree open as [workspaceId]: its folder goes, its
  /// branch stays. herdr refuses a checkout with uncommitted changes. There is
  /// no `force` here on purpose: the phone never throws work away.
  Future<void> removeWorktree(String workspaceId) => _call('worktree.remove', {'workspace_id': workspaceId});

  /// Adds a tab (with one pane) to [workspaceId].
  Future<({String tabId, String rootPaneId})> createTab({
    required String workspaceId,
    String? cwd,
    String? label,
    bool focus = false,
    Map<String, String> env = const {},
  }) async {
    final r = await _call('tab.create', {
      'workspace_id': workspaceId,
      'cwd': ?cwd,
      if (label != null && label.isNotEmpty) 'label': label,
      'focus': focus,
      if (env.isNotEmpty) 'env': env,
    });
    return (tabId: _id(r, 'tab', 'tab_id'), rootPaneId: _id(r, 'root_pane', 'pane_id'));
  }

  /// Splits [targetPaneId]; returns the new pane's id.
  Future<String> splitPane({
    required String targetPaneId,
    String? workspaceId,
    SplitDirection direction = SplitDirection.right,
    String? cwd,
    bool focus = false,
  }) async {
    final r = await _call('pane.split', {
      'direction': direction.wire,
      'target_pane_id': targetPaneId,
      'workspace_id': ?workspaceId,
      'cwd': ?cwd,
      'focus': focus,
    });
    return _id(r, 'pane', 'pane_id');
  }

  Future<void> closeWorkspace(String workspaceId) => _call('workspace.close', {'workspace_id': workspaceId});

  Future<void> closeTab(String tabId) => _call('tab.close', {'tab_id': tabId});

  Future<void> closePane(String paneId) => _call('pane.close', {'pane_id': paneId});

  Future<void> renameWorkspace(String workspaceId, String label) =>
      _call('workspace.rename', {'workspace_id': workspaceId, 'label': label});

  Future<void> renameTab(String tabId, String label) => _call('tab.rename', {'tab_id': tabId, 'label': label});

  /// An empty [label] clears the pane's name (herdr takes null for that).
  Future<void> renamePane(String paneId, String label) =>
      _call('pane.rename', {'pane_id': paneId, 'label': label.isEmpty ? null : label});

  /// Agent kinds herdr can detect on this machine (`claude`, `codex`, ...).
  /// Empty when this herdr predates `server.agent_manifests`.
  Future<List<String>> agentManifests() async {
    final Map<String, dynamic> r;
    try {
      r = await _call('server.agent_manifests', const {});
    } on HerdrUnsupportedException {
      return const [];
    }
    return [
      for (final m in (r['manifests'] as List?) ?? const [])
        if (m is Map && m['agent'] is String && (m['agent'] as String).isNotEmpty) m['agent'] as String,
    ];
  }

  /// The processes in the foreground of [paneId] (`pane.process_info`). Throws
  /// [HerdrUnsupportedException] on a herdr that predates it.
  Future<List<PaneProcess>> paneProcessInfo(String paneId) async {
    final r = await _call('pane.process_info', {'pane_id': paneId});
    final info = r['process_info'];
    final rows = info is Map ? info['foreground_processes'] : null;
    return [
      if (rows is List)
        for (final row in rows) ?PaneProcess.tryParse(row),
    ];
  }

  /// Tells the machine whether the person looked at the finished turn of
  /// [paneId] (`pane.mark_seen`): herdr-core shares that between its clients.
  /// Throws [HerdrUnsupportedException] on herdr and rex.
  Future<void> markSeen(String paneId, {bool seen = true}) =>
      _call('pane.mark_seen', {'pane_id': paneId, 'seen': seen});

  /// What the machine says about itself (`server.status`), or null when it
  /// does not ([HerdrUnsupportedException]: herdr and rex).
  Future<ServerStatus?> serverStatus() async {
    try {
      return ServerStatus.fromJson(await _call('server.status', const {}));
    } on HerdrUnsupportedException {
      return null;
    }
  }

  /// Installs herdr's hook for the agent [target] (`omp`, `claude`, `codex`)
  /// on the machine and returns what herdr says about it
  /// (`integration.install`). Throws [HerdrUnsupportedException] on a herdr
  /// that predates it.
  Future<List<String>> installIntegration(String target) async {
    final r = await _call('integration.install', {'target': target});
    final details = r['details'];
    final messages = details is Map ? details['messages'] : null;
    return [
      if (messages is List)
        for (final m in messages)
          if (m is String) m,
    ];
  }

  /// [HerdrTransport.request] with "this herdr is too old for that" told
  /// apart from a bad request: herdr answers an unknown method (or a
  /// parameter it does not know) with the same `invalid_request` it uses for
  /// bad values.
  Future<Map<String, dynamic>> _call(String method, Map<String, dynamic> params) async {
    try {
      return await _transport.request(method, params);
    } on HerdrApiException catch (e) {
      if (e.code == 'invalid_request' &&
          (e.message.contains('unknown variant `$method`') || e.message.contains('unknown field'))) {
        throw HerdrUnsupportedException(method);
      }
      rethrow;
    }
  }

  static String _id(Map<String, dynamic> r, String object, String key) {
    final id = switch (r[object]) {
      final Map<String, dynamic> o => o[key],
      _ => null,
    };
    if (id is! String || id.isEmpty) {
      throw const HerdrTransportException('Unexpected response from herdr', fatal: false);
    }
    return id;
  }

  /// Subscribes to coarse change events. Any event means "re-fetch".
  ///
  /// Only parameterless types belong in [_structuralEvents]:
  /// `pane.agent_status_changed`, `pane.output_matched` and
  /// `pane.scroll_changed` require a `pane_id`, and herdr rejects the WHOLE
  /// subscription if one entry is invalid (the event channel then dies and the
  /// connection flaps). A test checks this list against the schema.
  ///
  /// With [statusPanes] null the subscription is the full one, `pane.updated`
  /// and `workspace.metadata_updated` included: a working agent causes ~10-30
  /// `pane.updated` a second, each a wake of the radio, and a metadata watcher
  /// may report every second (herdr also sends the event when a token's TTL
  /// runs out; it exists since herdr 0.7.4, one release after
  /// `layout.updated`). With a list (the background profile) both are dropped
  /// and one `pane.agent_status_changed` is asked for per pane id, so only
  /// structure and a change of status reach the phone: token text answers
  /// none of the attention questions, so it never wakes the radio. herdr
  /// answers `pane_not_found` for the WHOLE subscription if one named pane does
  /// not exist (measured on 0.9.3), so the list must be built from a snapshot
  /// that is fresh; a pane closed after the subscription started is harmless.
  Stream<Map<String, dynamic>> changes({Iterable<String>? statusPanes}) => _transport.events([
    ..._structuralEvents,
    if (statusPanes == null) ...const [
      {'type': 'pane.updated'},
      {'type': 'workspace.metadata_updated'},
    ],
    if (statusPanes != null)
      for (final id in statusPanes) {'type': 'pane.agent_status_changed', 'pane_id': id},
  ]);

  static const _structuralEvents = <Map<String, dynamic>>[
    {'type': 'workspace.created'},
    {'type': 'workspace.updated'},
    {'type': 'workspace.closed'},
    {'type': 'workspace.renamed'},
    {'type': 'tab.created'},
    {'type': 'tab.closed'},
    {'type': 'tab.renamed'},
    {'type': 'pane.created'},
    {'type': 'pane.closed'},
    {'type': 'pane.exited'},
    {'type': 'pane.agent_detected'},
    {'type': 'layout.updated'},
  ];

  /// See [HerdrTransport.reset].
  void reset() => _transport.reset();

  /// See [HerdrTransport.setBackground].
  void setBackground(bool background) => _transport.setBackground(background);

  Future<void> close() => _transport.close();
}

/// `server.status`: whether the machine's programs outlive the last login.
class ServerStatus {
  const ServerStatus({this.keepsRunningAfterLogout, this.logoutLingerUser});

  factory ServerStatus.fromJson(Map<String, dynamic> j) => ServerStatus(
    keepsRunningAfterLogout: j['keeps_running_after_logout'] is bool ? j['keeps_running_after_logout'] as bool : null,
    logoutLingerUser: j['logout_linger_user'] is String && (j['logout_linger_user'] as String).isNotEmpty
        ? j['logout_linger_user'] as String
        : null,
  );

  /// Null when the machine cannot tell.
  final bool? keepsRunningAfterLogout;

  /// The user whose programs stop at logout, for the command that fixes it.
  final String? logoutLingerUser;
}
