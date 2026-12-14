import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../data/acp/acp_models.dart';
import '../../../data/decision/mode_danger.dart';
import '../../../data/decision/session_chips.dart';
import '../../../data/repositories/agent_session.dart';
import '../../../data/words/plural.dart';

import 'package:herdr_mobile/ui/core/kit.dart';

import 'session_bar.dart' show showSessionSettings;
import 'session_select.dart';

/// Mode and model of the session as one quiet row above the composer
/// ([maxSessionChips]), and `+N` for the rest (effort, switches), until the
/// person writes the first message: they are chosen when a chat opens and
/// rarely changed after. A tap on a setting opens the settings sheet on that
/// setting's choices; `+N` opens the sheet. Once the person has written, the
/// row keeps only a dangerous mode ([SessionChips.standing]) and
/// takes no room otherwise.
///
/// A dangerous mode keeps the danger tint (a triangle and its name, not only
/// the colour) for as long as it is active, so it is the first chip; an
/// elevated one is neutral with a quiet shield. The row takes no room when the
/// agent offers nothing to show, and no tap while the session is not live (the
/// chips still say what it was left in). It selects the options and modes
/// only, so a streaming answer rebuilds nothing here, and the composer leaves
/// it out in the compact layout.
///
/// A pick does not raise the keyboard: the person changed a setting, often to
/// glance at the agent and leave, and the keyboard would cover the transcript
/// they came to read. The field is one tap away.
class SessionChipsRow extends StatelessWidget {
  const SessionChipsRow({super.key, required this.session});

  final AgentSessionView session;

  @override
  Widget build(BuildContext context) => SessionSelect<(List<ConfigOption>, ModeState?, AgentLink, bool)>(
    session: session,
    select: (s) => (s.state.configOptions, s.state.modes, s.link, hasUserMessage(s.state)),
    builder: (context, selected) {
      final chips = sessionChipsOf(session.state);
      if (chips.all.isEmpty) return const SizedBox.shrink();
      final live = selected.$3 == AgentLink.live;
      // Before the first message: mode, model and `+N`, to choose. After it:
      // only a dangerous mode; the rest is in the `…` sheet.
      final fresh = !selected.$4;
      final standing = fresh ? chips.shown : chips.standing;
      if (standing.isEmpty) return const SizedBox.shrink();
      // Danger first: the one chip that must never scroll out of sight.
      final shown = [...standing.where((c) => c.isRisky), ...standing.where((c) => !c.isRisky)];
      final overflow = fresh ? chips.overflow : 0;
      final more = overflow == 0
          ? null
          : AppChip(
              label: '+$overflow',
              semanticLabel: '$overflow more ${plural(overflow, 'setting')}',
              onTap: live ? () => unawaited(showSessionSettings(context, session)) : null,
            );
      final maxWidth = AppChip.maxRowWidth(context);
      return SizedBox(
        height: AppChip.height,
        // A few chips, all built (a screen reader meets every one): a Row in a
        // sideways scroll, not a lazy list. A long mode or model name can
        // outgrow the phone's width, so the row scrolls and `+N` stays pinned
        // beside it.
        child: Row(
          children: [
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final (i, chip) in shown.indexed) ...[
                      if (i > 0) const SizedBox(width: Gap.sm),
                      // A long label ends in an ellipsis, except a dangerous
                      // mode: its words are the warning, the row scrolls.
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: chip.risk == ModeRisk.dangerous ? double.infinity : maxWidth,
                        ),
                        child: _ChipView(chip: chip, session: session, live: live),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            if (more != null) ...[const SizedBox(width: Gap.sm), more],
          ],
        ),
      );
    },
  );
}

class _ChipView extends StatelessWidget {
  const _ChipView({required this.chip, required this.session, required this.live});

  final SessionChip chip;
  final AgentSessionView session;
  final bool live;

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    Widget icon(IconData data, Color color) => Icon(data, size: IconSize.inline, color: color);
    switch (chip.kind) {
      case SessionChipKind.mode:
        return switch (chip.risk) {
          ModeRisk.dangerous => AppChip(
            label: chip.label,
            tint: ds.dangerText,
            leading: icon(LucideIcons.triangleAlert, ds.dangerText),
            semanticLabel: _said('${chip.title}: ${chip.label}, dangerous'),
            onTap: _open(context),
          ),
          ModeRisk.elevated => AppChip(
            label: chip.label,
            leading: icon(LucideIcons.shieldHalf, ds.textSecondary),
            semanticLabel: _said('${chip.title}: ${chip.label}, elevated'),
            onTap: _open(context),
          ),
          ModeRisk.none => AppChip(
            label: chip.label,
            semanticLabel: '${chip.title}: ${chip.label}',
            onTap: _open(context),
          ),
        };
      case SessionChipKind.model:
        return AppChip(
          label: chip.label,
          leading: icon(LucideIcons.cpu, ds.textSecondary),
          semanticLabel: '${chip.title}: ${chip.label}',
          onTap: _open(context),
        );
      case SessionChipKind.effort:
        return AppChip(
          label: chip.label,
          leading: icon(LucideIcons.brain, ds.textSecondary),
          semanticLabel: '${chip.title}: ${chip.label}',
          onTap: _open(context),
        );
      case SessionChipKind.toggle:
        final on = chip.on == true;
        return AppChip(
          label: chip.label,
          selected: on,
          leading: on ? icon(LucideIcons.check, ds.text) : null,
          semanticLabel: '${chip.title}, ${on ? 'on' : 'off'}',
          onTap: live ? () => unawaited(session.setConfigOption(chip.settingId, !on)) : null,
        );
      case SessionChipKind.other:
        return AppChip(label: chip.label, onTap: _open(context));
    }
  }

  /// The words of a risky mode, with why.
  String _said(String head) => chip.reason == null ? head : '$head. ${chip.reason}';

  VoidCallback? _open(BuildContext context) =>
      live ? () => unawaited(showSessionSettings(context, session, at: chip)) : null;
}
