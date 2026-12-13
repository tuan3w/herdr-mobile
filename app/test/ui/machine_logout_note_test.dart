// herdr-core stops with the last SSH login unless the user lingers. The machine's
// screen says so, quietly, only when the core says it (false): nothing for true,
// for not knowing, for herdr, or for a core that cannot answer.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/data/models/machine_profile.dart';
import 'package:herdr_mobile/ui/core/kit.dart';
import 'package:herdr_mobile/ui/features/machines/machine_screen.dart';
import 'package:provider/provider.dart';

import '../support/shot.dart' show loadAppFonts;
import 'ui_harness.dart';

Future<void> _flush(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    for (var j = 0; j < 30; j++) {
      await Future<void>.value();
    }
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<UiHarness> _show(WidgetTester tester, Multiplexer backend, Map<String, dynamic>? status) async {
  final h = await UiHarness.create([
    (
      profile: MachineProfile(
        id: 'box',
        label: 'studio',
        host: 'h.example',
        username: 'dev',
        auth: SshAuth.password,
        backend: backend,
      ),
      snapshot: snapshotWith(const []),
    ),
  ]);
  if (status != null) h.transports['box']!.answers['server.status'] = status;
  h.fleet.connection('box')!.reconnect();
  tester.view
    ..physicalSize = const Size(360, 740) * 2
    ..devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: h.machines),
        ChangeNotifierProvider.value(value: h.fleet),
        attentionSetProvider(),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: MachineScreen(machine: h.fleet.connection('box')!),
      ),
    ),
  );
  await _flush(tester);
  return h;
}

Map<String, dynamic> _status(bool? keeps, [String? user]) => {
  'type': 'server_status',
  'version': '0.1.23',
  'keeps_running_after_logout': keeps,
  'logout_linger_user': user,
};

void main() {
  setUpAll(loadAppFonts);

  testWidgets('a core that stops at logout says so and names the fix for its user', (tester) async {
    final h = await _show(tester, Multiplexer.core, _status(false, 'dev'));
    expect(
      find.text('herdr-core stops when your last login on this machine ends. Run: sudo loginctl enable-linger dev'),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
    h.dispose();
  });

  testWidgets('without a user the fix uses \$USER', (tester) async {
    final h = await _show(tester, Multiplexer.core, _status(false));
    expect(find.textContaining(r'enable-linger $USER'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    h.dispose();
  });

  for (final (name, backend, status) in [
    ('a core that keeps running', Multiplexer.core, _status(true)),
    ('a core that does not know', Multiplexer.core, _status(null)),
    ('a core that cannot answer', Multiplexer.core, null),
    ('a herdr machine', Multiplexer.herdr, _status(false)),
  ]) {
    testWidgets('$name shows no note', (tester) async {
      final h = await _show(tester, backend, status);
      expect(find.textContaining('enable-linger'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      h.dispose();
    });
  }
}
