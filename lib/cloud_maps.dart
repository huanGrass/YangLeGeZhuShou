import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

const _repo = 'huanGrass/YangLeGeZhuShou-Maps';
const _maxArchive = 64 * 1024;

String mapDay(DateTime time) => time
    .toUtc()
    .add(const Duration(hours: 8))
    .toIso8601String()
    .substring(0, 10);

Future<Uint8List> _read(Stream<List<int>> stream, int limit) async {
  final data = BytesBuilder(copy: false);
  await for (final chunk in stream) {
    if (data.length + chunk.length > limit) throw const FormatException();
    data.add(chunk);
  }
  return data.takeBytes();
}

Future<Uint8List> _get(Uri uri) async {
  final client = HttpClient()..userAgent = 'YangLeGeZhuShou-Maps';
  Future<Uint8List> download() async {
    final request = await client.getUrl(uri);
    request.followRedirects = false;
    final response = await request.close();
    if (response.statusCode != 200)
      throw HttpException('GitHub ${response.statusCode}');
    return _read(response, 2 * _maxArchive);
  }

  try {
    return await download().timeout(const Duration(seconds: 8));
  } finally {
    client.close(force: true);
  }
}

void _check(bool ok) {
  if (!ok) throw const FormatException('地图数据无效');
}

int _total(Map counts, {required int maxFace}) {
  var sum = 0;
  for (final entry in counts.entries) {
    final face = int.tryParse(entry.key);
    final n = entry.value;
    _check(face != null &&
        face >= 1 &&
        face <= maxFace &&
        '$face' == entry.key &&
        n is int &&
        n >= 0 &&
        n <= 2048);
    sum += n as int;
  }
  return sum;
}

// Both formats order overlapping slots from top to bottom. V2 uses that
// order directly, including for repeated occurrences at the same point.
List<List<Object>> _geometry(List slots, bool compact) {
  _check(slots.isNotEmpty && slots.length <= 2048 && slots.length % 3 == 0);
  final layout = <List<Object>>[];
  var edges = 0;
  for (final slot in slots) {
    _check(slot is List &&
        slot.length == (compact ? 3 : 4) &&
        slot.every((v) => v is int));
    final int x = slot[0], y = slot[1];
    _check(x >= 0 && x <= 1024 && y >= 0 && y <= 1024);
    if (compact) {
      _check(slot[2] == 0 || slot[2] == 1);
    } else {
      _check(slot[2] > 0 && slot[2] <= 2048 && slot[3] >= 1 && slot[3] <= 3);
      if (layout.isNotEmpty) _check(slots[layout.length - 1][2] >= slot[2]);
    }
    final above = <int>[];
    for (var i = 0; i < layout.length; i++) {
      final other = slots[i];
      if ((x - other[0]).abs() < 8 && (y - other[1]).abs() < 8) {
        _check((compact || other[2] > slot[2]) && ++edges <= 65536);
        above.add(i);
      }
    }
    layout.add([x, y, compact ? slot[2] == 1 : slot[3] == 2, above]);
  }
  if (compact) {
    _check(slots.any((s) => s[0] == 0) && slots.any((s) => s[1] == 0));
  }
  return layout;
}

// Keep a multiset of (initial, rotating) counts. The recognizer numbers
// symbols in discovery order, independently of the archive palette.
List<List<int>> _quotas(dynamic quotas, int nonLightning, int rotating) {
  _check(quotas is List && quotas.length <= 16);
  final result = <List<int>>[];
  for (final pair in quotas) {
    _check(pair is List &&
        pair.length == 2 &&
        pair[0] is int &&
        pair[1] is int &&
        pair[0] >= 0 &&
        pair[0] <= 2048 &&
        pair[0] % 3 == 0 &&
        pair[1] >= 0 &&
        pair[1] <= pair[0]);
    nonLightning -= pair[0] as int;
    rotating -= pair[1] as int;
    if (pair[0] > 0) result.add([pair[0], pair[1]]);
  }
  _check(nonLightning == 0 && rotating == 0);
  result.sort(
      (a, b) => a[0] == b[0] ? a[1].compareTo(b[1]) : a[0].compareTo(b[0]));
  return result;
}

Map<String, dynamic> _validate(Map data, {int? legacyLevel}) {
  final compact = legacyLevel == null;
  _check(data['slots'] is List);
  final layout = _geometry(data['slots'], compact);
  final List colors, bolts;
  final int random, goal;
  if (compact) {
    final isGold = data['mode'] == 'gold';
    final isColor = data['mode'] == 'color';
    _check(data.containsKey('lightning') == isGold &&
        data.containsKey('colorSlots') == isColor &&
        (!isColor || data['colorSlots'] is List));
    colors = isColor ? data['colorSlots'] : const [];
    final lightning = data['lightning'];
    _check(!isGold ||
        (lightning is Map &&
            lightning['fixed'] is List &&
            lightning['random'] is int &&
            lightning['goal'] is int));
    bolts = isGold ? lightning['fixed'] : const [];
    random = isGold ? lightning['random'] : 0;
    goal = isGold ? lightning['goal'] : 0;
  } else {
    _check(data['level'] == legacyLevel);
    colors = data['colorSlots'] as List;
    bolts = data['lightningSlots'] as List;
    random = data['lightningInPool'] as int;
    goal = data['collectCount'] as int;
  }
  final special = [...colors, ...bolts];
  _check(colors.length <= 24 &&
      special.toSet().length == special.length &&
      special.every((i) => i is int && i >= 0 && i < layout.length));
  _check(random >= 0 && random <= layout.length - bolts.length);
  final gold = random + bolts.length;
  _check(gold % 3 == 0 &&
      (gold > 0 ? goal > 0 && goal <= gold && colors.isEmpty : goal == 0));
  final List<List<int>> quotas;
  if (compact) {
    quotas = _quotas(data['quotas'], layout.length - gold, colors.length);
  } else {
    final counts = data['counts'] as Map, pool = data['colorPool'] as Map;
    _check(_total(counts, maxFace: 17) == layout.length &&
        counts.values.every((n) => n % 3 == 0) &&
        _total(pool, maxFace: 16) == colors.length &&
        pool.keys.every((k) => pool[k] <= (counts[k] ?? 0)) &&
        gold == (counts['17'] ?? 0));
    quotas = _quotas([
      for (var i = 1; i <= 16; i++) [counts['$i'] ?? 0, pool['$i'] ?? 0]
    ], layout.length - gold, colors.length);
  }
  final mode = gold > 0
      ? 'gold'
      : colors.isNotEmpty
          ? 'color'
          : 'ordinary';
  _check(data['mode'] == mode);
  // Optional offline selection. Never accept executable code, weights or
  // search limits. The planner verifies the fitted layout again at use.
  final review = data['reviewV1'];
  const plans = {
    'regular',
    'late',
    'pressure',
    'pressureFast',
    'rescue',
    'twin',
    'opening',
    'branches',
  };
  return {
    'mode': mode,
    'layout': layout,
    'colors': colors,
    if (mode == 'ordinary' &&
        review is Map &&
        review['layout'] is String &&
        (review['layout'] as String).length <= 26 &&
        plans.contains(review['plan']))
      'reviewV1': {'layout': review['layout'], 'plan': review['plan']},
    'supply': {
      'quotas': quotas,
      if (gold > 0)
        'lightning': {'fixed': bolts, 'random': random, 'goal': goal},
    },
    if (gold > 0) 'lightningAllowance': gold - goal,
  };
}

Future<Map<String, dynamic>> decodeCloudMaps(Uint8List bytes, String day,
    {int? expectedVersion}) async {
  _check(bytes.length <= _maxArchive &&
      bytes.length > 2 &&
      bytes[0] == 0x1f &&
      bytes[1] == 0x8b);
  final raw = await _read(
      Stream<List<int>>.value(bytes).transform(gzip.decoder), 256 * 1024);
  final data = jsonDecode(utf8.decode(raw));
  _check(data is Map && data['daily'] is Map && data['world'] is Map);
  final version = data['version'];
  _check(version is int &&
      (version == 1 || version == 2) &&
      (expectedVersion == null || version == expectedVersion) &&
      data['date'] == day);
  final n = int.parse(day.substring(8));
  return {
    'date': day,
    'daily':
        _validate(data['daily'], legacyLevel: version == 1 ? 90000 + n : null),
    'world':
        _validate(data['world'], legacyLevel: version == 1 ? 100000 + n : null),
  };
}

class CloudMaps {
  CloudMaps(this.cache, {this.legacyCache, this.get = _get});
  final Future<File> Function() cache;
  final Future<File> Function()? legacyCache;
  final Future<Uint8List> Function(Uri) get;

  // A damaged or stale cache must never mask a new download. On read-only
  // installations the verified maps still work for the current process.
  Future<Map<String, dynamic>?> load(String day) async {
    File? file;
    for (final (path, writable) in [
      (cache, true),
      if (legacyCache != null) (legacyCache!, false),
    ]) {
      try {
        final candidate = await path();
        if (await FileSystemEntity.isLink(candidate.path)) continue;
        if (writable) file = candidate;
        if (await candidate.exists()) {
          return await decodeCloudMaps(
              await _read(candidate.openRead(), _maxArchive), day);
        }
      } catch (_) {}
    }
    final name = '$day.json.gz';
    final path = 'maps/$name';
    final api = Uri.https(
        'api.github.com', '/repos/$_repo/contents/$path', {'ref': 'main'});
    final raw = Uri.https('raw.githubusercontent.com', '/$_repo/main/$path');
    for (final uri in [api, raw]) {
      try {
        var bytes = await get(uri);
        if (uri == api) {
          final payload = jsonDecode(utf8.decode(bytes));
          _check(payload['encoding'] == 'base64' && payload['name'] == name);
          bytes = base64Decode(
              (payload['content'] as String).replaceAll(RegExp(r'\s'), ''));
          _check(bytes.length == payload['size']);
        }
        final maps = await decodeCloudMaps(bytes, day, expectedVersion: 2);
        if (file != null) {
          try {
            await file.parent.create(recursive: true);
            final tmp = File('${file.path}.$pid.tmp');
            await tmp.create(exclusive: true);
            try {
              await tmp.writeAsBytes(bytes, flush: true);
              await tmp.rename(file.path);
            } finally {
              if (await tmp.exists()) await tmp.delete();
            }
          } on FileSystemException {
            // Leave the previous file intact if the rename failed.
          }
        }
        return maps;
      } catch (_) {
        // Includes a missing publication, an API rate limit or a bad payload.
      }
    }
    return null;
  }
}
