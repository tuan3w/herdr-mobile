import 'package:herdr_mobile/data/observed/observed_contracts.dart';
import 'package:herdr_mobile/data/observed/omp_ask_form.dart';

/// The HTML each `test/fixtures/prompts/omp/askform-*.txt` capture was made
/// from (the `html` argument the real omp 19.6.1 was given), and what the
/// phone reads from it.

const formRadioSole =
    '<form><fieldset><legend>Storage engine</legend>'
    '<label><input type="radio" name="db" value="sqlite" checked> SQLite: one file, no service</label>'
    '<label><input type="radio" name="db" value="pg"> Postgres: concurrent writers</label>'
    '<label><input type="radio" name="db" value="duck"> DuckDB</label></fieldset></form>';

const formMixed =
    '<form><p>Set up the project.</p>'
    '<fieldset><legend>Extras to include</legend>'
    '<label><input type="checkbox" name="ex" value="docker"> Docker image</label>'
    '<label><input type="checkbox" name="ex" value="ci" checked> CI workflow</label>'
    '<label><input type="checkbox" name="ex" value="log"> Changelog</label></fieldset>'
    '<label>Project name <input type="text" name="nm" placeholder="my-app"></label>'
    '<label>Replicas <input type="number" name="rep" value="3" min="1"></label>'
    '<label>Notes <textarea name="notes"></textarea></label>'
    '<fieldset><legend>Tier</legend><select name="tier"><option value="free">Free</option>'
    '<option value="pro">Pro plan</option><option value="team">Team</option></select></fieldset></form>';

const formWrapped =
    '<form><p>Context paragraph that is fairly long so that it wraps over several rows in a narrow phone-sized terminal window.</p>'
    '<fieldset><legend>Which deployment target should the first release use for production traffic?</legend>'
    '<label><input type="radio" name="t" value="k8s"> Kubernetes cluster with autoscaling and a long label that wraps</label>'
    '<label><input type="radio" name="t" value="vm" checked> Plain virtual machine</label>'
    '<label><input type="radio" name="t" value="lambda"> Serverless functions</label>'
    '<label><input type="radio" name="t" value="pi"> Raspberry Pi under the desk</label>'
    '<label><input type="radio" name="t" value="x"> Something else entirely different</label>'
    '<label><input type="radio" name="t" value="y"> Yet another option</label></fieldset>'
    '<fieldset><legend>Features</legend>'
    '<label><input type="checkbox" name="f" value="a"> Alpha feature with a rather long description attached</label>'
    '<label><input type="checkbox" name="f" value="b"> Beta</label></fieldset></form>';

/// The form of the session the owner's phone could not answer (a real call of
/// omp 19.6.1, shortened): a context paragraph, a radio group under a legend
/// and a `<select>`.
const formShowcase =
    '<form>\n'
    '  <p><b>Context.</b> The chip is design-complete and LVS-clean; the only open gate is ~68 DRC spacing markers.</p>\n'
    '  <p>What should I build first for the open-source showcase?</p>\n'
    '  <fieldset>\n'
    '    <legend>Priority</legend>\n'
    '    <label><input type="radio" name="next" value="finish_drc" checked> Finish the chip first — close the in-flight DRC gate</label>\n'
    '    <label><input type="radio" name="next" value="packaging"> Open-source packaging — license + what ships</label>\n'
    '    <label><input type="radio" name="next" value="gpt_stack"> Full GPT demo — tinygrad-style backend</label>\n'
    '  </fieldset>\n'
    '  <fieldset>\n'
    '    <legend>License (for the packaging option)</legend>\n'
    '    <select name="license">\n'
    '      <option value="apache2">Apache-2.0 (patent grant, common for silicon/EDA)</option>\n'
    '      <option value="mit">MIT (maximally permissive)</option>\n'
    '    </select>\n'
    '  </fieldset>\n'
    '</form>';

/// The questions of [html]; fails the test that reads a form the phone cannot.
List<AskQuestion> questionsOf(String html) => parseAskHtml(html)!.questions;

/// [html] as the call the mapper reads.
PendingAsk askOfHtml(String html, {String id = 'call'}) {
  final form = parseAskHtml(html)!;
  return PendingAsk(toolCallId: id, questions: form.questions, form: true, context: form.context);
}
