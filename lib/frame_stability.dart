import 'dart:typed_data';
import 'round.dart';

/// Normal moves need two matching reads. To report a problem, also require
/// four visually quiet reads (three 360 ms intervals) of the same position.
class FrameStability {
  Board? _reference;
  String? _code;
  int _matching = 0, _quiet = 0;
  Uint8List? _sample;
  Board? pending;

  bool get readyForIssue => _quiet >= 4;
  bool get readyForMove => _matching >= 2 && (pending == null || readyForIssue);
  // Three matching board reads span two capture intervals. Ignore motion
  // on the grass outside the tiles, which may continue indefinitely.
  bool get readyForAnimation => _matching >= 3;

  void reset() {
    _reference = null;
    _code = null;
    _sample = null;
    _matching = _quiet = 0;
    pending = null;
  }

  bool _sameReading(Board? b) {
    final old = _reference;
    if (b == null || old == null) return b == old;
    if (b.valid || old.valid) return b.sameAs(old);
    return b.client == old.client &&
        b.width == old.width &&
        b.height == old.height &&
        b.error == old.error &&
        b.reason == old.reason &&
        b.failedSlot == old.failedSlot &&
        b.found == old.found &&
        b.filled == old.filled &&
        b.trayY == old.trayY;
  }

  // Check against a fixed reference so slow movement accumulates. Exclude
  // window chrome and tool buttons. A moving tile changes dozens of samples.
  static Uint8List? _sampleBoard(Board? b, Uint8List? rgba) {
    if (b == null || rgba == null || rgba.length != b.width * b.height * 4) {
      return null;
    }
    final w = b.width, h = b.height;
    final step = (w ~/ 100).clamp(4, 128);
    final top = h ~/ 8, end = h * 9 ~/ 10;
    final cols = (w + step - 1) ~/ step;
    final rows = (end - top + step - 1) ~/ step;
    final result = Uint8List(cols * rows * 3);
    var at = 0;
    for (var y = top; y < end; y += step) {
      for (var x = 0; x < w; x += step) {
        final i = 4 * (w * y + x);
        result[at++] = rgba[i];
        result[at++] = rgba[i + 1];
        result[at++] = rgba[i + 2];
      }
    }
    return result;
  }

  bool _unchanged(Uint8List? next) {
    final old = _sample;
    if (old == null || next == null) return old == next;
    if (old.length != next.length) return false;
    var changed = 0;
    for (int i = 0; i < old.length; i += 3) {
      if ((old[i] - next[i]).abs() > 32 ||
          (old[i + 1] - next[i + 1]).abs() > 32 ||
          (old[i + 2] - next[i + 2]).abs() > 32) {
        if (++changed >= 8) return false;
      }
    }
    return true;
  }

  // Called in the capture isolate. Skip transferring another full screenshot
  // only if the one already offered for saving still matches the pixels.
  bool matchesSavedFailure(Board b, Uint8List rgba) =>
      readyForIssue && _sameReading(b) && _unchanged(_sampleBoard(b, rgba));

  void observe(String code, Board? b, Uint8List? rgba) {
    if (code != _code || !_sameReading(b)) {
      reset();
      _code = code;
      _reference = b;
    }
    _matching++;
    final next = _sampleBoard(b, rgba);
    if (_quiet == 0 || !_unchanged(next)) {
      if (pending != null) {
        // A move can change the picture before it changes the recognized
        // cards. Never publish a verdict from before that movement.
        pending = null;
        _reference = b;
        _matching = 1;
      }
      _quiet = 1;
      _sample = next;
    } else {
      _quiet++;
    }
  }
}
