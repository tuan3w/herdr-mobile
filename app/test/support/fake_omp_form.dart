import 'dart:math' as math;

import 'package:herdr_mobile/data/observed/observed_contracts.dart';

/// A small model of omp 19's HTML form dialog (`HtmlFormModel` and
/// `HtmlFormDialog`, packages/coding-agent/src/ui/forms/html-form/, tried on
/// omp 19.6.1): it takes herdr key names and pasted text like the real one and
/// draws the same card in plain text, so the key plans in
/// `omp_form_driver_test.dart` can run against it.
///
/// How faithful it is: `omp_form_driver_test.dart` replays the key sequences
/// that produced each screen in `test/fixtures/prompts/omp/askform-*.txt` and
/// requires the drawn card to equal the captured one row for row. Keys are
/// modelled from the source (what Tab, Enter, Space, the arrows, Esc, Ctrl+E
/// and Ctrl+U do) and checked on a real omp for the sequences those captures
/// hold. NOT modelled: scrolling of a card taller than the pane (and its
/// scrollbar), a `<select>`'s list of options (Space opens it), notes,
/// pictures, the countdown, error marks, hints such as `≥ 1`, the cut of a
/// folded row's options, colours.
class FakeOmpForm {
  FakeOmpForm(this.ask, {this.cols = 100, this.status = 'Asking questions'})
    : _fields = [for (final q in ask.questions) _Field(q)] {
    _enter(0);
  }

  final PendingAsk ask;
  final int cols;
  final String status;
  final List<_Field> _fields;

  /// The field with the cursor, or null for the Submit row.
  int? _active;
  bool released = false;
  bool closed = false;
  bool cancelled = false;

  /// What the dialog handed back on submit: per question the selected option
  /// indexes (a text field: none) and the own answer or the text.
  List<AskAnswer>? submitted;

  /// Keys that did something, for tests.
  final log = <String>[];

  /// The card keeps the height of the tallest layout it has had (the real one
  /// does not shrink while its fields are walked).
  int _height = 0;

  int? get active => _active;

  /// The text of field [k] (own answer of a choice, text of a text field).
  String textOf(int k) => _fields[k].isText ? _fields[k].text : _fields[k].other;

  Set<int> checkedOf(int k) => {..._fields[k].checked};

  /// Puts field [k] in a state the person could have left it in.
  void seed(int k, {Set<int>? checked, String? text, bool? otherChosen}) {
    final f = _fields[k];
    if (checked != null) {
      f.checked
        ..clear()
        ..addAll(checked);
    }
    if (text != null) {
      if (f.isText) {
        f.text = text;
      } else {
        f.other = text;
        f.otherChosen = otherChosen ?? (text.isNotEmpty && (f.q.multi || f.checked.isEmpty));
      }
      f.cursor = 0;
    }
  }

  /// Starts with the cursor on field [k] (or the Submit row for `ask.questions.length`).
  void focus(int k) => k >= _fields.length ? _active = null : _enter(k);

  // ------------------------------------------------------------------- keys

  void press(String key) {
    _press(key);
    _height = math.max(_height, _body().length);
  }

  void _press(String key) {
    log.add(key);
    if (closed) return;
    if (released) {
      if (key == 'esc') {
        cancelled = true;
        closed = true;
      } else if (key == 'up') {
        released = false;
      }
      return; // anything else is typed into the composer
    }
    if (key == 'esc') {
      released = true;
      return;
    }
    final a = _active;
    if (a == null) return _submitKey(key);
    if (key == 'tab') return _next();
    if (key == 'shift+tab') return _previous();
    final f = _fields[a];
    if (f.isText) return _textKey(a, f, key);
    if (f.q.control == AskControl.select) return _selectKey(a, f, key);
    _choiceKey(a, f, key);
  }

  /// Text pasted (or typed): into the box the cursor is in.
  void paste(String text) {
    if (closed || released) return;
    final a = _active;
    if (a == null) return;
    final f = _fields[a];
    if (f.isText) {
      f.text = f.text.substring(0, f.cursor) + text + f.text.substring(f.cursor);
      f.cursor += text.length;
    } else if (f.q.control == AskControl.choice && f.row == f.q.options.length && f.q.other) {
      f.other = f.other.substring(0, f.cursor) + text + f.other.substring(f.cursor);
      f.cursor += text.length;
      f.otherChosen = f.other.trim().isNotEmpty;
      if (!f.q.multi && f.otherChosen) f.checked.clear();
    }
  }

  void _submit() {
    submitted = [
      for (final f in _fields)
        if (f.isText)
          AskAnswer(custom: f.text)
        else
          AskAnswer(
            selected: ([...f.checked]..sort()),
            custom: f.q.other && f.other.trim().isNotEmpty && (f.q.multi || f.otherChosen) ? f.other.trim() : null,
          ),
    ];
    closed = true;
  }

  void _submitKey(String key) {
    switch (key) {
      case 'enter':
        _submit();
      case 'tab':
        released = true;
      case 'shift+tab' || 'up':
        _previousFrom(_fields.length, last: key == 'up');
    }
  }

  void _enter(int k, {String at = 'answer'}) {
    _active = k;
    final f = _fields[k];
    if (f.isText) return;
    final n = f.q.options.length;
    final rows = f.q.control == AskControl.choice && f.q.other ? n + 1 : n;
    if (f.q.control == AskControl.select) {
      f.row = f.checked.isEmpty ? 0 : f.checked.first;
    } else if (at == 'first') {
      f.row = 0;
    } else if (at == 'last') {
      f.row = rows - 1;
    } else {
      final sorted = [...f.checked]..sort();
      f.row = sorted.isNotEmpty
          ? sorted.first
          : (f.other.trim().isNotEmpty && (f.q.multi || f.checked.isEmpty) ? n : 0);
    }
  }

  void _next() {
    final a = _active!;
    if (a + 1 < _fields.length) {
      _enter(a + 1);
    } else {
      _active = null;
    }
  }

  void _previous() => _previousFrom(_active!);

  void _previousFrom(int from, {bool last = false}) {
    if (from - 1 >= 0) {
      _enter(from - 1, at: last ? 'last' : 'answer');
    } else if (_active != null) {
      _enter(_active!);
    }
  }

  void _move(int delta) {
    final a = _active!;
    final f = _fields[a];
    if (f.q.control == AskControl.choice) {
      final rows = f.q.options.length + (f.q.other ? 1 : 0);
      final next = f.row + delta;
      if (next >= 0 && next < rows) {
        f.row = next;
        f.cursor = f.row == f.q.options.length ? f.other.length : 0;
        return;
      }
    }
    final target = a + delta;
    if (target >= 0 && target < _fields.length) {
      _enter(target, at: delta < 0 ? 'last' : 'first');
    } else if (delta > 0) {
      _active = null;
    }
  }

  void _choiceKey(int a, _Field f, String key) {
    if (key == 'up' || key == 'down') return _move(key == 'up' ? -1 : 1);
    final n = f.q.options.length;
    if (f.row == n && f.q.other) {
      switch (key) {
        case 'enter':
          if (!f.q.multi && f.other.trim().isNotEmpty) {
            f.checked.clear();
            f.otherChosen = true;
          }
          return _advance(a);
        case 'ctrl+e':
          f.cursor = f.other.length;
        case 'ctrl+u':
          f.other = f.other.substring(f.cursor);
          f.cursor = 0;
          f.otherChosen = f.other.trim().isNotEmpty;
        case 'space':
          paste(' ');
      }
      return;
    }
    switch (key) {
      case 'left' || 'right':
        _jump(a, key == 'right' ? 1 : -1);
      case 'space':
        _pick(f, f.row);
      case 'enter':
        if (!f.q.multi || f.checked.isEmpty) _pick(f, f.row);
        _advance(a);
    }
  }

  void _jump(int a, int delta) {
    final target = a + delta;
    if (target >= _fields.length) {
      _active = null;
    } else if (target >= 0) {
      _enter(target);
    }
  }

  void _pick(_Field f, int row) {
    if (f.q.multi) {
      if (!f.checked.remove(row)) f.checked.add(row);
    } else {
      f.checked
        ..clear()
        ..add(row);
      f.otherChosen = false;
    }
  }

  void _advance(int a) {
    if (_fields.length == 1) {
      _submit();
    } else {
      _next();
    }
  }

  void _selectKey(int a, _Field f, String key) {
    final n = f.q.options.length;
    final at = f.checked.isEmpty ? 0 : f.checked.first;
    switch (key) {
      case 'left' || 'right':
        final next = math.max(0, math.min(n - 1, at + (key == 'left' ? -1 : 1)));
        f.checked
          ..clear()
          ..add(next);
        f.row = next;
      case 'up' || 'down':
        _move(key == 'up' ? -1 : 1);
      case 'enter':
        _advance(a);
    }
  }

  void _textKey(int a, _Field f, String key) {
    switch (key) {
      case 'up' || 'down':
        _move(key == 'up' ? -1 : 1);
      case 'enter':
        _advance(a);
      case 'ctrl+e':
        f.cursor = f.text.length;
      case 'ctrl+u':
        f.text = f.text.substring(f.cursor);
        f.cursor = 0;
    }
  }

  // ----------------------------------------------------------------- screen

  bool _answered(_Field f) {
    if (f.isText) return f.text.trim().isNotEmpty;
    if (f.checked.isNotEmpty) return true;
    return f.q.other && f.other.trim().isNotEmpty && (f.q.multi || f.otherChosen);
  }

  /// The dialog's rows, as the pane draws the box.
  List<String> dialogLines() {
    final w = cols - 4;
    final body = _body();
    _height = math.max(_height, body.length);
    while (body.length < _height) {
      body.add('');
    }
    final answered = [
      for (final f in _fields)
        if (_answered(f)) f,
    ].length;
    final title = _fields.length == 1 ? 'Ask' : 'Ask · $answered of ${_fields.length} answered';
    return [
      '╭─ $title ${'─' * (cols - title.length - 5)}╮',
      for (final l in body) '│ ${l.padRight(w)} │',
      '╰${'─' * (cols - 2)}╯',
    ];
  }

  List<String> _body() {
    final w = cols - 4;
    final body = <String>[];
    if (ask.context.trim().isNotEmpty) {
      body
        ..addAll(_wrap(ask.context.trim(), w))
        ..add('');
    }
    final cursorMark = released ? ' ' : '❯';
    for (var k = 0; k < _fields.length; k++) {
      final f = _fields[k];
      final q = f.q;
      final open = _active == k;
      if (!open) {
        body
          ..addAll(_wrap('${_answered(f) ? '✓' : '○'} ${q.question}', w, indent: '  '))
          ..addAll(_summary(f, w))
          ..add('');
        continue;
      }
      if (f.isText) {
        body.addAll(_wrap('$cursorMark ${q.question}', w, indent: '  '));
        final shown = f.text.isEmpty ? [' ${q.placeholder}'.trimRight()] : f.text.split('\n');
        // A textarea shows at least its 4 rows.
        while (q.type == 'textarea' && shown.length < 4) {
          shown.add('');
        }
        for (final t in shown) {
          body.add('  │ $t'.trimRight());
        }
        body.add('');
        continue;
      }
      if (q.heading.isNotEmpty) body.addAll(_wrap(q.heading, w));
      if (q.heading.isEmpty || q.control == AskControl.select) body.addAll(_wrap(q.question, w));
      if (q.control == AskControl.select) {
        final at = f.checked.isEmpty ? 0 : f.checked.first;
        body
          ..add(cursorMark)
          ..add('  │ ‹ ${q.options[at].label} ›  ${at + 1}/${q.options.length}');
        body.add('');
        continue;
      }
      final marks = q.multi ? ('☑', '☐') : ('◉', '○');
      for (var i = 0; i < q.options.length; i++) {
        body.addAll(
          _wrap(
            '${f.row == i ? cursorMark : ' '} ${f.checked.contains(i) ? marks.$1 : marks.$2} ${q.options[i].label}',
            w,
            indent: '    ',
          ),
        );
      }
      if (q.other) {
        final onOther = f.row == q.options.length;
        final chosen = f.other.trim().isNotEmpty && (q.multi || f.otherChosen);
        final text = f.other.isEmpty ? (onOther ? ' type your own' : 'type your own') : f.other;
        body.add('${onOther ? cursorMark : ' '} ${chosen ? marks.$1 : marks.$2} Other: $text');
      }
      body.add('');
    }
    body.add('${_active == null && !released ? '❯' : ' '} Submit');
    return body;
  }

  List<String> _summary(_Field f, int w) {
    final q = f.q;
    if (f.isText) {
      final t = f.text.isEmpty ? (q.placeholder.isEmpty ? 'type your answer' : q.placeholder) : f.text;
      return ['  $t'];
    }
    // Each option is a pill cut to 20 columns, a `…` last.
    String pill(String s) => s.length <= 20 ? s : '${s.substring(0, 19).trimRight()}…';
    final pills = [
      for (var i = 0; i < q.options.length; i++) pill('${f.checked.contains(i) ? '✓ ' : ''}${q.options[i].label}'),
      if (q.other && f.other.trim().isNotEmpty && (q.multi || f.otherChosen)) '✓ Other: ${f.other.trim()}',
    ];
    final line = '   ${pills.join('   ')}';
    return [line.length <= w ? line : '${line.substring(0, w - 1)}…'];
  }

  /// The pane: the dialog, then omp's status line and composer.
  String screen() {
    if (closed) return '  ⠋ Working… (esc to interrupt)\n';
    final lines = [
      ...dialogLines(),
      '  ⎋ $status',
      ' ❓ 4s > ◒ Sonnet 5.5 > 🗑 proj > S0.00 ▶─2%${'─' * 8}1M─',
      released ? '╰─${' ' * 20}↑ answer the questions above, or type here to skip them' : '╰─',
    ];
    return lines.join('\n');
  }

  /// [text] broken at spaces into rows of at most [width], the rows after the
  /// first indented.
  static List<String> _wrap(String text, int width, {String indent = ''}) {
    final out = <String>[];
    for (final para in text.split('\n')) {
      final lead = RegExp(r'^ *').stringMatch(para)!;
      var line = '';
      for (final word in para.trimLeft().split(' ')) {
        if (line.isEmpty) {
          line = '$lead$word';
        } else if ('$line $word'.length <= width) {
          line = '$line $word';
        } else {
          out.add(line);
          line = '$indent$word';
        }
      }
      out.add(line);
    }
    return out;
  }
}

class _Field {
  _Field(this.q) : checked = {...q.defaults}, text = q.initial, other = '';

  final AskQuestion q;
  final Set<int> checked;
  String text;
  String other;
  bool otherChosen = false;
  int row = 0;
  int cursor = 0;

  bool get isText => q.control == AskControl.text;
}
