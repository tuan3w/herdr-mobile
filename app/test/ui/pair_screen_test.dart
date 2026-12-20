// The pairing screen: a scanned code is shown for confirmation before anything
// is sent, a refusal says what to do and saves nothing, and a success saves the
// machine and closes. PAIR_SHOTS=1 also renders the states to PNGs (412 and
// 320 dp, light and dark, text scale 1 and 1.6) under build/pair_shots/:
//
//   PAIR_SHOTS=1 flutter test test/ui/pair_screen_test.dart
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/data/models/pairing_payload.dart';
import 'package:herdr_mobile/data/repositories/machine_repository.dart';
import 'package:herdr_mobile/data/services/pairing.dart';
import 'package:herdr_mobile/ui/core/kit.dart';
import 'package:herdr_mobile/ui/features/machines/pair_screen.dart';
import 'package:herdr_mobile/ui/features/machines/pair_view_model.dart';
import 'package:provider/provider.dart';

import '../support/memory_stores.dart';
import '../support/shot.dart';

final _seed = base64Url.encode(List.filled(32, 9)).replaceAll('=', '');
final _code =
    'herdr-pair:1:build box|dev|22|100.64.0.2,192.168.1.5|${'A' * 43}|0011223344556677|$_seed|'
    '${DateTime.utc(2099).millisecondsSinceEpoch ~/ 1000}';

const _paired = PairedMachine(
  name: 'build box',
  host: '192.168.1.5',
  port: 22,
  username: 'dev',
  fingerprint: 'SHA256:pinned',
  privateKeyPem: 'PEM',
);

Widget _scanner(BuildContext context, ValueChanged<String> onCode) => Center(
  child: Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      TextButton(onPressed: () => onCode(_code), child: const Text('scan good')),
      TextButton(onPressed: () => onCode('https://example.com'), child: const Text('scan junk')),
    ],
  ),
);

/// A home with a button that opens the pairing screen, like the form does.
Widget _home(MachineRepository repo, Future<PairedMachine> Function(PairingPayload) pair, List<bool?> results) =>
    ChangeNotifierProvider.value(
      value: repo,
      child: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () async => results.add(
                await Navigator.of(context).push<bool>(
                  MaterialPageRoute(
                    builder: (_) => PairScreen(
                      scanner: _scanner,
                      viewModel: PairViewModel(repo: repo, pair: pair),
                    ),
                  ),
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );

Future<void> _open(WidgetTester tester, Widget home) async {
  tester.view
    ..physicalSize = const Size(412, 892) * 2
    ..devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(theme: AppTheme.light(), home: home));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  late MachineRepository repo;
  // Real file reads: outside the tests' fake clock.
  setUpAll(loadAppFonts);
  setUp(() => repo = MachineRepository(profiles: MemoryProfileStore(), secrets: MemorySecretStore()));

  testWidgets('a scan is confirmed first; pairing saves the machine and closes the screen', (tester) async {
    final results = <bool?>[];
    var pairs = 0;
    await _open(
      tester,
      _home(repo, (c) async {
        pairs++;
        return _paired;
      }, results),
    );
    await tester.tap(find.text('scan good'));
    await tester.pumpAndSettle();
    // The sheet says what is about to be trusted, and nothing has run yet.
    expect(find.text('Pair with build box?'), findsOneWidget);
    expect(find.textContaining('dev@100.64.0.2 or 192.168.1.5'), findsOneWidget);
    expect(find.textContaining('SHA256:AAAA'), findsOneWidget);
    expect(pairs, 0);
    await tester.tap(find.text('Pair'));
    await tester.pumpAndSettle();
    expect(pairs, 1);
    expect(results, [true]);
    expect(repo.machines.single.hostKeyFingerprint, 'SHA256:pinned');
  });

  testWidgets('cancelling the sheet pairs nothing', (tester) async {
    var pairs = 0;
    await _open(
      tester,
      _home(repo, (c) async {
        pairs++;
        return _paired;
      }, []),
    );
    await tester.tap(find.text('scan good'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(pairs, 0);
    expect(repo.machines, isEmpty);
    expect(find.text('Scan QR code'), findsWidgets, reason: 'the screen stays for another try');
  });

  testWidgets('a refusal stays on the screen with what to do, and saves nothing', (tester) async {
    final results = <bool?>[];
    await _open(tester, _home(repo, (c) async => throw const PairingException('This code was already used.'), results));
    await tester.tap(find.text('scan good'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pair'));
    await tester.pumpAndSettle();
    expect(find.text('Couldn’t pair'), findsOneWidget);
    expect(find.text('This code was already used.'), findsOneWidget);
    expect(results, isEmpty);
    expect(repo.machines, isEmpty);
  });

  testWidgets('something that is not a pairing code says so and asks nothing', (tester) async {
    await _open(tester, _home(repo, (c) async => _paired, []));
    await tester.tap(find.text('scan junk'));
    await tester.pumpAndSettle();
    expect(find.textContaining('not a herdr pairing code'), findsOneWidget);
    expect(find.text('Pair'), findsNothing);
  });

  final on = Platform.environment['PAIR_SHOTS'] == '1';
  testWidgets('a machine that already has herdr-host gets the short command', (tester) async {
    await _open(tester, _home(repo, (c) async => _paired, []));
    expect(find.text(pairCommand), findsOneWidget);
    await tester.tap(find.text('Already installed'));
    await tester.pumpAndSettle();
    expect(find.text(pairCommandInstalled), findsOneWidget);
    expect(find.text(pairCommand), findsNothing);
  });

  group('shots', () {
    for (final (name, brightness, width, scale) in [
      ('412-light-1', Brightness.light, 412.0, 1.0),
      ('412-dark-16', Brightness.dark, 412.0, 1.6),
      ('320-light-16', Brightness.light, 320.0, 1.6),
    ]) {
      for (final state in ['scanning', 'installed', 'error', 'working']) {
        testWidgets('$state $name', (tester) async {
          Directory('build/pair_shots').createSync(recursive: true);
          final gate = Completer<PairedMachine>();
          final vm = PairViewModel(
            repo: repo,
            pair: (c) => state == 'working'
                ? gate.future
                : Future.error(
                    const PairingException(
                      'The machine did not accept the code. It may have been used or expired: run “herdr-host pair” again. '
                      'If that happens again, sshd may read keys from another file than ~/.ssh/authorized_keys.',
                    ),
                  ),
          );
          await shoot(
            tester,
            ChangeNotifierProvider.value(
              value: repo,
              child: PairScreen(
                scanner: (ctx, on) => const ColoredBox(color: Color(0xFF222222)),
                viewModel: vm,
              ),
            ),
            'build/pair_shots/$state-$name.png',
            brightness: brightness,
            size: Size(width, 892),
            wrap: (app) => MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(scale)),
              child: app,
            ),
            pump: (t) async {
              if (state == 'scanning') return;
              if (state == 'installed') {
                await t.tap(find.text('Already installed'));
                await t.pump(const Duration(milliseconds: 300));
                return;
              }
              final code = vm.read(_code)!;
              unawaited(vm.pair(code));
              await t.pump(const Duration(milliseconds: 100));
            },
          );
          gate.complete(_paired);
        });
      }
    }
  }, skip: !on ? 'PAIR_SHOTS=1 renders them' : false);
}
