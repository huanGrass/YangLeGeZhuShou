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

// Only pass validated geometry and map metadata into the planner. Face IDs
// in the publisher's counts are unrelated to the local image bank.
Map<String, dynamic> _validate(Map data, int level) {
  final slots = data['slots'] as List;
  _check(data['level'] == level &&
      slots.isNotEmpty &&
      slots.length <= 2048 &&
      slots.length % 3 == 0);
  final layout = <List<Object>>[];
  var edges = 0;
  for (final slot in slots) {
    _check(slot is List && slot.length == 4 && slot.every((v) => v is int));
    final int x = slot[0], y = slot[1], z = slot[2], region = slot[3];
    _check(x >= 0 &&
        x <= 1024 &&
        y >= 0 &&
        y <= 1024 &&
        z > 0 &&
        z <= 2048 &&
        region >= 1 &&
        region <= 3);
    final above = <int>[];
    for (var i = 0; i < layout.length; i++) {
      final other = slots[i];
      _check(other[2] >= z);
      if ((x - other[0]).abs() < 8 && (y - other[1]).abs() < 8) {
        _check(other[2] > z && ++edges <= 65536);
        above.add(i);
      }
    }
    layout.add([x, y, region == 2, above]);
  }
  final colors = data['colorSlots'] as List,
      bolts = data['lightningSlots'] as List;
  final special = [...colors, ...bolts];
  _check(colors.length <= 24 &&
      special.toSet().length == special.length &&
      special.every((i) => i is int && i >= 0 && i < slots.length));
  final counts = data['counts'] as Map, pool = data['colorPool'] as Map;
  _check(_total(counts, maxFace: 17) == slots.length &&
      counts.values.every((n) => n % 3 == 0) &&
      _total(pool, maxFace: 16) == colors.length &&
      pool.keys.every((k) => pool[k] <= (counts[k] ?? 0)));
  final int random = data['lightningInPool'], goal = data['collectCount'];
  final gold = random + bolts.length;
  _check(random >= 0 &&
      gold == (counts['17'] ?? 0) &&
      (gold > 0 ? goal > 0 && goal <= gold && colors.isEmpty : goal == 0));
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
    // Keep the fixed positions and the undealt pool out of the planner.
    if (gold > 0) 'lightningAllowance': gold - goal,
  };
}

Future<Map<String, dynamic>> decodeCloudMaps(
    Uint8List bytes, String day) async {
  _check(bytes.length <= _maxArchive &&
      bytes.length > 2 &&
      bytes[0] == 0x1f &&
      bytes[1] == 0x8b);
  final raw = await _read(
      Stream<List<int>>.value(bytes).transform(gzip.decoder), 256 * 1024);
  final data = jsonDecode(utf8.decode(raw));
  _check(data['version'] == 1 && data['date'] == day);
  final n = int.parse(day.substring(8));
  return {
    'date': day,
    'daily': _validate(data['daily'], 90000 + n),
    'world': _validate(data['world'], 100000 + n),
  };
}

class CloudMaps {
  CloudMaps(this.cache, {this.get = _get});
  final Future<File> Function() cache;
  final Future<Uint8List> Function(Uri) get;

  // A damaged or stale cache must never mask a new download. On read-only
  // installations the verified maps still work for the current process.
  Future<Map<String, dynamic>?> load(String day) async {
    File? file;
    try {
      file = await cache();
      if (await FileSystemEntity.isLink(file.path)) {
        file = null;
      } else if (await file.exists()) {
        return await decodeCloudMaps(
            await _read(file.openRead(), _maxArchive), day);
      }
    } catch (_) {}
    final name = '$day.json.gz';
    final api = Uri.https(
        'api.github.com', '/repos/$_repo/contents/$name', {'ref': 'main'});
    final raw = Uri.https('raw.githubusercontent.com', '/$_repo/main/$name');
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
        final maps = await decodeCloudMaps(bytes, day);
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
