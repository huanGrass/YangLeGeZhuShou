import 'dart:math' as math;
import 'round.dart';

const toolKeys = ['move_out', 'undo', 'shuffle'];

// Geometry shared by the Windows bitmap and Android overlay. Keep the arrow
// size independent of the frame width so wide buttons retain readable text.
class HintFocus {
  const HintFocus(this.x, this.y, this.width, this.height, this.unit,
      {this.tool = false});
  final double x, y, width, height, unit;
  final bool tool;

  static HintFocus? from(Board board) {
    final advice = board.advice;
    if (!board.valid ||
        advice['intro'] == true ||
        advice['outOfSync'] == true) {
      return null;
    }
    final item = advice['item'];
    if (item == null) {
      final t = board.best;
      if (t == null || t.size <= 0) return null;
      return HintFocus(t.x.toDouble(), t.y.toDouble(), t.size * .96,
          t.size * .96, t.size.toDouble());
    }
    final k = toolKeys.indexOf(item);
    if (k < 0 ||
        k >= board.buttons.length ||
        board.buttons[k] != 1 ||
        k >= board.buttonRects.length) return null;
    final r = board.buttonRects[k];
    if (r.length != 4) return null;
    final left = r[0], top = r[1], w = r[2], h = r[3];
    if (left < board.left ||
        left + w > board.left + board.playWidth ||
        top <= board.trayY ||
        top + h > board.height ||
        w <= 0 ||
        h <= 0) return null;
    // On short displays, inset the bottom stroke slightly to keep both
    // bottom arrows on screen even at the outermost point of their pulse.
    final unit = math.min(h * .56, w * .44);
    final bottom =
        math.min((top + h).toDouble(), board.height - .28 * unit - 1);
    if (bottom <= top + h * .75) return null;
    return HintFocus(
        left + w / 2, (top + bottom) / 2, w.toDouble(), bottom - top, unit,
        tool: true);
  }
}
