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
    Json corner(int step, {bool vertical = false, int dir = -1, int? dy}) {
      final depth = 8 - step;
      final shift = dy ?? dir * step * 11;
      final c =
          stack(vertical ? shift : 0, dy: vertical ? 0 : shift, depth: depth);
      c['stack']['path'] = [
        for (int i = 0; i < depth; i++)
          if (vertical)
            [dir * (i - 3).clamp(0, depth), i.clamp(0, 3)]
          else
            [i.clamp(0, 3), dir * (i - 3).clamp(0, depth)]
      ];
      return c;
    }

    Json turn(Json side, {bool picked = false}) {
      final input = shot([
        {...tile(390, 690, picked ? 6 : 8), 'marked': true},
        side,
      ], picked ? after : before);
      input['colorFaces'] = [8, 6];
      return input;
    }

    for (final vertical in [true, false]) {
      for (final dir in [-1, 1]) {
        test('bent stack loses one tail segment ($vertical, $dir)', () {
          Json side(int n) => corner(n, vertical: vertical, dir: dir);
          expect(engine.evaluate(turn(side(0)))['steps'], 0);
          accepted(turn(side(1), picked: true));
        });
      }
    }

    test('a turn requires a unique slide, matching prefix and legal tray', () {
      engine.evaluate(turn(corner(0)));
      final broken = corner(1);
      broken['stack']['path'][3] = [2, -1];
      final drift = turn(corner(1), picked: true);
      drift['cards'][1]['x'] += 6;
      final pan = turn(corner(1, dy: -9), picked: true);
      for (final c in pan['cards'].take(3)) {
        c['y'] -= 3;
      }
      final wrong = turn(corner(1), picked: true)..['tray'] = [3, 3, 5, 4];
      for (final input in [
        turn(corner(1, dy: 11), picked: true),
        turn(corner(0, dy: -11), picked: true),
        turn(broken, picked: true),
        drift,
        pan,
        wrong,
      ]) {
        final rejected = engine.evaluate(input);
        expect(rejected['outOfSync'], isTrue);
        expect(rejected['steps'], 0);
      }
      accepted(turn(corner(1), picked: true));
    });

    test('a second moving side or an ordinary redraw blocks a turn', () {
      Json twoSides(int step, int shift) {
        final input = turn(corner(step), picked: step > 0);
        input['cards'].add(stack(shift, x: 140, dir: -1));
        return input;
      }

      engine.evaluate(twoSides(0, 0));
      final changed = twoSides(1, 0);
      changed['cards'][0]['face'] = 6;
      for (final next in [twoSides(1, -11), changed]) {
        expect(engine.evaluate(next)['outOfSync'], isTrue);
      }
      accepted(twoSides(1, 0));
    });

    test('a bent stack can also supply an ordinary non-clearing pick', () {
      final start = shot([corner(0)], [3, 4]);
      final end = shot([corner(1)], [3, 4, 1]);
      expect(engine.evaluate(start)['steps'], 0);
      accepted(end);
    });

    test('late join compares observed buttons, including uncertain revival',
        () {
      Json join(int step) {
        final input = turn(corner(step), picked: step > 0);
        input['cards'].removeWhere((c) => c['reserve'] == true);
        input['items'].updateAll((k, v) => true);
        input['reviveUncertain'] = true;
        return input;
      }

      expect(engine.evaluate(join(0))['steps'], 0);
      final changed = join(1);
      changed['items']['revive'] = false;
      expect(engine.evaluate(changed)['outOfSync'], isTrue);
      accepted(join(1));
    });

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
      for (final position in [true, false]) {
        test(
            'correct the first stack reading before step three '
            '(color=$color, position=$position)', () {
          final initial = position ? stack(4) : stack(0, depth: 5);
          for (var i = 0; i <= 2; i++) {
            final r = engine.evaluate(boardPick(i, initial, color: color));
            expect(r['steps'], i);
          }
          final saved = engine.read('round-v1.json');
          // The grabber can suppress identical screenshots after this one.
          final still = boardPick(2, stack(0), color: color);
          final quiet = engine.evaluate(still);
          expect(quiet['steps'], 2);
          expect(quiet['outOfSync'], isNot(true));
          expect(engine.read('round-v1.json'), saved);
          final next =
              boardPick(2, stack(position ? 11 : 8, depth: 5), color: color);
          next['tray'] = [2, 3, 1];
          for (var i = 0; i < 2; i++) {
            final r = engine.evaluate(next);
            expect(r['steps'], 3);
            expect(r['outOfSync'], isNot(true));
            expect(r['usedItem'], isNull);
          }
          final verified = engine.read('round-v1.json');
          for (var i = 0; i < 2; i++) {
            engine.close();
            final r = engine.evaluate(next);
            expect(r['steps'], 3);
            expect(r['restoredItems'], isNotNull);
            expect(engine.read('round-v1.json'), verified);
          }
        });
      }
      test('idle stack jitter keeps the second step and hint (color=$color)',
          () {
        Json still(Json top) => boardPick(2, top, color: color);
        engine.evaluate(boardPick(0, stack(0), color: color));
        engine.evaluate(boardPick(1, stack(0), color: color));
        final good = engine.evaluate(still(stack(0)));
        final checkpoint = engine.read('round-v1.json');
        for (final top in [
          stack(5),
          stack(5),
          stack(-5),
          stack(7),
          stack(8),
          stack(-8),
          stack(0, dy: 8),
          stack(0, depth: 5),
          stack(0, depth: 7),
          stack(0, depth: 4),
          stack(0)
        ]) {
          final r = engine.evaluate(still(top));
          expect(r['awaitingMove'], isNot(true));
          expect(r['outOfSync'], isNot(true));
          expect(r['steps'], 2);
          expect(r['index'], good['index']);
          expect(r['usedItem'], isNull);
          expect(engine.read('round-v1.json'), checkpoint);
        }
        final next = engine.evaluate(boardPick(3, stack(5), color: color));
        expect(next['steps'], 3);
        expect(next['outOfSync'], isNot(true));
      });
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
      test('a visible pick wins over an unrelated offset (color=$color)', () {
        engine.evaluate(boardPick(0, stack(0), color: color));
        accepted(boardPick(1, stack(8), color: color));
        final next = boardPick(1, stack(11, depth: 5), color: color);
        next['tray'] = [2, 1];
        expect(engine.evaluate(next)['steps'], 2);
      });
    }
    test('same-face triple comes from the missing board tile', () {
      engine.evaluate(shot([stack(0), tile(180, 630, 1)], before));
      accepted(shot([stack(8)], after));
    });
    test('a changed stack face identifies the pick beside a noisy twin', () {
      final other = stack(0, x: 180);
      engine.evaluate(shot([stack(0), other], before));
      final revealed = {...stack(11, depth: 5), 'face': 6};
      waiting(shot([stack(11, x: 180, depth: 5), revealed], after));
      accepted(shot([stack(8, x: 180), revealed], after));
    });
    test('a forward step does not require a change in the stripe count', () {
      engine.evaluate(shot([stack(0)], [3]));
      for (final dx in [7, -8]) {
        waiting(shot([stack(dx)], [3, 1]));
      }
      accepted(shot([stack(8)], [3, 1]));
    });
    for (final depth in [4, 5, 6, 7]) {
      test('a unique diagonal measurement still clears a triple (depth=$depth)',
          () {
        engine.evaluate(shot([stack(0)], before));
        accepted(shot([stack(11, dy: 5, depth: depth)], after));
      });
    }
    test('a vertical step survives a sideways measurement error', () {
      engine.evaluate(shot([stack(0, vertical: true, dir: -1)], before));
      accepted(shot([stack(-5, dy: -11, vertical: true, dir: -1)], after));
    });
    test('an apparent diagonal or a wrong direction cannot be rescued by depth',
        () {
      engine.evaluate(shot([stack(0)], before));
      for (final top in [
        stack(8, dy: 5, depth: 5),
        stack(11, dy: 6, depth: 5),
        stack(-11, dy: 5, depth: 5),
        stack(6, dy: 1, depth: 5),
        stack(18, depth: 5),
      ]) {
        waiting(shot([top], after));
      }
      accepted(shot([stack(11, dy: -5)], after));
    });
    test('a spent item or camera pan cannot manufacture a valid slide', () {
      engine.evaluate(shot([stack(0)], before));
      waiting({
        ...shot([stack(11)], after),
        'spent': ['shuffle']
      });
      waiting(shot([stack(11)], after, drift: 8));
      waiting(shot([stack(4)], after, drift: -7));
      accepted(shot([stack(11)], after));
    });
    test('the same short offset seen on the last board pick cannot count again',
        () {
      engine.evaluate(boardPick(0, stack(0)));
      expect(engine.evaluate(boardPick(1, stack(8)))['steps'], 1);
      final log = engine.read('round-v1.json');
      accepted(boardPick(1, stack(8)));
      expect(engine.read('round-v1.json'), log);
      Json add(int dx) => boardPick(1, stack(dx))..['tray'] = [2, 1];
      for (final restart in [false, true]) {
        if (restart) engine.close();
        final result = engine.evaluate(add(8));
        expect(result['awaitingMove'], true);
        expect(result['steps'], 1);
        if (restart) {
          expect(result['restoredItems'], boardPick(0, stack(0))['items']);
        }
        expect(engine.read('round-v1.json'), log);
      }
      expect(engine.evaluate(add(7))['awaitingMove'], true);
      expect(engine.evaluate(add(11))['steps'], 2);
      engine.close();
      expect(engine.evaluate(add(11))['steps'], 2);
    });
    test('no change in the hand or a dropped stripe alone cannot prove a pick',
        () {
      engine.evaluate(shot([stack(0)], [3]));
      for (final dx in [8, 8, 8]) {
        final still = engine.evaluate(shot([stack(dx)], [3]));
        expect(still['steps'], 0);
        expect(still['outOfSync'], isNot(true));
      }
      waiting(shot([stack(8)], [3, 1]));
      waiting(shot([stack(0, depth: 5)], [3, 1]));
      accepted(shot([stack(11)], [3, 1]));
    });
    test('two stacks moving one step cannot be disambiguated by depth', () {
      engine.evaluate(shot([stack(0), stack(0, x: 180)], before));
      waiting(shot([stack(8), stack(11, x: 180, depth: 5)], after));
      waiting(shot([stack(11, dy: 5), stack(8, x: 180)], after));
      accepted(shot([stack(8), stack(0, x: 180, depth: 5)], after));
    });
    test('idle offsets never rebase the next real stack move', () {
      engine.evaluate(shot([stack(0)], before));
      for (final dx in [7, 8, 8]) {
        expect(engine.evaluate(shot([stack(dx)], before))['outOfSync'],
            isNot(true));
      }
      waiting(shot([stack(11, depth: 5)], before));
      accepted(shot([stack(11, depth: 5)], after));
    });
    test('a passive offset cannot correct an incomplete slide', () {
      engine.evaluate(shot([stack(0)], before));
      expect(
          engine.evaluate(shot([stack(7)], before))['outOfSync'], isNot(true));
      waiting(shot([stack(17, depth: 5)], after));
      accepted(shot([stack(11, depth: 5)], after));
    });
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
    test('an extra stripe can correct the baseline for a short rim slide', () {
      Json rim(int x, int count) => {
            ...tile(690 - x, 980, 1),
            'blind': true,
            'rim': {'count': count, 'dx': -1, 'confidence': 0.9}
          };
      engine.evaluate(shot([rim(0, 5)], before));
      for (var i = 0; i < 4; i++) {
        expect(engine.evaluate(shot([rim(0, 6)], before))['steps'], 0);
      }
      waiting(shot([rim(0, 5)], after));
      waiting(shot([rim(5, 5)], after));
      accepted(shot([rim(8, 5)], after));
    });
    test('position correction respects direction, tray and layer count', () {
      Json top(int dy, int depth) =>
          stack(0, dy: -dy, depth: depth, dir: -1, vertical: true);
      engine.evaluate(shot([top(4, 6)], before));
      final still = shot([top(0, 6)], before);
      expect(engine.evaluate(still)['outOfSync'], isNot(true));
      waiting(shot([top(-8, 5)], after));
      waiting(shot([top(11, 6)], after));
      waiting(shot([top(11, 5)], before));
      accepted(shot([top(11, 5)], after));
    });
    test('an offset cannot turn two small opposite jitters into a pick', () {
      engine.evaluate(shot([stack(0)], before));
      engine.evaluate(shot([stack(-5)], before));
      waiting(shot([stack(6, depth: 5)], after));
      accepted(shot([stack(11, depth: 5)], after));
    });
    test('a return to the original site invalidates a stale correction', () {
      engine.evaluate(shot([stack(4)], before));
      engine.evaluate(shot([stack(0)], before));
      engine.evaluate(shot([stack(4)], before));
      waiting(shot([stack(11, depth: 5)], after));
      accepted(shot([stack(15, depth: 5)], after));
    });
    test('camera motion and item use cannot validate a corrected slide', () {
      engine.evaluate(shot([stack(4)], before));
      engine.evaluate(shot([stack(0)], before));
      final moved = stack(11, depth: 5);
      waiting(shot([moved], after, drift: 7));
      waiting({
        ...shot([moved], after),
        'spent': ['shuffle']
      });
      accepted(shot([moved], after));
    });
    test('another stack cannot supply the correction for a missing stripe', () {
      Json other(int dx) => stack(dx, x: 180);
      engine.evaluate(shot([stack(0, depth: 5), other(0)], before));
      engine.evaluate(shot([other(5), stack(0, depth: 5)], before));
      waiting(shot([stack(7, depth: 5), other(0)], after));
      accepted(shot([stack(8, depth: 5), other(0)], after));
    });
    test('two corrected sources still cannot prove which stack was picked', () {
      Json other(int dx, int d) => stack(dx, x: 180, depth: d);
      engine.evaluate(shot([stack(4), other(4, 6)], before));
      engine.evaluate(shot([other(0, 6), stack(0)], before));
      waiting(shot([stack(11, depth: 5), other(11, 5)], after));
      accepted(shot([other(4, 6), stack(11, depth: 5)], after));
    });
    test('small successive offsets cannot hide a full slide before the tray',
        () {
      engine.evaluate(shot([stack(0)], before));
      for (final dx in [3, 5, 6]) {
        final r = engine.evaluate(shot([stack(dx)], before));
        expect(r['outOfSync'], isNot(true));
        expect(r['steps'], 0);
      }
      waiting(shot([stack(8, depth: 5)], before));
      waiting(shot([stack(11, depth: 5)], before));
      accepted(shot([stack(11, depth: 5)], after));
    });
    test('idle jitter never hides a missing tile or a second moving stack', () {
      final other = stack(0, x: 180);
      engine.evaluate(shot([stack(0), other], before));
      waiting(shot([stack(5), other], before, reserve: false));
      final missing = shot([stack(5), other], before);
      (missing['cards'] as List).removeAt(0);
      waiting(missing);
      waiting(shot([stack(5), stack(11, x: 180, depth: 5)], before));
      waiting(shot([stack(5, depth: 4), other], before));
      final quiet = engine.evaluate(shot([stack(5), other], before));
      expect(quiet['outOfSync'], isNot(true));
      expect(quiet['steps'], 0);
      waiting(shot([stack(5), other], after));
    });
    test('two drifting stacks remain distinct when the card order changes', () {
      final a = stack(0), b = stack(0, x: 180, vertical: true, dir: -1);
      engine.evaluate(shot([a, b], [3]));
      final noisy = stack(0, x: 180, dy: -5, vertical: true, dir: -1);
      final r = engine.evaluate(shot([noisy, stack(-5)], [3]));
      expect(r['outOfSync'], isNot(true));
      expect(r['steps'], 0);
      final slide =
          stack(0, x: 180, dy: -11, vertical: true, dir: -1, depth: 5);
      accepted(shot([stack(5), slide], [3, 1]));
    });
    test('a missing reserve slot identifies the pick beside a noisy stack', () {
      engine.evaluate(shot([stack(0)], before));
      waiting(shot([stack(5)], after));
      accepted(shot([stack(5)], after, reserve: false));
    });
    test('two identical stacks losing stripes still need a unique source', () {
      final other = stack(0, x: 180);
      engine.evaluate(shot([stack(0), other], before));
      final slide = stack(11, depth: 5);
      waiting(shot([slide, stack(5, x: 180, depth: 5)], after));
      accepted(shot([slide, other], after));
    });
    test('rim noise keeps the last depth until the slide completes', () {
      Json rim(int x, int depth) => {
            ...tile(690 + x, 980, 1),
            'blind': true,
            'rim': {'count': depth, 'dx': 1, 'confidence': 0.9}
          };
      engine.evaluate(shot([rim(0, 6)], before));
      final idle = engine.evaluate(shot([rim(0, 5)], before));
      expect(idle['outOfSync'], isNot(true));
      expect(idle['steps'], 0);
      waiting(shot([rim(5, 5)], after));
      accepted(shot([rim(8, 5)], after));
    });
    test('a noisy observation can resume from the last stable checkpoint', () {
      engine.evaluate(boardPick(0, stack(0)));
      accepted(boardPick(1, stack(0)));
      engine.close();
      final resumed = engine.evaluate(boardPick(1, stack(5)));
      expect(resumed['restoredItems'], isNotNull);
      expect(resumed['steps'], 1);
      expect(resumed['outOfSync'], isNot(true));
      final next = boardPick(1, stack(11, depth: 5));
      next['tray'] = [2, 1];
      expect(engine.evaluate(next)['steps'], 2);
    });
    test('a late color tile under the last pick can coexist with stack jitter',
        () {
      engine.evaluate(boardPick(0, stack(0), color: true));
      accepted(boardPick(1, stack(0), color: true));
      Json reveal(Json side, {int x = 180}) {
        final b = boardPick(1, side, color: true);
        (b['cards'] as List).add({...tile(x, 360, 9), 'marked': true});
        b['colorFaces'] = [5, 9];
        return b;
      }

      final prior = engine.read('round-v1.json');
      for (final bad in [
        reveal(stack(5), x: 360),
        reveal(stack(11, depth: 5)),
      ]) {
        final r = engine.evaluate(bad);
        expect(r['outOfSync'], true);
        expect(r['steps'], 1);
        expect(engine.read('round-v1.json'), prior);
      }
      final good = reveal(stack(5));
      accepted(good);
      engine.close();
      final next = reveal(stack(11, depth: 5));
      next['tray'] = [2, 1];
      final r = engine.evaluate(next);
      expect(r['restoredItems'], isNotNull);
      expect(r['steps'], 2);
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

    void mappedStart(int gap,
        {int gapY = 0,
        bool twin = false,
        bool measured = false,
        Json? opening}) {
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
              24 + gapY,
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
      final r = engine.evaluate(
          opening ?? mappedShot(0, [], twin: twin, measured: measured));
      expect(r['cloudMap']?['kind'], 'daily');
    }

    for (final edge in ['rim', 'stack']) {
      test('a false $edge on a mapped ordinary tile cannot block a triple', () {
        // Two real stacks stay still. The third pick leaves an ordinary
        // site empty despite the apparent stripes alongside it.
        Json frame(int picks) {
          final tray = List.filled(picks == 3 ? 0 : picks, 5);
          final input = mappedShot(0, tray, measured: true);
          (input['cards'] as List<Json>).replaceRange(0, 3, [
            tile(120, 120, picks < 1 ? 5 : 9),
            tile(280, 120, picks < 2 ? 5 : 7),
            if (picks < 3)
              {
                ...tile(440, 120, 5),
                'blind': true,
                edge: edge == 'rim'
                    ? {'count': 3, 'dx': -1, 'confidence': 0.9}
                    : stack(0)['stack'],
              },
          ]);
          return input;
        }

        mappedStart(1, opening: frame(0));
        accepted(frame(1));
        expect(engine.evaluate(frame(2))['steps'], 2);
        final cleared = frame(3);
        final result = engine.evaluate(cleared);
        expect(result['awaitingMove'], isNot(true));
        expect(result['outOfSync'], isNot(true));
        expect(result['steps'], 3);
        expect(result['cleared'], 3);
        expect(result['usedItem'], isNull);
        engine.close();
        final restored = engine.evaluate(cleared);
        expect(restored['restoredItems'], isNotNull);
        expect(restored['steps'], 3);
      });
    }

    test('a false bend above a mapped side stack cannot block a 6 to 4 clear',
        () {
      // The grey edge of a neighbouring tile adds a spurious upward step
      // before the horizontal stripes. The next face is identical.
      final picks = [
        for (final (i, face) in before.indexed) tile(120 + 120 * i, 180, face)
      ];
      final anchors = [tile(120, 420, 6), tile(360, 420, 7), tile(600, 420, 8)];
      Json frame(int step, {int dx = 0, int dy = 0, int pan = 0}) {
        final count = step == 7 ? 5 : 6;
        return {
          ...shot([], step == 7 ? after : before.take(step).toList()),
          'pitch': 108,
          'cards': [
            ...picks.skip(step),
            for (final c in anchors) {...c, 'x': c['x'] + pan},
            {
              ...tile(706 + dx, 960 + dy, 1),
              'blind': true,
              'rim': {'count': count, 'dx': 1, 'confidence': 0.9},
              'stack': {
                'remaining': count + 1,
                'bolts': [],
                'path': [
                  [0, 0],
                  for (int i = 0; i < count; i++) [i, -1]
                ]
              }
            }
          ]
        };
      }

      engine.cloudMaps = {
        'date': '2026-12-29',
        'daily': {'layout': []},
        'world': {
          'mode': 'ordinary',
          'colors': [],
          'layout': [
            for (final c in [...picks, ...anchors])
              [c['x'] / 13.5, c['y'] / 13.5, false, []],
            for (var i = 0; i < 6; i++)
              [
                706 / 13.5 + i,
                960 / 13.5,
                true,
                [for (int j = 0; j < i; j++) picks.length + anchors.length + j]
              ]
          ]
        }
      };
      for (int i = 0; i <= 6; i++) {
        final r = engine.evaluate(frame(i));
        expect(r['cloudMap']['kind'], 'world');
        expect(r['steps'], i);
      }
      final saved = engine.read('round-v1.json');
      for (final bad in [
        frame(7),
        frame(7, dy: -14),
        frame(7, dx: 14, pan: 14),
      ]) {
        expect(engine.evaluate(bad)['outOfSync'], true);
        expect(engine.read('round-v1.json'), saved);
      }
      final next = frame(7, dx: 14);
      for (final restart in [false, true]) {
        if (restart) engine.close();
        final result = engine.evaluate(next);
        expect(result['outOfSync'], isNot(true));
        expect(result['steps'], 7);
        expect(result['cleared'], 3);
        expect(result['usedItem'], isNull);
        if (restart) expect(result['restoredItems'], isNotNull);
      }
    });

    test('a real vertical step on the map still wins over horizontal stripes',
        () {
      final start = mappedShot(0, []);
      final top = start['cards'][3] as Json;
      top['rim'] = {'count': 3, 'dx': 1, 'confidence': 0.9};
      top['stack'] = {
        'remaining': 4,
        'bolts': [],
        'path': [
          [0, 0],
          [0, -1],
          [1, -1],
          [2, -1]
        ]
      };
      mappedStart(0, gapY: -1, opening: start);
      waiting(mappedShot(10, [1]));
      final next = mappedShot(0, [1]);
      next['cards'][3]['y'] -= 10;
      accepted(next);
    });

    for (final (dx, dy) in [(0, -1), (0, 1), (1, 0), (-1, 0)]) {
      test('a projected bend needs a real slide ($dx, $dy), even on replay',
          () {
        final opening = mappedShot(0, []);
        final top = opening['cards'][3] as Json;
        // Both visible edges suggest the wrong first segment.
        top['stack'] = {
          'remaining': 4,
          'bolts': [],
          'path': [
            [0, 0],
            [dy, dx],
            [2 * dy, 2 * dx],
            [2 * dy + dx, 2 * dx + dy]
          ]
        };
        if (dy != 0) top['rim'] = {'count': 3, 'dx': dy, 'confidence': .9};
        mappedStart(dx, gapY: dy, opening: opening);
        Json slide(int x, int y) {
          final next = mappedShot(x, [1]);
          next['cards'][3]['y'] += y;
          return next;
        }

        final saved = engine.read('round-v1.json');
        waiting(slide(0, 0));
        waiting(slide(10 * dy, 10 * dx));
        waiting(slide(-10 * dx, -10 * dy));
        waiting(slide(10, 10));
        expect(engine.read('round-v1.json'), saved);
        final next = slide(10 * dx, 10 * dy);
        accepted(next);
        engine.close();
        expect(engine.evaluate(next)['restoredItems'], isNotNull);
      });
    }

    test('the projected direction follows successive bends through a clear',
        () {
      const path = [(0, 0), (0, -1), (-1, -1), (-1, -2)];
      final anchors = [tile(120, 120, 3), tile(280, 120, 4), tile(440, 120, 5)];
      Json frame(int stage) {
        final (x, y) = path[stage];
        return {
          ...shot([], List.filled(stage % 3, 1)),
          'pitch': 80,
          'cards': [
            ...anchors,
            stack(x * 10, dy: y * 10, x: 440, y: 520, depth: 5 - stage),
          ]
        };
      }

      engine.cloudMaps = {
        'date': '2026-12-25',
        'daily': {'layout': []},
        'world': {
          'mode': 'ordinary',
          'colors': [],
          'layout': [
            for (final c in anchors) [c['x'] / 10, c['y'] / 10, false, []],
            for (final (i, (x, y)) in path.indexed)
              [
                44 + x,
                52 + y,
                true,
                [for (int j = 0; j < i; j++) 3 + j]
              ],
            [
              12,
              12,
              false,
              [0]
            ],
            [
              28,
              12,
              false,
              [1]
            ]
          ]
        }
      };
      for (int i = 0; i < path.length; i++) {
        final r = engine.evaluate(frame(i));
        expect(r['steps'], i);
        expect(r['outOfSync'], isNot(true));
        expect(r['cleared'], i == 3 ? 3 : 0);
      }
      engine.close();
      final replay = engine.evaluate(frame(3));
      expect(replay['restoredItems'], isNotNull);
      expect(replay['steps'], 3);
    });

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
    for (final gap in [1, 2]) {
      test('corrected depth still requires the mapped layer (gap=$gap)', () {
        mappedStart(gap, measured: true);
        final quiet = mappedShot(0, [], measured: true);
        final cards = quiet['cards'] as List;
        cards[3]['stack'] = stack(0, depth: 7)['stack'];
        cards.insert(0, cards.removeAt(3));
        final idle = engine.evaluate(quiet);
        expect(idle['outOfSync'], isNot(true));
        expect(idle['steps'], 0);
        final next = mappedShot(7, [1], measured: true);
        if (gap == 2) {
          waiting(next);
          return;
        }
        accepted(next);
        engine.close();
        final restored = engine.evaluate(next);
        expect(restored['steps'], 1);
        expect(restored['restoredItems'], isNotNull);
        expect(restored['cloudMap']?['kind'], 'daily');
      });
    }
    test('cloud slots stay anchored through idle jitter and a real slide', () {
      mappedStart(1, measured: true);
      final quiet = engine.evaluate(mappedShot(5, [], measured: true));
      expect(quiet['outOfSync'], isNot(true));
      expect(quiet['steps'], 0);
      expect(quiet['cloudMap']?['kind'], 'daily');
      waiting(mappedShot(5, [1], measured: true));
      accepted(mappedShot(10, [1], measured: true));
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
