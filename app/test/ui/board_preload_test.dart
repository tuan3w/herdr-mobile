// Opening the Agents board leaves its chats ready: a tap shows the messages on
// the first frame, with no Connecting… strip and no rows loading in. What it
// costs the radio is bounded and only paid while the board is in front: a few
// chats, a channel left free per machine, nothing in the background, and
// everything let go when the board is left. Virtual time only; the numbers are
// the fake hosts' counters, not a phone's.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/ui/core/kit.dart';
import 'package:herdr_mobile/ui/features/agent_session/agent_session_screen.dart';

import '../support/row_frames.dart';

import 'board_preload_rig.dart';

/// A link strip that says the chat is not there yet.
final _linkStrip = find.byWidgetPredicate(
  (w) => w is StatusStrip && (w.title == 'Connecting…' || w.title == 'Updating…' || w.title == 'Reconnecting…'),
  description: 'a link strip',
);

Finder _says(String text) => find.textContaining(text, findRichText: true);

/// The newest row is in sight on the first frame, and nothing moves, appears
/// or goes in the next 40 frames (a screenful of rows, laid out once).
Future<void> _stays(WidgetTester tester, String latest) async {
  final frames = RowFrames()..record(tester);
  expect(frames.frames.single.keys.any((k) => k.contains(latest)), isTrue, reason: 'the viewport is at the end');
  await frames.pumpFrames(tester, count: 40);
  expect(frames.problem(), isNull);
}

Future<void> _back(WidgetTester tester) async {
  tester.state<NavigatorState>(find.byType(Navigator).first).pop();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  group('the first frame of a chat the board preloaded', () {
    testWidgets('an observed chat shows its messages and no strip', (tester) async {
      // The host answers a moment after the board opened, as a real link does.
      final rig = await pumpPreloadBoard(tester, holdTails: true);
      expect(rig.follows, greaterThan(0), reason: 'the board started following its chats');
      await rig.deliverTails(tester);
      final follows = rig.follows;

      await tester.tap(rig.row(PreloadRig.paneTitle('a', 2)));
      await firstFrameOfRoute(tester);
      expect(find.byType(AgentSessionScreen), findsOneWidget);
      expect(_says(PreloadRig.observedSays), findsOneWidget, reason: 'the messages are laid out on the first frame');
      expect(_linkStrip, findsNothing, reason: 'it is live: nothing to say');
      expect(rig.follows, follows, reason: 'the screen joined the stream the board held');
      await _stays(tester, PreloadRig.observedSays);
      await rig.finish(tester);
    });

    testWidgets('control: the same tap with no preload opens on Connecting…', (tester) async {
      final rig = await pumpPreloadBoard(tester, preload: false, holdTails: true);
      await tester.tap(rig.row(PreloadRig.paneTitle('a', 2)));
      await firstFrameOfRoute(tester);
      expect(find.byType(AgentSessionScreen), findsOneWidget);
      expect(_linkStrip, findsOneWidget, reason: 'cold: the link comes up under the person’s eyes');
      expect(_says(PreloadRig.observedSays), findsNothing);
      await rig.finish(tester);
    });

    testWidgets('an agent session shows its messages and no strip', (tester) async {
      final rig = await pumpPreloadBoard(tester, slowAttach: true);
      expect(rig.attaches, greaterThan(0), reason: 'the board began attaching its session');
      rig.openAttachGates();
      await tester.pump(const Duration(milliseconds: 100));
      final attaches = rig.attaches;

      await tester.tap(rig.row(PreloadRig.sessionTitle('a', 1)));
      await firstFrameOfRoute(tester);
      expect(find.byType(AgentSessionScreen), findsOneWidget);
      expect(_says(PreloadRig.sessionSays('a', 1)), findsOneWidget);
      expect(_linkStrip, findsNothing);
      expect(rig.attaches, attaches, reason: 'the screen took over the attach the board held');
      await _stays(tester, PreloadRig.sessionSays('a', 1));
      await rig.finish(tester);
    });

    testWidgets('control: the same tap with no preload opens on Connecting…', (tester) async {
      final rig = await pumpPreloadBoard(tester, preload: false, slowAttach: true);
      await tester.tap(rig.row(PreloadRig.sessionTitle('a', 1)));
      await firstFrameOfRoute(tester);
      expect(find.byType(AgentSessionScreen), findsOneWidget);
      expect(_linkStrip, findsOneWidget);
      expect(_says(PreloadRig.sessionSays('a', 1)), findsNothing);
      rig.openAttachGates();
      await rig.finish(tester);
    });

    testWidgets('A, back, B, back, A: every chat stays hot and nothing is started again', (tester) async {
      final rig = await pumpPreloadBoard(tester, holdTails: true, slowAttach: true);
      rig.openAttachGates();
      await rig.deliverTails(tester);
      final follows = rig.follows;
      final attaches = rig.attaches;

      for (final title in [
        PreloadRig.paneTitle('a', 1),
        PreloadRig.sessionTitle('a', 1),
        PreloadRig.paneTitle('a', 2),
        PreloadRig.paneTitle('a', 1),
      ]) {
        await tester.tap(rig.row(title));
        await firstFrameOfRoute(tester);
        expect(find.byType(AgentSessionScreen), findsOneWidget, reason: title);
        expect(_linkStrip, findsNothing, reason: '$title is still live');
        expect(
          _says(title.contains('Fix login') ? PreloadRig.sessionSays('a', 1) : PreloadRig.observedSays),
          findsOneWidget,
          reason: title,
        );
        await tester.pump(const Duration(milliseconds: 400));
        await _back(tester);
      }
      expect(rig.follows, follows, reason: 'no log was followed again');
      expect(rig.attaches, attaches, reason: 'no session was attached again');
      await rig.finish(tester);
    });
  });

  group('what the preload costs the radio', () {
    // Working panes are not folded away on the board: every row can be tapped.
    const two = {'a': (observed: 3, sessions: 2), 'b': (observed: 3, sessions: 2)};

    testWidgets('at most six chats, at most three on a machine, a channel left free', (tester) async {
      final rig = await pumpPreloadBoard(tester, machines: two, paneStatus: 'working', maxWorking: 6);
      final preload = rig.preload!;
      expect(preload.held, 6);
      expect(preload.heldIds.where((id) => id.contains('/a/')).length, 3);
      expect(preload.heldIds.where((id) => id.contains('/b/')).length, 3);
      for (final host in rig.hosts.values) {
        expect(host.peakOpenLinks, lessThanOrEqualTo(3), reason: 'a channel stays free for the tapped agent');
      }
      expect(rig.follows + rig.attaches, 6, reason: 'one start per chat held, nothing else');
      await rig.finish(tester);
    });

    testWidgets('at most three working agents are held: their lines stream for as long as they are', (tester) async {
      final rig = await pumpPreloadBoard(tester, machines: two, paneStatus: 'working');
      final preload = rig.preload!;
      expect(preload.heldIds.where((id) => id.startsWith('pane/')), hasLength(3), reason: 'the working ones: capped');
      expect(preload.held, lessThanOrEqualTo(6));
      expect(preload.held, greaterThan(3), reason: 'the idle sessions behind them still are held');
      await rig.finish(tester);
    });

    testWidgets('the board’s order decides: needs you, working, to review, idle', (tester) async {
      // Two working panes and two idle sessions on one machine: three are held,
      // the two working first.
      final rig = await pumpPreloadBoard(
        tester,
        machines: const {'a': (observed: 2, sessions: 2)},
        paneStatus: 'working',
      );
      expect(rig.preload!.heldIds.take(2), everyElement(startsWith('pane/')), reason: 'working before idle');
      expect(rig.preload!.heldIds, hasLength(3));
      await rig.finish(tester);
    });

    testWidgets('a cellular link holds two, Wi-Fi again holds six', (tester) async {
      final rig = await pumpPreloadBoard(
        tester,
        machines: two,
        paneStatus: 'working',
        maxWorking: 6,
        network: 'mobile',
      );
      final preload = rig.preload!;
      expect(preload.held, 2);
      rig.network.goOnline('wifi');
      await tester.pump(const Duration(milliseconds: 100));
      expect(preload.held, 6);
      rig.network.goOnline('mobile');
      await tester.pump(const Duration(milliseconds: 100));
      expect(preload.held, 2, reason: 'the extra ones are given back when the link turns metered');
      await rig.finish(tester);
    });

    testWidgets('in the background nothing is started', (tester) async {
      final rig = await pumpPreloadBoard(
        tester,
        machines: two,
        paneStatus: 'working',
        maxWorking: 6,
        startPaused: true,
      );
      expect(rig.follows, 0);
      expect(rig.attaches, 0);
      expect(rig.preload!.held, 0);
      await rig.h.changeStatuses(tester, 'a', const [], ago: Duration.zero);
      expect(rig.follows + rig.attaches, 0, reason: 'a fleet change in the background is not a reason either');
      rig.lifecycle(AppLifecycleState.resumed);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
      expect(rig.preload!.held, greaterThan(0), reason: 'back in front, the board is ready again');
      await rig.finish(tester);
    });

    testWidgets('leaving the app lets everything go, and nothing starts until it is back', (tester) async {
      final rig = await pumpPreloadBoard(tester, machines: two, paneStatus: 'working', maxWorking: 6);
      expect(rig.preload!.held, 6);
      rig.lifecycle(AppLifecycleState.paused);
      expect(rig.preload!.held, 0, reason: 'at once: nobody looks');
      await tester.pump(const Duration(seconds: 7)); // what a hold leaves followed for
      expect(rig.followsOpen, 0);
      expect(rig.openLinks, 0);
      final started = rig.follows + rig.attaches;
      await tester.pump(const Duration(minutes: 5));
      expect(rig.follows + rig.attaches, started, reason: 'no timer of the board starts anything');
      await rig.finish(tester);
    });

    testWidgets('a covered board starts nothing and lets go after the short wait', (tester) async {
      final rig = await pumpPreloadBoard(tester, machines: two, paneStatus: 'working', maxWorking: 6);
      final started = rig.follows + rig.attaches;
      await tester.tap(rig.row(PreloadRig.paneTitle('a', 1)));
      await firstFrameOfRoute(tester);
      await tester.pump(const Duration(milliseconds: 400));

      await tester.pump(const Duration(seconds: 3));
      expect(rig.preload!.held, 6, reason: 'a quick look and back finds the others still held');

      await tester.pump(const Duration(seconds: 4)); // 6 s since the board was covered
      expect(rig.preload!.held, 0);
      await tester.pump(const Duration(seconds: 7)); // the log follows linger a moment more
      expect(rig.followsOpen, 1, reason: 'only the open chat’s own hold is left');
      expect(rig.follows + rig.attaches, started, reason: 'covered: not one start');

      await _back(tester);
      expect(rig.preload!.held, 6, reason: 'back in front the board holds its chats again');
      await rig.finish(tester);
    });

    testWidgets('leaving and coming back within the wait keeps what is held', (tester) async {
      final rig = await pumpPreloadBoard(tester, paneStatus: 'working');
      final started = rig.follows + rig.attaches;
      await tester.tap(rig.row(PreloadRig.paneTitle('a', 1)));
      await firstFrameOfRoute(tester);
      await tester.pump(const Duration(milliseconds: 400));
      await _back(tester);
      await tester.pump(const Duration(seconds: 20));
      expect(rig.follows + rig.attaches, started);
      expect(rig.preload!.held, 3);
      await rig.finish(tester);
    });

    testWidgets('never a machine that is not live', (tester) async {
      final rig = await pumpPreloadBoard(tester, machines: const {'a': (observed: 0, sessions: 2)});
      expect(rig.preload!.heldIds, hasLength(2));
      rig.h.network.goOffline();
      await tester.pump(const Duration(seconds: 5));
      expect(rig.preload!.held, 0, reason: 'offline: nothing is held, nothing is started for it');
      await rig.finish(tester);
    });

    testWidgets('a finished turn nobody has seen is not attached: that would clear its review for every device', (
      tester,
    ) async {
      // The keeper clears "to review" when a client loads the session, on every
      // device; the board reads such a session's saved copy instead.
      final rig = await pumpPreloadBoard(
        tester,
        machines: const {'a': (observed: 1, sessions: 2)},
        sessionsUnseen: true,
      );
      expect(rig.attaches, 0, reason: 'no session is loaded for the preload');
      expect(rig.preload!.heldIds, ['pane/a/w1:p1'], reason: 'the observed chat only reads a file');
      await rig.finish(tester);
    });
  });
}
