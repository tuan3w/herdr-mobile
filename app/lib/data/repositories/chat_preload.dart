import 'dart:async';
import 'dart:ui' show AppLifecycleState;

import 'package:flutter/foundation.dart';

import '../services/network_monitor.dart';
import 'agent_session.dart';
import 'machine_connection.dart';
import 'observed_sessions.dart';

/// A chat the board may open: the session of a keeper, or the log of a pane's
/// agent. Built by the board, in its own order.
@immutable
class PreloadTarget {
  const PreloadTarget.session(this.machine, String this.sessionKey, {this.working = false}) : paneId = null;
  const PreloadTarget.pane(this.machine, String this.paneId, {this.working = false}) : sessionKey = null;

  final MachineConnection machine;

  /// An agent session's key (`AgentSessions.byKey`), or null for a pane.
  final String? sessionKey;

  /// The pane whose agent is followed through its log, or null for a session.
  final String? paneId;

  /// The agent is working: its lines stream while the chat is held, which is
  /// what a held chat costs in steady state (an idle one, or one that waits on
  /// the person, sends nothing).
  final bool working;

  /// Names one chat across calls.
  String get id => sessionKey != null ? 'session/$sessionKey' : 'pane/${machine.profile.id}/$paneId';
}

/// Gets the chats of the Agents board ready, so a tap opens on messages: no
/// `Connecting…`, no rows loading in. It holds, for the agents at the top of
/// the board, the same two holds a finger going down takes (an agent
/// session's attach, an observed chat's log follow), but for as long as the
/// board is in front instead of a few seconds.
///
/// **What it costs, and so when it runs.** Every hold is an SSH channel and a
/// stream: an attach replays the conversation (from the last turn when the
/// phone has a saved copy, a few KB; else all of it), a follow reads the log's
/// tail (up to 192 KB, compressed on the wire) and then only what the agent
/// writes. An idle agent sends nothing; a working one sends its lines. So:
///
///  * only while the board is in front *and* the app is in the foreground: a
///    covered board, or the app leaving, starts nothing and lets everything
///    go (the sessions' own background profile takes it from there);
///  * at most [maxTotal] chats, [maxMetered] on a cellular link as far as the
///    app knows ([NetworkMonitor]), and at most [perMachine] on one machine,
///    so a channel stays free for the agent the person taps (a host allows
///    four per connection, shared with the mux and SFTP);
///  * in the board's order: needs you, working, to review, then idle, newest
///    first; never an agent whose machine is not live or whose session ended
///    or failed, and never an agent session that finished a turn nobody has
///    seen (attaching it would clear the keeper's "to review" for every
///    device: its saved copy is read instead, see [_reachable]);
///  * a covered board (a chat opened over it, a page) lets go after
///    [coverGrace], not at once: opening a chat, going back and opening the
///    next one finds the first one still hot.
///
/// Nothing here is shown to the person: a chat that is held is simply live,
/// and when its link drops the screen says so as it always did. Holding an
/// agent session attaches it, which is what opening it would do, and a saved
/// copy never answers anything.
class ChatPreload {
  /// Chats of working agents held at most, unless told otherwise.
  static const defaultMaxWorking = 3;

  ChatPreload({
    this._sessions,
    this._observed,
    this._network,
    this.maxTotal = 6,
    this.maxMetered = 2,
    this.perMachine = 3,
    this.maxWorking = defaultMaxWorking,
    this.coverGrace = const Duration(seconds: 6),
  }) {
    _changes = _network?.changes.listen((_) => _sync());
  }

  final AgentSessions? _sessions;
  final ObservedSessions? _observed;
  final NetworkMonitor? _network;
  StreamSubscription<NetworkState>? _changes;

  /// Chats held at most, and on a cellular link.
  final int maxTotal;
  final int maxMetered;

  /// Chats held at most on one machine.
  final int perMachine;

  /// Chats of working agents held at most: each streams its lines for as long as
  /// it is held (modelled on the bench fleet: about +7% of the board's KB per
  /// minute each, `preload_working_obs_kb_per_min_each`), so the foreground
  /// cost stays under +25% there (`preload_fg_kb_regression_pct`).
  final int maxWorking;

  /// How long a covered board keeps what it holds.
  final Duration coverGrace;

  final _holds = <String, Preconnect>{};
  List<PreloadTarget> _targets = const [];
  bool _inFront = false;
  bool _foreground = true;
  bool _disposed = false;
  Timer? _cover;

  /// How many chats are held now (tests, the bench).
  int get held => _holds.length;

  /// Whether [target]'s chat is held now.
  bool holds(PreloadTarget target) => _holds.containsKey(target.id);

  /// The chats held now, in the board's order (tests).
  List<String> get heldIds => _holds.keys.toList();

  /// The most chats held at once right now: [maxMetered] on a cellular link.
  int get limit => metered ? maxMetered : maxTotal;

  /// Cellular only: a Wi-Fi or wired link among the active ones is not
  /// metered. The app has no better signal (a metered hotspot reads as
  /// Wi-Fi), and without a monitor nothing is known: not metered.
  bool get metered {
    final signature = _network?.current.signature ?? '';
    if (signature.isEmpty) return false;
    final kinds = signature.split('+');
    return kinds.contains('mobile') && !kinds.contains('wifi') && !kinds.contains('ethernet');
  }

  /// The board's report, on every build: whether it is in front, and the chats
  /// it would open, in its order. Cheap and idempotent.
  void board({required bool inFront, List<PreloadTarget> targets = const []}) {
    if (_disposed) return;
    if (inFront) {
      _cover?.cancel();
      _cover = null;
      _inFront = true;
      _targets = targets;
      _sync();
      return;
    }
    if (!_inFront) return;
    _inFront = false;
    _targets = const [];
    if (_holds.isEmpty) return;
    _cover?.cancel();
    _cover = Timer(coverGrace, _releaseAll);
  }

  /// Feed the app lifecycle. Away from the front everything is let go at once:
  /// a hold that outlived the app's being in front would keep a stream open
  /// for nobody.
  void onLifecycleState(AppLifecycleState state) {
    if (_disposed) return;
    switch (state) {
      case AppLifecycleState.hidden || AppLifecycleState.paused:
        _foreground = false;
        _releaseAll();
      case AppLifecycleState.resumed:
        if (_foreground) return;
        _foreground = true;
        _sync();
      case AppLifecycleState.inactive || AppLifecycleState.detached:
        break;
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    unawaited(_changes?.cancel());
    _releaseAll();
  }

  void _releaseAll() {
    _cover?.cancel();
    _cover = null;
    final all = _holds.values.toList();
    _holds.clear();
    for (final h in all) {
      h.cancel();
    }
  }

  /// Holds the first [limit] chats of [_targets] that can be held, per machine
  /// at most [perMachine], and lets go of the ones that fell out. A chat the
  /// sessions refuse to hold now (no channel free, nothing to attach) does not
  /// take a place from the next one.
  void _sync() {
    if (_disposed || !_inFront || !_foreground) return;
    final refused = <String>{};
    while (true) {
      final wanted = <String>{};
      final perMachineCount = <String, int>{};
      var working = 0;
      final starts = <PreloadTarget>[];
      final cap = limit;
      for (final t in _targets) {
        if (wanted.length >= cap) break;
        final machineId = t.machine.profile.id;
        if ((perMachineCount[machineId] ?? 0) >= perMachine || refused.contains(t.id)) continue;
        if (t.working && working >= maxWorking) continue;
        final have = _holds.containsKey(t.id);
        if (!_reachable(t, held: have)) continue;
        wanted.add(t.id);
        perMachineCount[machineId] = (perMachineCount[machineId] ?? 0) + 1;
        if (t.working) working++;
        if (!have) starts.add(t);
      }
      // Channels are given back before new ones are taken: the host's count does
      // not overshoot on the way.
      for (final id in _holds.keys.toList()) {
        if (wanted.contains(id)) continue;
        _holds.remove(id)!.cancel();
      }
      var again = false;
      for (final t in starts) {
        final hold = _take(t);
        if (hold == null) {
          refused.add(t.id);
          again = true;
        } else {
          _holds[t.id] = hold;
        }
      }
      if (!again) return;
    }
  }

  /// Something to hold: its machine answers and its chat can be opened. An
  /// agent session that finished a turn nobody has seen is not started: the
  /// keeper clears its "to review" for every device when a client loads it, so
  /// it is read from its saved copy until the person opens it (`AGENT_SESSIONS.md`,
  /// "The saved copy and the pre-connect"). One already held stays.
  bool _reachable(PreloadTarget t, {required bool held}) {
    if (!t.machine.isLive) return false;
    if (t.sessionKey case final key?) {
      final session = _sessions?.byKey(key);
      if (session == null || session.link == AgentLink.ended || session.link == AgentLink.failed) return false;
      return held || !session.unseenDone;
    }
    return _observed?.supports(t.machine, t.paneId!) ?? false;
  }

  /// The hold, or null when the sessions would not start one now (the
  /// background, no channel free, nothing to attach).
  Preconnect? _take(PreloadTarget t) {
    final key = t.sessionKey;
    final hold = key != null
        ? _sessions?.preconnect(key, untilCancelled: true)
        : _observed?.preconnect(t.machine, t.paneId!, untilCancelled: true);
    return hold == null || identical(hold, Preconnect.none) ? null : hold;
  }
}
