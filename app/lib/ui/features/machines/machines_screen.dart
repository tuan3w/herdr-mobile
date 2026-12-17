import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../../data/models/herdr_models.dart' show AgentStatus;
import '../../../data/repositories/attention_set.dart';
import '../../../data/repositories/fleet_repository.dart';
import '../../../data/repositories/machine_connection.dart';
import '../../../data/repositories/machine_repository.dart';
import '../../../data/words/plural.dart';
import '../agents/agents_grouping.dart' show worstLinkState;
import 'approval_button.dart';
import 'start_mux_button.dart';

import 'package:herdr_mobile/ui/core/kit.dart';

import 'machine_form_screen.dart';
import 'machine_offer.dart';
import 'machine_removal.dart';
import 'machine_screen.dart';

class MachinesScreen extends StatelessWidget {
  const MachinesScreen({super.key});

  @override
  Widget build(BuildContext context) {
    // Only *which* machines exist decides this list. Connection updates (an
    // agent's status changing on one machine) are heard by that machine's own
    // row, so a busy fleet never rebuilds the rest of the screen.
    return Selector<FleetRepository, List<MachineConnection>>(
      selector: (_, fleet) => fleet.connections,
      shouldRebuild: (a, b) => !listEquals(a, b),
      builder: (context, connections, _) => _Sections(connections: connections),
    );
  }
}

/// The page, with the machines grouped by computer. Rebuilt only when a
/// machine goes on or offline (the band's count), so a busy machine still
/// rebuilds just its own row.
class _Sections extends StatefulWidget {
  const _Sections({required this.connections});

  final List<MachineConnection> connections;

  @override
  State<_Sections> createState() => _SectionsState();
}

class _SectionsState extends State<_Sections> {
  late Listenable _links;
  late List<bool> _online;

  // Only a live link: connecting and reconnecting are not online yet, and
  // counting them said `7 of 7 online` while three were retrying.
  static bool _up(MachineConnection c) => c.state == LinkState.online;

  @override
  void initState() {
    super.initState();
    _listen();
  }

  @override
  void didUpdateWidget(_Sections old) {
    super.didUpdateWidget(old);
    if (listEquals(old.connections, widget.connections)) return;
    _links.removeListener(_changed);
    _listen();
  }

  void _listen() {
    _online = [for (final c in widget.connections) _up(c)];
    _links = Listenable.merge(widget.connections)..addListener(_changed);
  }

  void _changed() {
    final now = [for (final c in widget.connections) _up(c)];
    if (!listEquals(now, _online)) setState(() => _online = now);
  }

  @override
  void dispose() {
    _links.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final connections = widget.connections;
    final count = connections.length;
    final upCount = _online.where((u) => u).length;
    // Switched off is the person's choice, not a fault: Retry all leaves those alone.
    final stuck = [
      for (final (i, c) in connections.indexed)
        if (!_online[i] && c.profile.enabled) c,
    ];
    // Grouped by the computer they run on (WSL distros of one PC, a Mac and
    // its VMs), in the list's order: what fails together sits together
    // (owner decision, redesign 2026-12). No headers when no computer holds
    // two machines: a header per row says nothing.
    final byComputer = <String, List<MachineConnection>>{};
    for (final c in connections) {
      (byComputer[c.profile.computer ?? c.profile.label] ??= []).add(c);
    }
    final grouped = byComputer.values.any((g) => g.length > 1);
    // A machine alone on its computer goes first, unheaded: a header of one
    // repeated its own name.
    final alone = [
      for (final g in byComputer.values)
        if (g.length == 1) g.single,
    ];
    Widget rows(List<MachineConnection> list) => SliverList.builder(
      itemCount: list.length,
      itemBuilder: (_, i) => _MachineRow(key: ValueKey(list[i].profile.id), machine: list[i]),
    );
    return Scaffold(
      backgroundColor: ds.bg,
      body: AppRefresh(
        onRefresh: context.read<FleetRepository>().retryAll,
        edgeOffset: SliverLargeTitle.extent(context),
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            // A page over home, opened from its header: the back gesture returns there.
            SliverLargeTitle(
              title: 'Machines',
              subtitle: Text(
                count == 0
                    ? 'None yet'
                    : upCount == count
                    ? countOf(count, 'machine')
                    : '$upCount of $count online',
                style: Type.secondary.copyWith(color: ds.textSecondary),
              ),
              actions: [
                CircleButton(icon: LucideIcons.plus, tooltip: 'Add machine', onPressed: () => openMachineForm(context)),
              ],
            ),
            if (count == 0)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Padding(
                  padding: EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
                  child: EmptyState(
                    icon: HerdrIcons.machines,
                    title: 'No machines yet',
                    message:
                        'Add a machine that runs herdr, rex or herdr-core. You can connect as many as '
                        'you like and see them all together.',
                    action: AppButton(
                      label: 'Add machine',
                      icon: LucideIcons.plus,
                      onPressed: () => openMachineForm(context),
                    ),
                  ),
                ),
              )
            else ...[
              // One answer for several down at once; each row keeps its own Retry for one.
              if (stuck.length > 1)
                SliverToBoxAdapter(
                  child: StatusStrip(
                    band: true,
                    color: worstLinkState(stuck.map((c) => c.state)).color(ds),
                    leading: LinkDot(state: worstLinkState(stuck.map((c) => c.state))),
                    title: '${countOf(stuck.length, 'machine')} not connected',
                    action: AppButton(
                      label: 'Retry all',
                      kind: AppButtonKind.secondary,
                      compact: true,
                      onPressed: () {
                        for (final c in stuck) {
                          c.retry();
                        }
                      },
                    ),
                  ),
                ),
              if (!grouped)
                rows(connections)
              else ...[
                if (alone.isNotEmpty) rows(alone),
                for (final MapEntry(key: computer, value: group) in byComputer.entries)
                  if (group.length > 1) ...[
                    SliverToBoxAdapter(
                      child: SectionLabel(label: computer, count: group.length),
                    ),
                    rows(group),
                  ],
              ],
              const SliverToBoxAdapter(child: MachineOfferRows()),
              SliverToBoxAdapter(child: SizedBox(height: MediaQuery.paddingOf(context).bottom + Gap.xl)),
            ],
          ],
        ),
      ),
    );
  }
}

/// One machine: the name in Martian, what it runs, and its link as a word on
/// the right (Unslop's Machines: a word reads where a dot had to be learned).
/// It is a local row because the problem panel sits under the text, which
/// [ListRow] cannot express.
class _MachineRow extends StatelessWidget {
  const _MachineRow({super.key, required this.machine});

  final MachineConnection machine;

  static const _inset = PressRow.inset;

  /// The link in one short word, loud only when it needs the person.
  static (String, Color) _word(Ds ds, LinkState state) => switch (state) {
    LinkState.online => ('live', ds.textMuted),
    LinkState.connecting => ('connecting', ds.working),
    LinkState.reconnecting => ('reconnecting', ds.working),
    LinkState.attention => ('attention', ds.blockedText),
    LinkState.approval => ('approve', ds.blockedText),
    LinkState.offline => ('offline', ds.textTertiary),
    LinkState.disabled => ('off', ds.textTertiary),
  };

  void _open(BuildContext context) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => MachineScreen(machine: machine)));

  void _menu(BuildContext context) {
    final repo = context.read<MachineRepository>();
    final p = machine.profile;
    showActionSheet(
      context,
      title: p.label,
      actions: [
        SheetAction(
          label: 'Edit',
          icon: LucideIcons.pencil,
          onTap: () => openMachineForm(context, existing: p),
        ),
        SheetAction(
          label: p.enabled ? 'Disable' : 'Enable',
          icon: p.enabled ? LucideIcons.powerOff : LucideIcons.power,
          onTap: () => repo.save(p.copyWith(enabled: !p.enabled)),
        ),
        SheetAction(
          label: 'Remove',
          icon: LucideIcons.trash2,
          destructive: true,
          onTap: () => confirmRemoveMachine(context, p),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) =>
      ListenableBuilder(listenable: machine, builder: (context, _) => _content(context));

  Widget _content(BuildContext context) {
    final ds = context.ds;
    final p = machine.profile;
    final state = machine.state;
    // The same "needs you" as the board and the notifications: reachable panes and
    // agent sessions of this machine. An offline machine's last-known waits
    // are not counted; its status line says it is offline.
    final waiting = context.select<AttentionSet, int>((a) => a.needsYouOn(p.id));
    final problem = state == LinkState.attention || state == LinkState.reconnecting;
    final approval = machine.approvalUrl;
    final changed = hostKeyChanged(machine);
    const indent = Gap.gutter;
    final (word, wordInk) = _word(ds, state);

    final semantic = [p.label, state.label, if (waiting > 0) needYou(waiting)].join(', ');

    // "Enable" sits beside the text when there is room, under it on a narrow
    // phone or with large system text (it would squeeze the name to nothing).
    final roomy = MediaQuery.sizeOf(context).width >= 340 && MediaQuery.textScalerOf(context).scale(14) <= 18;
    final enable = AppButton(
      label: 'Enable',
      kind: AppButtonKind.secondary,
      compact: true,
      onPressed: () => context.read<MachineRepository>().save(p.copyWith(enabled: true)),
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        PressRow(
          // A disabled machine has nothing to open: the tap offers the menu,
          // where Enable is.
          onTap: p.enabled ? () => _open(context) : () => _menu(context),
          onLongPress: () => _menu(context),
          semanticLabel: semantic,
          padding: const EdgeInsets.fromLTRB(Gap.gutter - _inset, Gap.md, Gap.gutter - _inset - Gap.sm, Gap.md),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      p.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      // A machine that is switched off is quiet, not broken:
                      // a softer title, no warning colour, no dimming.
                      style: Mono.name.copyWith(color: p.enabled ? ds.text : ds.textSecondary),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: Gap.hair),
                      // On a narrow phone or with large text the word leads this line, so the name keeps the width.
                      child: _Subtitle(machine: machine, word: roomy ? null : (word, wordInk)),
                    ),
                  ],
                ),
              ),
              // Status as a shape first: the needs-you glyph with its count,
              // as on the board's filter chip (a bare number read as unread).
              if (waiting > 0) ...[
                const SizedBox(width: Gap.sm),
                const StatusGlyph(status: AgentStatus.blocked, size: IconSize.inline),
                const SizedBox(width: Gap.xs),
                Text(waiting > 99 ? '99+' : '$waiting', style: Type.count.copyWith(color: ds.blockedText)),
              ],
              if (roomy) ...[const SizedBox(width: Gap.sm), Text(word, style: Mono.fact.copyWith(color: wordInk))],
              if (!p.enabled && roomy) ...[const SizedBox(width: Gap.sm), enable],
              const SizedBox(width: Gap.xs),
              CircleButton(
                icon: LucideIcons.ellipsis,
                tooltip: 'More options for ${p.label}',
                filled: false,
                size: CircleButton.compact,
                onPressed: () => _menu(context),
              ),
            ],
          ),
        ),
        if (!p.enabled && !roomy)
          Padding(
            padding: const EdgeInsets.only(left: indent, right: Gap.gutter, bottom: Gap.md),
            child: Align(alignment: Alignment.centerLeft, child: enable),
          ),
        if (machine.muxDown)
          Padding(
            padding: const EdgeInsets.only(left: indent, right: Gap.gutter, bottom: Gap.md),
            child: StatusPanel(
              color: state.color(ds),
              message: '${p.backend.label} isn’t running on this machine. Start it to bring the agents back.',
              trailing: StartMuxButton(machine: machine),
            ),
          )
        else if (problem && machine.error != null)
          Padding(
            padding: const EdgeInsets.only(left: indent, right: Gap.gutter, bottom: Gap.md),
            child: StatusPanel(
              color: state.color(ds),
              message: machine.error,
              // A changed host key is not cured by trying again: the way out is Remove, under
              // the whole sentence (it says when to use it, and must not be cut to make room).
              messageMaxLines: changed ? null : 3,
              trailing: changed
                  ? null
                  : AppButton(label: 'Retry', kind: AppButtonKind.secondary, compact: true, onPressed: machine.retry),
              footer: changed
                  ? Align(
                      alignment: Alignment.centerLeft,
                      child: AppButton(
                        label: 'Remove',
                        kind: AppButtonKind.secondary,
                        compact: true,
                        onPressed: () => confirmRemoveMachine(context, p),
                      ),
                    )
                  : null,
            ),
          ),
        if (approval != null)
          Padding(
            padding: const EdgeInsets.only(left: indent, right: Gap.gutter, bottom: Gap.md),
            child: StatusPanel(
              color: ds.blocked,
              message: 'Tailscale needs you to approve this sign-in.',
              footer: Align(
                alignment: Alignment.centerLeft,
                child: ApprovalButton(url: approval),
              ),
            ),
          ),
        const Hairline(indent: indent),
      ],
    );
  }
}

/// The row's second line: how many agents when online (the state word on the
/// right says the rest); then the address, cut in the middle so its end (the host's
/// domain) and its start (the user and the machine's name) both stay.
class _Subtitle extends StatelessWidget {
  const _Subtitle({required this.machine, this.word});

  final MachineConnection machine;

  /// The link's word and ink, first on the line when the row has no room for it on the right.
  final (String, Color)? word;

  /// Characters of the address kept whole at its end.
  static const _tailKept = 12;

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final p = machine.profile;
    final state = machine.state;
    final agents = machine.agentPanes.length;
    final count = state == LinkState.online ? (agents == 0 ? 'No agents' : countOf(agents, 'agent')) : null;
    final word = this.word;
    final wordStyle = word == null ? null : Mono.fact.copyWith(color: word.$2);
    final address = '${p.username}@${p.host}${p.port == 22 ? '' : ':${p.port}'}';
    final style = Type.secondary.copyWith(color: ds.textMuted);

    final scaler = MediaQuery.textScalerOf(context);
    return LayoutBuilder(
      builder: (context, box) {
        // The count comes first and is cut last; the address gives way
        // from its middle, and goes when even its end has no room.
        final room =
            box.maxWidth -
            (word == null ? 0 : _width(word.$1, wordStyle!, scaler)) -
            _width([if (word != null) '', ?count, ''].join(' · '), style, scaler);
        final shown = middleCut(address, room, (t) => _width(t, style, scaler), tailKept: _tailKept);
        return Text.rich(
          TextSpan(
            style: style,
            children: [
              if (word != null) TextSpan(text: word.$1, style: wordStyle),
              if (count != null) TextSpan(text: word == null ? count : ' · $count'),
              if (shown != null) TextSpan(text: word == null && count == null ? shown : ' · $shown'),
            ],
          ),
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.ellipsis,
        );
      },
    );
  }

  static double _width(String text, TextStyle style, TextScaler scaler) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
      maxLines: 1,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }
}

/// [text] as it fits [room] by [width]: whole when it fits, else its start
/// and its last [tailKept] characters joined by `…`, keeping as much of the
/// start as fits; null when not even `…` and the end fit.
///
/// One string, measured whole. The address used to be two texts side by
/// side, the start ellipsized in a flexible box: the box kept its full width
/// after the cut, which left a gap before the end (`maya@studio-…   l1a2b.ts.net`).
@visibleForTesting
String? middleCut(String text, double room, double Function(String) width, {required int tailKept}) {
  if (width(text) <= room) return text;
  if (text.length <= tailKept) return null;
  final tail = text.substring(text.length - tailKept);
  if (width('…$tail') > room) return null;
  // The longest start that fits: widths grow with the start's length.
  var lo = 0, hi = text.length - tailKept;
  while (lo < hi) {
    final mid = (lo + hi + 1) ~/ 2;
    if (width('${text.substring(0, mid)}…$tail') <= room) {
      lo = mid;
    } else {
      hi = mid - 1;
    }
  }
  return '${text.substring(0, lo)}…$tail';
}
