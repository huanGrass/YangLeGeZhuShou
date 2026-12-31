import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tile_snapshot/policy_runtime.dart';

import 'strategy_test.dart' show Json, card, view;

typedef _Point = (int, int, int);
Json _tile(_Point p) => card(p.$1, p.$2, p.$3);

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

  for (final mapped in [false, true]) {
    test(
        'no ordinary exposure inferred for ${mapped ? "a real mapped stack" : "an unknown layout"}',
        () {
      final opening = [
        card(135, 405, 1),
        card(405, 405, 2),
        for (var j = 0; j < 6; j++) card(105 + j * 125, 720, j + 3),
      ];
      if (mapped) {
        engine.cloudMaps = {
          'date': '2026-12-30',
          'daily': {'layout': []},
          'world': {
            'mode': 'ordinary',
            'colors': [],
            'layout': [
              for (final c in opening)
                [c['x'] * 8 / 90, c['y'] * 8 / 90, false, []],
              [
                16,
                36,
                true,
                [0]
              ],
            ]
          }
        };
      }
      final initial = engine.evaluate(view(opening, []));
      expect(initial['matched'], mapped);
      expect(initial.containsKey('mappedStacks'), mapped);
      final saved = engine.read('round-v1.json');
      for (final tile in [
        card(180, 405, 9)..['blind'] = true,
        card(180, 405, 9, depth: 3),
        if (mapped) card(180, 405, 9),
      ]) {
        final result =
            engine.evaluate(view([...opening.skip(2), tile], [1, 2]));
        expect(result['outOfSync'], true);
        expect(result.containsKey('mappedStacks'), false);
        expect(
            result['comparison']['check'], mapped ? 'stackSite' : 'stackNew');
        expect(result['comparison']['site'], [180, 405]);
        expect(engine.read('round-v1.json'), saved);
      }
    });
  }

  for (final nextIsStack in [true, false]) {
    test(
        'a measured slide must land on a mapped stack, nextIsStack=$nextIsStack',
        () {
      final opening = [
        card(135, 405, 1, depth: 3),
        card(405, 405, 2),
        for (var j = 0; j < 5; j++) card(105 + j * 125, 720, j + 3),
      ];
      engine.cloudMaps = {
        'date': '2026-12-30',
        'daily': {
          'mode': 'ordinary',
          'colors': [],
          'layout': [
            for (final (i, c) in opening.indexed)
              [c['x'] * 8 / 90, c['y'] * 8 / 90, i == 0, []],
            [
              12,
              35,
              nextIsStack,
              [0]
            ],
            [
              12,
              34,
              nextIsStack,
              [0, 7]
            ],
          ]
        },
        'world': {'layout': []}
      };
      final first = engine.evaluate(view(opening, []));
      expect(first['mappedStacks'], [0]);
      final saved = engine.read('round-v1.json');
      final result = engine.evaluate(view([
        ...opening.skip(2),
        card(135, 394, 1, depth: 2),
      ], [
        1,
        2
      ]));
      if (nextIsStack) {
        expect(result['recovered'], 2);
        expect(result['mappedStacks'], [5]);
      } else {
        expect(result['outOfSync'], true);
        expect(result['comparison']['check'], 'slide');
        expect(engine.read('round-v1.json'), saved);
      }
    });
  }

  // Reduced from paired diagnostic diagrams. Replay the tray prefix
  // explicitly so the real session, template and save/restore checks all run.
  const samples = <(String, List<int>, List<int>, List<_Point>, List<_Point>)>[
    (
      '68',
      [1, 2, 3, 14, 14],
      [1, 2, 3, 4],
      [(180, 616, 14), (666, 238, 4)],
      [(612, 184, 1), (720, 292, 6)]
    ),
    (
      '29',
      [1, 2, 7, 7, 3],
      [1, 2, 3, 3],
      [(450, 662, 3), (288, 986, 7)],
      [(234, 1041, 3), (234, 932, 1), (342, 932, 8), (342, 1041, 1)]
    ),
    (
      '32',
      [10, 10, 1, 2, 3],
      [1, 1, 2, 3],
      [(342, 932, 10), (612, 986, 1)],
      [(666, 1040, 2), (558, 932, 2), (666, 933, 7), (558, 1041, 7)]
    ),
    (
      '5',
      [1, 1, 2, 3, 10],
      [1, 1, 2, 3],
      [(234, 552, 10), (612, 1037, 10)],
      [
        (180, 606, 4),
        (558, 983, 6),
        (666, 983, 7),
        (558, 1091, 7),
        (666, 1091, 3)
      ]
    ),
    (
      '14',
      [1, 2, 3, 4, 14],
      [1, 2, 3, 4],
      [(234, 552, 14), (666, 552, 14)],
      [(180, 606, 10), (720, 606, 11), (180, 498, 8)]
    ),
    (
      '0a',
      [],
      [1, 2, 3, 4],
      [(342, 607, 2), (450, 607, 4), (558, 607, 3), (450, 823, 1)],
      [(396, 553, 5), (504, 553, 7), (396, 878, 8), (504, 878, 1)]
    ),
    (
      '0b',
      [],
      [1, 2, 3, 4],
      [(342, 606, 2), (558, 606, 3), (450, 822, 1), (396, 984, 4)],
      [(396, 877, 11), (504, 877, 12)]
    ),
  ];
  for (final (name, before, after, gone, fresh) in samples) {
    test('mapped gap with false stack evidence, step $name', () {
      final still = [
        if (name == '68') card(288, 616, 2) else card(774, 823, 5),
        for (var i = 0; i < 5; i++) card(105 + i * 120, 355, 8 + i),
      ];
      final prefix = [
        for (var i = 0; i < before.length; i++)
          card(130 + i * 135, 60, before[i])
      ];
      // A complete layout always contains a multiple of three tiles.
      final size = prefix.length + still.length + gone.length + fresh.length;
      for (int i = 0; i < (-size) % 3; i++) {
        still.add(card(135 + 135 * i, 1200, 13 + i));
      }
      final opening = [...prefix, ...still, ...gone.map(_tile)];
      final layout = [
        for (final c in opening)
          [c['x'] * 8 / 108, c['y'] * 8 / 108, false, <int>[]],
        for (final (x, y, _) in fresh)
          [
            x * 8 / 108,
            y * 8 / 108,
            false,
            [
              for (var j = 0; j < gone.length; j++)
                if ((gone[j].$1 - x).abs() < 100 &&
                    (gone[j].$2 - y).abs() < 100)
                  prefix.length + still.length + j
            ]
          ]
      ];
      engine.cloudMaps = {
        'date': '2026-12-30',
        'daily': {'layout': []},
        'world': {'mode': 'ordinary', 'colors': [], 'layout': layout}
      };
      Json scan(List<Json> cards, List<int> tray) =>
          view(cards, tray)..['pitch'] = 108;
      for (int i = 0; i <= before.length; i++) {
        final result =
            engine.evaluate(scan(opening.sublist(i), before.sublist(0, i)));
        expect(result['matched'], true);
        expect(result['steps'], i);
      }
      final next = [...still, ...fresh.map(_tile)];
      final at = before.isEmpty || name == '68' ? 0 : still.length;
      next[at] = {...next[at], 'blind': true};
      if (name == '68') {
        // Removing the hay beside the scissors exposes two grey stripes.
        next[at]['rim'] = {'dx': -1, 'count': 3, 'confidence': .9};
        next.last['blind'] = true;
      }
      if (name == '29' || name == '0a') {
        next[at]['stack'] = card(0, 0, 1, depth: 3)['stack'];
      }
      if (name == '14') {
        next[at]['rim'] = {'dx': 1, 'count': 3, 'confidence': .95};
        next[at + 1]['blind'] = true;
      }
      const file = 'round-v1.json';
      final saved = engine.read(file);
      Map reject(List<Json> cards, List<int> hand) {
        final result = engine.evaluate(scan(cards, hand));
        expect(result['outOfSync'], true);
        expect(result['index'], isNull);
        expect(engine.read(file), saved);
        return result['comparison'] as Map;
      }

      final trayError = reject(next, [...after.take(3), 16]);
      expect(trayError['check'], 'trayOrder');
      expect(trayError.containsKey('site'), false);
      reject(next.sublist(1), after);
      for (final change in [
        {
          'stack': {
            ...card(0, 0, 1, depth: 3)['stack'] as Json,
            'bolts': [2]
          }
        },
        {'x': (next[at]['x'] as int) + 10},
        {'marked': true}
      ]) {
        final problem =
            reject([...next]..[at] = {...next[at], ...change}, after);
        if (!change.containsKey('x'))
          expect(problem.containsKey('check'), false);
      }
      final result = engine.evaluate(scan(next, after));
      final steps = before.length + gone.length;
      expect(result['steps'], steps);
      expect(result['recovered'], gone.length);
      expect(result['matched'], true);
      expect(result['mappedStacks'], isEmpty);
      final raw = jsonDecode(engine.read(file))['events'].last['cards'];
      expect(raw[at], next[at]);
      expect(result.containsKey('comparison'), false);
      expect(engine.evaluate(scan(next, after))['recovered'], 0);
      engine.close();
      expect(engine.evaluate(scan(next, after))['steps'], steps);
      final hand = name == '68' ? [1, 2, 2, 3, 4] : [...after, 5];
      final last = engine.evaluate(scan(next.sublist(1), hand));
      expect(last['steps'], steps + 1);
    });
  }
}
