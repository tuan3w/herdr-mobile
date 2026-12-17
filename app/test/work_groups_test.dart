// Grouping sessions per piece of work, as the desktop sidebar does: the
// record fields that say which change a record is on, and the pure rules
// (key, base record, lanes, shared leading words).
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/data/models/work_record.dart';

WorkRecord _rec(
  String slug, {
  String? worktree,
  String updated = '2026-12-15T10:00:00+0000',
  Map<String, Object?> extra = const {},
}) => WorkRecord.tryParse({'slug': slug, 'worktree': worktree ?? '/src/$slug', 'updated': updated, ...extra})!;

WorkRecord _lane(String slug, String phase, {String state = 'running', String updated = '2026-12-15T10:00:00+0000'}) =>
    _rec(
      slug,
      updated: updated,
      extra: {
        'lane': {
          'parent': 'base',
          'change': 'add-x',
          'phases': [phase],
          'name': '$phase. Phase $phase',
          'state': state,
        },
      },
    );

Map<String, Object?> _phase(String id, {required bool done}) => {
  'id': id,
  'name': '$id. Phase $id',
  'tasks': [
    {'id': '$id.1', 'text': 't', 'checked': done},
  ],
};

void main() {
  test('lane and openspec fields parse leniently', () {
    final l = _lane('l1', '2');
    expect((l.laneChange, l.laneName, l.laneParent), ('add-x', '2. Phase 2', 'base'));
    expect(l.lanePhases, ['2']);
    final r = _rec(
      'r',
      extra: {
        'openspec': ['a', 7, '', 'b'],
        'lanes': 'on',
        'lane': 'junk',
      },
    );
    expect((r.lanes, r.laneChange, r.laneName), ('on', null, ''));
    expect(r.openspec, ['a', 'b']);
  });

  test('the group key is the change, else the worktree, else none', () {
    expect(workGroupKey(_lane('l1', '1')), 'c:add-x');
    expect(
      workGroupKey(
        _rec(
          'r',
          extra: {
            'openspec': ['add-x'],
          },
        ),
      ),
      'c:add-x',
    );
    expect(workGroupKey(_rec('r', worktree: '/mnt/c/src/x/')), 'r:c:/src/x');
    expect(workGroupKey(null), isNull);
  });

  test('14 sessions on one change share one key', () {
    final recs = [
      for (var i = 0; i < 14; i++)
        i.isEven
            ? _lane('l$i', '$i')
            : _rec(
                'r$i',
                extra: {
                  'openspec': ['add-x'],
                },
              ),
    ];
    expect(recs.map(workGroupKey).toSet(), {'c:add-x'});
  });

  test('the base is the lane parent, else the record that is not a lane', () {
    final base = _rec('base');
    final lane = _lane('l1', '1');
    final other = _rec('other');
    expect(workGroupBase([lane], [base, lane]).slug, 'base');
    expect(workGroupBase([lane, other], [lane, other]).slug, 'other');
    expect(workGroupBase([lane], [lane]).slug, 'l1');
  });

  test('lanes: newest record per phase, then unfinished phases waiting, in phase order', () {
    final base = _rec(
      'base',
      extra: {
        'phases': [
          _phase('1', done: true),
          _phase('2', done: false),
          _phase('3', done: false),
          _phase('10', done: false),
        ],
      },
    );
    final all = [
      base,
      _lane('old', '2', updated: '2026-12-14T10:00:00+0000'),
      _lane('new', '2', updated: '2026-12-15T10:00:00+0000'),
      _lane('m', '1', state: 'merged'),
    ];
    final lanes = workLanesOf(all, base);
    expect(
      [for (final l in lanes) (l.id, l.state, l.record?.slug)],
      [('1', 'merged', 'm'), ('2', 'running', 'new'), ('3', 'waiting', null), ('10', 'waiting', null)],
    );
    expect(workLanesOf([base], base), isEmpty, reason: 'no lanes and not run as lanes');
    final on = _rec(
      'base',
      extra: {
        'lanes': 'on',
        'phases': [_phase('1', done: false)],
      },
    );
    expect(
      [
        for (final l in workLanesOf([on], on)) l.state,
      ],
      ['waiting'],
    );
  });

  test('shared leading words are cut, never the whole name', () {
    expect(sharedLead(['Unit: a', 'Unit b']), 1);
    expect(sharedLead(['Add export: csv', 'Add export: pdf']), 2);
    expect(sharedLead(['Same', 'Same']), 0);
    expect(sharedLead(['Claude Code', 'Claude Code']), 0);
    expect(sharedLead(['Only one']), 0);
    expect(withoutLead('Unit: a', 1), 'a');
    expect(phaseTitleOf('3. Ui'), 'Ui');
    expect(phaseTitleOf('3.'), '3.');
  });
}
