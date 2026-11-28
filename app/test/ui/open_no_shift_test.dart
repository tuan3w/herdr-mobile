// Opening a chat never pulls rows around. Whatever the link is doing, the
// transcript stands where it stood the frame before: the link strip does not
// push it, a saved copy that the keeper's replay confirms is replaced without
// a row leaving or moving, and history (replayed, caught up) is shown whole,
// never typed out. Row positions are recorded frame by frame.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/data/acp/session_state.dart';
import 'package:herdr_mobile/data/repositories/last_seen.dart';
import 'package:provider/provider.dart';
import 'package:herdr_mobile/data/models/machine_profile.dart';
import 'package:herdr_mobile/data/repositories/acp_agent_session.dart';
import 'package:herdr_mobile/data/repositories/agent_session.dart';
import 'package:herdr_mobile/ui/core/kit.dart';
import 'package:herdr_mobile/ui/features/agent_session/agent_session_screen.dart';
import 'package:herdr_mobile/ui/features/agent_session/live_message_row.dart';
import 'package:herdr_mobile/ui/features/agent_session/since_divider.dart';

import '../support/fake_agent_host.dart';
import '../support/fake_agent_session.dart';
import '../support/memory_transcript_cache.dart';
import '../support/row_frames.dart';
import 'board_support.dart';
import 'ui_harness.dart';

final _saved = DateTime(2026, 3, 1, 12);

/// [n] turns, a question and an answer each.
List<TranscriptItem> _turns(int n) => [
  for (var i = 0; i < n; i++) ...[
    userMsg('u$i', 'question $i'),
    agentMsg('a$i', 'The answer to question $i, in a sentence.'),
  ],
];

void _phone(WidgetTester tester) {
  tester.view
    ..physicalSize = const Size(412, 892) * 2
    ..devicePixelRatio = 2;
  addTearDown(tester.view.reset);
}

Future<void> _show(WidgetTester tester, AgentSessionView session) async {
  _phone(tester);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light(),
      home: AgentSessionScreen(key: ObjectKey(session), session: session),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 16));
}

final _strip = find.byType(StatusStrip);

void main() {
  group('the link strip does not move the transcript', () {
    for (final (name, turns) in [('a short thread', 3), ('a thread that fills the screen', 30)]) {
      testWidgets('$name: the same rows in the same places with and without it', (tester) async {
        final steady = FakeAgentSession(state: stateWith(items: _turns(turns)));
        await _show(tester, steady);
        expect(_strip, findsNothing);
        final without = RowFrames().now(tester);
        expect(without, isNotEmpty);

        await tester.pumpWidget(const SizedBox());
        final cold = FakeAgentSession(
          state: stateWith(items: _turns(turns)),
          link: AgentLink.connecting,
        )..cachedAsOfValue = _saved;
        await _show(tester, cold);
        expect(_strip, findsOneWidget, reason: 'honest: it is a saved copy until the keeper answers');
        final with_ = RowFrames().now(tester);
        final shared = with_.keys.toSet().intersection(without.keys.toSet());
        expect(shared.length, greaterThan(2), reason: 'most rows are in sight both ways');
        for (final key in shared) {
          expect(with_[key], without[key], reason: 'row "$key" stands where it stood without the strip');
        }
      });

      testWidgets('$name: it comes and goes and nothing moves, frame by frame', (tester) async {
        final session = FakeAgentSession(
          state: stateWith(items: _turns(turns)),
          link: AgentLink.connecting,
        )..cachedAsOfValue = _saved;
        await _show(tester, session);
        expect(_strip, findsOneWidget);
        final frames = RowFrames()..record(tester);
        await frames.pumpFrames(tester, count: 5);

        session
          ..cachedAsOfValue = null
          ..setLink(AgentLink.live);
        await frames.pumpFrames(tester, count: 40);
        expect(_strip, findsNothing, reason: 'the keeper confirmed it: the strip is gone');

        session.setLink(AgentLink.reconnecting, error: 'Wi-Fi dropped');
        await frames.pumpFrames(tester, count: 40);
        expect(_strip, findsOneWidget, reason: 'a dropped link still says so');

        session.setLink(AgentLink.live);
        await frames.pumpFrames(tester, count: 40);
        expect(_strip, findsNothing);
        expect(frames.problem(), isNull);
      });
    }
  });

  group('the replay over a saved copy', () {
    // A real session over a fake keeper: the copy was saved by an earlier run,
    // the keeper answers a moment later and replays in two parts.
    Future<(AcpAgentSession, FakeAgentHost, FakeKeeper, BoardHarness)> world(WidgetTester tester, int turns) async {
      final h = await BoardHarness.create([
        (
          profile: const MachineProfile(id: 'a', label: 'studio-mac', host: 'a.example', username: 'dev'),
          snapshot: snapshotWith(const []),
        ),
      ]);
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      final machine = h.fleet.connections.single;
      expect(machine.isLive, isTrue);
      final host = FakeAgentHost();
      final keeper = host.add(id: 'k1', cwd: '/home/u/api', sessionId: 's1', title: 'Fix login');
      for (var i = 0; i < turns; i++) {
        keeper.update(userChunk('question $i', messageId: 'u$i'));
        keeper.update(agentChunk('The answer to question $i, in a sentence.', messageId: 'a$i'));
      }
      keeper.update(idleUpdate('end_turn'));
      final cache = MemoryTranscriptCache();
      AcpAgentSession open() => AcpAgentSession(machine: machine, host: host, info: keeper.info, cache: cache);
      // The earlier run: open, replay, leave (leaving saves).
      final before = open()..acquire();
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(before.attached, isTrue);
      before.release();
      before.dispose();
      expect(cache.stored, isNotEmpty);
      return (open(), host, keeper, h);
    }

    testWidgets('no row is removed, moved or typed out while the copy gives way to the replay', (tester) async {
      final (session, host, keeper, h) = await world(tester, 30);
      host.attachGate = Completer<void>();
      keeper
        ..loadSplit = 30
        ..loadGate = Completer<void>();
      await _show(tester, session);
      final frames = RowFrames()..record(tester);
      expect(frames.frames.single, isNotEmpty, reason: 'the saved copy is laid out on the first frame');
      expect(session.cachedAsOf, isNotNull);
      await frames.pumpFrames(tester, count: 4);

      host.attachGate!.complete(); // the link is up: the replay begins
      await frames.pumpFrames(tester, count: 6);
      expect(find.byType(LiveMessageRow), findsNothing, reason: 'history is not typed out');

      keeper.loadGate!.complete(); // the rest of it
      await frames.pumpFrames(tester, count: 30);
      expect(session.attached, isTrue);
      expect(session.cachedAsOf, isNull, reason: 'the keeper confirmed it');
      expect(find.byType(LiveMessageRow), findsNothing);
      expect(frames.problem(), isNull);

      session.dispose();
      await tester.pumpWidget(const SizedBox());
      h.dispose();
    });

    testWidgets('a message streaming when the chat opens is shown whole; only what comes after is typed out', (
      tester,
    ) async {
      final (session, host, keeper, h) = await world(tester, 12);
      keeper.turn = Completer<String>(); // the agent is mid-turn
      const said = 'Reading the retry loop and the backoff table before touching anything.';
      keeper.update(agentChunk(said, messageId: 'live'));
      // Hot, as the board leaves it: attached, replay done.
      session.acquire();
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(session.attached, isTrue);
      await _show(tester, session);
      String? shown() {
        for (final key in RowFrames().now(tester).keys) {
          if (key.startsWith('Reading the retry loop')) return key;
        }
        return null;
      }

      expect(shown(), said, reason: 'what was already there is history: shown whole on the first frame');

      const more = ' Then it moved on to the cache layer, the session store and the retry budget of each caller.';
      keeper.say(more, messageId: 'live');
      await tester.pump(const Duration(milliseconds: 16));
      final first = shown();
      expect(first, isNotNull);
      expect('$said$more'.startsWith(first!), isTrue, reason: 'the text already shown never changes');
      expect(first.length, lessThan('$said$more'.length), reason: 'what comes in now is paced, not dumped');
      await tester.pump(const Duration(seconds: 3));
      expect(shown(), '$said$more');

      session.release();
      session.dispose();
      await tester.pumpWidget(const SizedBox());
      h.dispose();
    });
  });

  group('what is new since the person left', () {
    testWidgets('the “N new” divider is there on the first frame, so nothing is pushed by it later', (tester) async {
      _phone(tester);
      // 30 turns; the person saw all but the last two items: the divider falls
      // inside the screen, where a late one would push the rows above it.
      final session = FakeAgentSession(state: stateWith(items: _turns(30)));
      final seen = LastSeen()..markSeen(session.key, _saved, 56);
      await seen.load();
      await tester.pumpWidget(
        Provider<LastSeen>.value(
          value: seen,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: AgentSessionScreen(key: ObjectKey(session), session: session),
          ),
        ),
      );
      await tester.pump(); // the route is built off screen once
      final frames = RowFrames();
      await tester.pump(const Duration(milliseconds: 16));
      frames.record(tester);
      await frames.pumpFrames(tester, count: 20);
      expect(find.byType(SinceDivider), findsOneWidget, reason: 'the divider is part of the screen');
      expect(frames.problem(), isNull);
    });
  });
}
