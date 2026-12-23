import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:tile_snapshot/round.dart';

Board board(List<int> hand, List<int> faces, {int k = 1, String error = ''}) =>
    Board({
      'w': 500 * k,
      'h': 900 * k,
      'trayY': 710 * k,
      'error': error,
      'hand': hand,
      'order': <int>[],
      'cards': [
        for (int i = 0; i < faces.length; i++)
          if (faces[i] != 0) [(50 + 50 * i) * k, 300 * k, 50 * k, faces[i], 10]
      ]
    });

void main() {
  test('unlinked fragments are diagnostic only, including with older scans',
      () {
    final scan = Board({
      'w': 500,
      'h': 900,
      'trayY': 710,
      'error': '',
      'hand': <int>[],
      'order': <int>[],
      'cards': [
        [50, 300, 50, 1, 0]
      ],
      'observed': [
        {'x': 50, 'y': 300, 'face': 1, 'parents': []}
      ],
      'unlinked': [
        {'x': 75, 'y': 325, 'face': 2, 'parents': []}
      ]
    });
    expect(scan.unlinkedCount, 1);
    expect(scan.observed.single['face'], 1);
    expect(scan.tiles.single.face, 1);
    expect(board([], [1]).unlinkedCount, 0);
  });

  test('monitor compares positions, cover links, timers and stack changes', () {
    Board frame(
        {int hidden = 1,
        int parent = 0,
        int x = 100,
        int timer = 1,
        int depth = 2,
        bool reserve = false,
        bool flip = false,
        bool bolt = false,
        int pad = 0}) {
      final front = [
        {'x': 50 + pad, 'y': 310, 'face': 1, 'reserve': reserve, 'parents': []},
        {
          'x': 150 + pad,
          'y': 310,
          'face': 0,
          'gold': timer,
          'parents': [],
          'blind': true,
          'stack': {
            'remaining': depth,
            'path': [
              [0, 0],
              [1, 0]
            ],
            'bolts': bolt ? [2] : []
          }
        }
      ];
      if (flip) front.insert(0, front.removeLast());
      return Board({
        'w': 500 + pad,
        'left': pad,
        'playWidth': 500,
        'h': 900,
        'trayY': 710,
        'pitch': 50,
        'error': '',
        'order': [],
        'hand': [1],
        'boltSlots': [0],
        'cards': [
          for (final c in front) [c['x'], c['y'], 50, c['face'], 0]
        ],
        'observed': [
          ...front,
          {
            'x': x + pad,
            'y': 335,
            'face': hidden,
            'parents': [flip ? 1 - parent : parent]
          }
        ]
      });
    }

    final a = frame();
    expect(a.sameAs(frame(flip: true, x: 101)), isTrue);
    for (final b in [
      frame(hidden: 2),
      frame(x: 108),
      frame(parent: 1),
      frame(timer: 2),
      frame(depth: 3),
      frame(reserve: true),
      frame(bolt: true),
      frame(pad: 40),
      frame()..boltSlots[0] = 1
    ]) {
      expect(a.sameAs(b), isFalse);
    }
    expect(frame(pad: 40).changesFrom(a)!.gone, isEmpty);
  });
  if (Platform.environment.containsKey('TILE_LIBRARY')) {
    test('aligns visual identities when a new tray order renumbers the frame',
        () {
      Board frame(String palette, List<int> hand, List<int> faces) => Board({
            'w': 500,
            'h': 900,
            'trayY': 710,
            'error': '',
            'hand': hand,
            'order': <int>[],
            'patterns': palette,
            'cards': [
              for (int i = 0; i < faces.length; i++)
                if (faces[i] != 0) [50 + 50 * i, 300, 50, faces[i], 10]
            ]
          });
      final a = '3858c1' * 256,
          b = 'f98726' * 256,
          c = '0fb5e5' * 256,
          d = '4b0123' * 256;
      final initial = frame(a + b, [], [1, 2, 1, 2]);
      final reordered = frame(b + a, [], [2, 1, 2, 1]);
      expect(reordered.sameAs(initial), isTrue);
      final round = Round()
        ..accept(initial)
        ..accept(reordered);
      expect(round.steps, 0);
      final moved = frame(b + a, [1], [2, 1, 2, 0]);
      round.accept(moved);
      expect(round.steps, 1);
      final changed = frame(c + d, [1], [2, 1, 2, 0]);
      expect(changed.sameAs(moved), isFalse);
      round.accept(changed);
      expect(round.uncertain, isTrue);
      expect(round.steps, 1);
    });
  }
  test('resizes and duplicate frames do not count steps', () {
    final round = Round()..accept(board([], [1, 1, 1, 2]));
    round.accept(board([], [1, 1, 1, 2], k: 2));
    expect(round.steps, 0);
    round.accept(board([], [0, 0, 0, 2], k: 2));
    expect(round.steps, 3);
    expect(round.uncertain, isFalse);
  });
  test('order matters when a full tray would lose before the match', () {
    expect(reachable([1, 1, 2, 3, 4, 5], [6, 1], [2, 3, 4, 5, 6]), isTrue);
    expect(reachable([1, 1, 2, 3, 4, 5], [6, 6], [1, 1, 2, 3, 4, 5, 6, 6]),
        isFalse);
  });
  test('a failed read and an unexplained change cannot overwrite the baseline',
      () {
    final round = Round()..accept(board([], [1, 2, 3]));
    round.accept(board([], [0, 0, 0], error: 'motion'));
    round.accept(board([2], [0, 2, 3]));
    expect(round.uncertain, isTrue);
    expect(round.steps, 0);
    round.accept(board([1], [0, 2, 3]));
    expect(round.steps, 1);
    round.resume(board([3], [1, 0, 2]));
    round.accept(board([1, 3], [0, 0, 2]));
    expect(round.steps, 2);
    round.reset();
    expect(round.steps, 0);
  });
  test(
      'a replacement at the same coordinate still counts when the face changes',
      () {
    final round = Round()..accept(board([3, 3], [1, 3, 1, 2]));
    round.accept(board([1], [2, 5, 1, 2]));
    expect(round.steps, 2);
  });
}
