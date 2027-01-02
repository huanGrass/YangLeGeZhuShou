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

  for (final transfer in [null, 'move_out', 'revive']) {
    test(
        'two ordinary picks reveal tiles and redraw a color map, transfer=$transfer',
        () {
      final stored = transfer != null;
      final picks = [
        ...row(6, 180),
        card(135, 315, 7),
        card(255, 315, 8),
      ];
      final anchors = row(4, 450);
      final rotating = card(675, 450, 12)..['marked'] = true;
      final face = stored ? 4 : 2;
      final x = stored ? 225 : 585;
      final pair = [card(x, 765, face), card(810 - x, 945, face)];
      final start = [...picks, ...anchors, rotating, ...pair];
      final reveals = [card(x, 720, 10), card(x, 810, 11)];
      engine.cloudMaps = {
        'date': '2026-12-26',
        'daily': {'layout': []},
        'world': {
          'mode': 'color',
          'colors': [12, 17, 18],
          'layout': [
            ...layout(start),
            for (final c in reveals)
              [
                x * 8 / 90,
                c['y'] * 8 / 90,
                false,
                [13]
              ],
            for (int i = 8; i < 12; i++)
              [
                start[i]['x'] * 8 / 90,
                40,
                false,
                [i]
              ],
          ]
        }
      };
      final rowOut = [
        if (stored)
          for (int i = 0; i < 3; i++) reserve(i, i + 1)
      ];
      final count = transfer == 'revive'
          ? 7
          : stored
              ? 8
              : 5;
      for (int n = 0; n <= count; n++) {
        if (transfer == 'move_out' && n == 6) {
          expect(
              engine.evaluate(
                  view(start.sublist(n), [1, 2, 3, 4, 5, 6]))['steps'],
              n);
        }
        final moved = stored && n >= (transfer == 'revive' ? 7 : 6);
        final frame = view([...start.skip(n), if (moved) ...rowOut],
            [for (int f = moved ? 4 : 1; f <= n; f++) f]);
        if (moved) frame['items'][transfer] = false;
        if (moved && n == (transfer == 'revive' ? 7 : 6))
          frame['spent'] = [transfer];
        final r = engine.evaluate(frame);
        expect(r['steps'], n);
        expect(r['cloudMap']['kind'], 'world');
      }
      final tray = [
        for (int f = stored ? 4 : 1; f <= count; f++)
          if (f != face) f
      ];
      final next = [
        ...anchors,
        {...rotating, 'face': 9},
        ...reveals,
        ...picks.skip(count),
        ...rowOut
      ];
      Json after(List<Json> cards, [List<int>? hand]) {
        final input = view(cards, hand ?? tray);
        if (stored) input['items'][transfer] = false;
        if (transfer == 'revive') input['moveStillLit'] = true;
        return input..['returned'] = stored;
      }

      final saved = engine.read('round-v1.json');
      for (final bad in [
        after(next, tray.reversed.toList()),
        after(next, [face, ...tray.skip(1)]),
        after([...next.take(5), ...next.skip(6)]),
        after([
          {...anchors.first, 'face': 9},
          ...next.skip(1)
        ]),
        after([
          ...anchors,
          {...next[4], 'marked': false},
          ...next.skip(5)
        ]),
        after([...next, pair.last]),
        after(next)..['spent'] = ['shuffle'],
        if (stored) after([...next.take(next.length - 1), reserve(2, 1)]),
        if (stored) after([...next.take(next.length - 1), reserve(3, 3)]),
      ]) {
        expect(engine.evaluate(bad)['outOfSync'], true);
        expect(engine.read('round-v1.json'), saved);
      }
      if (!stored) engine.close();
      final finalFrame = after(next.reversed.toList());
      final result = engine.evaluate(finalFrame);
      if (!stored) expect(result['restoredItems'], isNotNull);
      expect(result['recovered'], 2);
      expect(result['steps'], count + 2);
      expect(result['cleared'], 3);
      expect(result['usedItem'], isNull);
      expect(engine.evaluate(finalFrame)['recovered'], 0);
      engine.close();
      final restored = engine.evaluate(finalFrame);
      expect(restored['restoredItems'], isNotNull);
      expect(restored['steps'], count + 2);
      expect(restored['restoredItems']['move_out'], transfer != 'move_out');
      expect(restored['restoredItems']['revive'], transfer != 'revive');
      final more =
          after(next.where((c) => c != reveals.first).toList(), [...tray, 10]);
      expect(engine.evaluate(more)['steps'], count + 3);
    });
  }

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

  for (final shuffled in [false, true]) {
    test('paid gap keeps the last checkpoint, changed reserve=$shuffled', () {
      const faces = [11, 12, 13, 1, 10, 2, 3, 10, 3, 3, 2, 9];
      final board = [
        for (final (i, c) in row(12, 360).indexed) {...c, 'face': faces[i]},
        ...row(6, 820)
      ];
      Json shot(List<Json> cards, List<int> tray, List<int> stored) {
        final input = view([
          ...cards,
          for (final (i, f) in stored.indexed)
            if (f != 0) reserve(i, f)
        ], tray);
        if (stored.isNotEmpty) input['items']['move_out'] = false;
        return input;
      }

      for (var n = 0; n < 10; n++) {
        final timer = card(160 + 45 * (n % 2), 180, 17)..['gold'] = 4;
        final input = shot([...board, timer], List.filled(n % 3, 17), []);
        expect(engine.evaluate(input)['collected'], n);
      }
      for (var n = 0; n <= 6; n++) {
        final input = shot(board.sublist(n), faces.sublist(0, n), []);
        expect(engine.evaluate(input)['steps'], 10 + n);
      }
      final rowBefore = faces.sublist(0, 3);
      final transfer = shot(board.sublist(6), [1, 10, 2], rowBefore)
        ..['spent'] = ['move_out'];
      expect(engine.evaluate(transfer)['usedItem'], 'move_out');
      final prior = shot(board.sublist(7), [1, 10, 2, 3], rowBefore);
      expect(engine.evaluate(prior)['steps'], 17);
      final saved = engine.read('round-v1.json');
      expect(saved, isNotEmpty);
      final now = shuffled
          ? shot([
              for (final (i, c) in board.skip(8).indexed)
                {...c, 'face': 4 + i % 4}
            ], [
              4,
              5,
              6,
              7
            ], [
              0,
              5,
              6
            ])
          : shot([
              ...board.skip(8),
              card(254, 495, 5),
              card(255, 360, 6),
              card(135, 360, 8)
            ], [
              1,
              2,
              3,
              3
            ], rowBefore);
      if (shuffled) {
        now['items']['shuffle'] = false;
        now['spent'] = ['shuffle'];
      }
      for (final bad in [
        {
          ...now,
          'spent': ['undo']
        },
        {...now, 'returned': true},
        {
          ...now,
          'tray': [1, 2, 10, 4]
        },
        {...now, 'pendingShuffle': true},
      ]) {
        expect(engine.evaluate(bad)['outOfSync'], true);
        expect(engine.read('round-v1.json'), saved);
      }
      final resumed = engine.evaluate(now);
      expect(resumed['resumedVisible'], true);
      expect(resumed['rejoinedAt'], 17);
      expect(resumed['index'], isNotNull);
      expect(resumed['item'], isNull);
      expect(resumed['paid'], true);
      expect(resumed['collected'], 10);
      expect(resumed['learning'], false);
      expect(engine.evaluate(now)['steps'], 0);
      expect(engine.read('round-v1.json'), saved);
      expect(engine.evaluate(prior)['steps'], 17);
      engine.close();
      final restored = engine.evaluate(prior);
      expect(restored['restoredItems'], isNotNull);
      expect(restored['steps'], 17);
    });
  }

  test('a reserve bolt triple reveals one known column beside a survivor', () {
    const faces = [11, 1, 2, 4, 17, 10, 5, 5, 5, 7, 17, 17];
    final board = [
      for (final (i, c) in row(12, 180).indexed)
        {...c, 'face': faces[i], if (faces[i] == 17) 'gold': 0},
      ...row(6, 720)
    ];
    Json snap(int n, List<int> hand, List<int> stored, {String? item}) {
      final input = view([
        for (final c in board.skip(n)) {...c},
        for (final (i, f) in stored.indexed)
          if (f != 0) reserve(i, f)
      ], hand)
        ..['rules'] = 'gold';
      if (stored.isNotEmpty) input['items']['move_out'] = false;
      if (n >= 8 && hand.length < 7) input['items']['revive'] = false;
      if (item != null) input['spent'] = [item];
      return input;
    }

    void accept(Json frame) =>
        expect(engine.evaluate(frame)['outOfSync'], isNot(true));
    for (int n = 0; n <= 6; n++) {
      accept(snap(n, faces.sublist(0, n), []));
    }
    accept(snap(6, [4, 17, 10], [11, 1, 2], item: 'move_out'));
    accept(snap(6, [4, 17, 10, 1], [11, 0, 2]));
    for (int n = 6; n <= 8; n++) {
      accept(snap(n, [4, 17, 10, 1, 2, ...faces.sublist(6, n)], [11]));
    }
    accept(snap(8, [1, 2, 5, 5], [4, 17, 10], item: 'revive'));
    accept(snap(8, [1, 2, 5, 5, 4], [0, 17, 10]));
    for (int n = 9; n <= 12; n++) {
      accept(snap(n, [1, 2, 4, ...faces.sublist(9, n)], [0, 17, 10]));
    }
    final saved = engine.read('round-v1.json');
    Json reveal(List<int> row) => snap(12, [1, 2, 4, 7], row);
    for (final bad in [
      reveal([13, 0, 10]),
      reveal([11, 0, 9]),
      reveal([11, 0, 10])..['tray'] = [1, 2, 7, 4],
      reveal([11, 0, 10])..['cards'][0]['face'] = 8,
      reveal([11, 0, 10])..['spent'] = ['shuffle'],
    ]) {
      expect(engine.evaluate(bad)['outOfSync'], true);
      expect(engine.read('round-v1.json'), saved);
    }
    final next = reveal([11, 0, 10]);
    final result = engine.evaluate(next);
    expect(result['outOfSync'], isNot(true));
    expect(result['steps'], 16);
    expect(result['cleared'], 6);
    expect(result['collected'], 0);
    engine.close();
    final restored = engine.evaluate(next);
    expect(restored['restoredItems'], isNotNull);
    expect(restored['steps'], 16);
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
