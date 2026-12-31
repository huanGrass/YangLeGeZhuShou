import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tile_snapshot/policy_runtime.dart';
import 'package:tile_snapshot/session.dart';

import 'reward_revival_test.dart' show frame, surface;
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

  const log = 'round-v1.json';
  final anchors = [for (var i = 0; i < 5; i++) card(135 + i * 135, 810, i + 9)];
  final initial = [
    card(135, 405, 1),
    card(315, 405, 2),
    card(495, 405, 3),
    ...anchors
  ];

  test('single picks verify positions, retries and a restart without a map',
      () {
    final cards = [
      for (final (i, c) in surface.indexed) {...c, 'face': i ~/ 3 + 1}
    ];
    final opening = engine.evaluate(view(cards, []));
    final first = opening['index'] as int;
    final hand = [cards.removeAt(first)['face'] as int];
    final shot = view(cards.reversed.toList(), hand);
    final one = engine.evaluate(shot);
    expect(one['expectedSteps'], 1);
    expect(one['steps'], 1);
    final before = engine.read(log);
    final next = cards.length - 1 - (one['index'] as int);
    final face = cards.removeAt(next)['face'] as int;
    final bad = engine.evaluate(view(cards, [...hand, 15]));
    expect(bad['outOfSync'], true);
    expect(bad['expectedSteps'], isNull);
    expect(engine.read(log), before);
    engine.close();
    final two = engine.evaluate(view(cards, [...hand, face]));
    expect(two['restoredItems'], isNotNull);
    expect(two['steps'], 2);
    expect(two['expectedSteps'], 1);
  });

  group('unmapped single pick after an isolated depth reading', () {
    // P04. The middle shoe vanishes. Two other shoes and a real stack
    // remain in place, and the tray gains the missing shoe.
    const hand = [1, 1, 2, 3];
    final fixed = [
      card(135, 540, 4),
      card(675, 540, 4),
      card(675, 810, 5, depth: 3),
      card(405, 540, 5),
      card(135, 810, 7),
    ];
    Json shoe({bool path = false, int face = 4}) => path
        ? card(405, 630, face, depth: 3)
        : (card(405, 630, face)
          ..['blind'] = true
          ..['rim'] = {'dx': -1, 'count': 3, 'confidence': .9});
    Json step(int n, Json top) => view([
          for (var i = n; i < hand.length; i++)
            card(135 + i * 135, 315, hand[i]),
          top,
          ...fixed
        ], hand.take(n).toList());
    void start({bool path = false, int face = 4, int noisyFrom = 4}) {
      for (var n = 0; n <= 4; n++) {
        final top = n >= noisyFrom
            ? shoe(path: path, face: face)
            : card(405, 630, face);
        final result = engine.evaluate(step(n, top)..['multiStep'] = true);
        expect(result['complete'], false);
        expect(result['steps'], n);
      }
    }

    for (final path in [false, true]) {
      test('corrects once through checkpoint replay, path=$path', () {
        start(path: path);
        final saved = engine.read(log);
        final last = jsonDecode(saved)['events'].last['cards'].first;
        expect(last[path ? 'stack' : 'rim'], isNotNull);
        final after = view(fixed.reversed.toList(), [...hand, 4]);
        if (path) engine.close();
        final result = engine.evaluate(after);
        if (path) expect(result['restoredItems'], isNotNull);
        expect(result['steps'], 5);
        expect(result['outOfSync'], isNot(true));
        expect(result['usedItem'], isNull);
        final corrected = engine.read(log);
        expect(jsonDecode(corrected)['events'][4]['cards'].first, last);
        engine.close();
        final again = engine.evaluate(after);
        expect(again['restoredItems'], isNotNull);
        expect(again['steps'], 5);
        expect(engine.read(log), corrected);
        final undo =
            engine.evaluate(step(4, card(405, 630, 4))..['spent'] = ['undo']);
        expect(undo['usedItem'], 'undo');
        expect(undo['steps'], 4);
      });
    }

    test('the exact triple clears once', () {
      start(face: 1);
      final after = view(fixed, [2, 3]);
      for (var i = 0; i < 2; i++) {
        final result = engine.evaluate(after);
        expect(result['cleared'], 3);
        expect(result['steps'], 5);
      }
    });

    test('contradictory scans leave the same checkpoint available', () {
      start();
      final saved = engine.read(log);
      const added = [...hand, 4];
      for (final bad in [
        view(fixed, [1, 1, 2, 4, 3]),
        view(fixed.skip(1).toList(), added),
        view([card(140, 540, 4), ...fixed.skip(1)], added),
        view([card(135, 540, 6), ...fixed.skip(1)], added),
        view([...fixed]..[2] = card(675, 810, 5, depth: 4), added),
        view([...fixed, card(450, 675, 9)], added),
        view(fixed, added)..['spent'] = ['move_out'],
        view(fixed, added)..['returned'] = true,
        view(fixed, added)..['pitch'] = 96,
      ]) {
        final r = engine.evaluate(bad);
        expect(r['outOfSync'], true, reason: '$bad');
        expect(r['index'], isNull);
        expect(engine.read(log), saved);
      }
      expect(engine.evaluate(view(fixed, added))['steps'], 5);
    });

    test('idle scans do not establish two independent picks', () {
      for (var i = 0; i < 4; i++) {
        final still = view([card(405 + i % 2, 630, 4), ...fixed], []);
        expect(engine.evaluate(still)['steps'], 0);
      }
      expect(engine.evaluate(view([shoe(), ...fixed], []))['steps'], 0);
      final r = engine.evaluate(view(fixed, [4]));
      expect(r['steps'], 0);
      expect(r['awaitingMove'], true);
    });

    for (final first in [0, 1]) {
      test('lost stripes cannot erase a known stack, starting at $first', () {
        for (var n = first; n <= 4; n++) {
          final top = n == 2 || n == 3 ? card(405, 630, 4) : shoe();
          expect(engine.evaluate(step(n, top))['steps'], n - first);
        }
        final saved = first == 0 ? engine.read(log) : null;
        final r = engine.evaluate(view(fixed, [...hand, 4]));
        expect(r['awaitingMove'], true);
        expect(r['steps'], 4 - first);
        if (saved != null) expect(engine.read(log), saved);
      });
    }

    test('joining mid-round can establish fresh ordinary evidence', () {
      for (var n = 2; n <= 4; n++) {
        final top = n < 4 ? card(405, 630, 4) : shoe();
        expect(engine.evaluate(step(n, top))['steps'], n - 2);
      }
      final r = engine.evaluate(view(fixed, [...hand, 4]));
      expect(r['steps'], 3);
      expect(r['outOfSync'], isNot(true));
    });

    test('repeated depth still needs a successor even after many retries', () {
      start(noisyFrom: 3);
      final saved = engine.read(log);
      for (var i = 0; i < 5; i++) {
        final r = engine.evaluate(view(fixed, [...hand, 4]));
        expect(r['steps'], 4);
        expect(r['awaitingMove'], true);
        expect(engine.read(log), saved);
      }
      final slide = view([...fixed, card(394, 630, 4)], [...hand, 4]);
      expect(engine.evaluate(slide)['steps'], 5);
    });
  });

  group('shuffle', () {
    // P01: eight of nine board tops change. The two reserve cards and
    // the five tray cards, including the pair, stay exactly where they were.
    const tray = [1, 2, 3, 3, 4], reserve = [5, 6];
    final before = [
      card(720, 450, 7),
      card(180, 675, 6),
      card(720, 675, 8),
      card(450, 720, 9),
      card(720, 765, 9),
      card(720, 855, 1),
      card(450, 900, 2),
      card(720, 945, 5),
      card(405, 990, 7),
    ];
    final after = [
      for (final (i, face) in [8, 7, 8, 7, 6, 7, 1, 1, 10].indexed)
        {...before[i], 'face': face}
    ];

    for (final button in [1, 0, -1]) {
      test('unchanged button $button, reserve and tray', () {
        final play = Play(engine);
        final first = frame(before, tray, reserve: reserve)
          ..buttons[2] = button;
        play.analyze(first, {});
        final next = frame(after.reversed.toList(), tray, reserve: reserve)
          ..buttons[2] = button;
        final result = play.analyze(next, {});
        expect(result['outOfSync'], isNot(true));
        expect(result['usedItem'], 'shuffle');
        expect(result['inventory']['shuffle'], false);
        expect(result['verifiedSteps'], 0);
        expect(result['recovered'], 0);
        expect(play.analyze(next, {})['usedItem'], isNull);
        expect(play.analyze(first, {})['outOfSync'], true);
      });
    }

    test('missing sites, motion, reserve changes and small edits stay pending',
        () {
      final play = Play(engine);
      final first = frame(before, tray, reserve: reserve)..buttons[2] = -1;
      play.analyze(first, {});
      final prior = play.previous;
      for (final invalid in [
        frame(after.sublist(1), tray, reserve: reserve),
        frame([
          {...after.first, 'x': 540},
          ...after.skip(1)
        ], tray, reserve: reserve),
        frame(after, tray, reserve: [6, 5]),
        frame(after, [1, 2, 3, 3, 5], reserve: reserve),
        frame([...after.take(4), ...before.skip(4)], tray, reserve: reserve),
      ]) {
        invalid.buttons[2] = -1;
        final r = play.analyze(invalid, {});
        expect(r['outOfSync'], true);
        expect(r['inventory']['shuffle'], true);
        expect(play.previous, same(prior));
      }
      // Seven of nine board faces changed. The unchanged reserve must not
      // dilute the evidence on the board itself.
      final valid =
          frame([...after.take(8), before.last], tray, reserve: reserve);
      expect(play.analyze(valid, {})['usedItem'], 'shuffle');
    });

    test('a gray button can confirm a small swap after an unchanged frame', () {
      final play = Play(engine);
      play.analyze(frame(before, tray), {});
      final dim = frame(before, tray)..buttons[2] = 0;
      expect(play.analyze(dim, {})['inventory']['shuffle'], true);
      final swap = frame([
        {...before.first, 'face': 6},
        {...before[1], 'face': 7},
        ...before.skip(2)
      ], tray)
        ..buttons[2] = 0;
      expect(play.analyze(swap, {})['usedItem'], 'shuffle');
    });

    test('early dimming, map, checkpoint and the next pick', () {
      final play = Play(engine);
      const picks = [5, 6, 4, 1, 2, 3, 3];
      final opening = [
        for (final (i, face) in picks.indexed) card(135 + 90 * i, 270, face),
        ...before
      ];
      engine.cloudMaps = {
        'date': '2026-12-28',
        'daily': {'layout': []},
        'world': {
          'mode': 'ordinary',
          'colors': [],
          'layout': [
            for (final c in opening)
              [c['x'] * 8 / 90, c['y'] * 8 / 90, false, []],
            for (final i in [8, 9])
              [
                opening[i]['x'] * 8 / 90,
                opening[i]['y'] * 8 / 90,
                false,
                [i]
              ]
          ]
        }
      };
      for (int i = 0; i <= 6; i++) {
        final r =
            play.analyze(frame(opening.sublist(i), picks.take(i).toList()), {});
        expect(r['verifiedSteps'], i);
        expect(r['cloudMap']['kind'], 'world');
      }
      for (int i = 6; i <= 7; i++) {
        play.analyze(
            frame(opening.sublist(i), picks.sublist(3, i),
                reserve: picks.sublist(0, 3), move: 0),
            {});
      }
      final old = frame(before, tray, reserve: reserve, move: 0);
      final verified = play.analyze(old, {});
      expect(verified['verifiedSteps'], 8);
      old.buttons[2] = 0;
      expect(play.analyze(old, {})['usedItem'], isNull);
      final shuffled = frame(after, tray, reserve: reserve, move: 0)
        ..buttons[2] = 0;
      final result = play.analyze(shuffled, {});
      expect(result['usedItem'], 'shuffle');
      expect(result['verifiedSteps'], 8);
      expect(result['inventory'], {...verified['inventory'], 'shuffle': false});
      expect(result['cloudMap']['kind'], 'world');
      engine.close();
      final resumed = Play(engine);
      final restored = resumed.analyze(shuffled, {});
      expect(restored['verifiedSteps'], 8);
      expect(restored['inventory'], result['inventory']);
      expect(restored['usedItem'], isNull);
      final next =
          frame(after.sublist(1), [...tray, 8], reserve: reserve, move: 0)
            ..buttons[2] = 0;
      expect(resumed.analyze(next, {})['verifiedSteps'], 9);
    });
  });

  for (final missing in [0, 2]) {
    test('4 to 4 after a missed full tray, $missing empty sites', () {
      final play = Play(engine);
      for (int i = 0; i <= 4; i++) {
        play.analyze(
            frame(surface.skip(i).toList(), [for (int j = 1; j <= i; j++) j]),
            {});
      }
      final after = [
        for (final c in surface.skip(4).take(3 - missing)) {...c, 'face': 12},
        ...surface.skip(7),
      ];
      final saved = engine.read(log);
      for (final bad in [
        frame(after, [4, 5, 6, 7], reserve: [1, 2, 8]),
        frame(after, [4, 5, 6, 7], reserve: [1, 2, 3], move: 0),
        frame(after, [4, 5, 6, 7], reserve: [1, 2, 3], move: -1),
        frame(after, [5, 4, 6, 7], reserve: [1, 2, 3]),
      ]) {
        final result = play.analyze(bad, {});
        expect(result['outOfSync'], true);
        expect(result['verifiedSteps'], 4);
        expect(result['inventory']['revive'], true);
        expect(engine.read(log), saved);
      }
      final good = frame(after, [4, 5, 6, 7], reserve: [1, 2, 3]);
      final result = play.analyze(good, {});
      expect(result['usedItem'], 'revive');
      expect(result['verifiedSteps'], 7);
      expect(result['recovered'], 3);
      expect(result['inventory']['revive'], false);
      expect(result['inventory']['move_out'], true);
      expect(play.analyze(good, {})['usedItem'], isNull);
      engine.close();
      final restored = Play(engine).analyze(good, {});
      expect(restored['verifiedSteps'], 7);
      expect(restored['inventory'], result['inventory']);
      expect(restored['scores'], result['scores']);
    });
  }

  test('two skipped picks can close a 5-slot tray and revive exactly once', () {
    final play = Play(engine);
    for (int i = 0; i <= 5; i++) {
      play.analyze(
          frame(surface.skip(i).toList(), [for (int j = 1; j <= i; j++) j]),
          {});
    }
    final after = surface.skip(7).toList();
    final result = play.analyze(
        frame(after, [4, 5, 6, 7], reserve: [1, 2, 3]), {'returned': true});
    expect(result['usedItem'], 'revive');
    expect(result['recovered'], 2);
    expect(result['verifiedSteps'], 7);
    final next = play.analyze(
        frame(after.sublist(1), [4, 5, 6, 7, 8], reserve: [1, 2, 3]), {});
    expect(next['verifiedSteps'], 8);
    expect(next['inventory']['move_out'], true);
    expect(next['inventory']['revive'], false);
    expect(next['usedItem'], isNull);
    expect(next['comparison'], isNull);
  });

  for (final restart in [false, true]) {
    for (final extra in [0, 1]) {
      test('delayed move-out button, restart=$restart, extra picks=$extra', () {
        var play = Play(engine);
        for (int i = 0; i <= 6; i++) {
          play.analyze(
              frame(surface.sublist(i), [for (int n = 1; n <= i; n++) n]), {});
        }
        const hand = [4, 5, 6, 7, 8], row = [1, 2, 3];
        final after = surface.sublist(8);
        final lit = frame(after, hand, reserve: row);
        expect(play.analyze(lit, {'returned': true})['verifiedSteps'], 8);
        expect(play.analyze(lit, {})['inventory']['move_out'], true);
        if (restart) {
          engine.close();
          play = Play(engine);
        }
        final dim = frame(after.sublist(extra), [...hand, if (extra == 1) 9],
            reserve: row, move: 0);
        final corrected = play.analyze(dim, {});
        expect(corrected['correctedTransfer'], true);
        expect(corrected['verifiedSteps'], 8 + extra);
        expect(corrected['inventory']['revive'], true);
        expect(corrected['inventory']['move_out'], false);
        expect(play.analyze(dim, {})['correctedTransfer'], isNull);
        expect(jsonDecode(engine.read(log))['items'], corrected['inventory']);
        engine.close();
        final restored = Play(engine).analyze(dim, {});
        expect(restored['inventory'], corrected['inventory']);
        expect(restored['verifiedSteps'], 8 + extra);
      });
    }
  }

  for (final move in [0, 1]) {
    test('6 to 5 across a transfer, button $move, replay and undo', () {
      final play = Play(engine);
      for (int i = 0; i <= 6; i++) {
        final r = play.analyze(
            frame(surface.sublist(i), [for (int n = 1; n <= i; n++) n]), {});
        expect(r['verifiedSteps'], i);
      }
      final saved = engine.read(log);
      final after = surface.sublist(8);
      const hand = [4, 5, 6, 7, 8], row = [1, 2, 3];
      for (final bad in [
        frame(after, hand, reserve: row, move: -1),
        frame(after, hand, reserve: [1, 2, 9], move: move),
        frame(after, [4, 5, 6, 7, 9], reserve: row, move: move),
        frame(surface.sublist(7), hand, reserve: row, move: move),
        frame(after, hand, reserve: row, move: move)..buttons[1] = 0,
      ]) {
        final r = play.analyze(bad, {'returned': true});
        expect(r['outOfSync'], true);
        expect(r['inventory']['revive'], true);
        expect(r['inventory']['move_out'], true);
        expect(engine.read(log), saved);
      }
      final good = frame(after, hand, reserve: row, move: move);
      final r = play.analyze(good, {'returned': true});
      expect(r['usedItem'], move == 1 ? 'revive' : 'move_out');
      expect(r['recovered'], 2);
      expect(r['verifiedSteps'], 8);
      expect(r['inventory']['revive'], move == 0);
      expect(r['inventory']['move_out'], move == 1);
      expect(play.analyze(good, {})['usedItem'], isNull);
      engine.close();
      final resumed = Play(engine);
      final restored = resumed.analyze(good, {});
      expect(restored['inventory'], r['inventory']);
      expect(restored['verifiedSteps'], 8);
      expect(restored['usedItem'], isNull);
      final undo =
          frame(surface.sublist(7), [4, 5, 6, 7], reserve: row, move: move)
            ..buttons[1] = 0;
      final back = resumed.analyze(undo, {});
      expect(back['verifiedSteps'], 7);
      expect(back['usedItem'], 'undo');
    });
  }

  test('a full tray can miss the post-revival hand and the first pick', () {
    final play = Play(engine);
    for (int i = 0; i <= 7; i++) {
      play.analyze(
          frame(surface.sublist(i), [for (int n = 1; n <= i; n++) n]), {});
    }
    final r = play.analyze(
        frame(surface.sublist(8), [4, 5, 6, 7, 8], reserve: [1, 2, 3]),
        {'returned': true});
    expect(r['usedItem'], 'revive');
    expect(r['verifiedSteps'], 8);
    expect(r['inventory']['move_out'], true);
  });

  test('a triple after a hidden revival is counted once', () {
    final play = Play(engine);
    const faces = [1, 2, 3, 4, 4, 6, 7, 4];
    final tiles = [
      for (final (i, c) in surface.indexed)
        if (i < faces.length) {...c, 'face': faces[i]} else c,
    ];
    for (int i = 0; i <= 6; i++) {
      play.analyze(frame(tiles.sublist(i), faces.take(i).toList()), {});
    }
    final after = frame(tiles.sublist(8), [6, 7], reserve: [1, 2, 3]);
    final r = play.analyze(after, {'returned': true});
    expect(r['verifiedSteps'], 8);
    expect(r['cleared'], 3);
    expect(r['usedItem'], 'revive');
    expect(play.analyze(after, {})['cleared'], 3);
  });

  test('indistinguishable picks around a revival do not assign an undo target',
      () {
    final play = Play(engine);
    final tiles = [...surface]..[7] = {...surface[7], 'face': 7};
    for (int i = 0; i <= 6; i++) {
      play.analyze(
          frame(tiles.sublist(i), [for (int n = 1; n <= i; n++) n]), {});
    }
    final r = play.analyze(
        frame(tiles.sublist(8), [4, 5, 6, 7, 7], reserve: [1, 2, 3]),
        {'returned': true});
    expect(r['outOfSync'], true);
    expect(r['verifiedSteps'], 6);
    expect(r['inventory']['revive'], true);
  });

  test('a confirmed single reserve layer cannot replace itself', () {
    final play = Play(engine);
    final cards = [...surface, card(135, 900, 1)];
    for (int i = 0; i <= 7; i++) {
      play.analyze(
          frame(cards.skip(i).toList(), [for (int j = 1; j <= i; j++) j]), {});
    }
    final after = cards.skip(7).toList();
    final revived =
        play.analyze(frame(after, [4, 5, 6, 7], reserve: [1, 2, 3]), {});
    expect(revived['usedItem'], 'revive');
    final next = frame(after, [4, 5, 6, 7, 1], reserve: [1, 2, 3]);
    final pick = play.analyze(next, {});
    expect(pick['verifiedSteps'], 8);
    expect(pick['inventory'], revived['inventory']);
    engine.close();
    final restored = Play(engine).analyze(next, {});
    expect(restored['verifiedSteps'], 8);
    expect(restored['scores'], pick['scores']);
  });

  test('late join cannot infer the depth of an unchanged reserve', () {
    final play = Play(engine);
    final cards = [
      ...initial,
      ...anchors.map((c) => {...c, 'y': 945})
    ];
    play.analyze(frame(cards, [4, 5, 6, 7], reserve: [1, 2, 3]), {});
    final result =
        play.analyze(frame(cards, [4, 5, 6, 7, 1], reserve: [1, 2, 3]), {});
    expect(result['outOfSync'], true);
    expect(result['verifiedSteps'], 0);
  });

  test('a vertical stack requires the whole measured suffix and a second pick',
      () {
    final stack = card(135, 405, 1, depth: 5);
    engine.evaluate(view([stack, ...initial.skip(1)], []));
    final saved = engine.read(log);
    Json after(Json top) => view([top, ...initial.skip(2)], [1, 2]);
    for (final bad in [
      card(135, 416, 1, depth: 4),
      card(135, 394, 1, depth: 3),
      card(135, 394, 1, depth: 5),
      card(135, 394, 1, depth: 4)..['stack']['path'][3] = [1, -2],
      card(146, 405, 1, depth: 4),
    ]) {
      expect(engine.evaluate(after(bad))['outOfSync'], true);
      expect(engine.read(log), saved);
    }
    final next = after(card(135, 394, 1, depth: 4));
    expect(engine.evaluate(next)['recovered'], 2);
    engine.close();
    expect(engine.evaluate(next)['steps'], 2);
  });

  test('verified stack indices follow the scan order, not the raw stripes', () {
    final play = Play(engine);
    final cards = [...surface];
    cards[1] = card(270, 360, 2, depth: 3);
    engine.cloudMaps = {
      'date': '2026-12-30',
      'daily': {
        'mode': 'ordinary',
        'colors': [],
        'layout': [
          for (final (i, c) in cards.indexed)
            [c['x'] * 8 / 90, c['y'] * 8 / 90, i == 0 || i == 4, []],
        ],
      },
      'world': {'layout': []}
    };
    final start = frame(cards, []);
    final first = play.analyze(start, {});
    expect(first['mappedStacks'], [0, 4]);
    expect(first['blind'], 2);
    expect(start.observed[0]['blind'], false);
    expect(start.observed[1]['blind'], true);
    final next = frame(cards.reversed.toList(), []);
    final reordered = play.analyze(next, {});
    expect(reordered['mappedStacks'], [7, 11]);
    expect(reordered['steps'], 0);
  });

  test('a stationary two-tile mapped stack can look flat across a triple', () {
    // Only one edge is visible. Both raw scans report an ordinary face, but
    // projecting the first one onto the map makes the top a blind stack.
    final milk = card(675, 540, 5);
    final fixed = [...anchors, card(405, 540, 4)];
    final opening = [
      for (var i = 0; i < 3; i++) card(135 + i * 180, 270, 7),
      card(675, 270, 8),
      ...fixed,
      milk
    ];
    engine.cloudMaps = {
      'date': '2026-12-29',
      'daily': {'layout': []},
      'world': {
        'mode': 'ordinary',
        'colors': [],
        'layout': [
          for (final c in opening)
            [c['x'] * 8 / 90, c['y'] * 8 / 90, identical(c, milk), []],
          [
            61,
            48,
            true,
            [opening.length - 1]
          ]
        ]
      }
    };
    expect(engine.evaluate(view(opening, []))['matched'], true);
    expect(engine.evaluate(view(opening.sublist(1), [7]))['steps'], 1);
    final saved = engine.read(log);
    final after = view([...fixed, milk], [8]);
    for (final bad in [
      view([...fixed, card(686, 540, 5)], [8]),
      view([...fixed, card(675, 540, 6)], [8]),
      view([...fixed, milk], [7]),
    ]) {
      expect(engine.evaluate(bad)['outOfSync'], true);
      expect(engine.read(log), saved);
    }
    final result = engine.evaluate(after);
    expect(result['recovered'], 3);
    expect(result['steps'], 4);
    expect(result['matched'], true);
    engine.close();
    expect(engine.evaluate(after)['steps'], 4);
  });

  test('same-site changes can witness a triple but not a shuffle or a new deal',
      () {
    final start =
        initial.map((c) => c['y'] == 405 ? {...c, 'face': 1} : c).toList();
    engine.evaluate(view(start, []));
    final after = view([card(135, 405, 4), ...anchors], []);
    final saved = engine.read(log);
    for (final bad in [
      {...after, 'rules': 'gold'},
      {...after, 'rules': 'color'},
      {
        ...after,
        'spent': ['undo']
      },
      {...after, 'pendingShuffle': true},
      {
        ...after,
        'tray': [4]
      },
      {
        ...after,
        'cards': [card(135, 405, 4), card(720, 180, 8), ...anchors]
      },
    ]) {
      expect(engine.evaluate(bad)['outOfSync'], true);
      expect(engine.read(log), saved);
    }
    final result = engine.evaluate(after);
    expect(result['recovered'], 3);
    expect(result['cleared'], 3);
    expect(engine.evaluate(after)['recovered'], 0);
  });

  test(
      'stationary twins stay pending until a later observation distinguishes the layer',
      () {
    final twins = [card(135, 405, 1), card(315, 405, 1), ...anchors];
    engine.cloudMaps = {
      'date': '2026-12-28',
      'daily': {
        'mode': 'ordinary',
        'colors': [],
        'layout': [
          for (final c in twins) [c['x'] * 8 / 90, c['y'] * 8 / 90, false, []],
          for (var i = 0; i < 2; i++)
            [
              twins[i]['x'] * 8 / 90,
              twins[i]['y'] * 8 / 90,
              false,
              [i]
            ],
        ]
      },
      'world': {'layout': []}
    };
    expect(engine.evaluate(view(twins, []))['cloudMap']['kind'], 'daily');
    final saved = engine.read(log);
    // The two equal tops are ordinary map sites even when a neighbouring
    // edge looks like a measured stack in the intervening screenshot.
    final noisy = [...twins]..[1] = card(315, 405, 1, depth: 3);
    final after = view(noisy.sublist(1), [1, 1]);
    expect(
        engine.evaluate({
          ...after,
          'repeatTray': [1]
        })['outOfSync'],
        true);
    for (int i = 0; i < 3; i++) {
      final retry = engine.evaluate(view(i == 0 ? twins : noisy, [1]));
      expect(retry['awaitingMove'], true);
      expect(retry['comparison']['candidates'], hasLength(2));
      expect(retry['steps'], 0);
      expect(retry['index'], isNull);
      expect(engine.read(log), saved);
    }
    final result = engine.evaluate(after);
    expect(result['recovered'], 2);
    expect(result['steps'], 2);
    expect(jsonDecode(engine.read(log))['steps'], 2);
    engine.close();
    final resumed = engine.evaluate(after);
    expect(resumed['steps'], 2);
    expect(resumed['scores'], result['scores']);
    expect(
        engine.evaluate(view(twins.sublist(2), [1, 1, 1]))['outOfSync'], true);
    final triple = engine.evaluate(view(twins.sublist(2), []));
    // The other stack must still have two layers.
    expect(triple['outOfSync'], true);
    expect(triple['verifiedSteps'], 2);
  });

  test('three identical tops without a map never justify a guess', () {
    final cards = [
      for (final c in initial.take(3)) {...c, 'face': 1},
      ...anchors
    ];
    engine.evaluate(view(cards, [2, 3, 4, 5]));
    final retry = engine.evaluate(view(cards, [2, 3, 4, 5, 1]));
    expect(retry['awaitingMove'], true);
    final comparison = retry['comparison'];
    expect(comparison['candidates'], hasLength(3));
    expect(comparison['beforeTray'], [2, 3, 4, 5]);
    expect(comparison['afterTray'], [2, 3, 4, 5, 1]);
    expect(comparison['before'], hasLength(cards.length));
    expect(
        engine
            .evaluate(view(cards.sublist(1), [2, 3, 4, 5, 1, 1]))['outOfSync'],
        true);
    // Even without a map, later replacements can prove the two picked
    // sites. No undo order is inferred for the group.
    engine.evaluate(view(cards, [2, 3, 4, 5, 1]));
    final after = engine.evaluate(view([
      {...cards.first, 'face': 7},
      {...cards[1], 'face': 8},
      ...cards.skip(2)
    ], [
      2,
      3,
      4,
      5,
      1,
      1
    ]));
    expect(after['steps'], 2);
    expect(after['recovered'], 2);
    expect(after['comparison'], isNull);
  });

  test('two layers at one confirmed site can complete a triple', () {
    final cards = [
      card(135, 405, 1),
      card(315, 405, 1),
      card(495, 405, 1),
      ...anchors,
      card(675, 405, 8)
    ];
    engine.cloudMaps = {
      'date': '2026-12-28',
      'daily': {
        'mode': 'ordinary',
        'colors': [],
        'layout': [
          for (final c in cards) [c['x'] * 8 / 90, c['y'] * 8 / 90, false, []],
          for (final i in [1, 2, 8])
            [
              cards[i]['x'] * 8 / 90,
              cards[i]['y'] * 8 / 90,
              false,
              [i]
            ]
        ]
      },
      'world': {'layout': []}
    };
    engine.evaluate(view(cards, []));
    final single = engine.evaluate(view(cards.sublist(1), [1]));
    expect(single['steps'], 1);
    expect(single['comparison'], isNull);
    final pair = engine.evaluate(view(cards.sublist(1), [1, 1]));
    expect(pair['awaitingMove'], true);
    final cleared = view(cards.sublist(2), []);
    final result = engine.evaluate(cleared);
    expect(result['steps'], 3);
    expect(result['recovered'], 2);
    expect(result['cleared'], 3);
    engine.close();
    final replay = engine.evaluate(cleared);
    expect(replay['steps'], 3);
    expect(replay['cleared'], 3);
    expect(replay['scores'], result['scores']);
  });

  test('a later replacement cannot reverse the observed tray order', () {
    final cards = [
      card(135, 405, 1),
      card(315, 405, 1),
      card(495, 405, 2),
      ...anchors
    ];
    engine.evaluate(view(cards, []));
    final saved = engine.read(log);
    expect(engine.evaluate(view(cards, [1]))['awaitingMove'], true);
    final now = [
      {...cards.first, 'face': 4},
      cards[1],
      ...anchors
    ];
    for (int i = 0; i < 3; i++) {
      expect(engine.evaluate(view(now, [2, 1]))['outOfSync'], true);
    }
    expect(engine.read(log), saved);
    expect(engine.evaluate(view(now, [1, 2]))['recovered'], 2);
  });
}
