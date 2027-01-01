import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'bindings.dart';
import 'round.dart' show WindowKey, defaultWindow;

typedef HostFn = Pointer<Uint8> Function(Pointer<Uint8>, Pointer<Uint8>);
final _start = tileLibrary.lookupFunction<Pointer<Void> Function(),
    Pointer<Void> Function()>('tile_new');
final _stop = tileLibrary.lookupFunction<Void Function(Pointer<Void>),
    void Function(Pointer<Void>)>('tile_close');
final _step = tileLibrary.lookupFunction<
    Pointer<Uint8> Function(
        Pointer<Void>, Pointer<Uint8>, Pointer<NativeFunction<HostFn>>),
    Pointer<Uint8> Function(Pointer<Void>, Pointer<Uint8>,
        Pointer<NativeFunction<HostFn>>)>('tile_advise');

String _text(Pointer<Uint8> p) {
  if (p == nullptr) throw StateError('policy');
  int n = 0;
  while (n < 48 * 1024 * 1024 && p[n] != 0) {
    n++;
  }
  if (n >= 48 * 1024 * 1024) throw StateError('length');
  return utf8.decode(p.asTypedList(n));
}

Pointer<Uint8> _bytes(String text) {
  final b = utf8.encode(text);
  final p = allocateBuffer(b.length + 1);
  p.asTypedList(b.length + 1)
    ..setAll(0, b)
    ..[b.length] = 0;
  return p;
}

// Only application assets are executable. The strategy has no general file,
// process, network, input, or platform APIs.
class PolicyRuntime {
  PolicyRuntime(this.sources, this.dir);
  final Map<String, String> sources;
  final Directory? dir;
  Map<String, dynamic>? _cloudMaps;
  final _cloudChanged = <WindowKey>{};
  set cloudMaps(Map<String, dynamic>? maps) {
    _cloudMaps = maps;
    _cloudChanged.addAll(_contexts.keys);
    _cloudChanged.add(_window);
  }

  static final _safe =
      RegExp(r'^(manual-v1-\d{1,3}-[a-f0-9]{64}|round-v1|patterns-v1)\.json$');
  // Each QuickJS instance owns a game, a pending transition and an undo
  // history. The worker serializes all calls and shares the storage host.
  final _contexts = <WindowKey, Pointer<Void>>{};
  WindowKey _window = defaultWindow;
  static final _windowFile = RegExp(r'^round-v1-(\d+)-(-?\d+)\.json$');
  // A legacy unscoped checkpoint cannot be attributed to a Windows client.
  // Leave it alone and use it only for captures without a window identity.
  static String _checkpoint(WindowKey key) => key == defaultWindow
      ? 'round-v1.json'
      : 'round-v1-${key.pid}-${key.handle}.json';

  void selectWindow(WindowKey key) {
    _window = key;
  }

  String _physical(String name) {
    if (!_safe.hasMatch(name)) throw ArgumentError('file');
    return name == 'round-v1.json' ? _checkpoint(_window) : name;
  }

  String? warning;
  final _volatile = <String, String>{};
  final _removed = <String>{};
  bool _writeFailed = false;
  File _file(String name) {
    if (!_safe.hasMatch(name) && !_windowFile.hasMatch(name)) {
      throw ArgumentError('file');
    }
    final f = File('${dir!.path}${Platform.pathSeparator}$name');
    if (FileSystemEntity.isLinkSync(f.path)) throw ArgumentError('link');
    return f;
  }

  bool exists(String name) {
    final path = _physical(name);
    return _volatile.containsKey(path) ||
        (dir != null && !_removed.contains(path) && _file(path).existsSync());
  }

  // Pattern IDs are shared by all windows, including closed contexts
  // which have not replayed their saved observations yet.
  bool get hasSavedRounds {
    bool checkpoint(String name) =>
        !_removed.contains(name) &&
        (name == 'round-v1.json' || _windowFile.hasMatch(name));
    if (_volatile.keys.any(checkpoint)) return true;
    try {
      return dir != null &&
          dir!.existsSync() &&
          dir!
              .listSync(followLinks: false)
              .any((f) => checkpoint(f.uri.pathSegments.last));
    } on FileSystemException {
      return true;
    }
  }

  String read(String name) {
    name = _physical(name);
    if (_volatile.containsKey(name)) return _volatile[name]!;
    final f = _file(name);
    if (f.lengthSync() > 12 * 1024 * 1024) throw StateError('large');
    return f.readAsStringSync();
  }

  void forget(String name) => _forget(_physical(name));

  void _forget(String name) {
    _volatile.remove(name);
    _removed.add(name);
    if (dir == null) return;
    try {
      final f = _file(name);
      if (f.existsSync()) f.deleteSync();
    } on FileSystemException {
      warning = '无法更新本地断点';
    }
  }

  void forgetWindow(WindowKey key) {
    closeRound(key);
    _forget(_checkpoint(key));
  }

  // Only a live HWND with the same owner can resume a window checkpoint.
  // Include windows not yet revisited since the assistant was restarted.
  void pruneWindows(bool Function(WindowKey) isOpen) {
    final names = _volatile.keys.where(_windowFile.hasMatch).toSet();
    try {
      if (dir != null && dir!.existsSync()) {
        for (final f in dir!.listSync(followLinks: false).whereType<File>()) {
          final name = f.uri.pathSegments.last;
          if (_windowFile.hasMatch(name)) names.add(name);
        }
      }
    } on FileSystemException {
      warning = '无法读取本地断点';
    }
    for (final name in names) {
      final match = _windowFile.firstMatch(name)!;
      final pid = int.tryParse(match[1]!);
      final handle = int.tryParse(match[2]!);
      if (pid != null &&
          handle != null &&
          !isOpen((handle: handle, pid: pid))) {
        _forget(name);
      }
    }
  }

  void save(String name, String text) {
    name = _physical(name);
    if (text.length > 12 * 1024 * 1024) throw ArgumentError('file');
    _removed.remove(name);
    if (dir != null && !_writeFailed) {
      try {
        dir!.createSync(recursive: true);
        final f = _file(name);
        final tmp = File('${f.path}.$pid.tmp');
        if (FileSystemEntity.isLinkSync(tmp.path))
          throw const FileSystemException();
        tmp.writeAsStringSync(text, flush: true);
        tmp.renameSync(f.path);
        return;
      } on FileSystemException {
        _writeFailed = true;
        warning = '工具目录不可写，本次学习仅在内存中保留';
      }
    }
    _volatile[name] = text;
  }

  Object? _request(String op, String value) {
    switch (op) {
      case 'cloud':
        return _cloudMaps;
      case 'module':
        return sources[value]!;
      case 'sha256':
        return sha256.convert(utf8.encode(value)).toString();
      case 'length':
        return utf8.encode(value).length;
      case 'list':
        final names = _volatile.keys.where(_safe.hasMatch).toSet();
        if (dir != null && dir!.existsSync()) {
          for (final f in dir!.listSync(followLinks: false).whereType<File>()) {
            final name = f.uri.pathSegments.last;
            if (_safe.hasMatch(name) && !_removed.contains(name))
              names.add(name);
          }
        }
        return names.toList()..sort();
      case 'read':
        return read(value);
      case 'size':
        return utf8.encode(read(value)).length;
      case 'exists':
        return exists(value);
      case 'save':
        final n = value.indexOf('\n');
        save(value.substring(0, n), value.substring(n + 1));
        return true;
      default:
        throw ArgumentError('operation');
    }
  }

  Pointer<Uint8> _host(Pointer<Uint8> op, Pointer<Uint8> input) {
    try {
      final key = _text(op), value = _text(input);
      return _bytes(
          key == 'source' ? sources[value]! : jsonEncode(_request(key, value)));
    } catch (_) {
      return nullptr;
    }
  }

  Map<String, dynamic> evaluate(Map<String, dynamic> observation) {
    final ptr = _contexts.putIfAbsent(_window, _start);
    final host = NativeCallable<HostFn>.isolateLocal(_host);
    final msg = _bytes(jsonEncode({
      ...observation,
      if (_window != defaultWindow) 'windowed': true,
      if (_cloudChanged.remove(_window)) 'cloudChanged': true,
    }));
    Pointer<Uint8> out = nullptr;
    try {
      out = _step(ptr, msg, host.nativeFunction);
      final value = _text(out);
      if (value.startsWith('!')) throw StateError(value);
      return jsonDecode(value);
    } finally {
      releaseBuffer(out);
      releaseBuffer(msg);
      host.close();
    }
  }

  void closeRound([WindowKey? window]) {
    final key = window ?? _window;
    final ptr = _contexts.remove(key);
    if (ptr != null && ptr != nullptr) _stop(ptr);
    _cloudChanged.remove(key);
  }

  void close() {
    for (final key in _contexts.keys.toList()) {
      closeRound(key);
    }
  }
}
