// Run the same public-frame check when the app runtime imports dart:ui.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'verify.dart' as verify;

void main() {
  test('QuickJS agrees with the recorded public decisions', () {
    final env = Platform.environment;
    final files = (env['TILE_FRAMES'] ?? '')
        .split(Platform.isWindows ? ';' : ':')
        .where((path) => path.isNotEmpty);
    if (files.isEmpty) {
      throw ArgumentError('Set TILE_FRAMES to the benchmark --frames output.');
    }
    verify.main([
      if (env['TILE_RESTART'] == '1') '--restart',
      env['TILE_POLICY'] ?? 'policy',
      ...files
    ]);
  }, timeout: const Timeout(Duration(hours: 1)));
}
