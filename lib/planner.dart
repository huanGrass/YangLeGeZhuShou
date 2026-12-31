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

// A single worker serializes the windows' scores and shared pattern updates.
// It receives board observations, never the captured pixels.
class Planner {
  Planner({this.memoryOnly = false});
  final bool memoryOnly;
  Future<SendPort>? _start;
  Map<String, dynamic>? cloudMaps, _sentMaps;
  Uint8List? _bank;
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
