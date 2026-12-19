import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/data/observed/observed_contracts.dart';
import 'package:herdr_mobile/data/acp/acp_models.dart';
import 'package:herdr_mobile/data/observed/omp_ask_form.dart';
import 'package:herdr_mobile/data/repositories/observed_requests.dart';

import 'support/omp_ask_fixtures.dart';
import 'support/omp_form_fixtures.dart';

void main() {
  group('the questions of an omp 19 ask form', () {
    test('a radio group is one question asked by its legend, with its preselected option', () {
      final q = questionsOf(formRadioSole).single;
      expect(q.id, 'db');
      expect(q.question, 'Storage engine');
      expect(q.control, AskControl.choice);
      expect(q.multi, isFalse);
      expect(
        [for (final o in q.options) o.label],
        ['SQLite: one file, no service', 'Postgres: concurrent writers', 'DuckDB'],
      );
      expect([for (final o in q.options) o.value], ['sqlite', 'pg', 'duck']);
      expect(q.recommended, 0);
      expect(q.other, isTrue, reason: 'omp adds the free-text Other row to a group of two or more options');
    });

    test('every control is a question, in the order the dialog walks them', () {
      final qs = questionsOf(formMixed);
      expect([for (final q in qs) q.id], ['ex', 'nm', 'rep', 'notes', 'tier']);
      expect(
        [for (final q in qs) q.control],
        [AskControl.choice, AskControl.text, AskControl.text, AskControl.text, AskControl.select],
      );
      expect(qs[0].multi, isTrue);
      expect(qs[0].defaults, [1]);
      expect(qs[1].placeholder, 'my-app');
      expect(qs[2].type, 'number');
      expect(qs[2].initial, '3');
      expect(qs[3].type, 'textarea');
      expect(qs[4].other, isFalse, reason: 'a select has no Other row');
      expect(qs[4].defaults, [0], reason: 'a select always has a selection: the first option unless one is marked');
    });

    test('a question is its own label, else the text right before it, else its legend', () {
      const html =
          '<form><p>Which database?</p><label><input type="radio" name="db" value="a"> A</label>'
          '<label><input type="radio" name="db" value="b"> B</label>'
          '<fieldset><legend>Tier</legend><p>Pick a plan</p>'
          '<label><input type="radio" name="plan" value="1"> One</label>'
          '<label><input type="radio" name="plan" value="2"> Two</label></fieldset>'
          '<fieldset><legend>Terms</legend><label><input type="checkbox" name="ok" value="y"> I agree</label></fieldset>'
          '<input type="text" name="sentry_dsn"></form>';
      final qs = questionsOf(html);
      expect([for (final q in qs) q.question], ['Which database?', 'Pick a plan', 'Terms', 'sentry dsn']);
      expect(qs[1].heading, 'Tier', reason: 'the dialog draws the legend over the text before the group');
      expect(qs[2].options, hasLength(1));
      expect(qs[2].other, isFalse, reason: 'a lone checkbox has no Other row');
    });

    test('a group that has its own Other option gets no second one', () {
      final q = questionsOf(
        '<form><label><input type="radio" name="a" value="1"> One</label>'
        '<label><input type="radio" name="a" value="2"> Other (say which)</label></form>',
      ).single;
      expect(q.other, isFalse);
    });

    test('the context is what the agent wrote around its questions, not the questions', () {
      final form = parseAskHtml(formShowcase)!;
      expect(form.context, startsWith('Context. The chip is design-complete'));
      expect(form.context, contains('What should I build first for the open-source showcase?'));
      expect(form.context, isNot(contains('License (for the packaging option)')));
      expect(form.questions.map((q) => q.question), ['Priority', 'License (for the packaging option)']);
      expect(form.questions.first.heading, '');
    });

    test('lists and code of the form are context, and end the text before a field', () {
      final form = parseAskHtml(
        '<form><ul><li>one</li><li>two</li></ul><pre>\nA => B\n</pre>'
        '<label>Name <input name="n"></label></form>',
      )!;
      expect(form.context, '- one\n- two\n\nA => B');
    });

    test('forms the keys cannot finish stay in the terminal', () {
      for (final html in [
        '<form><booldeck><card name="a"><p>Fix it?</p></card></booldeck></form>',
        '<form><input type="text"></form>',
        '<form><select name="s" multiple><option>a</option><option>b</option></select></form>',
        '<form><label><input type="radio" name="r" value="a" disabled> A</label><label><input type="radio" name="r" value="b"> B</label></form>',
        '<form><table><tr><td>Pick <input type="radio" name="r" value="a"></td></tr></table></form>',
        '<form><p>Nothing to answer</p></form>',
      ]) {
        expect(parseAskHtml(html), isNull, reason: html);
      }
    });

    test('hidden inputs, buttons and files are no field', () {
      final qs = questionsOf(
        '<form><input type="hidden" name="h" value="1"><button>Go</button><input type="submit">'
        '<input type="file" name="f"><label>Name <input name="n"></label></form>',
      );
      expect([for (final q in qs) q.id], ['n']);
    });
  });

  group('the forms behind the captures read as the dialogs drew them', () {
    test('the legend and the options are the words on the screen', () {
      final screen = fixtureScreen('askform-radio-sole');
      final q = questionsOf(formRadioSole).single;
      expect(screen, contains(q.question));
      for (final o in q.options) {
        expect(screen, contains(o.label));
      }
    });
  });

  group('the card the person fills in', () {
    final ask = askOfHtml(formShowcase);

    test('the agent’s words lead, then the question; one field per question', () {
      final r = askRequest(ask, sessionId: 'p', agentLabel: 'omp');
      expect(r.message, startsWith('Context. The chip is design-complete'));
      expect(r.message, endsWith('2 questions from omp'));
      expect(
        [for (final f in r.schema!.fields) f.name],
        ['q0', 'q0_other', 'q1'],
        reason: 'a select has no own answer',
      );
      final radio = r.schema!.fields[0] as EnumField;
      expect([for (final c in radio.options) c.value], ['0', '1', '2', 'other']);
      expect(radio.defaultValue, '0');
      final select = r.schema!.fields[2] as EnumField;
      expect([for (final c in select.options) c.value], ['0', '1'], reason: 'no Other for a select');
    });

    test('text fields are text, with what they hold', () {
      final mixed = askOfHtml(formMixed);
      final r = askRequest(mixed, sessionId: 'p', agentLabel: 'omp');
      final rep = r.schema!.fields.whereType<StringField>().firstWhere((f) => f.name == 'q2');
      expect((rep.title, rep.defaultValue), ('Replicas', '3'));
      expect(r.schema!.fields.whereType<MultiEnumField>().single.defaultValues, ['1']);
    });

    test('answers are read back: a choice, a select, an own answer, a text', () {
      final mixed = askOfHtml(formMixed);
      final a = askAnswers(mixed, {
        'q0': ['0', 'other'],
        'q0_other': ' Dockerfile ',
        'q1': 'web',
        'q2': '7',
        'q3': '',
        'q4': '2',
      });
      expect(a.problem, isNull);
      expect(
        [for (final x in a.answers) x.selected],
        [
          [0],
          [],
          [],
          [],
          [2],
        ],
      );
      expect([for (final x in a.answers) x.custom], ['Dockerfile', 'web', '7', '', null]);
    });

    test('what cannot be typed into one line, and an Other with no text, are refused', () {
      final mixed = askOfHtml(formMixed);
      Map<String, Object?> ok() => {
        'q0': ['1'],
        'q1': 'a',
        'q2': '1',
        'q3': '',
        'q4': '0',
      };
      expect(askAnswers(mixed, {...ok(), 'q1': 'one\ntwo'}).problem, contains('one line'));
      expect(
        askAnswers(mixed, {
          ...ok(),
          'q0': ['other'],
        }).problem,
        contains('Type your own answer'),
      );
      final radio = askOfHtml(formRadioSole);
      expect(askAnswers(radio, const {}).problem, contains('Choose an answer'));
    });
  });

  group('the result the agent recorded', () {
    final ask = askOfHtml(formShowcase);
    const result = 'User answers:\n{\n  "next": "gpt_stack",\n  "license": "apache2"\n}';
    const gpt = [
      AskAnswer(selected: [2]),
      AskAnswer(selected: [0]),
    ];

    test('says what was answered: values by name, not labels', () {
      expect(askResultMatches(result, ask, gpt), isTrue);
    });

    test('another answer, an own answer, or nothing recorded does not match', () {
      expect(
        askResultMatches(result, ask, const [
          AskAnswer(selected: [1]),
          AskAnswer(selected: [0]),
        ]),
        isFalse,
      );
      expect(
        askResultMatches(result, ask, const [
          AskAnswer(selected: [2]),
          AskAnswer(selected: [1]),
        ]),
        isFalse,
      );
      expect(
        askResultMatches(result, ask, const [
          AskAnswer(custom: 'mine'),
          AskAnswer(selected: [0]),
        ]),
        isFalse,
      );
      expect(askResultMatches(null, ask, gpt), isFalse);
      expect(askResultMatches('Ask tool was cancelled by the user', ask, gpt), isFalse);
    });

    test('an own answer replaces a radio’s value; checkboxes are an array with it last; text is text or a number', () {
      final mixed = askOfHtml(formMixed);
      const answers = [
        AskAnswer(selected: [0, 2], custom: 'Dockerfile'),
        AskAnswer(custom: 'web'),
        AskAnswer(custom: '7'),
        AskAnswer(custom: ''),
        AskAnswer(selected: [2]),
      ];
      const recorded =
          'User answers:\n{"ex": ["log", "docker", "Dockerfile"], "nm": "web", "rep": 7, "notes": "", "tier": "team"}';
      expect(askResultMatches(recorded, mixed, answers), isTrue);
      expect(askResultMatches(recorded.replaceFirst('"rep": 7', '"rep": "7"'), mixed, answers), isFalse);
      expect(askResultMatches(recorded.replaceFirst('"team"', '"pro"'), mixed, answers), isFalse);
      final radio = askOfHtml(formRadioSole);
      expect(askResultMatches('User answers:\n{"db": "my own"}', radio, const [AskAnswer(custom: 'my own')]), isTrue);
    });

    test('a timeout submits the form’s own values, which is not the answer given', () {
      const timedOut = 'No answer before the timeout; submitted the form\'s current values:\n{"next": "gpt_stack"}';
      expect(askResultMatches(timedOut, ask, gpt), isFalse);
    });
  });
}
