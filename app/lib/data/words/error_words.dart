import 'dart:async';

import '../host/host_link.dart';
import '../host/host_ports.dart';
import '../models/machine_profile.dart';
import '../services/herdr_transport.dart';

/// The one sentence a failure becomes for the person: what happened, then what
/// to do. Never a type name, an error code or a raw `toString()`; those belong
/// in logs. [machine] names the machine when the failure is about reaching it.
///
/// - A herdr error: its own message (herdr writes those for people), or a
///   sentence for a code it is known by.
/// - A host helper error ([HostException], [HostUnsupported]): its message,
///   because the helper writes those for people too ("rex is not installed",
///   the pinned-socket refusal) — a Retry that can never work must not be
///   suggested for it.
/// - A fatal transport failure (bad credentials, changed host key, no bridge):
///   its message, because it already says what the person must change.
/// - Any other transport failure or a timeout: no connection or no answer;
///   Retry is the next step. Worded so it also reads after a prefix such as
///   `Couldn’t send:`.
/// - Anything else: a fixed sentence.
String describeError(Object error, {String? machine}) {
  final name = machine == null || machine.isEmpty ? 'the machine' : machine;
  return switch (error) {
    HostException(:final message) when message.trim().isNotEmpty => message.trim(),
    HostUnsupported(:final reason) when reason.trim().isNotEmpty => reason.trim(),
    HerdrApiException(:final code, :final message) => _apiWords(code, message, name),
    HerdrTransportException(:final message, :final fatal, :final plain)
        when (fatal || plain) && message.trim().isNotEmpty =>
      message,
    HerdrTransportException() => 'No connection to $name. Check it’s online, then Retry.',
    TimeoutException() => 'No answer from $name in time. Retry.',
    _ => 'Something unexpected stopped this. Retry.',
  };
}

String _apiWords(String code, String message, String name) {
  switch (code) {
    case 'pane_not_found':
      return 'That pane is gone. Go back to the board.';
    case 'workspace_not_found':
      return 'That workspace is gone. Go back to the board.';
    case 'tab_not_found':
      return 'That tab is gone. Go back to the board.';
    // `agent.prompt` refusals: herdr checks them as it types the message.
    case 'agent_blocked':
      return 'The agent is waiting for an answer, so the message wasn’t sent. Answer it first.';
    case 'agent_not_ready':
      return 'The agent isn’t at its prompt, so the message wasn’t sent.';
    case 'agent_not_found':
      return 'No agent runs in that pane any more, so the message wasn’t sent.';
  }
  final text = message.trim();
  // herdr's own words, unless it sent nothing or a placeholder.
  if (text.isEmpty || text == 'unknown error') return '$name refused that. Retry.';
  return text;
}

/// What a machine says when it cannot do [what]. herdr is too old, so [herdr]
/// (the site's own sentence, which says what to update) is shown as it was;
/// rex and herdr-core never have it, so there is nothing to update and the answer is short.
/// Why a parameter and not one sentence: each site says what it was doing.
String unsupportedOn(Multiplexer backend, String what, {required String herdr}) =>
    backend.hasBridge ? herdr : '${backend.sentenceLabel} doesn’t offer $what.';
