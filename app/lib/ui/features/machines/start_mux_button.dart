import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:herdr_mobile/ui/core/kit.dart';

import '../../../data/repositories/machine_connection.dart';
import '../../../data/words/error_words.dart';

/// "Start herdr" / "Start rex": brings the machine's multiplexer back where the
/// helper says it is not running, then reconnects. The one action that answers
/// "the multiplexer got killed" from wherever the person saw the failure (the
/// board's strip, the machine screen, a pane's banner), so the recovery is the
/// same gesture everywhere. The label names the machine's [Multiplexer].
///
/// Sits on a tinted panel that already carries the urgency, so it is the quiet
/// secondary kind, like [ApprovalButton]. While the start runs it shows a
/// spinner and ignores taps; a failure becomes a toast with what the host said
/// (the server did not start, the machine refused), never a silent dead end.
class StartMuxButton extends StatefulWidget {
  const StartMuxButton({super.key, required this.machine});

  final MachineConnection machine;

  @override
  State<StartMuxButton> createState() => _StartMuxButtonState();
}

class _StartMuxButtonState extends State<StartMuxButton> {
  bool _starting = false;

  Future<void> _start() async {
    if (_starting) return;
    setState(() => _starting = true);
    final toaster = Toaster.of(context);
    try {
      await widget.machine.startMux();
      // The multiplexer is up and the connection retries on its own: the strip
      // and panels repaint away. Nothing to say on success.
    } on Object catch (e) {
      if (mounted) {
        // ToastKind.failed already buzzes (Haptics.failed inside the toast).
        toaster.show(describeError(e, machine: widget.machine.profile.label), kind: ToastKind.failed);
      }
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  @override
  Widget build(BuildContext context) => AppButton(
    label: 'Start ${widget.machine.profile.backend.label}',
    icon: LucideIcons.play,
    kind: AppButtonKind.secondary,
    compact: true,
    loading: _starting,
    onPressed: _start,
  );
}
