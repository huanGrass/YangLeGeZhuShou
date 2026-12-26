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
        history={round,original:{cloud:{mode},world:{colors:setup.colors}}};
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
  if (args.length < 2) {
    throw ArgumentError('Usage: verify.dart POLICY_DIR FRAMES.json [...]');
  }
  final sources = {
    for (final file in Directory(args.first).listSync().whereType<File>())
      if (file.path.endsWith('.mjs') || file.path.endsWith('.json'))
        file.uri.pathSegments.last: file.readAsStringSync(),
    'entry.mjs': _entry,
  };
  final times = <String, List<int>>{};
  int games = 0;
  for (final path in args.skip(1)) {
    final layouts = jsonDecode(File(path).readAsStringSync()) as Map;
    for (final layout in layouts.entries) {
      for (final game in layout.value) {
        final frames = game['frames'] as List;
        if (frames.isEmpty || frames.length != game['tape'].length) {
          throw StateError('Missing frames for ${game['id']}');
        }
        final setup = {
          for (final key in ['template', 'mode', 'colors']) key: game[key]
        };
        final runtime = PolicyRuntime(sources, null);
        try {
          for (int i = 0; i < frames.length; i++) {
            final frame = frames[i];
            final clock = Stopwatch()..start();
            final result = runtime.evaluate({
              if (i == 0) 'setup': setup,
              'view': frame['view'],
              'bonus': game['payAt'] == i,
            });
            clock.stop();
            if (!result.containsKey('action') ||
                frame['action'] != result['action']) {
              throw StateError(
                  'Layout ${layout.key} game ${game['id']} step $i '
                  'expected ${frame['action']}, got ${result['action']}');
            }
            (times[game['mode']] ??= []).add(clock.elapsedMicroseconds);
          }
        } finally {
          runtime.close();
        }
        games++;
      }
    }
  }
  if (games == 0) throw StateError('Empty replay');
  print('$games complete games verified');
  for (final entry in times.entries) {
    final t = entry.value..sort();
    String ms(double p) =>
        (t[((t.length - 1) * p).floor()] / 1000).toStringAsFixed(2);
    print('${entry.key} ${t.length} decisions in ms '
        'p50 ${ms(.5)}, p95 ${ms(.95)}, p99 ${ms(.99)}, max ${ms(1)}');
  }
}
