// Re-evaluate complete, public observations saved by benchmark.mjs --frames
// through the application's QuickJS host. Keep the expected actions outside JS.
import 'dart:convert';
import 'dart:io';

import 'package:tile_snapshot/policy_runtime.dart';

const String _entry = r"""
import {TemplateRound} from './screen_template.mjs';
import {PlayHint} from './screen_strategy.mjs';
import {WorldPlan} from './screen_world.mjs';

let hint, previous, session, mode;
globalThis.advise = message => {
    const {setup, view, bonus} = JSON.parse(message);
    if(typeof globalThis.templatePick!=='function')throw Error('Missing native reviewer');
    let history=null;
    if(setup){
        const round=new TemplateRound(setup.template,80);
        mode=setup.mode;
        const cloud={mode,lightningAllowance:setup.lightningAllowance,lightningGoal:setup.lightningGoal};
        if(setup.reviewV1)cloud.reviewV1=setup.reviewV1;
        history={round,original:{cloud,world:{colors:setup.colors},supply:setup.supply}};
        hint=new PlayHint(view,history);
    }else if(bonus){
        hint.frame={view:previous};
        if(!hint.afterBonus(view))throw Error('Unrecognized payout');
    }else session.confirm();
    if(setup||bonus){
        session=hint.session;
        session.rules=mode;
        if(mode!=='ordinary'){
            session.world=new WorldPlan(view,history,session.round);
            session.world.colors.setFaces([]);
        }
    }
    previous=view;
    const action=session.decide(view,[]);
    if(!(session.complete&&session.round.slots||session.remaining?.template))
        throw Error('Missing template');
    return JSON.stringify({action});
};
""";

void main(List<String> args) {
  final restart = args.isNotEmpty && args.first == '--restart';
  if (restart) args = args.sublist(1);
  if (args.length < 2) {
    throw ArgumentError(
        'Usage: verify.dart [--restart] POLICY_DIR FRAMES.json [...]');
  }
  final sources = {
    for (final file in Directory(args.first).listSync().whereType<File>())
      if (file.path.endsWith('.mjs') || file.path.endsWith('.json'))
        file.uri.pathSegments.last: file.readAsStringSync(),
  };
  final direct = {...sources, 'entry.mjs': _entry};
  final times = <String, List<int>>{};
  int games = 0, restored = 0;
  for (final path in args.skip(1)) {
    final layouts = jsonDecode(File(path).readAsStringSync()) as Map;
    for (final layout in layouts.entries) {
      for (final game in layout.value) {
        final frames = game['frames'] as List;
        final snapshot = game['snapshot'] != null;
        final count = snapshot
            ? game['prompts'] + (game['unconfirmed'] == true ? 1 : 0)
            : game['tape'].length;
        if (frames.isEmpty || frames.length != count) {
          throw StateError('Missing frames for ${game['id']}');
        }
        final setup = {
          for (final key in [
            'template',
            'mode',
            'colors',
            'supply',
            'reviewV1',
            'lightningAllowance',
            'lightningGoal'
          ])
            key: game[key]
        };
        // Snapshot trials exercise the shipped entry point, including cloud
        // matching, confirmation and groups. Each game gets fresh storage.
        final runtime = PolicyRuntime(snapshot ? sources : direct, null);
        try {
          if (snapshot) {
            if (game['cloud'] != null) runtime.cloudMaps = game['cloud'];
            for (final e in (game['initialFiles'] as Map).entries) {
              runtime.save(e.key, e.value);
            }
          }
          final pay = game['payAt'] as int?;
          final reloads = <int>{
            6,
            54,
            (frames.length * .54).floor(),
            frames.length - 12,
            if (pay != null) ...[pay, pay + 1, pay + 12]
          };
          for (int i = 0; i < frames.length; i++) {
            final frame = frames[i];
            final reopen = restart && snapshot && i > 0 && reloads.contains(i);
            if (reopen) {
              // Rebuild from the checkpoint alone, with no map service or
              // pending suggestion left in the new JavaScript context.
              runtime.cloudMaps = null;
              runtime.closeRound();
            }
            final input = snapshot
                ? frame['view'] as Map<String, dynamic>
                : {
                    if (i == 0) 'setup': setup,
                    'view': frame['view'],
                    'bonus': game['payAt'] == i,
                  };
            final clock = Stopwatch()..start();
            final result = runtime.evaluate(input);
            clock.stop();
            if (reopen) {
              if (result['restoredItems'] == null) {
                throw StateError(
                    'Layout ${layout.key} game ${game['id']} step $i lost checkpoint');
              }
              restored++;
            }
            if (snapshot) {
              final expected = frame['expected'] as Map;
              if (!expected.containsKey('index') ||
                  !expected.containsKey('item')) {
                throw StateError('Missing reference for ${game['id']} step $i');
              }
              for (final field in expected.entries) {
                if (jsonEncode(field.value) != jsonEncode(result[field.key])) {
                  throw StateError(
                      'Layout ${layout.key} game ${game['id']} step $i '
                      '${field.key} expected ${field.value}, got ${result[field.key]}');
                }
              }
            } else if (!result.containsKey('action') ||
                frame['action'] != result['action']) {
              throw StateError(
                  'Layout ${layout.key} game ${game['id']} step $i '
                  'expected ${frame['action']}, got ${result['action']}');
            }
            final group = reopen ? 'restart' : game['mode'] as String;
            (times[group] ??= []).add(clock.elapsedMicroseconds);
          }
        } finally {
          runtime.close();
        }
        games++;
      }
    }
  }
  if (games == 0) throw StateError('Empty replay');
  if (restart && restored == 0) throw StateError('No snapshot restarts');
  print('$games replay sequences verified');
  if (restart) print('$restored checkpoint restarts verified');
  for (final entry in times.entries) {
    final t = entry.value..sort();
    String ms(double p) =>
        (t[((t.length - 1) * p).floor()] / 1000).toStringAsFixed(2);
    final mean = t.reduce((a, b) => a + b) / t.length / 1000;
    print('${entry.key} ${t.length} decisions in ms '
        'mean ${mean.toStringAsFixed(2)}, p50 ${ms(.5)}, '
        'p95 ${ms(.95)}, p99 ${ms(.99)}, max ${ms(1)}');
  }
}
