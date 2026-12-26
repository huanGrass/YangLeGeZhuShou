import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tile_snapshot/patterns.dart' show legacyLightning;
import 'package:tile_snapshot/policy_runtime.dart';
import 'package:tile_snapshot/round.dart';
import 'package:tile_snapshot/session.dart';

typedef Json = Map<String, dynamic>;

Json tile(int face, int x, int y, {bool reserve = false}) => {
      'x': x,
      'y': y,
      'face': face,
      'parents': <int>[],
      'reserve': reserve,
      'blind': false,
      'marked': false,
    };

final samples = [
  for (int i = 0; i < 16; i++)
    [
      for (int j = 0; j < 256; j++) ...[
        25 + 60 * (i % 4),
        25 + 60 * (i ~/ 4),
        80
      ]
    ]
];

final surface = [
  for (int i = 0; i < 12; i++)
    tile(i + 1, 135 + 135 * (i % 5), 360 + 135 * (i ~/ 5))
];

Board frame(
  List<Json> cards,
  List<int> tray, {
  List<int> reserve = const [],
  int move = 1,
  List<List<int>>? icons,
}) {
  final observed = [
    ...cards,
    for (final (i, f) in reserve.indexed)
      tile(f, 330 + 110 * i, 1210, reserve: true)
  ];
  return Board({
    'w': 900,
    'h': 1680,
    'trayY': 1315,
    'pitch': 90,
    'error': '',
    'hand': tray,
    'buttons': [move, 1, 1],
    'observed': observed,
    'patterns': (icons ?? samples)
        .expand((p) => p)
        .map((v) => v.toRadixString(16).padLeft(2, '0'))
        .join(),
    'cards': [
      for (final c in observed)
        if ((c['parents'] as List).isEmpty) [c['x'], c['y'], 90, c['face'], 0]
    ]
  });
}

void main() {
  final sources = {
    for (final f in Directory('policy').listSync().whereType<File>())
      f.uri.pathSegments.last: f.readAsStringSync()
  };
  late PolicyRuntime runtime;
  PolicyRuntime createRuntime() {
    final engine = PolicyRuntime(sources, null);
    addTearDown(engine.close);
    return engine;
  }

  setUp(() {
    runtime = createRuntime();
  });
  final bolt = Uint8List.fromList([
    for (final (l, r) in const [
      (0, 0),
      (8, 10),
      (7, 10),
      (6, 10),
      (5, 9),
      (5, 9),
      (4, 12),
      (3, 12),
      (3, 12),
      (4, 12),
      (6, 11),
      (6, 10),
      (6, 9),
      (6, 9),
      (6, 8),
      (0, 0)
    ])
      for (int x = 0; x < 16; x++)
        ...(x >= l && x < r ? [254, 234, 49] : [245, 255, 205])
  ]);
  test('only a tapered yellow bolt qualifies for legacy cleanup', () {
    expect(legacyLightning(bolt), isTrue);
    for (final width in [3, 5, 9, 11]) {
      expect(
          legacyLightning(Uint8List.fromList([
            for (int i = 0; i < 256; i++)
              ...((i % 16 - 8).abs() <= width ~/ 2
                  ? [254, 234, 49]
                  : [245, 255, 205])
          ])),
          isFalse);
    }
  });
  test('disconnected yellow stripes and multicolored icons are not bolts', () {
    final stripes = Uint8List.fromList(bolt);
    final painted = Uint8List.fromList(bolt);
    for (int y = 2; y < 14; y++) {
      for (int x = 3; x <= 12; x++) {
        final i = 48 * y + 3 * x;
        if (![2, 5, 7, 8, 10, 13].contains(y)) {
          stripes.setRange(i, i + 3, [245, 255, 205]);
        }
        if (x == 3 || x == 12) painted.setRange(i, i + 3, [63, 90, 214]);
      }
    }
    expect(legacyLightning(stripes), false);
    expect(legacyLightning(painted), false);
  });

  group('reward and revival', () {
    test('leave suspect cached samples alone while there is free space', () {
      final saved = [...samples.take(8), bolt];
      runtime.save(
          'patterns-v1.json',
          jsonEncode({
            'version': 1,
            'pixels': base64Encode(saved.expand((p) => p).toList())
          }));
      final play = Play(runtime);
      expect(play.bank, orderedEquals(saved.expand((p) => p)));
      play.analyze(frame(surface, [1]), {});
      expect(
          play.bank,
          orderedEquals(
              [...saved, ...samples.skip(8).take(4)].expand((p) => p)));
    });
    test('a confirmed ordinary icon keeps its ID when covered or absent', () {
      final saved = [...samples]..[1] = bolt;
      runtime.save(
          'patterns-v1.json',
          jsonEncode({
            'version': 1,
            'pixels': base64Encode(saved.expand((p) => p).toList())
          }));
      final play = Play(runtime);
      final r = play.analyze(frame(surface, [1], icons: saved), {});
      expect(r['outOfSync'], isNot(true));
      expect(play.previous!['cards'][1]['face'], 2);
      final hidden = frame([
        surface.first,
        {
          ...surface[1],
          'parents': [0]
        }
      ], [
        1
      ], icons: saved);
      expect(play.mapFaces(hidden).$1[2], 2);
      expect(
          () => play.mapFaces(frame([surface[1]], [1])), throwsA('patterns'));
      runtime.close();
      final restarted = Play(runtime);
      expect(restarted.mapFaces(hidden).$1[2], 2);
      expect(() => restarted.mapFaces(frame([surface[1]], [1])),
          throwsA('patterns'));
    });
    test('learning, clearing and relearning an ordinary lookalike', () {
      final icons = [...samples]..[1] = bolt;
      final play = Play(runtime);
      play.analyze(frame(surface, [1], icons: icons), {});
      final saved = jsonDecode(runtime.read('patterns-v1.json'));
      expect(saved['confirmedOrdinary'], [2]);
      play.reset(clearPatterns: true);
      expect(runtime.exists('patterns-v1.json'), false);
      play.analyze(frame(surface, [1]), {});
      final clean = jsonDecode(runtime.read('patterns-v1.json'));
      expect(clean['confirmedOrdinary'], isNull);
    });
    test('a rejected frame cannot permanently confirm an old lightning', () {
      final icons = [...samples]..[1] = bolt;
      final original = jsonEncode({
        'version': 1,
        'pixels': base64Encode(icons.expand((p) => p).toList())
      });
      runtime.save('patterns-v1.json', original);
      final play = Play(runtime);
      play.analyze(frame(surface.skip(2).toList(), []), {});
      final r = play.analyze(frame(surface, [1, 2, 3], icons: icons), {});
      expect(r['outOfSync'], true);
      expect(runtime.read('patterns-v1.json'), original);
      expect(play.mapFaces(frame([surface[1]], [1])).$1[2], 2);
    });
    for (final slot in [5, 15]) {
      test('repair old lightning slot $slot without moving other identities',
          () {
        final saved = [...samples]..[slot] = bolt;
        final text = jsonEncode({
          'version': 1,
          'pixels': base64Encode(saved.expand((e) => e).toList())
        });
        runtime.save('patterns-v1.json', text);
        final play = Play(runtime);
        expect(runtime.read('patterns-v1.json'), text);
        final board = frame([
          ...surface,
          for (int i = 13; i <= 16; i++) tile(i, 120 + (i - 13) * 130, 850),
          {
            ...tile(17, 150, 405),
            'parents': [0]
          },
        ], [
          1
        ], icons: [
          ...samples,
          bolt
        ]);
        final result = play.analyze(board, {});
        expect(result['patterns'], 16);
        expect(play.previous!['cards'].last['face'], 17);
        expect(play.bank, orderedEquals(samples.expand((p) => p)));
        expect(Play(runtime).bank, orderedEquals(play.bank));
      });
    }

    Json side(int dx) => {
          ...tile(7, 690 + dx, 950),
          'blind': true,
          'stack': {
            'remaining': dx == 0 ? 6 : 5,
            'bolts': [],
            'path': [
              for (int i = 0; i < (dx == 0 ? 6 : 5); i++) [i, 0]
            ]
          }
        };
    Board step(int n) =>
        frame([...surface.skip(n), side(0)], [for (int i = 1; i <= n; i++) i]);
    Board revived(int dx, {int move = 1}) =>
        frame([...surface.skip(6), side(dx)], [4, 5, 6, 7],
            reserve: [1, 2, 3], move: move);

    for (final move in [-1, 0, 1]) {
      test('exact move-out after restart preserves first revival, move=$move',
          () {
        final play = Play(runtime);
        for (int n = 0; n <= 6; n++) {
          play.analyze(step(n), {});
        }
        runtime.close();
        final after = frame([...surface.skip(6), side(0)], [4, 5, 6],
            reserve: [1, 2, 3], move: move);
        final r = Play(runtime).analyze(after, {});
        expect(r['verifiedSteps'], 6);
        expect(r['usedItem'], 'move_out');
        expect(r['inventory']['revive'], true);
        expect(r['inventory']['move_out'], false);
        runtime.close();
        final again = Play(runtime).analyze(after, {});
        expect(again['inventory']['revive'], true);
        expect(again['inventory']['move_out'], false);
      });
    }
    for (final restart in [false, true]) {
      test(
          'delayed move-out dimming does not block a blind pick, restart=$restart',
          () {
        var play = Play(runtime);
        for (int n = 0; n <= 6; n++) {
          play.analyze(step(n), {});
        }
        final moved =
            frame([...surface.skip(6), side(0)], [4, 5, 6], reserve: [1, 2, 3]);
        expect(play.analyze(moved, {})['usedItem'], 'move_out');
        if (restart) {
          runtime.close();
          play = Play(runtime);
          expect(play.analyze(moved, {})['verifiedSteps'], 6);
        }
        final next = play.analyze(revived(11, move: 0), {});
        expect(next['outOfSync'], isNot(true));
        expect(next['verifiedSteps'], 7);
        expect(next['usedItem'], isNull);
        expect(next['inventory']['move_out'], false);
        expect(next['inventory']['revive'], true);
        runtime.close();
        expect(Play(runtime).analyze(revived(11, move: 0), {})['verifiedSteps'],
            7);
      });
    }
    test(
        'resuming after a missed revival with an emptied reserve protects slot seven',
        () {
      final play = Play(runtime);
      for (int n = 0; n <= 6; n++) {
        play.analyze(
            frame([...surface.skip(n), tile(1, 135, 900), tile(1, 270, 900)],
                [for (int i = 1; i <= n; i++) i]),
            {});
      }
      // Pick 7, revive, clear all three 1s, then take 2 and 3 from reserve.
      final late = frame(surface.skip(7).toList(), [4, 5, 6, 7, 2, 3]);
      expect(play.analyze(late, {})['outOfSync'], true);
      final result = play.analyze(late, {'resume': true});
      expect(result['inventory']['revive'], true);
      expect(result['index'], isNull);
      expect(result['scoreMode'], isNot('revive'));
      final full = frame(surface.skip(8).toList(), [4, 5, 6, 7, 2, 3, 8]);
      final next = play.analyze(full, {});
      expect(next['verifiedSteps'], 7);
      expect(next['item'], isNot('revive'));
      final corrected = play.analyze(full, {
        'items': {'revive': true}
      });
      expect(corrected['item'], 'revive');
    });
    test('resuming with a single new pick still allows the first revival', () {
      final play = Play(runtime);
      for (int i = 0; i <= 5; i++) {
        play.analyze(step(i), {});
      }
      play.analyze(step(6), {'resume': true});
      expect(play.analyze(step(7), {})['item'], 'revive');
    });
    for (final full in [false, true]) {
      test('one transfer cannot spend both items, full=$full', () {
        final play = Play(runtime);
        for (int n = 0; n <= (full ? 7 : 6); n++) {
          play.analyze(step(n), {});
        }
        Board after(int move) =>
            frame([...surface.skip(7), side(0)], [4, 5, 6, 7],
                reserve: [1, 2, 3], move: move);
        final prior = runtime.read('round-v1.json');
        final conflict = play.analyze(after(0), {});
        expect(conflict['outOfSync'], true);
        expect(conflict['inventory']['revive'], true);
        expect(conflict['inventory']['move_out'], true);
        expect(runtime.read('round-v1.json'), prior);
        final next = play.analyze(after(1), {});
        expect(next['usedItem'], 'revive');
        expect(next['inventory']['revive'], false);
        expect(next['inventory']['move_out'], true);
      });
    }
    test('one blind pick before move-out is not a revival', () {
      final play = Play(runtime);
      play.analyze(step(5), {});
      final after = frame([...surface.skip(5), side(11)], [4, 5, 7],
          reserve: [1, 2, 3], move: 0);
      final r = play.analyze(after, {});
      expect(r['outOfSync'], isNot(true));
      expect(r['verifiedSteps'], 1);
      expect(r['usedItem'], 'move_out');
      expect(r['inventory']['revive'], true);
    });

    for (final restart in [false, true]) {
      test(
          'same-face blind slide and revival without a full-tray frame, restart=$restart',
          () {
        var play = Play(runtime);
        for (int n = 0; n <= 6; n++) {
          expect(play.analyze(step(n), {})['verifiedSteps'], n);
        }
        if (restart) {
          runtime.close();
          play = Play(runtime);
        }
        final next = play.analyze(revived(11), {});
        expect(next['outOfSync'], isNot(true));
        expect(next['verifiedSteps'], 7);
        expect(next['usedItem'], 'revive');
        expect(next['inventory']['revive'], false);
        expect(next['inventory']['move_out'], true);
        final again = play.analyze(revived(11), {});
        expect(again['verifiedSteps'], 7);
        expect(again['usedItem'], isNull);
        runtime.close();
        final restored = Play(runtime).analyze(revived(11), {});
        expect(restored['verifiedSteps'], 7);
        expect(restored['inventory']['revive'], false);
      });
    }
    test('wrong slide or reserve cannot confirm the seventh pick', () {
      final play = Play(runtime);
      play.analyze(step(6), {});
      for (final bad in [
        revived(-11),
        revived(0),
        revived(11, move: 0),
        frame([...surface.skip(6), side(11)], [4, 5, 6, 7], reserve: [2, 3, 8])
      ]) {
        final r = play.analyze(bad, {});
        expect(r['outOfSync'], true);
        expect(r['inventory']['revive'], true);
        expect(r['verifiedSteps'], 0);
      }
    });

    final remaining = surface.skip(7).toList();
    Board late(int load, {int move = 1}) =>
        frame(remaining, [4, 5, 6, 7, 13, 14, 15].take(load).toList(),
            reserve: [2, 3], move: move);
    test(
        'resume after a full tray clears without a transfer preserves inventory',
        () {
      final play = Play(runtime);
      play.analyze(frame(remaining, [1, 2, 3, 4, 5, 6, 7]), {});
      final r = play.analyze(frame(remaining, []), {'resume': true});
      expect(r['inventory']['revive'], true);
    });
    test('resume with an exact 7 to 4 transfer confirms a revival', () {
      final play = Play(runtime);
      play.analyze(frame(remaining, [1, 2, 3, 4, 5, 6, 7]), {});
      final r = play.analyze(
          frame(remaining, [4, 5, 6, 7], reserve: [1, 2, 3], move: -1),
          {'resume': true});
      expect(r['inventory']['revive'], false);
    });
    test('late join resolves an unreadable move-out button when it turns gray',
        () {
      final play = Play(runtime);
      play.analyze(late(6, move: -1), {});
      final r = play.analyze(late(6, move: 0), {});
      expect(r['inventory']['move_out'], false);
      expect(r['item'], isNot('move_out'));
      expect(r['inventory']['revive'], true);
      expect(r['index'], isNull);
    });
    for (final resume in [false, true]) {
      test(
          'two remaining reserve cards prove revival on late join, resume=$resume',
          () {
        final play = Play(runtime);
        if (resume) {
          play.analyze(frame(remaining, [1, 2, 3, 4, 5, 6, 7]), {});
          expect(play.analyze(late(5), {})['outOfSync'], true);
        }
        final r = play.analyze(late(6), {'resume': resume});
        expect(r['inventory']['revive'], false);
        expect(r['inventory']['move_out'], true);
        expect(r['item'], 'move_out');
        expect(r['scoreMode'], isNot('revive'));
        final full = play.analyze(late(7), {'resume': true});
        expect(full['item'], isNot('revive'));
      });
    }
    test('an unreadable button cannot fund slot seven or overwrite inventory',
        () {
      final play = Play(runtime);
      final r = play.analyze(late(6, move: -1), {});
      expect(r['inventory']['revive'], true);
      expect(r['item'], 'move_out');
      expect(r['index'], isNull);
      expect(play.analyze(late(6), {})['inventory']['revive'], false);
    });
    test('late join never substitutes a dimmed tool for an uncertain revival',
        () {
      final play = Play(runtime);
      Board six(int move, int shuffle) =>
          frame(remaining, [1, 2, 3, 4, 5, 6], move: move)
            ..buttons[2] = shuffle;
      final disabled = play.analyze(six(0, 0), {});
      expect(disabled['item'], isNull);
      expect(disabled['index'], isNull);
      expect(disabled['inventory']['move_out'], true);
      expect(disabled['inventory']['shuffle'], true);
      expect(disabled['inventory']['revive'], true);
      final uncertain = play.analyze(six(-1, -1), {});
      expect(uncertain['item'], isNull);
      final lit = play.analyze(six(1, 0), {});
      expect(lit['item'], 'move_out');
      expect(lit['usedItem'], isNull);
    });
    test('join without history protects slot seven but permits a triple', () {
      final play = Play(runtime);
      final six = frame(remaining, [1, 2, 3, 4, 5, 6]);
      final late = play.analyze(six, {});
      expect(late['inventory']['revive'], true);
      expect(late['item'], 'move_out');
      expect(late['index'], isNull);
      final full = frame(remaining, [1, 2, 3, 4, 5, 6, 7]);
      expect(Play(createRuntime()).analyze(full, {})['item'], isNot('revive'));
      final pair = frame(remaining, [1, 2, 3, 4, 8, 8]);
      final triple = Play(createRuntime()).analyze(pair, {});
      expect(triple['index'], 0);
      expect((triple['scores'] as List).skip(1).whereType<num>(), isEmpty);
    });
    test('valid checkpoint still allows a first revival with a full tray', () {
      final play = Play(runtime);
      for (int n = 0; n <= 6; n++) {
        play.analyze(step(n), {});
      }
      runtime.close();
      final restored = Play(runtime);
      expect(restored.analyze(step(6), {})['verifiedSteps'], 6);
      final full = restored.analyze(step(7), {});
      expect(full['item'], 'revive');
      final next = restored.analyze(
          frame([...remaining, side(0)], [4, 5, 6, 7], reserve: [1, 2, 3]), {});
      expect(next['usedItem'], 'revive');
      expect(next['inventory']['revive'], false);
    });
    test('manual correction lasts until a real transfer or a new round', () {
      final play = Play(runtime);
      play.analyze(late(6), {});
      play.analyze(late(6), {
        'items': {'revive': true}
      });
      expect(play.analyze(late(6), {})['inventory']['revive'], true);
      expect(play.analyze(late(6), {'newRound': true})['inventory']['revive'],
          false);
    });
    test('move-out leaves revival available', () {
      final play = Play(runtime);
      play.analyze(frame(remaining, [1, 2, 3, 4, 5, 6]), {});
      final after = frame(remaining, [4, 5, 6], reserve: [1, 2, 3], move: 0);
      final r = play.analyze(after, {});
      expect(r['usedItem'], 'move_out');
      expect(r['inventory']['revive'], true);
      expect(r['inventory']['move_out'], false);
      expect(Play(runtime).analyze(after, {})['inventory']['revive'], true);
    });
    for (final restart in [false, true]) {
      test('revival over a previous move-out, restart=$restart', () {
        var play = Play(runtime);
        for (int i = 0; i <= 6; i++) {
          play.analyze(step(i), {});
        }
        for (int i = 6; i <= 10; i++) {
          final r = play.analyze(
              frame([...surface.skip(i), side(0)],
                  [for (int j = 4; j <= i; j++) j],
                  reserve: [1, 2, 3], move: 0),
              {});
          expect(r['verifiedSteps'], i);
          expect(r['inventory']['revive'], true);
          expect(r['inventory']['move_out'], false);
          if (i == 10) expect(r['item'], 'revive');
        }
        if (restart) {
          runtime.close();
          play = Play(runtime);
        }
        final after = frame([...surface.skip(10), side(0)], [7, 8, 9, 10],
            reserve: [4, 5, 6], move: 0);
        final revived = play.analyze(after, {});
        expect(revived['verifiedSteps'], 10);
        expect(revived['usedItem'], 'revive');
        expect(revived['inventory']['revive'], false);
        expect(revived['inventory']['move_out'], false);
        runtime.close();
        final again = Play(runtime).analyze(after, {});
        expect(again['verifiedSteps'], 10);
        expect(again['inventory']['revive'], false);
        expect(again['inventory']['move_out'], false);
      });
    }
    test('resuming the same board after a known move-out keeps first revival',
        () {
      final play = Play(runtime);
      for (int n = 0; n <= 6; n++) {
        play.analyze(step(n), {});
      }
      final after = frame([...surface.skip(6), side(0)], [4, 5, 6],
          reserve: [1, 2, 3], move: 0);
      expect(play.analyze(after, {})['usedItem'], 'move_out');
      play.analyze(after, {'resume': true});
      for (int i = 7; i <= 10; i++) {
        final r = play.analyze(
            frame(
                [...surface.skip(i), side(0)], [for (int j = 4; j <= i; j++) j],
                reserve: [1, 2, 3], move: 0),
            {});
        expect(r['verifiedSteps'], i);
        if (i == 10) expect(r['item'], 'revive');
      }
    });

    for (final blind in [false, true]) {
      test('restart after a seventh pick covers the move-out row, blind=$blind',
          () {
        final play = Play(runtime);
        for (int n = 0; n <= 6; n++) {
          play.analyze(step(n), {});
        }
        for (int n = 6; n <= 9; n++) {
          final r = play.analyze(
              frame([...surface.skip(n), side(0)],
                  [for (int i = 4; i <= n; i++) i],
                  reserve: [1, 2, 3], move: 0),
              {});
          expect(r['verifiedSteps'], n);
        }
        final row = blind ? [7, 7, 8, 9] : [7, 8, 9, 10];
        final board = [...surface.skip(blind ? 9 : 10), side(blind ? 11 : 0)];
        final log = runtime.read('round-v1.json');
        for (final bad in [
          [...board, surface.first],
          board.sublist(1),
          if (blind) [...surface.skip(9), side(-11)],
        ]) {
          runtime.close();
          final mismatch = Play(runtime)
              .analyze(frame(bad, row, reserve: [4, 5, 6], move: 0), {});
          expect(mismatch['restoredItems'], isNull);
          expect(runtime.read('round-v1.json'), log);
        }
        runtime.close();
        final after = frame(board, row, reserve: [4, 5, 6], move: 0);
        final result = Play(runtime).analyze(after, {});
        expect(result['verifiedSteps'], 10);
        expect(result['usedItem'], 'revive');
        expect(result['inventory']['revive'], false);
        expect(result['inventory']['move_out'], false);
        runtime.close();
        final again = Play(runtime).analyze(after, {});
        expect(again['verifiedSteps'], 10);
        expect(again['inventory']['revive'], false);
      });
    }
  }, skip: Platform.environment['TILE_LIBRARY'] == null);
}
