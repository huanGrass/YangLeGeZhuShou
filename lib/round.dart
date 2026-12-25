import 'dart:convert';
import 'dart:typed_data';
import 'bindings.dart';

Uint8List _patterns(String hex) {
  final data = Uint8List(hex.length ~/ 2);
  int value(int c) => c <= 57 ? c - 48 : c - 87;
  for (int i = 0; i < data.length; i++) {
    data[i] =
        value(hex.codeUnitAt(2 * i)) * 16 + value(hex.codeUnitAt(2 * i + 1));
  }
  return data;
}

class Tile {
  Tile(List<dynamic> v)
      : x = v[0],
        y = v[1],
        size = v[2],
        face = v[3],
        score = v[4];
  final int x, y, size, face;
  num? score;
}

class Board {
  Board(Map<String, dynamic> json, {this.client = 0, this.capturedAt = 0})
      : width = json['w'],
        height = json['h'],
        left = json['left'] ?? 0,
        playWidth = json['playWidth'] ?? json['w'],
        trayWidth = json['trayWidth'] ?? 0,
        limited = json['limited'] == true,
        failedSlot = json['failedSlot'] ?? 0,
        reason = json['reason'] ?? '',
        found = json['found'] ?? 0,
        filled = json['filled'] ?? 0,
        trayY = json['trayY'],
        error = json['error'],
        offBoard = json['offBoard'] == true,
        pitch = json['pitch'] ?? 0,
        unlinkedCount = (json['unlinked'] as List?)?.length ?? 0,
        observed = [
          for (final c in json['observed'] ?? const [])
            Map<String, dynamic>.from(c)
        ],
        boltSlots = List<int>.from(json['boltSlots'] ?? const []),
        buttons = List<int>.from(json['buttons'] ?? const []),
        buttonRects = [
          for (final r in json['buttonRects'] ?? const []) List<int>.from(r)
        ],
        hand = List<int>.from(json['hand']),
        patterns = _patterns(json['patterns'] ?? ''),
        slots = [for (final v in json['slots'] ?? const []) List<int>.from(v)],
        tiles = [for (final v in json['cards']) Tile(v)] {
    final order = json['order'];
    if (order is List && order.isNotEmpty) _pick = _validPick(order.first);
  }
  // Only live Windows captures carry a client and a foreground timestamp.
  // Neither is serialized into map memory or diagnostics.
  final int client, capturedAt;
  final int width, height, trayY, pitch;
  final int left, playWidth, trayWidth, failedSlot, found, filled;
  final bool limited, offBoard;
  final String reason;
  final List<int> buttons, boltSlots;
  final List<List<int>> buttonRects;
  // A recognized fragment with no confirmed covering tile must never
  // become an actionable card or a source of new template IDs.
  final int unlinkedCount;
  final List<Map<String, dynamic>> observed;
  Map<String, dynamic> advice = {};
  int? _pick;
  int? _validPick(Object? index) =>
      index is int && index >= 0 && index < tiles.length ? index : null;

  void apply(Map<String, dynamic> result) {
    advice = result;
    _pick = result['outOfSync'] == true ||
            result['intro'] == true ||
            result['item'] != null
        ? null
        : _validPick(result['index']);
    final scores = result['scores'] as List?;
    for (int i = 0; i < tiles.length; i++) {
      final v = scores != null && i < scores.length ? scores[i] : null;
      tiles[i].score = v is num && v.isFinite ? v : null;
    }
  }

  final List<int> hand;
  final Uint8List patterns;
  final List<List<int>> slots;
  final List<Tile> tiles;
  final String error;
  bool get valid => error.isEmpty && tiles.isNotEmpty;
  // Use offsets in tile widths, not window pixels or the user's artwork.
  // The tutorial can have separated columns or short, touching rows.
  bool introductory({bool alreadyWaiting = false}) {
    if (!valid ||
        pitch <= 0 ||
        tiles.length > 9 ||
        observed.any((c) =>
            c['reserve'] == true ||
            c['blind'] == true ||
            c['marked'] == true ||
            c.containsKey('gold'))) return false;

    final center = left + playWidth / 2;
    final points = [
      for (final tile in tiles)
        ((tile.x - center) / pitch, (trayY - tile.y) / pitch)
    ];
    // The same tutorial grid sits higher above the tray on tall phones.
    // Fit one vertical translation to the whole grid, never to each tile.
    final tall = height >= playWidth * 2;
    if (points.any((p) =>
        p.$1.abs() > 2.22 || p.$2 < 3.65 || p.$2 > (tall ? 10.65 : 8.65)))
      return false;
    // Previously covered halves of the same stacks can become playable.
    if (alreadyWaiting) return true;
    if (tiles.length < 5) return false;

    final columns = <int>{};
    final rows = <int>{};
    bool columnsMatch = true;
    final highest = points.map((p) => p.$2).reduce((a, b) => a > b ? a : b);
    final shift = tall && highest > 8.65 ? highest - 7.84 : 0.0;
    for (final (x, rawY) in points) {
      final y = rawY - shift;
      final column = (x / 1.48).round();
      final row = y < 5
          ? 0
          : y < 7
              ? 1
              : 2;
      if ((x - column * 1.48).abs() > .18 ||
          (y - [4.29, 5.88, 7.84][row]).abs() > .65) columnsMatch = false;
      columns.add(column);
      rows.add(row);
    }
    if (columnsMatch && columns.length == 3 && rows.length >= 2) return true;
    if (shift > 0) return false;

    // A sparse endgame is not enough. Require a centered, symmetric opening
    // with distinct upper/lower groups and only a few kinds of ordinary tiles.
    if (hand.isNotEmpty || tiles.map((t) => t.face).toSet().length > 4)
      return false;
    final upper = points.where((p) => p.$2 >= 7).toList();
    final lower = points.where((p) => p.$2 < 7).toList();
    if (upper.length < 2 ||
        lower.length < 2 ||
        !upper.any((p) => p.$1.abs() > 1.3) ||
        !lower.any((p) => p.$1.abs() < .2)) return false;
    for (final group in [upper, lower]) {
      if (group.any((p) =>
          (p.$2 - group.first.$2).abs() > .2 ||
          !group.any((q) => (q.$1 + p.$1).abs() < .2))) return false;
    }
    return upper.first.$2 - lower.first.$2 >= 1.4;
  }

  Tile? get best => _pick == null ? null : tiles[_pick!];

  // Slow down only when the tray change could have come from a stack.
  // Face IDs are local to each scan, including when a triple disappears.
  bool needsStackSettle(Board? prior) {
    if (prior == null || !prior.valid || !valid) return false;
    if (prior.advice['awaitingMove'] == true) return true;
    if (hand.length == prior.hand.length) return false;
    final faces = {
      for (final c in prior.observed)
        if (c['blind'] == true &&
            c['reserve'] != true &&
            (c['parents'] as List).isEmpty)
          c['face'] as int,
    };
    if (faces.isEmpty) return false;
    final diff = changesFrom(prior);
    if (diff == null) return true;
    final possibleStack = faces.any((face) =>
        diff.hand.where((f) => f == face).length !=
        prior.hand.where((f) => f == face).length);
    return possibleStack && !_clearBoardPick(prior, diff.hand, diff.gone);
  }

  // A matching symbol alone does not mean a stack was touched. Skip only
  // the additional stack delay. The planner still validates the full move.
  bool _clearBoardPick(Board prior, List<int> alignedHand, List<Tile> gone) {
    if (gone.length != 1 ||
        prior.advice['outOfSync'] == true ||
        prior.hand.length >= 7 ||
        unlinkedCount != 0 ||
        prior.unlinkedCount != 0 ||
        boltSlots.contains(1) ||
        prior.boltSlots.contains(1) ||
        client != prior.client ||
        width != prior.width ||
        height != prior.height ||
        limited != prior.limited ||
        pitch <= 0 ||
        pitch != prior.pitch ||
        playWidth != prior.playWidth ||
        left != prior.left ||
        trayY != prior.trayY ||
        buttons.join(',') != prior.buttons.join(',') ||
        prior.observed.length < prior.tiles.length ||
        observed.length < tiles.length) return false;
    final picked = gone.single;
    final source = prior.observed[prior.tiles.indexOf(picked)];
    if (source['blind'] != false ||
        source['reserve'] != false ||
        source['gold'] != null ||
        source['face'] != picked.face ||
        source['x'] != picked.x ||
        source['y'] != picked.y ||
        source['parents'] is! List ||
        (source['parents'] as List).isNotEmpty) return false;

    // A pan can leave the stack at its old screen position as it slides.
    // Require a stationary board and allow new tops only below the pick.
    final tolerance = (pitch * .055).clamp(1.0, 3.0);
    final remaining = tiles.toSet();
    for (final old in prior.tiles) {
      if (old == picked) continue;
      final i = tiles.indexWhere((t) =>
          (t.x - old.x).abs() <= tolerance && (t.y - old.y).abs() <= tolerance);
      if (i < 0 || !remaining.remove(tiles[i])) return false;
    }
    for (final tile in remaining) {
      final dx = (tile.x - picked.x).abs(), dy = (tile.y - picked.y).abs();
      if (dx >= pitch ||
          dy >= pitch ||
          (dx < pitch * .22 && dy < pitch * .22)) {
        return false;
      }
    }

    final expected = [...prior.hand];
    final at = expected.indexOf(picked.face);
    if (at < 0) {
      expected.add(picked.face);
    } else if (at == expected.lastIndexOf(picked.face)) {
      expected.insert(at, picked.face);
    } else {
      expected.removeWhere((f) => f == picked.face);
    }
    if (expected.join(',') != alignedHand.join(',')) return false;

    // changesFrom already aligned the surviving faces across template IDs.
    // Also require unchanged stack geometry, edges and reserve columns.
    final special = observed
        .take(tiles.length)
        .where((c) => c['blind'] == true || c['reserve'] == true)
        .toList();
    for (final c in prior.observed.take(prior.tiles.length)) {
      if (c['blind'] != true && c['reserve'] != true) continue;
      final i = special.indexWhere((n) =>
          n['x'] == c['x'] &&
          n['y'] == c['y'] &&
          n['blind'] == c['blind'] &&
          n['reserve'] == c['reserve']);
      if (i < 0) return false;
      final n = special.removeAt(i);
      if (n['gold'] != c['gold'] ||
          n['marked'] != c['marked'] ||
          jsonEncode(n['stack']) != jsonEncode(c['stack']) ||
          jsonEncode(n['rim']) != jsonEncode(c['rim'])) return false;
    }
    return special.isEmpty;
  }

  // Round state stores only the confirmed board. Each scan is classified
  // independently, including frames read after changing a skin.
  ({List<int> hand, List<Tile> gone})? changesFrom(Board prior) {
    if (!valid || !prior.valid) return null;
    List<int>? ids;
    if (identical(this, prior)) return (hand: hand, gone: <Tile>[]);
    if (patterns.isNotEmpty || prior.patterns.isNotEmpty) {
      ids = matchPatterns(prior.patterns, patterns);
      if (ids == null) return null;
      final previousIds = {...prior.hand, for (final t in prior.tiles) t.face};
      if (!ids.any(previousIds.contains)) return null;
    }
    int inPrior(int id) => ids == null ? id : ids[id];
    // Positions are relative to the tray. Title bars can change between frames.
    final k = playWidth / prior.playWidth;
    final gone = <Tile>[];
    for (final old in prior.tiles) {
      if (!tiles.any((t) =>
          inPrior(t.face) == old.face &&
          (t.x - left - (old.x - prior.left) * k).abs() < t.size * .22 &&
          ((t.y - trayY) - (old.y - prior.trayY) * k).abs() < t.size * .22)) {
        gone.add(old);
      }
    }
    return (hand: hand.map(inPrior).toList(), gone: gone);
  }

  bool sameAs(Board other) {
    // Stability is stricter than tracking a move. A resized preview must
    // refresh even when it still describes the same game position.
    if (!valid ||
        !other.valid ||
        client != other.client ||
        width != other.width ||
        height != other.height ||
        left != other.left ||
        playWidth != other.playWidth ||
        (trayY - other.trayY).abs() > 2 ||
        (pitch - other.pitch).abs() > 1 ||
        buttons.join(',') != other.buttons.join(',') ||
        buttonRects.length != other.buttonRects.length ||
        boltSlots.join(',') != other.boltSlots.join(',') ||
        observed.length != other.observed.length ||
        tiles.length != other.tiles.length ||
        hand.length != other.hand.length) return false;
    for (int i = 0; i < buttonRects.length; i++) {
      final r = buttonRects[i], otherRect = other.buttonRects[i];
      if (r.length != otherRect.length) return false;
      for (int j = 0; j < r.length; j++) {
        if ((r[j] - otherRect[j]).abs() > 2) return false;
      }
    }
    List<int>? ids;
    if (patterns.isNotEmpty || other.patterns.isNotEmpty) {
      ids = matchPatterns(other.patterns, patterns);
      if (ids == null) return false;
    }
    int aligned(int face) => ids == null ? face : ids[face];
    for (int i = 0; i < hand.length; i++) {
      if (aligned(hand[i]) != other.hand[i]) return false;
    }
    // A final pixel of travel can distinguish a settling stack from a pick.
    // Don't discard that update as a duplicate of the intermediate frame.
    final tolerance =
        advice['awaitingMove'] == true ? 0.0 : (pitch * .055).clamp(1.0, 3.0);
    // Use a bijection so two identical faces cannot explain one old tile.
    // Native observations start with the visible cards, in tile order.
    final indices = <int>[];
    final used = <int>{};
    for (int i = 0; i < tiles.length; i++) {
      final t = tiles[i];
      final j = other.tiles.indexWhere((o) =>
          aligned(t.face) == o.face &&
          (o.x - t.x).abs() <= tolerance &&
          (o.y - t.y).abs() <= tolerance &&
          (o.size - t.size).abs() <= 1);
      if (j < 0 || !used.add(j)) return false;
      indices.add(j);
    }
    if (observed.isEmpty) return true;
    if (observed.length < tiles.length) return false;
    for (int i = tiles.length; i < observed.length; i++) {
      final c = observed[i];
      final j = other.observed.indexWhere(
          (o) =>
              aligned(c['face']) == o['face'] &&
              (o['x'] - c['x']).abs() <= tolerance &&
              (o['y'] - c['y']).abs() <= tolerance,
          tiles.length);
      if (j < 0 || !used.add(j)) return false;
      indices.add(j);
    }
    for (int i = 0; i < observed.length; i++) {
      final c = observed[i], o = other.observed[indices[i]];
      for (final key in const ['gold', 'marked', 'blind', 'reserve']) {
        if (c[key] != o[key]) return false;
      }
      for (final key in const ['rim', 'stack']) {
        if (c[key] != o[key] && jsonEncode(c[key]) != jsonEncode(o[key]))
          return false;
      }
      final parents = List<int>.from(c['parents'] ?? const []);
      if (parents.any((p) => p < 0 || p >= indices.length) ||
          !sameHand([for (final p in parents) indices[p]],
              List<int>.from(o['parents'] ?? const []))) return false;
    }
    return true;
  }

  List<int> ranked(int limit) {
    final pick = _pick;
    if (pick == null || limit < 1) return [];
    if (limit == 1) return [pick];
    final ids = [
      for (int i = 0; i < tiles.length; i++)
        if (i != pick && tiles[i].score != null) i
    ];
    ids.sort((a, b) {
      final c = tiles[b].score!.compareTo(tiles[a].score!);
      return c == 0 ? a.compareTo(b) : c;
    });
    return [pick, ...ids.take(limit - 1)];
  }
}

bool sameHand(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  final left = [...a]..sort(), right = [...b]..sort();
  for (int i = 0; i < a.length; i++) {
    if (left[i] != right[i]) return false;
  }
  return true;
}

// Validate a short gap without assuming the user followed the recommendation.
// Only report the count. The order of simultaneous removals may be ambiguous.
bool reachable(List<int> hand, List<int> picks, List<int> target) {
  if (picks.isEmpty) return sameHand(hand, target);
  for (final f in picks.toSet()) {
    final next = [...hand, f];
    if (next.where((v) => v == f).length == 3) next.removeWhere((v) => v == f);
    if (next.length >= 7) continue;
    if (reachable(next, [...picks]..remove(f), target)) return true;
  }
  return false;
}

class Round {
  Board? _last;
  int steps = 0;
  String note = '等待第一张牌面';
  void reset() {
    _last = null;
    steps = 0;
    note = '等待第一张牌面';
  }

  void accept(Board board) {
    if (!board.valid) return;
    final old = _last;
    if (old == null) {
      _last = board;
      note = '已记录起点';
      return;
    }
    final diff = board.changesFrom(old);
    if (diff != null &&
        diff.gone.isEmpty &&
        board.tiles.length == old.tiles.length &&
        sameHand(diff.hand, old.hand)) {
      if (uncertain) note = '已重新核对';
      return;
    }
    if (diff != null &&
        diff.gone.isNotEmpty &&
        diff.gone.length <= 5 &&
        reachable(old.hand, diff.gone.map((t) => t.face).toList(), diff.hand)) {
      steps += diff.gone.length;
      note = diff.gone.length == 1 ? '已核对上一步' : '已补记 ${diff.gone.length} 步';
      _last = board;
    } else {
      note = '变化无法核对，保留已确认步数';
    }
  }

  // Explicitly continue from the visible position without inventing history.
  void resume(Board frame) {
    if (!frame.valid) return;
    _last = frame;
    note = '已从当前牌面接续';
  }

  bool get uncertain => note.startsWith('变化无法');
}
