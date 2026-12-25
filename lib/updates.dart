import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:pub_semver/pub_semver.dart';

const appName = '羊了个助手';
const appVersion = '1.0.10';
final currentVersion = Version.parse(appVersion);
const repository = 'huanGrass/YangLeGeZhuShou';
const projectUrl = 'https://github.com/$repository';
const releasesUrl = '$projectUrl/releases';
final _feed = Uri.https(
    'api.github.com', '/repos/$repository/releases', {'per_page': '100'});

enum PackageTarget {
  windows('Windows x64'),
  arm64('Android ARM64'),
  x64('Android x86_64');

  const PackageTarget(this.label);
  final String label;

  bool accepts(String name, Version version) {
    final file = name.toLowerCase();
    final v = version.toString().toLowerCase();
    // Match full installers only, never a patch, source archive or the
    // other architecture. Support both historical and native build names.
    final prefixes = [
      'yanglegezhushou-$v',
      'tilesnapshot-$v',
      'tile-snapshot-v$v',
      'tile-snapshot-$v'
    ];
    if (this == windows) {
      return prefixes
          .any((p) => file == '$p-x64.zip' || file == '$p-win-x64.zip');
    }
    final abi = this == arm64 ? 'arm64-v8a' : 'x86_64';
    return file == 'app-$abi-release.apk' ||
        prefixes.any(
            (p) => file == '$p-android-$abi.apk' || file == '$p-android.apk');
  }
}

class AppRelease {
  const AppRelease(this.tag, this.version, this.file);
  final String tag;
  final Version version;
  final String file;

  Uri get page => Uri.parse('$releasesUrl/tag/$tag');

  static AppRelease? parse(Object? tag, Object? file, PackageTarget target) {
    if (tag is! String ||
        file is! String ||
        tag.length > 100 ||
        !RegExp(r'^v?[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9a-zA-Z.-]+)?$')
            .hasMatch(tag)) {
      return null;
    }
    try {
      final v = Version.parse(tag.startsWith('v') ? tag.substring(1) : tag);
      if (!target.accepts(file, v)) return null;
      return AppRelease(tag, v, file);
    } on FormatException {
      return null;
    }
  }
}

AppRelease? selectRelease(
    Object? payload, PackageTarget target, Version installed) {
  if (payload is! List) throw const FormatException();
  AppRelease? best;
  for (final row in payload) {
    if (row is! Map ||
        row['draft'] != false ||
        row['assets'] is! List ||
        (!installed.isPreRelease && row['prerelease'] != false)) continue;
    for (final asset in row['assets']) {
      if (asset is! Map || asset['state'] != 'uploaded') continue;
      final item = AppRelease.parse(row['tag_name'], asset['name'], target);
      if (item == null ||
          (!installed.isPreRelease && item.version.isPreRelease)) continue;
      if (best == null || item.version > best.version) best = item;
    }
  }
  return best;
}

typedef ReleaseResponse = ({
  int status,
  String body,
  String? location,
  bool rateLimited,
});

// The public release page stays available when GitHub's API quota is
// exhausted. Never follow a redirect or trust a download URL from HTML.
Future<Object?> readReleaseFeed(
    Future<ReleaseResponse> Function(Uri) get) async {
  final api = await get(_feed);
  if (api.status == 200) return jsonDecode(api.body);
  final failure = HttpException('GitHub ${api.status}');
  if (api.status != 429 && !(api.status == 403 && api.rateLimited)) {
    throw failure;
  }
  final latest = Uri.parse('$releasesUrl/latest');
  final page = await get(latest);
  if (page.status != 302 || page.location == null) throw failure;
  final location = latest.resolve(page.location!);
  final tag = location.pathSegments.lastOrNull;
  if (tag == null ||
      !RegExp(r'^v\d+\.\d+\.\d+$').hasMatch(tag) ||
      location.toString() != '$releasesUrl/tag/$tag') throw failure;
  final assets = await get(Uri.parse('$releasesUrl/expanded_assets/$tag'));
  if (assets.status != 200) throw failure;
  final prefix = RegExp.escape('/$repository/releases/download/$tag/');
  final links = RegExp('\\bhref="${prefix}([A-Za-z0-9._-]+)"');
  final files = <String>{};
  for (final match in links.allMatches(assets.body)) {
    final name = match.group(1)!;
    if (PackageTarget.values
        .any((t) => AppRelease.parse(tag, name, t) != null)) {
      files.add(name);
    }
  }
  if (files.isEmpty) throw failure;
  return [
    {
      'tag_name': tag,
      'draft': false,
      'prerelease': false,
      'assets': [
        for (final file in files) {'name': file, 'state': 'uploaded'}
      ],
    }
  ];
}

Future<Object?> fetchReleases() async {
  final client = HttpClient()..userAgent = 'YangLeGeZhuShou-UpdateChecker';
  Future<ReleaseResponse> read(Uri uri) async {
    final request = await client.getUrl(uri);
    request.followRedirects = false;
    request.headers.set(HttpHeaders.acceptHeader,
        uri == _feed ? 'application/vnd.github+json' : 'text/html');
    final response = await request.close();
    final bytes = <int>[];
    await for (final chunk in response) {
      if (bytes.length + chunk.length > 4 * 1024 * 1024) {
        throw const FormatException();
      }
      bytes.addAll(chunk);
    }
    return (
      status: response.statusCode,
      body: response.statusCode == 200 ? utf8.decode(bytes) : '',
      location: response.headers.value(HttpHeaders.locationHeader),
      rateLimited: response.headers.value('x-ratelimit-remaining') == '0' ||
          response.headers.value(HttpHeaders.retryAfterHeader) != null,
    );
  }

  try {
    return await readReleaseFeed(read).timeout(const Duration(seconds: 10));
  } finally {
    client.close(force: true);
  }
}

/// Once per day at startup. Manual checks always bypass the disk cache.
/// Only the timestamp, package name and release tag are stored locally.
class UpdateChecker {
  UpdateChecker(this.target, this.cache, {this.fetch = fetchReleases});
  final PackageTarget target;
  final Future<File> Function() cache;
  final Future<Object?> Function() fetch;
  Future<AppRelease?>? _inFlight;

  Future<AppRelease?> atStartup() async {
    try {
      final data = jsonDecode(await (await cache()).readAsString());
      final age = DateTime.now().difference(DateTime.parse(data['checked']));
      if (!age.isNegative &&
          age < const Duration(days: 1) &&
          data['target'] == target.name &&
          data['installed'] == appVersion) {
        if (data['tag'] == null) return null;
        final saved = AppRelease.parse(data['tag'], data['file'], target);
        if (saved != null) return saved;
      }
    } catch (_) {
      // Missing, read-only or damaged caches cannot block a check.
    }
    return check();
  }

  Future<AppRelease?> check() =>
      _inFlight ??= _request().whenComplete(() => _inFlight = null);

  Future<AppRelease?> _request() async {
    final latest = selectRelease(await fetch(), target, currentVersion);
    try {
      final path = await cache();
      await path.parent.create(recursive: true);
      await path.writeAsString(jsonEncode({
        'checked': DateTime.now().toUtc().toIso8601String(),
        'target': target.name,
        'installed': appVersion,
        'tag': latest?.tag,
        'file': latest?.file,
      }));
    } catch (_) {
      // Update checks still work in a read-only portable installation.
    }
    return latest;
  }
}
