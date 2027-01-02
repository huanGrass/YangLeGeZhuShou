import 'dart:convert';
import 'dart:typed_data';
import 'bindings.dart';
import 'live_timing.dart';
import 'patterns.dart';
import 'round.dart';
import 'policy_runtime.dart';

export 'patterns.dart' show patternSide, patternBytes, patternCapacity;

const items = {'revive': '复活', 'move_out': '移出', 'undo': '撤回', 'shuffle': '洗牌'};
const modes = {'auto': '自动判断', 'ordinary': '普通', 'gold': '闪电', 'color': '变色'};

class Play {
  Play(this.engine, {this.isOpen}) {
    if (isOpen != null) engine.pruneWindows(isOpen!);
    try {
      if (engine.exists(_templateFile)) {
        final file = jsonDecode(engine.read(_templateFile));
        final saved = base64Decode(file['pixels']);
        if (file['version'] == 1 &&
            saved.length <= patternCapacity * _bytes &&
            saved.length % _bytes == 0) {
          bank = _usableSamples(saved);
          final centered = file['centered'];
          if (centered is List) {
            _centered.addAll(centered
                .whereType<int>()
                .where((id) => id > 0 && id <= bank.length ~/ _bytes));
          }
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

  // Upgrade a slot only once, after both ID assignment and move verification.
  // The replacement is copy-on-write. All windows keep their original IDs.
  Uint8List _centerPatterns(Uint8List proposed, Board b, List<int> ids) {
    if (b.centeredFaces.isEmpty || !b.valid || b.offBoard) return proposed;
    final plain = <int>{
      ...b.hand,
      for (final c in b.observed)
        if (c['marked'] != true &&
            !c.containsKey('gold') &&
            (c['parents'] as List).isEmpty)
          c['face'] as int,
    };
    Uint8List? updated;
    final changed = <int>{};
    for (final face in b.centeredFaces) {
      if (face <= 0 || face >= ids.length || !plain.contains(face)) continue;
      final id = ids[face];
      if (id <= 0 || id > patternCapacity || _centered.contains(id)) continue;
      final end = id * _bytes;
      if (end > bank.length) {
        _centered.add(id);
        continue;
      }
      // Retirement of a suspected bolt is handled independently by mapFaces.
      if (_legacyBolts.contains(id)) continue;
      final old = Uint8List.sublistView(bank, end - _bytes, end);
      final fresh =
          Uint8List.sublistView(b.patterns, (face - 1) * _bytes, face * _bytes);
      if (!displacedSample(old, fresh)) continue;
      updated ??= Uint8List.fromList(proposed);
      updated.setRange(end - _bytes, end, fresh);
      changed.add(id);
    }
    // The recognizer's distance is directional at the boundary. Also check
    // uniqueness with the repaired gallery on the reference side.
    if (updated == null || matchPatterns(updated, updated) == null) {
      return proposed;
    }
    _centered.addAll(changed);
    return updated;
  }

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
          if (_centered.isNotEmpty) 'centered': _centered.toList()..sort(),
          if (confirmed.isNotEmpty) 'confirmedOrdinary': confirmed.toList()
        }));
  }

  // Retire only one member of a proven pair. Keep the reference selected
  // by this frame, and never recycle an ID while a round can still use it.
  Iterable<int> _duplicateSlots(int count, List<int> match) sync* {
    if (_games.values.any((game) => game.previous != null) ||
        engine.hasSavedRounds) return;
    Uint8List sample(int id) =>
        Uint8List.sublistView(bank, (id - 1) * _bytes, id * _bytes);
    final protected = {..._centered, ...match};
    final paired = <int>{};
    for (int i = 1; i <= count; i++) {
      if (paired.contains(i) || _legacyBolts.contains(i)) continue;
      for (int j = i + 1; j <= count; j++) {
        if (paired.contains(j) ||
            _legacyBolts.contains(j) ||
            protected.contains(i) && protected.contains(j) ||
            !scaledPatternPair(sample(i), sample(j))) continue;
        paired.add(j);
        yield protected.contains(j) ? i : j;
        break;
      }
    }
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
  final bool Function(WindowKey)? isOpen;
  Uint8List bank = Uint8List(0);
  final _legacyBolts = <int>{};
  final _centered = <int>{};
  final _games = <WindowKey, _Game>{};
  WindowKey _window = defaultWindow;
  _Game get _game => _games.putIfAbsent(_window, () => _Game(this));
  Map<String, dynamic>? get previous => _game.previous;
  int get verifiedSteps => _game.verifiedSteps;
  bool get waitingForSecond => _game.waitingForSecond;

  // Keep all face IDs shared. No stock, observations or pending actions
  // may cross the boundary between two actual capture sources.
  void _select(WindowKey key) {
    if (_window != key && isOpen != null) {
      for (final old in _games.keys.toList()) {
        if (old != defaultWindow && old != key && !isOpen!(old)) {
          _games.remove(old);
          engine.forgetWindow(old);
        }
      }
    }
    _window = key;
    engine.selectWindow(key);
  }

  Map<String, dynamic> analyze(Board b, Map options, {PlanProgress? progress}) {
    _select(b.window);
    return _game.analyze(b, options, progress);
  }

  Map<String, dynamic> finish(
      {WindowKey? window, bool victory = false, bool clearPatterns = false}) {
    if (window != null) _select(window);
    final result =
        victory ? engine.evaluate({'victory': true}) : <String, dynamic>{};
    reset(clearPatterns: clearPatterns);
    return result;
  }

  void reset({bool clearPatterns = false}) {
    if (clearPatterns) {
      _games.clear();
      engine.close();
      engine.forgetWindow(defaultWindow);
      engine.pruneWindows((_) => false);
      _legacyBolts.clear();
      _centered.clear();
      bank = Uint8List(0);
      engine.forget(_templateFile);
    } else {
      _game.reset();
    }
  }

  // Assign one-to-one identities in discovery order. A lightning glyph is
  // identified by the rule detector and never occupies an ordinary ID.
  (List<int>, Uint8List) mapFaces(Board b) {
    b.patternConflict = null;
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
    var joint = old > 0 && ordinary.isNotEmpty
        ? matchPatterns(bank, data)
        : [0, for (int i = 0; i < ordinary.length; i++) old + i + 1];
    Never reject(String cause, Iterable<int> faces) {
      if (b.valid && !b.offBoard) {
        b.patternConflict = (
          cause: cause,
          gallery: Uint8List.fromList(bank),
          faces: faces.take(patternCapacity).toList(),
        );
      }
      throw 'patterns';
    }

    if (joint == null) {
      // Only repeat the lookup for failed frames. A joint match can fail
      // even when each icon matches by itself, if two use the same ID.
      final seen = <int, int>{};
      final individual = [0];
      final uncertain = <int>{};
      final collisions = <int>{};
      for (final (i, face) in ordinary.indexed) {
        final patch = Uint8List.sublistView(data, i * _bytes, (i + 1) * _bytes);
        final id = matchPatterns(bank, patch)?.last;
        individual.add(id ?? 0);
        if (id == null) {
          uncertain.add(face);
        } else if (id <= old) {
          final other = seen[id];
          if (other != null) collisions.addAll([other, face]);
          seen[id] = face;
        }
      }
      if (collisions.isNotEmpty) reject('collision', collisions);
      // Only a single complete sample in the native uncertainty band
      // can be rescued by the independent scale and colour check. A
      // second plausible reference or an occupied ID is still a conflict.
      if (uncertain.length != 1 ||
          !complete.contains(uncertain.single) ||
          !b.valid ||
          b.offBoard) reject('ambiguous', uncertain);
      final i = individual.indexOf(0, 1);
      final sample = Uint8List.sublistView(data, (i - 1) * _bytes, i * _bytes);
      for (var id = 1; id <= old; id++) {
        final ref = Uint8List.sublistView(bank, (id - 1) * _bytes, id * _bytes);
        final single = matchPatterns(ref, sample)?.last;
        final scaled = scaledPatternPair(ref, sample);
        if (single == 2 && !scaled) continue;
        if (single != null ||
            !scaled ||
            individual[i] != 0 ||
            _legacyBolts.contains(id)) reject('ambiguous', uncertain);
        individual[i] = id;
      }
      if (individual[i] == 0) reject('ambiguous', uncertain);
      final occupied = seen[individual[i]];
      if (occupied != null) reject('collision', [occupied, uncertain.single]);
      joint = individual;
    }
    final match = joint;
    // A full tile and its rotating panel may both be new in one frame.
    // Prefer the ordinary sample on first sight. Never join two existing
    // IDs, two ordinary faces, or a panel with more than one possible peer.
    final markedOnly = b.markedOnly;
    final aliases = <int, int>{};
    Uint8List patch(int i) =>
        Uint8List.sublistView(data, i * _bytes, (i + 1) * _bytes);
    for (final (i, face) in ordinary.indexed) {
      if (!markedOnly.contains(face) || !complete.contains(face)) continue;
      final peers = [
        for (final (j, other) in ordinary.indexed)
          if (!markedOnly.contains(other) &&
              complete.contains(other) &&
              (match[i + 1] > old || match[j + 1] > old) &&
              scaledPatternPair(patch(i), patch(j)))
            j
      ];
      if (peers.isEmpty) continue;
      if (peers.length > 1 ||
          aliases.containsKey(peers.first) ||
          aliases.containsValue(peers.first)) reject('ambiguous', [face]);
      final j = peers.single;
      if (match[i + 1] <= old) {
        aliases[j] = i;
      } else {
        aliases[i] = j;
      }
    }
    // Keep the native IDs for ordinary faces, including tray samples.
    // Similar artwork alone is not evidence that two sizes are one face.
    // Only a rotating panel or an otherwise unavoidable capacity failure
    // justifies looking for a scaled copy in the gallery.
    final free = _legacyBolts.where((id) => !match.contains(id)).toList();
    bool overCapacity() =>
        old + match.where((id) => id > old).length - aliases.length >
        patternCapacity + free.length;
    final overflow = overCapacity();
    for (final (i, face) in ordinary.indexed) {
      if (aliases.containsKey(i) ||
          match[i + 1] <= old ||
          (!overflow && !markedOnly.contains(face)) ||
          !complete.contains(face)) continue;
      final sample = patch(i);
      final candidates = [
        for (int id = 1; id <= old; id++)
          if (!_legacyBolts.contains(id) &&
              scaledPatternPair(sample,
                  Uint8List.sublistView(bank, (id - 1) * _bytes, id * _bytes)))
            id
      ];
      if (candidates.length > 1) reject('ambiguous', [face]);
      if (candidates.isEmpty) continue;
      final id = candidates.single;
      final used = match.indexOf(id);
      if (used > 0) reject('collision', [ordinary[used - 1], face]);
      match[i + 1] = id;
    }
    final added = BytesBuilder();
    Uint8List? repaired;
    if (overflow &&
        b.valid &&
        !b.offBoard &&
        b.hand.isEmpty &&
        !b.observed.any((c) => c['reserve'] == true) &&
        overCapacity()) {
      free.addAll(_duplicateSlots(old, match));
    }
    var count = old;
    for (int i = 0; i < ordinary.length; i++) {
      if (aliases.containsKey(i)) continue;
      final next = match[i + 1];
      if (next <= old) {
        ids[ordinary[i]] = next;
      } else {
        final sample = patch(i);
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
        if (++count > patternCapacity) {
          reject('capacity', [
            for (int j = 0; j < ordinary.length; j++)
              if (match[j + 1] > old && !aliases.containsKey(j)) ordinary[j]
          ]);
        }
        ids[ordinary[i]] = count;
        added.add(sample);
      }
    }
    for (final alias in aliases.entries) {
      ids[ordinary[alias.key]] = ids[ordinary[alias.value]];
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
}

class _Game {
  _Game(this.play);
  final Play play;
  PolicyRuntime get engine => play.engine;
  final stock = {for (final key in items.keys) key: true};
  Map<String, dynamic>? previous;
  List<int> buttons = [-1, -1, -1];
  int? undoFace;
  bool pending = false;
  bool waitingForSecond = false;
  String? suggestion;
  int verifiedSteps = 0;
  bool _reviveOverride = false;
  bool _reviveUncertain = false;
  final rotating = <int>{};
  // Window-local only, while the verified copy remains in the tray.
  final _panelInTray = <int, int>{};
  void reset() {
    waitingForSecond = false;
    engine.forgetWindow(play._window);
    previous = null;
    pending = false;
    undoFace = null;
    suggestion = null;
    verifiedSteps = 0;
    buttons = [-1, -1, -1];
    _reviveOverride = false;
    _reviveUncertain = false;
    stock.updateAll((_, __) => true);
    rotating.clear();
    _panelInTray.clear();
  }

  // A failed single pick can expose a panel/ordinary duplicate in an older
  // gallery. Never merge stored IDs. Both the live tray pixels and exactly
  // one reference must corroborate the one missing board tile.
  int? _panelPick(Map result, Board b, List<int> hand, Uint8List proposed) {
    final diff = result['comparison'];
    if (result['outOfSync'] != true ||
        diff is! Map ||
        diff['reason'] != 'board' ||
        !b.valid ||
        b.offBoard ||
        hand.isEmpty ||
        hand.length >= 7 ||
        result['awaitingMove'] == true ||
        diff['lost'].length != 1 ||
        diff['revealed'].length > 1 ||
        diff['before'].length < 4) return null;
    final lost = diff['lost'].single as List;
    final from = lost[2] as int, to = hand.last;
    final old = List<int>.from(diff['beforeTray']);
    if (lost[3] != 'board' ||
        from == to ||
        from < 1 ||
        to < 1 ||
        from * patternBytes > play.bank.length ||
        to * patternBytes > proposed.length ||
        play._legacyBolts.contains(from) ||
        play._legacyBolts.contains(to) ||
        old.contains(from) ||
        old.contains(to) ||
        old.length + 1 != hand.length ||
        old.indexed.any((e) => e.$2 != hand[e.$1]) ||
        diff['before'].any((c) => c[2] == to) ||
        diff['after'].any((c) => c[2] == from || c[2] == to)) return null;
    if (diff['revealed'].isNotEmpty) {
      final next = diff['revealed'].single as List;
      if (next[3] != 'board' ||
          (next[0] - lost[0]).abs() >= diff['pitch'] ||
          (next[1] - lost[1]).abs() >= diff['pitch']) return null;
    }
    Uint8List sample(Uint8List data, int id) =>
        Uint8List.sublistView(data, (id - 1) * patternBytes, id * patternBytes);
    final original = sample(play.bank, from);
    final cleaned = cleanPanelMargin(original);
    if (cleaned == null ||
        !panelCopy(original, cleaned, sample(b.patterns, b.hand.last)))
      return null;
    for (var id = 1; id * patternBytes <= proposed.length; id++) {
      if (id == from) continue;
      if (panelCopy(original, cleaned, sample(proposed, id)) != (id == to))
        return null;
    }
    return from;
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

  // A shuffle replaces faces in place. A missing top, a sliding stack or
  // a different reserve column is evidence against that transition.
  static int? _shuffleChanges(List<Map<String, dynamic>> before,
      List<Map<String, dynamic>> after, int pitch) {
    if (before.length != after.length) return null;
    final remaining = after.toSet();
    var changed = 0;
    for (final old in before) {
      final tolerance = pitch * (old['blind'] == true ? .075 : .10);
      final next = remaining
          .where((c) =>
              c['reserve'] == old['reserve'] &&
              (c['x'] - old['x']).abs() < tolerance &&
              (c['y'] - old['y']).abs() < tolerance)
          .singleOrNull;
      if (next == null) return null;
      remaining.remove(next);
      if (old['face'] == next['face']) continue;
      if (old['reserve'] == true) return null;
      changed++;
    }
    return changed;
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

  Map<String, dynamic> analyze(Board b, Map options, PlanProgress? progress) {
    T timed<T>(PlanStage stage, T Function() run) {
      if (progress == null) return run();
      progress(stage, null);
      final clock = Stopwatch()..start();
      try {
        return run();
      } finally {
        progress(stage, clock.elapsedMilliseconds);
      }
    }

    // Do not allocate face IDs, create checkpoints or run a search for level one.
    if (b.introductory(alreadyWaiting: waitingForSecond) &&
        (waitingForSecond || !_continuingSmallBoard(b))) {
      waitingForSecond = true;
      return {'intro': true, 'patterns': play.bank.length ~/ patternBytes};
    }
    final (ids, proposed) = timed(PlanStage.match, () => play.mapFaces(b));
    if (options['newRound'] == true) reset();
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
    for (final pair in _panelInTray.entries) {
      if (!hand.contains(pair.key) || hand.contains(pair.value)) continue;
      for (var i = 0; i < hand.length; i++) {
        if (hand[i] == pair.key) hand[i] = pair.value;
      }
      for (final c in cards) {
        if (c['face'] == pair.key) c['face'] = pair.value;
      }
    }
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
    final oldHand = old?['tray'] as List<int>? ?? [];
    final oldVisible = old == null
        ? <Map<String, dynamic>>[]
        : (old['cards'] as List<Map<String, dynamic>>)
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
      if (name != 'shuffle' &&
          buttons[i] == 1 &&
          b.buttons[i] == 0 &&
          available[name] == true &&
          correction == null) {
        spent.add(name);
      }
      nextButtons[i] = b.buttons[i];
    }
    final same = sameHand(hand, oldHand);
    final reserveChanged = !sameHand(reserve, oldReserve);
    if (old != null && !same && reserve.length == 3 && reserveChanged) {
      if (oldHand.length >= 3 &&
          sameHand(oldHand.take(3).toList(), reserve) &&
          sameHand(oldHand.skip(3).toList(), hand)) {
        spent.add(oldHand.length == 7 ? 'revive' : 'move_out');
      } else if (hand.length == 4 &&
          oldHand.length >= 5 &&
          difference(oldHand, [...hand, ...reserve]).isEmpty) {
        spent.add('revive');
      }
      // A restored board has no previous button pixels. The saved inventory
      // can still contradict a revival while move-out is visibly dimmed.
      if (spent.contains('revive') &&
          buttons.first < 0 &&
          b.buttons.firstOrNull == 0 &&
          available['move_out'] == true &&
          correction == null) {
        spent.add('move_out');
      }
    }
    if (old != null &&
        same &&
        spent.isEmpty &&
        available['shuffle'] == true &&
        correction == null) {
      final dimmed = buttons[2] == 1 && nextButtons[2] == 0;
      final changed = _shuffleChanges(oldVisible, visible, pitch);
      final boardCount = oldVisible.length - oldReserve.length;
      // The button can stay blue or already be gray. Count only main-board
      // sites, and require more changes than a single missed triple.
      final widespread = hand.isNotEmpty &&
          changed != null &&
          changed >= 4 &&
          changed * 3 > boardCount * 2;
      if (widespread || (dimmed && changed != null && changed > 0)) {
        spent.add('shuffle');
      } else if (dimmed && changed == 0) {
        // Keep the falling edge until the faces catch up with the button.
        nextButtons[2] = buttons[2];
      }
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
    final midGame = old == null && (hand.isNotEmpty || hasReserve);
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
      // A newly occupied reserve can also be a move-out. Only offer a
      // missed multi-pick revival with independent, visible button evidence.
      if (old != null &&
          oldHand.length <= 7 &&
          oldReserve.isEmpty &&
          reserve.length == 3 &&
          (hand.length == 4 && oldHand.length <= 5 ||
              oldHand.length >= 6 && (hand.length == 5 || hand.length == 2)) &&
          buttons.first == 1 &&
          moveButton == 1 &&
          correction == null &&
          !override &&
          !_reviveUncertain)
        'moveStillLit': true,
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
      if (options['multiStep'] == true) 'multiStep': true,
      if (options['autoCalibrate'] != false) 'autoCalibrate': true,
      if (options['ignoreOffer'] == true) 'ignoreOffer': true,
      if (options['returned'] == true) 'returned': true,
      'colorFaces': colors.toList()..sort(),
    };
    final output = timed(PlanStage.score, () {
      final first = engine.evaluate(input);
      if (spent.isNotEmpty || nextPending || correction != null) return first;
      final source = _panelPick(first, b, hand, proposed);
      if (source == null) return first;
      // Run all normal tray, exposure and map checks again. A failed
      // retry must leave the original evidence and diagnostic intact.
      final corrected = [...hand]..last = source;
      final retry =
          engine.evaluate({...input, 'tray': corrected, 'undoFace': source});
      if (retry['outOfSync'] == true) return first;
      _panelInTray[hand.last] = source;
      hand.last = source;
      input['undoFace'] = nextUndo = source;
      return retry;
    });
    if (output['comparison'] case final Map comparison) {
      // The ID-to-pattern mapping is local to this observation. Export the
      // small RGB samples with the warning without accepting new patterns.
      comparison['samples'] = proposed;
    }
    if (output.remove('restoredFrame') case final Map saved) {
      // Use only the last accepted observation while the new one is unclear.
      previous = {
        ...Map<String, dynamic>.from(saved),
        'cards': List<Map<String, dynamic>>.from(saved['cards']),
        'tray': List<int>.from(saved['tray']),
      };
      verifiedSteps = output['verifiedSteps'] as int;
      stock.addAll(Map<String, bool>.from(output['restoredItems']));
      rotating.addAll(List<int>.from(saved['colorFaces'] ?? const []));
      _reviveOverride = output['reviveOverride'] == true;
      _reviveUncertain = output['reviveUncertain'] == true;
      undoFace = saved['undoFace'] as int?;
      pending = saved['pendingShuffle'] == true;
    }
    if (output['outOfSync'] != true) {
      _panelInTray.removeWhere((_, id) => !hand.contains(id));
      if ((output['recovered'] as int? ?? 0) > 1 ||
          output['resumedVisible'] == true) {
        nextUndo = null;
        nextPending = false;
      }
      if (output['newOpening'] == true) {
        available.updateAll((_, __) => true);
        nextPending = false;
        nextUndo = null;
        rotating.clear();
        _panelInTray.clear();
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
      if (output['correctedTransfer'] == true) {
        available['revive'] = true;
        available['move_out'] = false;
      }
      final used = output['usedItem'];
      if (used is String && items.containsKey(used)) available[used] = false;
      _reviveOverride = output['newOpening'] != true &&
          available['revive'] == true &&
          (restored is Map ? output['reviveOverride'] == true : override);
      _reviveUncertain = output['newOpening'] != true &&
          available['revive'] == true &&
          (restored is Map ? output['reviveUncertain'] == true : uncertain);
      stock.addAll(available);
      // This local copy drives the next shuffle check and the stack count.
      // Keep Board.observed and the engine's checkpoint as raw evidence.
      if (output['mappedStacks'] case final List stacks) {
        for (final (i, c) in cards.indexed) {
          if ((c['parents'] as List).isEmpty && c['reserve'] != true) {
            c['blind'] = stacks.contains(i);
          }
        }
      }
      previous = input;
      buttons = nextButtons;
      rotating.addAll(colors);
      undoFace = nextUndo;
      pending = nextPending;
      suggestion = output['item'];
      verifiedSteps = (output['rejoinedAt'] ?? output['steps']) as int? ?? 0;
      final accepted = output['awaitingMove'] == true || output['issue'] != null
          ? proposed
          : play._centerPatterns(proposed, b, ids);
      play._acceptPatterns(accepted, hand, visible);
    }
    return {
      ...output,
      'verifiedSteps': verifiedSteps,
      'inventory': {...stock},
      'patterns': play.bank.length ~/ patternBytes,
      'hidden': cards.length - visible.length,
      'blind': visible.where((c) => c['blind'] == true).length,
      if (engine.warning != null) 'storageWarning': engine.warning
    };
  }
}
