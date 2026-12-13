// The machine form for a machine that runs rex: the choice sits under Advanced,
// herdr stays the default, and rex asks for what it needs (a socket path only
// when rex is not at its default place) and for nothing it does not use.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/data/models/machine_profile.dart';
import 'package:herdr_mobile/data/repositories/machine_repository.dart';
import 'package:herdr_mobile/data/services/herdr_transport.dart';
import 'package:herdr_mobile/ui/core/kit.dart';
import 'package:herdr_mobile/ui/features/machines/machine_form_screen.dart';
import 'package:herdr_mobile/ui/features/machines/machine_form_view_model.dart';
import 'package:provider/provider.dart';

import '../support/fake_transport.dart';
import '../support/memory_stores.dart';

HerdrTransport _noTransport(
  MachineProfile profile,
  MachineSecrets secrets,
  void Function(String) onPin,
  void Function(String) onNotice,
) => throw StateError('this test never opens a connection');

Future<void> _flush(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    for (var j = 0; j < 30; j++) {
      await Future<void>.value();
    }
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<MachineRepository> _pump(WidgetTester tester, {TransportFactory transportFactory = _noTransport}) async {
  final repo = MachineRepository(profiles: MemoryProfileStore(), secrets: MemorySecretStore());
  await repo.load();
  tester.view
    ..physicalSize = const Size(360, 740) * 2
    ..devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider<TransportFactory>.value(value: transportFactory),
        ChangeNotifierProvider.value(value: repo),
      ],
      child: MaterialApp(restorationScopeId: 'test', theme: AppTheme.light(), home: const MachineFormScreen()),
    ),
  );
  await _flush(tester);
  return repo;
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await _flush(tester);
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await _flush(tester);
}

Future<void> _fillMachine(WidgetTester tester) async {
  await tester.enterText(find.byType(TextFormField).at(1), 'box.example');
  await tester.enterText(find.byType(TextFormField).at(3), 'me');
  await _tap(tester, find.text('Tailscale'));
}

Future<void> _chooseRex(WidgetTester tester) async {
  await _tap(tester, find.text('Advanced'));
  await _tap(tester, find.text('rex'));
}

void main() {
  testWidgets('a new machine runs herdr: its session field is there and rex says nothing', (tester) async {
    await _pump(tester);
    await _tap(tester, find.text('Advanced'));
    expect(find.text('Runs'), findsOneWidget);
    expect(find.text('herdr session'), findsOneWidget);
    expect(find.text('Rex socket path (optional)'), findsNothing);
    expect(find.textContaining('herdr is reached over SSH'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('choosing rex swaps the herdr session for rex\'s socket, and the words follow', (tester) async {
    await _pump(tester);
    await _chooseRex(tester);
    expect(find.text('herdr session'), findsNothing, reason: 'rex has no session to name');
    expect(find.text('Rex socket path (optional)'), findsOneWidget);
    expect(find.textContaining('rex isn’t at its default location'), findsOneWidget);
    expect(find.textContaining('rex is reached over SSH'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('choosing herdr-core asks for its own socket, keeps what was typed for rex, and saves as core', (
    tester,
  ) async {
    final repo = await _pump(tester);
    await _fillMachine(tester);
    await _chooseRex(tester);
    await tester.enterText(find.byType(TextFormField).last, '/run/user/1000/rex/server.sock');
    await _tap(tester, find.text('herdr-core'));
    expect(find.text('herdr session'), findsNothing);
    expect(find.text('herdr-core socket path (optional)'), findsOneWidget);
    expect(find.text('/run/user/1000/rex/server.sock'), findsNothing, reason: 'it is rex\'s, not herdr-core\'s');
    await tester.enterText(find.byType(TextFormField).last, 'core.sock');
    await _tap(tester, find.widgetWithText(AppButton, 'Add machine'));
    expect(find.text('Use an absolute path'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField).last, '/run/user/1000/herdr-core/default.sock');
    await _tap(tester, find.text('rex'));
    expect(find.text('/run/user/1000/rex/server.sock'), findsWidgets, reason: 'rex still has its own');
    await _tap(tester, find.text('herdr-core'));
    await _tap(tester, find.widgetWithText(AppButton, 'Add machine'));
    final saved = repo.machines.single;
    expect(saved.backend, Multiplexer.core);
    expect(saved.socketPath, '/run/user/1000/herdr-core/default.sock');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('herdr-core shows its session field, refuses a bad name and saves a good one; rex has none', (
    tester,
  ) async {
    final repo = await _pump(tester);
    await _fillMachine(tester);
    await _tap(tester, find.text('Advanced'));
    await _tap(tester, find.text('herdr-core'));
    expect(find.text('herdr-core session (optional)'), findsOneWidget);
    expect(find.text('herdr session'), findsNothing);

    await tester.enterText(find.widgetWithText(TextFormField, 'default'), 'bad name');
    await _tap(tester, find.widgetWithText(AppButton, 'Add machine'));
    expect(find.text('Letters, digits, . _ - only'), findsOneWidget);
    expect(repo.machines, isEmpty);

    await tester.enterText(find.widgetWithText(TextFormField, 'bad name'), 'second.core-1');
    await _tap(tester, find.text('rex'));
    expect(find.text('herdr-core session (optional)'), findsNothing);
    await _tap(tester, find.text('herdr-core'));
    expect(find.text('second.core-1'), findsOneWidget, reason: 'what was typed for the core is still there');
    await _tap(tester, find.widgetWithText(AppButton, 'Add machine'));
    expect(repo.machines.single.backend, Multiplexer.core);
    expect(repo.machines.single.session, 'second.core-1');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a rex socket that is not an absolute path is refused where it is typed, and nothing is saved', (
    tester,
  ) async {
    final repo = await _pump(tester);
    await _fillMachine(tester);
    await _chooseRex(tester);
    await tester.enterText(find.widgetWithText(TextFormField, '').last, 'rex.sock');

    await _tap(tester, find.widgetWithText(AppButton, 'Add machine'));

    expect(find.text('Use an absolute path'), findsOneWidget);
    expect(repo.machines, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the machine is saved as a rex machine with its socket', (tester) async {
    final repo = await _pump(tester);
    await _fillMachine(tester);
    await _chooseRex(tester);
    await tester.enterText(find.byType(TextFormField).last, '/run/user/1000/rex/server.sock');

    await _tap(tester, find.widgetWithText(AppButton, 'Add machine'));

    final saved = repo.machines.single;
    expect(saved.backend, Multiplexer.rex);
    expect(saved.socketPath, '/run/user/1000/rex/server.sock');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a machine left on herdr is saved without a rex mark', (tester) async {
    final repo = await _pump(tester);
    await _fillMachine(tester);
    await _tap(tester, find.widgetWithText(AppButton, 'Add machine'));
    expect(repo.machines.single.backend, Multiplexer.herdr);
    expect(repo.machines.single.toJson().containsKey('backend'), isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Test connection names what it reached', (tester) async {
    MachineProfile? tested;
    await _pump(
      tester,
      transportFactory: (profile, secrets, pin, notice) {
        tested = profile;
        return FakeTransport(snapshotJson(version: '0.1.0-preview.21'));
      },
    );
    await _fillMachine(tester);
    await _chooseRex(tester);

    await _tap(tester, find.widgetWithText(AppButton, 'Test connection'));

    expect(tested?.backend, Multiplexer.rex);
    expect(find.text('Connected · rex 0.1.0-preview.21'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a rex choice that is not changed back keeps a test result only for what was tested', (tester) async {
    await _pump(tester, transportFactory: (p, s, a, b) => FakeTransport(snapshotJson(version: '1')));
    await _fillMachine(tester);
    await _tap(tester, find.widgetWithText(AppButton, 'Test connection'));
    expect(find.textContaining('Connected · herdr'), findsOneWidget);

    await _chooseRex(tester);

    expect(find.textContaining('Connected'), findsNothing, reason: 'the result described a herdr machine');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the herdr socket path does not become the rex socket when the choice changes', (tester) async {
    await _pump(tester);
    await _fillMachine(tester);
    await _tap(tester, find.text('Advanced'));
    await tester.enterText(find.byType(TextFormField).last, '~/.config/herdr/herdr.sock');
    await _tap(tester, find.text('rex'));

    expect(find.text('~/.config/herdr/herdr.sock'), findsNothing, reason: 'it is herdr\'s, not rex\'s');
    await _tap(tester, find.text('herdr'));
    expect(find.text('~/.config/herdr/herdr.sock'), findsWidgets, reason: 'and it is still there for herdr');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a rex socket path the host would refuse as too long is refused in the form', (tester) async {
    final repo = await _pump(tester);
    await _fillMachine(tester);
    await _chooseRex(tester);
    await tester.enterText(find.byType(TextFormField).last, '/${'a' * 120}');

    await _tap(tester, find.widgetWithText(AppButton, 'Add machine'));

    expect(find.text('At most 107 characters'), findsOneWidget);
    expect(repo.machines, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });
}
