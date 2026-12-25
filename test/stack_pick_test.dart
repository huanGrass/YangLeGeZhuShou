import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tile_snapshot/policy_runtime.dart';

typedef Json = Map<String, dynamic>;

Json tile(int x, int y, int face, {bool reserve = false}) => {
      'x': x,
      'y': y,
      'face': face,
      'reserve': reserve,
      'parents': [],
      'marked': false,
      'blind': false,
    };

Json stack(int dx,
        {int dy = 0,
        int depth = 6,
        int x = 690,
        int y = 980,
        int dir = 1,
        bool vertical = false}) =>
    {
      ...tile(x + dx, y + dy, 1),
      'blind': true,
      'stack': {
        'remaining': depth,
        'bolts': [],
        'path': [
          for (int i = 0; i < depth; i++)
            if (vertical) [0, dir * i] else [dir * i, 0],
        ],
      },
    };

const before = [3, 3, 4, 5, 1, 1];
const after = [3, 3, 4, 5];

Json shot(List<Json> stacks, List<int> hand,
        {bool reserve = true, int drift = 0}) =>
    {
      'cards': [
        tile(180 + drift, 360, 4),
        tile(450 + drift, 540, 7),
        tile(630 + drift, 810, 5),
        ...stacks,
        tile(340, 1215, 4, reserve: true),
        if (reserve) tile(450, 1215, 1, reserve: true),
        tile(560, 1215, 7, reserve: true),
      ],
      'tray': hand,
      'rules': 'auto',
      'pitch': 90,
      'items': {
        'revive': false,
        'move_out': false,
        'undo': false,
        'shuffle': true
      },
      'spent': [],
      'colorFaces': [],
    };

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
  void waiting(Json input) {
    final result = engine.evaluate(input);
    expect(result['steps'], 0);
    expect(result['awaitingMove'], true);
    expect(result['repeatChoices'], isNull);
    expect(result['index'], isNull);
    expect(result['item'], isNull);
  }

  void accepted(Json input) {
    final result = engine.evaluate(input);
    expect(result['outOfSync'], isNot(true));
    expect(result['repeatChoices'], isNull);
    expect(result['steps'], 1);
    expect(engine.evaluate(input)['steps'], 1);
  }

  group('automatic stack picks', () {
    Json boardPick(int count, Json side, {bool color = false}) {
      final input = shot([], [2, 3, 4].take(count).toList());
      input['cards'] = [
        ...[tile(180, 360, 2), tile(450, 540, 3), tile(630, 810, 4)]
            .skip(count),
        tile(180, 720, 7),
        {...tile(450, 270, 5), 'marked': color},
        tile(270, 990, 8),
        tile(630, 360, 6),
        side,
      ];
      if (color) input['colorFaces'] = [5];
      return input;
    }

    for (final color in [false, true]) {
      for (final shifted in [false, true]) {
        test(
            'third board pick survives unrelated stack noise '
            '(color=$color, shifted=$shifted)', () {
          for (int i = 0; i <= 2; i++) {
            final r = engine.evaluate(boardPick(i, stack(0), color: color));
            expect(r['steps'], i);
          }
          final noisy = boardPick(3, shifted ? stack(5) : stack(0, depth: 5),
              color: color);
          for (final frame in [
            noisy,
            noisy,
            boardPick(3, stack(0), color: color)
          ]) {
            final result = engine.evaluate(frame);
            expect(result['outOfSync'], isNot(true));
            expect(result['steps'], 3);
            expect(result['profile'], color ? 'color' : 'ordinary');
          }
        });
      }
    }
    test('do not excuse an actual slide or two missing board tiles', () {
      engine.evaluate(boardPick(0, stack(0)));
      waiting(boardPick(1, stack(8, depth: 5)));
      waiting(boardPick(1, stack(11)));
      final missing = boardPick(1, stack(5));
      (missing['cards'] as List).removeAt(0);
      waiting(missing);
      accepted(boardPick(1, stack(0)));
    });
    test('a short shift or a depth change alone cannot prove a stack pick', () {
      engine.evaluate(shot([stack(0)], [3]));
      waiting(shot([stack(5)], [3, 1]));
      waiting(shot([stack(0, depth: 5)], [3, 1]));
      accepted(shot([stack(11, depth: 5)], [3, 1]));
    });
    test('stack drift never becomes the baseline for the next real pick', () {
      engine.evaluate(boardPick(0, stack(0)));
      accepted(boardPick(1, stack(5)));
      final next = boardPick(1, stack(11, depth: 5));
      next['tray'] = [2, 1];
      final result = engine.evaluate(next);
      expect(result['steps'], 2);
      expect(result['outOfSync'], isNot(true));
    });
    test('reopening on the accepted noisy observation keeps the checkpoint',
        () {
      engine.evaluate(boardPick(0, stack(0)));
      final next = boardPick(1, stack(0, depth: 5));
      accepted(next);
      engine.close();
      final restored = engine.evaluate(next);
      expect(restored['steps'], 1);
      expect(restored['restoredItems'], isNotNull);
    });
    test('triple removal wins over one lost stripe on an identical stack', () {
      Json frame(int depth, bool taken) {
        final side = {
          ...tile(690, 980, 1),
          'blind': true,
          'rim': {'count': depth, 'dx': 1, 'confidence': 0.9}
        };
        return shot(
            [side, if (!taken) tile(180, 630, 1)], taken ? after : before);
      }

      engine.evaluate(frame(6, false));
      accepted(frame(5, true));
    });
    test('tray clears before a matching carrot finishes sliding', () {
      engine.evaluate(shot([stack(0)], before));
      waiting(shot([stack(0)], after));
      waiting(shot([stack(3)], after));
      accepted(shot([stack(11, depth: 5)], after));
    });
    test('motion before the tray changes must preserve the original site', () {
      engine.evaluate(shot([stack(0)], before));
      waiting(shot([stack(8, depth: 5)], before));
      accepted(shot([stack(11, depth: 5)], after));
    });
    test('a short measured slide beats the identical reserve and second stack',
        () {
      final other = stack(0, x: 180);
      engine.evaluate(shot([stack(0), other], [3]));
      accepted(shot([other, stack(8, depth: 5)], [3, 1]));
    });
    test('a vertical stack can slide up onto its last unstriped tile', () {
      engine.evaluate(
          shot([stack(0, depth: 2, vertical: true, dir: -1)], before));
      accepted(shot([tile(690, 969, 1)], after));
    });
    test('do not commit while the replacement is missing or moving incorrectly',
        () {
      engine.evaluate(shot([stack(0)], before));
      waiting(shot([], after));
      waiting(shot([stack(-11)], after));
      waiting(shot([stack(11, dy: 11)], after));
      waiting(shot([stack(22, depth: 4)], after));
      waiting(shot([stack(8)], after, drift: 8));
      accepted(shot([stack(11, depth: 5)], after));
    });
    test('reserve disappearance wins over a stationary blind stack', () {
      engine.evaluate(shot([stack(0)], before));
      accepted(shot([stack(0)], after, reserve: false));
    });
    test('after a move-out, only the sliding stack adds a new board site', () {
      final extra = [tile(90, 450, 4), tile(270, 450, 1), tile(540, 450, 7)];
      for (var i = 0; i <= extra.length; i++) {
        final b = shot([stack(0)], [for (final c in extra.take(i)) c['face']]);
        final cards = b['cards'] as List;
        cards.removeWhere((c) => c['reserve'] == true);
        cards.addAll(extra.skip(i));
        expect(engine.evaluate(b)['steps'], i);
      }
      final moved = engine.evaluate({
        ...shot([stack(0)], []),
        'spent': ['move_out'],
      });
      expect(moved['usedItem'], 'move_out');
      final pending = engine.evaluate(shot([stack(0)], [1]));
      expect(pending['awaitingMove'], true);
      expect(pending['steps'], 3);
      final slide = engine.evaluate(shot([stack(8, depth: 5)], [1]));
      expect(slide['steps'], 4);
      expect(slide['known'], moved['known'] + 1);
      final reserve =
          engine.evaluate(shot([stack(8, depth: 5)], [1, 1], reserve: false));
      expect(reserve['steps'], 5);
      expect(reserve['known'], slide['known']);
    });
    test('two moving stacks cannot identify a unique pick', () {
      engine.evaluate(shot([stack(0), stack(0, x: 180)], before));
      waiting(shot([stack(8, depth: 5), stack(8, x: 180, depth: 5)], after));
      waiting(shot([stack(11, depth: 5), stack(11, x: 180, depth: 5)], after));
      accepted(shot([stack(11, depth: 5), stack(0, x: 180)], after));
    });
    test('a pending slide never overwrites the checkpoint, even on restart',
        () {
      Json capture(Json top, List<int> tray) {
        final b = shot([top], tray);
        (b['cards'] as List).removeWhere((c) => c['reserve'] == true);
        return b;
      }

      final start = capture(stack(0), []);
      expect(engine.evaluate(start)['learning'], isTrue);
      final initial = engine.read('round-v1.json');
      waiting(capture(stack(0), [1]));
      expect(engine.read('round-v1.json'), initial);
      engine.close();
      final next = capture(stack(11, depth: 5), [1]);
      final resumed = engine.evaluate(next);
      expect(resumed['restoredItems'], isNotNull);
      expect(resumed['steps'], 1);
      expect(resumed['outOfSync'], isNot(true));
      expect(engine.read('round-v1.json'), isNot(contains('confirmPick')));
      engine.close();
      expect(engine.evaluate(next)['steps'], 1);
      final second = capture(stack(22, depth: 4), [1, 1]);
      expect(engine.evaluate(second)['steps'], 2);
    });

    Json mappedShot(int delta, List<int> tray,
        {bool twin = false, bool measured = false}) {
      final input = shot([], tray, reserve: false);
      input['pitch'] = 80;
      input['cards'] = [
        tile(120, 120, 3),
        tile(280, 120, 4),
        tile(440, 120, 5),
        {
          ...tile(120 + delta, 360, 1),
          'blind': true,
          if (measured) 'stack': stack(0)['stack']
        },
        {...tile(440, 360, twin ? 1 : 2), 'blind': true},
      ];
      return input;
    }

    void mappedStart(int gap, {bool twin = false, bool measured = false}) {
      engine.cloudMaps = {
        'date': '2026-12-25',
        'daily': {
          'layout': [
            [0, 0, false, []],
            [16, 0, false, []],
            [32, 0, false, []],
            [0, 24, true, []],
            [32, 24, true, []],
            [
              gap,
              24,
              true,
              [3]
            ],
            [
              32,
              24,
              true,
              [4]
            ],
            [
              0,
              0,
              false,
              [0]
            ],
            [
              16,
              0,
              false,
              [1]
            ]
          ],
          'mode': 'ordinary',
          'colors': []
        },
        'world': {
          'layout': [
            [0, 0, false, []]
          ],
          'mode': 'ordinary',
          'colors': []
        }
      };
      final r =
          engine.evaluate(mappedShot(0, [], twin: twin, measured: measured));
      expect(r['cloudMap']?['kind'], 'daily');
    }

    test('only one verified blind stack has another tile at its centre', () {
      mappedStart(0);
      accepted(mappedShot(0, [1]));
    });
    test('two possible stacks keep the same verified step', () {
      mappedStart(0, twin: true);
      waiting(mappedShot(0, [1], twin: true));
    });
    test('a moving replacement cannot be committed by its template alone', () {
      mappedStart(1);
      waiting(mappedShot(0, [1]));
      accepted(mappedShot(10, [1]));
    });
    test('an observed stack depth keeps its movement check', () {
      mappedStart(0, measured: true);
      waiting(mappedShot(0, [1], measured: true));
    });
    test('a cloud map still validates the removed tile beside a noisy stack',
        () {
      mappedStart(1, measured: true);
      final picked = mappedShot(5, [5], measured: true);
      (picked['cards'] as List).removeAt(2);
      accepted(picked);
      final stable = mappedShot(0, [5], measured: true);
      (stable['cards'] as List).removeAt(2);
      accepted(stable);
    });
    test('a two-slot gap must match the direction on the verified map', () {
      mappedStart(2);
      waiting(mappedShot(-20, [1]));
      accepted(mappedShot(20, [1]));
    });
  }, skip: Platform.environment['TILE_LIBRARY'] == null);
}
