import 'dart:convert';
import 'dart:io';

import 'ten.dart';

/// Records only verified, untouched boards. Keep the same write across
/// duplicate scans, focus changes and advances along the current route.
class TenOpenings {
  TenOpenings(this._dataFolder,
      {this.replayBudget = const Duration(milliseconds: 80)});
  final Future<Directory> Function() _dataFolder;
  final Duration replayBudget;
  String? _lastFullGrid;
  Future<bool>? _saved;
  Future<bool>? get saved => _saved;

  /// Only look up explicitly saved high scores at the start of a game.
  /// Live frames along a route and deviations keep using the normal planner.
  Future<TenPlan> plan(TenGrid grid, TenPlan? previous) async {
    if (grid.eaten == 0 && previous?.grid.digits != grid.digits) {
      final replay =
          await _bestReplay(grid).timeout(replayBudget, onTimeout: () => null);
      if (replay != null) return replay;
    }
    return TenPlan.plan(grid, previous);
  }

  static final _replayName = RegExp(r'^ten-[0-9]+-([0-9]{1,3})\.json$');

  Future<TenPlan?> _readReplay(TenGrid grid, File file, int score) async {
    try {
      if (await file.length() > 16384) return null;
      final data = jsonDecode(await file.readAsString());
      if (data is! Map || data['version'] != 1 || data['score'] != score) {
        return null;
      }
      final rows = data['rows'], moves = data['moves'];
      if (rows is! List ||
          rows.length != 16 ||
          !rows.every((r) => r is String && r.length == 10) ||
          rows.join() != grid.digits ||
          moves is! List ||
          moves.length > 80) {
        return null;
      }
      final pairs = <int>[];
      for (final move in moves) {
        if (move case [int a, int b]) {
          pairs.addAll([a, b]);
        } else {
          return null;
        }
      }
      final replay = TenPlan.replay(grid, pairs);
      return replay.total == score ? replay : null;
    } on Exception {
      // A damaged or concurrently removed file cannot hide the next one.
      return null;
    }
  }

  Future<TenPlan?> _bestReplay(TenGrid grid) async {
    final timer = Stopwatch()..start();
    try {
      final dir =
          Directory('${(await _dataFolder()).path}/ten_openings/replays');
      final files = <({File file, int score})>[];
      if (!await dir.exists()) return null;
      await for (final file in dir.list(followLinks: false)) {
        if (timer.elapsed >= replayBudget) return null;
        if (file is! File) continue;
        final match = _replayName.firstMatch(file.uri.pathSegments.last);
        if (match == null) continue;
        final score = int.parse(match[1]!);
        if (score > 0 && score <= 160) files.add((file: file, score: score));
      }
      files.sort((a, b) => b.score.compareTo(a.score));
      // Start a few small reads together, but consume results in score order.
      const batchSize = 8;
      for (int i = 0; i < files.length; i += batchSize) {
        if (timer.elapsed >= replayBudget) return null;
        final batch = [
          for (final entry in files.skip(i).take(batchSize))
            _readReplay(grid, entry.file, entry.score),
        ];
        for (final read in batch) {
          final replay = await read;
          if (replay != null) return replay;
        }
      }
    } on Exception {
      // Storage is optional, including on devices without a data folder.
    }
    return null;
  }

  void accept(TenPlan? plan) {
    if (plan == null || plan.grid.eaten != 0) {
      _lastFullGrid = null;
      if (plan?.opening == null) _saved = null;
      return;
    }
    final digits = plan.grid.digits;
    if (_lastFullGrid == digits) return;
    _lastFullGrid = digits;
    _saved = _write(plan);
  }

  Future<bool> _write(TenPlan plan) async {
    final now = DateTime.now().toUtc();
    final digits = plan.grid.digits;
    final record = {
      'version': 1,
      'savedAt': now.toIso8601String(),
      'rows': [for (int i = 0; i < 160; i += 10) digits.substring(i, i + 10)],
      'score': plan.total,
      // Inclusive corners, indexed left to right from 0 to 159.
      'moves': [
        for (final move in plan.moves) [move.first, move.last]
      ],
    };
    try {
      final folder = Directory('${(await _dataFolder()).path}/ten_openings');
      await folder.create(recursive: true);
      final path = '${folder.path}/ten-${now.microsecondsSinceEpoch}.json';
      // A replay reader must never see a partially written JSON file.
      final temp = await File('$path.tmp')
          .writeAsString(jsonEncode(record), flush: true);
      await temp.rename(path);
      return true;
    } on Exception {
      // Storage problems must never interrupt live hints.
      return false;
    }
  }
}
