import 'dart:convert';

import 'package:flutter/foundation.dart';

// A work record as the host's `work.feed` answers it (`work feed`, dotfiles
// `docs/work.md` "Schema"): what a feature branch is for, its PR and CI, and
// its OpenSpec phases and tasks. Parsed leniently: a field the feed leaves out
// or nulls is absent here, and fields this app does not know are ignored.

/// The record's pull request, as last looked up by the record's Stop hook (at
/// most every 120 s), not live.
@immutable
class WorkPr {
  const WorkPr({
    required this.number,
    this.url,
    this.state = '',
    this.draft = false,
    this.ci = '',
    this.review = '',
    this.conflict = false,
    this.checkedAt,
  });

  static WorkPr? tryParse(Object? j) {
    if (j is! Map || j['number'] is! num) return null;
    return WorkPr(
      number: (j['number'] as num).toInt(),
      url: _text(j['url']),
      state: _text(j['state']) ?? '',
      draft: j['draft'] == true,
      ci: _text(j['ci']) ?? '',
      review: _text(j['review']) ?? '',
      conflict: j['conflict'] == true,
      checkedAt: _time(j['checked_at']),
    );
  }

  final int number;
  final String? url;

  /// `open`, `merged` or `closed`.
  final String state;
  final bool draft;

  /// `pass`, `fail`, `running` or `none`.
  final String ci;

  /// `approved`, `changes_requested`, `review_required` or empty.
  final String review;
  final bool conflict;
  final DateTime? checkedAt;
}

/// One task of a phase: `checked` in `tasks.md`, and `verified` when its
/// verify command last passed.
@immutable
class WorkTask {
  const WorkTask({
    required this.id,
    required this.text,
    this.checked = false,
    this.verified = false,
    this.failed = false,
  });

  final String id;
  final String text;
  final bool checked;
  final bool verified;

  /// Its verify command last failed.
  final bool failed;
}

@immutable
class WorkPhase {
  const WorkPhase({required this.id, required this.name, required this.tasks});

  final String id;

  /// As `tasks.md` heads it: `2. Build`.
  final String name;
  final List<WorkTask> tasks;

  int get done => tasks.where((t) => t.checked).length;
}

/// A task's state on the task bar: `progress.grid`'s digit.
enum WorkMark { open, ticked, verified }

/// Where the change stands: phase `phase` of `phases`, `done` of `total` tasks.
@immutable
class WorkProgress {
  const WorkProgress({
    this.change,
    required this.phase,
    required this.phases,
    this.phaseName = '',
    required this.done,
    required this.total,
    this.firstOpen,
    this.grid = const [],
  });

  static WorkProgress? tryParse(Object? j) {
    if (j is! Map) return null;
    final grid = j['grid'];
    return WorkProgress(
      change: _text(j['change']),
      phase: _int(j['phase']),
      phases: _int(j['phases']),
      phaseName: _text(j['phase_name']) ?? '',
      done: _int(j['done']),
      total: _int(j['total']),
      firstOpen: _text(j['first_open']),
      grid: [
        if (grid is List)
          for (final p in grid)
            if (p is String)
              [
                for (final c in p.split(''))
                  c == '2'
                      ? WorkMark.verified
                      : c == '1'
                      ? WorkMark.ticked
                      : WorkMark.open,
              ],
      ],
    );
  }

  final String? change;
  final int phase;
  final int phases;
  final String phaseName;
  final int done;
  final int total;

  /// The first open task, `2.3 writer`; null when every task is done.
  final String? firstOpen;

  /// One list per phase, one mark per task.
  final List<List<WorkMark>> grid;

  /// The phase's name without its number: `Build` of `2. Build`.
  String get phaseTitle => phaseName.replaceFirst(RegExp(r'^\s*\d+[.)]?\s*'), '');

  /// The task the work is on: the first open one, as `(phase, task)` in [grid].
  (int, int)? get current {
    for (var p = 0; p < grid.length; p++) {
      final t = grid[p].indexOf(WorkMark.open);
      if (t >= 0) return (p, t);
    }
    return null;
  }

  int get verified => grid.fold(0, (n, p) => n + p.where((m) => m == WorkMark.verified).length);
}

/// One work record. Two records compare equal when everything the app shows
/// of them is the same, so a feed that changed only what is not shown (the
/// hook's bookkeeping) repaints nothing.
@immutable
class WorkRecord {
  WorkRecord._(this._json, this._key);

  static WorkRecord? tryParse(Object? j) {
    if (j is! Map || j['slug'] is! String) return null;
    final json = Map<String, Object?>.from(j);
    // `activity` changes on every command an agent runs; only what is running counts.
    final shown = Map.of(json)
      ..remove('activity')
      ..remove('updated')
      ..remove('tasks_md');
    final r = WorkRecord._(json, '');
    final key = jsonEncode([shown, r.running, r.subagents]);
    return WorkRecord._(json, key);
  }

  final Map<String, Object?> _json;
  final String _key;

  String get slug => _json['slug'] as String;
  String get title => _text(_json['title']) ?? slug;
  String get summary => _text(_json['summary']) ?? '';

  /// `active`, `idle`, `blocked`, `review` or `done`.
  String get status => _text(_json['status']) ?? '';
  String get next => _text(_json['next']) ?? '';
  String get repo => _text(_json['repo']) ?? '';
  String get branch => _text(_json['branch']) ?? '';
  String? get worktree => _text(_json['worktree']);

  /// The name of the machine the record was made on (`work`'s own name).
  String get machine => _text(_json['machine']) ?? '';
  List<String> get tickets => [
    if (_json['tickets'] case final List l)
      for (final t in l)
        if (t is Map && _text(t['id']) != null) _text(t['id'])!,
  ];

  late final WorkPr? pr = WorkPr.tryParse(_json['pr']);
  late final WorkProgress? progress = WorkProgress.tryParse(_json['progress']);
  late final List<WorkPhase> phases = [
    if (_json['phases'] case final List l)
      for (final p in l)
        if (p is Map)
          WorkPhase(
            id: '${p['id'] ?? ''}',
            name: _text(p['name']) ?? '',
            tasks: [
              if (p['tasks'] case final List ts)
                for (final t in ts)
                  if (t is Map)
                    WorkTask(
                      id: '${t['id'] ?? ''}',
                      text: _text(t['text']) ?? '',
                      checked: t['checked'] == true,
                      verified: t['v'] == 'ok',
                      failed: t['v'] == 'fail',
                    ),
            ],
          ),
  ];

  /// For a lane record (one phase of a change run on its own branch): the
  /// parent record's slug, the phases it runs and its state (`running`,
  /// `reviewing`, `resolving`, `merged`, …).
  String? get laneParent => _json['lane'] is Map ? _text((_json['lane'] as Map)['parent']) : null;
  List<String> get lanePhases => [
    if (_json['lane'] case final Map l)
      if (l['phases'] case final List ps)
        for (final p in ps) '$p',
  ];
  String get laneState => _json['lane'] is Map ? _text((_json['lane'] as Map)['state']) ?? '' : '';

  /// The handoff rule: `auto` at a phase end or past [handoffTokens].
  String get handoffPolicy => _text(_json['handoff_policy']) ?? '';
  int? get handoffTokens => (_json['handoff_tokens'] as num?)?.toInt();

  /// A handoff is waiting to be picked up, for [handoffFor].
  bool get pending => _json['pending'] == true;
  String? get handoffFor => _text(_json['handoff_for']);

  /// What the main session is running now (a command's description or text).
  List<String> get running => [
    if (_json['activity'] case {'master': {'commands': final List cs}})
      for (final c in cs)
        if (c is Map && c['state'] == 'running') _text(c['description']) ?? _text(c['text']) ?? '',
  ];

  /// Subagents running now.
  int get subagents => switch (_json['activity']) {
    {'subagents': final List s} => s.where((a) => a is Map && (a['state'] == null || a['state'] == 'running')).length,
    _ => 0,
  };

  @override
  bool operator ==(Object other) => other is WorkRecord && other._key == _key;

  @override
  int get hashCode => _key.hashCode;
}

/// A folder compared as text: slashes forward, `/mnt/c/x` as `c:/x`, drive
/// letters and Windows paths case-insensitive, no trailing slash. A record
/// made on Windows names its worktree `C:/src/x`, a pane in WSL is in
/// `/mnt/c/src/x`: the same folder.
String normWorkPath(String? p) {
  var s = (p ?? '').replaceAll(r'\', '/').replaceFirstMapped(RegExp(r'^/mnt/([a-zA-Z])/'), (m) => '${m[1]}:/');
  s = s.replaceFirst(RegExp(r'/+$'), '');
  if (RegExp(r'^[a-zA-Z]:').hasMatch(s)) s = s.toLowerCase();
  return s;
}

/// The record of the worktree [cwd] is in: the longest worktree path that
/// holds it, the more recently updated one on a tie. Null when none does.
WorkRecord? workRecordFor(Iterable<WorkRecord> records, String? cwd) {
  final n = normWorkPath(cwd);
  if (n.isEmpty) return null;
  WorkRecord? best;
  var len = -1;
  String bestUpdated = '';
  for (final r in records) {
    final w = normWorkPath(r.worktree);
    if (w.isEmpty || !(n == w || n.startsWith('$w/'))) continue;
    final updated = _text(r._json['updated']) ?? '';
    if (w.length > len || (w.length == len && updated.compareTo(bestUpdated) > 0)) {
      best = r;
      len = w.length;
      bestUpdated = updated;
    }
  }
  return best;
}

String? _text(Object? v) => v is String && v.trim().isNotEmpty ? v : null;
int _int(Object? v) => v is num ? v.toInt() : 0;

/// `2026-12-15T10:00:00+0000`, as `work` writes times.
DateTime? _time(Object? v) => v is String ? DateTime.tryParse(v) : null;
