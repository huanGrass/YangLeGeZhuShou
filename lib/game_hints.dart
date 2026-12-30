import 'dart:ffi';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'bindings.dart';
import 'diagnostic.dart';
import 'hint_focus.dart';
import 'preview.dart';
import 'round.dart';
import 'ten.dart';

final _show = tileLibrary.lookupFunction<
    Int32 Function(Int64, Int64, Int32, Int32, Pointer<Uint8>, Uint32),
    int Function(int, int, int, int, Pointer<Uint8>, int)>('tile_hints_window');
final _motion = tileLibrary.lookupFunction<
    Int32 Function(
        Int64, Int64, Int32, Int32, Int32, Int32, Int32, Pointer<Uint8>, Int32),
    int Function(int, int, int, int, int, int, int, Pointer<Uint8>,
        int)>('tile_hint_motion');
final _stop = tileLibrary
    .lookupFunction<Void Function(), void Function()>('tile_hints_close');
// No screenshot pixels here. Only the outlines, badges and labels are rasterized.
Future<Uint8List> drawHints(Board b, int limit, {int skip = 0}) async {
  final recorder = ui.PictureRecorder();
  final size = ui.Size(b.width.toDouble(), b.height.toDouble());
  final canvas = ui.Canvas(recorder);
  final route = b.tenPlan;
  if (route != null) {
    paintTenHints(canvas, route);
  } else {
    PositionMarks(b, limit, skip: skip).paint(canvas, size);
  }
  return _raster(recorder.endRecording(), b.width, b.height);
}

void paintTenHints(ui.Canvas canvas, TenPlan route) {
  final unit = route.grid.unit;
  const ink = ui.Color(0xff092d31);
  const gold = ui.Color(0xffffd316);
  final paint = ui.Paint()..style = ui.PaintingStyle.stroke;
  final boxes = route.highlights;
  for (int i = boxes.length - 1; i >= 0; --i) {
    final r = ui.RRect.fromRectAndRadius(
        boxes[i].deflate(unit * .04), ui.Radius.circular(unit * .13));
    paint.color = ink;
    paint.strokeWidth = unit * (i == 0 ? .15 : .1);
    canvas.drawRRect(r, paint);
    paint.color = i == 0 ? gold : const ui.Color(0xff53eeff);
    paint.strokeWidth = unit * (i == 0 ? .085 : .055);
    canvas.drawRRect(r, paint);
  }
  final area = route.grid.bounds;
  final text = (ui.ParagraphBuilder(ui.ParagraphStyle(maxLines: 1))
        ..pushStyle(ui.TextStyle(
            color: gold, fontSize: unit * .43, fontWeight: ui.FontWeight.bold))
        ..addText(route.label))
      .build()
    ..layout(ui.ParagraphConstraints(width: area.width));
  final badge = ui.Rect.fromCenter(
      center: ui.Offset(area.center.dx, area.top - unit * .94),
      width: text.longestLine + unit * .6,
      height: text.height + unit * .22);
  canvas.drawRRect(
      ui.RRect.fromRectAndRadius(badge, ui.Radius.circular(unit * .23)),
      ui.Paint()..color = ink);
  canvas.drawParagraph(
      text, ui.Offset(badge.left + unit * .3, badge.top + unit * .11));
  text.dispose();
}

Future<Uint8List> _raster(ui.Picture picture, int width, int height) async {
  try {
    final image = await picture.toImage(width, height);
    try {
      final data =
          (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      return Uint8List.sublistView(data);
    } finally {
      image.dispose();
    }
  } finally {
    picture.dispose();
  }
}

typedef HintMotion = ({
  int x,
  int y,
  int w,
  int h,
  int frames,
  Uint8List pixels
});

// Record text once. The strip has eight columns; its pixels are sent once
// per new recommendation, not once per timer tick or unchanged capture.
Future<HintMotion?> drawMotion(Board b, int limit, {int skip = 0}) async {
  final painter = PositionMarks(b, limit, skip: skip);
  final f = painter.focus;
  if (f == null) return null;
  final pad = f.unit * .31 + 2;
  final x = math.max(0, (f.x - f.width / 2 - pad).floor());
  final y = math.max(0, (f.y - f.height / 2 - pad).floor());
  final w = math.min(b.width, (f.x + f.width / 2 + pad).ceil()) - x;
  final h = math.min(b.height, (f.y + f.height / 2 + pad).ceil()) - y;
  if (w <= 0 || h <= 0) return null;
  // Bound the readback on unusually large displays.
  final rows = math.min(6, (32 * 1024 * 1024) ~/ (w * h * 8 * 4));
  if (rows == 0 || w * 8 > 8192) return null;
  final size = ui.Size(b.width.toDouble(), b.height.toDouble());
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  final area =
      ui.Rect.fromLTWH(x.toDouble(), y.toDouble(), w.toDouble(), h.toDouble());
  canvas.clipRect(area, doAntiAlias: false);
  painter.paintLabels(canvas, size);
  final labels = recorder.endRecording();
  final sheet = ui.PictureRecorder();
  final target = ui.Canvas(sheet);
  final frames = rows * 8;
  try {
    for (int i = 0; i < frames; i++) {
      target.save();
      target.translate(
          ((i % 8) * w - x).toDouble(), ((i ~/ 8) * h - y).toDouble());
      target.clipRect(area, doAntiAlias: false);
      target.drawPicture(labels);
      painter.paintFocus(target, size, i / frames);
      target.restore();
    }
    final pixels = await _raster(sheet.endRecording(), 8 * w, rows * h);
    return (x: x, y: y, w: w, h: h, frames: frames, pixels: pixels);
  } finally {
    labels.dispose();
  }
}

void _play(Board frame, HintMotion strip) {
  final ptr = allocateBuffer(strip.pixels.length);
  try {
    ptr.asTypedList(strip.pixels.length).setAll(0, strip.pixels);
    _motion(frame.client, frame.capturedAt, strip.x, strip.y, strip.w, strip.h,
        strip.frames, ptr, strip.pixels.length);
  } finally {
    releaseBuffer(ptr);
  }
}

typedef HintSink = int Function(Board? frame, Uint8List? rgba);
int _windows(Board? frame, Uint8List? rgba) {
  if (frame == null) return _show(0, 0, 0, 0, nullptr, 0);
  Pointer<Uint8> ptr = nullptr;
  try {
    if (rgba != null) {
      if (rgba.length != frame.width * frame.height * 4)
        throw StateError('hint size');
      ptr = allocateBuffer(rgba.length);
      ptr.asTypedList(rgba.length).setAll(0, rgba);
    }
    return _show(frame.client, frame.capturedAt, frame.width, frame.height, ptr,
        frame.selectedPid);
  } finally {
    if (ptr != nullptr) releaseBuffer(ptr);
  }
}

// The monitor has compared 'frame' with the accepted position before calling.
// Identical captures only renew the visibility deadline, without a new image.
class GameHints {
  GameHints({
    this.send = _windows,
    this.draw = drawHints,
    Future<HintMotion?> Function(Board, int)? motion,
  }) : _buildMotion = motion ?? (send == _windows ? drawMotion : null);
  final HintSink send;
  final Future<Uint8List> Function(Board, int) draw;
  final Future<HintMotion?> Function(Board, int)? _buildMotion;
  int _epoch = 0;
  bool _started = false;
  Object? _painted;
  bool _occluded = false;
  bool get occluded => _occluded;
  bool get displayed => _painted != null && !_occluded;

  void clear() {
    _epoch++;
    if (_painted != null) send(null, null);
    _painted = null;
    _occluded = false;
  }

  void close() {
    clear();
    if (_started && send == _windows) _stop();
    _started = false;
  }

  Future<void> showRemaining(Board board, Board frame, int skip) =>
      sync(board, frame, 1, skip: skip);

  // Most diagnostic frames have no playable cards. Keep the same foreground,
  // size and freshness checks as a normal hint, including cached renewals.
  Future<void> showFailure(Board frame, Diagnostic report,
      {int limit = 1}) async {
    if (frame.client == 0 ||
        frame.capturedAt == 0 ||
        frame.width < 300 ||
        frame.height < 510) {
      clear();
      return;
    }
    final epoch = ++_epoch;
    final key = (frame.window, frame.width, frame.height, report, limit);
    Uint8List? pixels;
    if (_painted != key) {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      final size = ui.Size(frame.width.toDouble(), frame.height.toDouble());
      final board = report.issue.sample?.board;
      // Storage warnings can accompany a valid recommendation.
      if (report.issue.code == 'P02' && board != null && board.valid) {
        PositionMarks(board, limit).paint(canvas, size);
      }
      paintDiagnostic(canvas, size, report);
      pixels =
          await _raster(recorder.endRecording(), frame.width, frame.height);
    }
    if (epoch != _epoch) return;
    _started = true;
    final result = send(frame, pixels);
    _occluded = result == -2;
    _painted = result == 1 || _occluded ? key : null;
  }

  Future<void> sync(Board board, Board frame, int limit, {int skip = 0}) async {
    if (skip < 0 ||
        skip > 0 && skip >= board.numbered.length ||
        !frame.valid && !(skip > 0 && frame.transientPickFrame) ||
        !board.valid ||
        frame.client == 0 ||
        frame.capturedAt == 0 ||
        frame.window != board.window ||
        frame.selectedPid != board.selectedPid ||
        frame.width != board.width ||
        frame.height != board.height ||
        board.advice['intro'] == true ||
        board.advice['outOfSync'] == true ||
        (board.tenPlan == null &&
            board.best == null &&
            board.advice['item'] == null)) {
      clear();
      return;
    }
    final key = (board, limit, skip);
    final epoch = ++_epoch;
    final bytes = _painted == key
        ? null
        : skip == 0
            ? await draw(board, limit)
            : await drawHints(board, limit, skip: skip);
    if (epoch != _epoch) return;
    _started = true;
    // An initially occluded bitmap is cached before its motion can start.
    // On the first visible retry, attach the strip to the fresh timestamp.
    final startMotion = bytes != null || _occluded;
    final result = send(frame, bytes);
    // A covered window can retry with the same bitmap on the next fresh
    // sample. Keep monitoring, but don't report that the player can see it.
    _occluded = result == -2;
    _painted = result == 1 || _occluded ? key : null;
    if (result < 0 && !_occluded) throw StateError('hint window');
    if (result == 1 &&
        startMotion &&
        _buildMotion != null &&
        HintFocus.from(board) != null) {
      // The first, fully legible frame is already up. An optional animation
      // must never disable the static recommendation or revive an old board.
      try {
        final strip = skip == 0
            ? await _buildMotion(board, limit)
            : await drawMotion(board, limit, skip: skip);
        if (epoch == _epoch && strip != null) _play(frame, strip);
      } catch (_) {
        // Keep the initial marker if readback is unavailable.
      }
    }
  }
}
