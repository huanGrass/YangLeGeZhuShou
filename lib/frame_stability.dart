import 'dart:typed_data';
import 'round.dart';

/// A display-only Windows sequence. Capture times share the same monotonic
/// clock as the native overlay. Only a newly consumed step resets the pause.
class PickRun {
  PickRun(this.origin);
  static const pauseMs = 2000;
  static const _flightMs = 800;
  // One flying tile can straddle the boundary between two face interiors.
  static const _coveredFaces = 2;
  final ScanResult origin;
  int skipped = 0;
  int _confirmed = 0;
  int _lastPick = 0;
  bool settled = false;
  bool refreshDue = false;
  int? _uncertainSince;

  bool follow(ScanResult sample) {
    refreshDue = false;
    settled = false;
    final b = sample.board, old = origin.board;
    if (old.numbered.isEmpty ||
        b.window != old.window ||
        b.selectedPid != old.selectedPid ||
        b.width != old.width ||
        b.height != old.height ||
        b.left != old.left ||
        b.playWidth != old.playWidth ||
        b.offBoard ||
        b.capturedAt < old.capturedAt ||
        b.capturedAt < _lastPick ||
        b.capturedAt == 0) return false;

    // Even a successful scan can miss a later target under a flying tile.
    // A contradictory tray, spent tool or different board still ends the run.
    int count;
    int arrived = _confirmed;
    if (b.valid) {
      if (b.theme != old.theme) return false;
      final read = b.pickReading(old, allowFalling: true);
      if (read == null ||
          read.arrived < _confirmed ||
          read.arrived == old.numbered.length ||
          read.extra > _coveredFaces) return false;
      count = read.missing;
      arrived = read.arrived;
      settled = read.settled;
    } else {
      if (!b.transientPickFrame) return false;
      count = _movingPrefix(sample);
      if (count < 0) return false;
      // A wholesale loss of the board without a readable tray is not
      // evidence of a departing tile and a local overlap.
      if (count == old.numbered.length && count - skipped > 1 + _coveredFaces)
        return false;
    }
    if (count == 0) {
      // Motion over a later site alone is insufficient to advance.
      _uncertainSince ??= b.capturedAt;
      return b.capturedAt - _uncertainSince! < 320;
    }
    if (settled) {
      _confirmed = count;
    } else if (arrived > _confirmed) {
      // New tray evidence can carry us across several rapid taps. Do not
      // count any other missing face until the board catches up.
      count = arrived;
    } else if (count > skipped) {
      // Allow one visual advance from a verified prefix. The next sample
      // may see the same flying tile over a different badge. No pixel-only
      // observation can consume a second step or the final badge.
      count = skipped == _confirmed && skipped + 1 < old.numbered.length
          ? skipped + 1
          : skipped;
    }
    if (settled || count > skipped) _uncertainSince = null;
    if (count > skipped) _lastPick = b.capturedAt;
    skipped = count;
    if (!settled) {
      // A covered last badge is not proof of completion. Identical scans
      // cannot prolong the grace period or enter the position history.
      _uncertainSince ??= b.capturedAt;
      return b.capturedAt - _uncertainSince! < _flightMs;
    }
    refreshDue = b.capturedAt - _lastPick >= pauseMs;
    return !refreshDue;
  }

  // PrintWindow excludes our outlines. Compare the face interior to the
  // accepted screenshot, ignoring already consumed cells and anything newly
  // exposed under them. A change beyond an intact target is not a prefix.
  int _movingPrefix(ScanResult sample) {
    final old = origin.board;
    final before = origin.pixels, after = sample.pixels;
    if (before == null ||
        after == null ||
        before.length != after.length ||
        before.length != old.width * old.height * 4) return -1;
    int count = skipped;
    for (int i = skipped; i < old.numbered.length; i++) {
      final tile = old.tiles[old.numbered[i]];
      final step = (tile.size * .10).round();
      int changed = 0;
      for (int dy = -3; dy <= 3; dy++) {
        for (int dx = -3; dx <= 3; dx++) {
          final x = tile.x + dx * step, y = tile.y + dy * step;
          if (x < 0 || y < 0 || x >= old.width || y >= old.height) return -1;
          final p = (y * old.width + x) * 4;
          for (int c = p; c < p + 3; c++) {
            if ((before[c] - after[c]).abs() > 32) {
              changed++;
              break;
            }
          }
        }
      }
      if (changed < 5) break;
      count++;
    }
    return count;
  }
}

/// Normal moves need two matching reads. To report a problem, also require
/// four visually quiet reads (three 360 ms intervals) of the same position.
class FrameStability {
  Board? _reference;
  String? _code;
  int _matching = 0, _quiet = 0;
  Uint8List? _sample;
  // A later matching frame can confirm the verdict, but it did not
  // produce it. Keep the original pixels with the deferred advice.
  ScanResult? pending;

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
    return b.window == old.window &&
        b.width == old.width &&
        b.height == old.height &&
        b.error == old.error &&
        b.reason == old.reason &&
        b.theme == old.theme &&
        b.offBoard == old.offBoard &&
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
