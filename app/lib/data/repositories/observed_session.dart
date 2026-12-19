import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show AppLifecycleState;

import 'package:flutter/foundation.dart';

import '../acp/acp_models.dart';
import '../acp/agent_host.dart' show AgentHostException;
import '../acp/auth_needed.dart';
import '../acp/past_session.dart' show ResumeTarget;
import '../acp/prompt_queue.dart';
import '../acp/background/background_work.dart';
import '../acp/session_made.dart' show MadeFold, MadeHistory;
import '../acp/session_state.dart';
import '../acp/subagents/subagent_run.dart' show SubagentLogStatus, SubagentRun, SubagentSummary;
import '../models/herdr_models.dart';
import '../models/pane_preview.dart';
import '../models/slash_command.dart';
import '../models/remote_file.dart' show RemoteFileErrorKind, RemoteFileException;
import '../observed/background_view.dart';
import '../observed/log_picture.dart';
import '../observed/observed_contracts.dart';
import '../observed/observed_kind.dart';
import '../observed/omp_ask_driver.dart' show AskDone, AskMismatch, AskSend;
import '../observed/session_log_locator.dart';
import '../services/herdr_transport.dart' show HerdrApiException, HerdrTransportException;
import '../services/disk_cache.dart';
import 'acp_agent_session.dart' show defaultRetryJitter;
import 'agent_session.dart';
import 'background_grace.dart';
import 'attach_target.dart' show AttachMode;
import 'command_source.dart' show SessionCommands;
import 'machine_connection.dart';
import 'observed_requests.dart';
import 'pane_previews.dart';
import 'prompt_detector.dart';
import 'slash_catalog.dart';
import 'terminal_prompt.dart';
import '../words/agent_names.dart';
import '../words/error_words.dart';

/// Opens the stream of an agent's session log on a machine.
typedef LogSourceFor = SessionLogSource Function(MachineConnection machine);

final _whitespace = RegExp(r'\s+');

/// Whether the text a dialog shows ([subject]) is the input of a log call
/// ([input], its arguments): the same text, or, when the dialog cut it
/// (marked `…`), the start of it. Whitespace does not count (the pane wraps
/// rows where the log has none). A dialog that shows more than the input, or
/// less without saying so, is not the call: two calls open at once must not
/// swap, and a longer command must not pass for a shorter one.
bool promptShowsInput(String subject, Object? input) {
  var shown = subject.replaceAll(_whitespace, '');
  // Codex draws a command as `$ cmd`.
  if (shown.startsWith(r'$')) shown = shown.substring(1);
  final cut = shown.endsWith('…');
  if (cut) shown = shown.substring(0, shown.length - 1);
  if (shown.isEmpty || shown.contains('…')) return false;
  final texts = input is String
      ? [input]
      : [
          if (input is Map)
            for (final v in input.values)
              if (v is String) v,
        ];
  for (final text in texts) {
    final whole = text.replaceAll(_whitespace, '');
    if (whole == shown || (cut && whole.startsWith(shown))) return true;
  }
  return false;
}

/// Whether [input] (a call's arguments) holds a patch that touches [path]: a
/// `*** Add File: a/b.txt` row whose path ends [path] or is ended by it.
bool _patchTouches(Object? input, String path) {
  final patch = input is Map ? input['patch'] : input;
  if (patch is! String) return false;
  for (final m in RegExp(r'^\*\*\* (?:Add|Update|Delete) File: (.+)$', multiLine: true).allMatches(patch)) {
    final file = m.group(1)!.trim();
    if (file.isNotEmpty && (path == file || path.endsWith('/$file') || file.endsWith('/$path'))) return true;
  }
  return false;
}

/// An agent that runs in a herdr pane, as an [AgentSessionView]: the chat
/// screen reads it like an ACP session.
///
/// **Eyes: the log.** The agent appends every message to its session log; a
/// [SessionLogSource] follows the file over the machine's SSH connection while
/// a screen holds the session ([acquire]), the [SessionLogMapper] turns each
/// line into the updates the chat reducer understands. The first batch (the
/// file's tail) is applied in small slices with a yield between them, so the
/// screen never waits on it; after a drop the follow resumes from the byte
/// offset it had reached. Retries run only while the machine is live, with
/// the back-off of an ACP session.
///
/// **Hand: the pane.** A message is `pane.send_input` (the composer path of
/// the terminal screen), Stop is `esc`, an answer to the agent's question is a
/// plan of keys sent step by step with the pane re-read in between, and an
/// approval is the keys of the reply the existing prompt detector found on the
/// screen. Nothing is assumed: an answer counts when the log shows it.
///
/// **Truth: the pane and the log, every time.** [phase], [unseenDone] and the
/// pending request are derived from herdr's status of the pane, the log's open
/// question and the pane's prompt whenever either changes; a request is never
/// kept after the pane stopped waiting for it.
///
/// **Background work.** The log lists what runs after the turn (shell jobs,
/// subagents) and whether the turn is over; herdr says whether the pane looks
/// busy. [backgroundWork] and [waitingOnBackground] are decided from both and
/// the clock in `BackgroundView.derive`; [phase] is not touched by them.
/// Stopping a job asks omp in a message ([stopBackground]); it counts as done
/// only when the log shows the job ended.
///
/// Listeners are told at most once per [notifyEvery] (and per
/// [backgroundNotifyEvery] for streaming text when the app is away and the
/// session is kept alive).
class ObservedAgentSession extends ChangeNotifier implements AgentSessionView, SessionCommands {
  ObservedAgentSession({
    required this.machine,
    required this.paneId,
    required this.kind,
    required this._source,
    required SessionLogMapper Function() mapper,
    this._previews,
    this.parent,
    this.subagentName,
    this.onUnlinked,
    this._clock = DateTime.now,
    this._backoff = defaultBackoff,
    this._jitter = defaultRetryJitter,
    this.maxAttempts = 12,
    this.linger = const Duration(seconds: 20),
    this.idleAfter = const Duration(minutes: 10),
    this.detachAfter = defaultBackgroundGrace,
    this.notifyEvery = const Duration(milliseconds: 16),
    this.backgroundNotifyEvery = const Duration(seconds: 2),
    this.sliceLines = 64,
    this.sliceBudget = const Duration(milliseconds: 6),
    this.readyAfter = const Duration(milliseconds: 2500),
    this.silenceAfter = const Duration(milliseconds: 1500),
    this.confirmWithin = const Duration(seconds: 10),
    this.blockedGrace = const Duration(seconds: 3),
    this.answerGrace = const Duration(seconds: 8),
    this.problemHold = const Duration(seconds: 12),
    this.subagentPoll = const Duration(seconds: 4),
    this.subagentActive = const Duration(seconds: 8),
    this.maxAskSteps = 100,
    this.escapePoll = const Duration(milliseconds: 150),
    this.onIdle,
  }) : assert((parent == null) == (subagentName == null), 'a subagent names its parent'),
       _parentLog = parent?.logPath,
       _newMapper = mapper,
       _mapper = mapper(),
       _log = AgentSessionState(subagentName == null ? 'pane/$paneId' : 'sub/$paneId/$subagentName') {
    _phaseSince = DateTime.now();
  }

  @override
  final MachineConnection machine;

  /// The pane the agent runs in (a subagent's is its main agent's).
  final String paneId;

  /// What kind of agent this is: how its log is found and read and what can be
  /// done from the phone.
  final ObservedKind kind;

  @override
  String get agent => kind.id;

  /// The main agent's session when this is one of its subagents.
  final ObservedAgentSession? parent;
  final String? subagentName;

  final SessionLogSource _source;
  final SessionLogMapper Function() _newMapper;
  SessionLogMapper _mapper;
  final PanePreviews? _previews;
  final Duration Function(int attempt) _backoff;
  final double Function() _jitter;

  /// Where the main agent's log was when this subagent was made: a subagent is
  /// [stale] once it is somewhere else.
  final String? _parentLog;

  /// What the cross-check of background tasks reads as "now" (tests replace
  /// it).
  final DateTime Function() _clock;

  /// Retries per outage before the session gives up ([AgentLink.failed]).
  final int maxAttempts;

  /// How long the log is followed after the last screen let go.
  final Duration linger;

  /// After this long without a screen the registry may drop the session.
  final Duration idleAfter;

  /// How long the app may stay in the background before the follow stops;
  /// asked when the app goes away.
  final BackgroundGrace detachAfter;
  final Duration notifyEvery;
  final Duration backgroundNotifyEvery;

  /// Most log lines applied before the event loop gets a turn, and the longest
  /// a slice may take.
  final int sliceLines;
  final Duration sliceBudget;

  /// A channel that stays quiet this long without failing counts as open.
  final Duration readyAfter;

  /// A working agent whose log has been quiet this long shows its live output.
  final Duration silenceAfter;

  /// How long the log may take to show an answer the pane took.
  final Duration confirmWithin;

  /// A blocked pane with no understood prompt for this long needs the terminal.
  final Duration blockedGrace;

  /// How long an answered request stays hidden while the pane catches up.
  final Duration answerGrace;

  /// How long a failure message stays.
  final Duration problemHold;

  /// How often the artifact folder is listed while the roster is open.
  final Duration subagentPoll;

  /// A subagent whose log moved this recently is running.
  final Duration subagentActive;
  final int maxAskSteps;

  /// How long the cancel of a question waits for the dialog to hand the keys
  /// over before it looks again (see [ObservedAsk.awaitsSecondEscape]).
  final Duration escapePoll;

  /// Told when no screen has held the session for [idleAfter].
  final void Function(ObservedAgentSession session)? onIdle;

  /// Told when the agent's log cannot be found and waiting will not change that
  /// (the registry then opens the pane as its terminal for a while).
  final VoidCallback? onUnlinked;

  // -- state ------------------------------------------------------------------

  AgentSessionState _log;
  AgentSessionState? _composed;
  late DateTime _phaseSince;
  AgentPhase _lastPhase = AgentPhase.idle;

  int _holds = 0;

  /// [_onMachine] is on [machine] and [parent]. Added by the first
  /// [acquire] only: a screen that comes and goes would otherwise add one more
  /// every time (a listener list grows, and each one runs a refresh per change
  /// of the machine), and [dispose] removes one.
  bool _listening = false;
  bool _disposed = false;
  bool _keepAlive = false;
  DateTime? _backgroundedAt;
  bool _graceElapsed = false;
  bool _detached = false;
  Timer? _detachTimer;
  Timer? _lingerTimer;
  Timer? _idleTimer;

  // The follow.
  int _epoch = 0;
  bool _following = false;
  String? _followedPath;
  int? _offset;
  bool _ready = false;
  AgentLink _logLink = AgentLink.connecting;
  String? _failure;
  Completer<void>? _machineWake;
  Completer<void>? _locateWake;
  String? _waiting;
  String? _locatedFor;
  bool _relocating = false;
  Timer? _retryTimer;
  StreamSubscription<LogBatch>? _sub;

  // Earlier history. The follow starts with the end of the file; "load
  // earlier" follows again with a tail 4x as wide.
  static const _defaultTail = 192 * 1024;
  static const _maxTail = 64 * 1024 * 1024;

  /// How much of the end of the file a tail read asks for; null: the host's
  /// default ([_defaultTail]).
  int? _tailBytes;

  /// Where in the file what is shown starts (0: at its start); null until a
  /// tail read said.
  int? _head;

  /// A wider tail read under way: its lines are mapped here, beside what is
  /// shown, and replace it in one step once the host has sent all of it
  /// ([LogBatch.caughtUp]). Shown in between: what was there before, so
  /// nothing flickers or jumps while the older turns arrive.
  SessionLogMapper? _wideMapper;
  AgentSessionState? _wideLog;
  int? _wideHead;

  // What the part of the log before the shown tail made (see [MadeHistory]):
  // read from the host when the person asks (`readEarlierMade`, the digest of
  // the lines, never the chat), kept per log in the disk cache, and read on
  // top of by what is shown. All of it belongs to the log named by
  // [_madeLoadedFor]: another log, or the same one starting over, drops it
  // ([_dropMade]), which also ends a read under way (its [_madeToken] no longer
  // matches).
  MadeHistory? _madeHistory;
  String? _madeLoadedFor;
  Future<void>? _madeLoad;
  Future<void>? _madeRun;
  StreamSubscription<LogBatch>? _madeSub;
  bool _madeFailed = false;
  int _madeToken = 0;

  String? _problem;
  Timer? _problemTimer;

  // Pending request.
  PendingRequest? _pending;
  String _pendingSig = '';
  PromptInfo? _pendingPrompt;
  bool _pendingFromMenu = false;
  PromptInfo? _menu;
  bool _probing = false;
  PanePreview? _probedFor;
  PendingAsk? _pendingAsk;
  bool _needsTerminal = false;
  int _attempt = 0;
  String? _suppressedSig;
  Timer? _suppressTimer;
  bool _busy = false;
  Timer? _blockedTimer;
  bool _blockedSettled = false;
  DateTime? _lastCancelAt;

  /// What the person keeps on the phone to send once the turn has ended (a hold
  /// on Send). Nothing goes into the pane from it while a turn runs.
  final _queue = PromptQueue();

  /// One queued message is being typed into the pane or waited for: the next
  /// goes only after it was taken, so two are never in flight.
  bool _dispatching = false;

  /// The person asked to stop the turn while messages waited: when it has
  /// stopped they go out together, as one message (see [_driveQueue]).
  bool _stopSendsQueue = false;

  /// Messages typed into the pane while a turn runs that the log does not show
  /// yet, oldest first: the person sees them (as [QueuedState.sent] rows) until
  /// the agent reads them. Replaced on every change.
  List<QueuedMessage> _sent = const [];
  var _nextSent = 1;
  List<QueuedMessage>? _queuedView;
  List<QueuedMessage>? _viewQueue;
  List<QueuedMessage>? _viewSent;
  final _waiters = <_Waiter>[];

  // Preview watch, live output.
  PreviewHandle? _handle;
  PanePreview? _preview;
  Timer? _silenceTimer;
  bool _silent = false;
  List<String> _liveRows = const [];

  // Subagents.
  int _rosterWatchers = 0;
  Timer? _rosterTimer;
  Map<String, SubagentState> _refined = const {};
  Timer? _activeTimer;
  bool _recentlyActive = false;

  // Notification coalescing.
  Timer? _flushTimer;
  bool _flushSlow = false;
  bool _dirty = false;
  bool _batching = false;
  Object? _lastShown;

  /// The background work last handed out: the same instance until it changes.
  BackgroundView _bg = BackgroundView.none;

  bool get _isSub => parent != null;

  // -- the view ---------------------------------------------------------------

  @override
  String get key => _isSub ? 'sub/${machine.profile.id}/$paneId/$subagentName' : 'pane/${machine.profile.id}/$paneId';

  @override
  String get agentLabel => _isSub ? 'Subagent of ${agentName(kind.id)}' : agentName(kind.id);

  Pane? get _pane => machine.paneById(paneId);

  @override
  String get cwd => _pane?.cwd ?? '';

  @override
  String get title {
    if (_isSub) return subagentName!;
    final logged = _log.title?.trim();
    if (logged != null && logged.isNotEmpty) return logged;
    final pane = _pane;
    final named = pane?.title.trim();
    if (named != null && named.isNotEmpty) return named;
    return _folderName(cwd, fallback: agentLabel);
  }

  @override
  AgentSessionState get state => _composed ??= _compose();

  AgentSessionState _compose() {
    var s = _log;
    if (phase == AgentPhase.working) s = s.withTurnStarted();
    if (_pending case final p?) s = s.withPending(p);
    return s;
  }

  @override
  DateTime? get cachedAsOf => null;

  @override
  EarlierHistory get earlier {
    final head = _head;
    if (head == null || head == 0) return EarlierHistory.none;
    if (_wideLog != null) return EarlierHistory.loading;
    return (_tailBytes ?? _defaultTail) >= _maxTail ? EarlierHistory.tooLong : EarlierHistory.available;
  }

  @override
  void loadEarlier() {
    if (earlier != EarlierHistory.available || !held || _followedPath == null) return;
    _tailBytes = math.min(_maxTail, (_tailBytes ?? _defaultTail) * 4);
    _startWide();
    _offset = null;
    _restartFollow();
    _refresh();
  }

  void _startWide() {
    _wideMapper = _newMapper();
    _wideLog = AgentSessionState(_log.sessionId);
    _wideHead = null;
  }

  /// The wider read is whole: it becomes what is shown.
  void _adoptWide() {
    _mapper = _wideMapper!;
    // What was shown keeps its keys: the list holds its place by them.
    _log = _wideLog!.withKeysOf(_log);
    _head = _wideHead ?? _head;
    _wideMapper = null;
    _wideLog = null;
    _wideHead = null;
    _composed = null;
    _syncMade();
  }

  @override
  MadeHistory? get madeHistory => (_head ?? 0) == 0 ? null : _madeHistory;

  @override
  MadeReach get madeReach {
    final head = _head;
    if (head == null || head == 0) return MadeReach.whole;
    if (_madeRun != null) return MadeReach.reading;
    final history = _madeHistory;
    if (history != null && history.upTo >= head) return MadeReach.whole;
    return _madeFailed ? MadeReach.failed : MadeReach.partial;
  }

  /// Looks the kept history of this log up, once per log, as soon as it is known
  /// that the shown part is not all of it: a long chat opens with its count
  /// right instead of after a tap.
  void _syncMade() {
    final head = _head;
    final path = _followedPath;
    if (head == null || head == 0 || path == null || _madeLoadedFor == path) return;
    _madeLoadedFor = path;
    _madeLoad = _loadMade(path, _madeToken);
  }

  Future<void> _loadMade(String path, int token) async {
    MadeHistory? kept;
    try {
      final bytes = await DiskCache.shared.get(DiskCache.madeKey(machine.profile.id, path));
      if (bytes != null) kept = MadeHistory.fromBytes(bytes);
    } on Object {
      // A cache that cannot be read is a cache with nothing in it.
      kept = null;
    }
    if (kept == null || _disposed || token != _madeToken || _madeHistory != null) return;
    _madeHistory = kept;
    _changed();
  }

  void _dropMade() {
    _madeToken++;
    unawaited(_madeSub?.cancel());
    _madeSub = null;
    _madeHistory = null;
    _madeLoadedFor = null;
    _madeLoad = null;
    _madeRun = null;
    _madeFailed = false;
  }

  /// Nobody looks at the session any more: a read of the earlier part of the log
  /// stops (the radio is a cost), keeping what is known. Opening the sheet again
  /// asks again, from where the kept history ends.
  void _cancelMadeRead() {
    if (_madeRun == null) return;
    _madeToken++;
    unawaited(_madeSub?.cancel());
    _madeSub = null;
    _madeRun = null;
    _madeFailed = false;
    _changed();
  }

  @override
  void readEarlierMade() {
    final path = _followedPath;
    final head = _head;
    if (!held || _madeRun != null || path == null || head == null || head == 0) return;
    if (madeReach != MadeReach.partial && madeReach != MadeReach.failed) return;
    _madeFailed = false;
    final token = _madeToken;
    late final Future<void> run;
    run = _readMade(path, head, token).whenComplete(() {
      if (token != _madeToken || _disposed) return;
      if (identical(_madeRun, run)) _madeRun = null;
      _changed();
    });
    _madeRun = run;
    _changed();
  }

  Future<void> _readMade(String path, int head, int token) async {
    await _madeLoad;
    if (_disposed || token != _madeToken) return;
    final seed = _madeHistory;
    if (seed != null && seed.upTo >= head) return;
    try {
      final history = await _scanEarlier(path, head, seed, token);
      if (history == null || _disposed || token != _madeToken) return;
      _madeHistory = history;
      unawaited(
        DiskCache.shared.put(DiskCache.madeKey(machine.profile.id, path), history.toBytes()).catchError((Object _) {}),
      );
    } on Object {
      // The link, or a host that cannot read the log: the rows stay what they
      // were and the sheet says so, with a way to try again.
      if (!_disposed && token == _madeToken) _madeFailed = true;
    }
  }

  /// Reads the log from where [seed] stopped (0 without one) to [head], as the
  /// host's digest, maps it with this agent's mapper and folds what it made
  /// onto [seed]. Slices its work like [_applyBatch]: the UI thread belongs to
  /// the person. Null when the log changed under it ([_madeToken]).
  Future<MadeHistory?> _scanEarlier(String path, int head, MadeHistory? seed, int token) async {
    var mapper = _newMapper();
    var log = AgentSessionState(_log.sessionId);
    var base = seed;
    var end = seed?.upTo ?? 0;
    var caughtUp = false;
    final done = Completer<void>();
    var work = Future<void>.value();
    final sub = _source
        .follow(path, from: seed?.upTo ?? 0, until: head, digest: true)
        .listen(
          (batch) {
            work = work.then((_) async {
              if (_disposed || token != _madeToken) return;
              if (batch.reset) {
                // The log is not the one the offset came from: all of it again.
                mapper = _newMapper();
                log = AgentSessionState(_log.sessionId);
                base = null;
              }
              final lines = batch.lines;
              await _inSlices(lines.length, (i) {
                for (final u in mapper.map(lines[i])) {
                  log = log.apply(u);
                }
              });
              end = batch.endOffset;
              if (batch.caughtUp) caughtUp = true;
            });
          },
          onError: (Object e, StackTrace s) {
            work = work.then((_) {
              if (!done.isCompleted) done.completeError(e, s);
            });
          },
          onDone: () {
            work = work.then((_) {
              if (!done.isCompleted) done.complete();
            });
          },
          cancelOnError: true,
        );
    _madeSub = sub;
    try {
      await done.future;
    } finally {
      if (identical(_madeSub, sub)) _madeSub = null;
      unawaited(sub.cancel());
    }
    if (_disposed || token != _madeToken) return null;
    if (!caughtUp) throw const HerdrTransportException('The connection to the log ended.');
    final fold = MadeFold(cwd: cwd, from: base);
    final items = log.items;
    await _inSlices(items.length, (i) => fold.add(items[i]));
    if (_disposed || token != _madeToken) return null;
    return fold.history(end);
  }

  /// [step] for 0 until [n], in slices of at most [sliceLines] or [sliceBudget],
  /// giving the event loop a turn between them.
  Future<void> _inSlices(int n, void Function(int i) step) async {
    final clock = Stopwatch()..start();
    var at = 0;
    while (at < n) {
      clock.reset();
      var k = 0;
      while (at < n && k < sliceLines && (k == 0 || clock.elapsed < sliceBudget)) {
        step(at++);
        k++;
      }
      if (at < n) await Future<void>.delayed(Duration.zero);
    }
  }

  @override
  AgentLink get link {
    if (_disposed) return AgentLink.ended;
    if (_isSub && parent!.link == AgentLink.ended) return AgentLink.ended;
    if (_gone || _exited) return AgentLink.ended;
    return _logLink;
  }

  /// herdr no longer lists the pane (its machine answers, so it is really
  /// gone).
  bool get _gone => machine.isLive && _pane == null;

  /// The pane is still there but nothing in it is an agent any more.
  bool get _exited => _pane != null && !_pane!.isAgent;

  /// Everything said here comes from the app's reading of the terminal.
  @override
  bool get errorFromAgent => false;

  @override
  String? get error {
    if (_problem != null) return _problem;
    if (_isSub && parent!.link == AgentLink.ended) return parent!.error;
    if (_gone) return 'This pane is gone from ${machine.profile.label}.';
    if (_exited) return '$agentLabel isn’t running in this pane any more.';
    return _failure;
  }

  /// Blocked on the person, and reachable.
  bool get _blocked => !_isSub && machine.isLive && _pane?.status == AgentStatus.blocked;

  @override
  AgentPhase get phase {
    final l = link;
    if (l == AgentLink.ended || l == AgentLink.failed) return AgentPhase.idle;
    if (_isSub) return _subWorking ? AgentPhase.working : AgentPhase.idle;
    final pane = _pane;
    if (pane == null || !machine.isLive) return AgentPhase.idle;
    if (_pending is PendingQuestion) return AgentPhase.blockedOnQuestion;
    return switch (pane.status) {
      AgentStatus.blocked =>
        _pending is PendingQuestion ? AgentPhase.blockedOnQuestion : AgentPhase.blockedOnPermission,
      AgentStatus.working => AgentPhase.working,
      _ => AgentPhase.idle,
    };
  }

  bool get _subWorking =>
      _recentlyActive || _mapper.openToolCalls.isNotEmpty || parent!._stateOf(subagentName!) == SubagentState.running;

  @override
  DateTime? get lastActivity => null;

  @override
  DateTime? get phaseSince {
    if (!_isSub) {
      final pane = _pane;
      if (pane != null) {
        final seen = machine.statusSince(paneId);
        if (seen != null) return seen;
      }
    }
    return _phaseSince;
  }

  /// What this app knows of a turn it did not start: when the pane's status
  /// turned to working.
  @override
  DateTime? get turnStartedAt => phase == AgentPhase.working ? phaseSince : null;

  @override
  Listenable? liveTextOf(String messageKey) => _log.liveTextOf(messageKey);

  @override
  bool get unseenDone => !_isSub && machine.isLive && _pane?.status == AgentStatus.done;

  @override
  void markSeen() {
    if (_isSub) return;
    machine.markReviewed(paneId);
  }

  @override
  bool unmarkSeen() => !_isSub && machine.unmarkReviewed(paneId);

  @override
  bool get isObserved => true;

  @override
  String? get terminalPaneId => paneId;

  @override
  bool get needsTerminal => _needsTerminal;

  @override
  bool get evicted => false;

  @override
  AnsweredElsewhere? get answeredElsewhere => null;

  @override
  ResumeTarget? get resumeTarget => null;

  @override
  String? get relayNote => _isSub ? 'Goes to ${parent!.title}, who relays it to $subagentName' : null;

  @override
  String? get sendBlocked {
    if (_isSub) return parent!.sendBlocked;
    return switch (_pending) {
      PendingQuestion() => 'Answer the question above first',
      PendingPermission() => 'Answer the request above first',
      _ => _blocked ? 'Needs you in the terminal' : null,
    };
  }

  // An agent in a pane has its own composer and its own queue; the phone types
  // into it. While a turn runs a message goes in at once, as typing and Enter
  // do there (omp steers it, Claude Code and Codex read it after the current
  // tool call), and a hold on Send keeps it here instead: on the phone it can
  // be seen, edited and taken back, and it goes out when the turn has ended.
  // No login flow; pictures and files go as host paths (see [attachMode]).
  @override
  SendDelivery get delivery {
    if (_isSub) return SendDelivery.now;
    if (_queue.hasWaiting) return SendDelivery.queued;
    return _turnRuns ? SendDelivery.steered : SendDelivery.now;
  }

  @override
  bool get canSteer => !_isSub;

  /// herdr says the agent works, and nothing says it only waits on a job.
  bool get _turnRuns => _paneWorking && !waitingOnBackground;

  bool get _paneWorking => !_isSub && machine.isLive && _pane?.status == AgentStatus.working;

  /// The pane can take a prompt of its own now: an agent runs in it, no turn
  /// runs and nothing asks.
  bool get _takesPrompt =>
      !_isSub && machine.isLive && _pane != null && !_exited && !_blocked && _pending == null && !_turnRuns;

  @override
  bool get acceptsImages => false;

  @override
  bool get acceptsEmbeddedContext => false;

  /// A subagent's run takes nothing; the agent's own pane takes host paths.
  @override
  AttachMode get attachMode => _isSub ? AttachMode.none : AttachMode.paths;

  @override
  List<QueuedMessage> get queued {
    if (_sent.isEmpty) return _queue.entries;
    if (!identical(_viewQueue, _queue.entries) || !identical(_viewSent, _sent)) {
      _viewQueue = _queue.entries;
      _viewSent = _sent;
      _queuedView = [..._sent, ..._queue.entries];
    }
    return _queuedView!;
  }

  QueuedMessage _addSent(List<ContentBlock> blocks) {
    final message = QueuedMessage(id: 's${_nextSent++}', blocks: blocks, at: _clock(), state: QueuedState.sent);
    _sent = [..._sent, message];
    _changed();
    return message;
  }

  void _removeSent(String id) {
    if (!_sent.any((m) => m.id == id)) return;
    _sent = [
      for (final m in _sent)
        if (m.id != id) m,
    ];
    _changed();
  }

  @override
  void editQueued(String id, String text) {
    if (_queue.edit(id, text)) _changed();
  }

  @override
  void removeQueued(String id) {
    if (_queue.remove(id)) _queueChanged();
  }

  @override
  void resumeQueue() {
    if (!_queue.release()) return;
    _changed();
    _pump();
  }

  /// The queue changed: the screen is told, and a session nobody holds is
  /// dropped for being unused only while nothing waits in it ([_armIdle]).
  void _queueChanged() {
    _changed();
    _armIdle();
  }

  /// What waits on the phone follows the pane. A Stop the person asked for
  /// sends it all at once when the turn has stopped (stopping a turn is going
  /// on with what was queued behind it, as in an ACP session); otherwise it
  /// goes one message at a time whenever the pane takes a prompt. The phone
  /// cannot tell a turn stopped in the terminal from one that finished, so
  /// both send what waits.
  void _driveQueue() {
    if (_isSub) return;
    if (_queue.isEmpty) {
      _stopSendsQueue = false;
      return;
    }
    // The agent left the pane: a shell takes the keys now, and a message
    // typed into it would run as a command.
    if (_exited) {
      if (_queue.holdAll('$agentLabel is not running in this pane any more. Resume to send it when it is.')) {
        _changed();
      }
      return;
    }
    if (_turnRuns) return;
    if (_stopSendsQueue) {
      _stopSendsQueue = false;
      if (_queue.mergeWaiting()) _changed();
    }
    _pump();
  }

  void _pump() {
    if (_disposed || _detached || _dispatching || !_takesPrompt) return;
    final next = _queue.firstWaiting;
    if (next == null) return;
    unawaited(_dispatch(next));
  }

  /// Types [next] into the pane. It is out of the queue while it goes (the
  /// person cannot edit or remove what is already being typed, and a Stop's
  /// merge does not take it) and comes back, first and held, with the reason,
  /// when the pane did not take it or the log did not show it. What waits
  /// behind it is held too, so the order is kept. The next goes only once this
  /// one has been read (the log shows it, or a turn runs): two never overlap.
  Future<void> _dispatch(QueuedMessage next) async {
    _dispatching = true;
    _queue.remove(next.id);
    _queueChanged();
    try {
      final prompt = terminalPrompt(next.blocks);
      final before = _userMessages();
      final sent = prompt != null && await _sendNow(next.blocks, prompt);
      if (_disposed) return;
      if (!sent) {
        _putBack(next, prompt == null ? terminalAttachmentRefusal : (error ?? 'The agent did not take it.'));
        return;
      }
      final taken = await _waitFor(() => _turnRuns || _userMessages() > before, confirmWithin);
      if (!taken && !_disposed && _following) {
        _putBack(next, 'It is not in the agent’s log yet. Check the terminal, then resume.');
      }
    } finally {
      _dispatching = false;
    }
    if (!_disposed) _pump();
  }

  void _putBack(QueuedMessage message, String why) {
    _queue.add(message.blocks, at: message.at, state: QueuedState.held, heldReason: why, first: true);
    _queue.holdAll('Waiting behind a message that was not sent. Resume to send them in order.');
    _queueChanged();
  }

  @override
  AuthNeeded? get authNeeded => null;

  // Subagents of an observed session are the roster ([subagents]); the
  // reducer's runs belong to ACP sessions.
  @override
  List<SubagentRun> get subagentRuns => const [];

  @override
  SubagentSummary get subagentSummary => SubagentSummary.none;

  @override
  SubagentRun? subagentRun(String id) => null;

  @override
  void watchSubagentLog(String runId, bool on) {}

  // Pictures on their way, by cache key: a second request for one joins it, so
  // a double tap never downloads twice.
  final _pictureLoads = <String, Future<Uint8List>>{};

  @override
  Future<Uint8List> loadLogPicture(LogPictureRef ref) {
    final key = ref.key;
    final running = _pictureLoads[key];
    if (running != null) return running;
    final load = _fetchPicture(ref);
    _pictureLoads[key] = load;
    // Whoever asked gets the answer or the failure; this only forgets the load.
    unawaited(
      load.then<void>((_) {}, onError: (Object _) {}).whenComplete(() {
        // A block body: `remove` returns the failed load itself, and a callback
        // that returns a future makes `whenComplete` wait for it and fail with it.
        _pictureLoads.remove(key);
      }),
    );
    return load;
  }

  /// A picture from the cache, else from the machine, then kept. Never more
  /// than [logPictureLimit]; a picture whose size is known to be over it is
  /// refused before a byte is transferred.
  Future<Uint8List> _fetchPicture(LogPictureRef ref) async {
    final store = DiskCache.shared;
    final hit = await store.get(ref.key);
    if (hit != null) return hit;
    final known = ref.bytes;
    if (known != null && known > logPictureLimit) throw LogPictureTooLarge(known);
    final path = _followedPath;
    if (path == null) throw logPictureGone;
    final Uint8List bytes;
    try {
      bytes = switch (ref) {
        KeeperPictureRef(:final start, :final hash) => await _source.blob(path, start: start, hash: hash),
        OmpPictureRef(:final sha256) => await _readOmpBlob(path, sha256),
      };
    } on AgentHostException catch (e) {
      // `fatal`: the log is not what it was; asking again cannot change that.
      throw LogPictureException(e.message, retryable: !e.fatal);
    } on HerdrTransportException catch (e) {
      throw LogPictureException(e.message, retryable: !e.fatal);
    }
    if (bytes.length > logPictureLimit) throw LogPictureTooLarge(bytes.length);
    unawaited(store.put(ref.key, bytes));
    return bytes;
  }

  /// omp keeps a picture as a plain file, `<agent dir>/blobs/<sha256>`, next to
  /// its `sessions/` folder: read over SFTP, no keeper involved. No file, or a
  /// log that is not under a `sessions/` folder, is a picture that is gone.
  Future<Uint8List> _readOmpBlob(String logPath, String sha256) async {
    final at = logPath.lastIndexOf('/sessions/');
    if (at < 0) throw logPictureGone;
    final file = '${logPath.substring(0, at)}/blobs/$sha256';
    final files = machine.api.files;
    try {
      final size = (await files.stat(file)).size;
      if (size == null || size <= 0) throw logPictureGone;
      if (size > logPictureLimit) throw LogPictureTooLarge(size);
      final bytes = await files.readAll(file, size: size, chunk: 2 * 1024 * 1024);
      // A file that shrank under the read comes back short, and would be kept
      // under its content name for good: whole, or not at all.
      if (bytes.length != size) throw const LogPictureException('The picture didn’t come through whole.');
      return bytes;
    } on RemoteFileException catch (e) {
      if (e.kind == RemoteFileErrorKind.notFound) throw logPictureGone;
      throw LogPictureException(e.message, retryable: !e.fatal);
    }
  }

  @override
  SubagentLogStatus subagentLogStatus(String runId) => SubagentLogStatus.idle;

  @override
  void retrySubagentLog(String runId) {}

  @override
  List<SubagentRun> subagentsOfToolCall(String toolCallId) => const [];

  // -- background work ----------------------------------------------------------

  /// The log's tasks checked against herdr and the clock (see
  /// [BackgroundView.derive]), memoized so that a widget can compare by
  /// identity. A subagent's own session has none: its parent's list holds the
  /// job.
  BackgroundView _background() {
    if (_isSub) return BackgroundView.none;
    final gone = link == AgentLink.ended;
    final tasks = _mapper.backgroundTasks;
    final next = BackgroundView.derive(
      // The agent is not running in the pane any more: nothing is left to
      // wake it.
      herdr: gone ? AgentStatus.idle : (machine.isLive ? _pane?.status : null),
      turnEnded: gone || _mapper.turnEnded,
      tasks: tasks,
      now: _clock(),
      wakeLabel: agentLabel,
      wakes: kind.wakesOnBackground,
      agentGone: gone,
      watchedRunning: tasks.any((t) => t.kind == BackgroundKind.agent && t.isActive)
          ? {
              for (final s in _mapper.subagents)
                if (_stateOf(s.name) == SubagentState.running) s.name,
            }
          : const {},
    );
    if (_bg.sameAs(next)) return _bg;
    return _bg = next;
  }

  @override
  BackgroundWork get backgroundWork => _background().work;

  @override
  bool get waitingOnBackground => _background().waiting;

  /// omp has no key or request that stops one job, only its model can
  /// (`write proc://<id>/kill`): the phone asks it, in a message through the
  /// same path as the composer. Never keys: nothing types into omp blind.
  @override
  Future<BackgroundStopResult> stopBackground(String id) async {
    final task = backgroundWork.running.where((t) => t.id == id).firstOrNull;
    if (task == null) return const BackgroundAlreadyDone();
    return _askToStop([task]);
  }

  @override
  Future<BackgroundStopResult> stopAllBackground({BackgroundKind? only}) async {
    final work = backgroundWork;
    final running = [
      for (final t in work.running)
        if (only == null || t.kind == only) t,
    ];
    if (running.isEmpty) return const BackgroundAlreadyDone();
    return _askToStop([
      for (final t in work.stoppable)
        if (only == null || t.kind == only) t,
    ]);
  }

  /// One message for all of [tasks]; only ids that are plain tokens are put
  /// into it (they come from a log).
  Future<BackgroundStopResult> _askToStop(List<BackgroundTask> tasks) async {
    final ids = [
      for (final t in tasks)
        if (t.stop == StopRoute.message && isSafeBackgroundId(t.id)) t.id,
    ];
    final message = kind.stopMessage?.call(ids);
    if (message == null) return const BackgroundNotStoppable();
    final failure = await _sendPrompt(message);
    if (failure != null) return BackgroundStopFailed(failure);
    return const BackgroundStopped(asked: true);
  }

  @override
  List<String>? get liveOutput => _silent ? _liveRows : null;

  @override
  List<SubagentEntry> get subagents => [
    for (final s in _mapper.subagents) SubagentEntry(info: s, state: _stateOf(s.name)),
  ];

  SubagentState _stateOf(String name) {
    final info = _mapper.subagents.where((s) => s.name == name).firstOrNull;
    if (info == null) return SubagentState.waiting;
    final logged = switch (info.status) {
      'running' => SubagentState.running,
      'completed' || 'done' || 'finished' => SubagentState.finished,
      'failed' || 'aborted' || 'cancelled' || 'error' => SubagentState.failed,
      _ => SubagentState.waiting,
    };
    final refined = _refined[name];
    if (refined == null || logged == SubagentState.failed) return logged;
    return refined;
  }

  // -- demand -----------------------------------------------------------------

  @override
  void acquire() {
    if (_disposed) return;
    _holds++;
    _lingerTimer?.cancel();
    _lingerTimer = null;
    _idleTimer?.cancel();
    _idleTimer = null;
    if (!_listening) {
      _listening = true;
      machine.addListener(_onMachine);
      parent?.addListener(_onMachine);
    }
    _ensureFollowing();
    _refresh();
  }

  /// Lets go of one hold. The last one leaves the log followed for [linger]
  /// (the session's own unless the caller says less: a press that came to
  /// nothing has not earned the usual wait) and the session kept for
  /// [idleAfter].
  @override
  void release({Duration? linger}) {
    if (_disposed || _holds == 0) return;
    if (--_holds > 0) return;
    _lingerTimer = Timer(linger ?? this.linger, _stopFollowing);
    _armIdle();
    _refresh();
  }

  /// Drops the session after [idleAfter] unused, unless messages wait in its
  /// queue: they would be lost without a word.
  void _armIdle() {
    _idleTimer?.cancel();
    _idleTimer = null;
    if (_disposed || held || !_queue.isEmpty) return;
    _idleTimer = Timer(idleAfter, () => onIdle?.call(this));
  }

  /// A screen holds the session.
  bool get held => _holds > 0;

  /// A subagent whose main agent moved on to another log (the person started
  /// or resumed a session): what it shows belongs to the old one.
  bool get stale => _isSub && parent!.logPath != _parentLog;

  /// The follow is running (tests, diagnostics).
  bool get following => _following;

  @override
  Future<void> reattach() async {
    if (_disposed || _backgroundedAt != null) return;
    _failure = null;
    _attempt = 0;
    if (held) _restartFollow();
    _refresh();
  }

  // -- the log ------------------------------------------------------------------

  /// The log being followed (the main agent's, or a subagent's), once found.
  /// A subagent is made only for a parent that has one.
  String? get logPath => _followedPath;

  /// A quiet status while the log does not exist yet (the agent writes it with
  /// the first message); null otherwise.
  String? get waiting => _waiting;

  void _ensureFollowing() {
    if (_disposed || _following || _detached || !held) return;
    if (_failure != null) return;
    _following = true;
    _locatedFor = _paneSig(_pane);
    unawaited(_follow(++_epoch));
  }

  void _restartFollow() {
    _epoch++;
    _dropStream();
    _following = false;
    _ensureFollowing();
  }

  void _stopFollowing() {
    _cancelMadeRead();
    _lingerTimer = null;
    if (!_following && _sub == null) return;
    _epoch++;
    _dropStream();
    _following = false;
    _machineWake = null;
    _retryTimer?.cancel();
    _retryTimer = null;
    _logLink = AgentLink.connecting;
    _ready = false;
    _refresh();
  }

  void _dropStream() {
    final sub = _sub;
    _sub = null;
    _releaseFirst();
    if (sub != null) unawaited(sub.cancel());
    _retryTimer?.cancel();
    _retryTimer = null;
  }

  bool _alive(int epoch) => !_disposed && epoch == _epoch;

  Future<void> _follow(int epoch) async {
    var attempt = 0;
    var locateDelay = _locateEvery;
    try {
      while (_alive(epoch)) {
        if (!machine.isLive) {
          _setLink(AgentLink.reconnecting);
          await _waitForMachine(epoch);
          continue;
        }
        Object? failure;
        try {
          final found = await _locate();
          if (!_alive(epoch)) return;
          switch (found) {
            case Unlinked(:final why):
              _fail(why);
              onUnlinked?.call();
              return;
            case NotYet(:final why):
              // The agent writes its file with the first message: wait, quietly.
              _waiting = why;
              // The pane is there and the person may type: the first prompt is
              // what makes the agent write its file. An empty chat, not a
              // connection that never comes.
              if (!_ready) {
                _ready = true;
                _failure = null;
                _setLink(AgentLink.live);
              }
              _refresh();
              await _sleepLocate(locateDelay);
              locateDelay = locateDelay * 2 > _locateMax ? _locateMax : locateDelay * 2;
              continue;
            case Located(:final path):
              locateDelay = _locateEvery;
              if (_waiting != null) {
                _waiting = null;
                _refresh();
              }
              if (_followedPath != null && _followedPath != path) {
                _resetLog();
                // Another session: it opens at its end like any other.
                _tailBytes = null;
                _head = null;
                _dropMade();
                _ready = false;
                _logLink = AgentLink.connecting;
              }
              _followedPath = path;
              if (!_ready) _setLink(AgentLink.connecting);
              final gotRecords = await _followOnce(path, epoch);
              if (!_alive(epoch)) return;
              if (gotRecords) attempt = 0;
              failure = const HerdrTransportException('The connection to the log ended.');
          }
        } on AgentHostException catch (e) {
          if (!_alive(epoch)) return;
          if (e.fatal) {
            _fail(e.message);
            return;
          }
          failure = e;
        } on HerdrTransportException catch (e) {
          if (!_alive(epoch)) return;
          if (e.fatal) {
            _fail(e.message);
            return;
          }
          failure = e;
        } on RemoteFileException catch (e) {
          if (!_alive(epoch)) return;
          if (e.fatal) {
            _fail(e.message);
            return;
          }
          failure = HerdrTransportException(e.message);
        } on Object catch (e) {
          if (!_alive(epoch)) return;
          _fail('The log couldn’t be read: $e');
          return;
        }
        if (attempt >= maxAttempts) {
          _fail('The connection to the log kept dropping: ${_words(failure)}');
          return;
        }
        _setLink(AgentLink.reconnecting);
        final delay = _backoff(attempt++);
        final spread = Duration(microseconds: (delay.inMicroseconds * _jitter()).round());
        await _sleep(_quiet && spread < backgroundNotifyEvery * 15 ? backgroundNotifyEvery * 15 : spread, epoch);
      }
    } finally {
      if (epoch == _epoch) _following = false;
    }
  }

  /// First wait between two looks for a log that does not exist yet; it doubles
  /// to [_locateMax] while it is held.
  static const _locateEvery = Duration(seconds: 5);
  static const _locateMax = Duration(seconds: 30);

  /// Where the log is now: what the agent's locator says about the pane (herdr
  /// names it, or its files do), or, for a subagent, where its kind keeps the
  /// transcript.
  Future<LogLocation> _locate() async {
    if (_isSub) {
      final parentPath = parent!.logPath;
      final subs = kind.subagents;
      if (parentPath == null || subs == null) return const Unlinked('This subagent has no transcript.');
      final name = subagentName!;
      final info = parent!._mapper.subagents.where((s) => s.name == name).firstOrNull ?? SubagentInfo(name: name);
      final path = await subs.pathOf(machine, parentPath, info);
      if (path == null || !isReadableLogPath(path)) {
        return const NotYet('This subagent hasn’t written its transcript yet.');
      }
      return Located(path);
    }
    final pane = _pane;
    if (pane == null) return const Unlinked('herdr no longer lists this pane.');
    return kind.locator.locate(machine, pane);
  }

  static String _words(Object e) => switch (e) {
    AgentHostException(:final message) => message,
    HerdrTransportException(:final message) => message,
    _ => '$e',
  };

  Future<void> _sleep(Duration d, int epoch) {
    final done = Completer<void>();
    _retryTimer = Timer(d, () {
      if (!done.isCompleted) done.complete();
    });
    return done.future;
  }

  /// Waits [d] before the next look for the log, or until something says the
  /// pane's session changed ([_nudgeLocate]).
  Future<void> _sleepLocate(Duration d) {
    final done = _locateWake = Completer<void>();
    _retryTimer = Timer(d, () {
      if (!done.isCompleted) done.complete();
    });
    return done.future;
  }

  void _nudgeLocate() {
    final wake = _locateWake;
    _locateWake = null;
    if (wake != null && !wake.isCompleted) {
      _retryTimer?.cancel();
      wake.complete();
    }
  }

  Future<void> _waitForMachine(int epoch) {
    final wake = _machineWake = Completer<void>();
    return wake.future;
  }

  /// Follows [path] until the stream ends or fails; true if it delivered a batch.
  Future<bool> _followOnce(String path, int epoch) {
    final done = Completer<bool>();
    var got = false;
    var work = Future<void>.value();
    // A wider read that starts over (the link dropped before any of it came)
    // is mapped from scratch; one that resumes goes on where it was.
    if (_offset == null && _wideLog != null) _startWide();
    final sub = _source
        .follow(path, from: _offset, tailBytes: _offset == null ? _tailBytes : null)
        .listen(
          (batch) {
            got = true;
            work = work.then((_) => _alive(epoch) ? _applyBatch(batch, epoch) : null);
          },
          onError: (Object e, StackTrace s) {
            work = work.then((_) {
              if (!done.isCompleted) done.completeError(e, s);
            });
          },
          onDone: () {
            work = work.then((_) {
              if (!done.isCompleted) done.complete(got);
            });
          },
          cancelOnError: true,
        );
    _sub = sub;
    // The helper says `caught up` after its first read to the end, which is how
    // an empty log or a resume at its end becomes live. This is the fallback for
    // a channel that stays quiet without failing: live once it has been quiet a
    // moment.
    final ready = Timer(readyAfter, () {
      if (!_alive(epoch) || _ready) return;
      _releaseFirst();
      _ready = true;
      _failure = null;
      _setLink(AgentLink.live);
    });
    return done.future.whenComplete(() {
      ready.cancel();
      if (!identical(_sub, sub)) return;
      _sub = null;
      _releaseFirst();
    });
  }

  /// The first read of a log has come in whole or in part and is not yet
  /// shown ([_applyBatch] holds it until the helper says it caught up).
  bool _heldFirst = false;

  /// Lets what the first read has made so far be shown: the read ended
  /// without its end, or the stream was dropped.
  void _releaseFirst() {
    if (!_heldFirst) return;
    _heldFirst = false;
    _batching = false;
  }

  Future<void> _applyBatch(LogBatch batch, int epoch) async {
    final wide = _wideLog != null;
    if (batch.reset) wide ? _startWide() : _resetLog();
    if (batch.head case final head?) wide ? _wideHead = head : _head = head;
    if (!wide && batch.head != null) _syncMade();
    final lines = batch.lines;
    final big = lines.length > sliceLines || !_ready;
    if (big) _batching = true;
    final clock = Stopwatch()..start();
    var at = 0;
    while (at < lines.length) {
      if (!_alive(epoch)) {
        _batching = false;
        return;
      }
      clock.reset();
      var n = 0;
      while (at < lines.length && n < sliceLines && (n == 0 || clock.elapsed < sliceBudget)) {
        _applyLine(lines[at++]);
        n++;
      }
      if (at < lines.length) await Future<void>.delayed(Duration.zero);
    }
    _offset = batch.endOffset;
    // The tail of a log comes in several batches. Shown as they come the
    // transcript would grow in steps while the person watches; it is made
    // whole in the background and shown in one swap once the helper says it
    // reached the end of the file (the quiet fallback of [_followOnce] and a
    // stream that ends show what there is).
    if (!_ready && !wide && !batch.caughtUp) {
      _heldFirst = true;
      return;
    }
    _heldFirst = false;
    _batching = false;
    final first = !_ready;
    if (first) _toldSinceFirstBatch = false;
    _ready = true;
    _failure = null;
    // Also after a drop: the first batch of the new channel ends the outage.
    _setLink(AgentLink.live);
    if (wide) {
      // The older turns are not shown until all of them are there.
      if (!batch.caughtUp || _wideLog == null) {
        _wake();
        return;
      }
      _adoptWide();
    }
    _composed = null;
    if (lines.isNotEmpty || wide) _onLogEntries();
    _refresh(urgent: first || batch.reset || big || wide);
    _wake();
  }

  void _applyLine(String line) {
    final mapper = _wideMapper;
    if (mapper != null) {
      var log = _wideLog!;
      for (final u in mapper.map(line)) {
        log = log.apply(u);
      }
      _wideLog = log;
      return;
    }
    for (final u in _mapper.map(line)) {
      _log = _log.apply(u);
    }
  }

  void _resetLog() {
    _mapper.reset();
    // The log starts over: what was kept of the old one is wrong for the new, and
    // the cache is keyed by the path alone.
    final path = _followedPath;
    if (path != null && _madeLoadedFor != null) {
      unawaited(
        DiskCache.shared
            .put(DiskCache.madeKey(machine.profile.id, path), const MadeHistory(assets: [], span: 0, upTo: 0).toBytes())
            .catchError((Object _) {}),
      );
    }
    _dropMade();
    _log = AgentSessionState(_log.sessionId);
    _wideMapper = null;
    _wideLog = null;
    _wideHead = null;
    _composed = null;
    _offset = null;
    _pendingAsk = null;
    _refined = const {};
  }

  void _setLink(AgentLink link) {
    if (_logLink == link) return;
    _logLink = link;
    _refresh();
  }

  void _fail(String message) {
    _failure = message;
    _logLink = AgentLink.failed;
    _following = false;
    _ready = false;
    _dropStream();
    _refresh();
  }

  /// A log entry arrived: the live output (a stand-in for it) goes, activity
  /// of a subagent is noted.
  void _onLogEntries() {
    _silenceTimer?.cancel();
    _silenceTimer = null;
    if (_silent) {
      _silent = false;
      _liveRows = const [];
    }
    if (_isSub) {
      _recentlyActive = true;
      _activeTimer?.cancel();
      _activeTimer = Timer(subagentActive, () {
        _activeTimer = null;
        _recentlyActive = false;
        _refresh();
      });
    }
  }

  // -- deriving everything from the pane and the log -----------------------------

  void _onMachine() {
    if (_disposed) return;
    if (machine.isLive) _wake();
    // The pane runs another session (a new or resumed one), or the agent has
    // got a session herdr reports: look for the log again.
    if (held && !_isSub) {
      final seen = _paneSig(_pane);
      if (seen != _locatedFor) {
        _locatedFor = seen;
        _nudgeLocate();
        unawaited(_relocate());
      }
    }
    _refresh();
  }

  /// What of the pane says which session runs in it: its session reference, or,
  /// for an agent that reports none, its status (a turn ends: the agent's own
  /// files may say more now).
  String _paneSig(Pane? pane) {
    final session = pane?.session;
    final ref = session == null ? 'none' : '${session.kind}:${session.value}';
    // The session herdr reports can be an old one (the hook fires on start only);
    // a Claude pane is looked at again when a turn starts or ends, not on every
    // change of its status.
    final turn = kind.id == 'claude' ? '|${pane?.status == AgentStatus.idle || pane?.status == AgentStatus.done}' : '';
    return session == null && kind.id != 'claude' ? 'none:${pane?.status.name}' : '$ref$turn';
  }

  /// Looks for the log once more while it is followed or has failed: when it is
  /// another file now, follows that one.
  Future<void> _relocate() async {
    if (_relocating || _disposed || _isSub) return;
    final pane = _pane;
    if (pane == null) return;
    _relocating = true;
    try {
      final found = await kind.locator.locate(machine, pane);
      if (_disposed || !held) return;
      if (found is NotYet && _following && _followedPath != null) {
        // The pane runs a session that has no file yet: what is shown is the
        // old one. Start over; the follow waits for the new file.
        _resetLog();
        _followedPath = null;
        _ready = false;
        _restartFollow();
        return;
      }
      if (found is! Located || found.path == _followedPath) return;
      if (_failure != null) {
        _failure = null;
        _attempt = 0;
        _ensureFollowing();
      } else if (_following && _followedPath != null) {
        _restartFollow();
      }
    } on Object {
      // The next change of the pane looks again.
    } finally {
      _relocating = false;
    }
    _refresh();
    // The pane moved on again while this look was in flight.
    if (held && !_disposed && _paneSig(_pane) != _locatedFor) {
      _locatedFor = _paneSig(_pane);
      _nudgeLocate();
      unawaited(_relocate());
    }
  }

  void _wake() {
    final wake = _machineWake;
    _machineWake = null;
    if (wake != null && !wake.isCompleted) wake.complete();
    for (final w in List.of(_waiters)) {
      if (w.test()) {
        _waiters.remove(w);
        w.done.complete(true);
      }
    }
  }

  /// Recomputes what the screen shows from the pane, the log and the prompt,
  /// and tells the listeners when any of it changed.
  void _refresh({bool urgent = true}) {
    if (_disposed) return;
    _syncPending();
    _syncWatch();
    _syncSilence();
    final phase = this.phase;
    if (phase != _lastPhase) {
      _lastPhase = phase;
      _phaseSince = DateTime.now();
    }
    _driveQueue();
    _composed = null;
    final background = _background();
    final shown = (
      link,
      phase,
      unseenDone,
      _pending,
      _needsTerminal,
      title,
      '$error|$sendBlocked|${earlier.name}',
      cwd,
      _silent ? _liveRows : null,
      _log,
      _mapper.subagents.length,
      _refined,
      background.work,
      background.waiting,
    );
    if (_lastShown != null && _recordsEqual(_lastShown!, shown)) return;
    _lastShown = shown;
    _changed(urgent: urgent);
  }

  static bool _recordsEqual(Object a, Object b) {
    final x =
        a
            as (
              AgentLink,
              AgentPhase,
              bool,
              PendingRequest?,
              bool,
              String,
              String?,
              String,
              List<String>?,
              AgentSessionState,
              int,
              Map<String, SubagentState>,
              BackgroundWork,
              bool,
            );
    final y =
        b
            as (
              AgentLink,
              AgentPhase,
              bool,
              PendingRequest?,
              bool,
              String,
              String?,
              String,
              List<String>?,
              AgentSessionState,
              int,
              Map<String, SubagentState>,
              BackgroundWork,
              bool,
            );
    return x.$1 == y.$1 &&
        x.$2 == y.$2 &&
        x.$3 == y.$3 &&
        identical(x.$4, y.$4) &&
        x.$5 == y.$5 &&
        x.$6 == y.$6 &&
        x.$7 == y.$7 &&
        x.$8 == y.$8 &&
        listEquals(x.$9, y.$9) &&
        identical(x.$10, y.$10) &&
        x.$11 == y.$11 &&
        mapEquals(x.$12, y.$12) &&
        identical(x.$13, y.$13) &&
        x.$14 == y.$14;
  }

  /// The request the pane waits on, or none.
  void _syncPending() {
    if (_isSub) return;
    PendingRequest? next;
    String sig = '';
    PromptInfo? prompt;
    PendingAsk? ask;
    var needsTerminal = false;
    // The log's open question is enough: herdr marks the dialog blocked only
    // when its omp extension is installed. Answers are checked against the
    // screen before a key is sent.
    final asking = kind.ask == null ? null : _mapper.pendingAsk;
    if (asking != null && machine.isLive && (_pane?.isAgent ?? false)) {
      ask = asking;
      sig = 'ask:${askSignature(asking)}';
    } else if (_blocked) {
      final understood = _preview?.prompt ?? _menu;
      if (kind.menuPrompt != null &&
          _preview != null &&
          _preview!.prompt == null &&
          !_probing &&
          !identical(_probedFor, _preview)) {
        unawaited(_probe(_preview!));
      }
      if (understood != null) {
        prompt = understood;
        sig = 'prompt:${promptSignature(understood)}';
      } else {
        needsTerminal = _blockedSettled;
      }
    }
    if (sig.isNotEmpty && sig == _suppressedSig) {
      next = null;
    } else if (sig.isNotEmpty) {
      // The call the dialog is about is part of what the card says (its
      // title, plan, diffs): a card made before the log has the call is made
      // again when it does.
      final call = prompt == null ? null : _callAsking(prompt);
      // omp's plan review (a menu of the agent's own) is about the plan its log
      // says was submitted: the card shows the text, once the log has it.
      final plan = prompt == null || _preview?.prompt != null ? null : _mapper.proposedPlan?.markdown;
      final full = '$sig\u0003$_attempt\u0003${call?.toolCallId ?? ''}\u0003${plan?.hashCode ?? ''}';
      if (full == _pendingSig && _pending != null) {
        next = _pending;
      } else {
        _pendingSig = full;
        if (ask != null) {
          // A refused answer re-issues the request under a new id; the form
          // the person filled in is the same question (the draft key).
          next = PendingQuestion(
            'ask:${ask.toolCallId}:$_attempt',
            askRequest(ask, sessionId: paneId, agentLabel: agentLabel),
            draftKey: sig,
          );
        } else {
          next = PendingPermission(
            // The plan is part of the id: the card builds what it shows once per id.
            'prompt:${promptSignature(prompt!).hashCode}:$_attempt:${call?.toolCallId ?? ''}:${plan?.hashCode ?? ''}',
            promptRequest(prompt, paneId: paneId, call: call, plan: plan),
          );
        }
      }
    }
    if (sig != _suppressedSig && _suppressedSig != null) {
      // The pane moved on from what was answered.
      _suppressedSig = null;
      _suppressTimer?.cancel();
      _suppressTimer = null;
    }
    if (next == null) _pendingSig = '';
    _pending = next;
    _pendingPrompt = next is PendingPermission ? prompt : null;
    _pendingFromMenu = _pendingPrompt != null && _preview?.prompt == null;
    if (!_blocked) {
      _menu = null;
      _probedFor = null;
    }
    _pendingAsk = next is PendingQuestion ? ask : null;
    _needsTerminal = needsTerminal;
    // Blocked but not understood: give the preview a moment before saying so.
    if (_blocked && next == null && sig.isEmpty && !_blockedSettled) {
      _blockedTimer ??= Timer(blockedGrace, () {
        _blockedTimer = null;
        _blockedSettled = true;
        _refresh();
      });
    } else if (!_blocked || next != null || sig.isNotEmpty) {
      _blockedTimer?.cancel();
      _blockedTimer = null;
      _blockedSettled = false;
    }
  }

  /// The tool call the pane asks about, or none. The log's open calls are
  /// candidates, but the screen is the truth: a call is taken only when its
  /// input is what the dialog shows ([promptShowsInput]); with two calls open
  /// the latest one is NOT assumed (the keys approve what the screen asks, and
  /// the card must show the same). A dialog that shows nothing to compare
  /// (a numbered menu, a plan review) takes the log's call only when exactly
  /// one is open.
  ToolCall? _callAsking(PromptInfo prompt) {
    final open = <ToolCall>[];
    for (final id in _mapper.openToolCalls) {
      final call = _log.toolCall(id);
      if (call != null && !call.status.isFinished) open.add(call);
    }
    if (prompt.subject.trim().isEmpty) return open.length == 1 ? open.single : null;
    // A dialog about a patch names only where it goes.
    final destination = RegExp(r'^\s*Destination:\s*(.+?)\s*$', multiLine: true).firstMatch(prompt.subject)?.group(1);
    if (destination != null) {
      final hits = [
        for (final call in open)
          if (_patchTouches(call.rawInput, destination)) call,
      ];
      return hits.length == 1 ? hits.single : null;
    }
    // Two calls that look like what the dialog shows (a cut command with the
    // same start) are not told apart: the card then shows the screen's own text.
    final hits = [
      for (final call in open)
        if (promptShowsInput(prompt.subject, call.rawInput)) call,
    ];
    return hits.length == 1 ? hits.single : null;
  }

  // -- preview and live output -----------------------------------------------------

  bool get _quiet => _keepAlive && _backgroundedAt != null;

  bool get _wantsPrompt => held && _blocked && _mapper.pendingAsk == null && !_isSub;

  bool get _wantsTail => held && _backgroundedAt == null && _silent && !_isSub;

  void _syncWatch() {
    final previews = _previews;
    final want = previews != null && (_wantsPrompt || _wantsTail);
    if (want && _handle == null) {
      final handle = _handle = previews.watch(machine.profile.id, paneId);
      handle.preview.addListener(_onPreview);
      _preview = handle.preview.value;
    } else if (!want && _handle != null) {
      _releaseHandle();
    }
  }

  void _releaseHandle() {
    final handle = _handle;
    if (handle == null) return;
    _handle = null;
    handle.preview.removeListener(_onPreview);
    handle.release();
    _preview = null;
  }

  void _onPreview() {
    final next = _handle?.preview.value;
    _preview = next;
    if (_silent) _liveRows = _tail(next);
    _refresh();
  }

  static const _tailRows = 6;

  static List<String> _tail(PanePreview? p) {
    if (p == null) return const [];
    final rows = [for (final l in p.lines) l.text];
    return rows.length <= _tailRows ? rows : rows.sublist(rows.length - _tailRows);
  }

  /// The silence timer runs only while the live output could be shown: the
  /// agent works, nothing waits for the person, the app is in front.
  void _syncSilence() {
    final want = held && !_isSub && _backgroundedAt == null && phase == AgentPhase.working;
    if (!want) {
      _silenceTimer?.cancel();
      _silenceTimer = null;
      if (_silent) {
        _silent = false;
        _liveRows = const [];
      }
      return;
    }
    if (_silent || _silenceTimer != null) return;
    _silenceTimer = Timer(silenceAfter, () {
      _silenceTimer = null;
      _silent = true;
      _liveRows = _tail(_preview);
      _refresh();
    });
  }

  // -- commands and skills ------------------------------------------------------------

  /// What the machine's files say (`SlashCatalog`: project and user commands
  /// and skills, the agent's own table), read when a command is first begun
  /// and again once it is two minutes old.
  List<SlashCommand> _catalog = const [];
  DateTime? _catalogAt;
  bool _catalogLoading = false;
  static const _catalogMaxAge = Duration(minutes: 2);

  List<SlashCommand>? _commandsMemo;
  List<AcpCommand>? _memoLog;
  List<SlashCommand>? _memoCatalog;

  @override
  void wantCommands() {
    if (_isSub || _disposed || _catalogLoading) return;
    final at = _catalogAt;
    if (at != null && DateTime.now().difference(at) < _catalogMaxAge) return;
    _catalogLoading = true;
    unawaited(_loadCatalog());
  }

  Future<void> _loadCatalog() async {
    try {
      final found = await SlashCatalog(machine.files).load(agent: agent, cwd: cwd);
      if (_disposed) return;
      _catalog = found;
      _catalogAt = DateTime.now();
      _commandsMemo = null;
      // The palette's list is not part of what _refresh compares.
      _changed();
    } finally {
      _catalogLoading = false;
    }
  }

  /// The catalog, then every command the log taught that the catalog does not
  /// have (Claude's plugin and bundled skills: `skill_listing`). Catalog entries
  /// win: they carry the project or user tag and the file's description. The
  /// same list instance until the catalog or the log's commands change.
  @override
  List<SlashCommand> get slashCommands {
    final log = _log.commands;
    final memo = _commandsMemo;
    if (memo != null && identical(log, _memoLog) && identical(_catalog, _memoCatalog)) return memo;
    // The log's commands are `/` ones: only a `/` entry of the catalog hides one.
    final known = {
      for (final c in _catalog)
        if (c.trigger == '/') c.name,
    };
    final merged = [
      ..._catalog,
      for (final c in log)
        if (!known.contains(c.name)) SlashCommand(c.name, c.description, SlashSource.builtIn, hint: c.inputHint),
    ];
    _memoLog = log;
    _memoCatalog = _catalog;
    return _commandsMemo = merged;
  }

  // -- what the person does -----------------------------------------------------------

  @override
  Future<bool> send(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return false;
    if (_isSub) {
      final failure = await parent!._sendPrompt(
        'Please relay this to subagent $subagentName with write agent://$subagentName: $trimmed',
      );
      _setProblem(failure);
      return failure == null;
    }
    final steered = _turnRuns;
    final before = _userMessages();
    final failure = await _sendPrompt(trimmed);
    // `/clear` and `/new` open another log and are never a message in it.
    if (failure == null && _opensNewLog.hasMatch(trimmed)) {
      _setProblem(null);
      markSeen();
      unawaited(_followNewLog());
      return true;
    }
    return _afterSend(before, failure, blocks: [TextBlock(trimmed)], steered: steered);
  }

  /// Commands that start another conversation, and with it another log file.
  static final _opensNewLog = RegExp(r'^/(clear|new)$', caseSensitive: false);

  /// After `/clear`: the agent opens a new file while the pane's status stays
  /// idle, so nothing else says the session changed. Looks for it a few
  /// times (each look is one small read, and costs nothing when the file is
  /// the same); the chat then shows the new, empty conversation.
  Future<void> _followNewLog() async {
    for (final wait in const [
      Duration(milliseconds: 400),
      Duration(seconds: 1),
      Duration(seconds: 2),
      Duration(seconds: 4),
    ]) {
      await Future<void>.delayed(wait);
      if (_disposed || !held) return;
      await _relocate();
    }
  }

  /// Text and file paths are one line; a picture's path is pasted first
  /// ([terminalPrompt]). What cannot be typed (a picture's bytes, embedded
  /// text, a file name with a quote or a newline) is refused, and so is
  /// anything but text for a subagent.
  @override
  Future<bool> sendBlocks(List<ContentBlock> blocks, {bool queue = false}) async {
    if (blocks.isEmpty) return false;
    final prompt = terminalPrompt(blocks);
    if (prompt == null || (_isSub && blocks.any((b) => b is! TextBlock))) {
      _setProblem(terminalAttachmentRefusal);
      return false;
    }
    // Behind what already waits (the order the person sent them in), or after
    // the turn when asked: on the phone, where it can be edited.
    if (!_isSub && (_queue.hasWaiting || (queue && _turnRuns))) {
      markSeen();
      _setProblem(null);
      _stopSendsQueue = false;
      _queue.add(blocks, at: _clock());
      _changed();
      _pump();
      return true;
    }
    return _sendNow(blocks, prompt);
  }

  /// Types [blocks] into the pane now, whatever the agent is doing.
  Future<bool> _sendNow(List<ContentBlock> blocks, TerminalPrompt prompt) async {
    if (prompt.pastes.isEmpty) return send(prompt.line);
    final steered = _turnRuns;
    final before = _userMessages();
    return _afterSend(before, await _sendTerminal(prompt), blocks: blocks, steered: steered);
  }

  /// What every send ends with: the problem (or none), the session seen, and
  /// the log checked for the message.
  bool _afterSend(int before, String? failure, {List<ContentBlock> blocks = const [], bool steered = false}) {
    _setProblem(failure);
    if (failure != null) return false;
    markSeen();
    // Into a running turn it is read later (after the agent's current tool
    // call): until the log shows it, it is a row of its own, so a message that
    // left the field is never nowhere. Another one still on its way counts
    // before this one in the log.
    final ahead = _sent.length;
    final row = steered ? _addSent(blocks) : null;
    unawaited(_confirmSent(before + ahead, row));
    return true;
  }

  int _userMessages() => _log.items.where((i) => i is TranscriptMessage && i.role == MessageRole.user).length;

  /// The agent writes the message to its log when it takes it: no entry in
  /// [confirmWithin] means the pane did not take it (the log is the truth, so
  /// nothing is echoed locally).
  Future<void> _confirmSent(int before, QueuedMessage? row) async {
    // Into a running turn the agent reads it when its current tool call ends,
    // which can be minutes away: it is not lost while the turn goes on.
    bool seen;
    do {
      seen = await _waitFor(() => _userMessages() > before, confirmWithin);
    } while (!seen && _turnRuns && !_disposed);
    if (row != null) _removeSent(row.id);
    if (!seen && !_disposed && _logLink == AgentLink.live) {
      _setProblem('The message isn’t in the agent’s log yet. Check the terminal.');
    }
  }

  /// Types [text] into the pane as the composer of the terminal screen does;
  /// null when it went, else why not.
  Future<String?> _sendPrompt(String text) => _deliver(() => machine.api.prompt(paneId, text));

  /// Types a message with pictures into the pane: their paths pasted, then the
  /// line ([sendTerminalPrompt]).
  Future<String?> _sendTerminal(TerminalPrompt p) => _deliver(
    () => sendTerminalPrompt(machine.api, paneId, p, guarded: true),
    // A failure after the paste leaves the picture in the agent's input.
    failure: p.pastes.isEmpty ? null : terminalPromptFailure,
  );

  /// Runs [go] when the pane can take input now; null when it went, else why
  /// not ([failure] in place of the error's own words).
  Future<String?> _deliver(Future<void> Function() go, {String? failure}) async {
    if (_disposed) return 'This session is closed.';
    if (!machine.isLive || _pane == null) return 'Not connected. The message wasn’t sent.';
    if (_exited) return '$agentLabel is not running in this pane any more. The message wasn’t sent.';
    if (_blocked || _pending != null) {
      return _pending is PendingQuestion
          ? 'The agent is waiting for an answer. Answer it first; the message wasn’t sent.'
          : 'The agent needs you in the terminal. The message wasn’t sent.';
    }
    try {
      // Into a working pane the keys land on whatever the screen shows now: a
      // dialog that opened since herdr last said `working` would take the text
      // and the Enter as its answer (`1. Yes` is the default of most).
      if (_paneWorking && await _screenAsks()) return _screenAsking;
      await go();
      return null;
    } on HerdrApiException catch (e) {
      return failure ?? describeError(e, machine: machine.profile.label);
    } on HerdrTransportException catch (e) {
      return failure ?? e.message;
    }
  }

  static const _screenAsking = 'The terminal is asking something. Answer it first; the message wasn’t sent.';

  /// Whether the pane's screen shows a dialog that wants an answer: the agent's
  /// own menus (omp's approval and plan review), a generic approval or numbered
  /// menu, or the question tool.
  Future<bool> _screenAsks() async {
    final screen = (await machine.api.readPane(paneId, lines: 60)).text;
    return _parsePrompt(screen, menu: true) != null ||
        _parsePrompt(screen, menu: false) != null ||
        (kind.ask?.looksLikeAsk(screen) ?? false);
  }

  /// `esc`, the same key as the terminal screen's chip. A second Stop within a
  /// moment is ignored: two escapes open omp's message tree.
  @override
  void cancel() {
    if (_isSub || _disposed) return;
    final now = DateTime.now();
    final last = _lastCancelAt;
    if (last != null && now.difference(last) < const Duration(milliseconds: 1500)) return;
    _lastCancelAt = now;
    if (_queue.hasWaiting && _turnRuns) _stopSendsQueue = true;
    unawaited(_keys(const ['esc']));
  }

  Future<void> _keys(List<String> keys) async {
    try {
      await machine.api.sendKeys(paneId, keys);
    } on HerdrApiException catch (e) {
      _setProblem(e.toString());
    } on HerdrTransportException catch (e) {
      _setProblem(e.message);
    }
  }

  @override
  Future<void> setMode(String modeId) async => _setProblem('This agent runs in a terminal; change it there.');

  @override
  Future<void> setConfigOption(String configId, Object value) async =>
      _setProblem('This agent runs in a terminal; change it there.');

  @override
  Future<void> end() => throw const AgentHostException('An agent that runs in a terminal is ended in the terminal.');

  @override
  void answerPermission(Object requestId, PermissionOutcome outcome) {
    final p = _pending;
    if (p is! PendingPermission || p.id != requestId || _busy || _disposed) return;
    unawaited(_answerPermission(p, outcome));
  }

  static const _answerGone = 'That answer is no longer on the screen. Check the terminal.';
  static const _screenMoved = 'The terminal changed before that answer was sent. Look at it and answer again.';

  Future<void> _answerPermission(PendingPermission p, PermissionOutcome outcome) async {
    _busy = true;
    try {
      final shown = _pendingPrompt;
      final index = outcome is PermissionSelected ? int.tryParse(outcome.optionId) : null;
      if (shown == null ||
          (outcome is PermissionSelected && (index == null || index < 0 || index >= shown.replies.length))) {
        return _refuse(p, _answerGone);
      }
      // The screen is the truth: keys (a refusal's `esc` too, which would
      // interrupt a turn that went on) are sent only if it still asks this.
      final fresh = await _freshPrompt(menu: _pendingFromMenu);
      if (fresh == null || promptSignature(fresh) != promptSignature(shown)) return _refuse(p, _screenMoved);
      if (index != null) {
        if (index >= fresh.replies.length) return _refuse(p, _screenMoved);
        await machine.api.sendKeys(paneId, fresh.replies[index].keys);
        machine.markReviewed(paneId);
        machine.answeredByKeys(paneId);
      } else {
        await machine.api.sendKeys(paneId, const ['esc']);
        machine.answeredByKeys(paneId);
      }
      _suppress(p);
    } on HerdrApiException catch (e) {
      _refuse(p, e.toString());
    } on HerdrTransportException catch (e) {
      _refuse(p, e.message);
    } finally {
      _busy = false;
    }
  }

  /// The prompt on the pane's screen right now, read the way [menu] says: the
  /// agent's own menus (omp's tool approval, plan review) or the generic prompt
  /// detector.
  Future<PromptInfo?> _freshPrompt({required bool menu}) async {
    final read = await machine.api.readPane(paneId, lines: 60);
    return _parsePrompt(read.text, menu: menu);
  }

  PromptInfo? _parsePrompt(String text, {required bool menu}) {
    if (menu) return kind.menuPrompt?.call(text);
    final rows = <String>[];
    for (final raw in text.split('\n')) {
      final cr = raw.lastIndexOf('\r');
      final row = cleanPreviewRow(stripAnsi(cr < 0 ? raw : raw.substring(cr + 1)));
      if (row != null) rows.add(row.length > 160 ? row.substring(0, 160) : row);
    }
    return detectPrompt(rows);
  }

  /// One read of the pane for the agent's own menus, when the generic detector found
  /// nothing in the preview.
  Future<void> _probe(PanePreview seen) async {
    _probing = true;
    try {
      final read = await machine.api.readPane(paneId, lines: 60);
      if (_disposed) return;
      _menu = kind.menuPrompt?.call(read.text);
    } on HerdrApiException {
      _menu = null;
    } on HerdrTransportException {
      _menu = null;
    } finally {
      _probing = false;
      _probedFor = seen;
    }
    _refresh();
  }

  /// The pane did not take the answer: the request comes back, new, and the
  /// person is told.
  void _refuse(PendingRequest p, String message) {
    _attempt++;
    _setProblem(message);
    _refresh();
  }

  /// [p] was answered: it stays hidden until the pane moves on, or for
  /// [answerGrace], after which it comes back if the pane still waits.
  void _suppress(PendingRequest p) {
    _suppressedSig = _pendingSig.split('\u0003').first;
    _suppressTimer?.cancel();
    _suppressTimer = Timer(answerGrace, () {
      _suppressTimer = null;
      _suppressedSig = null;
      _attempt++;
      _refresh();
    });
    _refresh();
  }

  @override
  void answerQuestion(Object requestId, ElicitationResponse response) {
    final p = _pending;
    if (p is! PendingQuestion || p.id != requestId || _busy || _disposed) return;
    final ask = _pendingAsk;
    if (kind.ask == null) return;
    if (response is! ElicitationAccept) {
      unawaited(_cancelAsk(p));
      return;
    }
    if (ask == null) return _refuse(p, _notTaken);
    final parsed = askAnswers(ask, response.content);
    if (parsed.problem != null) {
      _refuse(p, parsed.problem!);
      return;
    }
    unawaited(_answerAsk(p, ask, parsed.answers));
  }

  /// Declines or cancels the question with `esc`, which cancels the whole tool
  /// call (omp 19: two of them, see [ObservedAsk.awaitsSecondEscape]): sent only
  /// while the ask dialog is on the screen, because an `esc` that finds the
  /// agent working interrupts its turn.
  Future<void> _cancelAsk(PendingQuestion p) async {
    _busy = true;
    try {
      final read = await machine.api.readPane(paneId, lines: 60);
      if (!kind.ask!.looksLikeAsk(read.text)) return _refuse(p, _screenMoved);
      await machine.api.sendKeys(paneId, const ['esc']);
      final again = kind.ask!.awaitsSecondEscape;
      if (again != null) {
        // omp 19: the first `esc` only hands the keys to the composer. The
        // second one cancels, and is sent only while the dialog still waits,
        // since an `esc` that finds the agent working interrupts its turn.
        for (var look = 0; look < 6; look++) {
          if (look > 0) await Future<void>.delayed(escapePoll);
          final now = await machine.api.readPane(paneId, lines: 60);
          if (!kind.ask!.looksLikeAsk(now.text)) break;
          if (again(now.text)) {
            await machine.api.sendKeys(paneId, const ['esc']);
            break;
          }
        }
      }
      _suppress(p);
    } on HerdrApiException catch (e) {
      _refuse(p, e.toString());
    } on HerdrTransportException catch (e) {
      _refuse(p, e.message);
    } finally {
      _busy = false;
    }
  }

  static const _notTaken = 'The terminal didn’t take that answer. Open the terminal.';

  Future<void> _answerAsk(PendingQuestion p, PendingAsk ask, List<AskAnswer> answers) async {
    _busy = true;
    try {
      var submitted = false;
      final stepper = kind.ask!.stepper(ask, answers);
      for (var step = 0; step < maxAskSteps && !submitted; step++) {
        final read = await machine.api.readPane(paneId, lines: 60);
        final next = stepper(read.text);
        switch (next) {
          case AskDone():
            submitted = true;
          case AskMismatch():
            return _refuse(p, _notTaken);
          case AskSend(:final keys, :final text, :final submits):
            await machine.api.sendInput(paneId, text ?? '', keys: keys);
            submitted = submits;
        }
      }
      if (!submitted) return _refuse(p, _notTaken);
      // The log has the last word: the tool's result line, with the answer.
      final recorded = await _waitFor(() => _mapper.pendingAsk?.toolCallId != ask.toolCallId, confirmWithin);
      final output = _log.toolCall(ask.toolCallId)?.rawOutput;
      if (!recorded) return _refuse(p, _notTaken);
      if (!kind.ask!.resultMatches(output is String ? output : null, ask, answers)) {
        _setProblem('The terminal recorded a different answer than the one you gave. Check the terminal.');
      }
      _suppress(p);
    } on HerdrApiException catch (e) {
      _refuse(p, e.toString());
    } on HerdrTransportException catch (e) {
      _refuse(p, e.message);
    } finally {
      _busy = false;
    }
  }

  Future<bool> _waitFor(bool Function() test, Duration timeout) {
    if (test()) return Future.value(true);
    final waiter = _Waiter(test);
    _waiters.add(waiter);
    final timer = Timer(timeout, () {
      if (_waiters.remove(waiter)) waiter.done.complete(false);
    });
    return waiter.done.future.whenComplete(timer.cancel);
  }

  void _setProblem(String? problem) {
    if (_problem == problem) return;
    _problem = problem;
    _problemTimer?.cancel();
    _problemTimer = null;
    if (problem != null) {
      _problemTimer = Timer(problemHold, () {
        _problemTimer = null;
        _problem = null;
        _refresh();
      });
    }
    _refresh();
  }

  // -- subagents --------------------------------------------------------------

  @override
  void watchSubagents(bool on) {
    if (_disposed) return;
    if (on) {
      if (_rosterWatchers++ == 0) {
        unawaited(_listArtifacts());
        _rosterTimer = Timer.periodic(subagentPoll, (_) => unawaited(_listArtifacts()));
      }
    } else if (_rosterWatchers > 0 && --_rosterWatchers == 0) {
      _rosterTimer?.cancel();
      _rosterTimer = null;
    }
  }

  Future<void> _listArtifacts() async {
    final subs = kind.subagents;
    final path = _followedPath;
    // Backgrounded: nobody looks, and `isLive` stays true under the keep-alive
    // profile, so the poll would keep the radio awake for a hidden roster.
    if (subs == null || path == null || !machine.isLive || _backgroundedAt != null || _disposed) return;
    Map<String, SubagentState>? refined;
    try {
      refined = await subs.refine(machine, path, _mapper.subagents, running: subagentActive * 4);
    } on Object {
      return; // the link dropped: the next poll looks again
    }
    if (refined == null || _disposed || _rosterWatchers == 0) return;
    if (mapEquals(refined, _refined)) return;
    _refined = refined;
    _refresh();
  }

  // -- app lifecycle ---------------------------------------------------------------

  /// Feeds app lifecycle transitions: `hidden`/`paused` start the clock to
  /// [detachAfter] (no live output, no preview watch meanwhile), `resumed`
  /// follows again what is wanted.
  void onLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.hidden || AppLifecycleState.paused:
        background();
      case AppLifecycleState.resumed:
        foreground();
      case AppLifecycleState.inactive || AppLifecycleState.detached:
        break;
    }
  }

  void background({DateTime? since}) {
    if (_disposed || _backgroundedAt != null) return;
    _backgroundedAt = since ?? DateTime.now();
    _graceElapsed = false;
    _detachTimer = Timer(detachAfter(), () {
      _detachTimer = null;
      _graceElapsed = true;
      if (!_keepAlive) _detach();
    });
    _refresh();
  }

  set keepAliveInBackground(bool value) {
    if (_keepAlive == value) return;
    _keepAlive = value;
    if (!value && _backgroundedAt != null && _graceElapsed) _detach();
    if (_flushTimer != null && _flushSlow) _changed();
  }

  void foreground() {
    if (_backgroundedAt == null) return;
    _backgroundedAt = null;
    _graceElapsed = false;
    _detachTimer?.cancel();
    _detachTimer = null;
    if (_flushTimer != null && _flushSlow) _changed();
    if (_detached) {
      _detached = false;
      _attempt = 0;
      _ensureFollowing();
    }
    _refresh();
  }

  void _detach() {
    if (_disposed || _detached) return;
    _detached = true;
    _epoch++;
    _dropStream();
    _following = false;
    _ready = false;
    _logLink = AgentLink.reconnecting;
    _refresh();
  }

  // -- notifying --------------------------------------------------------------------

  /// Whether listeners were told anything since the first batch of this follow
  /// was applied.
  bool _toldSinceFirstBatch = false;

  /// Notifies once per [notifyEvery] however many changes came, except that the
  /// change that shows the first batch of a follow goes out on the next turn of
  /// the event loop: an open does not wait a frame for its first paint (never
  /// synchronously: `acquire()` runs in `initState`). In the background with the
  /// session kept alive the text that streams in notifies at most once per
  /// [backgroundNotifyEvery]; an [urgent] change (link, phase, a request, an
  /// error) still goes out within [notifyEvery]. Nothing is told while a big
  /// batch is being applied.
  void _changed({bool urgent = true}) {
    if (_disposed || _batching) return;
    _dirty = true;
    final slow = _quiet && !urgent;
    if (_flushTimer != null && (slow || !_flushSlow)) return;
    _flushTimer?.cancel();
    _flushSlow = slow;
    final wait = slow ? backgroundNotifyEvery : (_toldSinceFirstBatch ? notifyEvery : Duration.zero);
    _flushTimer = Timer(wait, () {
      _flushTimer = null;
      if (_disposed || !_dirty) return;
      _dirty = false;
      _toldSinceFirstBatch = true;
      _log.liveMessage?.live?.flush();
      notifyListeners();
    });
  }

  static String _folderName(String cwd, {required String fallback}) {
    var v = cwd.trim();
    while (v.length > 1 && v.endsWith('/')) {
      v = v.substring(0, v.length - 1);
    }
    if (v.isEmpty) return fallback;
    if (v == '/') return '/';
    return v.substring(v.lastIndexOf('/') + 1);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _epoch++;
    machine.removeListener(_onMachine);
    parent?.removeListener(_onMachine);
    _dropStream();
    _dropMade();
    _releaseHandle();
    for (final t in [
      _detachTimer,
      _lingerTimer,
      _idleTimer,
      _problemTimer,
      _suppressTimer,
      _blockedTimer,
      _silenceTimer,
      _rosterTimer,
      _activeTimer,
      _flushTimer,
    ]) {
      t?.cancel();
    }
    for (final w in _waiters) {
      if (!w.done.isCompleted) w.done.complete(false);
    }
    _waiters.clear();
    final wake = _machineWake;
    if (wake != null && !wake.isCompleted) wake.complete();
    super.dispose();
  }
}

class _Waiter {
  _Waiter(this.test);

  final bool Function() test;
  final done = Completer<bool>();
}
