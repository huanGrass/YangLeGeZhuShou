import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tile_snapshot/bindings.dart' show matchPatterns;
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

Board scan(List<Uint8List> patterns,
        {bool marked = true, List<int> centered = const [], int client = 0}) =>
    Board({
      'w': 900,
      'h': 1800,
      'trayY': 1315,
      'pitch': 90,
      'error': '',
      'hand': <int>[],
      'centered': centered,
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
    }, client: client);

void main() {
  final full = symbol(6);
  final small = symbol(4, shift: 1);
  final other = symbol(4, horizontal: true);
  final skip = Platform.environment['TILE_LIBRARY'] == null
      ? 'Provide the compiled native library in TILE_LIBRARY.'
      : false;

  PolicyRuntime runtime() {
    final engine = PolicyRuntime({
      for (final f in Directory('policy').listSync().whereType<File>())
        f.uri.pathSegments.last: f.readAsStringSync()
    }, null);
    addTearDown(engine.close);
    return engine;
  }

  const file = 'patterns-v1.json';
  // A large solid icon and the same art on a panel with wider margins.
  // The fractional edge cells model the 16x16 area samples.
  Uint8List panel(double radius, {int tint = 0}) {
    final bytes = BytesBuilder();
    for (int y = -8; y < 8; y++) {
      for (int x = -8; x < 8; x++) {
        double coverage(int i) =>
            (radius + .5 - (i + .5).abs()).clamp(0.0, 1.0);
        final weight = coverage(x) * coverage(y);
        for (final (paper, ink) in [(245, 8), (255, 20 + tint), (205, 212)]) {
          bytes.addByte((paper + weight * (ink - paper)).round());
        }
      }
    }
    return bytes.takeBytes();
  }

  final large = panel(7), inset = panel(6.58);
  test('only a unique scale fit resolves one uncertain complete sample', () {
    final ref = panel(4), sample = panel(3.72);
    final play = Play(runtime())..bank = ref;
    expect(matchPatterns(ref, sample), isNull);
    expect(scaledPatternPair(ref, sample), isTrue);
    final frame = scan([full, sample], marked: false)..hand.add(2);
    final (ids, proposal) = play.mapFaces(frame);
    expect(ids, [0, 2, 1]);
    expect(proposal, orderedEquals([...ref, ...full]));

    final occupied = scan([ref, sample], marked: false);
    expect(() => play.mapFaces(occupied), throwsA('patterns'));
    expect(occupied.patternConflict?.cause, 'collision');
    final partial = scan([full, sample], marked: false);
    partial.observed.last['parents'] = [0];
    expect(() => play.mapFaces(partial), throwsA('patterns'));
    play.bank = Uint8List.fromList([...ref, ...ref]);
    expect(() => play.mapFaces(frame), throwsA('patterns'));
    expect(frame.patternConflict?.cause, 'ambiguous');
  }, skip: skip);

  test('a slightly smaller panel has a unique visual match in either direction',
      () {
    expect(scaledPatternPair(large, inset), isTrue);
    expect(scaledPatternPair(inset, large), isTrue);
    expect(scaledPatternPair(large, panel(6.58, tint: 16)), isFalse);
    for (final pair in [(large, inset), (inset, large)]) {
      final play = Play(runtime())..bank = pair.$1;
      final (ids, proposed) = play.mapFaces(scan([pair.$2]));
      expect(ids, [0, 1]);
      expect(proposed, same(play.bank));
    }
  }, skip: skip);

  test('a rotating panel and its normal copy learn one full-size sample', () {
    final play = Play(runtime());
    final frame = scan([inset, large]);
    final (ids, proposal) = play.mapFaces(frame);
    expect(ids, [0, 1, 1]);
    expect(proposal, orderedEquals(large));
    play.bank = proposal;
    expect(play.mapFaces(frame).$1, ids);
    expect(() => Play(runtime()).mapFaces(scan([inset, large, large])),
        throwsA('patterns'));
  }, skip: skip);

  test('ordinary sizes keep distinct IDs in the tray and on the board', () {
    final play = Play(runtime())..bank = large;
    for (final (frame, expected) in [
      (scan([inset], marked: false)..hand.add(1), [0, 2]),
      (scan([inset, large], marked: false), [0, 2, 1]),
      (scan([large, inset], marked: false), [0, 1, 2]),
    ]) {
      final (ids, proposed) = play.mapFaces(frame);
      expect(ids, expected);
      expect(proposed, orderedEquals([...large, ...inset]));
    }
  }, skip: skip);

  test('ordinary scale recovery only runs when the gallery would overflow', () {
    final play = Play(runtime());
    final bank = Uint8List.fromList([
      ...large,
      for (int i = 0; i < 15; i++) ...List.filled(patternBytes, 10 + 6 * i)
    ]);
    play.bank = bank;
    final (ids, proposed) = play.mapFaces(scan([inset], marked: false));
    expect(ids, [0, 1]);
    expect(proposed, same(bank));
    expect(() => play.mapFaces(scan([inset, large], marked: false)),
        throwsA('patterns'));
    expect(play.bank, same(bank));
  }, skip: skip);

  test('reclaim a non-tail scale duplicate only on a fresh deal without saves',
      () {
    final engine = runtime();
    final bank = Uint8List.fromList([
      ...large,
      ...inset,
      for (int i = 0; i < 14; i++) ...List.filled(patternBytes, 10 + 6 * i)
    ]);
    final play = Play(engine)..bank = bank;
    final replacement = Uint8List.fromList(List.filled(patternBytes, 199));
    final b = scan([large, replacement], marked: false);
    engine.save('round-v1.json', '{}');
    expect(() => play.mapFaces(b), throwsA('patterns'));
    engine.forget('round-v1.json');
    final (ids, proposal) = play.mapFaces(b);
    expect(ids, [0, 1, 2]);
    expect(
        proposal,
        orderedEquals(
            [...large, ...replacement, ...bank.skip(2 * patternBytes)]));
    expect(play.bank, same(bank));
    // Do not evict either size after both were verified on ordinary tiles.
    engine.save(
        file,
        jsonEncode({
          'version': 1,
          'pixels': base64Encode(bank),
          'centered': [1, 2]
        }));
    expect(() => Play(engine).mapFaces(b), throwsA('patterns'));
  }, skip: skip);

  final plain = Uint8List.fromList([
    for (int i = 0; i < patternSide * patternSide; i++) ...[250, 53, 32]
  ]);

  group('panel residue at a verified tray insertion', () {
    final dirty = panel(4.6), clean = panel(5);
    for (var y = 1; y < 3; y++) {
      for (var x = 1; x < 15; x++) {
        dirty.setAll(3 * (16 * y + x), [221, 245, 255]);
      }
    }
    final anchors = [
      plain,
      Uint8List.fromList(List.filled(patternBytes, 50)),
      Uint8List.fromList(List.filled(patternBytes, 135)),
    ];
    Board board(Uint8List icon,
        {bool taken = false, int shift = -45, int client = 0}) {
      final b = scan([icon, ...anchors], marked: false, client: client)
        ..hand.add(3);
      if (taken) {
        b.observed.first['face'] = 2;
        b.observed.first['y'] += shift;
        b.hand.add(1);
      }
      return b;
    }

    test('confirm one pick, keep the original gallery and count it once', () {
      final bank =
          Uint8List.fromList([...dirty, ...anchors.expand((p) => p), ...clean]);
      final play = Play(runtime())..bank = bank;
      final next = board(clean, taken: true);
      expect(play.mapFaces(next).$1, [0, 5, 2, 3, 4]);
      expect(play.analyze(board(dirty), {})['steps'], 0);
      for (var i = 0; i < 2; i++) {
        expect(play.analyze(next, {})['steps'], 1);
        expect(play.previous!['tray'], [3, 1]);
        expect(play.previous!['undoFace'], 1);
        expect(play.bank, same(bank));
      }
      expect(play.mapFaces(next).$1, [0, 5, 2, 3, 4]);
      play.analyze(board(clean, taken: true, client: 9), {});
      expect(play.previous!['tray'], [3, 5]);
      final another = board(clean, taken: true)
        ..observed.removeAt(1)
        ..hand.add(2);
      expect(play.analyze(another, {})['steps'], 2);
      expect(play.previous!['tray'], [3, 1, 2]);
      play.reset();
      play.analyze(next, {});
      expect(play.previous!['tray'], [3, 5]);
    }, skip: skip);

    test('do not reorder existing tray tiles to make a panel fit', () {
      final play = Play(runtime());
      play.analyze(board(dirty)..hand.add(4), {});
      final next = board(clean, taken: true)..hand.insert(0, 4);
      expect(play.analyze(next, {})['outOfSync'], isTrue);
      expect(play.previous!['tray'], [3, 4]);
      expect(play.verifiedSteps, 0);
    }, skip: skip);

    test(
        'leave mismatched artwork, ordinary sizes and unrelated reveals pending',
        () {
      for (final (source, target, shift) in [
        (dirty, panel(5, tint: 60), -45),
        (panel(4.6), clean, -45),
        (dirty, clean, 180),
      ]) {
        final play = Play(runtime());
        play.analyze(board(source), {});
        final saved = play.bank;
        final next = board(target, taken: true, shift: shift);
        expect(play.analyze(next, {})['outOfSync'], isTrue);
        expect(play.bank, same(saved));
        expect(play.previous!['tray'], [3]);
      }
    }, skip: skip);

    test('preserve enclosed pale blue ink and require empty margins', () {
      final interior = Uint8List.fromList(dirty);
      for (var i = 0; i < 12; i++) {
        interior.setAll(3 * (16 * (6 + i ~/ 4) + 6 + i % 4), [221, 245, 255]);
      }
      final normalized = cleanPanelMargin(interior)!;
      expect(normalized.sublist(6 * 16 * 3, 9 * 16 * 3),
          interior.sublist(6 * 16 * 3, 9 * 16 * 3));
      expect(cleanPanelMargin(normalized), isNull);
      expect(panelCopy(dirty, cleanPanelMargin(dirty)!, dirty), isFalse);
    });
  });

  for (final shift in [-1, 1]) {
    test('correct a saved shift of $shift in place only after verification',
        () {
      final engine = runtime();
      final old = symbol(6, shift: shift);
      final saved = jsonEncode({
        'version': 1,
        'pixels': base64Encode([...plain, ...old])
      });
      engine.save(file, saved);
      final play = Play(engine);
      final measured = scan([full, plain], marked: false, centered: [1, 2]);
      expect(play.mapFaces(measured).$1, [0, 2, 1]);
      expect(engine.read(file), saved);
      // An unverified crop cannot teach the gallery even on a valid board.
      play.analyze(scan([full, plain], marked: false), {});
      expect(engine.read(file), saved);
      final rejected = scan([full, full], marked: false, centered: [1, 2]);
      expect(() => play.analyze(rejected, {}), throwsA('patterns'));
      expect(engine.read(file), saved);
      expect(play.analyze(measured, {})['outOfSync'], isNot(true));
      expect(play.bank, orderedEquals([...plain, ...full]));
      final corrected = engine.read(file);
      expect(jsonDecode(corrected)['centered'], [2]);
      final restarted = Play(engine);
      expect(restarted.mapFaces(measured).$1, [0, 2, 1]);
      expect(restarted.bank, orderedEquals(play.bank));
      restarted.analyze(scan([old, plain], marked: false, centered: [1]), {});
      expect(engine.read(file), corrected);
    }, skip: skip);
  }

  test('clear a verified rim without treating normal colour noise as a shift',
      () {
    final rim = Uint8List.fromList(full);
    for (var x = 0; x < 16; x++) {
      rim.setAll(3 * x, [70, 99, 12]);
    }
    expect(displacedSample(rim, full), isTrue);
    expect(displacedSample(full, rim), isFalse);
    final noise = Uint8List.fromList([for (final n in full) n - 4]);
    expect(displacedSample(noise, full), isFalse);
  });

  test('a rotating face cannot correct a saved ordinary crop', () {
    final engine = runtime();
    final old = symbol(6, shift: 1);
    final saved = jsonEncode({
      'version': 1,
      'pixels': base64Encode([...old, ...plain])
    });
    engine.save(file, saved);
    final play = Play(engine);
    play.analyze(scan([full, plain], centered: [1]), {});
    expect(engine.read(file), saved);
  }, skip: skip);

  test('a failed move verification cannot recenter or lock a template', () {
    final engine = runtime();
    final old = symbol(6, shift: -1);
    final saved = jsonEncode({
      'version': 1,
      'pixels': base64Encode([...old, ...plain])
    });
    engine.save(file, saved);
    final play = Play(engine);
    play.analyze(scan([old, plain], marked: false), {});
    final invalid = scan([full, plain], marked: false, centered: [1]);
    invalid.hand.addAll([1, 2, 1]);
    expect(play.analyze(invalid, {})['outOfSync'], isTrue);
    expect(engine.read(file), saved);
    play.analyze(scan([full, plain], marked: false, centered: [1]), {});
    expect(play.bank, orderedEquals([...full, ...plain]));
  }, skip: skip);

  test('new clean samples stay put until the user clears the gallery', () {
    final engine = runtime();
    final play = Play(engine);
    final old = symbol(6, shift: 1);
    play.analyze(scan([full, plain], marked: false, centered: [1, 2]), {});
    final saved = engine.read(file);
    expect(jsonDecode(saved)['centered'], [1, 2]);
    play.analyze(scan([old, plain], marked: false, centered: [1]), {});
    expect(engine.read(file), saved);
    play.reset(clearPatterns: true);
    play.analyze(scan([old, plain], marked: false), {});
    play.analyze(scan([full, plain], marked: false, centered: [1]), {});
    expect(play.bank, orderedEquals([...full, ...plain]));
  }, skip: skip);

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
    final engine = runtime();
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
    expect(() => play.analyze(mid, {'newRound': true}), throwsA('motion'));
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
