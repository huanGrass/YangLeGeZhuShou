// Prepare an offline benchmark from the same validated map as the app.
// Only positions and anonymous counts are available. The simulator shuffles
// the plain and rotating populations independently for every new deal.
import 'dart:convert';
import 'dart:io';

import '../../lib/cloud_maps.dart';

Map<String, dynamic> fixture(Map<String, dynamic> map) {
  final List slots = map['layout'];
  final supply = map['supply'];
  final pairs = List<List<int>>.from(supply['quotas']);
  // Layer numbers are absent in v2. Only the relative order of overlapping
  // cards matters to the simulator. The archive is already top to bottom.
  final result = <String, dynamic>{
    'slots': [
      for (final (i, s) in slots.indexed)
        [s[0], s[1], slots.length - i, s[2] ? 2 : 1]
    ],
    'quotas': pairs,
    if (map.containsKey('reviewV1')) 'reviewV1': map['reviewV1'],
  };
  if (map['mode'] == 'ordinary') return result;
  final fixed = List.filled(slots.length, 0);
  final free = <int>[];
  final colors = (map['colors'] as List).cast<int>();
  var next = 0;
  for (final (i, pair) in pairs.indexed) {
    final [total, rotating] = pair;
    if (rotating != 0 && rotating != 3) {
      throw const FormatException('Expected one triple per rotating symbol');
    }
    for (var j = 0; j < rotating; j++) {
      fixed[colors[next++]] = i + 1;
    }
    free.addAll(List.filled(total - rotating, i + 1));
  }
  final bolts = supply['lightning'];
  if (bolts != null) {
    // Keep legacy ten-bolt fixture digests stable.
    if (bolts['goal'] != 10) result['lightningGoal'] = bolts['goal'];
    for (final i in bolts['fixed']) {
      fixed[i] = 17;
    }
    free.addAll(List.filled(bolts['random'], 17));
  }
  return {...result, 'base': fixed, 'free': free};
}

Future<void> main(List<String> args) async {
  if (args.length != 2) {
    throw ArgumentError('archive.dart YYYY-MM-DD.json.gz catalog.json');
  }
  final input = File(args.first);
  final name = input.uri.pathSegments.last;
  final day = RegExp(r'^(\d{4}-\d{2}-\d{2})\.json\.gz$').firstMatch(name)?[1];
  if (day == null) throw ArgumentError('Expected YYYY-MM-DD.json.gz');
  final maps = await decodeCloudMaps(await input.readAsBytes(), day);
  final suffix = day.substring(8);
  if (maps['daily']['mode'] != 'ordinary') {
    throw const FormatException('Expected ordinary daily layout');
  }
  final world = maps['world'];
  final prefix = switch (world['mode']) {
    'color' => 'c',
    'gold' => 'g',
    _ => '1000',
  };
  final catalog = {
    '900$suffix': fixture(maps['daily']),
    '$prefix$suffix': fixture(world),
  };
  final output = File(args.last);
  await output.create(exclusive: true);
  await output.writeAsString(jsonEncode(catalog));
  stdout.writeln('$day  ${catalog.keys.join('  ')}');
}
