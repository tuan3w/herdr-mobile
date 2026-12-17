import 'package:flutter/material.dart';

import '../../data/models/herdr_models.dart';
import '../../data/repositories/machine_connection.dart';
import 'tokens.dart';

/// Colour per agent status. [color] is for shapes (>= 3:1); [textColor] is for
/// words ("Needs you", counts) and reaches 4.5:1.
extension AgentStatusColor on AgentStatus {
  Color color(Ds ds) => switch (this) {
    AgentStatus.blocked => ds.blocked,
    AgentStatus.working => ds.working,
    AgentStatus.done => ds.done,
    AgentStatus.idle || AgentStatus.unknown => ds.textTertiary,
  };

  Color textColor(Ds ds) => switch (this) {
    AgentStatus.blocked => ds.blockedText,
    _ => ds.textSecondary,
  };

  String get label => switch (this) {
    AgentStatus.blocked => 'Needs you',
    AgentStatus.working => 'Working',
    AgentStatus.done => 'Done',
    AgentStatus.idle => 'Idle',
    AgentStatus.unknown => 'Unknown',
  };
}

/// Colour per connection state. [color] is for the dot and a state's panel;
/// [textColor] is for the status line (only states that need the person are
/// tinted). Online has no colour: a green dot on every healthy machine was
/// decoration that competed with what needs the person, and the absence of
/// a problem is not news.
extension LinkStateColor on LinkState {
  Color color(Ds ds) => switch (this) {
    LinkState.online => ds.textTertiary,
    LinkState.connecting || LinkState.reconnecting => ds.working,
    LinkState.attention || LinkState.approval => ds.blocked,
    LinkState.disabled || LinkState.offline => ds.textTertiary,
  };

  Color textColor(Ds ds) => switch (this) {
    LinkState.attention || LinkState.approval => ds.blockedText,
    _ => ds.textSecondary,
  };

  String get label => switch (this) {
    LinkState.online => 'Online',
    LinkState.connecting => 'Connecting…',
    LinkState.reconnecting => 'Reconnecting…',
    LinkState.attention => 'Needs attention',
    LinkState.disabled => 'Disabled',
    LinkState.offline => 'Offline',
    LinkState.approval => 'Waiting for approval',
  };
}

/// A status said in a word, the one status mark: `needs you`, `working`,
/// `done`, `idle`, `failed`, `cancelled`. Squares for each status were one
/// more thing to learn and read as checkboxes (owner, 2026-12-17), so the
/// word says it. Only needs you is loud (blocked text, `Mono.factStrong`) and failed is in
/// the danger tone; the rest stay quiet.
class StatusWord extends StatelessWidget {
  const StatusWord({super.key, required AgentStatus this.status, this.dim = false}) : _ended = null;

  /// A call, run or plan step that ended without being done.
  const StatusWord.failed({super.key, this.dim = false}) : status = null, _ended = 'failed';
  const StatusWord.cancelled({super.key, this.dim = false}) : status = null, _ended = 'cancelled';

  final AgentStatus? status;
  final String? _ended;

  /// Stale: one tone quieter, never louder.
  final bool dim;

  bool get isFailed => _ended == 'failed';

  /// The word, also for a screen reader.
  String get word => _ended ?? status!.word;

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final loud = !dim && status == AgentStatus.blocked;
    final color = dim
        ? ds.textTertiary
        : isFailed
        ? ds.dangerText
        : loud
        ? ds.blockedText
        : status == AgentStatus.working
        ? ds.textSecondary
        : ds.textTertiary;
    return Text(word, maxLines: 1, softWrap: false, style: (loud ? Mono.factStrong : Mono.fact).copyWith(color: color));
  }
}

/// [AgentStatus] as the word [StatusWord] draws: lower case, a fact.
extension AgentStatusWord on AgentStatus {
  String get word => switch (this) {
    AgentStatus.blocked => 'needs you',
    AgentStatus.working => 'working',
    AgentStatus.done => 'done',
    AgentStatus.idle => 'idle',
    AgentStatus.unknown => 'unknown',
  };
}

/// Notion-style icon tile: a glyph on a softly tinted rounded square.
class IconTile extends StatelessWidget {
  const IconTile({super.key, required this.icon, this.color, this.size = 32});

  final IconData icon;

  /// Tint; defaults to the secondary text colour (neutral tile).
  final Color? color;
  final double size;

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final tint = color ?? ds.textSecondary;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: ds.wash(tint), borderRadius: BorderRadius.circular(Radii.xs)),
      alignment: Alignment.center,
      child: Icon(icon, size: size * 0.56, color: tint),
    );
  }
}
