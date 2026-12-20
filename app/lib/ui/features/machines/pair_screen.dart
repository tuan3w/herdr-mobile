import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:provider/provider.dart';

import '../../../data/models/pairing_payload.dart';
import '../../../data/repositories/machine_repository.dart';
import '../../../data/services/pairing.dart';

import 'package:herdr_mobile/ui/core/kit.dart';

import 'pair_view_model.dart';

/// What the person runs on the computer: installs `herdr-host` if it is not
/// there, then shows the QR (`tool/pair.sh`).
const pairCommand = 'curl -fsSL https://github.com/tuan3w/herdr-mobile/releases/latest/download/pair.sh | sh';

/// The same, on a machine that already has `herdr-host`: the helper names
/// itself `herdr-host` in `~/.local/bin` the first time it runs there
/// (`rust/crates/host/src/install.rs`, `link_current`).
const pairCommandInstalled = 'herdr-host pair';

/// Draws the camera and calls the callback with every code it reads. Replaced
/// in tests, which have no camera.
typedef PairScannerBuilder = Widget Function(BuildContext context, ValueChanged<String> onCode);

/// What the release clip and the screens' tests put in place of the camera and
/// of the real SSH pairing, for a [PairScreen] opened from the form (which
/// cannot be given them). Null in the app.
@visibleForTesting
PairScannerBuilder? pairScannerOverride;
@visibleForTesting
Future<PairedMachine> Function(PairingPayload)? pairRunnerOverride;

/// Scan the QR `herdr-host pair` shows (or paste its code), confirm the machine,
/// and it is added: address, user and host key from the code, a new key made on
/// this phone and put on the machine. Pops true once the machine is saved.
class PairScreen extends StatelessWidget {
  const PairScreen({super.key, @visibleForTesting this.scanner, @visibleForTesting this.viewModel});

  final PairScannerBuilder? scanner;
  final PairViewModel? viewModel;

  @override
  Widget build(BuildContext context) => ChangeNotifierProvider(
    create: (ctx) => viewModel ?? PairViewModel(repo: ctx.read<MachineRepository>(), pair: pairRunnerOverride),
    child: _Pair(scanner: scanner ?? pairScannerOverride ?? _camera),
  );
}

class _Pair extends StatefulWidget {
  const _Pair({required this.scanner});

  final PairScannerBuilder scanner;

  @override
  State<_Pair> createState() => _PairState();
}

class _PairState extends State<_Pair> {
  // A code stays in the camera's view while the sheet asks about it.
  bool _asking = false;

  // Which command is shown: the one that installs herdr-host first, or only pairs.
  bool _installed = false;

  Future<void> _offer(String text) async {
    // A scanner re-reads the same code; after the sheet, this state may be
    // gone (paired and popped), and context on a defunct State throws.
    if (!mounted || _asking) return;
    final vm = context.read<PairViewModel>();
    final code = vm.read(text);
    if (code == null) return;
    _asking = true;
    final toaster = Toaster.of(context);
    final navigator = Navigator.of(context);
    final ok = await showConfirmSheet(
      context,
      title: 'Pair with ${code.name.isEmpty ? code.addresses.first : code.name}?',
      message:
          '${code.username}@${code.addresses.join(' or ')}\n'
          'Host key ${PairingPayload.shortFingerprint(code.fingerprints.first)}\n\n'
          'The phone makes a new key for this machine and adds it to ~/.ssh/authorized_keys.',
      confirmLabel: 'Pair',
      destructive: false,
    );
    _asking = false;
    if (!ok || !mounted) return;
    if (await vm.pair(code)) {
      toaster.show('Paired with ${code.name.isEmpty ? code.addresses.first : code.name}', kind: ToastKind.success);
      navigator.pop(true);
    }
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted) return;
    final text = data?.text ?? '';
    await _offer(text);
  }

  @override
  Widget build(BuildContext context) {
    final vm = context.watch<PairViewModel>();
    final ds = context.ds;
    const gutter = EdgeInsets.symmetric(horizontal: Gap.gutter);
    return Scaffold(
      backgroundColor: ds.bg,
      body: CustomScrollView(
        slivers: [
          const SliverLargeTitle.back(title: 'Scan QR code'),
          SliverToBoxAdapter(
            child: Padding(
              padding: gutter,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // What went wrong comes first: below a camera it would be off the screen.
                  if (vm.error != null) ...[
                    StatusPanel(
                      color: ds.danger,
                      icon: LucideIcons.circleAlert,
                      title: 'Couldn’t pair',
                      message: vm.error,
                      liveRegion: true,
                    ),
                    const SizedBox(height: Gap.md),
                  ],
                  AspectRatio(
                    aspectRatio: 1,
                    child: vm.working
                        ? const _Working()
                        : ClipRRect(
                            borderRadius: BorderRadius.circular(Radii.md),
                            child: widget.scanner(context, _offer),
                          ),
                  ),
                  const SizedBox(height: Gap.lg),
                  Segmented<bool>(
                    value: _installed,
                    onChanged: (v) => setState(() => _installed = v),
                    options: const [SegmentOption(false, 'First time'), SegmentOption(true, 'Already installed')],
                  ),
                  const SizedBox(height: Gap.sm),
                  Text(
                    _installed
                        ? 'Run this on the computer and scan the QR it shows. “Command not found”? Use First time.'
                        : 'On the computer, run this and scan the QR it shows:',
                    style: Type.compact.copyWith(color: ds.textSecondary),
                  ),
                  const SizedBox(height: Gap.sm),
                  Panel(
                    child: Row(
                      children: [
                        Expanded(
                          child: SelectableText(
                            _installed ? pairCommandInstalled : pairCommand,
                            style: Mono.small.copyWith(color: ds.text),
                          ),
                        ),
                        CircleButton(
                          icon: LucideIcons.copy,
                          tooltip: 'Copy command',
                          filled: false,
                          size: CircleButton.compact,
                          onPressed: () => copyText(
                            context,
                            _installed ? pairCommandInstalled : pairCommand,
                            what: 'Command copied',
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: Gap.md),
                  AppButton(
                    label: 'Paste code',
                    icon: LucideIcons.clipboardPaste,
                    kind: AppButtonKind.secondary,
                    expand: true,
                    onPressed: vm.working ? null : _paste,
                  ),
                  SizedBox(height: MediaQuery.paddingOf(context).bottom + Gap.xl),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// While the machine is being paired the camera is off.
class _Working extends StatelessWidget {
  const _Working();

  @override
  Widget build(BuildContext context) => Panel(
    child: Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const BusySpinner(size: IconSize.nav),
          const SizedBox(height: Gap.md),
          Text('Pairing…', style: Type.row.copyWith(color: context.ds.text)),
        ],
      ),
    ),
  );
}

Widget _camera(BuildContext context, ValueChanged<String> onCode) => _Camera(onCode: onCode);

class _Camera extends StatefulWidget {
  const _Camera({required this.onCode});

  final ValueChanged<String> onCode;

  @override
  State<_Camera> createState() => _CameraState();
}

class _CameraState extends State<_Camera> {
  // Owned here, so the camera stops when this leaves the tree (while pairing).
  late final _controller = MobileScannerController(formats: const [BarcodeFormat.qrCode]);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MobileScanner(
    controller: _controller,
    onDetect: (capture) {
      for (final barcode in capture.barcodes) {
        final text = barcode.rawValue;
        if (text != null && text.startsWith('herdr-pair:')) {
          widget.onCode(text);
          return;
        }
      }
    },
    errorBuilder: (context, error) => Panel(
      child: Center(
        child: Text(
          error.errorCode == MobileScannerErrorCode.permissionDenied
              ? 'Camera access is off for this app. Allow it in the phone’s settings, or paste the code.'
              : 'The camera isn’t available. Paste the code instead.',
          textAlign: TextAlign.center,
          style: Type.compact.copyWith(color: context.ds.textSecondary),
        ),
      ),
    ),
  );
}
