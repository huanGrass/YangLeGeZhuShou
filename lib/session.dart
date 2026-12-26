import 'dart:convert';
import 'dart:typed_data';
import 'bindings.dart';
import 'patterns.dart';
import 'round.dart';
import 'policy_runtime.dart';

export 'patterns.dart' show patternSide, patternBytes, patternCapacity;

const items = {'revive': '复活', 'move_out': '移出', 'undo': '撤回', 'shuffle': '洗牌'};
const modes = {'auto': '自动判断', 'ordinary': '普通', 'gold': '闪电', 'color': '变色'};

class Play {
  Play(this.engine) {
    try {
      if (engine.exists(_templateFile)) {
        final file = jsonDecode(engine.read(_templateFile));
        final saved = base64Decode(file['pixels']);
        if (file['version'] == 1 &&
            saved.length <= patternCapacity * _bytes &&
            saved.length % _bytes == 0) {
          bank = _usableSamples(saved);
          // Keep every ID until the bank is full. A complete ordinary
          // observation can still disprove a suspected legacy lightning.
          _legacyBolts.addAll(_lightningSlots(bank));
          final confirmed = file['confirmedOrdinary'];
          if (confirmed is List) {
            _legacyBolts.removeAll(confirmed.whereType<int>());
          }
        }
      }
    } catch (_) {
      engine.warning = '图案缓存无效，已从本局重新学习';
    }
  }
  static const _templateFile = 'patterns-v1.json';
  static const _bytes = patternBytes;

  static Iterable<int> _lightningSlots(Uint8List pixels) sync* {
    for (int end = pixels.length; end > 0; end -= _bytes) {
      if (legacyLightning(Uint8List.sublistView(pixels, end - _bytes, end))) {
        yield end ~/ _bytes;
      }
    }
  }

  // Only a complete ordinary observation can protect a lookalike across
  // restarts. Keep the optional evidence beside the pixels it describes.
  void _acceptPatterns(Uint8List proposed, List<int> hand, List<Map> visible) {
    final suspects = _legacyBolts.length;
    _legacyBolts.removeWhere(
        (id) => hand.contains(id) || visible.any((tile) => tile['face'] == id));
    if (identical(proposed, bank) && suspects == _legacyBolts.length) return;
    bank = proposed;
    final lookalikes = _lightningSlots(bank).toSet();
    _legacyBolts.retainAll(lookalikes);
    final confirmed = lookalikes.difference(_legacyBolts);
    engine.save(
        _templateFile,
        jsonEncode({
          'version': 1,
          'pixels': base64Encode(bank),
          if (confirmed.isNotEmpty) 'confirmedOrdinary': confirmed.toList()
        }));
  }

  // An old, vertically displaced crop could be appended as a new face and
  // then match the original in the opposite direction, blocking every scan.
  // Only skip a trailing duplicate. Never renumber earlier IDs or write on load.
  static Uint8List _usableSamples(Uint8List saved) {
    if (saved.length < 2 * _bytes) return saved;
    final end = saved.length - _bytes;
    final tail = Uint8List.sublistView(saved, end);
    bool bright(int i) =>
        saved[i] >= 227 &&
        saved[i + 1] >= 237 &&
        saved[i + 2] >= 187 &&
        saved[i + 2] <= 223;
    const margins = [0, 1, 2, 13, 14, 15];
    for (final x in margins) {
      final i = end + 3 * x;
      final g = saved[i + 1];
      if (g < 120 ||
          g > 218 ||
          (saved[i] - g).abs() > 24 ||
          (saved[i + 2] - g + 50).abs() > 22 ||
          !bright(i + 48)) return saved;
    }
    final prior = Uint8List.sublistView(saved, 0, end);
    final reverse = matchPatterns(tail, prior);
    if (reverse == null || !reverse.contains(1)) return saved;
    final ref = (reverse.indexOf(1) - 1) * _bytes;
    if (!margins.every((x) => bright(ref + x * 3))) return saved;
    final forward = matchPatterns(prior, tail);
    if (forward == null || forward.last <= end ~/ _bytes) return saved;
    // A separately drawn lookalike must not be dropped just for having a
    // dim edge. Verify a one-row vertical shift across the central artwork.
    int error(int shift) {
      var sum = 0;
      for (int y = 2; y < 14; y++) {
        for (int x = 6; x < 42; x++) {
          final i = y * 48 + x;
          final d = tail[i] - saved[ref + i + shift * 48];
          sum += d * d;
        }
      }
      return sum;
    }

    return error(1) * 3 < error(0) ? prior : saved;
  }

  final PolicyRuntime engine;
  final stock = {for (final key in items.keys) key: true};
  Uint8List bank = Uint8List(0);
  final _legacyBolts = <int>{};
  Map<String, dynamic>? previous;
  List<int> buttons = [-1, -1, -1];
  int? undoFace;
  bool pending = false;
  bool waitingForSecond = false;
  String? suggestion;
  int verifiedSteps = 0;
  int offset = 0;
  String? _detected;
  bool _reviveOverride = false;
  bool _reviveUncertain = false;
  final rotating = <int>{};
  void reset({bool keepProgress = false, bool clearPatterns = false}) {
    waitingForSecond = false;
    engine.close();
    engine.forget('round-v1.json');
    previous = null;
    pending = false;
    undoFace = null;
    suggestion = null;
    offset = keepProgress ? verifiedSteps : 0;
    verifiedSteps = offset;
    buttons = [-1, -1, -1];
    if (!keepProgress) {
      _detected = null;
      _reviveOverride = false;
      _reviveUncertain = false;
      stock.updateAll((_, __) => true);
      rotating.clear();
    }
    if (clearPatterns) {
      _legacyBolts.clear();
      bank = Uint8List(0);
      engine.forget(_templateFile);
    }
  }

  // Assign one-to-one identities in discovery order. A lightning glyph is
  // identified by the rule detector and never occupies an ordinary ID.
  (List<int>, Uint8List) mapFaces(Board b) {
    final special = <int>{
      for (int i = 0; i < b.boltSlots.length; i++)
        if (b.boltSlots[i] == 1) b.hand[i]
    };
    final needed = <int>{...b.hand};
    final complete = <int>{...b.hand};
    for (final c in b.observed) {
      if (c.containsKey('gold')) continue;
      final id = c['face'] as int;
      needed.add(id);
      if ((c['parents'] as List).isEmpty) complete.add(id);
    }
    final old = bank.length ~/ _bytes;
    // A scan already in flight can still contain a retired reference.
    // A confirmed ordinary tile keeps its identity even after it is covered.
    for (final id in needed.difference(complete)) {
      if (id <= 0 || id * _bytes > b.patterns.length) continue;
      final sample =
          Uint8List.sublistView(b.patterns, (id - 1) * _bytes, id * _bytes);
      if (!legacyLightning(sample)) continue;
      if (old > 0) {
        final prior = matchPatterns(bank, sample)?.last;
        if (prior == null || prior <= old && !_legacyBolts.contains(prior)) {
          continue;
        }
      }
      special.add(id);
    }
    needed.removeAll(special);
    final n = b.patterns.length ~/ _bytes;
    final ids = List.filled(n + 1, 0);
    final ordinary = [
      for (int i = 1; i <= n; i++)
        if (needed.contains(i)) i
    ];
    final patches = BytesBuilder();
    for (final i in ordinary) {
      patches
          .add(Uint8List.sublistView(b.patterns, (i - 1) * _bytes, i * _bytes));
    }
    final data = patches.toBytes();
    final match = old > 0 && ordinary.isNotEmpty
        ? matchPatterns(bank, data)
        : [0, for (int i = 0; i < ordinary.length; i++) old + i + 1];
    if (match == null) throw 'patterns';
    final added = BytesBuilder();
    Uint8List? repaired;
    // A complete ordinary tile has stronger evidence than a cached silhouette.
    final free = _legacyBolts.where((id) => !match.contains(id)).toList();
    final markedOnly = b.markedOnly;
    var count = old;
    for (int i = 0; i < ordinary.length; i++) {
      final next = match[i + 1];
      if (next <= old) {
        ids[ordinary[i]] = next;
      } else {
        final sample =
            Uint8List.sublistView(data, i * _bytes, (i + 1) * _bytes);
        if (markedOnly.contains(ordinary[i]) &&
            shrinkingCopy(sample, bank, data)) {
          throw 'motion';
        }
        if (count == patternCapacity && free.isNotEmpty) {
          final slot = free.removeLast();
          repaired ??= Uint8List.fromList(bank);
          repaired.setRange((slot - 1) * _bytes, slot * _bytes, sample);
          ids[ordinary[i]] = slot;
          continue;
        }
        if (++count > patternCapacity) throw 'patterns';
        ids[ordinary[i]] = count;
        added.add(sample);
      }
    }
    for (final i in special) {
      if (i >= 0 && i < ids.length) ids[i] = 17;
    }
    final prior = repaired ?? bank;
    if (added.isEmpty) return (ids, prior);
    return (
      ids,
      (BytesBuilder()
            ..add(prior)
            ..add(added.takeBytes()))
          .takeBytes()
    );
  }

  static bool near(Map c, Map d, double p) =>
      (c['x'] - d['x']).abs() < p * .14 &&
      (c['y'] - d['y']).abs() < p * .14 &&
      c['face'] == d['face'];
  static List<int> difference(List<int> first, List<int> second) {
    final result = [...first];
    for (final n in second) {
      result.remove(n);
    }
    return result;
  }

  // A manual resume can skip the entire revival, including picking all
  // three reserve tiles back up. Recognize a single pick, undo or triple
  // without relying on the number of cards left in reserve.
  static bool _singleTrayChange(List<int> before, List<int> after) {
    final delta = after.length - before.length;
    if (delta == 1) return difference(before, after).isEmpty;
    if (delta == -1) return difference(after, before).isEmpty;
    if (delta != -2) return false;
    final removed = difference(before, after);
    return removed.length == 2 && removed.first == removed.last;
  }

  // A real endgame can have a handful of tiles in the middle too. Compare
  // sites in the same tray-relative coordinates used by the planner.
  bool _continuingSmallBoard(Board b) {
    final last = previous;
    if (last == null || b.playWidth <= 0) return false;
    final tops = (last['cards'] as List)
        .where((c) => c['parents'].isEmpty as bool)
        .toList();
    if (tops.length > 12) return false;
    final k = 900 / b.playWidth, tolerance = b.pitch * k * .14;
    final shared = b.tiles
        .where((t) => tops.any((c) =>
            (c['x'] - (t.x - b.left) * k).abs() < tolerance &&
            (c['y'] - 1315 - (t.y - b.trayY) * k).abs() < tolerance))
        .length;
    return shared >= 2 && shared * 2 >= b.tiles.length;
  }

  Map<String, dynamic> analyze(Board b, Map options) {
    // Do not allocate face IDs, create checkpoints or run a search for level one.
    if (b.introductory(alreadyWaiting: waitingForSecond) &&
        (waitingForSecond || !_continuingSmallBoard(b))) {
      waitingForSecond = true;
      return {'intro': true, 'patterns': bank.length ~/ _bytes};
    }
    final (ids, proposed) = mapFaces(b);
    if (options['newRound'] == true) reset();
    final resuming = options['resume'] == true;
    final beforeResume = resuming ? previous : null;
    if (resuming) reset(keepProgress: true);
    // Keep learned sites comparable after a window or DPI change.
    final k = 900 / b.playWidth;
    final pitch = (k * b.pitch).round();
    final cards = <Map<String, dynamic>>[];
    for (final c in b.observed) {
      cards.add({
        ...c,
        'face': c.containsKey('gold') ? 17 : ids[c['face']],
        'x': (k * (c['x'] - b.left)).round(),
        'y': (1315 + k * (c['y'] - b.trayY)).round()
      });
    }
    final hand = [for (final f in b.hand) ids[f]];
    final visible = cards.where((c) => c['parents'].isEmpty as bool).toList();
    if (waitingForSecond) {
      // A menu can also take the player back to the saved game. Never
      // discard it on a temporary screen, a failed match or a replay of it.
      final last = previous;
      final prior = (last?['cards'] as List? ?? const [])
          .where((c) => c['parents'].isEmpty as bool)
          .toList();
      final shared = visible
          .where((c) => prior.any((old) => near(c, old, pitch.toDouble())))
          .length;
      waitingForSecond = false;
      final resumed = last != null &&
          prior.isNotEmpty &&
          shared == prior.length &&
          visible.length == prior.length &&
          sameHand(hand, last['tray'] as List<int>);
      if (!resumed) reset();
    }
    final reserve = visible
        .where((c) => c['reserve'] == true)
        .map((c) => c['face'] as int)
        .toList();
    final old = previous;
    final prior = old ?? beforeResume;
    final oldHand = prior?['tray'] as List<int>? ?? [];
    final oldVisible = prior == null
        ? <Map<String, dynamic>>[]
        : (prior['cards'] as List<Map<String, dynamic>>)
            .where((c) => c['parents'].isEmpty as bool)
            .toList();
    final oldReserve = [
      for (final c in oldVisible)
        if (c['reserve'] == true) c['face'] as int
    ];
    final spent = <String>{};
    final available = {...stock};
    final correction = options['items'] as Map?;
    if (correction != null) {
      for (final name in items.keys) {
        if (correction[name] is bool) available[name] = correction[name];
      }
    }
    final nextButtons = [...buttons];
    for (int i = 0; i < b.buttons.length; i++) {
      if (b.buttons[i] == -1) continue;
      // The tray transfer may be verified one capture before the button
      // darkens. Do not charge the same item on a later pick.
      final name = items.keys.elementAt(i + 1);
      if (buttons[i] == 1 &&
          b.buttons[i] == 0 &&
          available[name] == true &&
          correction == null) {
        spent.add(name);
      }
      nextButtons[i] = b.buttons[i];
    }
    final same = sameHand(hand, oldHand);
    final reserveChanged = !sameHand(reserve, oldReserve);
    if (prior != null && !same && reserve.length == 3 && reserveChanged) {
      if (oldHand.length >= 3 &&
          sameHand(oldHand.take(3).toList(), reserve) &&
          sameHand(oldHand.skip(3).toList(), hand)) {
        spent.add(oldHand.length == 7 ? 'revive' : 'move_out');
      } else if (old != null &&
          hand.length == 4 &&
          oldHand.length >= 5 &&
          difference(oldHand, [...hand, ...reserve]).isEmpty) {
        spent.add('revive');
      }
    }
    if (old != null &&
        same &&
        spent.isEmpty &&
        b.buttons.length == 3 &&
        b.buttons[2] < 0 &&
        oldVisible.length >= 5 &&
        visible.length >= 5 &&
        hand.isNotEmpty &&
        oldVisible
                    .where(
                        (a) => visible.any((c) => near(a, c, pitch.toDouble())))
                    .length *
                3 <
            oldVisible.length) {
      spent.add('shuffle');
    }
    int? nextUndo = undoFace;
    bool nextPending = pending;
    if (!same || spent.isNotEmpty) {
      nextPending = spent.contains('undo') &&
          suggestion == 'undo' &&
          available['shuffle'] == true;
      nextUndo = null;
      final diff = difference(hand, oldHand);
      if (old != null &&
          spent.isEmpty &&
          hand.length == oldHand.length + 1 &&
          diff.length == 1 &&
          oldVisible.any((c) => c['face'] == diff.first)) nextUndo = diff.first;
    }
    for (final name in spent) {
      available[name] = false;
    }
    // Either transfer puts cards in reserve. With move-out visibly unused,
    // even a single remaining card proves revival, including a late join.
    final override = correction?['revive'] as bool? ?? _reviveOverride;
    final moveButton = b.buttons.isEmpty ? -1 : b.buttons.first;
    final hasReserve = reserve.isNotEmpty && reserve.length <= 3;
    // With continuous observations the planner can verify the actual
    // transfer. A button can still look lit just after a normal move-out.
    final inferredRevival = !override &&
        hasReserve &&
        moveButton == 1 &&
        available['move_out'] == true &&
        (old == null || _reviveUncertain && oldReserve.isNotEmpty);
    if (inferredRevival) available['revive'] = false;
    if (hasReserve &&
        moveButton == 0 &&
        buttons.first < 0 &&
        correction?['move_out'] == null) {
      available['move_out'] = false;
    }
    // On a cold mid-game join the reserve may already have been emptied.
    // A verified checkpoint can replace this conservative estimate.
    final midGame = prior == null
        ? hand.isNotEmpty || hasReserve
        : resuming &&
            spent.isEmpty &&
            (oldHand.length == 7 && hand.length < 7 ||
                reserveChanged && hasReserve ||
                !same && !_singleTrayChange(oldHand, hand));
    final uncertain = !override &&
        available['revive'] == true &&
        (_reviveUncertain ||
            midGame ||
            (hasReserve && moveButton < 0 && available['move_out'] == true));
    final colors = {
      ...rotating,
      for (final c in visible)
        if (c['marked'] == true) c['face'] as int
    };
    final input = <String, dynamic>{
      'tray': hand,
      'cards': cards,
      'pitch': pitch,
      'items': available,
      if (inferredRevival) 'inferredRevival': true,
      if (override) 'reviveOverride': true,
      if (uncertain) 'reviveUncertain': true,
      if (uncertain && nextButtons.contains(0))
        'dimmedItems': [
          for (int i = 0; i < nextButtons.length; i++)
            if (nextButtons[i] == 0) items.keys.elementAt(i + 1)
        ],
      'spent': spent.toList(),
      'undoFace': nextUndo,
      'pendingShuffle': nextPending,
      'rules': options['rules'] ?? 'auto',
      if (options['returned'] == true) 'returned': true,
      if (previous == null && _detected != null) 'resumeMode': _detected,
      'colorFaces': colors.toList()..sort(),
    };
    final output = engine.evaluate(input);
    if (output['outOfSync'] != true) {
      if ((output['recovered'] as int? ?? 0) > 1) {
        nextUndo = null;
        nextPending = false;
      }
      _detected = output['detected'] as String?;
      if (output['newOpening'] == true) {
        offset = 0;
        available.updateAll((_, __) => true);
        nextPending = false;
        nextUndo = null;
        rotating.clear();
        colors
          ..clear()
          ..addAll(visible
              .where((c) => c['marked'] == true)
              .map((c) => c['face'] as int));
        input['colorFaces'] = colors.toList()..sort();
        input['undoFace'] = null;
        input['spent'] = <String>[];
        input['pendingShuffle'] = false;
        for (int i = 0; i < nextButtons.length; i++) {
          nextButtons[i] = i < b.buttons.length ? b.buttons[i] : -1;
        }
      }
      final restored = output['restoredItems'];
      if (restored is Map) available.addAll(Map<String, bool>.from(restored));
      final used = output['usedItem'];
      if (used is String && items.containsKey(used)) available[used] = false;
      _reviveOverride = output['newOpening'] != true &&
          available['revive'] == true &&
          (restored is Map ? output['reviveOverride'] == true : override);
      _reviveUncertain = output['newOpening'] != true &&
          available['revive'] == true &&
          (restored is Map ? output['reviveUncertain'] == true : uncertain);
      stock.addAll(available);
      previous = input;
      buttons = nextButtons;
      rotating.addAll(colors);
      undoFace = nextUndo;
      pending = nextPending;
      suggestion = output['item'];
      verifiedSteps = offset + (output['steps'] as int? ?? 0);
      _acceptPatterns(proposed, hand, visible);
    }
    return {
      ...output,
      'verifiedSteps': verifiedSteps,
      'inventory': {...stock},
      'patterns': bank.length ~/ _bytes,
      'hidden': cards.length - visible.length,
      'blind': visible.where((c) => c['blind'] == true).length,
      if (engine.warning != null) 'storageWarning': engine.warning
    };
  }
}
