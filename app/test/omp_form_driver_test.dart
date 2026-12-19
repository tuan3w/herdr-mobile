import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/data/observed/observed_contracts.dart';
import 'package:herdr_mobile/data/observed/omp_ask_driver.dart' show AskDone, AskMismatch, AskSend, AskStep;
import 'package:herdr_mobile/data/observed/omp_form_driver.dart';

import 'support/fake_omp_form.dart';
import 'support/omp_ask_fixtures.dart';
import 'support/omp_form_fixtures.dart';

List<String> _trim(List<String> l) => [for (final s in l) s.trimRight()];

class _Run {
  _Run(this.steps, this.outcome);

  final List<AskStep> steps;

  /// `done`, or the mismatch text.
  final String outcome;
}

/// Plays the driver against [fake] the way the app will: read the screen, ask
/// for a step, send it, read again.
_Run _drive(FakeOmpForm fake, PendingAsk ask, List<AskAnswer> answers, {int limit = 150}) {
  final d = OmpFormDriver(ask, answers);
  final steps = <AskStep>[];
  for (var i = 0; i < limit; i++) {
    final step = d.next(fake.screen());
    steps.add(step);
    switch (step) {
      case AskDone():
        return _Run(steps, 'done');
      case AskMismatch(:final why):
        return _Run(steps, why);
      case AskSend(:final keys, :final text, :final submits):
        expect(keys.isNotEmpty || text != null, isTrue, reason: 'an empty step');
        if (text != null) fake.paste(text);
        keys.forEach(fake.press);
        expect(fake.closed, submits, reason: 'submits must say whether the dialog ended: $step');
    }
  }
  return _Run(steps, 'no end after $limit steps');
}

String _show(List<AskAnswer> a) =>
    [for (final x in a) '${x.selected}${x.custom == null ? '' : ' "${x.custom}"'}'].join(' | ');

/// What the dialog should hand back for [answers]: a custom answer replaces a
/// single choice, a text is trimmed, an empty own answer is none.
List<AskAnswer> _normalised(PendingAsk ask, List<AskAnswer> answers) => [
  for (final (k, q) in ask.questions.indexed)
    switch (q.control) {
      AskControl.text => AskAnswer(custom: (answers[k].custom ?? '').trim()),
      _ => AskAnswer(
        selected: !q.multi && (answers[k].custom?.trim().isNotEmpty ?? false)
            ? const []
            : ([...answers[k].selected]..sort()),
        custom: (answers[k].custom?.trim().isEmpty ?? true) ? null : answers[k].custom!.trim(),
      ),
    },
];

void _expectAnswered(FakeOmpForm fake, PendingAsk ask, List<AskAnswer> answers, _Run run, String reason) {
  expect(run.outcome, 'done', reason: '$reason\n${run.steps.join('\n')}');
  expect(fake.cancelled, isFalse, reason: reason);
  expect(fake.submitted, isNotNull, reason: '$reason: never submitted\n${run.steps.join('\n')}');
  expect(_show(fake.submitted!), _show(_normalised(ask, answers)), reason: '$reason\n${run.steps.join('\n')}');
}

void main() {
  group('the fake form draws what the real omp drew', () {
    FakeOmpForm fake(String html, {int cols = 100}) => FakeOmpForm(askOfHtml(html), cols: cols);

    void same(String fixture, FakeOmpForm f) => expect(_trim(f.dialogLines()), fixtureDialog(fixture), reason: fixture);

    test('askform-radio-sole', () => same('askform-radio-sole', fake(formRadioSole)));

    test('askform-radio-other-typed: typing on the Other row chooses it', () {
      final f = fake(formRadioSole);
      ['down', 'down', 'down'].forEach(f.press);
      f.paste('my own');
      same('askform-radio-other-typed', f);
    });

    test('askform-radio-submit: the Submit row has the focus, every field folded', () {
      final f = fake(formRadioSole);
      ['down', 'down', 'down'].forEach(f.press);
      f.paste('my own');
      f.press('down');
      same('askform-radio-submit', f);
    });

    test('askform-checkbox-text-select', () => same('askform-checkbox-text-select', fake(formMixed)));

    test('askform-select-open', () {
      final f = fake(formMixed);
      ['tab', 'tab', 'tab', 'tab'].forEach(f.press);
      same('askform-select-open', f);
    });

    test('askform-keys-released: esc hands the keys to the composer', () {
      final f = fake(formMixed);
      ['tab', 'tab', 'tab', 'tab', 'esc'].forEach(f.press);
      same('askform-keys-released', f);
      expect(f.screen(), contains('answer the questions above'));
    });

    test('askform-wrapped', () => same('askform-wrapped', fake(formWrapped, cols: 60)));
  });

  group('parseFormScreen on captured screens', () {
    FormScreen read(String name) => parseFormScreen(fixtureScreen(name))!;

    test('a radio group: rows, cursor, the checked one, the Other row last', () {
      final s = read('askform-radio-sole');
      expect(s.swipe || s.keysInComposer || s.submitFocused || s.dropdownOpen, isFalse);
      final open = s.open as OpenChoice;
      expect(
        [for (final r in open.rows) r.label],
        ['SQLite: one file, no service', 'Postgres: concurrent writers', 'DuckDB', 'Other: type your own'],
      );
      expect(open.cursorRow, 0);
      expect([for (final r in open.rows) r.checked], [true, false, false, false]);
      expect(open.above, contains('Storage engine'));
    });

    test('text on the Other row is its label; the radio it chose is no longer checked', () {
      final open = read('askform-radio-other-typed').open as OpenChoice;
      expect(open.rows.last.label, 'Other: my own');
      expect(open.rows.last.checked, isTrue);
      expect(open.rows.first.checked, isFalse);
      expect(open.cursorRow, 3);
    });

    test('the Submit row with the focus: every field is folded, none is open', () {
      final s = read('askform-radio-submit');
      expect(s.submitFocused, isTrue);
      expect(s.open, isNull);
    });

    test('checkboxes, with the other fields folded under them', () {
      final open = read('askform-checkbox-text-select').open as OpenChoice;
      expect(
        [for (final r in open.rows) r.label],
        ['Docker image', 'CI workflow', 'Changelog', 'Other: type your own'],
      );
      expect([for (final r in open.rows) r.checked], [false, true, false, false]);
      expect(open.rows.every((r) => r.multi), isTrue);
      expect(open.cursorRow, 1, reason: 'the cursor starts on the checked option');
      expect(open.above, contains('Set up the project.'));
    });

    test('a number, a textarea and a select', () {
      final number = read('askform-number-open').open as OpenText;
      expect(number.label, startsWith('Replicas'));
      expect(number.text, '3');
      final area = read('askform-textarea-open').open as OpenText;
      expect(area.label, 'Notes');
      expect(area.text, '');
      final select = read('askform-select-open').open as OpenSelect;
      expect((select.shown, select.at, select.total), ('Free', 1, 3));
      expect(select.above, contains('Tier'));
    });

    test('the list of a select that is open is seen', () {
      expect(read('askform-select-list').dropdownOpen, isTrue);
      expect(read('askform-select-open').dropdownOpen, isFalse);
    });

    test('esc hands the keys to the composer: the dialog stays, a second esc cancels', () {
      final s = read('askform-keys-released');
      expect(s.keysInComposer, isTrue);
      expect(s.submitFocused, isFalse);
      expect(formAwaitsSecondEscape(fixtureScreen('askform-keys-released')), isTrue);
      expect(formAwaitsSecondEscape(fixtureScreen('askform-radio-sole')), isFalse);
    });

    test('a wrapped legend and a wrapped label are one row each', () {
      final open = read('askform-wrapped').open as OpenChoice;
      expect(open.rows.first.label, 'Kubernetes cluster with autoscaling and a long label that wraps');
      expect(open.rows.length, 7);
      expect(open.above, contains('Which deployment target should the first release use for'));
    });

    test('a card taller than the pane shows the open group alone, with no Submit row', () {
      final s = read('askform-scrolled');
      final open = s.open as OpenChoice;
      expect(open.rows.length, 13);
      expect(open.rows[1].label, 'B two');
      expect(open.rows.first.label, 'B one', reason: 'the scrollbar is no text');
      expect(s.submitFocused, isFalse);
    });

    test('swipe cards are a dialog nothing here answers', () {
      expect(read('askform-swipe').swipe, isTrue);
      expect(looksLikeFormAsk(fixtureScreen('askform-swipe')), isTrue);
    });

    test('other screens are no form dialog', () {
      expect(looksLikeFormAsk(fixtureScreen('approval-bash')), isFalse);
      expect(looksLikeFormAsk(fixtureScreen('plan-review')), isFalse);
      // The transcript's card of a call that was answered is titled `? Ask`.
      expect(
        looksLikeFormAsk(
          '╭─── ? Ask ───────────╮\n│  Pick one            │\n│  ✓ Alpha             │\n╰──────────────────────╯\n The form returned a = "1".\n',
        ),
        isFalse,
      );
    });
  });

  group('the driver answers the form', () {
    final mixed = askOfHtml(formMixed);
    // ex (checkboxes, CI checked), nm, rep (3), notes, tier.
    const keep = [
      AskAnswer(selected: [1]),
      AskAnswer(custom: ''),
      AskAnswer(custom: '3'),
      AskAnswer(custom: ''),
      AskAnswer(selected: [0]),
    ];

    test('the answers the form already holds are only walked past', () {
      final fake = FakeOmpForm(mixed);
      final run = _drive(fake, mixed, keep);
      _expectAnswered(fake, mixed, keep, run, 'defaults');
      expect(
        [for (final s in run.steps.whereType<AskSend>()) s.keys.join(',')],
        everyElement(anyOf('tab', 'enter')),
        reason: 'nothing is typed or toggled',
      );
    });

    test('every kind of field changed at once', () {
      const answers = [
        AskAnswer(selected: [0, 2]),
        AskAnswer(custom: 'web-shop'),
        AskAnswer(custom: '12'),
        AskAnswer(custom: 'two words'),
        AskAnswer(selected: [2]),
      ];
      final fake = FakeOmpForm(mixed);
      _expectAnswered(fake, mixed, answers, _drive(fake, mixed, answers), 'changed');
    });

    test('a default is cleared, a number replaced, a select stepped back', () {
      const answers = [
        AskAnswer(),
        AskAnswer(custom: ''),
        AskAnswer(custom: ''),
        AskAnswer(custom: ''),
        AskAnswer(selected: [0]),
      ];
      final fake = FakeOmpForm(mixed)..seed(4, checked: {2});
      _expectAnswered(fake, mixed, answers, _drive(fake, mixed, answers), 'cleared');
      expect(fake.textOf(2), '');
    });

    test('from every field and from Submit', () {
      const answers = [
        AskAnswer(selected: [2]),
        AskAnswer(custom: 'x'),
        AskAnswer(custom: '9'),
        AskAnswer(custom: 'note'),
        AskAnswer(selected: [1]),
      ];
      for (var from = 0; from <= 5; from++) {
        final fake = FakeOmpForm(mixed)..focus(from);
        _expectAnswered(fake, mixed, answers, _drive(fake, mixed, answers), 'starting at $from');
      }
    });

    test('a radio: each option, and an own answer in the Other row', () {
      final ask = askOfHtml(formRadioSole);
      for (final answer in const [
        AskAnswer(selected: [0]),
        AskAnswer(selected: [1]),
        AskAnswer(selected: [2]),
        AskAnswer(custom: 'Tên khác — dùng “SQLite” trên Pi'),
      ]) {
        final fake = FakeOmpForm(ask);
        _expectAnswered(fake, ask, [answer], _drive(fake, ask, [answer]), 'radio $answer');
      }
    });

    test('an own answer typed before and left on the Other row of a radio is typed again', () {
      final ask = askOfHtml(formRadioSole);
      final fake = FakeOmpForm(ask)..seed(0, checked: {1}, text: 'kept text', otherChosen: false);
      const answers = [AskAnswer(custom: 'kept text')];
      _expectAnswered(fake, ask, answers, _drive(fake, ask, answers), 'unchosen Other');
    });

    test('an own answer is replaced, and removed from checkboxes', () {
      final ask = askOfHtml(formMixed);
      const answers = [
        AskAnswer(selected: [1], custom: 'new own'),
        AskAnswer(custom: ''),
        AskAnswer(custom: '3'),
        AskAnswer(custom: ''),
        AskAnswer(selected: [0]),
      ];
      final fake = FakeOmpForm(ask)..seed(0, text: 'old own');
      _expectAnswered(fake, ask, answers, _drive(fake, ask, answers), 'replace');
      final drop = [
        answers[0].selected.isEmpty ? answers[0] : const AskAnswer(selected: [1]),
        ...answers.skip(1),
      ];
      final fake2 = FakeOmpForm(ask)..seed(0, text: 'old own');
      _expectAnswered(fake2, ask, drop, _drive(fake2, ask, drop), 'remove');
      expect(fake2.textOf(0), '');
    });

    test('a text that equals its hint is typed, not taken for the hint', () {
      final ask = askOfHtml(formMixed);
      const answers = [
        AskAnswer(selected: [1]),
        AskAnswer(custom: 'my-app'),
        AskAnswer(custom: '3'),
        AskAnswer(custom: ''),
        AskAnswer(selected: [0]),
      ];
      final fake = FakeOmpForm(ask);
      _expectAnswered(fake, ask, answers, _drive(fake, ask, answers), 'hint');
      expect(fake.textOf(1), 'my-app');
    });

    test('the keys back from the composer, and the list of a select shut, before anything else', () {
      final fake = FakeOmpForm(mixed)..press('esc');
      final step = OmpFormDriver(mixed, keep).next(fake.screen());
      expect(step, isA<AskSend>().having((s) => s.keys, 'keys', ['up']));
      final released = FakeOmpForm(mixed)..press('esc');
      _expectAnswered(released, mixed, keep, _drive(released, mixed, keep), 'released');

      final list = OmpFormDriver(mixed, keep).next(fixtureScreen('askform-select-list'));
      expect(list, isA<AskSend>().having((s) => s.keys, 'keys', ['esc']));
    });

    test('two fields alike are told apart by the words above them', () {
      const html =
          '<form><fieldset><legend>Run the linter?</legend>'
          '<label><input type="radio" name="a" value="y" checked> Yes</label>'
          '<label><input type="radio" name="a" value="n"> No</label></fieldset>'
          '<fieldset><legend>Run the tests?</legend>'
          '<label><input type="radio" name="b" value="y" checked> Yes</label>'
          '<label><input type="radio" name="b" value="n"> No</label></fieldset></form>';
      final ask = askOfHtml(html);
      const answers = [
        AskAnswer(selected: [1]),
        AskAnswer(selected: [1]),
      ];
      for (final from in [0, 1]) {
        final fake = FakeOmpForm(ask)..focus(from);
        _expectAnswered(fake, ask, answers, _drive(fake, ask, answers), 'from $from');
      }
    });

    test('a gone dialog is done, swipe cards are not answered, a dead dialog is given up', () {
      final ask = askOfHtml(formRadioSole);
      const answers = [
        AskAnswer(selected: [1]),
      ];
      expect(OmpFormDriver(ask, answers).next('  ⠋ Working… (esc to interrupt)\n'), isA<AskDone>());
      expect(OmpFormDriver(ask, answers).next(fixtureScreen('askform-swipe')), isA<AskMismatch>());
      // A dialog that takes no key: the same screen again and again.
      final d = OmpFormDriver(ask, answers);
      final frozen = FakeOmpForm(ask).screen();
      final steps = [for (var i = 0; i < 4; i++) d.next(frozen)];
      expect(steps.last, isA<AskMismatch>().having((m) => m.why, 'why', contains('did not react')));
    });
  });

  group('any answers from any state', () {
    const many = [
      '<form><p>Intro</p>'
          '<fieldset><legend>Pick a number</legend>'
          '<label><input type="radio" name="n" value="1"> One</label>'
          '<label><input type="radio" name="n" value="2" checked> Two</label>'
          '<label><input type="radio" name="n" value="3"> Three</label></fieldset>'
          '<fieldset><legend>Toppings</legend>'
          '<label><input type="checkbox" name="t" value="a" checked> Anchovies</label>'
          '<label><input type="checkbox" name="t" value="b"> Basil</label>'
          '<label><input type="checkbox" name="t" value="c"> Capers</label></fieldset>'
          '<label>Name <input name="nm" value="zed"></label>'
          '<label>Size <select name="sz"><option value="s">Small</option><option value="m" selected>Medium</option>'
          '<option value="l">Large</option><option value="x">Extra large</option></select></label>'
          '<label>Notes <textarea name="no">Existing note</textarea></label></form>',
    ];
    final words = ['a', 'b c', 'Hà Nội — dự án', '42', 'Other', 'x y z', 'my-app'];

    test('a thousand random answers, start focuses and leftovers', () {
      final rng = Random(19);
      final ask = askOfHtml(many.single);
      for (var round = 0; round < 1000; round++) {
        final answers = [
          for (final q in ask.questions)
            switch (q.control) {
              AskControl.text => AskAnswer(custom: rng.nextInt(4) == 0 ? '' : words[rng.nextInt(words.length)]),
              AskControl.select => AskAnswer(selected: [rng.nextInt(q.options.length)]),
              AskControl.choice when q.multi => AskAnswer(
                selected: [
                  for (var i = 0; i < q.options.length; i++)
                    if (rng.nextBool()) i,
                ],
                custom: rng.nextInt(3) == 0 ? words[rng.nextInt(words.length)] : null,
              ),
              AskControl.choice =>
                rng.nextInt(4) == 0
                    ? AskAnswer(custom: words[rng.nextInt(words.length)])
                    : AskAnswer(selected: [rng.nextInt(q.options.length)]),
            },
        ];
        final fake = FakeOmpForm(ask)..focus(rng.nextInt(ask.questions.length + 1));
        for (final (k, q) in ask.questions.indexed) {
          if (rng.nextInt(3) != 0 || q.control != AskControl.choice) continue;
          fake.seed(
            k,
            checked: {
              for (var i = 0; i < q.options.length; i++)
                if (rng.nextBool() && (q.multi || i == 0)) i,
            },
            text: rng.nextBool() ? words[rng.nextInt(words.length)] : '',
          );
        }
        if (rng.nextInt(5) == 0) fake.press('esc');
        final label = 'round $round: ${_show(answers)}';
        _expectAnswered(fake, ask, answers, _drive(fake, ask, answers), label);
      }
    });
  });
}
