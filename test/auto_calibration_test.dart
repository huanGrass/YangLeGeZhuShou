import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:tile_snapshot/home.dart';
import 'package:tile_snapshot/main.dart';
import 'package:tile_snapshot/planner.dart';
import 'package:tile_snapshot/policy_runtime.dart';
import 'package:tile_snapshot/round.dart';
import 'strategy_test.dart' show Json, card, view;

void main() {
  final sources = {
    for (final f in Directory('policy').listSync().whereType<File>())
      f.uri.pathSegments.last: f.readAsStringSync()
  };
  const log = 'round-v1.json';
  final cards = [
    for (int i = 0; i < 9; i++)
      card(135 + i % 3 * 180, 405 + i ~/ 3 * 180, 1 + i ~/ 3)
  ];
  Json shot(List<Json> tiles, List<int> hand) =>
      view(tiles, hand)..['autoCalibrate'] = true;

  PolicyRuntime mapped() {
    final rt = PolicyRuntime(sources, null);
    addTearDown(rt.close);
    rt.cloudMaps = {
      'date': '2027-01-02',
      'daily': {
        'mode': 'ordinary',
        'colors': [],
        'layout': [
          for (final c in cards) [c['x'] * 8 / 90, c['y'] * 8 / 90, false, []],
          for (final (i, c) in cards.indexed)
            [
              c['x'] * 8 / 90,
              c['y'] * 8 / 90,
              false,
              [i]
            ]
        ]
      },
      'world': {'layout': []}
    };
    return rt;
  }

  for (final follow in [true, false]) {
    test('a provisional gold frame is independently checked, followed=$follow',
        () {
      final rt = mapped();
      final start = rt.evaluate(shot(cards, []));
      expect(start['complete'], true);
      final choice = cards[start['index']];
      final int face = choice['face'];
      final saved = rt.read(log);
      final pending = shot(cards.reversed.toList(), [face]);
      for (int i = 0; i < 3; i++) {
        final next = rt.evaluate(pending);
        expect(next['calibration'], 'recommended', reason: '$next');
        expect(next['projected'], true, reason: '$next');
        expect(next['estimatedPicks'], [
          [choice['x'], choice['y'], face]
        ]);
        expect(next['alternatives'], 3);
        expect(next['index'], isNotNull);
        expect(next['estimatedSteps'], 1);
        expect(next['rejoinedAt'], 0);
        expect(next['learning'], false);
        expect(rt.read(log), saved);
      }
      final actual = follow
          ? choice
          : cards.firstWhere((c) => c['face'] == face && c != choice);
      final after = shot([...cards]..remove(actual), [face, face]);
      final result = rt.evaluate(after);
      expect(result['recalibrated'], true, reason: '$result');
      expect(result['steps'], 2);
      expect(result['recovered'], 2);
      expect(result['estimatedSteps'], isNull);
      expect(jsonDecode(rt.read(log))['steps'], 2);
      rt.close();
      final resumed = rt.evaluate(after);
      expect(resumed['steps'], 2);
      expect(resumed['restoredItems'], isNotNull);
    });
  }

  test('strict mode, bad evidence and returning to the old board', () {
    final rt = mapped();
    final start = rt.evaluate(shot(cards, []));
    final int face = cards[start['index']]['face'];
    final saved = rt.read(log);
    for (final bad in [
      shot(cards, [face])..['autoCalibrate'] = false,
      shot(cards, [16]),
      shot(cards, [face])..['spent'] = ['shuffle'],
      shot(cards, [face])..['returned'] = true,
      shot(cards, [face])..['pendingShuffle'] = true,
      shot(cards, [face])..['pitch'] = 102,
      shot([...cards, card(720, 900, 8)], [face]),
    ]) {
      expect(rt.evaluate(bad)['outOfSync'], true);
      expect(rt.read(log), saved);
    }
    final next = shot(cards, [face]);
    expect(rt.evaluate(next)['estimatedSteps'], 1);
    expect(rt.evaluate({...next, 'autoCalibrate': false})['outOfSync'], true);
    expect(rt.evaluate(next)['estimatedSteps'], 1);
    final reverted = rt.evaluate(shot(cards, []));
    expect(reverted['steps'], 0);
    expect(reverted['calibration'], isNull);
    expect(rt.read(log), saved);
  });

  test(
      'a late top after revival is provisional and cannot rewrite the last pick',
      () {
    final stable = [
      card(180, 360, 5), // A second copy of the picked face stays put.
      card(360, 360, 3),
      card(540, 360, 7),
      card(180, 540, 3),
      card(720, 900, 8, depth: 3),
      for (var i = 0; i < 3; i++)
        {...card(330 + 110 * i, 1230, i + 8), 'reserve': true},
    ];
    final source = {...card(450, 900, 5), 'marked': true};
    final extra = card(405, 720, 8);
    Json frame(List<Json> tiles, List<int> hand) =>
        view(tiles, hand, available: {'move_out', 'undo', 'shuffle'})
          ..['autoCalibrate'] = true;
    final before = frame([...stable, source], [1, 2, 3, 4]);
    final after = frame([...stable, extra], [1, 2, 3, 4, 5]);
    final rt = PolicyRuntime(sources, null);
    addTearDown(rt.close);
    final first = rt.evaluate(before);
    expect(rt.hasSavedRounds, false);
    for (final bad in [
      {...after, 'autoCalibrate': false},
      {
        ...after,
        'tray': [1, 2, 3, 4, 6]
      },
      {
        ...after,
        'spent': ['shuffle']
      },
      {...after, 'returned': true},
      {...after, 'reviveUncertain': true},
      frame([...stable, extra, card(720, 540, 9)], [1, 2, 3, 4, 5]),
      frame(
          [...stable]
            ..removeLast()
            ..add(extra),
          [1, 2, 3, 4, 5]),
      frame([
        ...stable.take(7),
        {...stable.last, 'face': 11},
        extra,
      ], [
        1,
        2,
        3,
        4,
        5
      ]),
    ]) {
      expect(rt.evaluate(bad)['outOfSync'], true, reason: '$bad');
    }
    for (int i = 0; i < 3; i++) {
      final result = rt.evaluate(after);
      expect(result['index'], isNotNull, reason: '$result');
      expect(result['rejoinedAt'], first['steps']);
      expect(result['estimatedSteps'], first['steps'] + 1);
      expect(result['estimatedPicks'], [
        [450, 900, 5]
      ]);
      expect(rt.hasSavedRounds, false);
    }
    expect(rt.evaluate(before)['recalibrated'], true);
    final regular = rt.evaluate(frame(stable, [1, 2, 3, 4, 5]));
    expect(regular['steps'], first['steps'] + 1);
    expect(regular['estimatedSteps'], isNull);
  });

  Board capture(List<int> hand) => Board({
        'w': 900,
        'h': 1685,
        'trayY': 1315,
        'pitch': 90,
        'error': '',
        'hand': hand,
        'cards': [
          for (final c in cards) [c['x'], c['y'], 90, c['face'], 0]
        ],
        'observed': cards,
      });

  test('score retry and fallback never fill an unmatched seventh slot',
      () async {
    final scoring = ScoreRecovery();
    int calls = 0;
    final board = capture([1, 1, 2, 3, 4, 5]);
    final retried = await scoring.score(board, (ignore) async {
      if (++calls == 1) throw 'planner';
      expect(ignore, true);
      return {'index': 1};
    });
    expect(retried['index'], 1);
    final quick = await scoring.score(board, (_) async => throw 'planner');
    expect(quick['scoreFailure'], 'P03');
    expect(board.tiles[quick['index']].face, 1);
    expect(quickAdvice(capture([1, 2, 3, 4, 5, 6]), 'P05'), isNull);
    await expectLater(scoring.score(board, (_) async => throw 'patterns'),
        throwsA('patterns'));
  });

  test('slow answer cannot replace newer hints or queue another pick',
      () async {
    final scoring = ScoreRecovery(deadline: Duration.zero);
    final board = capture([2, 2]);
    final late = Completer<Json>();
    final fast = await scoring.score(board, (_) => late.future);
    expect(fast['scoreFailure'], 'P05');
    expect(board.tiles[fast['index']].face, 2);
    final next =
        await scoring.score(capture([3, 3]), (_) => fail('queued twice'));
    expect(cards[next['index']]['face'], 3);
    late.complete({'index': 0});
    await Future<void>.delayed(Duration.zero);
    final full = await scoring.score(board, (ignore) async {
      expect(ignore, true);
      return {'index': 4};
    });
    expect(full, {'index': 4});
  });

  testWidgets('automatic calibration starts enabled and can be disabled',
      (t) async {
    await t.pumpWidget(TileApp(grab: (_, last) async => throw 'window'));
    AssistantHome home() => t.widget<AssistantHome>(find.byType(AssistantHome));
    expect(home().autoCalibrate, true);
    await t.tap(find.text('严格核对'));
    await t.pump();
    expect(home().autoCalibrate, false);
    await t.tap(find.text('自动校准'));
    await t.pump();
    expect(home().autoCalibrate, true);
  });
}
