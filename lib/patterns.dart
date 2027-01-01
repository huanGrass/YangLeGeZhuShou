import 'dart:math' as math;
import 'dart:typed_data';

import 'bindings.dart';
import 'round.dart';

// Each learned face is a row-major RGB sample from the native recognizer.
const patternSide = 16;
const patternBytes = patternSide * patternSide * 3;
const patternCapacity = 16;

// Only inspect a pair which already passed the native one-to-one match.
// A dark horizontal rim across both margins, or a translation that more
// than halves the interior error, is evidence for replacing an old crop.
bool displacedSample(Uint8List old, Uint8List fresh) {
  var rim = 0;
  for (final x in [0, 1, 2, 13, 14, 15]) {
    final i = x * 3;
    if (old[i + 1] < 220 &&
        old[i + 1] - old[i + 2] > 32 &&
        old[i] <= old[i + 1] &&
        fresh[i] >= 227 &&
        fresh[i + 1] >= 237 &&
        fresh[i + 2] >= 187) {
      rim++;
    }
  }
  if (rim == 6) return true;

  int error(int offset, {bool half = false}) {
    var sum = 0;
    for (var y = 2; y < patternSide - 2; y++) {
      final start = (y * patternSide + 2) * 3;
      for (var i = start; i < start + (patternSide - 4) * 3; i++) {
        final sample =
            half ? (fresh[i] + fresh[i + offset]) ~/ 2 : fresh[i + offset];
        final d = sample - old[i];
        sum += d * d;
      }
    }
    return sum;
  }

  final fixed = error(0);
  if (fixed < 8 * 8 * (patternSide - 4) * (patternSide - 4) * 3) return false;
  for (var y = -1; y <= 1; y++) {
    for (var x = -1; x <= 1; x++) {
      if (x == 0 && y == 0) continue;
      final offset = (y * patternSide + x) * 3;
      if (2 * error(offset) < fixed || 2 * error(offset, half: true) < fixed) {
        return true;
      }
    }
  }
  return false;
}

// Older scans could learn a white-backed lightning from a shaded copy.
// This check is only for stored 16x16 samples. Require both sloping tips,
// a wide yellow waist and clear cream margins. The outer row may be a rim.
bool legacyLightning(Uint8List sample) {
  var margins = 0, yellow = 0, otherInk = 0;
  final widths = List.filled(patternSide, 0);
  final sums = List.filled(patternSide, 0);
  for (int y = 1; y < 15; y++) {
    for (int x = 1; x < 15; x++) {
      final i = (y * patternSide + x) * 3;
      final r = sample[i], g = sample[i + 1], b = sample[i + 2];
      if (r >= 225 && g >= 235 && b >= 185 && b <= 225) {
        if (x <= 2 || x >= 13) margins++;
        continue;
      }
      if (r < 165 ||
          g < 132 ||
          r - b < 74 ||
          g - b < 58 ||
          r - g < -8 ||
          r - g > 60) {
        if (b < 165 || g < 218) otherInk++;
        continue;
      }
      widths[y]++;
      sums[y] += x;
      if (r >= 235 && g >= 215 && b <= 165) yellow++;
    }
  }
  if (margins < 52 ||
      otherInk > 8 ||
      yellow < 12 ||
      widths[7] < 7 ||
      widths[8] < 7 ||
      widths[2] > 4 ||
      widths[13] > 4 ||
      widths[5] > 6 ||
      widths[10] > 6) return false;
  double center(int y) => sums[y] / widths[y];
  // Separated stripes can share the same tips and waist. Require a
  // continuous stroke through the middle twelve rows of the sample.
  for (int y = 2; y <= 13; y++) {
    if (widths[y] == 0 || (y > 2 && (center(y) - center(y - 1)).abs() > 2))
      return false;
  }
  return center(2) >= center(5) + 1 &&
      center(10) >= center(13) + 1 &&
      center(5) < 7.5 &&
      center(10) > 7.5;
}

extension ColorLearning on Board {
  // Slots and full ordinary tiles are sampled before recoloring panels.
  // A covered fragment cannot corroborate the size of the artwork.
  Set<int> get markedOnly {
    final plain = hand.toSet();
    final marked = <int>{};
    for (final c in observed.take(tiles.length)) {
      if (c.containsKey('gold')) continue;
      (c['marked'] == true ? marked : plain).add(c['face'] as int);
    }
    return marked..removeAll(plain);
  }

  // Give a previously unseen rotating face time to finish changing even
  // when there is no full-size reference to compare against yet.
  bool needsColorSettle(Uint8List? bank) {
    final faces = markedOnly;
    if (faces.isEmpty) return false;
    if (bank == null || bank.isEmpty) return true;
    final samples = BytesBuilder(copy: false);
    for (final id in faces) {
      final end = id * patternBytes;
      if (id <= 0 || end > patterns.length) return true;
      samples.add(Uint8List.sublistView(patterns, end - patternBytes, end));
    }
    final ids = matchPatterns(bank, samples.takeBytes());
    return ids == null || ids.any((id) => id > bank.length ~/ patternBytes);
  }
}

// sampleMarked replaces the blue panel with this neutral background.
// Estimate the artwork's centre and area from contrast against it.
const _cream = [245, 255, 205];

typedef _Ink = ({int mass, double x, double y});

_Ink _ink(Uint8List pixels) {
  var mass = 0, x = 0, y = 0;
  for (var i = 0; i < patternSide * patternSide; i++) {
    var weight = 0;
    for (var k = 0; k < 3; k++) {
      weight = math.max(weight, (pixels[3 * i + k] - _cream[k]).abs());
    }
    if (weight < 18) continue;
    mass += weight;
    x += weight * (i % patternSide);
    y += weight * (i ~/ patternSide);
  }
  return (mass: mass, x: x / math.max(1, mass), y: y / math.max(1, mass));
}

// A frozen intermediate frame can pass the time check. Only veto a new
// marked sample when a larger reference explains its colour AND structure.
// Never infer the final face from an animation or change a stored ID.
bool shrinkingCopy(Uint8List icon, Uint8List bank, Uint8List current) {
  final small = _ink(icon);
  if (small.mass == 0) return false;
  for (final samples in [bank, current]) {
    for (var end = patternBytes; end <= samples.length; end += patternBytes) {
      final ref = Uint8List.sublistView(samples, end - patternBytes, end);
      final full = _ink(ref);
      if (full.mass <= small.mass) continue;
      final scale = math.sqrt(small.mass / full.mass);
      if (scale < .4 || scale > .82) continue;

      if (_fitsScale(icon, ref, small, full, scale, animation: true))
        return true;
    }
  }
  return false;
}

// Full tiles and coloured panels can use slightly different artwork sizes.
// Estimate scale from the foreground, then check the actual RGB pixels.
// This is deliberately separate from the much looser animation veto.
bool scaledPatternPair(Uint8List a, Uint8List b) {
  final first = _ink(a), second = _ink(b);
  if (first.mass == 0 || second.mass == 0) return false;
  final swap = first.mass > second.mass;
  final small = swap ? second : first, full = swap ? first : second;
  final scale = math.sqrt(small.mass / full.mass);
  if (scale < .89 ||
      scale > .97 ||
      (small.x - full.x).abs() > .75 ||
      (small.y - full.y).abs() > .75) return false;
  return _fitsScale(swap ? b : a, swap ? a : b, small, full, scale);
}

// A small rotating panel can leave part of its blue background on one
// side of a diagonal stroke. Only examine a copy of the stored sample.
// The outermost ring was already neutralized by the native reader.
Uint8List? cleanPanelMargin(Uint8List sample) {
  final pixels = Uint8List.fromList(sample);
  final edge = <int>[];
  var pale = 0;
  void visit(int x, int y) {
    if (x < 1 || y < 1 || x >= patternSide - 1 || y >= patternSide - 1) return;
    final pos = y * patternSide + x, i = pos * 3;
    final r = pixels[i], g = pixels[i + 1], b = pixels[i + 2];
    if (r < 127 || r > 237 || g < 183 || b < 196 || b <= r + 8) return;
    if (r >= 200 && g >= 230 && b >= 238 && b >= r + 15) pale++;
    pixels.setAll(i, _cream);
    edge.add(pos);
  }

  for (var i = 1; i < patternSide - 1; i++) {
    visit(i, 1);
    visit(i, patternSide - 2);
    visit(1, i);
    visit(patternSide - 2, i);
  }
  for (var i = 0; i < edge.length; i++) {
    final x = edge[i] % patternSide, y = edge[i] ~/ patternSide;
    visit(x - 1, y);
    visit(x + 1, y);
    visit(x, y - 1);
    visit(x, y + 1);
  }
  return pale >= 8 ? pixels : null;
}

// Used only after a failed move with an independently identified source.
// The removed margin must coincide with empty paper in the other sample.
bool panelCopy(Uint8List original, Uint8List cleaned, Uint8List plain) {
  var removed = 0, paper = 0;
  for (var i = 0; i < patternBytes; i += 3) {
    if (original[i] == cleaned[i] ||
        original[i] < 200 ||
        original[i + 1] < 230 ||
        original[i + 2] < 238) continue;
    removed++;
    if ((plain[i] - _cream[0]).abs() < 24 &&
        (plain[i + 1] - _cream[1]).abs() < 24 &&
        (plain[i + 2] - _cream[2]).abs() < 24) paper++;
  }
  if (removed < 8 || paper * 5 < removed * 4) return false;
  final a = _ink(cleaned), b = _ink(plain);
  if (a.mass == 0 ||
      b.mass == 0 ||
      (a.x - b.x).abs() > .6 ||
      (a.y - b.y).abs() > .6) return false;
  final scale = math.sqrt(a.mass / b.mass);
  return scale >= .89 &&
      scale <= 1.03 &&
      _fitsScale(cleaned, plain, a, b, scale, panel: true);
}

bool _fitsScale(
    Uint8List icon, Uint8List ref, _Ink small, _Ink full, double scale,
    {bool animation = false, bool panel = false}) {
  int channel(int x, int y, int k) =>
      x < 0 || x >= patternSide || y < 0 || y >= patternSide
          ? _cream[k]
          : ref[3 * (y * patternSide + x) + k];

  var error = 0.0, contrast = 0, original = 0;
  final bias = [0.0, 0.0, 0.0];
  // The recognizer forces the outer ring to cream on marked samples.
  for (var y = 1; y < patternSide - 1; y++) {
    final v = full.y + (y - small.y) / scale;
    final top = v.floor(), dy = v - top;
    for (var x = 1; x < patternSide - 1; x++) {
      final u = full.x + (x - small.x) / scale;
      final left = u.floor(), dx = u - left;
      for (var k = 0; k < 3; k++) {
        double row(int j) =>
            channel(left, j, k) * (1 - dx) + channel(left + 1, j, k) * dx;
        final actual = icon[3 * (y * patternSide + x) + k];
        final delta = row(top) * (1 - dy) + row(top + 1) * dy - actual;
        error += delta * delta;
        if (!animation) {
          final difference = channel(x, y, k) - actual;
          original += difference * difference;
          bias[k] += delta;
        }
        final ink = actual - _cream[k];
        contrast += ink * ink;
      }
    }
  }
  // Require both low absolute error and a close fit relative to the
  // icon's own contrast, especially for pale or sparse custom artwork.
  const channels = (patternSide - 2) * (patternSide - 2) * 3;
  if (animation) return error < 16 * 16 * channels && error * 5 < contrast;
  if (panel) {
    return error < 22 * 22 * channels &&
        error * 10 < contrast &&
        bias.every((n) => n.abs() < 6 * channels / 3);
  }
  return error < 18 * 18 * channels &&
      error * 30 < contrast &&
      error * 2 < original &&
      bias.every((n) => n.abs() < 4 * channels / 3);
}
