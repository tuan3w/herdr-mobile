// What herdr-core is told when the person looks at a finished agent on the
// phone: it shares "seen" between its clients, so opening a done agent here
// must reach it once, and taking the review back must reach it too. herdr
// keeps no such state and is told nothing.
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/data/models/machine_profile.dart';
import 'package:herdr_mobile/data/repositories/machine_connection.dart';
import 'package:herdr_mobile/data/repositories/reviewed_state.dart';
import 'package:herdr_mobile/data/services/herdr_api.dart';
import 'package:herdr_mobile/data/services/herdr_transport.dart';

import 'support/fake_transport.dart';

Future<(MachineConnection, FakeTransport)> _machine(
  Multiplexer backend, {
  String status = 'done',
  Object? markSeenFails,
}) async {
  final t = FakeTransport(
    snapshotJson(panes: [(id: 'w1:p1', ws: 'w1', agent: 'claude', status: status)], completionSeq: const {'w1:p1': 1}),
  );
  final c = MachineConnection(
    profile: MachineProfile(id: 'm', label: 'box', host: 'h', username: 'u', backend: backend),
    api: HerdrApi(t),
    backoff: (_) => const Duration(hours: 1),
  )..attachReviewed(ReviewedState());
  addTearDown(c.dispose);
  c.start();
  for (var i = 0; i < 100 && !c.isLive; i++) {
    await pumpEventQueue();
  }
  expect(c.isLive, isTrue);
  if (markSeenFails != null) t.failure = markSeenFails;
  return (c, t);
}

List<Map<String, dynamic>> _seen(FakeTransport t) => [
  for (final (m, p) in t.calls)
    if (m == 'pane.mark_seen') p,
];

void main() {
  test('a done agent opened on a core machine is marked seen on the core, once', () async {
    final (c, t) = await _machine(Multiplexer.core);

    expect(c.markReviewed('w1:p1'), isTrue);
    expect(c.markReviewed('w1:p1'), isFalse, reason: 'already reviewed');
    await pumpEventQueue();

    expect(_seen(t), [
      {'pane_id': 'w1:p1', 'seen': true},
    ]);
  });

  test('taking the review back marks it unread on the core', () async {
    final (c, t) = await _machine(Multiplexer.core);
    c.markReviewed('w1:p1');

    expect(c.unmarkReviewed('w1:p1'), isTrue);
    await pumpEventQueue();

    expect(_seen(t).last, {'pane_id': 'w1:p1', 'seen': false});
  });

  test('a pane that is not done tells the core nothing', () async {
    final (c, t) = await _machine(Multiplexer.core, status: 'working');
    expect(c.markReviewed('w1:p1'), isFalse);
    await pumpEventQueue();
    expect(_seen(t), isEmpty);
  });

  test('a herdr machine is told nothing', () async {
    final (c, t) = await _machine(Multiplexer.herdr);
    expect(c.markReviewed('w1:p1'), isTrue);
    c.unmarkReviewed('w1:p1');
    await pumpEventQueue();
    expect(_seen(t), isEmpty);
  });

  test('a core that refuses does not undo the review or throw', () async {
    final (c, t) = await _machine(Multiplexer.core, markSeenFails: const HerdrTransportException('gone'));
    expect(c.markReviewed('w1:p1'), isTrue);
    await pumpEventQueue();
    expect(_seen(t), hasLength(1));
    expect(c.unmarkReviewed('w1:p1'), isTrue);
  });
}
