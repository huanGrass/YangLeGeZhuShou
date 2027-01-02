import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'package:flutter/services.dart';
import 'game_window.dart' show windowIsOpen;
import 'live_timing.dart';
import 'patterns.dart' show ColorLearning;
import 'policy_runtime.dart';
import 'session.dart';
import 'round.dart';

export 'live_timing.dart' show PlanStage, PlanProgress;

// Android already scopes filesDir to the application ID. Keep portable
// settings, map caches and game memory separate from 1.x on Windows too.
Future<Directory> memoryFolder() async => Directory(Platform.isAndroid
    ? (await const MethodChannel('dev.huangrass.tiles/images')
        .invokeMethod<String>('dataFolder'))!
    : '${File(Platform.resolvedExecutable).parent.path}/data/user-v2/tile_memory');

// Use only IDs from this capture. Never teach patterns, assume a tool,
// or occupy the seventh slot without an immediate matching triple.
Map<String, dynamic>? quickAdvice(Board board, String code) {
  if (!board.valid ||
      board.offBoard ||
      board.patternConflict != null ||
      board.hand.length >= 7 ||
      board.introductory() ||
      board.observed.length < board.tiles.length) return null;
  final hand = <int, int>{}, ready = <int, int>{};
  void add(Map<int, int> counts, int face) =>
      counts[face] = (counts[face] ?? 0) + 1;
  for (final (i, f) in board.hand.indexed) {
    final bolt = i < board.boltSlots.length && board.boltSlots[i] == 1;
    if (!bolt && f <= 0) return null;
    add(hand, bolt ? -1 : f);
  }
  if (hand.values.any((n) => n > 2)) return null;
  final faces = <int>[];
  for (final (i, t) in board.tiles.indexed) {
    final c = board.observed[i];
    if (c['x'] != t.x ||
        c['y'] != t.y ||
        c['parents'] is! List ||
        (c['parents'] as List).isNotEmpty ||
        c['marked'] == true) return null;
    final f = c['gold'] != null ? -1 : c['face'];
    if (f is! int || f == 0) return null;
    faces.add(f);
    add(ready, f);
  }
  int? best;
  var highest = -1;
  for (final (i, face) in faces.indexed) {
    final held = hand[face] ?? 0, available = ready[face]!;
    final triple = held + available >= 3 && board.hand.length + 2 - held < 7;
    if (board.hand.length >= 5 && !triple) continue;
    final timer = board.observed[i]['gold'];
    final score = (held == 2 ? 100 : 0) +
        (triple ? 30 : 0) +
        (timer is int && timer > 0 ? 25 : 0) +
        held * 8 +
        available.clamp(0, 3);
    if (score > highest) {
      best = i;
      highest = score;
    }
  }
  return best == null
      ? null
      : {
          'index': best,
          'calibration': 'quick',
          'scoreFailure': code,
          'risk': '按当前明牌快速推荐，下一帧重试完整评分',
          'learning': false,
        };
}

// A timed-out worker can still complete a checkpoint. Don't queue a
// second copy of that move or send its late answer to a newer frame.
class ScoreRecovery {
  ScoreRecovery({this.deadline = const Duration(seconds: 6)});
  final Duration deadline;
  Future<Map<String, dynamic>>? _late;
  final _ignore = <WindowKey>{};

  Future<Map<String, dynamic>> score(Board b,
      Future<Map<String, dynamic>> Function(bool ignoreOffer) request) async {
    Map<String, dynamic> fallback(String code) {
      _ignore.add(b.window);
      final fast = quickAdvice(b, code);
      if (fast == null) throw code == 'P05' ? 'timeout' : 'planner';
      return fast;
    }

    if (_late != null) return fallback('P05');
    bool expired = false;
    Future<Map<String, dynamic>> attempt() async {
      try {
        return await request(_ignore.remove(b.window));
      } catch (e) {
        if (e != 'planner' || expired) rethrow;
        return request(true);
      }
    }

    final task = attempt();
    try {
      return await task.timeout(deadline, onTimeout: () {
        // With no safe visible move, the full scorer is still the best
        // chance to find a tool or an exit. Keep its original deadline.
        if (quickAdvice(b, 'P05') == null) return task;
        expired = true;
        _late = task;
        void settled() {
          if (identical(_late, task)) _late = null;
        }

        task.then<void>((_) => settled(), onError: (Object _) => settled());
        return fallback('P05');
      });
    } catch (e) {
      if (e == 'planner') return fallback('P03');
      rethrow;
    }
  }
}

// A single worker serializes the windows' scores and shared pattern updates.
// It receives board observations, never the captured pixels.
class Planner {
  Planner({this.memoryOnly = false});
  final bool memoryOnly;
  Future<SendPort>? _start;
  Map<String, dynamic>? cloudMaps, _sentMaps;
  Uint8List? _bank;
  final _recovery = ScoreRecovery();
  int? get patternCount => _bank == null ? null : _bank!.length ~/ patternBytes;

  bool needsExtraSettle(Board board, Board? prior) =>
      board.needsStackSettle(prior) || board.needsColorSettle(_bank);

  Future<Uint8List?> templates() async {
    await (_start ??= _init());
    return _bank;
  }

  Future<SendPort> _init() async {
    final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
    final modules = <String, String>{};
    for (final path
        in manifest.listAssets().where((p) => p.startsWith('policy/'))) {
      modules[path.substring(7)] = await rootBundle.loadString(path);
    }
    if (!modules.containsKey('entry.mjs')) throw 'planner';
    String? folder;
    if (!memoryOnly) {
      folder = (await memoryFolder()).path;
    }
    final ready = ReceivePort();
    await Isolate.spawn(_worker, [ready.sendPort, modules, folder]);
    final init = await ready.first;
    ready.close();
    if (init is! (SendPort, Uint8List)) throw 'planner';
    _bank = init.$2;
    return init.$1;
  }

  static void _worker(List<Object?> args) {
    final ready = args[0] as SendPort;
    final input = ReceivePort();
    final play = Play(
        PolicyRuntime(args[1] as Map<String, String>,
            args[2] == null ? null : Directory(args[2] as String)),
        isOpen: Platform.isWindows && args[2] != null ? windowIsOpen : null);
    ready.send((input.sendPort, play.bank));
    input.listen((message) {
      if (message == null) {
        play.engine.close();
        input.close();
        return;
      }
      if (message is Map<String, dynamic>) {
        play.engine.cloudMaps = message.isEmpty ? null : message;
        return;
      }
      final reply = message[0] as SendPort;
      final b = message[1] as Board?;
      try {
        final opts = message[2] as Map;
        final result = b == null
            ? play.finish(
                window: opts['window'] as WindowKey?,
                victory: opts['victory'] == true,
                clearPatterns: opts['clearPatterns'] == true)
            : play.analyze(b, opts,
                progress: message[3] == true
                    ? (stage, ms) => reply.send((stage, ms))
                    : null);
        reply.send({...result, '_bank': play.bank});
      } catch (e) {
        final retry = e == 'patterns' || e == 'motion';
        if (!retry) play.engine.closeRound();
        if (e == 'patterns' && b?.patternConflict != null) {
          reply.send(b!.patternConflict);
        } else {
          reply.send(retry ? e : 'planner');
        }
      }
    });
  }

  Future<Map<String, dynamic>> send(Board? b,
      [Map<String, dynamic> options = const {}, PlanProgress? progress]) async {
    if (b == null ||
        options['autoCalibrate'] == false ||
        options['items'] != null ||
        options['newRound'] == true) {
      return _request(b, options, progress);
    }
    bool active = true;
    try {
      return await _recovery.score(
          b,
          (ignore) => _request(
              b,
              {...options, if (ignore) 'ignoreOffer': true},
              progress == null
                  ? null
                  : (stage, ms) {
                      if (active) progress(stage, ms);
                    }));
    } finally {
      active = false;
    }
  }

  Future<Map<String, dynamic>> _request(
      Board? b, Map<String, dynamic> options, PlanProgress? progress) async {
    final port = await (_start ??= _init());
    final reply = ReceivePort();
    try {
      if (!identical(_sentMaps, cloudMaps)) {
        port.send(cloudMaps ?? <String, dynamic>{});
        _sentMaps = cloudMaps;
      }
      port.send([reply.sendPort, b, options, progress != null]);
      // Stage notifications and the verdict are ordered on this request's
      // port. Keep one safety deadline even if the worker sends progress.
      final answer = await reply.firstWhere((event) {
        if (event case (PlanStage stage, int? ms)) {
          progress?.call(stage, ms);
          return false;
        }
        return true;
      }).timeout(const Duration(seconds: 26));
      if (answer is PatternConflict) {
        b?.patternConflict = answer;
        throw 'patterns';
      }
      if (answer is String) throw answer;
      final map = Map<String, dynamic>.from(answer as Map);
      _bank = map.remove("_bank") as Uint8List?;
      return map;
    } finally {
      reply.close();
    }
  }

  void close() {
    _start?.then((port) => port.send(null), onError: (Object e) {});
    _start = null;
    _sentMaps = null;
  }
}
