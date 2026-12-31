import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart' show MaterialApp, Size, SizedBox;
import 'package:flutter_test/flutter_test.dart';
import 'package:tile_snapshot/cloud_maps.dart';
import 'package:tile_snapshot/main.dart';
import 'package:tile_snapshot/planner.dart';
import 'package:tile_snapshot/policy_runtime.dart';
import 'package:tile_snapshot/session.dart';
import 'cloud_boards.dart';

const day = '2026-12-25';
final fixture = File('test/fixtures/$day.json.gz').readAsBytesSync();
typedef Json = Map<String, dynamic>;

Uint8List archive(Json data) =>
    Uint8List.fromList(gzip.encode(utf8.encode(jsonEncode(data))));

// Synthetic board with a stacked pair, a partially overlapping tile and
// three positions far enough apart to start on the surface.
Json compactExample() {
  final slots = [
    [0, 0, 1],
    [16, 0, 0],
    [32, 0, 0],
    [0, 0, 1],
    [21, 4, 0],
    [0, 16, 0],
  ];
  return {
    'version': 2,
    'date': day,
    'daily': {
      'mode': 'ordinary',
      'slots': slots,
      'quotas': [
        [3, 0],
        [0, 0],
        [3, 0]
      ],
      'reviewV1': {'layout': '6-1-2', 'plan': 'late'},
    },
    'world': {
      'mode': 'color',
      'slots': slots,
      'quotas': [
        [3, 2],
        [3, 1]
      ],
      'colorSlots': [1, 2, 5],
    },
  };
}

Future<Json> lightningMaps(int total, int goal) {
  final data = jsonDecode(utf8.decode(gzip.decode(fixture)));
  final world = data['world'];
  world['mode'] = 'gold';
  world['colorPool'] = {};
  world['colorSlots'] = [];
  world['counts']['1'] -= total;
  world['counts']['17'] = total;
  world['lightningSlots'] = List.generate(9, (i) => i + 100);
  world['lightningInPool'] = total - 9;
  world['collectCount'] = goal;
  return decodeCloudMaps(
      Uint8List.fromList(gzip.encode(utf8.encode(jsonEncode(data)))), day);
}

Json opening([String kind = 'daily']) => {
      'cards': cloudOpening(kind).observed,
      'tray': <int>[],
      'pitch': 90,
      'items': {for (final key in items.keys) key: true},
      'rules': 'auto',
      'spent': [],
      'colorFaces': [],
    };

void main() {
  final native = Platform.environment['TILE_LIBRARY'] != null;
  late File cache;
  late Json maps;
  setUp(() async {
    final tmp = await Directory.systemTemp.createTemp('cloud-test-');
    addTearDown(() => tmp.delete(recursive: true));
    cache = File('${tmp.path}/maps.gz');
    maps = await decodeCloudMaps(fixture, day);
  });
  test('the Beijing day rolls over at 16:00 UTC, even across years', () {
    expect(mapDay(DateTime.utc(2026, 12, 31, 15, 59, 59)), '2026-12-31');
    expect(mapDay(DateTime.utc(2026, 12, 31, 16)), '2027-01-01');
  });
  test('offline review choices are optional and scoped to ordinary maps',
      () async {
    final data = jsonDecode(utf8.decode(gzip.decode(fixture)));
    Future<Json> decode() => decodeCloudMaps(
        Uint8List.fromList(gzip.encode(utf8.encode(jsonEncode(data)))), day);
    const choice = {'layout': '276-12-34', 'plan': 'late'};
    data['daily']['reviewV1'] = {
      ...choice,
      'weights': [1, 2]
    };
    data['world']['reviewV1'] = choice;
    final decoded = await decode();
    expect(decoded['daily']['reviewV1'], choice);
    expect(decoded['world'].containsKey('reviewV1'), isFalse);
    for (final plan in ['branches', 'pressure', 'pressureFast']) {
      final selected = {...choice, 'plan': plan};
      data['daily']['reviewV1'] = {
        ...selected,
        'weights': [1, 2],
        'draws': 999,
      };
      expect((await decode())['daily']['reviewV1'], selected);
    }
    for (final invalid in [
      null,
      'late',
      {...choice, 'plan': 'invalid'},
      {...choice, 'layout': 1},
      {...choice, 'layout': 'x' * 27}
    ]) {
      data['daily']['reviewV1'] = invalid;
      expect((await decode())['daily'].containsKey('reviewV1'), isFalse);
    }
  });
  test('only the validated lightning allowance reaches the planner', () async {
    for (final kind in ['daily', 'world']) {
      expect(maps[kind], isNot(contains('lightningAllowance')));
    }
    final gold = (await lightningMaps(12, 10))['world'] as Json;
    expect(gold.keys,
        unorderedEquals(['mode', 'layout', 'colors', 'lightningAllowance']));
    expect(gold['lightningAllowance'], 2);
    expect((await lightningMaps(15, 10))['world']['lightningAllowance'], 5);
    await expectLater(lightningMaps(12, 13), throwsFormatException);
  });
  test('v2 reconstructs geometry and keeps quotas out of the planner',
      () async {
    final data = compactExample();
    final decoded = await decodeCloudMaps(archive(data), day);
    expect(decoded['daily']['layout'], [
      [0, 0, true, []],
      [16, 0, false, []],
      [32, 0, false, []],
      [
        0,
        0,
        true,
        [0]
      ],
      [
        21,
        4,
        false,
        [1]
      ],
      [0, 16, false, []],
    ]);
    expect(decoded['daily']['reviewV1'], data['daily']['reviewV1']);
    expect(decoded['world']['colors'], [1, 2, 5]);
    expect(
        decoded['world'].keys, unorderedEquals(['mode', 'layout', 'colors']));
    data['world'] = {
      'mode': 'gold',
      'slots': data['world']['slots'],
      'quotas': [
        [3, 0]
      ],
      'lightning': {
        'fixed': [0, 3],
        'random': 1,
        'goal': 2
      },
    };
    final gold = (await decodeCloudMaps(archive(data), day))['world'];
    expect(gold['lightningAllowance'], 1);
    expect(gold.keys,
        unorderedEquals(['mode', 'layout', 'colors', 'lightningAllowance']));
  });
  test('v2 rejects broken geometry, inventory and special slots', () async {
    for (final edit in <void Function(dynamic)>[
      (d) => d['version'] = 3,
      (d) => d['daily']['slots'][1][2] = 2,
      (d) => d['daily']['slots'][0] = [1, 2, 3, 4],
      (d) => d['daily']['slots'][0][0] = -1,
      (d) => d['daily']['quotas'] = [
            [3, 0]
          ],
      (d) => d['daily']['quotas'] = [
            [2, 0],
            [4, 0]
          ],
      (d) => d['world']['quotas'] = [
            [3, 4],
            [3, -1]
          ],
      (d) => d['world']['colorSlots'] = [1, 1, 5],
      (d) => d['world']['colorSlots'] = [1, 2, 6],
      (d) => d['world']['colorSlots'] = [1, 2],
      (d) => d['world']['lightning'] = {},
      (d) => d['world']['mode'] = 'gold',
      for (final bolt in [
        {
          'fixed': [2, 2],
          'random': 1,
          'goal': 2
        },
        {
          'fixed': [2, 6],
          'random': 1,
          'goal': 2
        },
        {
          'fixed': [2, 4],
          'random': -1,
          'goal': 2
        },
        {
          'fixed': [2, 4],
          'random': 1,
          'goal': 4
        },
        {
          'fixed': [2, 4],
          'random': 2,
          'goal': 1
        },
      ])
        (d) => d['world'] = {
              'mode': 'gold',
              'slots': d['daily']['slots'],
              'quotas': [
                [3, 0]
              ],
              'lightning': bolt,
            },
    ]) {
      final data = compactExample();
      edit(data);
      await expectLater(
          decodeCloudMaps(archive(data), day), throwsFormatException);
    }
  });
  testWidgets('startup, automatic retry, manual retry and the map details',
      (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.binding.setSurfaceSize(const Size(360, 590));
    final today = mapDay(DateTime.now());
    final data = compactExample()..['date'] = today;
    var requests = 0;
    final cloud = CloudMaps(() async => throw const FileSystemException(),
        get: (uri) async {
      if (++requests <= 4 || uri.host == 'api.github.com') {
        throw const HttpException('GitHub 404');
      }
      return archive(data);
    });
    await tester
        .pumpWidget(MaterialApp(home: ReviewPage(grab: null, cloud: cloud)));
    await tester.pumpAndSettle();
    expect(requests, 2);
    await tester.pump(const Duration(minutes: 30));
    await tester.pumpAndSettle();
    expect(requests, 4);
    await tester.tap(find.text('重试同步'));
    await tester.pumpAndSettle();
    expect(requests, 6);
    expect(find.textContaining('已匹配'), findsNothing);
    await tester.tap(find.text('云图已同步'));
    await tester.pumpAndSettle();
    expect(find.textContaining('每日挑战　普通 · 6 个牌位'), findsOneWidget);
    expect(find.textContaining('大世界　　变色 · 6 个牌位'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });
  test('GitHub base64, same-day offline cache, no stale fallback', () async {
    final requests = <Uri>[];
    final bytes = archive(compactExample());
    final client = CloudMaps(() async => cache, get: (uri) async {
      requests.add(uri);
      if (requests.length > 1) throw const SocketException('offline');
      return utf8.encode(jsonEncode({
        'name': '$day.json.gz',
        'size': bytes.length,
        'encoding': 'base64',
        'content': base64Encode(bytes)
            .replaceFirstMapped(RegExp('.{60}'), (m) => '${m[0]}\n')
      }));
    });
    final result = await client.load(day);
    expect(result?['daily']['layout'], hasLength(6));
    expect(result?['world']['colors'], [1, 2, 5]);
    expect(await client.load(day), equals(result));
    expect(requests.single.toString(),
        'https://api.github.com/repos/huanGrass/YangLeGeZhuShou-Maps/contents/maps/2026-12-25.json.gz?ref=main');
    expect(await client.load('2026-12-26'), isNull);
    expect(requests, hasLength(3));
    expect(await cache.readAsBytes(), bytes);
  });
  test('reads the old cache offline and never overwrites it', () async {
    final old = File('${cache.path}.v1');
    await old.writeAsBytes(fixture);
    await cache.writeAsBytes([0]);
    var requests = 0;
    final client = CloudMaps(() async => cache,
        legacyCache: () async => old,
        get: (_) async {
          requests++;
          throw const SocketException('offline');
        });
    expect(await client.load(day), maps);
    expect(requests, 0);
    await cache.writeAsBytes(archive(compactExample()));
    expect((await client.load(day))?['daily']['layout'], hasLength(6));
    expect(await old.readAsBytes(), fixture);
  });
  test('invalid archives never trigger a request outside maps/', () async {
    final requests = <Uri>[];
    final client = CloudMaps(() async => cache, get: (uri) async {
      requests.add(uri);
      if (uri.host != 'api.github.com') return Uint8List(4);
      return utf8.encode(jsonEncode({
        'name': '$day.json.gz',
        'size': fixture.length,
        'encoding': 'base64',
        'content': base64Encode(fixture),
      }));
    });
    expect(await client.load(day), isNull);
    expect(requests, hasLength(2));
    expect(requests.first.path, endsWith('/contents/maps/$day.json.gz'));
    expect(requests.last.path, endsWith('/main/maps/$day.json.gz'));
    expect(await cache.exists(), isFalse);
  });
  test('corrupt cache and rate-limited API recover from raw', () async {
    await cache.writeAsBytes([1, 2]);
    final requests = <Uri>[];
    final bytes = archive(compactExample());
    final client = CloudMaps(() async => cache, get: (uri) async {
      requests.add(uri);
      if (uri.host == 'api.github.com') throw const HttpException('GitHub 403');
      return bytes;
    });
    expect(await client.load(day), isNotNull);
    expect(requests.last.toString(),
        'https://raw.githubusercontent.com/huanGrass/YangLeGeZhuShou-Maps/main/maps/$day.json.gz');
    expect(await cache.readAsBytes(), bytes);
  });
  test('malformed legacy cache entries are rejected', () async {
    final raw = jsonDecode(utf8.decode(gzip.decode(fixture)));
    for (final edit in <void Function(dynamic)>[
      (d) => d['version'] = 2,
      (d) => d['date'] = '2026-11-25',
      (d) => d['world']['level'] = 100024,
      (d) => d['world']['colorSlots'][0] = 96,
      (d) => d['daily']['counts']['1'] = 18,
      (d) => d['world']['slots'][1] = d['world']['slots'][0],
      (d) => d['daily']['slots'][0][2] = 1,
      (d) => d['world']['lightningInPool'] = 3,
      (d) => d['extra'] = ' ' * 300000,
    ]) {
      final data = jsonDecode(jsonEncode(raw));
      edit(data);
      await expectLater(
          decodeCloudMaps(archive(data), day), throwsFormatException);
    }
  });
  test('invalid downloaded maps cannot enter the cache', () async {
    for (final edit in <void Function(dynamic)>[
      (d) => d['date'] = '2026-11-25',
      (d) => d['world']['colorSlots'][0] = 96,
      (d) => d['daily']['quotas'][0][0] = 18,
      (d) => d['daily']['slots'][0][2] = 2,
      (d) => d['extra'] = ' ' * 300000,
    ]) {
      final data = compactExample();
      edit(data);
      final bytes = archive(data);
      expect(
          await CloudMaps(() async => cache, get: (_) async => bytes).load(day),
          isNull);
      expect(await cache.exists(), isFalse);
    }
  });

  final sources = {
    for (final f in Directory('policy').listSync().whereType<File>())
      f.uri.pathSegments.last: f.readAsStringSync()
  };
  PolicyRuntime engine({bool cloud = true}) {
    final runtime = PolicyRuntime(sources, cache.parent);
    if (cloud) runtime.cloudMaps = maps;
    addTearDown(runtime.close);
    return runtime;
  }

  test('multi-step is optional on a cached position and stops at six', () {
    final runtime = engine();
    final view = opening();
    var i = 0;
    for (final card in view['cards']) {
      card['face'] = i++ ~/ 3 + 1;
    }
    final single = runtime.evaluate(view);
    expect(single, isNot(contains('multiPick')));
    final enabled = {...view, 'multiStep': true};
    final group = runtime.evaluate(enabled);
    final picks = group['multiPick'] as List;
    expect(picks, hasLength(6));
    expect(picks.toSet(), hasLength(6));
    expect(picks.first, single['index']);
    expect(group['scores'], single['scores']);
    expect(group['steps'], single['steps']);
    expect(runtime.evaluate(view), isNot(contains('multiPick')));
    expect(runtime.evaluate(enabled)['multiPick'], picks);
  }, skip: !native);

  test('multi-step shortens the route and skips special maps', () {
    final runtime = engine();
    final daily = runtime.evaluate({...opening(), 'multiStep': true});
    expect(daily['multiPick'], hasLength(4));
    final world = runtime.evaluate({...opening('world'), 'multiStep': true});
    expect(world, isNot(contains('multiPick')));
  }, skip: !native);

  group('verify the issued route against a new screenshot', () {
    late Json start;
    late List layout;
    late List<int> slots;
    setUp(() {
      start = {...opening(), 'multiStep': true};
      layout = maps['daily']['layout'];
      slots = [];
      final cards = start['cards'] as List;
      for (final (i, c) in cards.indexed) {
        slots.add(layout.indexWhere((slot) =>
            (slot[3] as List).isEmpty &&
            (126 + slot[0] * 90 / 8 - c['x']).abs() < 2 &&
            (261 + slot[1] * 90 / 8 - c['y']).abs() < 2));
        c['face'] = i ~/ 3 + 1;
      }
      expect(slots, isNot(contains(-1)));
    });

    Json after(List<int> picks) {
      final cards = start['cards'] as List;
      final removed = {for (final i in picks) slots[i]};
      final hand = <int>[];
      for (final i in picks) {
        final face = cards[i]['face'] as int;
        final at = hand.indexOf(face);
        if (at >= 0 && at != hand.lastIndexOf(face)) {
          hand.removeWhere((f) => f == face);
        } else {
          hand.insert(at < 0 ? hand.length : at, face);
        }
      }
      // Keep the original IDs private. Derive new tops from the fixture
      // and supply their actual faces only in the second screenshot.
      return {
        ...start,
        'tray': hand,
        'cards': [
          for (final (i, c) in cards.indexed.toList().reversed)
            if (!picks.contains(i)) c,
          for (final slot in layout)
            if ((slot[3] as List).isNotEmpty &&
                (slot[3] as List).every(removed.contains))
              {
                'x': (126 + slot[0] * 90 / 8).round(),
                'y': (261 + slot[1] * 90 / 8).round(),
                'face': 11,
                'parents': <int>[],
                'blind': slot[2],
                'marked': false,
                'reserve': false,
              },
        ],
      };
    }

    void expectTail(Json result, Json shot, List<int> route, int count) {
      if (count == route.length) {
        expect(result['pickOffset'], isNull);
        expect(result['scoreMode'], isNot('sequence'));
        return;
      }
      final wanted = [
        for (final i in route.skip(count))
          (shot['cards'] as List).indexOf(start['cards'][i])
      ];
      expect(wanted, isNot(contains(-1)));
      expect(result['pickOffset'], count);
      expect(result['multiPick'], wanted);
      expect(result['index'], wanted.first);
      expect(result['item'], isNull);
      expect(result['scoreMode'], 'sequence');
      expect(result['scores'], everyElement(isNull));
    }

    for (final count in [1, 2, 3, 4, 5, 6]) {
      test('prefix of $count with reordered detections and repeated tray', () {
        final runtime = engine();
        final route = List<int>.from(runtime.evaluate(start)['multiPick']);
        final shot = after(route.take(count).toList());
        final result = runtime.evaluate(shot);
        expect(result['expectedSteps'], count);
        expect(result['steps'], count);
        expectTail(result, shot, route, count);
        final duplicate = runtime.evaluate(shot);
        expectTail(duplicate, shot, route, count);
        expect(duplicate['steps'], count);
        expect(duplicate['expectedSteps'], isNull);
        expect(duplicate['recovered'], 0);
      });
    }

    test('a false rim on the next numbered pick cannot interrupt a group', () {
      final runtime = engine();
      final route = List<int>.from(runtime.evaluate(start)['multiPick']);
      final shot = after(route.take(2).toList());
      final target = start['cards'][route[2]] as Json;
      final index = (shot['cards'] as List).indexOf(target);
      target['blind'] = true;
      target['rim'] = {'dx': -1, 'count': 3, 'confidence': .9};
      final result = runtime.evaluate(shot);
      expect(result['expectedSteps'], 2);
      expect(result['mappedStacks'], isNot(contains(index)));
      expectTail(result, shot, route, 2);
    });

    test('several pauses preserve the original numbers up to the last pick',
        () {
      final runtime = engine();
      final route = List<int>.from(runtime.evaluate(start)['multiPick']);
      var previous = 0;
      for (final n in [2, 3, 5, 6]) {
        final shot = after(route.take(n).toList());
        final result = runtime.evaluate(shot);
        expect(result['expectedSteps'], n - previous);
        expect(result['steps'], n);
        expectTail(result, shot, route, n);
        // Same board, new recognition order. Index-based replay would
        // point to different cards here.
        final shuffled = {
          ...shot,
          'cards': (shot['cards'] as List).reversed.toList()
        };
        final reread = runtime.evaluate(shuffled);
        expect(reread['steps'], n);
        expectTail(reread, shuffled, route, n);
        previous = n;
      }
    });

    test('an unverified scan cannot consume a partially finished group', () {
      final runtime = engine();
      final route = List<int>.from(runtime.evaluate(start)['multiPick']);
      final shot = after(route.take(2).toList());
      expectTail(runtime.evaluate(shot), shot, route, 2);
      final bad = runtime.evaluate({
        ...shot,
        'tray': [15]
      });
      expect(bad['outOfSync'], true);
      expect(bad['index'], isNull);
      expect(bad['pickOffset'], isNull);
      expectTail(runtime.evaluate(shot), shot, route, 2);
      final off = runtime.evaluate({...shot, 'multiStep': false});
      expect(off['multiPick'], isNull);
      expect(off['pickOffset'], isNull);
      expect(off['scoreMode'], isNot('sequence'));
    });

    test('a different same-face pick after a pause releases the tail', () {
      final runtime = engine();
      final route = List<int>.from(runtime.evaluate(start)['multiPick']);
      final shot = after([route.first]);
      expectTail(runtime.evaluate(shot), shot, route, 1);
      final cards = start['cards'] as List;
      final other = List.generate(cards.length, (i) => i).firstWhere((i) =>
          i != route.first &&
          i != route[1] &&
          cards[i]['face'] == cards[route[1]]['face'] &&
          cards[i]['blind'] != true);
      final deviated = after([route.first, other]);
      expect(deviated['tray'], after(route.take(2).toList())['tray']);
      final result = runtime.evaluate(deviated);
      expect(result['steps'], 2);
      expect(result['outOfSync'], isNot(true));
      expect(result['expectedSteps'], isNull);
      expect(result['pickOffset'], isNull);
      expect(result['scoreMode'], isNot('sequence'));
    });

    test('a wrong surviving face cannot consume the plan or checkpoint', () {
      final runtime = engine();
      final route = List<int>.from(runtime.evaluate(start)['multiPick']);
      final shot = after(route.take(3).toList());
      final cards = shot['cards'] as List;
      const log = 'round-v1.json';
      final saved = runtime.read(log);
      final bad = runtime.evaluate({
        ...shot,
        'cards': [
          {...cards.first as Json, 'face': 15},
          ...cards.skip(1)
        ]
      });
      expect(bad['outOfSync'], true);
      expect(bad['expectedSteps'], isNull);
      expect(bad['verifiedSteps'], 0);
      expect(runtime.read(log), saved);
      expect(runtime.evaluate(shot)['expectedSteps'], 3);
      final events = jsonDecode(runtime.read(log))['events'] as List;
      expect(events, hasLength(2));
      expect(events.last, isNot(contains('expectedSteps')));
    });

    test('a different removal with the same face uses normal inference', () {
      final runtime = engine();
      final first = runtime.evaluate(start)['index'] as int;
      final other = first % 3 == 0 ? first + 1 : first - 1;
      final shot = after([other]);
      expect(shot['tray'], after([first])['tray']);
      final changed = runtime.evaluate(shot);
      expect(changed['expectedSteps'], isNull);
      expect(changed['steps'], 1);
      expect(changed['outOfSync'], isNot(true));
    });
  }, skip: !native);

  test('only matched gold maps with up to two misses start urgent', () async {
    final runtime = PolicyRuntime({
      ...sources,
      'entry.mjs': r'''
import {ManualHistory} from './screen_learning.mjs';
import {attachCloud} from './cloud_map.mjs';
import {PlayHint} from './screen_strategy.mjs';
globalThis.advise=message=>{
    const view=JSON.parse(message), history=new ManualHistory(null,view);
    attachCloud(history,view);
    const hint=new PlayHint(view,history);
    const result=hint.advise(view);
    const options=hint.session.base.options;
    return JSON.stringify({cloud:result.cloudMap,limit:options.planGold.limit,
        urgent:options.clock===options.timers.urgent});
};
'''
    }, null);
    addTearDown(runtime.close);
    final view = opening('world');
    view['cards'][0]['face'] = 17;
    view['cards'][0]['gold'] = 4;
    for (final (total, goal, urgent) in [
      (12, 10, true),
      (12, 9, false),
      (15, 13, true),
      (15, 10, false),
      (18, 10, false),
      (12, 12, true),
    ]) {
      runtime.cloudMaps = await lightningMaps(total, goal);
      final result = runtime.evaluate(view);
      expect(result['cloud']['lightningAllowance'], total - goal);
      expect(result['limit'], urgent ? 0 : 'auto');
      expect(result['urgent'], urgent);
    }
    final legacy = await lightningMaps(12, 10);
    legacy['world'].remove('lightningAllowance');
    runtime.cloudMaps = legacy;
    expect(runtime.evaluate(view)['limit'], 'auto');
    runtime.cloudMaps = null;
    final local = runtime.evaluate(view);
    expect(local['cloud'], isNull);
    expect(local['limit'], 'auto');
  }, skip: !native);

  test('a resumed round keeps its matched lightning allowance offline',
      () async {
    maps = await lightningMaps(12, 10);
    final first = engine();
    expect(
        first.evaluate(opening('world'))['cloudMap']['lightningAllowance'], 2);
    final next = opening('world');
    // The top at (16,32) leaves all lower cards covered.
    final pick = next['cards'].removeAt(25);
    next['tray'] = [pick['face']];
    next['undoFace'] = pick['face'];
    expect(first.evaluate(next)['steps'], 1);
    first.close();
    final restored = engine(cloud: false).evaluate(next);
    expect(restored['steps'], 1);
    expect(restored['cloudMap']['lightningAllowance'], 2);
  }, skip: !native);

  for (final kind in ['daily', 'world']) {
    final daily = kind == 'daily';
    testWidgets('$kind through the Flutter planner at desktop and phone scales',
        (tester) async {
      await tester.runAsync(() async {
        for (final (width, pitch) in [(417, 41.7), (1080, 107.6)]) {
          final planner = Planner(memoryOnly: true)..cloudMaps = maps;
          try {
            final board = cloudOpening(kind, width: width, pitch: pitch);
            // Repeated captures need distinct samples for the eight faces.
            final stride = board.patterns.length ~/ 8;
            for (int i = 0; i < 8; i++) {
              board.patterns.fillRange(i * stride, (i + 1) * stride, 30 * i);
            }
            final result = await planner.send(board);
            board.apply(result);
            expect(result['cloudMap']?['kind'], kind);
            expect(result['known'], daily ? 276 : 267);
            expect(result['profile'], daily ? 'ordinary' : 'color');
            expect(result['complete'], true);
            expect(result['colorKnown'], daily ? 0 : 24);
            expect(board.best, isNotNull);
            expect(board.numbered, isEmpty);
            board.apply(await planner.send(board, {'multiStep': true}));
            if (daily) {
              expect(board.numbered, hasLength(4));
              expect(board.numbered.first, result['index']);
            } else {
              expect(board.numbered, isEmpty);
            }
            board.apply(await planner.send(board));
            expect(board.numbered, isEmpty);
          } finally {
            planner.close();
          }
        }
      });
    }, skip: !native);
  }
  test('a near miss, missing tile or occupied tray keeps local scoring', () {
    for (final edit in <void Function(Json)>[
      (v) => v['cards'][0]['x'] += 22,
      (v) => v['cards'].removeLast(),
      (v) => v['tray'] = [3],
      (v) => v['cards'][0]['marked'] = true,
    ]) {
      final v = opening();
      edit(v);
      final result = engine().evaluate(v);
      expect(result['cloudMap'], isNull);
      expect(result['index'], isNotNull);
    }
  }, skip: !native);
  test('late sync can attach at step zero and cannot replace a moving session',
      () {
    final e = engine(cloud: false);
    expect(e.evaluate(opening())['cloudMap'], isNull);
    e.cloudMaps = maps;
    expect(e.evaluate(opening())['cloudMap']['kind'], 'daily');
    final next = opening();
    final pick = next['cards'].removeAt(0);
    next['tray'] = [pick['face']];
    next['undoFace'] = pick['face'];
    expect(e.evaluate(next)['outOfSync'], true);
    // Removing (52,52) exposes two cards half a tile above and below it.
    for (final y in [48, 56]) {
      next['cards'].add(<String, dynamic>{
        ...pick,
        'y': (261 + y * 90 / 8).round(),
        'face': 3
      });
    }
    final after = e.evaluate(next);
    expect(after['outOfSync'], isNot(true));
    expect(after['steps'], 1);
    e.cloudMaps = null;
    expect(e.evaluate(next)['cloudMap']['kind'], 'daily');
    e.close();
    final restored = engine(cloud: false).evaluate(next);
    expect(restored['cloudMap']['kind'], 'daily');
    expect(restored['steps'], 1);
    expect(cache.parent.listSync().where((f) => f.path.contains('manual-v1-')),
        isEmpty);
  }, skip: !native);
}
