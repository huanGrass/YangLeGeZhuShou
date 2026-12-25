import 'package:tile_snapshot/round.dart';

// Reconstructed selectable surfaces of the published 2026-12-25 maps.
// Keep these independent of the client's overlap calculations. Faces are
// synthetic and the observation order is unrelated to cloud slot indices.
const _daily = [
  (28, 0),
  (28, 8),
  (28, 16),
  (28, 24),
  (28, 32),
  (28, 40),
  (28, 48),
  (28, 56),
  (28, 64),
  (16, 12),
  (40, 12),
  (8, 20),
  (16, 20),
  (40, 20),
  (48, 20),
  (12, 0),
  (44, 32),
  (12, 40),
  (44, 40),
  (12, 48),
  (44, 48),
  (12, 56),
  (44, 56),
  (12, 64),
  (43, 0),
  (43, 64),
  (4, 36),
  (52, 36),
  (4, 52),
  (52, 52),
];
const _world = [
  (4, 64),
  (52, 64),
  (24, 8),
  (32, 8),
  (16, 16),
  (40, 16),
  (16, 32),
  (24, 32),
  (32, 32),
  (40, 32),
  (8, 52),
  (16, 52),
  (24, 52),
  (32, 52),
  (40, 52),
  (48, 52),
  (16, 60),
  (24, 60),
  (32, 60),
  (40, 60),
  (12, 4),
  (44, 4),
  (28, 20),
  (12, 40),
  (20, 40),
  (28, 40),
  (36, 40),
  (44, 40),
  (4, 10),
  (52, 9),
  (8, 28),
  (48, 28),
];

Board cloudOpening(String kind, {int width = 900, double pitch = 90}) {
  final points = kind == 'daily' ? _daily : _world;
  final observed = [
    for (final (i, (x, y)) in points.indexed)
      {
        'x': (width * .14 + x * pitch / 8).round() + i % 3 - 1,
        'y': (width * .29 + y * pitch / 8).round() + i % 2,
        'face': i % 8 + 1,
        'blind': x == 43 || y == 9 || y == 10,
        'parents': <int>[],
        'reserve': false,
        'marked': false,
      }
  ].reversed.toList();
  return Board({
    'w': width,
    'h': width * 2,
    'trayY': (width * 1.39).round(),
    'error': '',
    'hand': <int>[],
    'observed': observed,
    'pitch': pitch.round(),
    'patterns': '001122' * (16 * 16 * 8),
    'cards': [
      for (final c in observed) [c['x'], c['y'], pitch.round(), c['face'], null]
    ]
  });
}
