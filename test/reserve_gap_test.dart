import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tile_snapshot/policy_runtime.dart';

import 'strategy_test.dart' show Json, card, view;

void main() {
  final sources = {
    for (final file in Directory('policy').listSync().whereType<File>())
      file.uri.pathSegments.last: file.readAsStringSync()
  };
  late PolicyRuntime engine;
  setUp(() {
    engine = PolicyRuntime(sources, null);
    addTearDown(engine.close);
  });

  const log = 'round-v1.json';
  const first = [8, 8, 10, 10, 4, 4, 1];
  final row = [
    for (final (i, f) in first.take(3).indexed)
      card(335 + i * 115, 1212, f)..['reserve'] = true
  ];
  final fixed = [
    card(396, 351, 6),
    card(720, 405, 5),
    card(126, 459, 7),
    card(126, 621, 3),
    card(180, 729, 2),
  ];
  Json shot(List<Json> cards, List<int> hand) =>
      view(cards, hand)..['pitch'] = 108;
  Json live(List<Json> cards, List<int> hand) {
    final input = shot(cards, hand);
    input['items']['revive'] = false;
    return input..['multiStep'] = true;
  }

  // Begin with a real, verified transfer. The two matching brushes must
  // stay in their own columns when the scissors leave the third one.
  Json revive(List<Json> board, {List<List<int>>? below}) {
    final opening = [
      for (final (i, f) in first.indexed) card(126 + 108 * i, 1053, f),
      ...board,
      ...fixed,
    ];
    if (below != null) {
      engine.cloudMaps = {
        'date': '2027-01-01',
        'daily': {
          'mode': 'ordinary',
          'colors': [],
          'layout': [
            for (final c in opening)
              [c['x'] * 8 / 108, c['y'] * 8 / 108, c['blind'], []],
            for (final p in below)
              [
                p[0] * 8 / 108,
                p[1] * 8 / 108,
                p[2] == 1,
                [7 + p[3]]
              ],
            for (final x in [342, 450])
              [
                x * 8 / 108,
                351 * 8 / 108,
                false,
                [first.length + board.length]
              ]
          ]
        },
        'world': {'layout': []}
      };
    }
    for (int n = 0; n < 7; n++) {
      final r =
          engine.evaluate(shot(opening.sublist(n), first.take(n).toList()));
      expect(r['steps'], n);
      if (below != null) expect(r['cloudMap']['kind'], 'daily');
    }
    final verified = live([...board, ...fixed, ...row], [10, 4, 4, 1]);
    final r = engine.evaluate({
      ...verified,
      'spent': ['revive']
    });
    expect(r['steps'], 7);
    expect(r['usedItem'], 'revive');
    return verified;
  }

  for (final mapped in [false, true]) {
    test(
        'reserve and board picks verify two triples and a replacement, mapped=$mapped',
        () {
      revive([card(180, 81, 10), card(720, 81, 4), card(558, 297, 2)],
          below: mapped
              ? [
                  [558, 297, 0, 2]
                ]
              : null);
      final after = [card(558, 297, 5), ...fixed, ...row.take(2)];
      final saved = engine.read(log);
      for (final bad in [
        live(after, [2, 1]),
        live(after, [1, 7]),
        live([...after.take(6), row[0], row[2]], [1, 2]),
        live([
          ...after.take(7),
          {...row[1], 'x': 565}
        ], [
          1,
          2
        ]),
        live(after, [1, 2])..['spent'] = ['undo'],
        live(after, [1, 2])..['reviveUncertain'] = true,
        live(after, [1, 2])..['items']['move_out'] = false,
      ]) {
        expect(engine.evaluate(bad)['outOfSync'], true, reason: '$bad');
        expect(engine.read(log), saved);
      }
      final next = live(after.reversed.toList(), [1, 2]);
      if (mapped) engine.close();
      final r = engine.evaluate(next);
      expect(r['steps'], 11);
      expect(r['cleared'], 6);
      expect(r['recovered'], 4);
      expect(r['usedItem'], isNull);
      expect(r['rejoinedAt'], isNull);
      expect(engine.evaluate(next)['recovered'], 0);
      engine.close();
      final restored = engine.evaluate(next);
      expect(restored['steps'], 11);
      expect(restored['restoredItems']['revive'], false);
      expect(restored['restoredItems']['move_out'], true);
      expect(engine.evaluate(live(after.sublist(1), [1, 2, 5]))['steps'], 12);
    });
  }

  // The P01 comparison has seven missing sites, eight lost faces and
  // six newly visible ones, including the replacement at (558, 297).
  final before = [
    card(180, 81, 7, depth: 5),
    card(720, 81, 7, depth: 5),
    card(558, 297, 2),
    card(558, 621, 11),
    card(774, 621, 11),
    card(774, 783, 12),
    card(450, 837, 7)
  ];
  final current = [
    card(153, 82, 3, depth: 3),
    card(774, 82, 4),
    card(558, 298, 5),
    card(450, 729, 8),
    card(720, 730, 7),
    card(504, 892, 9),
    ...fixed,
    ...row.take(2)
  ];
  final lower = [
    // Two and four slides on opposite stacks, with unobserved faces.
    [167, 81, 1, 0],
    [734, 81, 1, 1],
    [747, 81, 1, 13],
    [761, 81, 1, 14],
    [153, 81, 1, 12],
    [774, 81, 1, 15],
    [558, 297, 0, 2],
    [450, 729, 0, 3],
    [720, 729, 0, 4],
    [504, 891, 0, 6],
    [140, 81, 1, 16],
    [126, 81, 1, 22],
  ];
  test('large gaps only resume on a compatible ordinary surface', () {
    revive(before, below: lower);
    final saved = engine.read(log);
    for (final bad in [
      live(current, [3, 2]),
      live(current, [2, 1]),
      live(current, [1, 2, 1]),
      live(current, [1, 2])..['spent'] = ['shuffle'],
      live(current, [1, 2])..['returned'] = true,
      live(current, [1, 2])..['pendingShuffle'] = true,
      live(current, [1, 2])..['items']['revive'] = true,
      live([
        {...current.first, 'marked': true},
        ...current.skip(1)
      ], [
        1,
        2
      ]),
      live([
        {...current.first, 'x': 250},
        ...current.skip(1)
      ], [
        1,
        2
      ]),
      live([...current.take(12), row.last], [1, 2]),
      live([
        ...current.take(3),
        {...current[3], 'face': 12},
        ...current.skip(4)
      ], [
        1,
        2
      ]),
    ]) {
      final r = engine.evaluate(bad);
      expect(r['outOfSync'], true, reason: '$bad');
      expect(r['index'], isNull);
      expect(engine.read(log), saved);
    }
  });

  for (final mapped in [false, true]) {
    test('P01 resumes locally without writing missing steps, mapped=$mapped',
        () {
      final old = revive(before, below: mapped ? lower : null);
      final currentFrame = live(current, [1, 2]);
      final saved = engine.read(log);
      final r = engine.evaluate(currentFrame);
      expect(r['resumedVisible'], true);
      expect(r['rejoinedAt'], 7);
      expect(r['outOfSync'], isNot(true));
      expect(r['learning'], false);
      expect(r['steps'], 0);
      expect(r['multiPick'], isNull);
      expect(r['index'], isNotNull);
      expect(r['cloudMap'], isNull);
      expect(r['usedItem'], isNull);
      expect(engine.read(log), saved);
      expect(engine.evaluate(currentFrame)['steps'], 0);
      expect(engine.read(log), saved);
      final back = engine.evaluate(old);
      expect(back['steps'], 7);
      expect(back['rejoinedAt'], isNull);
      final prior = engine.read(log);
      expect(engine.evaluate(currentFrame)['resumedVisible'], true);
      final more = engine.evaluate(live([...current]..removeAt(3), [1, 2, 8]));
      expect(more['steps'], 1);
      expect(more['rejoinedAt'], 7);
      expect(engine.read(log), prior);
      engine.close();
      final restored = engine.evaluate(old);
      expect(restored['restoredItems']['revive'], false);
      expect(restored['steps'], 7);
    });
  }
}
