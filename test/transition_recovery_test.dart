import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tile_snapshot/policy_runtime.dart';

import 'strategy_test.dart' show Json, card, view;

void main() {
  final sources = {
    for (final f in Directory('policy').listSync().whereType<File>())
      f.uri.pathSegments.last: f.readAsStringSync()
  };
  late PolicyRuntime engine;
  setUp(() {
    engine = PolicyRuntime(sources, null);
    addTearDown(engine.close);
  });

  List<Json> row(int n, int y) => [
        for (int i = 0; i < n; i++)
          card(135 + 120 * (i % 6), y + 135 * (i ~/ 6), 1 + i % 7)
      ];
  List<dynamic> layout(List<Json> cards) => [
        for (final c in cards)
          [c['x'] * 8 / 90, c['y'] * 8 / 90, c['blind'], []]
      ];

  for (final occupied in [true, false]) {
    test('exact new cloud deal replaces a stale board, occupied=$occupied', () {
      final deal = row(12, 810);
      engine.cloudMaps = {
        'date': '2026-12-26',
        'daily': {'layout': []},
        'world': {'mode': 'ordinary', 'colors': [], 'layout': layout(deal)}
      };
      final prior = row(occupied ? 18 : 9, 180);
      engine.evaluate(view(prior, occupied ? [1, 2, 3, 4, 5, 6] : []));
      final wrong = view(deal.sublist(1), []);
      expect(engine.evaluate(wrong)['outOfSync'], true);
      final result = engine.evaluate(view(deal, []));
      expect(result['newOpening'], true);
      expect(result['steps'], 0);
      expect(result['cloudMap']['kind'], 'world');
    });
  }

  test('a color map verifies a missed pair with a bent stack and exact tray',
      () {
    final picks = row(5, 180);
    final fixed = row(5, 405);
    final plain = card(135, 720, 5);
    Json pile(int dy) => card(675, 900 + dy, 5, depth: 3)
      ..['stack']['path'] = [
        [0, 0],
        [1, 0],
        [1, -1]
      ];
    final start = [...picks, ...fixed, plain, pile(0)];
    engine.cloudMaps = {
      'date': '2026-12-26',
      'daily': {'layout': []},
      'world': {
        'mode': 'color',
        'colors': [13, 14, 15],
        'layout': [
          ...layout(start),
          [
            60,
            79,
            true,
            [11]
          ],
          for (int i = 5; i < 10; i++)
            [
              start[i]['x'] * 8 / 90,
              36,
              false,
              [i]
            ]
        ]
      }
    };
    for (int i = 0; i <= 5; i++) {
      final result = engine
          .evaluate(view(start.sublist(i), [for (int f = 1; f <= i; f++) f]));
      expect(result['steps'], i);
      expect(result['cloudMap']['kind'], 'world');
    }
    final saved = engine.read('round-v1.json');
    for (final bad in [
      view([...fixed, pile(11)], [1, 2, 3, 4]),
      view([...fixed, pile(-11)], [1, 3, 2, 4]),
      view([...fixed, pile(0)], [1, 2, 3, 4])
    ]) {
      expect(engine.evaluate(bad)['outOfSync'], true);
      expect(engine.read('round-v1.json'), saved);
    }
    final after = view([...fixed, pile(-11)], [1, 2, 3, 4])
      ..['returned'] = true;
    final r = engine.evaluate(after);
    expect(r['steps'], 7);
    expect(r['recovered'], 2);
    expect(r['cleared'], 3);
    engine.close();
    expect(engine.evaluate(after)['restoredItems'], isNotNull);
  });

  Json reserve(int column, int face) =>
      card(340 + 110 * column, 1210, face)..['reserve'] = true;
  test(
      'only a confirmed reserve clear can reveal a previously obscured color frame',
      () {
    final fixed = row(6, 360);
    final before = [...fixed, card(450, 720, 9), reserve(0, 6), reserve(1, 8)];
    engine.evaluate(view(before, [1, 8, 8, 2, 3, 4]));
    Json after(bool marked, List<int> tray) => view([
          ...fixed,
          {...card(450, 720, 10), 'marked': marked},
          reserve(0, 6)
        ], tray)
          ..['colorFaces'] = [10];
    expect(engine.evaluate(after(false, [1, 2, 3, 4]))['outOfSync'], true);
    expect(engine.evaluate(after(true, [2, 1, 3, 4]))['outOfSync'], true);
    final r = engine.evaluate(after(true, [1, 2, 3, 4]));
    expect(r['steps'], 1);
    expect(r['cleared'], 3);
  });

  test(
      'a covered reserve row reappears only with its original faces and columns',
      () {
    const faces = [1, 1, 2, 3, 4, 5, 2, 6, 7, 2, 4, 4];
    final board = [
      for (final (i, c) in row(12, 180).indexed) {...c, 'face': faces[i]},
      ...row(6, 720)
    ];
    Json snap(int n, List<int> hand, List<int> stored, {String? item}) {
      final input = view([
        ...board.skip(n),
        for (final (i, f) in stored.indexed)
          if (f != 0) reserve(i, f)
      ], hand);
      if (stored.isNotEmpty) input['items']['move_out'] = false;
      if (n >= 9 && hand.length < 7) input['items']['revive'] = false;
      if (item != null) input['spent'] = [item];
      return input;
    }

    void accept(Json frame) =>
        expect(engine.evaluate(frame)['outOfSync'], isNot(true));
    for (int n = 0; n <= 6; n++) accept(snap(n, faces.sublist(0, n), []));
    accept(snap(6, [3, 4, 5], [1, 1, 2], item: 'move_out'));
    for (int n = 6; n <= 9; n++)
      accept(snap(n, [3, 4, 5, 2, ...faces.sublist(6, n)], [1, 1]));
    accept(snap(9, [2, 2, 6, 7], [3, 4, 5], item: 'revive'));
    accept(snap(9, [2, 2, 6, 7, 5], [3, 4]));
    for (int n = 10; n <= 12; n++)
      accept(snap(n, [6, 7, 5, ...faces.sublist(10, n)], [3, 4]));
    accept(snap(12, [6, 7, 5, 4, 4, 3], [0, 4]));
    final saved = engine.read('round-v1.json');
    expect(engine.evaluate(snap(12, [6, 7, 5, 3], [2, 1]))['outOfSync'], true);
    expect(engine.read('round-v1.json'), saved);
    final last = snap(12, [6, 7, 5, 3], [1, 1]);
    accept(last);
    engine.close();
    expect(engine.evaluate(last)['restoredItems'], isNotNull);
  });
}
