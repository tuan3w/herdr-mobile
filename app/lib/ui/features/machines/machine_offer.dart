import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../../data/repositories/machine_offers.dart';
import '../../../data/words/error_words.dart';
import '../../../data/words/plural.dart';

import 'package:herdr_mobile/ui/core/kit.dart';

/// The quiet rows that end the machine list: `Add 5 machines from ubuntu`,
/// one per machine whose herdr-core knows machines this phone lacks. Nothing
/// when there are none (or no [MachineOffers] above, as in a test).
class MachineOfferRows extends StatelessWidget {
  const MachineOfferRows({super.key});

  @override
  Widget build(BuildContext context) {
    final MachineOffers offers;
    try {
      offers = Provider.of<MachineOffers>(context, listen: false);
    } on ProviderNotFoundException {
      return const SizedBox.shrink();
    }
    return ListenableBuilder(
      listenable: offers,
      builder: (context, _) {
        final ds = context.ds;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final offer in offers.offers)
              PressRow(
                onTap: () => showMachineOffer(context, offers, offer),
                padding: const EdgeInsets.symmetric(horizontal: Gap.gutter - PressRow.inset, vertical: Gap.md),
                child: Row(
                  children: [
                    // The plus sits in the machines' link-dot column, the words on their names.
                    SizedBox(
                      width: RowMetrics.leadingExtent,
                      child: Icon(
                        LucideIcons.plus,
                        size: IconSize.lead,
                        color: offer.machines.isEmpty ? ds.textSecondary : ds.accentText,
                      ),
                    ),
                    const SizedBox(width: RowMetrics.gap),
                    Expanded(
                      child: Text(
                        offer.machines.isEmpty
                            ? '${countOf(offer.declined.length, 'machine')} you skipped on ${offer.source.label}'
                            : 'Add ${countOf(offer.machines.length, 'machine')} from ${offer.source.label}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Type.labelStrong.copyWith(
                          color: offer.machines.isEmpty ? ds.textSecondary : ds.accentText,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}

/// The confirm sheet: every machine [offer] lists with its address, all
/// ticked, the ones turned down before unticked, the ones that cannot be added
/// shown with why. Add adds the ticked ones and unticks the rest next time;
/// `Don't offer these` adds nothing.
Future<void> showMachineOffer(BuildContext context, MachineOffers offers, MachineOffer offer) => showAppSheet<void>(
  context,
  builder: (ctx) => _OfferSheet(offers: offers, offer: offer),
);

class _OfferSheet extends StatefulWidget {
  const _OfferSheet({required this.offers, required this.offer});

  final MachineOffers offers;
  final MachineOffer offer;

  @override
  State<_OfferSheet> createState() => _OfferSheetState();
}

class _OfferSheetState extends State<_OfferSheet> {
  late final Set<String> _picked = {for (final m in widget.offer.machines) m.key};
  bool _adding = false;

  Future<void> _add() async {
    final toaster = Toaster.of(context);
    final nav = Navigator.of(context);
    setState(() => _adding = true);
    try {
      final n = await widget.offers.add(widget.offer, _picked);
      nav.pop();
      toaster.show('Added ${countOf(n, 'machine')}');
    } on Object catch (e) {
      if (mounted) setState(() => _adding = false);
      toaster.show(describeError(e), kind: ToastKind.failed);
    }
  }

  Future<void> _decline() async {
    Navigator.of(context).pop();
    await widget.offers.decline([for (final m in widget.offer.machines) m.key]);
  }

  @override
  Widget build(BuildContext context) {
    final ds = context.ds;
    final offer = widget.offer;
    final source = offer.source.label;
    final n = _picked.length;
    return SheetScaffold(
      title: 'Machines on $source',
      kind: SheetKind.list,
      bleed: true,
      actions: [
        AppButton(
          label: n == 0 ? 'Add machines' : 'Add ${countOf(n, 'machine')}',
          loading: _adding,
          onPressed: n == 0 || _adding ? null : _add,
        ),
        if (offer.machines.isNotEmpty)
          AppButton(label: 'Don’t offer these', kind: AppButtonKind.ghost, onPressed: _adding ? null : _decline),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: Gap.gutter, right: Gap.gutter, bottom: Gap.sm),
            child: Text(
              'Machines $source already knows. This phone signs in with $source’s key, so each must accept it.',
              style: Type.secondary.copyWith(color: ds.textSecondary),
            ),
          ),
          for (final m in [...offer.machines, ...offer.declined])
            ListRow(
              title: m.name,
              subtitle: m.address,
              subtitleMaxLines: 2,
              leading: SelectMark(selected: _picked.contains(m.key), shape: SelectMarkShape.square),
              onTap: _adding
                  ? null
                  : () => setState(() => _picked.contains(m.key) ? _picked.remove(m.key) : _picked.add(m.key)),
              semanticLabel: '${m.name}, ${m.address}, ${_picked.contains(m.key) ? 'selected' : 'not selected'}',
            ),
          // Never a dead end: what cannot be added stays, with why.
          for (final m in offer.unavailable)
            ListRow(
              title: m.name,
              subtitle: '${m.host} · ${m.reason}',
              subtitleColor: ds.textMuted,
              leading: Icon(LucideIcons.ban, size: IconSize.lead, color: ds.textMuted),
            ),
        ],
      ),
    );
  }
}
