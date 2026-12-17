import 'dart:async';

import '../host/host_link.dart' show HostException, HostLinkLost;
import '../host/host_ports.dart' show HostUnsupported;
import '../models/work_record.dart';
import '../services/herdr_transport.dart' show HerdrTransportException;
import 'batch_actions.dart';

/// "Close done work", as the desktop does it: the sessions of a work group (or
/// one session) are closed, and the records that are finished are marked done
/// first. Nothing here talks to a machine: the sessions are [BatchTarget]s and
/// the marking is a closure, so the rules can be tested alone.
class CloseWorkPlan {
  const CloseWorkPlan({required this.sessions, this.marks = const [], this.stays = const []});

  /// A whole group: every record of it, lanes without a session included.
  /// Finished records not yet done are marked; unfinished ones are left alone.
  factory CloseWorkPlan.group(List<BatchTarget> sessions, Iterable<WorkRecord> records) {
    final bySlug = {for (final r in records) r.slug: r};
    return CloseWorkPlan(
      sessions: sessions,
      marks: [
        for (final r in bySlug.values)
          if (r.finished && r.status != 'done') r,
      ],
      stays: [
        for (final r in bySlug.values)
          if (!r.finished) r,
      ],
    );
  }

  /// One session: its record is marked only when finished, not yet done and
  /// not shared with another session of the group (that one still uses it).
  factory CloseWorkPlan.row(BatchTarget session, WorkRecord? record, {required bool shared}) => CloseWorkPlan(
    sessions: [session],
    marks: [if (record != null && record.finished && record.status != 'done' && !shared) record],
    stays: [if (record != null && !record.finished) record],
  );

  final List<BatchTarget> sessions;

  /// The records to mark done.
  final List<WorkRecord> marks;

  /// Unfinished records: their panes close, they stay for `work resume`.
  final List<WorkRecord> stays;

  /// Why nothing can be closed now (a session is working, waiting for an
  /// answer or offline), or null.
  String? get refusal => BatchPlan.of(BatchAction.close, sessions).skipped.firstOrNull?.reason;
}

class CloseWorkResult {
  const CloseWorkResult({this.closed = 0, this.marked = 0, this.failures = const [], this.notClosed});

  final int closed;
  final int marked;

  /// Panes that would not close.
  final List<BatchFailure> failures;

  /// A mark failed: the record and why. Nothing was closed.
  final ({String title, String reason})? notClosed;

  bool get ok => notClosed == null && failures.isEmpty;

  /// `Closed 3 · marked 1 done`, or `Not closed: Title: reason`.
  String get summary {
    if (notClosed case final n?) return 'Not closed: ${n.title}: ${n.reason}';
    return [
      'Closed $closed',
      if (marked > 0) 'marked $marked done',
      if (failures.isNotEmpty) '${failures.length} failed: ${failures.first.message}',
    ].join(' · ');
  }
}

/// Marks first, one after the other; if any fails, nothing is closed. Then the
/// panes close (a failure of one does not stop the rest).
Future<CloseWorkResult> runCloseWork(CloseWorkPlan plan, {required Future<void> Function(WorkRecord) mark}) async {
  var marked = 0;
  for (final r in plan.marks) {
    try {
      await mark(r);
      marked++;
    } on Object catch (e) {
      return CloseWorkResult(notClosed: (title: r.title, reason: markFailureReason(e)));
    }
  }
  final result = await runBatch(BatchPlan.of(BatchAction.close, plan.sessions));
  return CloseWorkResult(closed: result.done.length, marked: marked, failures: result.failed);
}

/// The person's words for a mark that did not happen.
String markFailureReason(Object e) => switch (e) {
  HostUnsupported() => 'this machine’s helper is too old to mark work done; update it',
  HostLinkLost() => 'offline',
  HostException(code: 'timeout') || TimeoutException() => 'no answer in time',
  HostException(:final message) || HerdrTransportException(:final message) => message.isEmpty ? 'failed' : message,
  _ => '$e',
};
