import 'dart:typed_data';
import 'package:flutter/material.dart' show MaterialApp, Switch;
import 'package:flutter_test/flutter_test.dart';
import 'package:tile_snapshot/frame_stability.dart';
import 'package:tile_snapshot/game_hints.dart';
import 'package:tile_snapshot/main.dart' show ReviewPage;
import 'package:tile_snapshot/mobile.dart';
import 'package:tile_snapshot/planner.dart';
import 'package:tile_snapshot/round.dart';

const order = [1, 0, 2, 5, 3, 4];
const advice = <String, dynamic>{
  'profile': 'ordinary',
  'complete': true,
  'index': 1,
  'scoreMode': 'beam',
  'scores': [2, 9, 1, 3, 4, 5, 6, 7, 8],
  'multiPick': order,
};

Board frame(
    {List<int> gone = const [],
    List<int> hand = const [],
    int window = 42,
    int at = 99,
    String theme = '',
    bool offBoard = false,
    List<int> buttons = const [],
    int trayY = 450,
    String error = ''}) {
  final cards = [
    for (int i = 0; i < 9; i++)
      if (!gone.contains(i))
        {
          'x': 100 + i % 3 * 100,
          'y': 100 + i ~/ 3 * 100,
          'face': i ~/ 3 + 1,
          'parents': <int>[]
        },
  ];
  return Board({
    'w': 400,
    'h': 600,
    'trayY': trayY,
    'buttons': buttons,
    'pitch': 90,
    'error': error,
    'theme': theme,
    'offBoard': offBoard,
    'hand': hand,
    'observed': cards,
    'cards': [
      for (final c in cards) [c['x'], c['y'], 90, c['face'], null]
    ],
  }, client: window, capturedAt: at);
}

class _CountingPlanner extends Planner {
  _CountingPlanner({this.route = order});
  final List<int> route;
  int calls = 0;
  @override
  Future<Map<String, dynamic>> send(Board? b,
      [Map<String, dynamic> options = const {}, PlanProgress? progress]) async {
    calls++;
    if (b!.tiles.length == 9 && options['multiStep'] == true)
      return {...advice, 'multiPick': route};
    return {'index': 0, 'verifiedSteps': 9 - b.tiles.length};
  }
}

// Observe every clear, even if the replacement arrives in the same UI frame.
class _VisibleHints extends GameHints {
  final targets = <int?>[];
  final shown = <List<int>>[];
  @override
  void clear() => targets.add(null);
  @override
  Future<void> sync(Board board, Board frame, int limit, {int skip = 0}) async {
    targets.add(skip > 0 ? board.tiles[board.numbered[skip]].x : board.best?.x);
    shown.add(board.numbered.skip(skip).toList());
  }
}

Uint8List pixelsWithChanges(Board board, List<int> moved) {
  final pixels = Uint8List(board.width * board.height * 4);
  for (final i in moved) {
    final tile = board.tiles[i];
    for (int y = tile.y - 28; y <= tile.y + 28; y++) {
      final start = 4 * (board.width * y + tile.x - 28);
      pixels.fillRange(start, start + 56 * 4, 255);
    }
  }
  return pixels;
}

void main() {
  testWidgets(
      'Windows follows numbered faces through several unreadable frames',
      (t) async {
    final planner = _CountingPlanner();
    final hints = _VisibleHints();
    final original = frame();
    int now = 1000;
    var error = '';
    List<int> changed = [];
    bool landed = false;
    bool duplicate = false;
    Future<void> tick(int ms) async {
      now += ms;
      await t.pump(Duration(milliseconds: ms));
      await t.pump();
    }

    await t.pumpWidget(MaterialApp(
        home: ReviewPage(
            planner: planner,
            hints: hints,
            grab: (_, previous) async => (
                  board: frame(
                      at: now,
                      gone: landed ? [1, 0] : [],
                      hand: landed ? [1, 1] : [],
                      error: error,
                      theme: error == 'slot' ? 'floor' : '',
                      trayY: error == 'tray' ? 0 : 450),
                  pixels:
                      duplicate ? null : pixelsWithChanges(original, changed)
                ))));
    await t.tap(find.byType(Switch));
    await t.pumpAndSettle();
    await t.tap(find.text('启动提示'));
    await tick(0);
    await tick(360);
    expect(hints.targets.last, 200);
    hints.targets.clear();
    duplicate = true;
    await tick(160);
    expect(hints.targets, [200]);
    duplicate = false;
    error = 'motion';
    changed = [7]; // Unrelated motion cannot advance the route.
    await tick(160);
    expect(hints.targets, [200]);
    error = 'slot';
    changed = [1, 7, 8]; // The very first change overlaps two other tiles.
    await tick(160);
    expect(hints.targets.last, 100);
    for (final code in ['motion', 'unknown', 'tray']) {
      error = code;
      changed = [6, 7]; // The first cell can expose the same face again.
      await tick(160);
    }
    expect(hints.targets, [200, 100, 100, 100, 100]);
    changed = [0, 6];
    await tick(160);
    // The second change could still be the first tile passing the badge.
    expect(hints.targets.last, 100);
    error = '';
    landed = true;
    await tick(160);
    expect(hints.targets.last, 300);
    expect(planner.calls, 1); // No inferred steps reached the game history.
    await t.tap(find.text('停止提示'));
    await tick(0);
  });

  test('visual uncertainty is bounded and cannot authorize a different scene',
      () {
    final b = frame()..apply(advice);
    final run = PickRun((board: b, pixels: pixelsWithChanges(b, [])));
    bool check(Board other, List<int> changed) =>
        run.follow((board: other, pixels: pixelsWithChanges(b, changed)));
    expect(check(frame(at: 200, error: 'motion'), []), isTrue);
    expect(check(frame(at: 360, error: 'unknown'), [7]), isTrue);
    expect(check(frame(at: 520, error: 'unknown'), [7]), isFalse);
    expect(run.skipped, 0);
    expect(check(frame(at: 550, error: 'motion'), order), isFalse);
    expect(check(frame(at: 560, error: 'slot', offBoard: true), [1]), isFalse);
    expect(check(frame(at: 570, error: 'slot', window: 43), [1]), isFalse);
    expect(check(frame(at: 580, error: 'blank'), [1]), isFalse);
    expect(check(frame(at: 590, error: 'slot'), [1]), isTrue);
    expect(check(frame(at: 1389, error: 'tray'), [1, 7]), isTrue);
    expect(check(frame(at: 1390, error: 'tray'), [1, 7]), isFalse);
    expect(run.refreshDue, isFalse);
    expect(run.skipped, 1);
    expect(b.best, b.tiles[1]);
    expect(b.hand, isEmpty);
  });

  testWidgets('Windows keeps gold on step two across flight, pause and rescore',
      (t) async {
    final planner = _CountingPlanner();
    final hints = _VisibleHints();
    final original = frame();
    int now = 1000;
    var taken = false, flying = false;
    Future<void> tick(int ms) async {
      now += ms;
      await t.pump(Duration(milliseconds: ms));
      await t.pump();
    }

    await t.pumpWidget(MaterialApp(
        home: ReviewPage(
            planner: planner,
            hints: hints,
            grab: (_, previous) async {
              final pixels = pixelsWithChanges(original, flying ? [1, 7] : []);
              return (
                board: frame(
                    gone: taken ? [1] : [],
                    hand: taken ? [1] : [],
                    at: now,
                    error: flying ? 'motion' : '',
                    trayY: taken ? 453 : 450,
                    buttons: [
                      1,
                      !taken
                          ? 0
                          : flying
                              ? -1
                              : 1,
                      1
                    ]),
                pixels: pixels
              );
            })));
    await t.tap(find.byType(Switch));
    await t.pumpAndSettle();
    await t.tap(find.text('启动提示'));
    await tick(0);
    await tick(360);
    expect(hints.targets.last, 200);
    hints.targets.clear();
    taken = true;
    await tick(160);
    expect(hints.targets, [100]);
    flying = true;
    await tick(160);
    flying = false;
    for (int i = 0; i < 4; i++) await tick(160);
    expect(planner.calls, 1);
    for (int i = 0; i < 8; i++) await tick(160);
    expect(planner.calls, 2);
    expect(hints.targets.length, greaterThanOrEqualTo(6));
    expect(hints.targets, everyElement(100));
    await t.tap(find.text('停止提示'));
    await tick(0);
    expect(hints.targets.last, isNull);
  });

  test('a spent tool cancels the gold outline even with a matching tray', () {
    final start = frame(buttons: [1, 1, 1])..apply(advice);
    final run = PickRun((board: start, pixels: null));
    final spent = frame(gone: [1], hand: [1], buttons: [1, 0, 1], at: 260);
    expect(run.follow((board: spent, pixels: null)), isFalse);
    expect(run.refreshDue, isFalse);
  });

  testWidgets('Windows keeps 3 and 4 throughout a flight over 4', (t) async {
    const route = [1, 0, 2, 3];
    final planner = _CountingPlanner(route: route);
    final hints = _VisibleHints();
    final original = frame();
    int now = 1000;
    List<int> gone = [], hand = [];
    var error = '';
    Future<void> tick(int ms) async {
      now += ms;
      await t.pump(Duration(milliseconds: ms));
      await t.pump();
    }

    await t.pumpWidget(MaterialApp(
        home: ReviewPage(
            planner: planner,
            hints: hints,
            grab: (_, previous) async => (
                  board: frame(at: now, gone: gone, hand: hand, error: error),
                  pixels: pixelsWithChanges(original, gone)
                ))));
    await t.tap(find.byType(Switch));
    await t.pumpAndSettle();
    await t.tap(find.text('启动提示'));
    await tick(0);
    await tick(360);
    expect(hints.shown.last, route);
    hints.targets.clear();
    gone = [1];
    hand = [1];
    await tick(160);
    expect(hints.shown.last, [0, 2, 3]);

    // The second pick is directly above the fourth. The recognizer can
    // report a missing face on one capture and motion on the next.
    gone = [1, 0, 3];
    for (error in ['', 'motion', 'slot', '']) {
      await tick(160);
      expect(hints.shown.last, [2, 3]);
    }
    hand = [1, 1];
    gone = [1, 0];
    await tick(160);
    expect(hints.shown.last, [2, 3]);

    // All four faces appear missing while 3 flies past the last badge.
    gone = route;
    for (error in ['motion', '', 'tray', '']) {
      await tick(160);
      expect(hints.shown.last, [3]);
    }
    gone = [1, 0, 2];
    hand = [];
    await tick(160);
    expect(hints.shown.last, [3]);
    expect(hints.targets, isNot(contains(null)));
    expect(planner.calls, 1);
    gone = route;
    hand = [2];
    await tick(160);
    expect(hints.targets.last, isNull);
    await tick(160);
    expect(planner.calls, 2);
    await t.tap(find.text('停止提示'));
    await tick(0);
  });

  test('a flying tile reaching a lower target on a later scan cannot skip it',
      () {
    final b = frame()
      ..apply({
        ...advice,
        'multiPick': [1, 4, 7]
      });
    final run = PickRun((board: b, pixels: pixelsWithChanges(b, [])));
    for (final (time, missing, error) in [
      (200, [1], 'motion'),
      (360, [1, 4], 'motion'),
      (520, [1, 4], ''),
      (680, [1, 7], ''),
    ]) {
      expect(
          run.follow((
            board: frame(at: time, gone: missing, error: error),
            pixels: pixelsWithChanges(b, missing)
          )),
          isTrue);
      expect(run.skipped, 1);
      expect(run.settled, isFalse);
    }
    expect(
        run.follow((board: frame(at: 840, gone: [1], hand: [1]), pixels: null)),
        isTrue);
    expect(run.settled, isTrue);
    expect(run.skipped, 1);
    // A real detour leaves a different tray, even at the same covered site.
    expect(
        run.follow(
            (board: frame(at: 1000, gone: [1, 7], hand: [1, 3]), pixels: null)),
        isFalse);
  });

  test('an isolated change on a later badge cannot confirm a move', () {
    final b = frame()..apply(advice);
    final run = PickRun((board: b, pixels: null));
    bool seen(int at) =>
        run.follow((board: frame(at: at, gone: [5]), pixels: null));
    expect(seen(200), isTrue);
    expect(seen(360), isTrue);
    expect(run.skipped, 0);
    expect(run.settled, isFalse);
    expect(seen(520), isFalse);
  });

  test('one flight can straddle both remaining badges after a pause', () {
    final b = frame()
      ..apply({
        ...advice,
        'multiPick': [1, 3, 4],
        'pickOffset': 1,
        'scoreMode': 'sequence'
      });
    final run = PickRun((board: b, pixels: pixelsWithChanges(b, [])));
    final overlap = pixelsWithChanges(b, [1, 3, 4]);
    for (final next in [
      frame(at: 200, error: 'motion'),
      frame(at: 360, gone: [1, 3, 4]),
      frame(at: 520, error: 'unknown'),
      frame(at: 680, gone: [1, 3, 4], hand: [1]),
    ]) {
      expect(run.follow((board: next, pixels: overlap)), isTrue);
      expect(b.pickOffset + run.skipped, 2);
    }
    expect(
        run.follow((
          board: frame(at: 840, gone: [1], hand: [1]),
          pixels: pixelsWithChanges(b, [1])
        )),
        isTrue);
    expect(run.settled, isTrue);
    expect(run.skipped, 1);
  });

  test('a covered final badge survives only until confirmation or timeout', () {
    final b = frame()
      ..apply({
        ...advice,
        'multiPick': [1, 4]
      });
    final pixels = pixelsWithChanges(b, [1, 4]);
    PickRun start() => PickRun((board: b, pixels: pixelsWithChanges(b, [])));
    bool cover(PickRun run, int time, {String error = ''}) => run.follow(
        (board: frame(at: time, gone: [1, 4], error: error), pixels: pixels));
    final run = start();
    expect(cover(run, 200, error: 'motion'), isTrue);
    expect(cover(run, 360), isTrue);
    expect(run.skipped, 1);
    expect(cover(run, 999, error: 'slot'), isTrue);
    expect(cover(run, 1000), isFalse);
    expect(run.refreshDue, isFalse);
    final finished = start();
    expect(cover(finished, 200), isTrue);
    expect(
        finished.follow((
          board: frame(at: 360, gone: [1, 4], hand: [1, 2]),
          pixels: pixels
        )),
        isFalse);
  });

  for (final end in ['timeout', 'finish', 'wrong pick', 'switch off']) {
    testWidgets('monitor keeps the route without rescoring until $end',
        (t) async {
      final planner = _CountingPlanner();
      int now = 1000;
      List<int> gone = [], hand = [];
      final rgba = Uint8List(400 * 600 * 4);
      Future<void> tick(int ms) async {
        now += ms;
        await t.pump(Duration(milliseconds: ms));
        await t.pump();
      }

      // Handle zero runs the real timer and planner dispatch without creating
      // a desktop window in the test process.
      await t.pumpWidget(MaterialApp(
          home: ReviewPage(
              planner: planner,
              grab: (_, previous) async => (
                    board: frame(window: 0, at: now, gone: gone, hand: hand),
                    pixels: rgba
                  ))));
      await t.tap(find.byType(Switch));
      await t.pumpAndSettle();
      await t.tap(find.text('启动提示'));
      await tick(0);
      await tick(360);
      expect(planner.calls, 1);
      gone = [1];
      hand = [1];
      await tick(160);
      await tick(160);
      expect(find.textContaining('第 2 张'), findsOneWidget);
      gone = [1, 0, 2];
      hand = [];
      await tick(160);
      await tick(160);
      expect(find.textContaining('第 4 张'), findsOneWidget);
      expect(planner.calls, 1);
      if (end == 'timeout') {
        for (int i = 0; i < 11; i++) {
          await tick(160);
          expect(planner.calls, 1);
        }
        await tick(160);
      } else {
        if (end == 'finish') gone = order;
        if (end == 'wrong pick') {
          gone = [1, 0, 2, 7];
          hand = [3];
        }
        if (end == 'switch off') {
          await t.tap(find.byType(Switch));
          await tick(0);
        }
        await tick(160);
        await tick(end == 'switch off' ? 360 : 160);
      }
      expect(planner.calls, 2);
      expect(find.textContaining('按编号继续'), findsNothing);
      await t.tap(find.text('停止提示'));
      await tick(1000);
      expect(planner.calls, 2);
    });
  }

  test('Android order is independent of how many alternative scores are shown',
      () {
    final b = frame()..apply(advice);
    expect(b.numbered, order);
    expect(b.ranked(3), [1, 8, 7]);
    for (final limit in [1, 3, 110]) {
      final payload = mobileHints(b, limit);
      expect(payload['stepCount'], 6);
      final marks = payload['marks'] as List;
      expect(marks, hasLength({...order, ...b.ranked(limit)}.length));
      for (final (i, index) in order.indexed) {
        expect(marks[i].take(2), [b.tiles[index].x, b.tiles[index].y]);
        expect(marks[i][4], i == 0 ? 'first' : 'score');
      }
      expect(marks.where((m) => m[3] != ''),
          hasLength(limit == 1 ? 0 : b.ranked(limit).length));
    }
    b.apply({...advice, 'multiPick': null, 'sequence': order});
    expect(b.numbered, isEmpty);
    expect(mobileHints(b, 1), isNot(contains('stepCount')));
    expect(mobileHints(b, 1)['marks'].single[3], '首选');
  });

  test('numbered picks use projected stack positions on a verified map', () {
    final b = frame();
    b.observed[5]['blind'] = true;
    b.apply({
      ...advice,
      'mappedStacks': [8]
    });
    expect(b.numbered, order);
    expect(b.observed[5]['blind'], true);
    b.observed[5]['blind'] = false;
    b.apply({
      ...advice,
      'mappedStacks': [5]
    });
    expect(b.numbered, isEmpty);
  });

  test('a stale or unsafe group cannot leave stray labels', () {
    final b = frame();
    for (final change in <Map<String, dynamic>>[
      {
        'multiPick': [1]
      },
      {'pickOffset': 1},
      {'pickOffset': -1, 'scoreMode': 'sequence'},
      {'pickOffset': '2', 'scoreMode': 'sequence'},
      {'pickOffset': 1, 'scoreMode': 'sequence'},
      {
        'multiPick': [...order, 6]
      },
      {
        'multiPick': [1, 1]
      },
      {
        'multiPick': [1, 9]
      },
      {
        'multiPick': [0, 1]
      },
      {'profile': 'gold'},
      {'complete': false},
      {'scoreMode': 'probe'},
      {'risk': '复活'},
      {'item': 'undo'},
      {'awaitingMove': true},
      {'outOfSync': true},
    ]) {
      b.apply({...advice, ...change});
      expect(b.numbered, isEmpty, reason: '$change');
    }
    for (final change in <Map<String, dynamic>>[
      {
        'parents': [0]
      },
      {'blind': true},
      {'reserve': true},
      {'face': 7},
      {'x': 1},
    ]) {
      final other = frame();
      other.observed[5].addAll(change);
      other.apply(advice);
      expect(other.numbered, isEmpty, reason: '$change');
    }
  });

  testWidgets('a verified pause keeps the same badges through the last tile',
      (tester) async {
    final group = order.take(4).toList();
    final original = frame()..apply({...advice, 'multiPick': group});
    await tester.runAsync(() async {
      for (final count in [1, 2, 3]) {
        final remaining = frame(
            gone: group.take(count).toList(),
            hand: count == 3 ? [] : List.filled(count, 1));
        final picks = [
          for (final id in group.skip(count))
            remaining.tiles.indexWhere((t) =>
                t.x == original.tiles[id].x && t.y == original.tiles[id].y)
        ];
        remaining.apply({
          'profile': 'ordinary',
          'complete': true,
          'scoreMode': 'sequence',
          'index': picks.first,
          'multiPick': picks,
          'pickOffset': count,
        });
        expect(remaining.numbered, picks);
        expect(remaining.groupLength, 4);
        final android = mobileHints(remaining, 3);
        expect(android['stepCount'], 4 - count);
        expect(android['pickOffset'], count);
        expect((android['marks'] as List).length, 4 - count);
        expect((android['marks'] as List).every((m) => m[3] == ''), true);
        // Redrawing after a fresh score must produce the same Windows
        // outline and actual digits as continuing without a pause.
        final before = await drawHints(original, 1, skip: count);
        final after = await drawHints(remaining, 3);
        expect(after, before);
        if (count < 3) {
          expect(await drawHints(remaining, 1, skip: 1),
              await drawHints(original, 1, skip: count + 1));
        }
      }
    });
  });

  test('Windows keeps the remaining labels only after a matching partial move',
      () {
    final b = frame()..apply(advice);
    expect(frame(gone: [1], hand: [1]).pickedPrefix(b), 1);
    expect(frame(gone: [1, 0, 2]).pickedPrefix(b), 3);
    expect(frame(gone: [1, 0, 2, 5], hand: [2]).pickedPrefix(b), 4);
    expect(frame(gone: [0], hand: [1]).pickedPrefix(b), 0);
    expect(frame(gone: [1], hand: [2]).pickedPrefix(b), 0);
    expect(frame(gone: [1], hand: [1], window: 43).pickedPrefix(b), 0);
    expect(frame(gone: order).pickedPrefix(b), 0);
  });

  test('a visible triple keeps the next badge without confirming the hand', () {
    final b = frame(hand: [1, 1, 4, 4, 5, 7])
      ..apply({...advice, 'multiPick': order.take(4).toList()});
    final run = PickRun((board: b, pixels: null));
    final during = frame(at: 200, gone: [1], hand: [1, 1, 1, 4, 4, 5, 7]);
    expect(during.pickedPrefix(b, allowFalling: true, requireTray: true), 0);
    expect(run.follow((board: during, pixels: null)), isTrue);
    expect(run.skipped, 1);
    expect(
        frame(gone: [1], hand: [1, 1, 1, 4, 5, 4, 7])
            .pickedPrefix(b, allowFalling: true),
        0);
    final settled = frame(at: 520, gone: [1], hand: [4, 4, 5, 7]);
    expect(run.follow((board: settled, pixels: null)), isTrue);
    expect(run.skipped, 1);
  });

  testWidgets('Windows draws all badges and retires consumed ones',
      (tester) async {
    final b = frame()..apply(advice);
    final partial = frame(gone: [1, 0, 2]);
    Uint8List? displayed;
    final hints = GameHints(send: (board, rgba) {
      displayed = rgba;
      return 1;
    });
    bool badge(int index) {
      final t = b.tiles[index];
      return displayed![((t.y - 22) * b.width + t.x) * 4 + 3] > 0;
    }

    await tester.runAsync(() async {
      displayed = await drawHints(b, 1);
      expect(order.every(badge), isTrue);
      expect(badge(8), isFalse);
      await hints.showRemaining(b, partial, 3);
      expect(order.take(3).any(badge), isFalse);
      expect(order.skip(3).every(badge), isTrue);
      hints.clear();
      expect(displayed, isNull);
    });
  });

  test('only an advance restarts the two second quiet period', () {
    final b = frame()..apply(advice);
    final run = PickRun((board: b, pixels: null));
    bool seen(int time, List<int> gone, List<int> hand) => run
        .follow((board: frame(gone: gone, hand: hand, at: time), pixels: null));
    expect(seen(200, [1], []), isTrue); // first tile is still falling
    expect(seen(340, [1], [1]), isTrue);
    expect(
        seen(950, [1, 0, 2], []), isTrue); // a triple, two taps between reads
    expect(run.skipped, 3);
    expect(seen(1749, [1, 0, 2], []), isTrue);
    expect(seen(2949, [1, 0, 2], []), isTrue);
    expect(seen(2950, [1, 0, 2], []), isFalse);
    expect(b.numbered, order);
    expect(b.best, b.tiles[1]);
  });

  test('regression, wrong order, a different tray or finishing ends the run',
      () {
    final b = frame()..apply(advice);
    for (final other in [
      frame(gone: [1], hand: [1]),
      frame(gone: [1, 0, 5], hand: [1, 1, 2]),
      frame(gone: [1, 0], hand: [2]),
      frame(gone: order),
      frame(gone: [1, 0], hand: [1, 1], window: 43),
      frame(gone: [1, 0], hand: [1, 1], at: 0),
    ]) {
      final run = PickRun((board: b, pixels: null));
      expect(
          run.follow((board: frame(gone: [1, 0], hand: [1, 1]), pixels: null)),
          isTrue);
      expect(run.follow((board: other, pixels: null)), isFalse);
    }
  });

  test('transient slot errors keep only a visible prefix in the same window',
      () {
    final b = frame()..apply(advice);
    final run = PickRun((board: b, pixels: pixelsWithChanges(b, [])));
    bool moving(List<int> moved, {String error = 'slot', int window = 42}) =>
        run.follow((
          board: frame(error: error, window: window),
          pixels: pixelsWithChanges(b, moved)
        ));

    expect(moving([1]), isTrue);
    expect(moving([1, 0], error: 'motion'), isTrue);
    expect(moving([1, 0, 8]), isTrue);
    expect(run.skipped, 1);
    expect(
        run.follow((
          board: frame(gone: [1, 0], hand: [1, 1]),
          pixels: pixelsWithChanges(b, [1, 0])
        )),
        isTrue);
    expect(run.skipped, 2);
    expect(moving([1, 0, 5]), isTrue); // Brief overlap on a later badge.
    expect(run.skipped, 2);
    expect(moving([1, 0], window: 43), isFalse);
    expect(moving([1, 0], error: 'blank'), isFalse);
    expect(moving(order), isFalse);
  });

  test('a repeated overlap waits for the tray before skipping a badge', () {
    final b = frame()..apply(advice);
    final run = PickRun((board: b, pixels: pixelsWithChanges(b, [])));
    for (final sample in [
      frame(at: 200, error: 'motion'),
      frame(at: 360, error: 'motion'),
      frame(at: 520, gone: [1, 0], hand: [1]),
    ]) {
      expect(run.follow((board: sample, pixels: pixelsWithChanges(b, [1, 0]))),
          isTrue);
      expect(run.skipped, 1);
    }
    expect(run.follow((board: frame(at: 680, gone: [1, 0, 2]), pixels: null)),
        isTrue);
    expect(run.skipped, 3);
  });

  test('a flying tile cannot skip the second target in one frame', () {
    final b = frame()..apply(advice);
    final run = PickRun((board: b, pixels: pixelsWithChanges(b, [])));
    expect(
        run.follow((
          board: frame(at: 200, error: 'motion'),
          pixels: pixelsWithChanges(b, [1, 0])
        )),
        isTrue);
    expect(run.skipped, 1);
    expect(
        run.follow((
          board: frame(at: 360, gone: [1], hand: [1]),
          pixels: pixelsWithChanges(b, [1])
        )),
        isTrue);
    expect(run.skipped, 1);
    expect(
        run.follow((
          board: frame(at: 520, error: 'motion'),
          pixels: pixelsWithChanges(b, [1, 5])
        )),
        isTrue);
    expect(run.skipped, 1);
    expect(
        run.follow((
          board: frame(at: 2200, gone: [1], hand: [1]),
          pixels: pixelsWithChanges(b, [1])
        )),
        isFalse);
    expect(run.refreshDue, isTrue);
  });

  testWidgets('the gold and cyan rings advance without a blank frame',
      (t) async {
    final b = frame()..apply(advice);
    final updates = <Uint8List?>[];
    final hints = GameHints(send: (board, rgba) {
      expect(board, isNotNull);
      updates.add(rgba);
      return 1;
    });
    bool hasColor(int i, bool cyan) {
      final tile = b.tiles[i], pixels = updates.last!;
      final k = (tile.y * b.width + tile.x + 43) * 4;
      return pixels[k + 3] > 220 &&
          (cyan
              ? pixels[k] < 120 && pixels[k + 1] > 200 && pixels[k + 2] > 230
              : pixels[k] > 200 && pixels[k + 1] > 135);
    }

    await t.runAsync(() async {
      await hints.sync(b, b, 3);
      expect(hasColor(1, false), isTrue);
      expect(hasColor(0, true), isTrue);
      for (int i = 1; i < order.length; i++) {
        final partial = frame(gone: order.take(i).toList());
        await hints.showRemaining(b, partial, i);
        expect(hasColor(order[i], false), isTrue);
        if (i + 1 < order.length) expect(hasColor(order[i + 1], true), isTrue);
        final strip = (await drawMotion(b, 1, skip: i))!;
        final now = b.tiles[order[i]];
        expect(strip.x + strip.w / 2, closeTo(now.x, 1));
        expect(strip.y + strip.h / 2, closeTo(now.y, 1));
        await hints.showRemaining(b, partial, i);
        expect(updates.last, isNull); // same step renews the bitmap
      }
    });
  });
}
