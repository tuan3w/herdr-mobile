import 'dart:typed_data';

import '../acp/acp_models.dart' show SessionUpdate;
import '../acp/background/background_work.dart' show BackgroundTask;

/// OBSERVED SESSIONS. An agent that runs in a herdr pane on the owner's PC
/// (`omp` first) is shown on the phone as the same chat an agent session is,
/// without any setup: the transcript comes from the agent's own session log
/// (herdr's snapshot names the file in `agent_session`), and the phone's hand
/// is the pane (`pane.send_input` for text, `pane.send_keys` for Esc and for
/// answering a dialog), checked against the log afterwards. The terminal stays
/// one tap away as the fallback.

/// Complete lines appended to a session log on the host. A batch with no lines
/// and no [reset] says the follower has sent everything the file held (the log
/// is empty, or a resume found nothing after its offset).
class LogBatch {
  const LogBatch(this.lines, this.endOffset, {this.reset = false, this.caughtUp = false, this.head});

  /// Whole JSONL lines, without the trailing newline, oldest first.
  final List<String> lines;

  /// Byte offset in the file just after the last line of [lines]; pass it back
  /// as `follow(from:)` to resume without replaying.
  final int endOffset;

  /// The file shrank or was replaced: forget what came before and rebuild from
  /// [lines] (which start at the new beginning).
  final bool reset;

  /// Everything the file held when the follow began has now been sent: what
  /// follows is what the agent appends.
  final bool caughtUp;

  /// Where in the file the tail this follow started with begins, on the first
  /// batch of a tail read (null on the others and on a resume): 0 when it is
  /// the whole file, more when earlier lines were left out.
  final int? head;
}

/// Reads a growing log file on a host.
abstract interface class SessionLogSource {
  /// The tail of [path] first (at most the last [tailBytes], default 192 KB,
  /// starting at a line boundary; the whole file when it is smaller), then
  /// every line appended later, pushed within about a second. With [from] it
  /// resumes after that byte offset instead of replaying the tail ("load
  /// earlier" follows again with a bigger [tailBytes]; [LogBatch.head] says
  /// whether there is anything before it). Oversized fields are cut on the host so a line stays small (see
  /// the follower). The stream ends when the channel does; it errors with a
  /// retryable `HerdrTransportException` when the link drops.
  ///
  /// With [until] it is one bounded read instead: the lines from [from]
  /// (default 0) up to that byte offset, then a batch with [LogBatch.caughtUp]
  /// and the end of the stream; nothing is followed. A [from] that is not a
  /// line start of the log comes back as a [LogBatch.reset] and the read
  /// starts at 0. [digest] sends the lines lighter (the model's thinking
  /// emptied, strings cut shorter, bookkeeping entries left out): for a read
  /// that looks for what the session made, not one that shows the chat.
  Stream<LogBatch> follow(String path, {int? from, int? until, bool digest = false, int? tailBytes});

  /// The bytes of a picture the follower left out of the line that begins at
  /// byte [start] of [path] (its note said `ref=<start>.<hash>`): the host
  /// reads the line again and sends the payload that hashes to [hash]. Throws
  /// an `AgentHostException` with a sentence for the person when the log is not
  /// what it was or the link fails.
  Future<Uint8List> blob(String path, {required int start, required String hash});
}

/// One option of a question the agent asked.
class AskOption {
  const AskOption({required this.label, this.description = '', this.value});

  final String label;
  final String description;

  /// What the agent's form submits when this option is chosen (`value="..."`),
  /// when that is not the [label]. The tool's result names answers by it.
  final String? value;
}

/// What kind of control a question is.
enum AskControl {
  /// A radio group or checkbox group: rows, with an `Other` row when the
  /// dialog adds one ([AskQuestion.other]).
  choice,

  /// A `<select>`: one value, stepped through with the arrow keys.
  select,

  /// A text, number, date or textarea field: the answer is [AskAnswer.custom].
  text,
}

/// One question of the agent's question tool.
class AskQuestion {
  const AskQuestion({
    required this.id,
    required this.question,
    required this.options,
    this.multi = false,
    this.recommended,
    this.preselected,
    this.control = AskControl.choice,
    this.other = true,
    this.heading = '',
    this.type = 'text',
    this.placeholder = '',
    this.initial = '',
  });

  /// The name the answer is submitted under.
  final String id;
  final String question;
  final List<AskOption> options;

  /// More than one option may be chosen.
  final bool multi;

  /// Zero-based index of the option the agent recommends, if it named one.
  final int? recommended;

  /// Zero-based indexes the form has chosen from the start (`checked`,
  /// `selected`); null: just [recommended].
  final List<int>? preselected;

  final AskControl control;

  /// The dialog offers a free-text `Other` answer after the options.
  final bool other;

  /// The `<fieldset>`'s legend, when the dialog draws it as the question's
  /// title and that is not [question].
  final String heading;

  /// A text field's `type` (`text`, `number`, `url`, `textarea`...).
  final String type;
  final String placeholder;

  /// What a text field holds before the person types.
  final String initial;

  /// The indexes chosen before the person answers.
  List<int> get defaults => preselected ?? [?recommended];

  /// A value the tool's result carries as an array rather than one value (a
  /// checkbox group of two or more options, as `choiceValue` says).
  bool get answersWithList => multi && options.length > 1;
}

/// A question tool call that has no result yet.
class PendingAsk {
  const PendingAsk({required this.toolCallId, required this.questions, this.form = false, this.context = ''});

  final String toolCallId;
  final List<AskQuestion> questions;

  /// What the agent wrote around the questions for the person to read first
  /// (paragraphs, lists, code of the form); empty for the older question list.
  final String context;

  /// The agent asked with an HTML form (omp 19): its dialog is one scrolling
  /// card, not tabs, and its result is the form's data as JSON.
  final bool form;
}

/// A plan the agent submitted for approval.
class ProposedPlan {
  const ProposedPlan({required this.title, this.markdown});

  final String title;

  /// The plan's text as the agent wrote it; null when the log does not hold the
  /// text the agent submitted (the file was changed by another tool).
  final String? markdown;
}

/// What the person answered, one entry per question, in order.
class AskAnswer {
  const AskAnswer({this.selected = const [], this.custom});

  /// Zero-based indexes of the chosen options (one for a single choice).
  final List<int> selected;

  /// Free text typed instead of, or in addition to, the options.
  final String? custom;
}

/// A subagent the observed agent spawned with its `task` tool, as the parent's
/// log last described it. The subagent's own transcript is a log of the same
/// format, in the artifact directory next to the parent's (`<parent>/<name>.jsonl`).
class SubagentInfo {
  const SubagentInfo({
    required this.name,
    this.agent = '',
    this.status = 'pending',
    this.assignment = '',
    this.toolCount = 0,
    this.recentTools = const [],
    this.logId,
    this.callId,
  });

  /// The subagent's id and display name (`PongReply`).
  final String name;

  /// Its agent type (`task`, `explore`...); empty when the log did not say.
  final String agent;

  /// `pending`, `running`, `completed`, `failed`, `aborted`... as omp reports.
  final String status;

  /// What it was asked to do, cut to about 400 characters.
  final String assignment;
  final int toolCount;

  /// Names of its latest tool calls, oldest first.
  final List<String> recentTools;

  /// The id the host's transcript file is named by, when that is not [name]
  /// (Claude `agent-<id>.jsonl`, a Codex thread id). Null for omp.
  final String? logId;

  /// The id of the tool call that spawned it, to find its file by.
  final String? callId;
}

/// Turns the lines of one agent's session log into the updates the chat
/// reducer (`AgentSessionState.apply`) understands. One instance per session,
/// fed every line in order.
abstract interface class SessionLogMapper {
  /// Updates for [line] (a whole JSON line); unknown or malformed shapes give
  /// an empty list and never throw.
  List<SessionUpdate> map(String line);

  /// The question tool call that has no result yet, if any.
  PendingAsk? get pendingAsk;

  /// The plan the agent submitted for the person's decision and that nothing
  /// in the log has answered yet, or null. The agent's own program asks about
  /// it on its screen (omp's plan review); the log has the text.
  ProposedPlan? get proposedPlan;

  /// Ids of tool calls that started and have no result yet.
  Set<String> get openToolCalls;

  /// The subagents seen in `task` calls and results, latest state per name, in
  /// the order they first appeared.
  List<SubagentInfo> get subagents;

  /// What the agent's log says runs in the background (shell jobs, code cells,
  /// subagents), oldest first; finished ones stay for a while. An id restarts
  /// with the agent's process, so a task is told apart by `BackgroundTask.key`.
  /// Only what the log records: a stop from the agent's own UI is not in it
  /// (see `BackgroundView.derive`, which cross-checks with herdr).
  List<BackgroundTask> get backgroundTasks;

  /// The last turn of the log is over: its last message is the agent's, it
  /// stopped by itself or was interrupted, and no tool call is open. False
  /// after a message from the person, a tool result, a tool call, and when a
  /// finished background job started a new turn.
  bool get turnEnded;

  /// Drops everything learned (after `LogBatch.reset`).
  void reset();
}
