part of 'diagnostic.dart';

typedef _Site = ({int x, int y, int face, bool reserve});

// Reconstruct both surfaces with the same origin, scale and icon dictionary.
// The comparison belongs to the failed sample, even after a deferred P04.
class _PickComparison {
  _PickComparison(
      this.pitch,
      this.before,
      this.after,
      this.trays,
      this.lost,
      this.revealed,
      this.candidates,
      this.samples,
      this.reason,
      this.check,
      this.site);

  final int pitch;
  final List<_Site> before, after, lost, revealed, candidates;
  final List<List<int>> trays;
  final Uint8List samples;
  final String reason, check;
  final (int, int)? site;

  static _PickComparison? read(Object? data) {
    if (data is! Map || data['pitch'] is! int || data['pitch'] <= 0)
      return null;
    List<_Site> sites(String key) => [
          if (data[key] case final List rows)
            for (final row in rows)
              if (row case [int x, int y, int face, String kind])
                (x: x, y: y, face: face, reserve: kind == 'reserve')
        ];
    final before = sites('before'), after = sites('after');
    if (before.isEmpty || after.isEmpty) return null;
    return _PickComparison(
        data['pitch'],
        before,
        after,
        [
          for (final key in ['beforeTray', 'afterTray'])
            [
              if (data[key] case final List tray)
                ...tray.whereType<int>().take(7)
            ]
        ],
        sites('lost'),
        sites('revealed'),
        sites('candidates'),
        data['samples'] is Uint8List
            ? Uint8List.fromList(data['samples'])
            : Uint8List(0),
        data['reason'] is String ? data['reason'] : '',
        data['check'] is String ? data['check'] : '',
        switch (data['site']) {
          [int x, int y] => (x, y),
          _ => null,
        });
  }

  String get summary {
    final overview = switch (reason) {
      'repeat' => '有 ${candidates.length} 处同图案仍在原位，无法确定来源。黄框标出候选位置。',
      'transfer' => '暂存区或道具发生变化，无法核对取牌和移牌顺序。',
      'motion' => '牌堆移动或取牌位置仍有歧义，无法确认来源。',
      'color' => '变色牌尚未稳定，等待核对新露出的图案。',
      'tray' => '明牌位置和图案未变，底槽变化无法核实。',
      _ => '有 ${lost.length} 处原牌消失或换图，${revealed.length} 处出现新牌。'
    };
    // A single ambiguous pick isn't a skipped group. Prefer its specific
    // explanation over the minimum group size or a speculative tool change.
    final detail = switch (check) {
      'scale' => '牌块尺寸变化过大',
      'tool' => '道具按钮、暂存区或使用顺序无法相互印证',
      'stackFlag' => '原位牌的叠牌标记与上次不一致',
      'stackNew' => '新露出的牌疑似叠牌，缺少可核实的普通牌位',
      'stackSite' => '疑似叠牌的位置或遮挡关系与布局不符',
      'slide' => '叠牌移动方向或剩余层数无法确认',
      'overlap' => '多个牌位重叠，无法确定对应关系',
      'changed' => '原位图案变化，未能确认取走的牌',
      'anchors' => '能确认未移动的参照牌少于 3 张',
      'count' when reason == 'board' => '变化数量超出连续取牌能核对的范围',
      'trayOrder' => '按消失的明牌推演，无法得到当前底槽顺序',
      'layout' => '取牌后预计露出的牌位与实测不符',
      'exposure' => '新露出的牌与消失的牌不相邻',
      _ => '',
    };
    return [
      overview,
      if (detail.isNotEmpty) '补算停止 · $detail',
      if (site case (final x, final y) when detail.isNotEmpty)
        '蓝圈标出核对位置 ($x, $y) · 牌距 $pitch',
    ].join('\n');
  }

  static const _lost = Color(0xffff967d), _new = Color(0xff5de9ae);
  double get height => 528;

  void paint(Canvas canvas, double top) {
    final board = [...before, ...after].where((s) => !s.reserve).toList();
    final xs = board.map((s) => s.x), ys = board.map((s) => s.y);
    final minX = xs.isEmpty ? 0 : xs.reduce(math.min),
        maxX = xs.isEmpty ? 0 : xs.reduce(math.max);
    final minY = ys.isEmpty ? 0 : ys.reduce(math.min),
        maxY = ys.isEmpty ? 0 : ys.reduce(math.max);
    final scale = math.min(44 / pitch,
        math.min(376 / (maxX - minX + pitch), 288 / (maxY - minY + pitch)));
    void label(String text, double x, double y, Color color) {
      final p = _text(text, 24, color, bold: true)..layout();
      p.paint(canvas, Offset(x - p.width / 2, top + y));
      p.dispose();
    }

    void icon(double x, double y, double size, int face, [Color? highlight]) {
      final rect = Rect.fromCenter(
          center: Offset(x, top + y), width: size, height: size);
      final box = RRect.fromRectAndRadius(rect, const Radius.circular(5));
      canvas.drawRRect(
          box,
          Paint()
            ..color =
                face == 0 ? const Color(0xff385852) : const Color(0xfff6ffdc));
      if (face > 0 && face * patternBytes <= samples.length) {
        canvas.save();
        canvas.translate(rect.left + 3, rect.top + 3);
        PatternPainter(samples, face - 1).paint(canvas, Size.square(size - 6));
        canvas.restore();
      } else if (face > 0) {
        label(face == 17 ? '闪' : '$face', x, y - 14, _dark);
      }
      if (highlight != null) {
        canvas.drawRRect(
            box,
            Paint()
              ..color = highlight
              ..style = PaintingStyle.stroke
              ..strokeWidth = 4);
      }
    }

    for (final i in [0, 1]) {
      final x = 239.0 + i * 422;
      final changed = i == 0 ? lost : revealed;
      final accent = i == 0 ? _lost : _new;
      canvas.drawRRect(
          RRect.fromRectAndRadius(
              Rect.fromLTWH(x - 201, top, 402, 506), const Radius.circular(16)),
          Paint()..color = const Color(0xff1b423b));
      label(i == 0 ? '上次确认' : '本次识别', x, 12, _mint);
      for (final s in i == 0 ? before : after) {
        final candidate = candidates.any((c) =>
            c.reserve == s.reserve &&
            c.face == s.face &&
            (c.x - s.x).abs() < pitch * .1 &&
            (c.y - s.y).abs() < pitch * .1);
        final color = candidate
            ? _amber
            : changed.contains(s)
                ? accent
                : null;
        if (s.reserve) {
          icon(x + (s.x - 450) * .44, 375, 41, s.face, color);
        } else {
          final cx = x + (s.x - (minX + maxX) / 2) * scale;
          final cy = 198 + (s.y - (minY + maxY) / 2) * scale;
          icon(cx, cy, pitch * scale * .90, s.face, color);
          if (site == (s.x, s.y)) {
            canvas.drawCircle(
                Offset(cx, top + cy),
                pitch * scale * .63,
                Paint()
                  ..color = const Color(0xff62caff)
                  ..style = PaintingStyle.stroke
                  ..strokeWidth = 4);
          }
        }
      }
      for (int j = 0; j < 7; j++) {
        icon(x + (j - 3) * 52, 429, 46, j < trays[i].length ? trays[i][j] : 0);
      }
      label(i == 0 ? '原牌变化 ${lost.length} 处' : '新出现 ${revealed.length} 处', x,
          463, accent);
    }
  }
}
