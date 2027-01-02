import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tile_snapshot/mobile.dart';
import 'package:tile_snapshot/policy_runtime.dart';

import 'mobile_test.dart' show sample;
import 'strategy_test.dart' show Json, card, view;

void main() {
  final sources = {
    for (final f in Directory('policy').listSync().whereType<File>())
      f.uri.pathSegments.last: f.readAsStringSync(),
  };
  final skip = Platform.environment['TILE_LIBRARY'] == null;
  PolicyRuntime create([String? entry]) {
    final runtime = PolicyRuntime({
      ...sources,
      if (entry != null) 'entry.mjs': entry,
    }, null);
    addTearDown(runtime.close);
    return runtime;
  }

  test('both overlays prioritize the actual seventh slot over the search mode',
      () {
    final b = sample()..hand.addAll([3, 4, 5, 6]);
    for (final mode in ['fallback', 'beam', 'revive', null]) {
      b.apply({'index': 0, 'needsRevive': true, 'scoreMode': mode});
      expect(b.pickWarning, '这一步需要复活');
      expect(mobileHints(b, 1)['tip'], b.pickWarning);
    }
    b.apply({'index': 0, 'needsRevive': false, 'scoreMode': 'revive'});
    expect(b.pickWarning, isNull);
    expect(mobileHints(b, 1)['tip'], isEmpty);
  });

  test('actual final target distinguishes full tray, triple, and reward', () {
    final tiles = [card(180, 450, 7), card(360, 450, 8)];
    final six = [1, 2, 3, 4, 5, 6];
    final full = create().evaluate(view(tiles, six, available: {'revive'}));
    expect(full['index'], isNotNull);
    expect(full['needsRevive'], true);
    final spent = create().evaluate(view(tiles, six, available: {}));
    expect(spent['index'], isNull);
    expect(spent['needsRevive'], isNull);
    final clear =
        create().evaluate(view(tiles, [1, 2, 3, 4, 7, 7], available: {}));
    expect(clear['index'], 0);
    expect(clear['needsRevive'], false);
    final rt = create(r'''
import {fillsTray} from './lightning.mjs';
globalThis.advise = msg => {
    const c=JSON.parse(msg);
    return JSON.stringify({full:fillsTray([1,2,3,4,5,6],c,c.count,c.goal)});
};
''');
    for (final goal in [10, 12]) {
      final live = {'face': 17, 'gold': 1, 'goal': goal, 'count': goal - 1};
      expect(rt.evaluate(live)['full'], false);
      for (final change in [
        {'count': goal - 2},
        {'gold': 0},
        {'reserve': true},
        {'forecast': true},
      ]) {
        expect(rt.evaluate({...live, ...change})['full'], true);
      }
    }
  }, skip: skip);

  test('second pick after a confirmed undo avoids only the returned slot', () {
    final rt = create(r'''
import {PlayHint} from './screen_strategy.mjs';
globalThis.advise = msg => {
    const v=JSON.parse(msg), g=new PlayHint(v),s=g.session;
    const [returned,other,...rest]=v.cards;
    const after={...v,cards:[other,...rest],tray:[...v.tray,returned.face]};
    const undone={...v,items:{...v.items,undo:false},spent:['undo']};
    const next={...v,items:undone.items,cards:[...rest,returned],tray:[...v.tray,other.face]};
    g.advise(v);
    g.advise(after);
    const undo=g.advise(undone), first=s.observation.v.lastUndo;
    const pick=g.advise(next), second=s.observation.v.lastUndo;
    const again=g.advise(next);
    return JSON.stringify({undo:undo?.usedItem,first,second,chosen:pick?.index,
        again:again?.index,returned:s.token(returned),twin:s.token(rest[0])});
};
''');
    Json run(int middle, List<int> tray) => rt.evaluate(view([
          card(180, 360, 7),
          card(360, 360, middle),
          card(540, 360, 7),
          card(180, 540, 2),
          card(360, 540, 9),
          card(540, 540, 10),
        ], tray));
    final blocked = run(6, [1, 2, 3, 4]);
    expect(blocked['undo'], 'undo');
    expect(blocked['first'], blocked['returned']);
    expect(blocked['second'], blocked['returned']);
    expect(blocked['second'], isNot(blocked['twin']));
    expect(blocked['chosen'], isNot(4));
    expect(blocked['again'], blocked['chosen']);
    // The intervening pick made a pair. Taking the returned tile now clears.
    final useful = run(7, [1, 2, 3, 7]);
    expect(useful['undo'], 'undo');
    expect(useful['second'], isNull);
    expect(useful['chosen'], anyOf(0, 4));
  }, skip: skip);

  test('a high score for a covered pair cannot force an immediate repick', () {
    final rt = create(r'''
import {ordinaryShape,SupplyPolicy} from './supply_policy.mjs';
globalThis.advise = msg => {
    const {covered}=JSON.parse(msg);
    const shape=ordinaryShape({slots:[1,2,3].map(x=>['board',x,0]),parents:[[],[],[0]]});
    const engine=new SupplyPolicy(shape,{});
    engine.memory.partial=true;
    engine.memory.pressure=()=>[100,1,0];
    const cards=[{id:1,face:11,ready:true,parents:[]},
                 {id:2,face:4,ready:true,parents:[]}];
    if(covered)cards.push({id:3,face:1,ready:false,parents:[1]});
    const v={cards,active:87,items:{revive:true},tray:[9,1,1,13,10],lastUndo:1};
    return JSON.stringify({action:engine.decide(v)});
};
''');
    for (final covered in [true, false]) {
      expect(rt.evaluate({'covered': covered})['action'], 2);
    }
  }, skip: skip);

  test('keep the planned pick or tool while items remain', () {
    final rt = create(r'''
import {prepareShape} from './gold_open_play.mjs';
import {protect} from './tray_routes.mjs';
import {verifyProbe} from './tray_forecast.mjs';
globalThis.advise = msg => {
    const {action,known,five,spent}=JSON.parse(msg);
    const blockers=[[],[],[],[0],[1]];
    while(blockers.length<(five?19:17))blockers.push([blockers.length-1]);
    const sequence=blockers.map((_,i)=>[i+1,0,1]);
    const m={shape:prepareShape({sequence,blockers}),
        live:new Uint8Array(sequence.length).fill(1),slots:new Map(sequence.map(([id],i)=>[id,i]))};
    const cards=[5,6,6,7].map((face,i)=>({id:i+1,face,ready:i<3,parents:i===3?[1]:[],
        blind:i===1,gold:0}));
    if(known)cards[0].face=6;
    const items=spent?{}:{revive:1,move_out:1,undo:1};
    const v={cards,tray:[1,2,3,4],items,active:21,
        lastUndo:null,collected:8,lightningGoal:12};
    if(five){
        v.active=24;
        v.tray.push(8);
        cards[0].face=5;
        cards[1].face=2;
        if(known)cards[2].face=2;
    }
    const scores=[10,-12,8,null];
    const r=protect(v,m,action,scores);
    verifyProbe(v,m,r,scores);
    return JSON.stringify(r);
};
''');
    for (final five in [false, true]) {
      for (final known in [false, true]) {
        for (final action in [1, 'undo', 'move_out']) {
          final result =
              rt.evaluate({'action': action, 'five': five, 'known': known});
          expect(result['action'], action);
          expect(result['checked'], false);
          expect(result['risk'], isNull);
        }
      }
    }
    // The original last-item safety check still finds the only visible pair.
    final last =
        rt.evaluate({'action': 1, 'five': true, 'known': true, 'spent': true});
    expect(last['checked'], true);
    expect(last['action'], 3);
  }, skip: skip);
}
