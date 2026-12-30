import 'dart:ffi';
import 'dart:isolate';

import 'bindings.dart';
import 'round.dart' show WindowKey;

final _owner =
    tileLibrary.lookupFunction<Uint32 Function(Int64), int Function(int)>(
        'tile_window_owner');

bool windowIsOpen(WindowKey key) =>
    key.pid != 0 && _owner(key.handle) == key.pid;

final _access = tileLibrary.lookupFunction<
    Int32 Function(Int64, Uint32, Pointer<Int32>),
    int Function(int, int, Pointer<Int32>)>('tile_window_access');

class ProcessAccess {
  const ProcessAccess(this.integrity, this.elevated, this.error);
  final int integrity, elevated, error;

  bool get known => error == 0 && integrity >= 0 && elevated >= 0;
  String get label {
    if (!known) return error == 0 ? '未知' : '查询失败（Win32 $error）';
    final level = switch (integrity) {
      >= 0x4000 => '系统',
      >= 0x3000 => '高',
      >= 0x2000 => '中',
      >= 0x1000 => '低',
      _ => '不受信任',
    };
    return '${elevated == 1 ? "已提升" : "未提升"}（$level，RID $integrity）';
  }
}

class WindowAccess {
  const WindowAccess(this.assistant, this.game);
  final ProcessAccess assistant, game;

  bool get gameIsHigher =>
      game.known &&
      assistant.known &&
      game.elevated == 1 &&
      assistant.elevated == 0 &&
      game.integrity >= 0x3000 &&
      assistant.integrity < 0x3000;

  String get summary => '助手权限 ${assistant.label}\n游戏权限 ${game.label}';
}

// Null means the window closed or changed owners during the query. Failure
// to read a token is distinct and has its own Win32 error in ProcessAccess.
WindowAccess? readWindowAccess(WindowKey key) {
  final buffer = allocateBuffer(6 * sizeOf<Int32>());
  try {
    final values = buffer.cast<Int32>();
    if (_access(key.handle, key.pid, values) != 1) return null;
    ProcessAccess read(int i) =>
        ProcessAccess(values[i], values[i + 1], values[i + 2].toUnsigned(32));
    return WindowAccess(read(0), read(3));
  } finally {
    releaseBuffer(buffer);
  }
}

typedef GameWindow = ({
  int handle,
  int pid,
  String title,
  int width,
  int height,
  int x,
  int y,
});

// Mirrors WindowEntry in capture_win.cpp. Only copied metadata leaves the
// isolate, and only the handle and owning PID are used for capture.
final class _WindowEntry extends Struct {
  @Int64()
  external int handle;
  @Uint32()
  external int pid;
  @Int32()
  external int width;
  @Int32()
  external int height;
  @Int32()
  external int x;
  @Int32()
  external int y;
  @Array(256)
  external Array<Uint16> title;

  GameWindow copy() => (
        handle: handle,
        pid: pid,
        title: String.fromCharCodes(
            [for (var i = 0; i < 256 && title[i] != 0; i++) title[i]]),
        width: width,
        height: height,
        x: x,
        y: y,
      );
}

final _list = tileLibrary.lookupFunction<
    Int32 Function(Pointer<_WindowEntry>, Int32),
    int Function(Pointer<_WindowEntry>, int)>('tile_list_windows');

Future<List<GameWindow>> listGameWindows() => Isolate.run(() {
      var capacity = 64;
      while (true) {
        final buffer = allocateBuffer(sizeOf<_WindowEntry>() * capacity);
        try {
          final entries = buffer.cast<_WindowEntry>();
          final count = _list(entries, capacity);
          if (count < 0) throw StateError('EnumWindows');
          if (count <= capacity) {
            return [for (var i = 0; i < count; i++) entries[i].copy()];
          }
          capacity = count * 2;
        } finally {
          releaseBuffer(buffer);
        }
      }
    });
