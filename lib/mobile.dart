import 'hint_focus.dart';
import 'round.dart';
import 'session.dart';

// Watch every playable tile, including unranked ones. A tap can reveal an
// identical face in the same position, so always include the whole tray.
List<List<int>> mobileWatchAreas(Board b) {
  if (!b.valid ||
      b.trayY <= 0 ||
      b.playWidth <= 0 ||
      b.tiles.any((t) => t.size <= 0)) {
    return [];
  }
  final areas = <List<int>>[];
  for (final t in b.tiles) {
    // Watch the face itself. Wandering sheep can brush the outside of a
    // tile or pass immediately above the tray without changing the board.
    final r = (t.size * .43).ceil();
    areas.add([t.x - r, t.y - r, t.x + r, t.y + r]);
  }
  areas.add([
    b.left,
    b.trayY,
    b.left + b.playWidth,
    b.trayY + (b.playWidth * .17).ceil(),
  ]);
  final focus = HintFocus.from(b);
  if (focus != null && focus.tool) {
    areas.add([
      (focus.x - focus.width / 2).floor(),
      (focus.y - focus.height / 2).floor(),
      (focus.x + focus.width / 2).ceil(),
      (focus.y + focus.height / 2).ceil(),
    ]);
  }
  return areas;
}

// Only geometry and short labels go back to the Android overlay.
Map<String, dynamic> mobileHints(Board b, int limit) {
  if (!b.valid || b.advice.isEmpty || b.advice['intro'] == true) return {};
  final info = b.advice;
  final marks = <List<Object>>[];
  String tip = '';
  if (info['outOfSync'] == true) {
    final choices = info['repeatChoices'] as List? ?? const [];
    for (int i = 0; i < choices.length; i++) {
      final c = choices[i];
      marks.add([
        c['x'] * b.width / 900,
        b.trayY + (c['y'] - 1315) * b.width / 900,
        b.pitch,
        '${i + 1}',
        'check'
      ]);
    }
    tip = choices.isNotEmpty
        ? '回助手确认刚才点的紫框编号'
        : info['awaitingColor'] == true
            ? '等待变色结束'
            : '请回助手核对本局进度';
  } else {
    final item = info['item'];
    if (item != null) {
      tip = item == 'revive' ? '请确认能否复活' : '建议使用${items[item] ?? '道具'}';
      final f = HintFocus.from(b);
      if (f != null && f.tool) {
        marks.add([f.x, f.y, f.unit, '', 'tool', f.width, f.height]);
      }
    } else {
      if (info['scoreMode'] == 'revive') {
        tip = '这一步可能需要复活';
      } else if (info['risk'] is String) {
        tip = info['risk'];
      }
      final list = b.ranked(limit);
      for (int i = 0; i < list.length; i++) {
        final tile = b.tiles[list[i]];
        final label = i == 0 ? '首选' : tile.score!.toStringAsFixed(1);
        marks.add(
            [tile.x, tile.y, tile.size, label, i == 0 ? 'first' : 'score']);
      }
      if (marks.isEmpty && tip.isEmpty) tip = '暂无安全选择，请检查底槽';
    }
  }
  return {
    'marks': marks,
    'tip': tip,
    'y': b.trayY - b.playWidth * .072,
  };
}
