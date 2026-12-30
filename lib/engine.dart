import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'round.dart';
import 'frame_stability.dart';
import 'game_window.dart';
import 'bindings.dart';

export 'round.dart' show ScanResult;

const maxInput = 24 * 1024 * 1024;
const _limit = 48 * 1024 * 1024;
const _originBytes = 7 * 8;
final _scan = tileLibrary.lookupFunction<
    Pointer<Uint8> Function(
        Pointer<Uint8>, Int32, Int32, Pointer<Uint8>, Int32),
    Pointer<Uint8> Function(
        Pointer<Uint8>, int, int, Pointer<Uint8>, int)>('tile_scan_known');
final _capture = tileLibrary.lookupFunction<
    Int32 Function(Pointer<Uint8>, Int32, Int32, Pointer<Int64>, Int64, Uint32),
    int Function(Pointer<Uint8>, int, int, Pointer<Int64>, int,
        int)>('tile_capture_checked');

// Keep the order in sync with captureSource in native/capture_win.cpp.
enum CaptureStage {
  none('取图'),
  hung('窗口未响应'),
  bounds('GetClientRect'),
  context('CreateCompatibleDC'),
  bitmap('CreateDIBSection'),
  select('SelectObject'),
  print('PrintWindow 未返回画面'),
  resized('取图时窗口发生变化'),
  blank('返回黑屏或白屏');

  const CaptureStage(this.label);
  final String label;
}

class WindowCaptureFailure implements Exception {
  const WindowCaptureFailure(this.window, this.access, this.stage,
      {this.error = 0, this.first = -1, this.retry = -1, this.blankBoard});
  final WindowKey window;
  final WindowAccess access;
  final CaptureStage stage;
  final int error, first, retry;
  final Board? blankBoard;

  bool get possiblePermissionIssue =>
      access.gameIsHigher &&
      (stage == CaptureStage.print ||
          stage == CaptureStage.blank ||
          stage == CaptureStage.bounds && error == 5);

  String get facts {
    String result(int value) => switch (value) {
          -3 => '画面为空',
          -2 => '返回画面',
          0 => '失败，未提供错误码',
          _ => '失败，Win32 $value',
        };
    return [
      access.summary,
      '取图阶段 ${stage.label}${error == 0 ? "" : "（Win32 $error）"}',
      if (first != -1) 'PrintWindow 首次${result(first)}',
      if (retry != -1) 'PrintWindow 重试${result(retry)}',
    ].join('\n');
  }
}

Never _captureFailure(Pointer<Int64> origin, bool selected, [Board? blank]) {
  final key = (handle: origin[0], pid: origin[2]);
  final access = readWindowAccess(key);
  if (access == null) throw selected ? 'closed' : 'window';
  throw WindowCaptureFailure(key, access,
      blank == null ? CaptureStage.values[origin[3]] : CaptureStage.blank,
      error: origin[4], first: origin[5], retry: origin[6], blankBoard: blank);
}

Board _read(Pointer<Uint8> input, int w, int h, Uint8List? bank,
    {Pointer<Int64>? origin, int selectedPid = 0}) {
  Pointer<Uint8> refs = nullptr;
  final Pointer<Uint8> json;
  try {
    if (bank != null && bank.isNotEmpty) {
      refs = allocateBuffer(bank.length);
      refs.asTypedList(bank.length).setAll(0, bank);
    }
    json = _scan(input, w, h, refs, bank?.length ?? 0);
  } finally {
    releaseBuffer(refs);
  }
  if (json == nullptr) throw 'scan';
  try {
    int n = 0;
    while (n < 262144 && json[n] != 0) {
      n++;
    }
    if (n == 262144) throw 'scan';
    final data = jsonDecode(utf8.decode(json.asTypedList(n)));
    if (data['patterns'] == null) throw 'scan';
    return Board(data,
        client: origin?[0] ?? 0,
        capturedAt: origin?[1] ?? 0,
        ownerPid: origin?[2],
        selectedPid: selectedPid);
  } finally {
    releaseBuffer(json);
  }
}

Board analyze(Uint8List rgba, int w, int h, [Uint8List? bank]) {
  if (w <= 0 || h <= 0 || w * h * 4 != rgba.length) throw 'size';
  final p = allocateBuffer(rgba.length);
  try {
    p.asTypedList(rgba.length).setAll(0, rgba);
    return _read(p, w, h, bank);
  } finally {
    releaseBuffer(p);
  }
}

Future<ScanResult> capture(bool automatic, Board? last,
        [Uint8List? bank, FrameStability? savedFailure, GameWindow? window]) =>
    Isolate.run(() {
      final p = allocateBuffer(_limit);
      try {
        final origin = (p + (_limit - _originBytes)).cast<Int64>();
        final code = _capture(p, _limit - _originBytes, automatic ? 1 : 0,
            origin, window?.handle ?? 0, window?.pid ?? 0);
        if (code == -3) _captureFailure(origin, window != null);
        if (code != 0)
          throw const {
                -1: 'window',
                -2: 'focus',
                -4: 'size',
                -5: 'waiting',
                -6: 'closed'
              }[code] ??
              'grab';
        final w = p.cast<Int32>()[0], h = p.cast<Int32>()[1];
        if (w < 1 || h < 1 || w * h * 4 + 8 > _limit - _originBytes)
          throw 'size';
        final data = p + 8;
        Board board;
        try {
          board = _read(data, w, h, bank,
              origin: origin, selectedPid: window?.pid ?? 0);
        } catch (_) {
          board = Board({
            'w': w,
            'h': h,
            'trayY': 0,
            'cards': [],
            'hand': [],
            'error': 'scan'
          },
              client: origin[0],
              ownerPid: origin[2],
              selectedPid: window?.pid ?? 0);
        }
        if (board.error == 'blank')
          _captureFailure(origin, window != null, board);
        // A persistent failure already has a full-resolution sample in memory.
        final duplicate = savedFailure != null
            ? savedFailure.matchesSavedFailure(
                board, data.asTypedList(w * h * 4))
            : last != null && last.sameAs(board);
        return (
          board: board,
          pixels: duplicate || board.offBoard
              ? null
              : Uint8List.fromList(data.asTypedList(w * h * 4))
        );
      } finally {
        releaseBuffer(p);
      }
    });

Future<ui.Image> render(ScanResult frame) {
  final c = Completer<ui.Image>();
  ui.decodeImageFromPixels(frame.pixels!, frame.board.captureWidth,
      frame.board.captureHeight, ui.PixelFormat.rgba8888, c.complete);
  return c.future;
}

Future<(Board, ui.Image)> decode(Uint8List bytes, [Uint8List? bank]) async {
  if (bytes.isEmpty || bytes.length > maxInput) throw 'size';
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      if (descriptor.width * descriptor.height > 24000000) throw 'size';
      final codec = await descriptor.instantiateCodec(
          targetWidth: descriptor.width > 1280 ? 1280 : null);
      try {
        final image = (await codec.getNextFrame()).image;
        try {
          final w = image.width, h = image.height;
          final raw = await image.toByteData(
              format: ui.ImageByteFormat.rawStraightRgba);
          if (raw == null) throw 'open';
          final rgba =
              raw.buffer.asUint8List(raw.offsetInBytes, raw.lengthInBytes);
          final b = await Isolate.run(() => analyze(rgba, w, h, bank));
          return (b, image);
        } catch (_) {
          image.dispose();
          rethrow;
        }
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
    }
  } finally {
    buffer.dispose();
  }
}
