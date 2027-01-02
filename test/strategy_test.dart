import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:tile_snapshot/policy_runtime.dart';
import 'package:tile_snapshot/session.dart';
import 'package:tile_snapshot/round.dart';

typedef Json = Map<String, dynamic>;
Json card(int x, int y, int face,
        {List<int> under = const [], int depth = 0}) =>
    {
      'x': x,
      'y': y,
      'face': face,
      'parents': under,
      'blind': depth > 0,
      'marked': false,
      'reserve': false,
      if (depth > 0)
        'stack': {
          'remaining': depth,
          'bolts': [],
          'path': [
            for (int i = 0; i < depth; i++) [0, -i]
          ]
        },
    };
Json view(List<Json> cards, List<int> tray, {Set<String>? available}) => {
      'cards': cards,
      'tray': tray,
      'pitch': 90,
      'rules': 'auto',
      'spent': [],
      'items': {
        for (final key in items.keys) key: available?.contains(key) ?? true
      },
      'undoFace': null,
      'pendingShuffle': false,
    };

void main() {
  final skip = Platform.environment['TILE_LIBRARY'] == null
      ? 'Provide the compiled native library in TILE_LIBRARY.'
      : false;
  final sources = {
    for (final f in Directory('policy').listSync().whereType<File>())
      f.uri.pathSegments.last: f.readAsStringSync()
  };
  PolicyRuntime create([Directory? dir]) {
    final runtime = PolicyRuntime(sources, dir);
    addTearDown(runtime.close);
    return runtime;
  }

  test(
      'skip only a trailing displaced duplicate without changing the saved bank',
      () {
    final engine = create();
    const cream = [245, 255, 205];
    final icon = [
      for (int y = 0; y < 16; y++)
        for (int x = 0; x < 16; x++)
          ...(x >= 3 && x <= 12 && y >= 3 && y <= 12 && y != 4 && y != 8
              ? [25, 30, 52]
              : cream)
    ];
    final clipped = [
      for (int x = 0; x < 16; x++) ...[130, 140, 90],
      ...icon.skip(96),
      ...icon.take(48)
    ];
    final other = [
      for (int y = 0; y < 16; y++)
        for (int x = 0; x < 16; x++)
          ...(x == 7 || x == 8 ? [20, 30, 45] : cream)
    ];
    void loads(List<int> data, List<int> expected) {
      final text = jsonEncode({'version': 1, 'pixels': base64Encode(data)});
      engine.save('patterns-v1.json', text);
      expect(Play(engine).bank, orderedEquals(expected));
      expect(engine.read('patterns-v1.json'), text);
    }

    loads([...icon, ...clipped], icon);
    loads([...icon, ...other], [...icon, ...other]);
    final middle = [...icon, ...clipped, ...other];
    loads(middle, middle);
    final darkEdge = [...icon, ...clipped.take(48), ...other.skip(48)];
    loads(darkEdge, darkEdge);
  }, skip: skip);

  final exposed = [
    card(360, 450, 2),
    card(360, 540, 1),
    card(585, 540, 1),
    card(720, 540, 1),
    card(360, 630, 3),
    card(225, 810, 2),
    card(585, 810, 3),
    card(720, 810, 4)
  ];
  final covered = [
    card(315, 495, 5, under: [0, 1]),
    card(405, 495, 6, under: [0, 1]),
    card(315, 585, 7, under: [1, 4]),
    card(405, 585, 8, under: [1, 4])
  ];
  final tutorial = [
    for (final y in [609, 786, 929])
      for (final x in [317, 450, 582]) card(x, y, (x + y) % 5 + 1)
  ];
  Board scan(List<Json> cards, {List<int> hand = const []}) => Board({
        'w': 900,
        'h': 1681,
        'pitch': 90,
        'trayY': 1315,
        'hand': hand,
        'error': '',
        'order': <int>[],
        // Distinct RGB samples so subsequent scans exercise the native matcher.
        'patterns': [
          for (int i = 0; i < 8; i++)
            ([
                  for (int bit in [1, 2, 4]) (i & bit) == 0 ? '18' : 'd8'
                ].join() *
                256)
        ].join(),
        'cards': [
          for (final c in cards)
            if ((c['parents'] as List).isEmpty)
              [c['x'], c['y'], 90, c['face'], 0]
        ],
        'observed': cards,
      });
  test('tall phone tutorial stays separate from the next full board', () {
    final play = Play(create());
    final grid = [
      for (final y in [660, 875, 1051])
        for (final x in [287, 450, 612]) card(x, y, (x + y) % 3 + 1)
    ];
    Board tall(List<Json> group) => Board({
          'w': 900,
          'h': 2000,
          'pitch': 107,
          'trayY': 1631,
          'hand': <int>[],
          'error': '',
          'order': <int>[],
          'patterns': '',
          'cards': [
            for (final c in group) [c['x'], c['y'], 107, c['face'], 0]
          ],
          'observed': group,
        });
    expect(play.analyze(tall(grid), {})['intro'], true);
    expect(play.analyze(tall(grid.take(2).toList()), {})['intro'], true);
    expect(play.bank, isEmpty);
    expect(tall([card(150, 660, 1), ...grid.skip(1)]).introductory(), false);
    expect(
        play.analyze(scan([...exposed, ...covered]), {})['intro'], isNot(true));
  }, skip: skip);
  test('intro is ignored through the last pick and never creates a checkpoint',
      () {
    final engine = create();
    final play = Play(engine);
    for (final group in [
      tutorial,
      tutorial.skip(4).toList(),
      tutorial.sublist(8)
    ]) {
      final board = scan(group);
      final result = play.analyze(board, {});
      expect(result['intro'], true);
      expect(play.previous, isNull);
      expect(play.verifiedSteps, 0);
      expect(play.bank, isEmpty);
      expect(engine.exists('round-v1.json'), false);
      expect(engine.exists('patterns-v1.json'), false);
    }
    final next = play.analyze(scan([...exposed, ...covered]), {});
    expect(next['index'], 1);
    expect(next.containsKey('sequence'), isFalse);
    expect(
        jsonDecode(engine.read('round-v1.json'))['events']
            .last
            .containsKey('batch'),
        isFalse);
    expect(next['verifiedSteps'], 0);
    expect(next['learning'], true);
    expect(engine.exists('round-v1.json'), true);
    expect(
        scan([for (int i = 0; i < 9; i++) card(150 + 90 * i, 720, 1)])
            .introductory(),
        false);
  }, skip: skip);
  // Tray-relative geometry of the two upper pairs and lower triple.
  final pairs = [
    card(270, 609, 1),
    card(360, 609, 2),
    card(540, 609, 3),
    card(630, 609, 3),
    card(360, 845, 2),
    card(450, 845, 2),
    card(540, 845, 2)
  ];
  final dense = [
    for (int i = 0; i < 24; i++)
      card(120 + 105 * (i % 7), 370 + 110 * (i ~/ 7), 1 + i ~/ 3)
  ];
  test(
      'a different tutorial after step five waits without touching the checkpoint',
      () {
    final engine = create();
    final play = Play(engine);
    for (int n = 0; n <= 5; ++n) {
      final r = play.analyze(
          scan(dense.sublist(n), hand: List.filled(n % 3, n < 3 ? 1 : 2)), {});
      expect(r['verifiedSteps'], n);
    }
    final checkpoint = engine.read('round-v1.json');
    final bank = play.bank;
    for (final b in [
      scan(pairs),
      scan(pairs.sublist(1), hand: [1]),
      scan([card(270, 564, 3), card(270, 654, 2)], hand: [2, 2])
    ]) {
      final r = play.analyze(b, {});
      expect(r['intro'], true);
      expect(r['outOfSync'], isNot(true));
      expect(engine.read('round-v1.json'), checkpoint);
      expect(play.bank, same(bank));
    }
    final next = play.analyze(scan(dense), {});
    expect(next['verifiedSteps'], 0);
    expect(next['learning'], true);
    expect(next['outOfSync'], isNot(true));
  }, skip: skip);

  test('endgame, occupied tray and blind stacks are not fresh tutorials', () {
    expect(scan(pairs, hand: [1]).introductory(), false);
    expect(scan([card(270, 609, 1, depth: 4), ...pairs.skip(1)]).introductory(),
        false);
    final play = Play(create());
    play.analyze(scan([...pairs, card(120, 400, 1)]), {});
    expect(play.analyze(scan(pairs), {})['intro'], isNot(true));
    expect(play.waitingForSecond, false);
  }, skip: skip);

  test('a return first tries to resume even when a triple empties the tray',
      () {
    final play = Play(create());
    play.analyze(scan(dense), {});
    for (int i = 1; i <= 3; ++i) {
      final b = scan(dense.sublist(i), hand: List.filled(i % 3, 1));
      final r = play.analyze(b, {'returned': true});
      expect(r['verifiedSteps'], i);
      expect(r['newOpening'], isNot(true));
      expect(play.analyze(b, {'returned': true})['verifiedSteps'], i);
    }
    expect(play.analyze(scan(pairs), {})['intro'], true);
    expect(
        play.analyze(
            scan(dense.sublist(3)), {'returned': true})['verifiedSteps'],
        3);
  }, skip: skip);

  test('a new deal with the same number of sites needs a scene boundary', () {
    final play = Play(create());
    final other = [
      for (final c in dense) {...c, 'face': (c['face'] as int) % 8 + 1}
    ];
    play.analyze(scan(dense), {
      'items': {'revive': false}
    });
    expect(play.analyze(scan(other), {})['newOpening'], isNot(true));
    final r = play.analyze(scan(other), {'returned': true});
    expect(r['newOpening'], true);
    expect(r['verifiedSteps'], 0);
    expect(r['outOfSync'], isNot(true));
    expect((r['inventory'] as Map).values, everyElement(true));
  }, skip: skip);
  test('a mostly depleted board after a pause cannot prove a new opening', () {
    final play = Play(create());
    play.analyze(scan(dense), {});
    play.analyze(scan(dense.sublist(1), hand: [1]), {});
    final smaller = [
      for (int i = 0; i < 12; i++)
        card(180 + 110 * (i % 6), 885 + 110 * (i ~/ 6), 1 + i ~/ 3),
    ];
    final retry = play.analyze(scan(smaller), {'returned': true});
    expect(retry['newOpening'], isNot(true));
    expect(retry['outOfSync'], true);
    expect(play.verifiedSteps, 1);
    final recovered = play.analyze(scan(dense.sublist(1), hand: [1]), {});
    expect(recovered['verifiedSteps'], 1);
    expect(recovered['outOfSync'], isNot(true));
  }, skip: skip);
  test('a partially covered opening can gain rows without losing inventory',
      () {
    final play = Play(create());
    play.analyze(scan(dense.skip(5).toList()), {
      'items': {'revive': false}
    });
    final result = play.analyze(scan(dense), {});
    expect(result['outOfSync'], isNot(true));
    expect(result['newOpening'], isNot(true));
    expect(result['verifiedSteps'], 0);
    expect(result['index'], isNotNull);
    expect(result['inventory']['revive'], false);
    final next = play.analyze(scan(dense.skip(1).toList(), hand: [1]), {});
    expect(next['verifiedSteps'], 1);
  }, skip: skip);

  test('an untouched small opening does not block a new 32-tile board', () {
    final engine = create();
    final small = engine.evaluate(view(tutorial, []));
    expect(small['steps'], 0);
    final next = engine.evaluate(view([
      for (int i = 0; i < 32; i++)
        card(116 + 95 * (i % 8), 410 + 110 * (i ~/ 8), 1 + i ~/ 3)
    ], []));
    expect(next['outOfSync'], isNot(true));
    expect(next['index'], isNotNull);
    expect(next['newOpening'], true);
    expect(next['known'], 32);
    expect(next['steps'], 0);
  }, skip: skip);
  test('a triple emptying the tray keeps the current progress', () {
    final engine = create();
    final cards = [
      for (int i = 0; i < 12; i++)
        card(233 + 135 * (i % 4), 505 + 135 * (i ~/ 4), 1 + i ~/ 3)
    ];
    for (int i = 0; i <= 3; i++) {
      final result =
          engine.evaluate(view(cards.sublist(i), List<int>.filled(i % 3, 1)));
      expect(result['steps'], i);
      expect(result['newOpening'], isNot(true));
    }
  }, skip: skip);
  test('unoffered groups account for triples without inventing skipped frames',
      () {
    final cards = [
      for (int i = 0; i < 12; i++)
        card(180 + 135 * (i % 4), 495 + 135 * (i ~/ 4), 1 + i ~/ 3)
    ];
    final engine = create();
    engine.evaluate({...view(cards, []), 'batch': false});
    final next = {
      ...view(cards.skip(5).toList(), [2, 2]),
      'batch': false
    };
    final result = engine.evaluate(next);
    expect(result['recovered'], 5);
    expect(result['steps'], 5);
    expect(result['cleared'], 3);
    expect(result['learning'], true);
    expect(engine.evaluate(next)['steps'], 5);
    expect(engine.evaluate(next)['recovered'], 0);
    final saved = jsonDecode(engine.read('round-v1.json'));
    expect(saved['events'], hasLength(2));
    engine.close();
    final restored = engine.evaluate(next);
    expect(restored['steps'], 5);
    expect(restored['restoredItems'], isNotNull);
    final third = engine.evaluate(view(cards.skip(6).toList(), []));
    expect(third['steps'], 6);
    expect(third['cleared'], 6);
  }, skip: skip);
  test('a closed session can verify a new group without an offered sequence',
      () {
    final engine = create();
    engine.evaluate({...view(exposed, []), 'batch': false});
    engine.close();
    final resumed = engine.evaluate(view(exposed.skip(2).toList(), [1, 2]));
    expect(resumed['steps'], 2);
    expect(resumed['restoredItems'], isNotNull);
  }, skip: skip);
  test('impossible gaps keep the checkpoint and can be retried', () {
    final engine = create();
    final cards = [
      for (int i = 0; i < 12; i++)
        card(180 + 135 * (i % 4), 495 + 135 * (i ~/ 4), 1 + i ~/ 3)
    ];
    final after = cards.skip(3).toList();
    engine.evaluate({...view(cards, []), 'batch': false});
    final before = engine.read('round-v1.json');
    for (final shot in [
      view(after, [3]), // tray mismatch
      view([...after, card(50, 1150, 1)], []), // unrelated reveal
      {
        ...view(after, []),
        'spent': ['shuffle']
      },
      {...view(after, []), 'rules': 'gold'},
      {...view(after, []), 'rules': 'color'},
      view([
        {...after.first, 'marked': true},
        ...after.skip(1)
      ], []),
      view([
        {...after.first, 'gold': 2},
        ...after.skip(1)
      ], []),
      view([
        {...after.first, 'face': 8},
        ...after.skip(1)
      ], []),
    ]) {
      final result = engine.evaluate(shot);
      expect(result['outOfSync'], true);
      expect(result['steps'], 0);
      expect(engine.read('round-v1.json'), before);
    }
    expect(engine.evaluate(view(after, []))['steps'], 3);
  }, skip: skip);
  test('a full tray before the triple cannot be skipped', () {
    final engine = create();
    final cards = [
      for (int i = 0; i < 9; i++)
        card(180 + 135 * (i % 4), 495 + 135 * (i ~/ 4), 1 + i ~/ 3)
    ];
    final tray = [4, 5, 6, 7, 8, 9];
    engine.evaluate(view(cards, tray));
    expect(
        engine.evaluate(view(cards.skip(3).toList(), tray))['outOfSync'], true);
  }, skip: skip);
  Json colorFrame(int turn, {int shift = 0, bool undo = true}) {
    final cards = [
      for (var i = turn; i < 36; i++)
        {
          ...card(135 + i % 6 * 90 + shift, 360 + i ~/ 6 * 90, 1 + i ~/ 3),
          if (i == 34) 'marked': true,
        },
    ];
    final frame = view(cards, List.filled(turn % 3, 1 + turn ~/ 3));
    frame['items']['undo'] = undo;
    frame['colorFaces'] = [12];
    return frame;
  }

  test('restoring a long color game preserves scores, undo and the next pick',
      () {
    final live = create(), resumed = create();
    for (var i = 0; i <= 24; i++) {
      final turn = i < 5 ? i : i - 2;
      final frame = colorFrame(turn, undo: i < 5);
      if (i == 5) frame['spent'] = ['undo'];
      final r = live.evaluate(frame);
      expect(resumed.evaluate(frame), r);
      expect(r['steps'], turn);
      expect(r['outOfSync'], isNot(true));
    }
    resumed.close();
    final restored = resumed.evaluate(colorFrame(22, undo: false));
    expect(restored.remove('restoredItems')['undo'], false);
    expect(restored, live.evaluate(colorFrame(22, undo: false)));
    for (final turn in [23, 24, 25]) {
      final frame = colorFrame(turn, undo: false);
      expect(resumed.evaluate(frame), live.evaluate(frame));
    }
    expect(resumed.read('round-v1.json'), live.read('round-v1.json'));
  }, skip: skip);

  test('a repeated search never masks inventory or tray changes', () {
    final engine = PolicyRuntime({
      ...sources,
      'original_beam.mjs': sources['supply_beam.mjs']!,
      'supply_beam.mjs': r'''
import {beamSearch as search} from './original_beam.mjs';
export {supplyOdds} from './original_beam.mjs';
globalThis.searches=0;
export function beamSearch(...args){globalThis.searches++;return search(...args);}
''',
      'entry.mjs': '''${sources['entry.mjs']}
const evaluate=globalThis.advise;
globalThis.advise=msg=>{
    const result=JSON.parse(evaluate(msg));
    return JSON.stringify({...result,searches:globalThis.searches});
};
'''
    }, null);
    addTearDown(engine.close);
    final first = engine.evaluate(colorFrame(0));
    final same = engine.evaluate(colorFrame(0, shift: 1));
    expect(first['searches'], greaterThan(0));
    expect(same['searches'], first['searches']);
    expect(same['scores'], first['scores']);
    final changed = engine.evaluate(colorFrame(0, shift: 1, undo: false));
    expect(changed['searches'], greaterThan(same['searches']));
    final next = engine.evaluate(colorFrame(1, undo: false));
    expect(next['searches'], greaterThan(changed['searches']));
    expect(next['steps'], 1);
  }, skip: skip);

  test('two verified steps, checkpoint and resume with the same face IDs', () {
    final dir = Directory.systemTemp.createTempSync('tile-policy-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final engine = create(dir);
    final start = engine.evaluate(view([...exposed, ...covered], []));
    expect(start['index'], 1);
    expect(start.containsKey('sequence'), isFalse);
    final after = view([
      card(315, 495, 5),
      card(405, 495, 6),
      ...exposed.skip(2),
      card(315, 585, 7, under: [4]),
      card(405, 585, 8, under: [4])
    ], [
      1,
      2
    ]);
    final confirmed = engine.evaluate(after);
    expect(confirmed['steps'], 2);
    expect(confirmed['recovered'], 2);
    expect(engine.warning, isNull);
    engine.close();
    final resumed = create(dir).evaluate(after);
    expect(resumed['steps'], 2);
    expect(resumed['index'], confirmed['index']);
    expect(resumed['restoredItems'], isNotNull);
  }, skip: skip);
  test('restore a move covering revival only with matching tray and board', () {
    final engine = create();
    final cards = [
      for (int i = 0; i < 15; i++)
        card(180 + 135 * (i % 5), 500 + 135 * (i ~/ 5), i + 1)
    ];
    List<Json> row(int first, int y) => [
          for (int i = 0; i < 3; i++)
            {...card(328 + 98 * i, y, first + i), 'reserve': true}
        ];
    for (int n = 0; n <= 6; n++) {
      engine.evaluate(
          view(cards.skip(n).toList(), [for (int i = 1; i <= n; i++) i]));
    }
    final board = cards.skip(7).toList();
    final revived = engine.evaluate({
      ...view([...board, ...row(1, 1212)], [4, 5, 6, 7]),
      'spent': ['revive']
    });
    expect(revived['usedItem'], 'revive');
    final checkpoint = engine.read('round-v1.json');
    final moved = [...board, ...row(4, 1203)];
    for (final bad in [
      view(moved, [8]),
      view([...board, ...row(5, 1203)], [7]),
      view(moved.sublist(1), [7]),
      view([...moved, cards.first], [7]),
      view([
        {...moved.first, 'face': 1},
        ...moved.skip(1)
      ], [
        7
      ]),
      view(moved.sublist(0, moved.length - 1), [7]),
    ]) {
      engine.close();
      expect(engine.evaluate(bad)['restoredItems'], isNull);
      expect(engine.read('round-v1.json'), checkpoint);
    }
    engine.close();
    final resumed = engine.evaluate(view(moved, [7]));
    expect(resumed['steps'], 7);
    expect(resumed['learning'], isTrue);
    expect(resumed['usedItem'], 'move_out');
    expect(resumed['restoredItems']['revive'], isFalse);
    engine.close();
    final again = engine.evaluate(view(moved, [7]));
    expect(again['steps'], 7);
    expect(again['restoredItems'],
        {'revive': false, 'move_out': false, 'undo': true, 'shuffle': true});
    final uncovered =
        view([...board, row(1, 1212).first, ...row(4, 1203).skip(1)], [7, 4]);
    expect(engine.evaluate(uncovered)['steps'], 8);
    engine.close();
    expect(engine.evaluate(uncovered)['steps'], 8);
    engine.close();
    final fresh = engine.evaluate(view(cards, []));
    expect(fresh['restoredItems'], isNull);
    expect(fresh['steps'], 0);
  }, skip: skip);

  final stackBoard = [
    for (int i = 0; i < 8; i++)
      card(180 + 135 * (i % 4), 450 + 225 * (i ~/ 4),
          [3, 2, 4, 5, 6, 7, 8, 9][i])
  ];
  Json stackTop(int shift, int taken) => {
        ...card(180 + shift - 11 * taken, 540, 12 + taken),
        'blind': true,
        'stack': {
          'remaining': 6 - taken,
          'bolts': [],
          'path': [
            for (int i = 0; i < 6 - taken; i++) [-i, 0]
          ]
        }
      };
  test('same map with a displaced blind stack still verifies board picks', () {
    final engine = create();
    for (final shift in [0, 7, -7, 11, -11, 0]) {
      for (final count in [1, 2]) {
        engine.close();
        engine.forget('round-v1.json');
        final side = stackTop(shift, 0);
        final start = engine.evaluate(view([...stackBoard, side], []));
        if (shift != 0) expect(start['prior'], greaterThan(0));
        final next = view(
            [...stackBoard.skip(count), side], [3, 2].take(count).toList());
        final result = engine.evaluate(next);
        expect(result['steps'], count, reason: 'shift $shift');
        expect(result['learning'], isTrue);
        expect(result['known'], 9);
      }
    }
    engine.close();
    engine.forget('round-v1.json');
    expect(engine.evaluate(view([...stackBoard, stackTop(30, 0)], []))['prior'],
        0);
  }, skip: skip);

  test('adjacent stacks keep independent offsets on a redeal', () {
    final engine = create();
    for (final dy in [0, 7, -7]) {
      engine.close();
      engine.forget('round-v1.json');
      final sides = [
        {...card(180, 540 + dy, 12), 'blind': true},
        {...card(279, 540 - dy, 13), 'blind': true}
      ];
      final start = engine.evaluate(view([...stackBoard, ...sides], []));
      if (dy != 0) expect(start['prior'], greaterThan(0));
      final result =
          engine.evaluate(view([...stackBoard.skip(1), ...sides], [3]));
      expect(result['steps'], 1);
      expect(result['known'], 10);
      expect(result['learning'], isTrue);
    }
  }, skip: skip);

  test('recalibration preserves actual stack movement and survives restart',
      () {
    final engine = create();
    final baseline = <int?>[];
    for (final (round, shift) in [0, 0, 6, -7, 11, -11].indexed) {
      engine.close();
      engine.forget('round-v1.json');
      for (int n = 0; n <= 2; n++) {
        final shot = view(
            [...stackBoard, stackTop(shift, n)], [12, 13].take(n).toList());
        final result = engine.evaluate(shot);
        expect(result['steps'], n, reason: 'shift $shift');
        expect(result['learning'], isTrue);
        if (round == 0) continue;
        expect(result['prior'], greaterThan(0));
        expect(result['known'], 11);
        if (shift == 0) {
          baseline.add(result['index'] as int?);
        } else {
          expect(result['index'], baseline[n]);
        }
        if (n == 2) {
          engine.close();
          final restored = engine.evaluate(shot);
          expect(restored['restoredItems'], isNotNull);
          expect(restored['steps'], 2);
          expect(restored['known'], 11);
        }
      }
    }
    expect(baseline, hasLength(3));
  }, skip: skip);
  test('restore a legacy two-pick checkpoint without offering another group',
      () {
    final engine = create();
    engine.evaluate({
      ...view([...exposed, ...covered], []),
      'batch': true
    });
    engine.close();
    final after = view([
      card(315, 495, 5),
      card(405, 495, 6),
      ...exposed.skip(2),
      card(315, 585, 7, under: [4]),
      card(405, 585, 8, under: [4])
    ], [
      1,
      2
    ]);
    final resumed = engine.evaluate(after);
    expect(resumed['restoredItems'], isNotNull);
    expect(resumed['accepted'], 2);
    expect(resumed['steps'], 2);
    expect(resumed['index'], isNotNull);
    expect(resumed.containsKey('sequence'), isFalse);
    expect(engine.evaluate(after)['steps'], 2);
  }, skip: skip);
  test('4/7 needs both blockers of the fork, the hay needs four picks', () {
    const fork = 2, hay = 7, wool = 9;
    const hand = [1, fork, 3, 3];
    Json frame(List<int> tray, List<int> blockers, {bool known = true}) {
      final cards = [
        card(767, 454, 4, depth: 6),
        card(125, 481, 5, depth: 8),
        card(499, 494, 6),
        card(446, 601, hay),
        card(231, 708, hay),
        {...card(445, 1030, 12), 'marked': true},
        for (final face in blockers) card(face == wool ? 392 : 499, 1190, face),
        if (known)
          {
            ...card(445, 1137, fork,
                under: [for (int i = 0; i < blockers.length; i++) 6 + i]),
            'marked': blockers.isEmpty,
          },
        card(446, 547, hay, under: [2, 3]),
        card(446, 655, 5, under: [3]),
        card(392, 976, 12, under: [5]),
      ];
      return view(cards, tray, available: {})..['pitch'] = 108;
    }

    for (final first in [wool, fork]) {
      final engine = create();
      final start = engine.evaluate(frame(hand, [wool, fork]));
      expect(start['index'], anyOf(6, 7));
      expect(start['risk'], isNull);
      expect((start['scores'] as List)[3], isNull);
      final other = first == wool ? fork : wool;
      final five = first == wool ? [...hand, wool] : [1, fork, fork, 3, 3];
      expect(engine.evaluate(frame(five, [other]))['index'], 6);
      final six = [1, fork, fork, 3, 3, wool];
      final finish = engine.evaluate(frame(six, []));
      expect(finish['steps'], 2);
      expect(finish['index'], 6);
      final done = engine.evaluate(frame([1, 3, 3, wool], [], known: false));
      expect(done['steps'], 3);
      expect(done['cleared'], 3);
    }

    final unseen = frame(hand, [wool, fork], known: false);
    final uncertain = create().evaluate(unseen);
    expect(uncertain['index'], isNotNull);
    expect(uncertain['scoreMode'], 'probe');
    expect(uncertain['risk'], contains('试探'));
    expect((uncertain['scores'] as List).whereType<num>(), hasLength(1));
    expect((uncertain['scores'] as List)[uncertain['index']], isNotNull);

    final miss = frame([1, fork, fork, 3, 3, wool], []);
    miss['cards'][6]['face'] = 8;
    expect(create().evaluate(miss)['index'], isNull);
  }, skip: skip);
  test(
      '5/7, two pairs, two piles and a covered route depend on item availability',
      () {
    final faces = [
      card(278, 482, 12),
      card(368, 482, 2),
      card(548, 482, 3),
      card(278, 572, 2),
      card(548, 572, 8),
      card(503, 713, 6),
      card(733, 792, 7, depth: 4),
      card(182, 826, 13, depth: 7),
      card(458, 893, 6),
      card(323, 527, 12, under: [0, 1, 3]),
      card(459, 755, 8, under: [5]),
      card(414, 709, 11, under: [10]),
    ];
    Json run(Set<String>? usable, [List<int> extra = const []]) => create()
        .evaluate(view(faces, [4, 4, 11, 11, 12, ...extra], available: usable)
          ..['pitch'] = 91);
    final revive = run(null);
    expect(revive['index'], 5);
    expect(revive['scoreMode'], 'revive');
    expect(run({'revive'})['index'], 5);
    expect(run({'move_out'})['item'], 'move_out');
    final noItems = run({});
    expect(noItems['index'], isNull);
    expect(noItems['risk'], isNotEmpty);
    expect(run({'revive'}, [1, 2])['item'], 'revive');
  }, skip: skip);
  test(
      'automatic rule selection considers marked and lightning tiles on the opening',
      () {
    for (final mode in ['color', 'gold']) {
      final obs = view([
        {
          ...exposed.first,
          if (mode == 'color') 'marked': true,
          if (mode == 'gold') ...{'face': 17, 'gold': 3}
        },
        ...exposed.skip(1),
        ...covered
      ], []);
      obs['colorFaces'] = [1, 2, 3, 4, 5, 6, 7, 8];
      expect(create().evaluate(obs)['profile'], mode);
    }
  }, skip: skip);

  test('ordinary and legacy settings give a single recommendation', () {
    final first = view([...exposed, ...covered], []);
    final auto = create().evaluate(first);
    expect(auto['profile'], 'ordinary');
    expect(auto['detected'], isNull);
    expect(auto['index'], 1);
    expect(auto.containsKey('sequence'), isFalse);
    for (final mode in ['ordinary', 'world', 'auto']) {
      final result =
          create().evaluate({...first, 'rules': mode, 'batch': true});
      for (final key in ['profile', 'index', 'scores', 'sequence']) {
        expect(result[key], auto[key]);
      }
      expect(result['stacks'], isA<List>());
    }
  }, skip: skip);

  test('auto latches a late special until a new round, including after restore',
      () {
    for (final mode in ['gold', 'color']) {
      final engine = create();
      final base = view(exposed, []);
      expect(engine.evaluate(base)['profile'], 'ordinary');
      final reveal = view([
        ...exposed.skip(1),
        {
          ...card(315, 405, mode == 'gold' ? 17 : 6),
          if (mode == 'gold') 'gold': 4,
          if (mode == 'color') 'marked': true
        },
      ], [
        2
      ]);
      final next = engine.evaluate(reveal);
      expect(next['steps'], 1);
      expect(next['profile'], mode);
      expect(next['detected'], mode);
      final after =
          view(exposed.skip(1).toList(), [2, mode == 'gold' ? 17 : 6]);
      final latched = engine.evaluate(after);
      expect(latched['steps'], 2);
      expect(latched['profile'], mode);
      engine.close();
      final restored = engine.evaluate(after);
      expect(restored['restoredItems'], isNotNull);
      expect(restored['profile'], mode);
      expect(engine.evaluate({...after, 'rules': 'ordinary'})['profile'],
          'ordinary');
      expect(engine.evaluate(after)['profile'], mode);
      engine.close();
      engine.forget('round-v1.json');
      expect(engine.evaluate(base)['profile'], 'ordinary');
    }
  }, skip: skip);

  test('a validated lightning edge is enough and survives a missing stripe',
      () {
    final engine = create();
    Json stack(List<int> bolts) {
      final first = card(360, 450, 2, depth: 4);
      first['stack']['bolts'] = bolts;
      return view([first, ...exposed.skip(1)], []);
    }

    expect(engine.evaluate(stack([1, 5]))['profile'], 'ordinary');
    final detected = engine.evaluate(stack([3]));
    expect(detected['profile'], 'gold');
    expect(detected['visibleStacks'].single['bolt'], 3);
    expect(detected['sequence'], isNull);
    expect(engine.evaluate(stack([]))['profile'], 'gold');
    expect(create().evaluate(view(exposed, [17]))['profile'], 'gold');
  }, skip: skip);

  test('a shaded bolt informs the rules without becoming a pick or timer', () {
    final engine = create();
    final cards = [
      ...exposed,
      {
        ...card(315, 495, 17, under: [0, 1]),
        'gold': 0
      }
    ];
    final result = engine.evaluate(view(cards, []));
    expect(result['profile'], 'gold');
    expect(result['collected'], 0);
    expect(result['sequence'], isNull);
    expect(result['index'], inInclusiveRange(0, exposed.length - 1));
    expect(result['scores'].last, isNull);
    expect(engine.evaluate(view(cards, []))['steps'], 0);
  }, skip: skip);

  test('a hidden lightning observation bypasses the personal icon bank', () {
    final play = Play(create());
    final shot = scan([
      ...exposed,
      {
        ...card(315, 495, 0, under: [0, 1]),
        'gold': 0
      }
    ]);
    final result = play.analyze(shot, {});
    expect(result['profile'], 'gold');
    expect(result['patterns'], 4);
    expect(play.previous!['cards'].last['face'], 17);
    expect(play.previous!['cards'].last['parents'], [0, 1]);
  }, skip: skip);

  test('ordinary template compares escapes without seeing the hidden deal', () {
    final runtime = PolicyRuntime({
      ...sources,
      'entry.mjs': r'''
import {prepareShape} from './gold_open_play.mjs';
import {protect} from './tray_routes.mjs';
import {forecastExit} from './tray_forecast.mjs';
globalThis.advise=message=>{
    const {tray,faces,parents,preferred=null,items={},lastUndo=null,partial=false}=JSON.parse(message);
    const sequence=parents.map((_,i)=>[i+1,0,1]);
    const memory={shape:prepareShape({sequence,blockers:parents}),partial,
        live:new Uint8Array(parents.length).fill(1),slots:new Map(sequence.map(([id],i)=>[id,i]))};
    const cards=faces.map((face,i)=>({id:i+1,face,ready:true,parents:[]}));
    const view={cards,tray,items,lastUndo,active:parents.length+tray.length};
    const result=protect(view,memory,preferred,[]);
    forecastExit(view,memory,result);
    return JSON.stringify(result);
};
'''
    }, null);
    addTearDown(runtime.close);
    // All four symbols occur three times. Enumerating the 60 distinct
    // hidden orders gives 56, 60 and 56 wins for the three possible starts.
    final four = {
      'tray': [1, 2, 3, 4],
      'faces': [4, 2, 1],
      'parents': [
        [],
        [],
        [],
        [2],
        [1],
        [1],
        [0],
        [3]
      ],
      'preferred': 1
    };
    expect(runtime.evaluate(four)['action'], 2);
    expect(runtime.evaluate({...four, 'lastUndo': 2})['action'], 1);
    expect(runtime.evaluate({...four, 'preferred': 2})['changed'], isNull);

    // The first pick opens two tiles. Of the 24 hidden orders, 20 allow
    // clearing the tray that way, versus 12 or zero for the other picks.
    final five = {
      'tray': [1, 1, 2, 3, 4],
      'faces': [2, 3, 4],
      'parents': [
        [],
        [],
        [],
        [0],
        [0],
        [1],
        [1, 2]
      ]
    };
    final attempt = runtime.evaluate(five);
    expect(attempt['action'], 1);
    expect(attempt['risk'], contains('试探'));
    expect(runtime.evaluate({...five, 'lastUndo': 1})['action'], 2);
    expect(runtime.evaluate({...five, 'partial': true})['action'], isNull);
    expect(
        runtime.evaluate({
          ...five,
          'items': {'shuffle': 1}
        })['action'],
        isNull);
    expect(
        runtime.evaluate({
          ...five,
          'preferred': 2,
          'faces': [2, 1, 4]
        })['action'],
        2);
    expect(
        runtime.evaluate({
          ...five,
          'tray': [1, 1, 2, 2, 3, 4],
          'faces': [3, 4, 4],
          'parents': [
            [],
            [],
            [],
            [0],
            [0],
            [1]
          ]
        })['action'],
        isNull);
  }, skip: skip);

  test('ranked alternatives obey the same seventh-slot rule as the best pick',
      () {
    final runtime = PolicyRuntime({
      ...sources,
      'entry.mjs': r'''
import {ScreenSession} from './screen_session.mjs';
globalThis.advise=message=>{
    const {tray,revive,collected}=JSON.parse(message);
    const s=new ScreenSession({},80,{items:{revive},maxFace:17});
    const cards=[11,2,7,17,17,17].map((face,i)=>({
        face,x:80*i,y:200,parents:[],reserve:i===5,gold:i===4?0:2
    }));
    // A search can score a losing move even if the chosen move is safe.
    s.policy={decide(v,report){
        v.collected=collected;
        report([10,8,-40,6,5,4],'beam');
        return v.cards[0].id;
    }};
    const scores=[];
    const index=s.decide({cards,tray},scores,[1,0,2,3,4,5]);
    return JSON.stringify({index,scores});
};
'''
    }, null);
    addTearDown(runtime.close);
    List scores({bool revive = false, int collected = 0, int count = 6}) {
      final r = runtime.evaluate({
        'tray': [2, 2, 11, 11, 10, 12].take(count).toList(),
        'revive': revive,
        'collected': collected,
      });
      expect(r['index'], 0);
      return r['scores'];
    }

    expect(scores(), [8, 10, null, null, null, null]);
    expect(scores(collected: 9), [8, 10, null, 6, null, null]);
    expect(scores(collected: 10), [8, 10, null, null, null, null]);
    expect(scores(revive: true), [8, 10, -40, 6, 5, 4]);
    expect(scores(count: 5), [8, 10, -40, 6, 5, 4]);
  }, skip: skip);

  test('a probe must allow a triple even with the best possible hidden deal',
      () {
    final runtime = PolicyRuntime({
      ...sources,
      'entry.mjs': r'''
import {PlayHint} from './screen_strategy.mjs';
import {TemplateRound} from './screen_template.mjs';
const review=globalThis.templatePick;
globalThis.advise=message=>{
    const {size=18,chain,pair,buried,undo,bias,shuffle,collected=0}=JSON.parse(message);
    // Tile 5 exposes one unknown. The rest need both 6 and that unknown
    // removed, unless the unknown alone can open the next layer.
    const layout=Array.from({length:size},(_,i)=>[80*i,80,false,
        i<6?[]:i===6?[4]:chain?[6]:[5,6]]);
    const round=new TemplateRound(layout,80);
    const s=new PlayHint({pitch:80,items:{shuffle}},{round}).session;
    s.rules=collected?'gold':'ordinary';
    const tile=(face,slot)=>({face,slot,x:slot*80,y:80,blind:false,reserve:false,parents:[]});
    const cards=[1,pair?1:4,2,3,5,6].map(tile),tray=[];
    while(tray.length<4){
        s.observe({cards,tray});
        s.commit({index:0,value:cards[0]});
        tray.push(cards.shift().face);
    }
    if(buried)cards.push({...tile(1,7),parents:[1]});
    // Force the review to prefer 6, even when only 5 can save the tray.
    globalThis.templatePick=bias?()=>5:review;
    if(undo)s.lastUndo=5;
    s.collected=collected;
    const scores=[];
    const index=s.decide({cards,tray},scores);
    return JSON.stringify({index,scores,mode:s.scoreMode,risk:s.check.risk,changed:s.check.changed});
};
'''
    }, null);
    addTearDown(runtime.close);
    for (final size in [18, 45]) {
      final dead = runtime.evaluate({'size': size});
      expect(dead['index'], isNull);
      expect(dead['scores'], [null, null]);
      expect(dead['mode'], isNull);
      expect(dead['risk'], contains('来不及三消'));
      final live =
          runtime.evaluate({'size': size, 'chain': true, 'bias': true});
      expect(live['index'], 0);
      expect(live['changed'], isTrue);
      expect(live['mode'], 'probe');
      expect((live['scores'] as List)[1], isNull);
    }
    final undo = runtime.evaluate({'chain': true, 'undo': true});
    expect(undo['index'], isNull);
    expect(undo['risk'], contains('撤回'));
    expect(runtime.evaluate({'shuffle': true})['risk'], isNull);
    // One reveal suffices with a pair, unless the only missing copy is
    // already accounted for below both blockers. An extra triple restores it.
    const pair = {'pair': true, 'size': 15};
    expect(runtime.evaluate(pair)['index'], 0);
    expect(runtime.evaluate({...pair, 'buried': true})['index'], isNull);
    expect(runtime.evaluate({...pair, 'buried': true, 'size': 18})['index'], 0);
    expect(runtime.evaluate({'size': 21, 'collected': 9})['index'], 0);
  }, skip: skip);

  test('a failed template probe stops before filling the seventh slot', () {
    final runtime = PolicyRuntime({
      ...sources,
      'entry.mjs': r'''
import {PlayHint} from './screen_strategy.mjs';
import {TemplateRound} from './screen_template.mjs';
globalThis.advise=message=>{
    const {rules,reveal}=JSON.parse(message);
    const parents=[[],[],[],[],[],[],[],[],[5],[5],[6],[6,7]];
    const layout=parents.map((p,i)=>[i*80,80,false,p]);
    const round=new TemplateRound(layout,80);
    const s=new PlayHint({pitch:80,items:{}},{round}).session;
    s.rules=rules;
    const tile=(face,slot)=>({face,slot,x:slot*80,y:80,blind:false,reserve:false,parents:[]});
    const cards=[1,1,2,3,4,2,3,4].map(tile),tray=[];
    while(tray.length<5){
        s.observe({cards,tray});
        s.commit({index:0,value:cards[0]});
        tray.push(cards.shift().face);
    }
    const scores=[];
    const index=s.decide({cards,tray},scores);
    const result={index,scores,risk:s.check.risk};
    if(index!=null){
        s.confirm();
        tray.splice(3,0,cards.splice(index,1)[0].face);
        cards.push(tile(reveal[0],8),tile(reveal[1],9));
        result.next=s.decide({cards,tray},[]);
    }
    return JSON.stringify(result);
};
'''
    }, null);
    addTearDown(runtime.close);
    Json run(String rules, List<int> reveal) =>
        runtime.evaluate({'rules': rules, 'reveal': reveal});
    final miss = run('ordinary', [3, 4]);
    expect(miss['index'], 0);
    expect(miss['risk'], contains('试探'));
    expect((miss['scores'] as List).skip(1), everyElement(isNull));
    expect(miss['next'], isNull);
    expect(run('ordinary', [3, 1])['next'], 3);
    expect(run('color', [3, 1])['index'], isNull);
  }, skip: skip);

  test('surface depth uses positions and confirmed picks, independent of faces',
      () {
    final runtime = PolicyRuntime({
      ...sources,
      'entry.mjs': r'''
import {surfacePressure} from './screen_pressure.mjs';
globalThis.advise=message=>{
    const {offset,face,dug}=JSON.parse(message);
    const site=c=>offset+c.x+512*c.y;
    const cards=[{x:0,y:0,face},{x:8,y:0,face},{x:4,y:4,face},
        {blind:true,stack:{remaining:1}},{blind:true,rim:{count:10}},
        {reserve:true},{blind:true}];
    const picks=dug?[site(cards[0]),site(cards[2])]:[];
    return JSON.stringify({scores:surfacePressure(cards,site,picks)});
};
'''
    }, null);
    addTearDown(runtime.close);
    List scores(int offset, int face, bool dug) => runtime
        .evaluate({'offset': offset, 'face': face, 'dug': dug})['scores'];
    final initial = scores(65568, 1, false);
    expect(initial, scores(70000, 17, false));
    expect(initial.take(3), everyElement(inInclusiveRange(0, 48)));
    expect(initial.skip(3), [0, closeTo(11.4, 1e-6), 0, 8]);
    expect(scores(65568, 1, true), isNot(equals(initial)));
    expect(scores(65568, 1, false), initial);
  }, skip: skip);

  test('all three opening policies preserve the visible blockers and scores',
      () {
    final runtime = PolicyRuntime({
      ...sources,
      'entry.mjs': r'''
import {PlayHint} from './screen_strategy.mjs';
globalThis.advise=message=>{
    const view=JSON.parse(message);
    const s=new PlayHint(view).session;
    s.rules=view.rules;
    const index=s.decide(view,[]);
    const {v}=s.observation,m=s.base.memory;
    const first=m.pressure(v);
    const score=first[0];
    first[0]=-1;
    return JSON.stringify({estimated:s.estimateDepth,index,
        fresh:m.pressure(v)[0]===score,ready:v.cards.map(c=>c.ready)});
};
'''
    }, null);
    addTearDown(runtime.close);
    for (final mode in ['ordinary', 'color', 'gold']) {
      final result = runtime.evaluate({
        ...view([...exposed, ...covered], []),
        'rules': mode,
      });
      expect(result['estimated'], true, reason: mode);
      expect(result['fresh'], true, reason: mode);
      expect(result['index'], inInclusiveRange(0, exposed.length - 1));
      expect(result['ready'], [
        for (final _ in exposed) true,
        for (final _ in covered) false,
      ]);
    }
  }, skip: skip);

  test('a projected transfer costs one item and cannot fill the seventh slot',
      () {
    final runtime = PolicyRuntime({
      ...sources,
      'entry.mjs': r'''
import {beamSearch} from './supply_beam.mjs';
import {prepareShape} from './gold_open_play.mjs';
import {prepareWork,SupplyPolicy} from './supply_policy.mjs';
globalThis.advise=message=>{
    const {clear}=JSON.parse(message);
    const tray=clear?[1,1,2,3,4,5]:[1,2,3,4,5,6];
    const cards=[clear?1:7,8].map((face,i)=>({x:i,y:0,id:i+1,face,ready:true,parents:[]}));
    const v={cards,tray,items:{move_out:1},active:24};
    const shape=prepareWork(prepareShape({sequence:[[0,0,1],[1,0,1]],blockers:[[],[]]}));
    const opts={width:8,steps:2,cost:0,debt:0,load:0,discount:1};
    const search=options=>beamSearch(v,[[0],[1]],[40,40],options);
    let score;
    const normal=search(opts);
    search({...opts,transferCost:48,report:value=>score=value});
    const policy=new SupplyPolicy(shape,{...opts,transfer:{at:132,cost:48}});
    policy.memory.pressure=()=>[40,40];
    return JSON.stringify({score,normal,action:policy.decide(v)});
};
'''
    }, null);
    addTearDown(runtime.close);
    expect(runtime.evaluate({'clear': false}),
        {'score': 32, 'normal': -1, 'action': 'move_out'});
    expect(runtime.evaluate({'clear': true})['action'], 1);
  }, skip: skip);

  test('full layout compares exits without changing the verified tray routes',
      () {
    final runtime = PolicyRuntime({
      ...sources,
      'entry.mjs': r'''
import {compareExits} from './supply_escape.mjs';
import {prepareShape,ShapeMemory} from './gold_open_play.mjs';
import {prepareWork} from './supply_policy.mjs';
import {protect} from './tray_routes.mjs';
globalThis.advise=message=>{
    const {limit,undo,revive,shuffle,paid}=JSON.parse(message);
    const sequence=Array.from({length:23},(_,i)=>[i,0,1]);
    const blockers=sequence.map((_,i)=>i<6?[]:[i<9?i-6:i-3]);
    const memory=new ShapeMemory(prepareWork(prepareShape({sequence,blockers})));
    const cards=[6,8,8,2,7,2].map((face,x)=>({id:x+1,x,y:0,ready:true,face,parents:[]}));
    const v={tray:[1,1,2,3],active:27,cards,items:{revive,shuffle},lastUndo:undo};
    memory.sync(v);
    memory.paid=!!paid;
    const scores=[10,6,5,4,3,2];
    const result=protect(v,memory,1,scores);
    if(limit)result.routes=new Map([[1,0],[3,1]]);
    const state=()=>JSON.stringify([v,Array.from(memory.live),[...memory.slots],scores]);
    const before=state();
    compareExits(v,memory,result,scores);
    if(result.changed){
        const i=cards.findIndex(c=>c.id===result.action);
        if(result.exitScores[0]!==0 ||
           result.exitScores[i]!==Math.max(...result.exitScores.filter(Number.isFinite)))
            throw Error('inconsistent exit comparison');
    }
    return JSON.stringify({id:result.action,same:before===state()});
};
'''
    }, null);
    addTearDown(runtime.close);
    for (int i = 0; i < 2; i++) {
      expect(runtime.evaluate({}), {'id': 3, 'same': true});
    }
    for (final guard in ['limit', 'revive', 'shuffle']) {
      expect(runtime.evaluate({guard: true}), {'id': 1, 'same': true});
    }
    expect(runtime.evaluate({'undo': 3})['id'], isNot(3));
    expect(runtime.evaluate({'paid': true})['same'], true);
  }, skip: skip);

  test('matching reserve and board leaves keep their own scores', () {
    final runtime = PolicyRuntime({
      ...sources,
      'entry.mjs': r'''
import {beamSearch} from './supply_beam.mjs';
globalThis.advise=msg=>{
    const {reserve}=JSON.parse(msg);
    const cards=[false,true,true].map((stored,i)=>({id:i+1,face:1,ready:true,reserve:stored}));
    const values=Array(3);
    const index=beamSearch({tray:[1,1],cards},[[0],[1],[2]],
        [0,reserve,reserve],{width:3,steps:1,cost:0,leaf:[true,true,true],reserve,firstScores:values});
    return JSON.stringify({index,values});
};
'''
    }, null);
    addTearDown(runtime.close);
    expect(runtime.evaluate({'reserve': 0})['index'], 0);
    final ranked = runtime.evaluate({'reserve': 2.8});
    expect(ranked['index'], 1);
    final scores = ranked['values'] as List;
    expect(scores[1], greaterThan(scores[0]));
    expect(scores[2], isNull);
  });

  test('four-slot probes account for shared blockers and preserve clear routes',
      () {
    final runtime = PolicyRuntime({
      ...sources,
      'entry.mjs': r'''
import {probeAtFour} from './tray_forecast.mjs';
globalThis.advise=msg=>{
    const {undo,shuffle,route,shown,six}=JSON.parse(msg);
    const cards=[5,1,6].map((face,i)=>({id:i+1,ready:true,face}));
    if(shown)cards.push({id:4,ready:false,face:7,parents:[2,3]});
    const m={slots:new Map([[1,0],[2,1],[3,2],[4,3]]),live:[1,1,1,1],
        shape:{blockers:[[],[],[],[1,2]]}};
    const v={tray:six?[1,2,3,4,5,6]:[1,2,3,4],items:{shuffle},cards,lastUndo:undo};
    const r={action:1,checked:true};
    if(route)r.routes=new Map([[1,0]]);
    probeAtFour(v,m,r);
    return JSON.stringify({action:r.action,risk:r.risk});
};
'''
    }, null);
    addTearDown(runtime.close);
    final pick = runtime.evaluate({});
    expect(pick['action'], 2);
    expect(pick['risk'], contains('试探'));
    expect(runtime.evaluate({'undo': 2})['action'], 3);
    for (final key in ['route', 'shown', 'shuffle', 'six']) {
      expect(runtime.evaluate({key: true}), {'action': 1});
    }
  });

  test('only the last transfer gets an extra review at three slots', () {
    final runtime = PolicyRuntime({
      ...sources,
      'entry.mjs': r'''
import {PlayHint} from './screen_strategy.mjs';
import {TemplateRound} from './screen_template.mjs';
const native=globalThis.templatePick;
globalThis.advise=message=>{
    const {items,decline}=JSON.parse(message);
    const slots=Array.from({length:45},(_,i)=>[80*(i%10),0,true,
        Array.from({length:Math.floor(i/10)},(_,j)=>i%10+10*j)]);
    const tile=i=>({slot:i,x:slots[i][0],y:0,face:i===10?1:i+1,parents:[],blind:true,reserve:false});
    const cards=Array.from({length:10},(_,i)=>tile(i));
    const view={pitch:80,cards,tray:[],items};
    const s=new PlayHint(view,{round:new TemplateRound(slots,80)}).session;
    s.rules='ordinary';
    for(let i=0;i<3;i++){
        s.observe(view);
        s.commit({index:i,value:cards[i]});
        view.tray.push(cards[i].face);
        cards[i]=tile(i+10);
    }
    const calls=[];
    globalThis.templatePick=(map,data)=>{
        const state=new Int32Array(data);
        calls.push(state[59]);
        if(state[59]===0)return 3;
        if(state[6]!==3 || state[4]!==2 || state[5]!==3)throw Error('lost first choice');
        if(decline)return -1;
        const result=native(map,data);
        if(result<0 || !(state[64+result]&1024))throw Error('expected a selectable tile');
        return result;
    };
    const pick=s.decide(view,[]);
    return JSON.stringify({pick,calls});
};
'''
    }, null);
    addTearDown(runtime.close);
    const items = {'move_out': true};
    expect(runtime.evaluate({'items': items}), {
      'pick': 4,
      'calls': [0, 2],
    });
    expect(runtime.evaluate({'items': items, 'decline': true}), {
      'pick': 3,
      'calls': [0, 2],
    });
    expect(
        runtime.evaluate({
          'items': {...items, 'undo': true}
        }),
        {
          'pick': 3,
          'calls': [0],
        });
  }, skip: skip);

  test('display keeps first scores and anchors review gains to the same maximum',
      () {
    final runtime = PolicyRuntime({
      ...sources,
      'entry.mjs': r'''
import {PlayHint} from './screen_strategy.mjs';
import {TemplateRound} from './screen_template.mjs';
globalThis.advise=message=>{
    const {initial,review,choice,tray}=JSON.parse(message);
    const slots=Array.from({length:24},(_,i)=>[i%4*80,80,false,i<4?[]:[i-4]]);
    const cards=initial.map((_,slot)=>({
        x:slot*80,y:80,face:slot+1,slot,parents:[],blind:false,reserve:false
    }));
    const view={pitch:80,cards,tray,items:{revive:!tray.length,shuffle:true}};
    const hint=new PlayHint(view,{round:new TemplateRound(slots,80),update(){},verify(){}});
    const s=hint.session;
    s.rules='ordinary';
    s.base.decide=(v,_,report)=>{
        s.base.memory.sync(v);
        report(v.cards.map(c=>initial[c.id-1]),'beam');
        return 1;
    };
    let calls=0;
    globalThis.templatePick=(_,buffer,output)=>{
        const state=new Int32Array(buffer);
        if(state[59]!==0 || state[6]!==0)throw Error('wrong reference');
        const values=new Float32Array(output);
        review.forEach((v,i)=>{if(v!=null) values[i]=v;});
        calls++;
        return choice;
    };
    function run(){
        s.pending=null;
        const result=hint.advise(view),scores=[];
        const index=result.index;
        cards.forEach((card,i)=>scores[card.slot]=result.scores[i]);
        if(cards[index].slot!==choice)throw Error('display changed the move');
        return scores;
    }
    const scores=run();
    cards.reverse();
    const cached=run();
    return JSON.stringify({scores,cached,calls});
};
'''
    }, null);
    addTearDown(runtime.close);
    List check(List initial, List review, int choice,
        {List<int> tray = const []}) {
      final r = runtime.evaluate({
        'initial': initial,
        'review': review,
        'choice': choice,
        'tray': tray,
      });
      expect(r['calls'], 1);
      expect(r['cached'], r['scores']);
      return r['scores'];
    }

    expect(check([100, 25, 90, 70], [0, 1.5, null, -2], 1),
        [100, 101.5, 90, 98]);
    expect(check([-2, -4, -6, -8], [0, null, -1, null], 0),
        [-2, -4, -3, -8]);
    // A tiny gain rounds to the same label as the original pick.
    expect(check([100, 25, 90, 70], [0, .001, null, null], 1),
        [100, 100.01, 90, 70]);
    // A hard rule may select a different tile without emitting any scores.
    expect(check([3, null, 2, 1], [], 1), [3, 3.01, 2, 1]);
    expect(check([3, 1, 2, 1], [], 1), [3, 3.01, 2, 1]);
    final forced = check([null, null, null, null], [], 1);
    expect(forced[1], isA<num>());
    expect(forced.whereType<num>(), hasLength(1));
    // The only legal seventh pick is the unscored pair completion.
    expect(check([3, null, 10, 70], [], 1, tray: [2, 2, 7, 8, 9, 10]),
        forced);
  }, skip: skip);

  test('opening scores follow the native decision and survive reordered frames',
      () {
    final runtime = PolicyRuntime({
      ...sources,
      'entry.mjs': r'''
import {PlayHint} from './screen_strategy.mjs';
import {TemplateRound} from './screen_template.mjs';
const native=globalThis.templatePick;
globalThis.advise=()=>{
    const slots=[];
    for(let layer=0;layer<42;layer++)for(const y of [0,400]){
        for(let x=(layer%2)*40;x<=160;x+=80){
            const above=slots.flatMap(([u,v],j)=>v===y && Math.abs(u-x)<80?[j]:[]);
            slots.push([x,y,false,above]);
        }
    }
    const cards=[1,1,1,2,2,2].map((face,slot)=>({
        x:slots[slot][0],y:slots[slot][1],face,slot,parents:[],blind:false,reserve:false
    }));
    const view={pitch:80,cards,tray:[],items:{revive:true}};
    const s=new PlayHint(view,{round:new TemplateRound(slots,80)}).session;
    s.rules='ordinary';
    let calls=0,actual,choice;
    globalThis.templatePick=(map,state,output)=>{
        if(new Int32Array(state)[59]!==1)throw Error('expected paired opening');
        calls++;
        choice=native(map,state,output);
        if(choice!==native(map,state))throw Error('scores changed the pick');
        actual=new Float32Array(output).slice(0,6);
        return choice;
    };
    // Select an initial move different from the opening strategy's pick.
    let initial=0;
    s.base.decide=(v,_,report)=>{
        s.base.memory.sync(v);
        report(v.cards.map(c=>c.id===initial+1?9000:-9000),'beam');
        return initial+1;
    };
    function run(){
        s.pending=null;
        const scores=[];
        const index=s.decide(view,scores,cards.map(c=>c.slot));
        if(cards[index].slot!==choice)throw Error('wrong tile');
        if(scores.some((v,i)=>v!==actual[i]))throw Error('mixed score scales');
        return scores;
    }
    run();
    initial=(choice+1)%6;
    const scores=run();
    cards.reverse();
    const cached=run();
    return JSON.stringify({scores,cached,calls,choice,initial});
};
'''
    }, null);
    addTearDown(runtime.close);
    final r = runtime.evaluate({});
    expect(r['calls'], 2);
    expect(r['choice'], isNot(r['initial']));
    expect(r['cached'], r['scores']);
    final scores = (r['scores'] as List).cast<num>();
    expect(scores, hasLength(6));
    expect(scores, everyElement(lessThanOrEqualTo(scores[r['choice']])));
  }, skip: skip);

  test('matched review is independent of local symbol numbers', () {
    final runtime = PolicyRuntime({
      ...sources,
      'entry.mjs': r'''
import {PlayHint} from './screen_strategy.mjs';
import {TemplateRound} from './screen_template.mjs';
import {review} from './template_review.mjs';
const run=globalThis.templatePick;
globalThis.advise=()=>{
    const slots=Array.from({length:45},(_,i)=>[80*(i%10),0,true,
        Array.from({length:Math.floor(i/10)},(_,j)=>i%10+10*j)]);
    function choices(rename){
        const tile=(i,f)=>({slot:i,x:slots[i][0],y:0,face:rename(f),
            parents:[],blind:true,reserve:false});
        const cards=[2,1,7,8,9,10,1,3,5,8].map((f,i)=>tile(i,f));
        const view={pitch:80,cards,tray:[],items:{}};
        const s=new PlayHint(view,{round:new TemplateRound(slots,80)}).session;
        s.rules='ordinary';
        for(let i=0;i<2;i++){
            s.observe(view);
            s.commit({index:i,value:cards[i]});
            view.tray.push(cards[i].face);
            cards[i]=tile(i+10,5+i);
        }
        const {v}=s.observe(view);
        if(!s.mappedOrdinary)throw Error('template lost');
        return v.cards.map(c=>review(s,v,c.id));
    }
    let calls=0;
    globalThis.templatePick=(map,data)=>{
        const result=run(map,data);
        ++calls;
        if(result<0 || !(new Int32Array(data)[64+result]&1024))
            throw Error('not selectable '+result);
        return result;
    };
    const first=choices(x=>x);
    const second=choices(x=>1+(7*x+5)%16);
    return JSON.stringify({calls,first,second});
};
'''
    }, null);
    addTearDown(runtime.close);
    final result = runtime.evaluate({});
    expect(result['calls'], 20);
    expect(result['first'], result['second']);
    // At least one of these suggested starting moves should be improved.
    expect(result['first'], isNot(equals([11, 12, 3, 4, 5, 6, 7, 8, 9, 10])));
  }, skip: skip);

  test('matched review compares late chains on a full board over 64 slots', () {
    final runtime = PolicyRuntime({
      ...sources,
      'entry.mjs': r'''
import {PlayHint} from './screen_strategy.mjs';
import {TemplateRound} from './screen_template.mjs';
import {review} from './template_review.mjs';
const native=globalThis.templatePick;
globalThis.advise=()=>{
    const slots=Array.from({length:75},(_,i)=>[80*(i%15),80,true,
        Array.from({length:Math.floor(i/15)},(_,k)=>i%15+k*15)]);
    let calls=0;
    globalThis.templatePick=(map,data)=>{
        const a=new Int32Array(data);
        if(a[4]!==0||a[5]!==4||a[1]!==75||new Int32Array(map)[0]!==75)
            throw Error('invalid late position');
        const before=a.slice();
        const chosen=native(map,data);
        if(chosen<0||!(a[64+chosen]&1024)||!a.every((v,i)=>v===before[i]))
            throw Error('invalid choice or changed input');
        ++calls;
        return chosen;
    };
    function play(rename){
        const tile=(slot,f)=>({slot,x:slots[slot][0],y:80,blind:true,
            reserve:false,parents:[],face:rename(f)});
        const cards=[1,2,3,4,1,2,3,4,5,6,7,8,9,10,11].map((f,i)=>tile(i,f));
        const view={pitch:80,cards,tray:[],items:{}};
        const s=new PlayHint(view,{round:new TemplateRound(slots,80)}).session;
        s.rules='ordinary';
        for(let i=0;i<4;i++){
            s.observe(view);
            s.commit({index:i,value:cards[i]});
            view.tray.push(cards[i].face);
            cards[i]=tile(i+15,i+1);
        }
        const {v}=s.observe(view);
        if(!s.mappedOrdinary)throw Error('lost layout');
        return [0,1,3,6,0].map(i=>{
            const id=v.cards[i].id;
            const pick=review(s,v,id);
            if(review(s,v,id)!==pick)throw Error('unstable choice');
            return pick;
        });
    }
    const plain=play(f=>f), renamed=play(f=>1+(7*f+5)%16);
    return JSON.stringify({plain,renamed,calls});
};
'''
    }, null);
    addTearDown(runtime.close);
    final result = runtime.evaluate({});
    expect(result['calls'], 10);
    expect(result['renamed'], result['plain']);
    final picks = result['plain'] as List;
    expect(picks.first, picks.last);
  }, skip: skip);

  test('matched review remembers a covered face only until shuffle', () {
    final runtime = PolicyRuntime({
      ...sources,
      'entry.mjs': r'''
import {PlayHint} from './screen_strategy.mjs';
import {TemplateRound} from './screen_template.mjs';
import {review} from './template_review.mjs';
const native=globalThis.templatePick;
globalThis.advise=()=>{
    const slots=[];
    function add(x,blind){
        const above=slots.flatMap(([u],j)=>Math.abs(x-u)<80?[j]:[]);
        slots.push([x,80,blind,above]);
    }
    for(let i=0;i<15;i++)add(80+80*i,false);
    add(40,true);
    add(80,false);
    while(slots.length<45)add(160+80*((slots.length-17)%14),true);
    const tile=(slot,face,parents=[])=>({slot,x:slots[slot][0],y:80,
        blind:slots[slot][2],reserve:false,parents,face});
    const cards=Array.from({length:15},(_,i)=>tile(i,i+1));
    const view={cards,pitch:80,tray:[],items:{undo:1,shuffle:1}};
    const s=new PlayHint(view,{round:new TemplateRound(slots,80)}).session;
    s.rules='ordinary';
    s.observe(view);
    s.commit({index:0,value:cards[0]});
    view.tray=[1];
    cards[0]=tile(15,7);
    cards.push(tile(16,13,[0]));
    s.observe(view);
    s.commit(null,'undo');
    cards.pop();
    cards[0]=tile(0,1);
    view.tray=[];
    const seen=[];
    globalThis.templatePick=(map,data)=>{
        const word=new Int32Array(data)[64+16];
        if(word&1024)throw Error('covered tile made selectable');
        seen.push(word&31);
        const answer=native(map,data);
        if(answer===16)throw Error('clicked a memory');
        return answer;
    };
    function read(){
        const {v}=s.observe(view);
        if(!s.mappedOrdinary)throw Error('lost layout');
        review(s,v,v.cards[1].id);
    }
    read();
    s.commit(null,'shuffle');
    read();
    return JSON.stringify({seen});
};
'''
    }, null);
    addTearDown(runtime.close);
    expect(runtime.evaluate({})['seen'], [13, 0]);
  }, skip: skip);

  test('matched review keeps the reserve column after a pick and undo', () {
    final runtime = PolicyRuntime({
      ...sources,
      'entry.mjs': r'''
import {PlayHint} from './screen_strategy.mjs';
import {TemplateRound} from './screen_template.mjs';
const native=globalThis.templatePick;
globalThis.advise=message=>{
    const {offset}=JSON.parse(message);
    const layout=Array.from({length:45},(_,i)=>[80*(i%15),80,true,
        i<15?[]:i<30?[i-15]:[i-30,i-15]]);
    const round=new TemplateRound(layout,80);
    const tile=(slot,face)=>({slot,x:layout[slot][0],y:80,face,
        parents:[],blind:true,reserve:false});
    const cards=Array.from({length:15},(_,i)=>tile(i,i+1));
    const view={cards,pitch:80,tray:[],items:{move_out:1,undo:1}};
    const s=new PlayHint(view,{round}).session;
    s.rules='ordinary';
    for(let i=0;i<3;i++){
        s.observe(view);
        s.commit({index:i,value:cards[i]});
        view.tray.push(cards[i].face);
        cards[i]=tile(i+15,i+8);
    }
    s.observe(view);
    s.commit(null,'move_out');
    cards.push(...view.tray.map((face,i)=>({face,x:80*(offset+i),y:800,
        parents:[],blind:false,reserve:true})));
    view.tray=[];
    const states=[],picks=[];
    globalThis.templatePick=(map,state)=>{
        const a=new Int32Array(state);
        // Only the 15 visible tops are known on the board.
        states.push([a[1],a[7],a[8],...a.slice(54,57),
            a.slice(64,64+45).filter(x=>x&31).length]);
        const before=Array.from(a);
        const result=native(map,state);
        if(!a.every((x,i)=>x===before[i]))throw Error('modified view');
        picks.push(result);
        return result;
    };
    const read=()=>{
        const a=s.decide(view,[]);
        if(!s.mappedOrdinary||!cards[a])throw Error('missing mapped pick');
        s.pending=null;
        return a;
    };
    const first=read();
    if(first!==read())throw Error('unstable');
    const mid=cards[16];
    s.commit({index:16,value:mid});
    cards.splice(16,1);
    view.tray=[mid.face];
    read();
    s.commit(null,'undo');
    cards.splice(16,0,mid);
    view.tray=[];
    const restored=read();
    return JSON.stringify({states,picks,restored});
};
'''
    }, null);
    addTearDown(runtime.close);
    final result = runtime.evaluate({'offset': 4});
    expect(result, runtime.evaluate({'offset': 0}));
    expect(result['states'], [
      [45, -1, -1, 1, 1, 1, 15],
      [45, 322, -1, 1, 0, 1, 15],
      [45, -1, 322, 1, 1, 1, 15],
    ]);
    expect(result['restored'], isNot(16));
    expect(result['picks'], everyElement(greaterThanOrEqualTo(0)));
  }, skip: skip);

  test('matched review keeps the full structure across a lightning reward', () {
    final runtime = PolicyRuntime({
      ...sources,
      'entry.mjs': r'''
import {PlayHint} from './screen_strategy.mjs';
import {TemplateRound} from './screen_template.mjs';
import {review} from './template_review.mjs';
const native=globalThis.templatePick;
globalThis.advise=message=>{
    const {timer}=JSON.parse(message);
    const layout=[];
    const add=x=>{
        const above=layout.flatMap(([u],j)=>u===80*x?[j]:[]);
        layout.push([80*x,80,true,above]);
    };
    for(let i=0;i<9;i++)add(0);
    for(let i=1;i<=6;i++)add(i);
    add(6); // The last filler uncovers the tenth bolt.
    for(let i=0;i<59;i++)add(7+i%15);
    const round=new TemplateRound(layout,80);
    const tile=(slot,face,gold=0)=>({slot,face,gold,x:layout[slot][0],y:80,
        parents:[],blind:true,reserve:false});
    const surface=Array.from({length:15},(_,i)=>tile(i+16,i+1));
    const fillers=Array.from({length:6},(_,i)=>tile(i+9,i+1));
    const items=timer?{undo:1,shuffle:1}:{};
    const view={cards:[tile(0,17,4),...fillers,...surface],tray:[],pitch:80,items};
    const game=new PlayHint(view,{round,original:{cloud:{mode:'gold'}}});
    let s=game.session;
    s.rules='gold';
    for(let i=0;i<15;i++){
        s.observe(view);
        const pick=view.cards.shift();
        s.commit({index:0,value:pick});
        view.tray=i<9?Array((i+1)%3).fill(17):[...view.tray,pick.face];
        if(i<8)view.cards.unshift(tile(i+1,17,4));
    }
    view.cards.unshift(tile(15,17,timer));
    const calls=[];
    globalThis.templatePick=(map,state)=>{
        const a=new Int32Array(state);
        calls.push([new Int32Array(map)[0],a[0],a[1],a[3],a[57],a[64+15]>>12]);
        return native(map,state);
    };
    const index=s.decide(view,[]);
    if(!s.complete||s.collected!==9)throw Error('missing matched history');
    if(!timer)return JSON.stringify({index});
    const after={cards:surface,tray:[],pitch:80,items};
    game.frame={view};
    if(index!==0||!game.afterBonus(after))throw Error('reward');
    s=game.session;
    s.rules='gold';
    const next=s.decide(after,[]);
    if(!s.remaining?.template||!after.cards[next])throw Error('missing paid template');
    const events=[];
    globalThis.templatePick=(map,state)=>{
        const a=new Int32Array(state);
        events.push([a[7],a[8],a[64+16]&31,a[64+31]&31]);
        return native(map,state);
    };
    // The replacement shares screen coordinates with the removed card.
    // A shuffle changes that replacement, then undo restores the first one.
    s.commit({index:0,value:surface[0]});
    const cards=[tile(31,11),...surface.slice(1)];
    const update=tray=>{
        const {v}=s.observe({...after,tray,cards});
        review(s,v,v.cards[1].id);
    };
    update([1]);
    s.commit(null,'shuffle');
    [cards[0].face,cards[1].face]=[cards[1].face,cards[0].face];
    update([1]);
    s.commit(null,'undo');
    cards[0]=surface[0];
    update([]);
    return JSON.stringify({index,calls,cleared:s.cleared,bolts:s.totals[17],
        groups:s.totals.slice(1,7),events});
};
'''
    }, null);
    addTearDown(runtime.close);
    expect(runtime.evaluate({'timer': 0})['index'], isNull);
    expect(runtime.evaluate({'timer': 2}), {
      'index': 0,
      'calls': [
        [75, 2, 66, 0, 9, 2],
        [75, 2, 45, 1, 10, 0],
      ],
      'cleared': 30,
      'bolts': 12,
      'groups': [3, 3, 3, 3, 3, 3],
      'events': [
        [16, -1, 0, 11],
        [16, -1, 0, 2],
        [-1, 16, 1, 0],
      ],
    });
  }, skip: skip);

  test(
      'matched review remembers rotating kinds on 21 and 24 position maps',
      () {
    final runtime = PolicyRuntime({
      ...sources,
      'entry.mjs': r'''
import {PlayHint} from './screen_strategy.mjs';
import {TemplateRound} from './screen_template.mjs';
import {WorldPlan} from './screen_world.mjs';
import {review} from './template_review.mjs';
const native=globalThis.templatePick;
globalThis.advise=message=>{
    const {groups,cloud}=JSON.parse(message);
    const layout=[];
    for(const width of [15,groups]){
        const start=layout.length;
        for(let i=0;i<3*width;i++){
            const above=[];
            for(let j=i%width;j<i;j+=width)above.push(start+j);
            layout.push([80*(i%width),start?240:80,false,above]);
        }
    }
    const round=new TemplateRound(layout,80);
    const colors=Array.from({length:3*groups},(_,i)=>45+i);
    const history={round,original:{world:{colors},cloud:cloud?{mode:'color'}:null}};
    const tile=(slot,face)=>({slot,x:layout[slot][0],y:layout[slot][1],
        face,parents:[],marked:slot>=45,blind:false,reserve:false});
    const cards=Array.from({length:15},(_,i)=>tile(i,i<3?1:i-1));
    cards.push(...[16,1,2,3,4,5,6,7].slice(0,groups).map((f,i)=>tile(45+i,f)));
    const view={cards,tray:[],pitch:80,items:{move_out:1,revive:1}};
    const s=new PlayHint(view,history).session;
    s.rules='color';
    s.world=new WorldPlan(view,history,round);
    s.world.colors.setFaces([]);
    if(!cloud)return JSON.stringify({mapped:s.mappedColor});
    if(s.world.colors.remaining!==3*groups)throw Error('wrong color inventory');
    for(let i=0;i<3;i++){
        s.observe(view);
        s.commit({index:i,value:cards[i]});
        view.tray=i===2?[]:Array(i+1).fill(1);
        cards[i]=tile(15+i,[14,15,2][i]);
    }
    cards[15]=tile(45,1);
    const {v}=s.observe(view);
    if(!s.mappedColor)throw Error('expected full color template');
    let result;
    globalThis.templatePick=(map,state)=>{
        const a=new Int32Array(state);
        const faces=a.slice(64,64+layout.length).map(x=>x&31);
        result=[a[0],a[1],a[19],!!(a[58]&(1<<16)),faces[45],
            faces.includes(16),faces.slice(45+groups).some(Boolean),native(map,state)>=0];
        return -1;
    };
    review(s,v,v.cards[0].id);
    return JSON.stringify({result});
};
'''
    }, null);
    addTearDown(runtime.close);
    for (final groups in [7, 8]) {
      expect(runtime.evaluate({'groups': groups, 'cloud': true})['result'],
          [1, 42 + 3 * groups, 3, true, 1, false, false, true]);
      expect(runtime.evaluate({'groups': groups, 'cloud': false})['mapped'],
          groups == 8);
    }
  }, skip: skip);

  test('matched review starts on the full opening of a large daily board', () {
    final runtime = PolicyRuntime({
      ...sources,
      'entry.mjs': r'''
import {PlayHint} from './screen_strategy.mjs';
import {TemplateRound} from './screen_template.mjs';
import {review} from './template_review.mjs';
const native=globalThis.templatePick;
globalThis.advise=()=>{
    const slots=Array.from({length:240},(_,i)=>[80*(i%15),0,true,
        Array.from({length:Math.floor(i/15)},(_,j)=>i%15+15*j)]);
    const cards=Array.from({length:15},(_,i)=>({slot:i,x:slots[i][0],y:0,
        face:1+i,parents:[],blind:true,reserve:false}));
    const view={cards,pitch:80,tray:[],items:{revive:1,move_out:1,undo:1,shuffle:1}};
    const s=new PlayHint(view,{round:new TemplateRound(slots,80)}).session;
    s.rules='ordinary';
    const {v}=s.observe(view);
    if(!s.mappedOrdinary)throw Error('expected daily layout');
    const calls=[];
    globalThis.templatePick=(map,state)=>{
        const a=new Int32Array(state),slots=a.slice(64,64+240);
        const pick=native(map,state);
        calls.push([a[1],slots.filter(x=>x&256).length,
            slots.filter(x=>x&31).length,!!(slots[pick]&1024)]);
        return pick;
    };
    const first=review(s,v,v.cards[0].id);
    if(first!==review(s,v,v.cards[0].id))throw Error('unstable');
    return JSON.stringify({calls});
};
'''
    }, null);
    addTearDown(runtime.close);
    expect(runtime.evaluate({})['calls'], [
      [240, 240, 15, true],
    ]);
  }, skip: skip);

  test('full color layout tracks symbols confined to rotating positions', () {
    final runtime = PolicyRuntime({
      ...sources,
      'entry.mjs': r'''
import {PlayHint} from './screen_strategy.mjs';
import {TemplateRound} from './screen_template.mjs';
import {WorldPlan} from './screen_world.mjs';
globalThis.advise=message=>{
    const {regular,marked}=JSON.parse(message);
    const layout=[];
    // Three layers at each position. Only the top layer is observed.
    for(const width of [15,8]){
        const start=layout.length;
        for(let i=0;i<3*width;i++){
            const above=[];
            for(let j=i%width;j<i;j+=width)above.push(start+j);
            layout.push([80*(i%width),start?240:80,false,above]);
        }
    }
    const round=new TemplateRound(layout,80);
    const colors=Array.from({length:24},(_,i)=>45+i);
    const history={round,original:{world:{colors},cloud:{mode:'color'}}};
    const card=(slot,face)=>({slot,x:layout[slot][0],y:layout[slot][1],
        face,parents:[],marked:slot>=45,blind:false,reserve:false});
    const cards=regular.map((f,i)=>card(i,f)).concat(marked.map((f,i)=>card(45+i,f)));
    const view={cards,tray:[],pitch:80,items:{undo:1}};
    const s=new PlayHint(view,history).session;
    s.rules='auto';
    s.world=new WorldPlan(view,history,round);
    const read=()=>{
        s.observe(view);
        if(!s.mappedColor)throw Error('expected full color template');
        return cards.filter((_,i)=>s.base.options.rotation?.[i]).map(c=>c.slot);
    };
    const first=read();
    const pick=cards[15];
    s.commit({index:15,value:pick});
    cards[15]=card(53,marked[2]===marked[0]?marked[3]:marked[1]);
    view.tray=[pick.face];
    const held=read();
    s.commit(null,'undo');
    cards[15]={...pick,marked:false};
    view.tray=[];
    const restored=read();
    return JSON.stringify({first,held,restored});
};
'''
    }, null);
    addTearDown(runtime.close);
    final regular = List.generate(15, (i) => i + 1);
    Json check(List<int> symbols, List<int> marked) =>
        runtime.evaluate({'regular': symbols, 'marked': marked});
    expect(check(regular, [16, 16, 2, 3, 4, 5, 6, 7]), {
      'first': [45, 46],
      'held': [],
      'restored': [46],
    });
    expect(check([...regular.take(14), 1], [16, 16, 2, 3, 4, 5, 6, 7])['first'],
        isEmpty);
    expect(check(regular, [16, 16, 16, 3, 4, 5, 6, 7])['first'], isEmpty);
    expect(check([...regular.skip(1), 16], [1, 3, 4, 5, 6, 7, 8, 9])['first'],
        [45]);
  });

  test('a color probe uses the rotating pool only until the next clear', () {
    final runtime = PolicyRuntime({
      ...sources,
      'entry.mjs': r'''
import {PlayHint} from './screen_strategy.mjs';
import {TemplateRound} from './screen_template.mjs';
import {WorldPlan} from './screen_world.mjs';
globalThis.advise=message=>{
    const {reveal,shuffle}=JSON.parse(message);
    const layout=Array.from({length:42},(_,i)=>[80*i,80,false,
        i<7?[]:i===7?[5]:i<18?[7]:i===18?[6]:[18]]);
    const round=new TemplateRound(layout,80);
    const colors=Array.from({length:24},(_,i)=>18+i);
    const history={round,original:{world:{colors},cloud:{mode:'color'}}};
    const tile=(face,slot)=>({face,slot,x:slot*80,y:80,blind:false,reserve:false,parents:[]});
    const cards=[1,1,2,3,4,5,6].map(tile),tray=[];
    const view={pitch:80,items:{shuffle},cards,tray};
    const s=new PlayHint(view,history).session;
    s.rules='color';
    s.world=new WorldPlan(view,history,round);
    while(tray.length<5){
        s.observe(view);
        s.commit({index:0,value:cards[0]});
        tray.push(cards.shift().face);
    }
    // A single ordinary draw has one matching copy in eleven.
    // The rotating draw has three in twenty-four.
    const index=s.decide(view,[]);
    const result={index,risk:s.check.risk};
    if(index===1){
        s.confirm();
        tray.push(cards.pop().face);
        cards.push({...tile(reveal,18),marked:true});
        result.next=s.decide(view,[]);
    }
    return JSON.stringify(result);
};
'''
    }, null);
    addTearDown(runtime.close);
    Json run(int face, {bool shuffle = false}) =>
        runtime.evaluate({'reveal': face, 'shuffle': shuffle});
    final miss = run(4);
    expect(miss['index'], 1);
    expect(miss['risk'], contains('试探'));
    expect(miss['next'], isNull);
    expect(run(1)['next'], 1);
    expect(run(1, shuffle: true)['risk'], isNull);
  });

  test('post-reward projections rank probes without granting an extra slot',
      () {
    final runtime = PolicyRuntime({
      ...sources,
      'entry.mjs': r'''
import {GoldMemory} from './screen_gold_memory.mjs';
globalThis.advise=message=>{
    const gold=new GoldMemory({slots:[]},80);
    const v={cards:[1,2].map(id=>({id,ready:true,face:id+4})),items:{},tray:[1,1,2,3,4]};
    const m={slots:new Map([[1,0],[2,1]]),live:[1,1,1,1,1],
        shape:{below:[[2],[3,4]],blockers:[[],[],[0],[1],[1]]}};
    gold.cards=[];
    const before=gold.lastChance(v,m);
    gold.after=true;
    const pick=gold.lastChance(v,m);
    m.live[3]=m.live[4]=0;
    return JSON.stringify({before,pick,removed:gold.lastChance(v,m),
        undo:gold.lastChance({...v,lastUndo:1},m),
        item:gold.lastChance({...v,items:{revive:1}},m),
        sixth:gold.lastChance({...v,tray:[...v.tray,6]},m)});
};
'''
    }, null);
    addTearDown(runtime.close);
    expect(runtime.evaluate({}), {
      'before': null,
      'pick': 2,
      'removed': 1,
      'undo': null,
      'item': null,
      'sixth': null,
    });
  });

  test('complete layouts do not select a ruleset by tile count', () {
    final points = [
      for (final c in exposed) [c['x'], c['y'], false]
    ];
    for (final count in [222, 237, 291]) {
      final engine = create();
      engine.save(
          'manual-v1-${points.length}-${'0' * 64}.json',
          jsonEncode({
            'version': 1,
            'rounds': 1,
            'anchor': {'pitch': 90, 'points': points},
            'layout': [
              for (int i = 0; i < count; i++)
                [
                  ...points[i % points.length],
                  [if (i >= points.length) i - points.length]
                ]
            ],
            'world': {
              'colors': [0]
            }
          }));
      final result = engine.evaluate(view(exposed, []));
      expect(result['known'], count);
      expect(result['complete'], isTrue);
      expect(result['profile'], 'ordinary');
    }
  }, skip: skip);

  test('a confirmed tenth lightning can pay out in the last slot', () {
    final runtime = PolicyRuntime({
      ...sources,
      'entry.mjs': '''
import {routeToBonus} from './supply_gold_route.mjs';
import {prepareReward} from './screen_gold.mjs';
import {beamSearch} from './supply_beam.mjs';
globalThis.advise=message=>{
    const {tray,revive,ticks=3,collected=9}=JSON.parse(message);
    const bolt={id:11,face:17,ready:true,gold:ticks,parents:[]};
    const free={id:12,face:6,ready:true,gold:0,parents:[]};
    const view={tray,items:{revive,shuffle:true,move_out:true},collected,cards:[bolt]};
    const memory={partial:true,slots:new Map(),shape:{work:[]},pressure:v=>v.cards.map(()=>1)};
    let scores;
    const route=routeToBonus(view,memory,{need:1},values=>{scores=values;});
    const beam=beamSearch(view,[[0]],[1],{steps:1,clock:{take:0,miss:0}});
    const extra=prepareReward({...view,cards:[bolt,free]},memory,{},true);
    return JSON.stringify({route,beam,extra,scores});
};
'''
    }, null);
    addTearDown(runtime.close);
    Json check(List<int> tray, {bool revive = false}) =>
        runtime.evaluate({'tray': tray, 'revive': revive});
    const fullNext = [1, 2, 3, 4, 5, 7];
    const matchNext = [1, 2, 3, 4, 17, 17];
    for (final denied in [
      runtime.evaluate({'tray': fullNext, 'ticks': 0}),
      runtime.evaluate({'tray': fullNext, 'collected': 8}),
    ]) {
      expect(denied['route'], isNull);
      expect(denied['scores'], isNull);
      expect(denied['beam'], -1);
    }
    for (final allowed in [
      check(fullNext),
      check(fullNext, revive: true),
      check(matchNext)
    ]) {
      expect(allowed['route'], 11);
      expect(allowed['scores'].single, isA<num>());
      expect(allowed['beam'], 0);
    }
    expect(check([1, 2, 3, 4, 5])['extra'], isNull);
    expect(check([1, 2, 3, 4, 5], revive: true)['extra'], 12);
    expect(check([1, 2, 3, 17, 17])['extra'], 12);
    expect(check([1, 2, 3, 4])['extra'], 12);
  }, skip: skip);

  test('a covered lightning cannot fund the last slot before it is visible',
      () {
    final runtime = PolicyRuntime({
      ...sources,
      'entry.mjs': '''
import {routeToBonus} from './supply_gold_route.mjs';
globalThis.advise=message=>{
    const {revive}=JSON.parse(message);
    const cards=[
        {id:1,face:6,ready:true,parents:[],gold:0},
        {id:2,face:17,ready:false,parents:[1],gold:0}
    ];
    const v={tray:[1,2,3,4,5],items:{revive,shuffle:true},collected:9,cards};
    const memory={partial:true,slots:new Map(),shape:{work:[]},pressure:()=>[1,1]};
    return JSON.stringify({route:routeToBonus(v,memory,{need:1})});
};
'''
    }, null);
    addTearDown(runtime.close);
    expect(runtime.evaluate({'revive': false})['route'], isNull);
    expect(runtime.evaluate({'revive': true})['route'], 1);
  }, skip: skip);

  test('the last live bolt survives both tray review and slot seven', () {
    final runtime = PolicyRuntime({
      ...sources,
      'entry.mjs': '''
import {PlayHint} from './screen_strategy.mjs';
globalThis.advise=message=>{
    const {old,collected,goal}=JSON.parse(message);
    const game=new PlayHint(old);
    game.session.collected=collected;
    game.session.lightningGoal=goal;
    const result=game.advise(old);
    return JSON.stringify({index:result.index,item:result.item,steps:result.steps});
};
'''
    }, null);
    addTearDown(runtime.close);
    Json check(
        {int ticks = 1,
        int collected = 9,
        int goal = 10,
        int load = 6,
        bool hidden = false}) {
      final old = view([
        if (hidden)
          {
            ...card(90, 360, 7, depth: 3),
            'stack': {
              'remaining': 3,
              'bolts': [2],
              'path': [
                [0, 0],
                [0, -1],
                [0, -2]
              ]
            }
          }
        else
          {...card(90, 360, 17), 'gold': ticks},
        card(180, 360, 8),
        card(270, 360, 9)
      ], [
        1,
        2,
        3,
        4,
        5,
        if (load == 6) 6
      ], available: {});
      return runtime
          .evaluate({'old': old, 'collected': collected, 'goal': goal});
    }

    expect(check(), {'index': 0, 'item': null, 'steps': 0});
    expect(check(ticks: 0)['index'], isNull);
    expect(check(collected: 8)['index'], isNull);
    expect(check(goal: 12)['index'], isNull);
    expect(check(goal: 12, collected: 10)['index'], isNull);
    expect(check(goal: 12, collected: 11)['index'], 0);
    expect(check(goal: 12, collected: 11, ticks: 0)['index'], isNull);
    expect(check(hidden: true)['index'], isNull);
    // Five different faces, no items, and a rejected setup pick used to
    // leave no hint even though the timed pick pays out immediately.
    for (final ticks in [2, 4]) {
      expect(check(goal: 12, collected: 11, load: 5, ticks: ticks),
          {'index': 0, 'item': null, 'steps': 0});
    }
    expect(check(goal: 12, collected: 11, load: 5, ticks: 0)['index'], isNull);
  }, skip: skip);

  test('reward estimates use remaining matches and ignore the selected copy',
      () {
    final runtime = PolicyRuntime({
      ...sources,
      'entry.mjs': '''
import {rewardEstimate} from './supply_gold_route.mjs';
import {prepareReward} from './screen_gold.mjs';
import {prepareShape} from './gold_open_play.mjs';
globalThis.advise=message=>{
    const sequence=Array.from({length:32},(_,i)=>[i,0,1]);
    const blockers=sequence.map((_,i)=>i===0||i===28?[]:[i-1]);
    const shape=prepareShape({sequence,blockers});
    const memory={shape,slots:new Map([[1,0],[2,1],[3,28],[4,2],[5,29]]),
        pressure:v=>v.cards.map(()=>1)};
    const v={tray:[1,2,3],items:{revive:true},cards:[
        {id:1,face:6,ready:true},{id:2,face:7,ready:true},
        {id:3,face:6,ready:false},{id:4,face:7,ready:false},
        {id:5,face:8,ready:false,blind:true},{id:-1,face:7,reserve:true},
        {id:9,face:9,ready:false}
    ]};
    const q=rewardEstimate(v,memory);
    let scores;
    const chosen=prepareReward(v,memory,{},true,values=>{scores=values;});
    return JSON.stringify({
        chosen,scores,
        main:q.faceValue(7,1,q.places[1]),
        side:q.faceValue(6,1,q.places[0]),
        unknown:q.faceValue(9),blind:q.faceValue(8)
    });
};
'''
    }, null);
    addTearDown(runtime.close);
    final r = runtime.evaluate({});
    expect(r['chosen'], 2);
    expect(r['scores'][1], greaterThan(r['scores'][0]));
    expect((r['scores'] as List).skip(2), everyElement(isNull));
    expect(r['main'], greaterThan(0));
    expect(r['side'], lessThan(0));
    expect(r['unknown'], 0);
    expect(r['blind'], lessThan(0));
  }, skip: skip);

  test('the last triple may replace a whole surface after a verified payout',
      () {
    final runtime = PolicyRuntime({
      ...sources,
      'entry.mjs': '''
import {PlayHint} from './screen_strategy.mjs';
globalThis.advise=message=>{
    const {old,next}=JSON.parse(message);
    const game=new PlayHint(old);
    game.session.collected=9;
    const result=game.advise(old);
    return JSON.stringify({index:result.index,paid:game.afterBonus(next)});
};
'''
    }, null);
    addTearDown(runtime.close);
    Json check({int tail = 2, int spare = 10}) {
      final old = view([
        {...card(90, 360, 17), 'gold': 2},
        card(180, 360, 1),
        card(270, 360, 10),
        card(360, 360, 13),
        card(450, 360, 13),
        card(540, 360, spare)
      ], [
        1,
        1,
        10,
        17,
        17,
        13
      ], available: {});
      final next = view(
          [card(180, 540, 2), card(270, 540, 2), card(360, 540, tail)], [],
          available: {});
      return runtime.evaluate({'old': old, 'next': next});
    }

    expect(check()['paid'], isTrue);
    expect(check(tail: 3)['paid'], isFalse);
    expect(check(spare: 8)['paid'], isFalse);
  }, skip: skip);

  test(
      'a same-position replacement needs a unique expired timer and empty tray',
      () {
    final runtime = PolicyRuntime({
      ...sources,
      'entry.mjs': '''
import {PlayHint} from './screen_strategy.mjs';
globalThis.advise=message=>{
    const {old,next}=JSON.parse(message);
    const game=new PlayHint(old);
    game.session.collected=9;
    game.advise(old);
    return JSON.stringify({paid:game.afterBonus(next)});
};
'''
    }, null);
    addTearDown(runtime.close);
    bool replaced(
        {int count = 6,
        int timer = 0,
        bool two = false,
        bool item = false,
        bool empty = true}) {
      List<Json> cards(int ticks) => [
            {...card(90, 360, 17), 'gold': ticks},
            card(180, 360, 2),
            card(270, 360, 4),
            if (two) {...card(360, 360, 17), 'gold': ticks}
          ];
      final old = view(cards(1), [17, 8, 8, 3, 13, 9].take(count).toList());
      final next = view(cards(timer), empty ? [] : [17]);
      if (item) next['spent'] = ['move_out'];
      return runtime.evaluate({'old': old, 'next': next})['paid'] as bool;
    }

    expect(replaced(), isTrue);
    expect(replaced(count: 3), isFalse);
    expect(replaced(timer: 1), isFalse);
    expect(replaced(two: true), isFalse);
    expect(replaced(item: true), isFalse);
    expect(replaced(empty: false), isFalse);
  }, skip: skip);

  test('the confirmed tenth lightning waits for the separate payout frame', () {
    final runtime = PolicyRuntime({
      ...sources,
      'entry.mjs': '''
import {PlayHint} from './screen_strategy.mjs';
globalThis.advise=message=>{
    const {old,mid,next,bad,spent,goal=10}=JSON.parse(message);
    const game=new PlayHint(old);
    game.session.lightningGoal=goal;
    game.session.collected=goal-1;
    game.advise(old);
    const pending=game.advise(mid);
    const invalid=game.bonusEvidence(bad);
    const used=game.bonusEvidence(spent);
    const before=game.steps;
    const cleared=game.session.cleared;
    const paid=game.advise(next);
    const repeated=game.advise(next);
    return JSON.stringify({pending,invalid:!!invalid,used:!!used,before,cleared,paid,repeated});
};
'''
    }, null);
    addTearDown(runtime.close);
    final bolt = {...card(90, 360, 17), 'gold': 1};
    final remaining = [
      card(180, 360, 5),
      card(270, 360, 1),
      card(360, 360, 2),
      card(450, 360, 3),
      card(540, 360, 4),
    ];
    final old = view([bolt, ...remaining], [13, 17, 5, 5, 10]);
    final mid = view(remaining, [13, 17, 17, 5, 5, 10]);
    final next = view(remaining.skip(1).toList(), []);
    final bad = view(remaining.where((c) => c['face'] != 1).toList(), []);
    final spent = {
      ...next,
      'spent': ['move_out']
    };
    final r = runtime.evaluate(
        {'old': old, 'mid': mid, 'next': next, 'bad': bad, 'spent': spent});
    final twelve = runtime.evaluate({
      'old': old,
      'mid': mid,
      'next': next,
      'bad': bad,
      'spent': spent,
      'goal': 12
    });
    expect(twelve['pending']['awaitingMove'], true);
    expect(twelve['pending']['collected'], 12);
    expect(twelve['paid']['paid'], true);
    expect(twelve['paid']['collected'], 12);
    expect(twelve['repeated']['lightningGoal'], 12);
    expect(twelve['paid']['steps'], twelve['before']);
    // The twelfth pick can clear a triple before a separate reward frame.
    final ticking = [
      {...remaining.first, 'gold': 2, 'face': 17},
      ...remaining.skip(1),
    ];
    final empty = runtime.evaluate({
      'old': view([bolt, ...ticking], [17, 17]),
      'mid': view(ticking, []),
      'next': view(remaining.skip(1).toList(), []),
      'bad': bad,
      'spent': spent,
      'goal': 12,
    });
    expect(empty['pending']['awaitingMove'], true);
    expect(empty['pending']['collected'], 12);
    expect(empty['paid']['paid'], true);
    expect(empty['paid']['cleared'], 6);
    expect(empty['repeated']['cleared'], 6);
    final pending = r['pending'] as Map;
    expect(pending['awaitingMove'], isTrue);
    expect(pending['collected'], 10);
    expect(pending['index'], isNull);
    expect(pending['item'], isNull);
    expect(r['invalid'], isFalse);
    expect(r['used'], isFalse);
    final paid = r['paid'] as Map;
    expect(paid['paid'], isTrue);
    expect(paid['collected'], 10);
    expect(paid['steps'], r['before']);
    expect(paid['cleared'], (r['cleared'] as int) + 12);
    expect(r['repeated']['steps'], paid['steps']);
    expect(r['repeated']['cleared'], paid['cleared']);
  }, skip: skip);

  test('only a confirmed blind run can skip a site after a lightning reward',
      () {
    final engine = create();
    Json shot(int step, int offset, int face, List<int> hand) => {
          ...view([
            for (int i = 0; i < 8; i++)
              card(120 + 120 * (i % 4), 400 + 160 * (i ~/ 4), i + 1),
            if (step < 10) {...card(160 + 40 * (step % 2), 200, 17), 'gold': 4},
            {...card(200 + offset, 720, face), 'blind': true},
          ], hand),
          'pitch': 80,
        };

    for (int i = 0; i < 10; i++) {
      final result = engine.evaluate(shot(i, 0, 3, List.filled(i % 3, 17)));
      expect(result['collected'], i);
      expect(result['paid'], isFalse);
    }
    final reward = engine.evaluate(shot(10, 0, 3, []));
    expect(reward['paid'], isTrue);
    expect(reward['cleared'], 12);

    void waiting(Json input, int step) {
      final saved = engine.read('round-v1.json');
      final result = engine.evaluate(input);
      expect(result['outOfSync'], isTrue);
      expect(result['steps'], step);
      expect(engine.read('round-v1.json'), saved);
    }

    expect(engine.evaluate(shot(11, 10, 4, [3]))['steps'], 11);
    waiting(shot(12, 30, 4, [3, 4]), 11); // One prior step is insufficient.
    expect(engine.evaluate(shot(12, 20, 5, [3, 4]))['steps'], 12);

    Json jump() => shot(13, 40, 5, [3, 4, 5]);
    waiting(shot(13, 0, 5, [3, 4, 5]), 12); // Opposite direction.
    waiting(shot(13, 40, 5, [3, 4, 1]), 12);
    final pan = jump();
    for (final c in pan['cards'] as List) {
      if (!c['blind']) c['x'] += 7;
    }
    waiting(pan, 12);
    final missing = jump();
    (missing['cards'] as List).removeAt(2);
    waiting(missing, 12);

    engine.close();
    final resumed = engine.evaluate(jump());
    expect(resumed['steps'], 13);
    expect(resumed['collected'], 10);
    expect(resumed['restoredItems'], isNotNull);
    expect(resumed['paid'], isTrue);
    engine.close();
    final repeated = engine.evaluate(jump());
    expect(repeated['restoredItems'], isNotNull);
    expect(repeated['steps'], 13);
    expect(repeated['cleared'], 12);
  }, skip: skip);

  test('lightning payout drops the exposure penalty and favors revival', () {
    final runtime = PolicyRuntime({
      ...sources,
      'entry.mjs': '''
import {supplyGoldForShape} from './screen_gold.mjs';
globalThis.advise=message=>{
    const shape={};
    const options={cover:-1,timers:{take:0,miss:0},late:{revive:false}};
    const policy={memory:{shape,paid:false},decide(){
        return [this.options.cover,this.options.late.revive];
    }};
    const player=supplyGoldForShape(shape,options,[],null,policy);
    const view={collected:6,cards:[],tray:[]};
    const before=player.decide(view);
    policy.memory.paid=true;
    const after=player.decide({...view,collected:10});
    return JSON.stringify({before,after,original:[options.cover,options.late.revive]});
};
'''
    }, null);
    addTearDown(runtime.close);
    expect(runtime.evaluate({}), {
      'before': [-1, false],
      'after': [0, true],
      'original': [-1, false]
    });
  }, skip: skip);

  test('color lookahead stops at a missing corner or an unobserved face', () {
    final runtime = PolicyRuntime({
      ...sources,
      'entry.mjs': '''
import {RevealBook} from './snapshot_sequence.mjs';
globalThis.advise=message=>{
    const {below,mode}=JSON.parse(message);
    const book=new RevealBook([[0,false,below],[1,false,null]]);
    const player={session:{mode},round:{id:c=>c.id},history:{prior:1}};
    const input={cards:[{id:0,face:1,parents:[]}],tray:[],pitch:90};
    const prediction=book.predict(player,input,0,1,[]);
    return JSON.stringify({why:prediction.why,planned:!!prediction.next});
};
'''
    }, null);
    addTearDown(runtime.close);
    final empty = List<int?>.filled(4, null);
    for (final below in [
      empty,
      [1, null, null, null],
      [1, 1, 1, 1]
    ]) {
      expect(runtime.evaluate({'mode': 'color', 'below': below})['why'],
          'color-reveal');
    }
    expect(runtime.evaluate({'mode': 'ordinary', 'below': empty})['planned'],
        isTrue);
    expect(
        runtime.evaluate({
          'mode': 'ordinary',
          'below': [1, 1, 1, 1]
        })['why'],
        'unknown-face');
  }, skip: skip);

  test('manual selection is independent of automatic evidence', () {
    final engine = create();
    final first = view(exposed, []);
    for (final rules in ['color', 'gold', 'ordinary', 'auto']) {
      final result = engine.evaluate({...first, 'rules': rules});
      expect(result['profile'], rules == 'auto' ? 'ordinary' : rules);
      expect(result['detected'], isNull);
      expect(result['steps'], 0);
    }
  }, skip: skip);

  for (final automatic in [true, false]) {
    test(
        'an ambiguous stack keeps the verified game until the slide arrives, auto=$automatic',
        () {
      final engine = create();
      final play = Play(engine);
      final cards = [...exposed, card(180, 980, 6, depth: 4)];
      play.analyze(scan(cards), {
        'items': {'shuffle': false}
      });
      final rest = cards.skip(1).toList();
      final picked = play.analyze(scan(rest, hand: [2]), {});
      expect(picked['verifiedSteps'], 1);
      final checkpoint = engine.read('round-v1.json');
      final stuck = scan(rest, hand: [2, 6]);
      final options = {if (!automatic) 'autoCalibrate': false};
      final pending = play.analyze(stuck, options);
      expect(pending['verifiedSteps'], 1);
      // Even a stale request from the old UI cannot detach a verified game.
      final retry = play.analyze(stuck, {...options, 'resume': true});
      if (automatic) {
        expect(pending['calibration'], 'recommended', reason: '$pending');
        expect(pending['estimatedSteps'], 2);
        expect(retry['learning'], false);
        expect(retry['index'], isNotNull);
        expect(retry['outOfSync'], isNot(true));
      } else {
        expect(pending['awaitingMove'], true);
        expect(retry['outOfSync'], true);
        expect(retry['learning'], true);
        expect(retry['index'], isNull);
      }
      expect(retry['verifiedSteps'], 1);
      expect(engine.read('round-v1.json'), checkpoint);
      final moved = scan(
          [...rest.take(rest.length - 1), card(180, 969, 6, depth: 3)],
          hand: [2, 6]);
      final next = play.analyze(moved, options);
      if (automatic) expect(next['recalibrated'], true);
      expect(next['outOfSync'], isNot(true));
      expect(next['verifiedSteps'], 2);
      expect(next['inventory']['shuffle'], false);
      expect(next['learning'], true);
      engine.close();
      final restored = Play(engine).analyze(moved, {});
      expect(restored['verifiedSteps'], 2);
      expect(restored['inventory']['shuffle'], false);
      play.reset();
      expect(engine.exists('round-v1.json'), false);
    }, skip: skip);
  }

  test('an unexplained empty tray cannot relabel a game as an opening', () {
    final engine = create();
    final play = Play(engine);
    play.analyze(scan(exposed), {});
    play.analyze(scan(exposed.sublist(1), hand: [2]), {});
    final checkpoint = engine.read('round-v1.json');
    final empty = scan(exposed.sublist(3));
    final segment = play.analyze(empty, {});
    expect(segment['verifiedSteps'], 1);
    expect(segment['outOfSync'], true);
    expect(segment['learning'], true);
    expect(engine.read('round-v1.json'), checkpoint);
    final fresh = play.analyze(scan(exposed), {'newRound': true});
    expect(fresh['learning'], true);
    expect(fresh['verifiedSteps'], 0);
  }, skip: skip);

  test('temporary uncertainty keeps rules but a new opening starts fresh', () {
    final play = Play(create());
    final changed = [
      {...exposed.first, 'marked': true},
      ...exposed.skip(1)
    ];
    expect(play.analyze(scan(changed), {})['profile'], 'color');
    expect(play.analyze(scan(exposed), {})['profile'], 'color');
    expect(
        play.analyze(scan(exposed), {'newRound': true})['profile'], 'ordinary');
  }, skip: skip);
}
