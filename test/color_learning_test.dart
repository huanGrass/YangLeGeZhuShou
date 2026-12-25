import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tile_snapshot/patterns.dart';
import 'package:tile_snapshot/policy_runtime.dart';
import 'package:tile_snapshot/round.dart';
import 'package:tile_snapshot/session.dart' show Play;

// A low-contrast two-tone symbol. Change the interior while keeping its
// colours and footprint to test a distinct, legitimately small design.
Uint8List symbol(int radius, {int shift = 0, bool horizontal = false}) =>
    Uint8List.fromList([
      for (int y = -8; y < 8; y++)
        for (int x = -8; x < 8; x++)
          ...(x < -radius ||
                  x >= radius ||
                  y < shift - radius ||
                  y >= shift + radius
              ? [245, 255, 205]
              : (horizontal ? y - shift : x) < 0
                  ? [164, 162, 145]
                  : [234, 225, 251])
    ]);

Board scan(List<Uint8List> patterns, {bool marked = true}) => Board({
      'w': 900,
      'h': 1800,
      'trayY': 1315,
      'pitch': 90,
      'error': '',
      'hand': <int>[],
      'patterns': patterns
          .expand((t) => t)
          .map((n) => n.toRadixString(16).padLeft(2, '0'))
          .join(),
      'cards': [
        for (int i = 0; i < patterns.length; i++)
          [180 + i * 135, 450, 90, i + 1, 0]
      ],
      'observed': [
        for (int i = 0; i < patterns.length; i++)
          {
            'x': 180 + i * 135,
            'y': 450,
            'face': i + 1,
            'parents': <int>[],
            'marked': marked && i == 0,
            'blind': false,
            'reserve': false
          }
      ]
    });

void main() {
  final full = symbol(6);
  final small = symbol(4, shift: 1);
  final other = symbol(4, horizontal: true);
  final skip = Platform.environment['TILE_LIBRARY'] == null
      ? 'Provide the compiled native library in TILE_LIBRARY.'
      : false;

  test('only an unsupported rotating face needs extra settling', () {
    final b = scan([small]);
    expect(b.needsColorSettle(null), isTrue);
    b.observed.add({
      'face': 1,
      'marked': false,
      'parents': [0]
    });
    expect(b.needsColorSettle(null), isTrue);
    b.hand.add(1);
    expect(b.needsColorSettle(null), isFalse);
    expect(scan([small], marked: false).needsColorSettle(null), isFalse);
  });

  test('a full-size copy later in the first scan vetoes a shrinking panel', () {
    final play = Play(PolicyRuntime({}, null));
    expect(() => play.mapFaces(scan([small, full])), throwsA('motion'));
    expect(play.bank, isEmpty);
    expect(play.mapFaces(scan([small, full], marked: false)).$1, [0, 1, 2]);
    expect(play.mapFaces(scan([other, full])).$1, [0, 1, 2]);
  });

  test('a changing frame cannot spend the final slot or touch a checkpoint',
      () {
    final sources = {
      for (final f in Directory('policy').listSync().whereType<File>())
        f.uri.pathSegments.last: f.readAsStringSync()
    };
    final engine = PolicyRuntime(sources, null);
    addTearDown(engine.close);
    final plain = Uint8List.fromList([
      for (int i = 0; i < patternSide * patternSide; i++) ...[250, 53, 32]
    ]);
    final bank = Uint8List.fromList([
      ...plain,
      for (int i = 0; i < 13; i++) ...List.filled(patternBytes, 8 + 8 * i),
      ...full
    ]);
    final saved = jsonEncode({'version': 1, 'pixels': base64Encode(bank)});
    engine.save('patterns-v1.json', saved);
    final play = Play(engine);
    final first = scan([full, plain]);
    expect(first.needsColorSettle(play.bank), isFalse);
    play.analyze(first, {});
    final checkpoint = engine.read('round-v1.json');
    final previous = play.previous;
    final mid = scan([small, plain]);
    expect(mid.needsColorSettle(play.bank), isTrue);
    expect(() => play.analyze(mid, {}), throwsA('motion'));
    expect(() => play.analyze(mid, {'resume': true}), throwsA('motion'));
    expect(play.previous, same(previous));
    expect(play.bank, orderedEquals(bank));
    expect(engine.read('round-v1.json'), checkpoint);
    expect(engine.read('patterns-v1.json'), saved);
    expect(play.mapFaces(first).$1, [0, 15, 1]);
    // A different small design can still occupy the last slot on a new deal.
    final next = scan([other, plain]);
    expect(next.needsColorSettle(play.bank), isTrue);
    expect(play.analyze(next, {'newRound': true})['patterns'], 16);
    expect(Play(engine).bank, orderedEquals([...bank, ...other]));
    expect(next.needsColorSettle(play.bank), isFalse);
  }, skip: skip);

  test('existing small duplicates retain their original bytes and IDs', () {
    final engine = PolicyRuntime({}, null);
    final bank = [...full, ...small];
    final saved = jsonEncode({'version': 1, 'pixels': base64Encode(bank)});
    engine.save('patterns-v1.json', saved);
    final play = Play(engine);
    expect(play.bank, orderedEquals(bank));
    expect(play.mapFaces(scan([small])).$1, [0, 2]);
    expect(engine.read('patterns-v1.json'), saved);
  }, skip: skip);
}
