import 'dart:ffi';
import 'dart:isolate';
import 'dart:ui' show Rect;

import 'bindings.dart';

final _solve = tileLibrary.lookupFunction<
    Int32 Function(Pointer<Uint8>, Pointer<Uint8>, Int32),
    int Function(Pointer<Uint8>, Pointer<Uint8>, int)>('tile_ten_solve');

List<int> _solvePairs(String digits) {
  final buffer = allocateBuffer(320);
  try {
    for (var i = 0; i < 160; i++) {
      buffer[i] = digits.codeUnitAt(i) - 48;
    }
    final count = _solve(buffer, buffer + 160, 160);
    if (count < 0 || count > 80) throw StateError('ten route length');
    return (buffer + 160).asTypedList(count * 2).toList();
  } finally {
    releaseBuffer(buffer);
  }
}

class TenGrid {
  TenGrid(this.digits, this.bounds) {
    if (digits.length != 160 ||
        digits.contains(RegExp('[^0-9]')) ||
        bounds.isEmpty) throw const FormatException('ten grid');
  }
  factory TenGrid.read(String digits, List r) => TenGrid(
      digits,
      Rect.fromLTWH(
          r[0].toDouble(), r[1].toDouble(), r[2].toDouble(), r[3].toDouble()));
  final String digits;
  final Rect bounds;
  double get unit => bounds.width / 10;
  int get eaten => '0'.allMatches(digits).length;

  Rect box(int first, int last) => Rect.fromLTRB(
      bounds.left + first % 10 * unit,
      bounds.top + (first ~/ 10) * bounds.height / 16,
      bounds.left + (last % 10 + 1) * unit,
      bounds.top + (last ~/ 10 + 1) * bounds.height / 16);
}

typedef TenMove = ({int first, int last, List<int> cells, String after});

class TenPlan {
  TenPlan._(this.grid, this.moves, this.opening);
  final TenGrid grid;
  final List<TenMove> moves;
  final int? opening;
  int get remaining => moves.fold(0, (n, m) => n + m.cells.length);
  int get total => grid.eaten + remaining;

  // Count real removals, never geometric area. Independently replay every
  // rectangle before showing a score or accepting a route from native code.
  factory TenPlan.replay(TenGrid grid, List<int> pairs, {int? opening}) {
    if (pairs.length.isOdd || pairs.length > 160) {
      throw const FormatException('ten route length');
    }
    final board = grid.digits.codeUnits.toList();
    final moves = <TenMove>[];
    for (int i = 0; i < pairs.length; i += 2) {
      final a = pairs[i], b = pairs[i + 1];
      if (a < 0 || a > b || b >= 160 || a % 10 > b % 10) {
        throw const FormatException('ten rectangle');
      }
      final cells = <int>[];
      int sum = 0;
      for (int y = a ~/ 10; y <= b ~/ 10; ++y) {
        for (int x = a % 10; x <= b % 10; ++x) {
          final pos = y * 10 + x;
          if (board[pos] == 48) continue;
          sum += board[pos] - 48;
          board[pos] = 48;
          cells.add(pos);
        }
      }
      if (sum != 10) throw const FormatException('ten sum');
      moves.add((
        first: a,
        last: b,
        cells: cells,
        after: String.fromCharCodes(board)
      ));
    }
    final points = moves.fold<int>(0, (n, m) => n + m.cells.length);
    return TenPlan._(grid, moves, grid.eaten == 0 ? points : opening);
  }

  static Future<TenPlan> plan(TenGrid grid, TenPlan? previous) async {
    final digits = grid.digits;
    int? opening;
    if (previous != null) {
      final old = previous.grid.digits;
      if (old == digits)
        return TenPlan._(grid, previous.moves, previous.opening);
      final index = previous.moves.indexWhere((m) => m.after == digits);
      if (index >= 0) {
        return TenPlan._(
            grid, previous.moves.sublist(index + 1), previous.opening);
      }
      // A deviation preserves the original projection only if the board
      // lost whole groups and all remaining digits are unchanged.
      var removed = 0;
      for (int i = 0; i < 160; ++i) {
        if (old[i] == digits[i]) continue;
        if (digits[i] != '0') {
          removed = -1;
          break;
        }
        removed += old.codeUnitAt(i) - 48;
      }
      if (removed > 0 && removed % 10 == 0) opening = previous.opening;
    }
    final pairs = await Isolate.run(() => _solvePairs(digits));
    return TenPlan.replay(grid, pairs, opening: opening);
  }

  String get label => grid.eaten == 0
      ? '合了个十 · 路线可消 $total 分 · ${moves.length} 步'
      : moves.isEmpty
          ? '已消 ${grid.eaten} 分 · 暂无组合'
          : '已消 ${grid.eaten} 分 · 预计 $total 分';
  Map<String, dynamic> get stats => {
        'tenScore': total,
        'tenOpening': opening,
        'tenEaten': grid.eaten,
        'tenSteps': moves.length,
        'tenLeft': remaining,
      };

  // Blue previews identify the next group's digits, even if its bounding
  // box crosses a cell that is still occupied in the current move.
  List<Rect> get highlights => [
        if (moves.isNotEmpty) grid.box(moves.first.first, moves.first.last),
        if (moves.length > 1)
          for (final cell in moves[1].cells) grid.box(cell, cell),
      ];
}
