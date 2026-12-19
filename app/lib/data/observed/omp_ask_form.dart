import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

import 'observed_contracts.dart';

/// The questions an omp 19 `ask` call asks, read from its `html` argument.
///
/// omp's `ask` takes one `<form>` (`packages/coding-agent/src/tools/ask.ts`)
/// and draws it as one card whose fields come in document order, so this keeps
/// the order and counts what omp counts: every control that is a field
/// (`tools/html-form/parse.ts`, `FormBuilder`). The text of each question is
/// the one omp derives (`fieldQuestions` in `tools/html-form/data.ts`): the
/// control's own label, else the text block right before it, else its
/// fieldset's legend, else a lone option's label, else its name. The card
/// shows these words, and the driver finds the open field by them.
///
/// Null when the phone cannot answer the form, so the question stays in the
/// terminal rather than being answered half:
/// - a `<booldeck>` (swipe cards),
/// - a control with no `name` (it is drawn, so the keys must pass it, but it
///   has no answer to give),
/// - a table of controls (omp lays those out with rules this does not copy),
/// - a `<select multiple>`, a disabled option, a group with nothing the keys
///   can reach, and a form with no field.
List<AskQuestion>? askQuestionsOfHtml(String html) => parseAskHtml(html)?.questions;

/// What the phone shows of an `ask` form: its [questions] (one per field, in
/// the order the dialog walks them) and the [context] text around them (the
/// paragraphs, lists and code the agent wrote for the person to read first),
/// without any text that already is a question.
class AskHtml {
  const AskHtml(this.questions, this.context);

  final List<AskQuestion> questions;
  final String context;
}

/// [askQuestionsOfHtml] with the form's context; null when the phone cannot
/// answer the form.
AskHtml? parseAskHtml(String html) {
  final doc = html_parser.parse(html);
  final root = _firstForm(doc.body ?? doc.documentElement ?? doc) ?? doc.body;
  if (root == null) return null;
  final b = _Builder(root);
  b.build();
  if (b.unsupported || b.fields.isEmpty) return null;
  return _result(b);
}

dom.Element? _firstForm(dom.Node node) {
  if (node is dom.Element && node.localName == 'form') return node;
  for (final c in node.nodes) {
    final f = _firstForm(c);
    if (f != null) return f;
  }
  return null;
}

// ---------------------------------------------------------------- the model

class _Opt {
  _Opt(this.value, this.label, this.checked, this.disabled);
  final String value;
  final String label;
  final bool checked;
  final bool disabled;
}

class _Field {
  _Field.choice({
    required this.name,
    required this.multi,
    required this.select,
    required this.label,
    required this.required,
  }) : isText = false,
       type = '',
       multiline = false,
       value = '',
       placeholder = '';
  _Field.text({
    required this.name,
    required this.type,
    required this.multiline,
    required this.label,
    required this.value,
    required this.placeholder,
    required this.required,
  }) : isText = true,
       multi = false,
       select = false;

  final String name;
  final bool isText;
  final bool multi;
  final bool select;
  final String label;
  final bool required;
  final String type;
  final bool multiline;
  final String value;
  final String placeholder;
  final options = <_Opt>[];
  bool other = false;
}

/// A block of a section, in document order: text (`text` set), a field, or
/// anything else (a list, picture, table: it only ends a caption).
class _Block {
  _Block.text(this.text) : field = null, context = text;
  _Block.field(this.field) : text = null, context = null;
  _Block.other([this.context]) : text = null, field = null;
  final String? text;
  final _Field? field;

  /// The block as plain text for the person to read; null for a field or a
  /// picture.
  final String? context;
}

class _Section {
  _Section(this.title, this.fieldset);
  String title;
  bool fieldset;
  final blocks = <_Block>[];
}

const _skipped = {'button', 'head', 'iframe', 'link', 'meta', 'noscript', 'script', 'style', 'template', 'title'};
const _block = {
  'address', 'article', 'aside', 'blockquote', 'dd', 'details', 'div', 'dl', 'dt', 'figure', 'figcaption',
  'footer', 'header', 'li', 'main', 'nav', 'p', 'section', //
};
const _heading = {'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'summary'};
const _ignoredInputs = {'button', 'file', 'image', 'reset', 'submit'};
const _controlTags = {'input', 'select', 'textarea'};

final _spaces = RegExp(r'[^\S\n]+');
final _breakSpaces = RegExp(r' ?\n ?');

/// Whitespace collapsed like HTML layout does: runs become one space, spaces
/// next to a hard break go, and the ends are trimmed.
String _normalize(String s) => s.replaceAll(_spaces, ' ').replaceAll(_breakSpaces, '\n').trim();

String _flatten(String s) => s.replaceAll(RegExp(r'\s+'), ' ').trim();

bool _isControl(dom.Element e) => _controlTags.contains(e.localName);

List<dom.Element> _controlsIn(dom.Node node) {
  final out = <dom.Element>[];
  void visit(dom.Node n) {
    for (final c in n.nodes) {
      if (c is dom.Element) {
        if (_isControl(c)) out.add(c);
        visit(c);
      }
    }
  }

  visit(node);
  return out;
}

bool _isField(dom.Element c) {
  if (c.localName != 'input') return true;
  final type = (c.attributes['type'] ?? '').toLowerCase();
  return type != 'hidden' && !_ignoredInputs.contains(type);
}

class _Builder {
  _Builder(this.root) {
    sections.add(_section);
  }

  final dom.Node root;
  final sections = <_Section>[];
  final fields = <_Field>[];
  final _groups = <String, _Field>{};
  final _labelFor = <String, dom.Element>{};
  _Section _section = _Section('', false);
  final _inline = StringBuffer();
  var _fieldsetDepth = 0;
  bool unsupported = false;

  void build() {
    final ids = <String>{};
    for (final c in _controlsIn(root)) {
      final id = c.attributes['id'];
      if (id != null && id.isNotEmpty) ids.add(id);
    }
    void labels(dom.Node n) {
      for (final c in n.nodes) {
        if (c is! dom.Element) continue;
        if (c.localName == 'label') {
          final target = c.attributes['for'];
          if (target != null && ids.contains(target)) _labelFor.putIfAbsent(target, () => c);
        }
        labels(c);
      }
    }

    labels(root);
    _children(root);
    _flush();
    for (final f in fields) {
      if (f.isText || f.select || f.options.length < 2) continue;
      f.other = !f.options.any((o) => RegExp(r'^\s*other\b', caseSensitive: false).hasMatch(o.label));
    }
    for (final f in fields) {
      if (f.name.isEmpty) unsupported = true;
      if (!f.isText) {
        if (f.options.any((o) => o.disabled)) unsupported = true;
        if (f.options.isEmpty) unsupported = true;
      }
    }
  }

  void _children(dom.Node node) {
    for (final c in node.nodes) {
      _walk(c);
    }
  }

  void _walk(dom.Node node) {
    if (node is dom.Text) {
      _inline.write(node.data);
      return;
    }
    if (node is! dom.Element) return;
    final tag = node.localName ?? '';
    if (_skipped.contains(tag)) return;
    switch (tag) {
      case 'br':
        _inline.write('\n');
        return;
      case 'hr':
        _flush();
        return;
      case 'input' || 'select' || 'textarea':
        _control(node, null);
        return;
      case 'label':
        _label(node);
        return;
      case 'fieldset':
        _fieldset(node);
        return;
      case 'booldeck' || 'card':
        unsupported = true;
        return;
      case 'legend':
        _flush();
        _children(node);
        _flush();
        return;
      case 'ul' || 'ol':
        _list(node);
        return;
      case 'pre' || 'img' || 'svg':
        _flush();
        if (tag == 'img' && (node.attributes['src'] ?? '').trim().isEmpty) return;
        _section.blocks.add(_Block.other(tag == 'pre' ? node.text.replaceFirst(RegExp(r'^\n'), '').trimRight() : null));
        return;
      case 'table':
        _table(node);
        return;
    }
    if (_heading.contains(tag)) {
      _flush();
      _children(node);
      _flush();
    } else if (_block.contains(tag)) {
      _flush();
      _children(node);
      _flush();
    } else {
      _children(node);
    }
  }

  void _flush() {
    final text = _normalize(_inline.toString());
    _inline.clear();
    if (text.isNotEmpty) _section.blocks.add(_Block.text(text));
  }

  /// The inline text of [element], without its controls (their label is the
  /// text around them).
  String _spansOf(dom.Element element) {
    final out = StringBuffer();
    void visit(dom.Node n) {
      if (n is dom.Text) {
        out.write(n.data);
        return;
      }
      if (n is! dom.Element) return;
      final tag = n.localName ?? '';
      if (_skipped.contains(tag) || _controlTags.contains(tag) || tag == 'svg') return;
      if (tag == 'br') {
        out.write('\n');
        return;
      }
      if (tag == 'img') {
        out.write(n.attributes['alt'] ?? '');
        return;
      }
      if (_block.contains(tag) || _heading.contains(tag)) out.write(' ');
      for (final c in n.nodes) {
        visit(c);
      }
    }

    for (final c in element.nodes) {
      visit(c);
    }
    return _normalize(out.toString());
  }

  void _label(dom.Element label) {
    final controls = _controlsIn(label);
    if (controls.isEmpty) {
      final target = label.attributes['for'];
      if (target != null && identical(_labelFor[target], label)) return;
      _children(label);
      return;
    }
    _flush();
    final text = _spansOf(label);
    for (final c in controls) {
      _control(c, text);
    }
  }

  void _fieldset(dom.Element fieldset) {
    _flush();
    final legend = fieldset.children.where((c) => c.localName == 'legend').firstOrNull;
    if (_fieldsetDepth > 0) {
      if (legend != null) _walk(legend);
    } else {
      _startSection(legend == null ? '' : _spansOf(legend), true);
    }
    _fieldsetDepth++;
    for (final c in fieldset.nodes) {
      if (!identical(c, legend)) _walk(c);
    }
    _flush();
    _fieldsetDepth--;
    if (_fieldsetDepth == 0) _startSection('', false);
  }

  void _startSection(String title, bool fieldset) {
    if (_section.blocks.isEmpty && _section.title.isEmpty) {
      _section.title = title;
      _section.fieldset = fieldset;
      return;
    }
    _section = _Section(title, fieldset);
    sections.add(_section);
  }

  void _list(dom.Element list) {
    _flush();
    if (_controlsIn(list).isNotEmpty) {
      _children(list); // a list of controls is layout, not content
      _flush();
      return;
    }
    final items = [
      for (final c in list.children)
        if (c.localName == 'li' && _spansOf(c).isNotEmpty) _spansOf(c),
    ];
    if (items.isEmpty) return;
    final ordered = list.localName == 'ol';
    _section.blocks.add(
      _Block.other([for (final (i, t) in items.indexed) '${ordered ? '${i + 1}.' : '-'} $t'].join('\n')),
    );
  }

  void _table(dom.Element table) {
    _flush();
    if (_controlsIn(table).where(_isField).isNotEmpty) {
      unsupported = true; // omp lays a table of controls out by rules of its own
      return;
    }
    _section.blocks.add(_Block.other());
  }

  String _detachedLabel(dom.Element control) {
    final id = control.attributes['id'];
    final label = id == null ? null : _labelFor[id];
    if (label != null) return _spansOf(label);
    final text = control.attributes['aria-label'] ?? control.attributes['title'];
    return text == null ? '' : _normalize(text);
  }

  String _nameLabel(String name) => name.isEmpty ? '' : name.replaceAll(RegExp(r'[_-]+'), ' ');

  String _placeholder(dom.Element c) =>
      (c.attributes['placeholder'] ?? '').replaceAll(RegExp(r'[^\S\n]*\r?\n\s*'), ' ');

  void _control(dom.Element control, String? wrapping) {
    _flush();
    final label = wrapping != null && wrapping.isNotEmpty ? wrapping : _detachedLabel(control);
    final name = control.attributes['name'] ?? '';
    final required = control.attributes.containsKey('required');
    final tag = control.localName;
    if (tag == 'select') {
      if (control.attributes.containsKey('multiple')) unsupported = true;
      final field = _Field.choice(name: name, multi: false, select: true, label: label, required: required);
      for (final o in _optionsOf(control)) {
        final text = _flatten(o.text);
        field.options.add(
          _Opt(
            o.attributes['value'] ?? text,
            text,
            o.attributes.containsKey('selected'),
            o.attributes.containsKey('disabled'),
          ),
        );
      }
      // A single select always has a selection: the first enabled option unless one is marked.
      if (!field.options.any((o) => o.checked)) {
        final i = field.options.indexWhere((o) => !o.disabled);
        if (i >= 0) {
          final o = field.options[i];
          field.options[i] = _Opt(o.value, o.label, true, o.disabled);
        }
      }
      _addField(field);
      return;
    }
    if (tag == 'textarea') {
      _addField(
        _Field.text(
          name: name,
          type: 'textarea',
          multiline: true,
          label: label.isNotEmpty ? label : _nameLabel(name),
          value: control.text.replaceFirst(RegExp(r'^\r?\n'), ''),
          placeholder: _placeholder(control),
          required: required,
        ),
      );
      return;
    }
    final type = (control.attributes['type'] ?? 'text').toLowerCase();
    final value = control.attributes['value'];
    if (!_isField(control)) return;
    if (type == 'radio' || type == 'checkbox') {
      final opt = _Opt(
        value ?? 'on',
        _flatten(label.isNotEmpty ? label : (value ?? name)),
        control.attributes.containsKey('checked'),
        control.attributes.containsKey('disabled'),
      );
      final key = '$type\u0000$name';
      final group = _groups[key];
      if (group != null) {
        group.options.add(opt);
        return;
      }
      final field = _Field.choice(name: name, multi: type == 'checkbox', select: false, label: '', required: required);
      field.options.add(opt);
      _groups[key] = field;
      _addField(field);
      return;
    }
    _addField(
      _Field.text(
        name: name,
        type: type,
        multiline: false,
        label: label.isNotEmpty ? label : _nameLabel(name),
        value: value ?? '',
        placeholder: _placeholder(control),
        required: required,
      ),
    );
  }

  List<dom.Element> _optionsOf(dom.Element select) {
    final out = <dom.Element>[];
    void visit(dom.Node n) {
      for (final c in n.nodes) {
        if (c is! dom.Element) continue;
        if (c.localName == 'option') {
          out.add(c);
        } else {
          visit(c);
        }
      }
    }

    visit(select);
    return out;
  }

  void _addField(_Field field) {
    fields.add(field);
    _section.blocks.add(_Block.field(field));
  }
}

// ------------------------------------------------------------- the questions

AskHtml _result(_Builder b) {
  final byField = <_Field, (String, String)>{};
  for (final section in b.sections) {
    final title = _flatten(section.title);
    var caption = '';
    for (final block in section.blocks) {
      final f = block.field;
      if (f != null) {
        final lone = !f.isText && f.options.length == 1 ? f.options.first.label : '';
        final q = _flatten([f.label, caption, title, lone, f.name].firstWhere((s) => s.isNotEmpty, orElse: () => ''));
        byField[f] = (q, title);
        caption = '';
        continue;
      }
      caption = block.text ?? '';
    }
  }
  final asked = {for (final (q, _) in byField.values) q};
  final context = <String>[];
  for (final section in b.sections) {
    for (final text in [section.title.trim(), for (final block in section.blocks) block.context]) {
      if (text != null && text.trim().isNotEmpty && !asked.contains(_flatten(text))) context.add(text.trim());
    }
  }
  final questions = [
    for (final f in b.fields)
      () {
        final (question, title) = byField[f]!;
        final heading = title == question ? '' : title;
        if (f.isText) {
          return AskQuestion(
            id: f.name,
            question: question,
            options: const [],
            control: AskControl.text,
            other: false,
            heading: heading,
            type: f.type,
            placeholder: f.placeholder,
            initial: f.value,
          );
        }
        final options = [
          for (final o in f.options) AskOption(label: o.label.isEmpty ? o.value : o.label, value: o.value),
        ];
        final checked = [
          for (var i = 0; i < f.options.length; i++)
            if (f.options[i].checked) i,
        ];
        return AskQuestion(
          id: f.name,
          question: question,
          options: options,
          multi: f.multi,
          recommended: !f.multi && checked.isNotEmpty ? checked.first : null,
          preselected: checked,
          control: f.select ? AskControl.select : AskControl.choice,
          other: f.other,
          heading: heading,
        );
      }(),
  ];
  return AskHtml(questions, context.join('\n\n'));
}
