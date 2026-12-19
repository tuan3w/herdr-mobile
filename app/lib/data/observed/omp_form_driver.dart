import 'observed_contracts.dart';
import 'omp_ask_driver.dart' show AskDone, AskMismatch, AskSend, AskStep, askCell, askKey, askScreenLines, askScrollbar;

/// Answers omp 19's question tool by KEYS, from what the pane shows.
///
/// omp 19 asks with one HTML form and draws it as ONE card (`HtmlFormDialog`,
/// packages/coding-agent/src/ui/forms/html-form/, tried on omp 19.6.1, source
/// read at 19.8.4). No tabs: every field is in the card, in document order, the
/// OPEN one drawn whole and the others folded to a mark and their answer, then
/// a `Submit` row. A card taller than 70% of the pane shows only the open
/// group, so the other fields and `Submit` may be out of view.
///
/// ```
/// ╭─ Ask · 3 of 5 answered ──────────────╮
/// │ Set up the project.                  │   context of the form, always shown
/// │                                      │
/// │ Extras to include                    │   the open field: its legend,
/// │   ☐ Docker image                     │   then its rows
/// │ ❯ ☑ CI workflow                      │   ❯ marks the cursor row
/// │   ☐ Other: type your own             │   the free-text answer, last
/// │                                      │
/// │ ✓ Replicas                           │   a folded field: ✓ answered,
/// │   3                                  │   ○ not, then its answer
/// │ ✓ Tier                               │   (a choice folds to its options
/// │    ✓ Free   Pro plan   Team          │   with ✓ on the chosen ones, cut
/// │                                      │   to the width)
/// │   Submit                             │   `❯ Submit` when it has the focus
/// ╰──────────────────────────────────────╯
/// ```
///
/// An open text field is `❯ Label` over `│ text`; an open `<select>` is its
/// legend, a lone `❯` and `│ ‹ Free ›  1/3`.
///
/// Keys (tried on a real omp 19.6.1, see `test/fixtures/prompts/omp/askform-*`):
///
/// | key | where | effect |
/// | --- | --- | --- |
/// | `up` / `down` | choice rows | the cursor one row; past the first or last row it leaves for the neighbouring field |
/// | `space` | an option | picks it (a radio) or toggles it (a checkbox); on the Other row it types a space |
/// | any text | the Other row, a text field | types there; typing on a radio's Other row chooses it |
/// | `ctrl+e`, `ctrl+u` | a text box | the caret to the end, the line before it deleted |
/// | `left` / `right` | a `<select>` | the previous / next option, chosen at once |
/// | `tab` / `shift+tab` | a field | the next / previous field (`tab` on Submit hands the keys to the composer) |
/// | `enter` | Submit | submits |
/// | `esc` | anywhere | hands the keys to the composer ("answer the questions above, or type here to skip them"); a second `esc` cancels the call |
/// | `up` | composer, dialog waiting | takes the keys back |
///
/// The screen is the truth, as in the older driver: [OmpFormDriver.next] reads
/// one screen and gives ONE next thing to send. A field is set while it is
/// open (its rows are in view, so the check is exact), then left with `tab`;
/// folded rows cut their words, so they are never read back. The tool's own
/// result in the log has the last word (`askResultMatches`).

final _topBox = RegExp(r'^╭─+ (.+?) ─*╮$');
final _title = RegExp(r'^Ask(?: · (\d+) of (\d+)( answered)?)?(?: \((\d+)s\))?$');
final _row = RegExp(r'^([❯>\uf054]|\s) (○|◉|☐|☑|\( \)|\(o\)|\[ \]|\[x\]|[\uf14a\uf096\uf192\uf10c])(?: (.*))?$');
const _checked = {'◉', '☑', '(o)', '[x]', '\uf14a', '\uf192'};
const _boxed = {'☐', '☑', '[ ]', '[x]', '\uf14a', '\uf096'};
final _selectLine = RegExp(r'^\s*│ ‹ (.*) ›\s+(\d+)/(\d+)\s*$');
final _otherRow = RegExp(r'^Other(?::\s*(.*)|…)?$');

/// What omp draws in the composer while the dialog has handed it the keys.
const _released = 'answer the questions above';

/// An option row as drawn in the open field.
class FormRow {
  const FormRow({required this.label, required this.cursor, required this.checked, required this.multi});

  /// Wrapped lines joined with a space.
  final String label;
  final bool cursor;
  final bool checked;

  /// A checkbox, not a radio.
  final bool multi;
}

/// The open field of the card.
sealed class FormOpen {
  const FormOpen({required this.above});

  /// The card's text above the field's own rows, to tell fields alike apart.
  final String above;
}

/// A radio or checkbox group: its rows (the `Other` row last).
final class OpenChoice extends FormOpen {
  const OpenChoice({required super.above, required this.rows});
  final List<FormRow> rows;

  int? get cursorRow {
    final i = rows.indexWhere((r) => r.cursor);
    return i < 0 ? null : i;
  }
}

/// A text, number or textarea field: its label line (after `❯`) and its text.
final class OpenText extends FormOpen {
  const OpenText({required super.above, required this.label, required this.text});
  final String label;

  /// The rows of the box joined with a line break. A hint for an empty field is
  /// in it: plain text cannot tell the two apart.
  final String text;
}

/// A `<select>`: the option it stands on, `at` of `total`, from 1.
final class OpenSelect extends FormOpen {
  const OpenSelect({required super.above, required this.shown, required this.at, required this.total});
  final String shown;
  final int at;
  final int total;
}

/// What the form dialog on a screen says.
class FormScreen {
  const FormScreen({
    required this.title,
    required this.swipe,
    required this.keysInComposer,
    required this.submitFocused,
    required this.dropdownOpen,
    required this.open,
  });

  final String title;

  /// A `<booldeck>` of swipe cards, which no key plan here answers.
  final bool swipe;

  /// The dialog handed the keys to the composer: nothing sent reaches the form
  /// before `up` takes them back.
  final bool keysInComposer;

  /// `❯ Submit`.
  final bool submitFocused;

  /// A `<select>`'s list of options is open over the card.
  final bool dropdownOpen;

  /// The open field; null when Submit has the focus or nothing of it is in view.
  final FormOpen? open;

  /// Same dialog, same cursor, same text.
  String get fingerprint => [
    title,
    keysInComposer,
    submitFocused,
    dropdownOpen,
    switch (open) {
      OpenChoice(:final rows) => [for (final r in rows) '${r.cursor}${r.checked}${r.label}'].join('|'),
      OpenText(:final text) => text,
      OpenSelect(:final at) => '$at',
      null => '-',
    },
  ].join('\n');
}

/// Whether omp's form dialog is on [screen]: its box, titled `Ask`, at the
/// bottom of the pane.
bool looksLikeFormAsk(String screen) => parseFormScreen(screen) != null;

/// Whether the dialog on [screen] handed the keys to the composer: the next
/// `esc` cancels the question (the first one only hands the keys over).
bool formAwaitsSecondEscape(String screen) => parseFormScreen(screen)?.keysInComposer ?? false;

/// Reads the form dialog out of [screen] (plain or ANSI; whole rows of the
/// pane, at least the dialog's height); null when none is showing.
FormScreen? parseFormScreen(String screen) {
  final lines = askScreenLines(screen);
  var top = -1;
  RegExpMatch? title;
  for (var i = lines.length - 1; i >= 0; i--) {
    final m = _topBox.firstMatch(lines[i].trimLeft());
    if (m == null) continue;
    top = i;
    title = _title.firstMatch(m[1]!);
    break; // the last titled box wins; an earlier one is a finished call (`? Ask`)
  }
  if (top < 0 || title == null) return null;
  var bottom = -1;
  for (var i = top + 1; i < lines.length; i++) {
    if (lines[i].trimLeft().startsWith('╰')) {
      bottom = i;
      break;
    }
  }
  if (bottom < 0) return null;
  // The dialog sits at the bottom of the pane: the status line and the composer
  // are all that follows it.
  final after = [
    for (final l in lines.skip(bottom + 1))
      if (l.trim().isNotEmpty) l,
  ];
  if (after.length > 8) return null;
  final swipe = title[1] != null && title[3] == null;

  final cells = <String>[];
  for (var i = top + 1; i < bottom; i++) {
    if (lines[i].trimLeft().startsWith('├')) continue;
    final c = askCell(lines[i]);
    if (c != null) cells.add(c.replaceFirst(askScrollbar, '').trimRight());
  }
  var last = cells.length - 1;
  while (last >= 0 && cells[last].trim().isEmpty) {
    last--;
  }
  final submit = last >= 0 && cells[last].trim().endsWith('Submit') ? cells[last].trim() : null;
  final released = after.any((l) => l.contains(_released));

  return FormScreen(
    title: title[0]!,
    swipe: swipe,
    keysInComposer: released,
    submitFocused: submit != null && submit.startsWith('❯') && !released,
    dropdownOpen: cells.any((c) => c.startsWith('  ╭')),
    open: swipe ? null : _readOpen(cells),
  );
}

FormOpen? _readOpen(List<String> cells) {
  // A choice: option rows, with the wrapped rest of a label under them.
  final first = cells.indexWhere(_row.hasMatch);
  if (first >= 0) {
    final rows = <FormRow>[];
    var label = '';
    var cursor = false, checked = false, multi = false, have = false;
    void flush() {
      if (have) rows.add(FormRow(label: label.trim(), cursor: cursor, checked: checked, multi: multi));
      have = false;
    }

    for (var i = first; i < cells.length; i++) {
      final c = cells[i];
      if (c.trim().isEmpty) break;
      final m = _row.firstMatch(c);
      if (m != null) {
        flush();
        cursor = m[1] != ' ' && m[1]!.trim().isNotEmpty;
        checked = _checked.contains(m[2]);
        multi = _boxed.contains(m[2]);
        label = m[3] ?? '';
        have = true;
      } else if (have && c.startsWith('    ')) {
        label = '$label ${c.trim()}';
      } else {
        break;
      }
    }
    flush();
    return OpenChoice(above: cells.take(first).join('\n'), rows: rows);
  }
  // A text field or a <select>: the line with the cursor.
  for (var i = 0; i < cells.length; i++) {
    final c = cells[i];
    if (c != '❯' && !c.startsWith('❯ ')) continue;
    final rest = c.length > 1 ? c.substring(2).trim() : '';
    if (rest == 'Submit') return null;
    final above = cells.take(i).join('\n');
    final boxed = <String>[];
    for (var j = i + 1; j < cells.length; j++) {
      final b = cells[j];
      if (!b.startsWith('  │')) break;
      boxed.add(b);
    }
    if (rest.isEmpty) {
      final sel = boxed.isEmpty ? null : _selectLine.firstMatch(boxed.first);
      if (sel == null) return null;
      return OpenSelect(above: above, shown: sel[1]!.trim(), at: int.parse(sel[2]!), total: int.parse(sel[3]!));
    }
    final text = [for (final b in boxed) b.substring(3).replaceFirst(RegExp(r'^ '), '')];
    while (text.isNotEmpty && text.last.trim().isEmpty) {
      text.removeLast();
    }
    return OpenText(above: above, label: rest, text: text.join('\n'));
  }
  return null;
}

// ------------------------------------------------------------------ driver

/// Plans the keys that answer one [PendingAsk] (an HTML form) with [answers]
/// (one per question, same order). One instance per attempt; call [next] with
/// each fresh screen.
class OmpFormDriver {
  OmpFormDriver(this.ask, this.answers, {this.maxSteps = 120})
    : assert(answers.length == ask.questions.length, 'one answer per question');

  final PendingAsk ask;
  final List<AskAnswer> answers;

  /// Steps after which the driver gives up ([AskMismatch]).
  final int maxSteps;

  int _steps = 0;
  int _repeats = 0;
  String? _lastPrint;
  bool _lastWasSend = false;

  /// Fields set and left: the driver does not look at them again.
  final _done = <int>{};

  /// The field the last keys meant to leave the dialog on: it settles which of
  /// two alike fields is the open one.
  int? _expected;

  /// Per question: what its options were last seen to be, so a checkbox that
  /// scrolled out of view is not guessed.
  final _known = <int, Map<int, bool>>{};

  /// Fields where the driver typed already: a second time means the field did
  /// not take the text.
  final _typed = <int>{};

  int get _n => ask.questions.length;

  /// The next step for [screen].
  AskStep next(String screen) {
    final s = parseFormScreen(screen);
    final step = s == null ? const AskDone() : _plan(s);
    if (step is AskSend) {
      if (++_steps > maxSteps) return const AskMismatch('too many steps');
      final print = s?.fingerprint;
      _repeats = _lastWasSend && _lastPrint == print ? _repeats + 1 : 0;
      if (_repeats >= 2) return const AskMismatch('the dialog did not react to the keys');
      _lastPrint = print;
      _lastWasSend = true;
    } else {
      _lastWasSend = false;
    }
    return step;
  }

  AskStep _plan(FormScreen s) {
    if (s.swipe) return const AskMismatch('swipe cards cannot be answered from here');
    if (s.keysInComposer) {
      return const AskSend(keys: ['up'], why: 'take the keys back from the composer');
    }
    if (s.dropdownOpen) return const AskSend(keys: ['esc'], why: 'close the open list of options');
    final at = s.submitFocused ? _n : _openIndex(s);
    if (at == null) return const AskMismatch('cannot tell which field is open');
    _expected = at;
    final target = _done.length >= _n ? _n : List.generate(_n, (i) => i).firstWhere((i) => !_done.contains(i));
    if (at == _n) {
      if (target == _n) return const AskSend(keys: ['enter'], submits: true, why: 'submit the answers');
      _expected = target;
      return AskSend(keys: List.filled(_n - target, 'shift+tab'), why: 'back to field ${target + 1}');
    }
    if (at != target) {
      _expected = target;
      return AskSend(
        keys: List.filled((target - at).abs(), target > at ? 'tab' : 'shift+tab'),
        why: 'to field ${target + 1}',
      );
    }
    final open = s.open!;
    final step = switch (open) {
      OpenChoice() => _choice(at, open),
      OpenSelect() => _select(at, open),
      OpenText() => _text(at, open),
    };
    if (step != null) return step;
    _done.add(at);
    _expected = at + 1;
    return AskSend(keys: const ['tab'], why: 'field ${at + 1} is set, next');
  }

  // ------------------------------------------------------ which field is open

  int? _openIndex(FormScreen s) {
    final open = s.open;
    if (open == null) return null;
    final qs = ask.questions;
    var fits = <int>[];
    for (var i = 0; i < qs.length; i++) {
      final q = qs[i];
      final ok = switch (open) {
        OpenChoice() => q.control == AskControl.choice && _rowsFit(q, open.rows),
        OpenSelect() =>
          q.control == AskControl.select &&
              q.options.length == open.total &&
              open.at >= 1 &&
              askKey(q.options[open.at - 1].label).startsWith(askKey(open.shown)),
        OpenText() => q.control == AskControl.text && askKey(open.label).startsWith(askKey(q.question)),
      };
      if (ok) fits.add(i);
    }
    if (fits.length > 1) {
      // The words above the field: the closest to its rows are its own (the
      // fields before it are folded above, with their questions).
      final above = askKey(open.above);
      final at = {for (final i in fits) i: _lastNamed(qs[i], above)};
      final best = at.values.reduce((a, b) => a > b ? a : b);
      if (best >= 0) {
        fits = [
          for (final e in at.entries)
            if (e.value == best) e.key,
        ];
      }
    }
    if (fits.length > 1 && fits.contains(_expected)) return _expected;
    return fits.length == 1 ? fits.single : null;
  }

  /// Where in [above] (letters and digits only) the question or legend of [q]
  /// is named last; -1 when it is not.
  int _lastNamed(AskQuestion q, String above) {
    final a = askKey(q.question), h = askKey(q.heading);
    return [
      a.isEmpty ? -1 : above.lastIndexOf(a),
      h.isEmpty ? -1 : above.lastIndexOf(h),
    ].reduce((x, y) => x > y ? x : y);
  }

  /// Per row: the option index, `-1` for the Other row, null for none of
  /// [q]'s. The rows are a window of the options, in order.
  List<int?> _align(AskQuestion q, List<FormRow> rows) {
    final out = <int?>[];
    var next = 0;
    for (final (r, row) in rows.indexed) {
      final k = askKey(row.label);
      int? found;
      for (var i = next; i < q.options.length; i++) {
        if (askKey(q.options[i].label) == k) {
          found = i;
          break;
        }
      }
      if (found == null && q.other && r == rows.length - 1 && _otherRow.hasMatch(row.label)) {
        out.add(-1);
        continue;
      }
      if (found != null) next = found + 1;
      out.add(found);
    }
    return out;
  }

  bool _rowsFit(AskQuestion q, List<FormRow> rows) {
    if (rows.isEmpty || rows.any((r) => r.multi != q.multi)) return false;
    return !_align(q, rows).any((a) => a == null);
  }

  // ----------------------------------------------------------------- choices

  /// What the Other row holds: its text, nothing for the hint.
  static String _customOf(FormRow other) {
    final t = (_otherRow.firstMatch(other.label)?[1] ?? '').trim();
    return t == 'type your own' ? '' : t;
  }

  List<String> _moves(int from, int to) => List.filled((to - from).abs(), to > from ? 'down' : 'up');

  /// Sets the Other row's text to [want] while the cursor is on it: the step
  /// that gets nearer, or null when it is set. [chosen] says the row has to be
  /// ticked too (a radio's Other counts once typed into).
  AskStep? _setOther(int k, FormRow row, String want, {required bool chosen}) {
    final shown = _customOf(row);
    if (shown == want && (want.isEmpty || !chosen || row.checked)) return null;
    // Typed text stays on a radio's Other row after another option was picked:
    // clearing it and typing again is what chooses it again.
    if (shown.isNotEmpty) return const AskSend(keys: ['ctrl+e', 'ctrl+u'], why: 'clear the own answer');
    if (want.isEmpty) return null;
    if (!_typed.add(k)) return const AskMismatch('the Other row did not take the text');
    return AskSend(text: want, why: 'type the own answer');
  }

  AskStep? _choice(int k, OpenChoice open) {
    final q = ask.questions[k];
    final a = answers[k];
    final n = q.options.length;
    final align = _align(q, open.rows);
    final cr = open.cursorRow;
    if (cr == null || align[cr] == null) return const AskMismatch('cannot find the cursor row');
    final cursor = align[cr]! == -1 ? n : align[cr]!;
    final otherAt = align.indexOf(-1);
    final other = otherAt < 0 ? null : open.rows[otherAt];
    final custom = q.other ? (a.custom?.trim() ?? '') : '';
    final wants = {
      for (final i in a.selected)
        if (i >= 0 && i < n) i,
    }.toList()..sort();

    // Rows in view are read every time; rows out of view keep what was last seen.
    final known = _known.putIfAbsent(k, () => {});
    for (var r = 0; r < open.rows.length; r++) {
      final i = align[r]!;
      if (i >= 0) known[i] = open.rows[r].checked;
    }

    if (!q.multi) {
      if (custom.isNotEmpty) {
        if (other == null) return AskSend(keys: _moves(cursor, n), why: 'scroll to the Other row');
        if (cursor != n) return AskSend(keys: _moves(cursor, n), why: 'to the Other row');
        return _setOther(k, other, custom, chosen: true);
      }
      if (wants.length != 1) return const AskMismatch('a single choice needs one answer');
      final w = wants.single;
      final wi = align.indexOf(w);
      if (wi >= 0 && open.rows[wi].checked) return null;
      return AskSend(keys: [..._moves(cursor, w), 'space'], why: 'choose ${q.options[w].label}');
    }

    // Checkboxes.
    final toggles = <int>[
      for (var i = 0; i < n; i++)
        if (known.containsKey(i) && known[i] != wants.contains(i)) i,
    ];
    if (toggles.isNotEmpty) {
      final keys = <String>[];
      var at = cursor;
      final left = [...toggles];
      while (left.isNotEmpty) {
        left.sort((x, y) => (x - at).abs().compareTo((y - at).abs()));
        final t = left.removeAt(0);
        keys
          ..addAll(_moves(at, t))
          ..add('space');
        at = t;
        known[t] = !known[t]!;
      }
      return AskSend(keys: keys, why: 'toggle ${toggles.map((i) => q.options[i].label).join(', ')}');
    }
    final unseen = [
      for (var i = 0; i < n; i++)
        if (!known.containsKey(i)) i,
    ];
    if (unseen.isNotEmpty) {
      unseen.sort((x, y) => (x - cursor).abs().compareTo((y - cursor).abs()));
      return AskSend(keys: _moves(cursor, unseen.first), why: 'scroll to ${q.options[unseen.first].label}');
    }
    if (q.other) {
      if (other == null) return AskSend(keys: _moves(cursor, n), why: 'scroll to the Other row');
      if (_customOf(other) != custom) {
        if (cursor != n) return AskSend(keys: _moves(cursor, n), why: 'to the Other row');
        return _setOther(k, other, custom, chosen: false);
      }
    }
    return null;
  }

  // ------------------------------------------------------------------ select

  AskStep? _select(int k, OpenSelect open) {
    final q = ask.questions[k];
    final a = answers[k];
    if (a.selected.length != 1 || a.selected.single < 0 || a.selected.single >= q.options.length) {
      return const AskMismatch('a select needs one answer');
    }
    final want = a.selected.single;
    final at = open.at - 1;
    if (at == want) return null;
    return AskSend(
      keys: List.filled((want - at).abs(), want > at ? 'right' : 'left'),
      why: 'select ${q.options[want].label}',
    );
  }

  // -------------------------------------------------------------------- text

  AskStep? _text(int k, OpenText open) {
    final q = ask.questions[k];
    final want = (answers[k].custom ?? '').trim();
    final shown = open.text.trim();
    final hint = q.placeholder.trim().isNotEmpty && shown == q.placeholder.trim() && !_typed.contains(k);
    if (want.isEmpty) {
      return shown.isEmpty || hint ? null : const AskSend(keys: ['ctrl+e', 'ctrl+u'], why: 'clear the field');
    }
    if (shown == want && !hint) return null;
    if (shown.isNotEmpty && !hint) return const AskSend(keys: ['ctrl+e', 'ctrl+u'], why: 'clear the field');
    if (!_typed.add(k)) return const AskMismatch('the field did not take the text');
    return AskSend(text: want, why: 'type the answer');
  }
}
