import 'package:flutter_test/flutter_test.dart';
import 'package:tile_snapshot/round.dart';

Board board(List<int> hand,
    {bool taken = false,
    bool marked = false,
    int offset = 0,
    int depth = 6,
    int stackFace = 1,
    bool missing = false,
    bool covered = false,
    bool reserve = false,
    bool secondStack = false,
    bool unlinked = false,
    int pan = 0,
    int? revealX,
    int button = 1}) {
  final rows = [
    if (!taken) [180, 360, 90, 1, 0],
    if (!missing) [360 + pan, 360, 90, 2, 0],
    [540 + pan, 360, 90, 3, 0],
    [720 + offset, 900, 90, stackFace, 0],
    if (covered) [180, 360, 90, 4, 0],
    if (secondStack) [90, 900, 90, 1, 0],
    if (revealX != null) [revealX, 405, 90, 4, 0],
  ];
  return Board({
    'w': 900,
    'h': 1800,
    'trayY': 1500,
    'pitch': 90,
    'error': '',
    'buttons': [button, 1, 1],
    'cards': rows,
    'hand': hand,
    if (unlinked)
      'unlinked': [
        {'face': 1}
      ],
    'observed': [
      for (final t in rows)
        {
          'x': t[0],
          'y': t[1],
          'face': t[3],
          'marked': marked && t[0] == 180,
          'parents': [],
          'blind': t[1] == 900,
          'reserve': reserve && t[0] == 180,
          if (t[1] == 900) 'rim': {'count': depth, 'dx': 1}
        }
    ]
  });
}

void main() {
  test('the verified map identifies which faces need stack settling', () {
    final prior = board([])
      ..apply({
        'complete': true,
        'mappedStacks': [1]
      });
    expect(board([1]).needsStackSettle(prior), isFalse);
    expect(board([2]).needsStackSettle(prior), isTrue);
    expect(prior.observed[1]['blind'], isFalse);
    expect(prior.observed[3]['blind'], isTrue);
  });

  for (final marked in [false, true]) {
    test('a vacated board tile sharing a stack face, marked=$marked', () {
      final prior = board([1, 2], marked: marked);
      expect(board([1, 1, 2], taken: true).needsStackSettle(prior), isFalse);
      expect(
          board([2], taken: true)
              .needsStackSettle(board([1, 1, 2], marked: marked)),
          isFalse);
    });
  }
  test('the same symbol on two stationary stacks does not add a delay', () {
    expect(
        board([1], taken: true, secondStack: true)
            .needsStackSettle(board([], secondStack: true)),
        isFalse);
  });
  test('a new top must overlap the picked tile and other tops must stay put',
      () {
    final old = board([]);
    expect(
        board([1], taken: true, revealX: 135).needsStackSettle(old), isFalse);
    expect(board([1], taken: true, revealX: 720).needsStackSettle(old), isTrue);
    expect(board([1], taken: true, pan: -11).needsStackSettle(old), isTrue);
    expect(board([1], taken: true, pan: 1).needsStackSettle(old), isFalse);
  });
  test('keep the delay for any competing evidence or an incomplete capture',
      () {
    final old = board([2]);
    for (final next in [
      board([2, 1]),
      board([2, 1], taken: true, offset: 1),
      board([2, 1], taken: true, depth: 5),
      board([2, 1], taken: true, offset: 11, depth: 5),
      board([2, 1], taken: true, stackFace: 2),
      board([2, 1], taken: true, missing: true),
      board([2, 1], taken: true, secondStack: true),
      board([2, 1], taken: true, covered: true),
      board([2, 1], taken: true, unlinked: true),
      board([2, 1], taken: true)..boltSlots.addAll([0, 1]),
      board([2, 1], taken: true, button: 0),
      board([2, 1], taken: true)..observed.clear(),
      board([1, 2], taken: true),
      board([2, 1, 1], taken: true),
    ]) {
      expect(next.needsStackSettle(old), isTrue);
    }
    final next = board([2, 1], taken: true);
    expect(next.needsStackSettle(board([2], reserve: true)), isTrue);
    expect(next.needsStackSettle(board([2], unlinked: true)), isTrue);
    expect(
        next.needsStackSettle(board([2])..observed.first['x'] = 181), isTrue);
    expect(next.needsStackSettle(board([2])..observed.first['parents'] = [2]),
        isTrue);
    old.apply({'outOfSync': true, 'awaitingMove': true});
    expect(next.needsStackSettle(old), isTrue);
  });
}
