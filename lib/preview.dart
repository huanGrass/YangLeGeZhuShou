import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'hint_focus.dart';
import 'round.dart';

const ink = Color(0xff183932);
const green = Color(0xff11644d);
const mint = Color(0xffe0f1e7);
const line = Color(0xffdce5df);
const muted = Color(0xff5d746c);
const gold = Color(0xffffd160);

// Positions on the captured client area. The layer never contains the screenshot.
class PositionMarks extends CustomPainter {
  PositionMarks(this.board, this.limit, {this.skip = 0})
      : focus = skip == 0
            ? HintFocus.from(board)
            : HintFocus.onTile(board.tiles[board.numbered[skip]]);
  final HintFocus? focus;
  final Board board;
  final int limit;
  final int skip;
  static const _yellow = Color(0xffffdf36);
  static const _dark = Color(0xff142521);
  static const _names = ['移出', '撤回', '洗牌'];

  @override
  bool shouldRepaint(PositionMarks old) => true;

  // The frame stays on the tile or button. Two highlights travel clockwise
  // while the arrows pulse along the diagonals, leaving the icon unobstructed.
  void paintFocus(Canvas c, Size size, double phase) {
    final f = focus;
    if (f == null) return;
    final scale = size.width / board.width;
    final d = f.unit * scale;
    final center = Offset(f.x * scale, f.y * scale);
    final rect = Rect.fromCenter(
        center: center, width: f.width * scale, height: f.height * scale);
    final path = RRect.fromRectAndRadius(rect, Radius.circular(d * .14));
    final group = board.numbered.isNotEmpty;
    final stroke = (d * (group ? .063 : .083)).clamp(3.0, 15.0);
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..color = _dark
      ..strokeWidth = stroke * 1.78;
    c.drawRRect(path, pen);
    final sweep = SweepGradient(
      transform: GradientRotation(phase * 2 * math.pi),
      colors: const [
        Color(0xffffab04),
        Color(0xffffb600),
        Color(0xffffe832),
        Color(0xfffffff1),
        Color(0xfffffff1),
        Color(0xffffab04),
        Color(0xffffb600),
        Color(0xffffe832),
        Color(0xfffffff1),
        Color(0xfffffff1),
        Color(0xffffab04)
      ],
      stops: const [0, .19, .315, .412, .476, .5, .69, .815, .912, .976, 1],
    );
    c.drawRRect(
        path,
        pen
          ..strokeWidth = stroke
          ..shader = sweep.createShader(rect));

    final pulse = (.5 - .5 * math.cos(phase * math.pi * 4));
    if (group) {
      // Compact corners leave a neighbouring blue frame unobstructed.
      final r = .50 + pulse * .022;
      final corner = Path()
        ..moveTo(-r, -r + .14)
        ..lineTo(-r, -r)
        ..lineTo(-r + .14, -r);
      pen
        ..shader = null
        ..strokeJoin = StrokeJoin.round;
      c.save();
      c.translate(center.dx, center.dy);
      c.scale(d);
      for (int i = 0; i < 4; i++) {
        c.drawPath(
            corner,
            pen
              ..strokeWidth = .095
              ..color = _dark);
        c.drawPath(
            corner,
            pen
              ..strokeWidth = .048
              ..color = _yellow);
        c.rotate(math.pi / 2);
      }
      c.restore();
      return;
    }
    final distance = .59 + .096 * pulse;
    final arrow = Path()
      ..moveTo(0, 0)
      ..lineTo(-.146, -.159)
      ..lineTo(-.062, -.159)
      ..lineTo(-.062, -.279)
      ..lineTo(.062, -.279)
      ..lineTo(.062, -.159)
      ..lineTo(.146, -.159)
      ..close();
    final edge = Paint()
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = .061
      ..color = _dark;
    final fill = Paint()..color = _yellow;
    c.save();
    c.translate(center.dx, center.dy);
    final dx = rect.width / 2 - d * .48;
    final dy = rect.height / 2 - d * .48;
    for (int i = 0; i < 4; i++) {
      c.save();
      c.translate(i == 0 || i == 3 ? -dx : dx, i < 2 ? -dy : dy);
      c.scale(d);
      c.rotate(-math.pi / 4 + i * math.pi / 2);
      c.translate(0, -distance);
      c.drawPath(arrow, edge);
      c.drawPath(arrow, fill);
      c.restore();
    }
    c.restore();
  }

  TextPainter _text(String label, double size, Color color) => TextPainter(
      text: TextSpan(
          text: label,
          style: TextStyle(
              fontSize: size,
              color: color,
              fontWeight: FontWeight.w900,
              height: 1.12,
              fontFamily: Platform.isWindows ? 'Microsoft YaHei UI' : null)),
      maxLines: 1,
      textDirection: TextDirection.ltr)
    ..layout();

  void _tag(Canvas c, String label, Offset center, double width, double font,
      Color fg, Color bg) {
    final text = _text(label, font, fg);
    final pad = font * .28;
    final w = text.width + pad * 2;
    final h = text.height + pad;
    c.save();
    c.translate(center.dx, center.dy);
    c.scale(math.min(1.0, width / w));
    final tag = RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset.zero, width: w, height: h),
        Radius.circular(font * .32));
    c.drawRRect(tag.inflate(font * .08), Paint()..color = _dark);
    c.drawRRect(tag, Paint()..color = bg);
    text.paint(c, Offset(-text.width / 2, -text.height / 2));
    text.dispose();
    c.restore();
  }

  void _action(Canvas c, double s) {
    final w = board.playWidth * s,
        left = board.left * s,
        bottom = board.height * s;
    final item = board.advice['item'];
    final k = item is String ? toolKeys.indexOf(item) : -1;
    final caution = board.advice['risk'];
    final String? label = item == 'revive'
        ? '请确认能否复活'
        : k >= 0
            ? '建议使用${_names[k]}'
            : board.advice['scoreMode'] == 'revive'
                ? '这一步可能需要复活'
                : caution is String && caution.isNotEmpty
                    ? caution
                    : null;
    if (label != null) {
      final f = focus;
      final y = f != null && f.tool
          ? (f.y - f.height / 2) * s - w * .036
          : bottom - w * .193;
      _tag(
          c, label, Offset(left + w * .5, y), w * .9, w * .029, _yellow, _dark);
    }
  }

  @override
  void paint(Canvas c, Size size) {
    paintLabels(c, size);
    paintFocus(c, size, 0);
  }

  void paintLabels(Canvas c, Size size) {
    if (board.advice['outOfSync'] == true || board.advice['intro'] == true)
      return;
    // Scores refer to the initial position only. Never carry them over to
    // an intermediate board while the player follows the numbered route.
    if (skip > 0 || board.advice['scoreMode'] == 'sequence') {
      return paintNumbers(c, size);
    }
    final s = size.width / board.width;
    _action(c, s);
    final ranked = board.numbered.isNotEmpty && limit == 1
        ? const <int>[]
        : board.ranked(limit);
    for (int i = ranked.length - 1; i >= 0; i--) {
      final tile = board.tiles[ranked[i]];
      final w = tile.size * s;
      final rect = Rect.fromCenter(
          center: Offset(tile.x * s, tile.y * s),
          width: w * .96,
          height: w * .96);
      _tag(
          c,
          board.scoreLabel(ranked[i]),
          rect.bottomCenter - Offset(0, w * (i == 0 ? .195 : .099)),
          w * (i == 0 ? .75 : .93),
          (w * .25).clamp(7.0, 35.0),
          i == 0 ? _dark : Colors.white,
          i == 0 ? _yellow : ink);
    }
    paintNumbers(c, size);
  }

  void paintNumbers(Canvas c, Size size) {
    final scale = size.width / board.width;
    for (int i = skip; i < board.numbered.length; i++) {
      final tile = board.tiles[board.numbered[i]];
      final d = tile.size * scale;
      final first = i == skip;
      final next = i == skip + 1;
      final large = first || next;
      final pos = Offset(tile.x * scale, tile.y * scale);
      if (next) {
        final ring = RRect.fromRectAndRadius(
            Rect.fromCenter(center: pos, width: .94 * d, height: .94 * d),
            Radius.circular(.14 * d));
        final pen = Paint()..style = PaintingStyle.stroke;
        c.drawRRect(
            ring,
            pen
              ..color = _dark
              ..strokeWidth = d * .099);
        c.drawRRect(
            ring,
            pen
              ..color = const Color(0xff53eeff)
              ..strokeWidth = d * .053);
      }
      final center = pos - Offset(0, d * (large ? .205 : .245));
      final text = _text('${board.pickOffset + i + 1}',
          d * (large ? .328 : .245), first ? _dark : Colors.white);
      c.drawCircle(center, d * (large ? .223 : .177), Paint()..color = _dark);
      c.drawCircle(
          center,
          d * (large ? .194 : .15),
          Paint()
            ..color = first
                ? _yellow
                : next
                    ? const Color(0xff0066bc)
                    : const Color(0xff2257a2));
      text.paint(c, center - Offset(text.width / 2, text.height / 2));
    }
  }
}
