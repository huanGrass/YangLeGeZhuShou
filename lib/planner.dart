import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'package:flutter/services.dart';
import 'patterns.dart' show ColorLearning;
import 'policy_runtime.dart';
import 'session.dart';
import 'round.dart';

// One worker owns a single game. Neither frame pixels nor image handles are
// sent to the planner. A queue serializes reset, correction and scoring.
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
      folder = Platform.isAndroid
          ? await const MethodChannel('dev.huangrass.tiles/images')
              .invokeMethod<String>('dataFolder')
          : '${File(Platform.resolvedExecutable).parent.path}/data/tile_memory';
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
    final play = Play(PolicyRuntime(args[1] as Map<String, String>,
        args[2] == null ? null : Directory(args[2] as String)));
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
      try {
        final b = message[1] as Board?;
        final opts = message[2] as Map;
        if (b == null) {
          if (opts['victory'] == true) {
            final done = play.engine.evaluate({'victory': true});
            play.reset();
            reply.send({...done, '_bank': play.bank});
          } else {
            play.reset(clearPatterns: opts['clearPatterns'] == true);
            reply.send(<String, dynamic>{'_bank': play.bank});
          }
        } else {
          reply.send({...play.analyze(b, opts), '_bank': play.bank});
        }
      } catch (e) {
        final retry = e == 'patterns' || e == 'motion';
        if (!retry) play.engine.close();
        reply.send(retry ? e : 'planner');
      }
    });
  }

  Future<Map<String, dynamic>> send(Board? b,
      [Map<String, dynamic> options = const {}]) async {
    final port = await (_start ??= _init());
    final reply = ReceivePort();
    try {
      if (!identical(_sentMaps, cloudMaps)) {
        port.send(cloudMaps ?? <String, dynamic>{});
        _sentMaps = cloudMaps;
      }
      port.send([reply.sendPort, b, options]);
      final answer = await reply.first.timeout(const Duration(seconds: 26));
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
