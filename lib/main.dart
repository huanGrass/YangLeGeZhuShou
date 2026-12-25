import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';
import 'cloud_maps.dart';
import 'failure.dart';
import 'frame_stability.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'engine.dart';
import 'game_hints.dart';
import 'home.dart';
import 'mobile.dart';
import 'pattern_preview.dart';
import 'preview.dart';
import 'project_link.dart';
import 'round.dart';
import 'planner.dart';
import 'session.dart';
import 'updates.dart';
import 'update_dialog.dart';

void main() => runApp(const TileApp());

Future<Directory> _dataFolder() async => Platform.isAndroid
    ? Directory((await images.invokeMethod<String>('dataFolder'))!).parent
    : Directory('${File(Platform.resolvedExecutable).parent.path}/data');

class TileApp extends StatelessWidget {
  const TileApp({super.key, this.grab, this.save});
  final CaptureFrame? grab;
  final SaveFrame? save;
  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        title: appName,
        theme: ThemeData(
            useMaterial3: true,
            colorScheme: ColorScheme.fromSeed(seedColor: green).copyWith(
                primary: green,
                onSurface: ink,
                surface: Colors.white,
                outline: line),
            fontFamily: Platform.isWindows ? 'Microsoft YaHei UI' : null,
            scaffoldBackgroundColor: const Color(0xfff3f6f1),
            filledButtonTheme: FilledButtonThemeData(
                style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 18),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14)))),
            outlinedButtonTheme: OutlinedButtonThemeData(
                style: OutlinedButton.styleFrom(
                    backgroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 18),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14))))),
        home: ReviewPage(grab: grab, save: save),
      );
}

typedef CaptureFrame = Future<ScanResult> Function(bool, Board?);

typedef SaveFrame = Future<String?> Function(ScanResult frame);

class ReviewPage extends StatefulWidget {
  const ReviewPage({super.key, required this.grab, this.save, this.cloud});
  final CaptureFrame? grab;
  final SaveFrame? save;
  final CloudMaps? cloud;
  @override
  State<ReviewPage> createState() => _ReviewState();
}

class _ReviewState extends State<ReviewPage> {
  final _hints = GameHints();
  bool _hasUpdate = false;
  final _updates = UpdateChecker(
      Platform.isAndroid
          ? Abi.current() == Abi.androidX64
              ? PackageTarget.x64
              : PackageTarget.arm64
          : PackageTarget.windows,
      () async => File('${(await _dataFolder()).path}/update-check.json'));
  late final _cloud = widget.cloud ??
      CloudMaps(() async =>
          File('${(await _dataFolder()).path}/cloud-map-v1.json.gz'));
  String? _syncDay;
  bool _syncing = false;
  Timer? _nextSync;

  Future<void> _syncMaps() async {
    final day = mapDay(DateTime.now());
    if (_syncing || _planner.cloudMaps?['date'] == day) return;
    _nextSync?.cancel();
    setState(() {
      _syncDay = day;
      _syncing = true;
      _planner.cloudMaps = null;
    });
    final maps = await _cloud.load(day);
    if (!mounted) return;
    _syncing = false;
    final now = DateTime.now().toUtc().add(const Duration(hours: 8));
    final midnight = DateTime.utc(now.year, now.month, now.day + 1);
    if (day != mapDay(DateTime.now())) return _syncMaps();
    setState(() => _planner.cloudMaps = maps);
    const retry = Duration(minutes: 30);
    final untilTomorrow = midnight.difference(now);
    _nextSync = Timer(
        maps == null && retry < untilTomorrow ? retry : untilTomorrow,
        _syncMaps);
    if (maps == null) return;
    await _sampling?.future;
    if (!mounted ||
        !_active ||
        _status['steps'] != 0 ||
        _status['outOfSync'] == true ||
        _status['cloudMap'] != null) return;
    await _adjust();
    if (mounted &&
        Platform.isAndroid &&
        _monitor &&
        _status['cloudMap'] != null) {
      await images.invokeMethod<void>('refreshOpening');
    }
  }

  void _mapDetails() {
    final maps = _planner.cloudMaps;
    if (maps == null) return;
    String info(String key) {
      final map = maps[key];
      return '${modes[map["mode"]]} · ${map["layout"].length} 个牌位';
    }

    showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
              title: const Text('今日云地图'),
              content: Text('${maps["date"]}（北京时间）\n\n'
                  '每日挑战　${info("daily")}\n大世界　　${info("world")}\n\n'
                  '从第二关开局识别，牌位一致时自动匹配。未匹配时继续使用本地记忆。'),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('知道了')),
              ],
            ));
  }

  Future<void> _checkAtStartup() async {
    try {
      final release = await _updates.atStartup();
      if (mounted && release != null && release.version > currentVersion) {
        setState(() => _hasUpdate = true);
      }
    } catch (_) {
      // Offline play should not show a network error on startup.
    }
  }

  void _checkUpdates() {
    showDialog<void>(
        context: context,
        builder: (_) => UpdateDialog(
              checker: _updates,
              openPage: (tag) => openProjectLink(
                  tag.isEmpty ? '/releases' : '/releases/tag/$tag'),
              onChecked: (available) {
                if (mounted) setState(() => _hasUpdate = available);
              },
            ));
  }

  final _planner =
      Planner(memoryOnly: Platform.environment.containsKey('FLUTTER_TEST'));
  String _rules = 'auto';
  Map<String, bool> _items = {for (final key in items.keys) key: true};
  Map<String, dynamic> _status = {};
  Board? _board;
  final _stability = FrameStability();
  Timer? _timer;
  Timer? _moveWait;
  Timer? _gameWait;
  bool get _reviewMove =>
      _monitor && !_mobilePaused && _active && _moveWait?.isActive == false;
  bool _manual = false, _monitor = false, _starting = false, _saving = false;
  bool _mobilePaused = false;
  String? _lastLiveWarning;
  int _version = 0, _limit = Platform.isAndroid ? 1 : 3;
  Completer<void>? _sampling;
  String _notice = '';
  FrameIssue? _issue;
  bool _accepted = false;
  bool _betweenBoards = false;
  bool get _intro => _status['intro'] == true;
  bool get _active => _board?.valid == true && _accepted && !_manual;
  bool _current(int version) => mounted && _monitor && version == _version;

  Future<void> _save() async {
    final frame = _issue?.frame;
    if (frame == null || _saving) return;
    setState(() => _saving = true);
    try {
      final location = await (widget.save ?? saveFailure)(frame);
      if (mounted && location != null) _message('异常截图已保存到$location');
    } catch (_) {
      if (mounted)
        _message(Platform.isWindows
            ? '保存失败，请检查工具目录的写入权限和可用空间。'
            : '保存失败，请检查可用空间后重试。');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _message(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<Map<String, dynamic>> _plan(Board b,
      [Map<String, dynamic> options = const {}]) async {
    // Also check on capture in case the device was asleep at midnight.
    if (_syncDay != null && _syncDay != mapDay(DateTime.now())) _syncMaps();
    return b.observed.isEmpty
        ? <String, dynamic>{}
        : await _planner.send(b, {
            'rules': _rules,
            if (_betweenBoards) 'returned': true,
            ...options,
          });
  }

  void _cancelMoveWait() {
    _moveWait?.cancel();
    _moveWait = null;
  }

  // Start on the service event, since Flutter may not paint while the game
  // is in front. The first off-board frame must not restart the countdown.
  void _setGameWaiting(bool waiting) {
    if (!waiting) {
      _gameWait?.cancel();
      _gameWait = null;
      return;
    }
    _gameWait ??= Timer(const Duration(seconds: 10), () {
      if (mounted) setState(() {});
    });
  }

  void _accept(Board b, Map<String, dynamic> result) {
    // A stationary board may never produce another scan. Give a slide time
    // to finish, then offer recovery without committing an ambiguous pick.
    if (result['awaitingMove'] != true ||
        _board?.client != b.client ||
        _status['verifiedSteps'] != result['verifiedSteps']) {
      _cancelMoveWait();
    }
    if (result['awaitingMove'] == true) {
      _moveWait ??= Timer(const Duration(seconds: 3), () {
        if (mounted) setState(() {});
      });
    }
    _board = b;
    _accepted = true;
    _status = result;
    _betweenBoards = _intro;
    if (_intro) _items = {for (final name in items.keys) name: true};
    final inventory = result['inventory'];
    if (inventory is Map) _items = Map<String, bool>.from(inventory);
    _notice = '';
  }

  Future<void> _adjust([Map<String, dynamic> options = const {}]) async {
    final requested = _board;
    if (_sampling != null) await _sampling!.future;
    if (!mounted ||
        _manual ||
        _sampling != null ||
        !_active ||
        _intro ||
        options.isNotEmpty && requested != _board) return;
    final b = _board!;
    final version = _version;
    _hints.clear();
    setState(() => _manual = true);
    try {
      final result = await _plan(b, options);
      if (mounted && version == _version) {
        if (b.observed.isNotEmpty) b.apply(result);
        _accept(b, result);
        final issue = FrameIssue.fromAdvice(b);
        _issue = issue?.withPixels(b, _issue?.frame?.pixels);
      }
    } catch (e) {
      if (mounted && version == _version) {
        _issue =
            FrameIssue.describe(e == 'patterns' ? 'patterns' : 'planner', b);
        _accepted = false;
      }
    } finally {
      if (mounted) setState(() => _manual = false);
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final testing = Platform.environment.containsKey('FLUTTER_TEST');
      if (!testing || widget.cloud != null) _syncMaps();
      if (!testing) _checkAtStartup();
    });
    if (Platform.isAndroid) {
      images.setMethodCallHandler((call) async {
        switch (call.method) {
          case 'liveStarted':
            _setGameWaiting(true);
            setState(() => _startSession());
          case 'liveStopped':
            _setGameWaiting(false);
            setState(() => _stopSession(call.arguments as String? ?? ''));
          case 'livePaused':
            if (_monitor) {
              setState(() {
                _cancelMoveWait();
                _version++;
                _mobilePaused = call.arguments == true;
                _setGameWaiting(!_mobilePaused);
                _notice = _mobilePaused ? '系统仍在共享屏幕，继续识别无需重新授权。' : '等待游戏牌面…';
              });
            }
          case 'liveWaiting':
            if (_monitor && !_manual && !_mobilePaused) {
              _setGameWaiting(true);
              setState(_waitForBoard);
            }
          case 'liveWarning':
            if (_monitor && !_mobilePaused && mounted) {
              setState(() => _lastLiveWarning = call.arguments as String);
            }
          case 'liveBank':
            if (_sampling != null) await _sampling!.future;
            return await _planner.templates() ?? Uint8List(0);
          case 'liveBoard':
            _setGameWaiting(false);
            return _liveFrame(call.arguments as Map);
        }
        return null;
      });
    }
  }

  @override
  void dispose() {
    _version++;
    _gameWait?.cancel();
    _cancelMoveWait();
    _timer?.cancel();
    _nextSync?.cancel();
    _hints.close();
    _planner.close();
    if (Platform.isAndroid) images.setMethodCallHandler(null);
    super.dispose();
  }

  void _startSession() {
    _version++;
    _lastLiveWarning = null;
    _mobilePaused = false;
    _monitor = true;
    _starting = false;
    _accepted = false;
    _stability.reset();
    _issue = null;
    _notice = '等待游戏牌面…';
  }

  void _stopSession([String reason = '']) {
    _version++;
    _cancelMoveWait();
    _mobilePaused = false;
    _timer?.cancel();
    _hints.close();
    _monitor = _starting = false;
    _stability.reset();
    _notice = reason;
    // Retain the last failed frame so the player can stop sharing before saving.
  }

  Future<void> _toggle() async {
    if (_starting) return;
    if (!Platform.isAndroid) {
      if (_monitor) {
        setState(() => _stopSession());
      } else {
        setState(_startSession);
        _timer =
            Timer.periodic(const Duration(milliseconds: 360), (_) => _grab());
        _grab();
      }
      return;
    }
    try {
      if (_monitor) {
        await images.invokeMethod('stopLive');
        return;
      }
      setState(() {
        _starting = true;
        _notice = '';
      });
      await _planner.templates();
      if (mounted) await images.invokeMethod('startLive');
    } catch (_) {
      if (mounted)
        setState(() {
          _starting = false;
          _notice = _monitor ? '请从系统通知栏停止共享。' : '启动失败，请检查悬浮窗和屏幕共享权限。';
        });
    }
  }

  Future<void> _resumeLive() async {
    try {
      await images.invokeMethod('resumeLive');
    } on PlatformException {
      if (mounted) _message('无法继续识别，请停止共享后重新启动。');
    }
  }

  Future<Map<String, dynamic>?> _liveFrame(Map packet) async {
    if (!_monitor || _mobilePaused || _manual || _sampling != null) return null;
    final version = _version;
    final done = _sampling = Completer<void>();
    Board? b;
    try {
      b = Board(jsonDecode(packet['json'] as String));
      FrameIssue? problem;
      Map<String, dynamic>? result;
      if (b.valid && b.observed.isNotEmpty) {
        try {
          // Wait before planning: an accepted pick updates the checkpoint.
          // The service invalidates this exact scan if the animation resumes.
          if (b.needsStackSettle(_board)) {
            final stable =
                await images.invokeMethod<bool>('stackStable', packet['id']);
            if (!_current(version) || stable != true) return null;
          }
          result = await _plan(b);
          if (!_current(version)) return null;
          b.apply(result);
          problem = FrameIssue.fromAdvice(b);
        } catch (e) {
          result = null;
          problem =
              FrameIssue.describe(e == 'patterns' ? 'patterns' : 'planner', b);
        }
      } else {
        problem = FrameIssue.describe(b.error, b);
      }
      if (!_current(version)) return null;
      if (problem != null) {
        // Android can stop emitting frames on a static screen. The service
        // waits for quiet and cancels this request if the image changes.
        Uint8List? pixels;
        try {
          pixels =
              await images.invokeMethod<Uint8List>('errorPixels', packet['id']);
        } on PlatformException {/* The captured image may already be closed. */}
        if (!_current(version) || pixels == null) return null;
        _issue = problem.withPixels(b, pixels);
        _notice = '';
      } else {
        _issue = null;
      }
      if (result == null) {
        _cancelMoveWait();
        _accepted = false;
        return {
          'marks': const [],
          'issue': problem?.title ?? '牌面识别失败',
          'detail': problem?.detail,
          'tip': '识别异常，请回助手查看',
          'y': b.trayY > 0 ? b.trayY - b.playWidth * .072 : b.height * .7
        };
      }
      _accept(b, result);
      final hints = mobileHints(b, _limit);
      return {
        ...hints,
        'count': b.tiles.length,
        if (result['intro'] == true) 'intro': true,
        if (problem != null) ...{
          'issue': problem.title,
          'detail': problem.detail
        },
        if (hints.isNotEmpty && result['outOfSync'] != true)
          'watch': mobileWatchAreas(b),
        'bank': await _planner.templates(),
      };
    } catch (_) {
      if (_current(version)) {
        _issue = FrameIssue.describe('scan', b);
        _accepted = false;
      }
      return null;
    } finally {
      _sampling = null;
      done.complete();
      if (mounted) setState(() {});
    }
  }

  // Leaving a board retires the overlay, not the confirmed game or its
  // checkpoint. No screen outside a game is made available for export.
  void _waitForBoard() {
    _cancelMoveWait();
    _hints.clear();
    _accepted = false;
    _stability.reset();
    _betweenBoards = true;
    _issue = null;
    _notice = '等待进入游戏，牌面稳定后自动继续。';
  }

  String get _messageText {
    if (_notice.isNotEmpty || !_monitor) return _notice;
    if (_reviewMove) return '请核对刚才的取牌。';
    if (_status['awaitingMove'] == true && _active) return '等待牌面稳定，自动核对取牌。';
    if (_status['outOfSync'] == true && _active) return '等待核对上一步';
    if (_issue != null && !_active) return '等待重新识别';
    if (_intro) return '第一关已跳过，等待第二关。';
    if (!_active) return '正在核对牌面…';
    if (_board!.best == null && _board!.advice['item'] == null) {
      return _board!.advice['risk'] as String? ?? '当前没有安全选择，请核对底槽和道具。';
    }
    if (Platform.isAndroid) return '正在监测牌面';
    return _hints.displayed ? '已在游戏中标记' : '切回游戏后显示标记';
  }

  void _settling() {
    _issue = null;
    _notice = '正在核对牌面…';
  }

  Future<void> _grab() async {
    if (!_monitor || _manual || _sampling != null) return;
    final version = _version;
    final done = _sampling = Completer<void>();
    final prior = (_messageText, _issue, _board);
    ScanResult? sample;
    var phase = 'scan';
    try {
      final previous = _active ? _board : null;
      final grab = widget.grab;
      final bank = grab == null ? await _planner.templates() : null;
      if (!_current(version)) return;
      final saved = _issue?.frame != null && _stability.readyForIssue;
      final f = sample = grab == null
          ? await capture(true, previous, bank, saved ? _stability : null)
          : await grab(true, previous);
      if (!_current(version)) return;
      final b = f.board;
      if (b.offBoard) {
        _waitForBoard();
        return;
      }
      if (saved && f.pixels == null && !_active) return;
      if (!b.valid) throw b.error.isEmpty ? 'board' : b.error;
      if (f.pixels != null) {
        _hints.clear();
        _accepted = false;
        _stability.observe('valid', b, f.pixels);
        if (!_stability.readyForMove ||
            (!_stability.readyForStack && b.needsStackSettle(_board))) {
          return _settling();
        }
        phase = 'planner';
        // A transient mismatch must not replace the confirmed board or show
        // recovery actions. Reuse its verdict only on the same position.
        final candidate = _stability.pending ?? b;
        if (_stability.pending == null) {
          final result = await _plan(b);
          if (!_current(version)) return;
          if (b.observed.isNotEmpty) b.apply(result);
        }
        final result = candidate.advice;
        final warning = result['issue'];
        if ((result['outOfSync'] == true && result['awaitingMove'] != true ||
                warning is String && warning.isNotEmpty) &&
            !_stability.readyForIssue) {
          _stability.pending = candidate;
          return _settling();
        }
        _accept(candidate, result);
        _issue = FrameIssue.fromAdvice(candidate)?.withPixels(b, f.pixels);
        if (_issue == null) _stability.reset();
      } else {
        if (!_active) return;
      }
      if (_intro || _status['outOfSync'] == true) {
        _hints.clear();
        return;
      }
      phase = 'overlay';
      await _hints.sync(_board!, b, _limit);
      if (!_current(version)) return;
      _notice = _hints.occluded ? '游戏盖住了标记，正在重试。' : '';
    } catch (e) {
      if (!_current(version)) return;
      _hints.clear();
      _cancelMoveWait();
      _accepted = false;
      final code = e is String ? e : phase;
      if (code == 'waiting') {
        _waitForBoard();
      } else if (code == 'window') {
        _waitForBoard();
        _notice = '等待游戏窗口，打开后自动继续。';
      } else if (code == 'focus') {
        _notice = '已暂停，切回游戏后继续。';
        _stability.reset();
      } else {
        if (phase == 'scan' && (sample != null || code != 'scan')) {
          _stability.observe(code, sample?.board, sample?.pixels);
          if (!_stability.readyForIssue) return _settling();
        } else if (phase == 'planner' && code == 'patterns') {
          if (!_stability.readyForIssue) return _settling();
        } else {
          _stability.reset();
        }
        final problem = FrameIssue.describe(code, sample?.board);
        // A persistent failure keeps exactly its first confirmed screenshot.
        if (_issue?.title != problem.title ||
            _issue?.detail != problem.detail ||
            _issue?.frame?.board.width != sample?.board.width ||
            _issue?.frame?.board.height != sample?.board.height ||
            _issue?.frame?.board.client != sample?.board.client ||
            _issue?.frame == null && sample?.pixels != null) {
          _issue = sample == null
              ? problem
              : problem.withPixels(sample.board, sample.pixels);
        }
        _notice = '';
      }
    } finally {
      _sampling = null;
      done.complete();
      if (mounted && prior != (_messageText, _issue, _board)) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) => AssistantHome(
        desktop: !Platform.isAndroid,
        running: _monitor,
        starting: _starting,
        notice: _messageText,
        showWaitingHelp: _gameWait?.isActive == false,
        lastWarning: _lastLiveWarning,
        onResume: _mobilePaused ? _resumeLive : null,
        stats: _status,
        cloudStatus: _syncing
            ? '云图同步中'
            : _planner.cloudMaps != null
                ? '云图已同步'
                : '重试同步',
        onCloud: _syncing
            ? null
            : _planner.cloudMaps != null
                ? _mapDetails
                : _syncMaps,
        inventory: _items,
        onToggle: _manual && !_monitor ? null : _toggle,
        rule: _rules,
        limit: _limit,
        onRule: _manual
            ? null
            : (v) {
                setState(() => _rules = v);
                _stability.reset();
                if (!_intro) _adjust();
              },
        onLimit: (v) {
          _hints.clear();
          setState(() => _limit = v);
        },
        onItem: _active && !_intro && _status['outOfSync'] != true
            ? (key) => _adjust({
                  'items': {..._items, key: !(_items[key] ?? true)}
                })
            : null,
        onReset: _manual || _intro || _status.isEmpty ? null : _resetRound,
        canFinish: _canFinish,
        patternCount: _planner.patternCount,
        onPreview: _manual ? null : _previewPatterns,
        onChangeSkin: _manual ? null : _changeSkin,
        onUpdates: _checkUpdates,
        hasUpdate: _hasUpdate,
        issue: _reviewMove
            ? FrameIssue(
                '还不能确定取走了哪张牌', '已确认的步数和道具记录已保留。确认牌面稳定后，点「接着本局」从当前牌面继续评分。')
            : _issue,
        saving: _saving,
        onSave: _save,
        recovery: _active &&
                _status['outOfSync'] == true &&
                (_status['awaitingMove'] != true || _reviewMove)
            ? _recovery()
            : null,
      );

  Widget _recovery() {
    final b = _board!;
    final newBoard = !_reviewMove &&
        b.hand.isEmpty &&
        !b.observed.any((c) => c['reserve'] == true);
    return Row(children: [
      if (newBoard) ...[
        Expanded(
            child: _command('按新局评分', () => _adjust({'newRound': true}),
                primary: true)),
        const SizedBox(width: 8)
      ],
      Expanded(
          child: _command('接着本局', () => _adjust({'resume': true}),
              primary: !newBoard))
    ]);
  }

  Future<void> _reset(
      {bool clearPatterns = false, bool victory = false}) async {
    if (_sampling != null) await _sampling!.future;
    if (!mounted || _manual) return;
    _hints.clear();
    _cancelMoveWait();
    _version++;
    _stability.reset();
    setState(() => _manual = true);
    try {
      await _planner
          .send(null, {'clearPatterns': clearPatterns, 'victory': victory});
      if (!mounted) return;
      _accepted = false;
      _betweenBoards = false;
      _issue = null;
      _board = null;
      _items = {for (final key in items.keys) key: true};
      _status = {};
      _notice = '';
    } catch (_) {
      _issue = FrameIssue.describe('planner', null);
    } finally {
      if (mounted) setState(() => _manual = false);
    }
  }

  Widget _fit(Widget child) => FittedBox(fit: BoxFit.scaleDown, child: child);

  Widget _command(String text, VoidCallback? call, {bool primary = false}) =>
      SizedBox(
          height: 32,
          child: TextButton(
              onPressed: call,
              style: TextButton.styleFrom(
                  backgroundColor: primary ? green : mint,
                  foregroundColor: primary ? Colors.white : green,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(9)),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap),
              child: _fit(Text(text,
                  style: const TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w600)))));
  bool get _canFinish =>
      !_intro && _board?.tiles.length == 1 && _board?.hand.length == 2;

  Future<void> _resetRound() async {
    if (_canFinish) {
      await _reset(victory: true);
      return;
    }
    final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
              title: const Text('清空本局？'),
              content: const Text('将清除本局断点和道具记录，保留地图记忆和本地图案。'),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text('取消')),
                FilledButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('清空本局')),
              ],
            ));
    if (ok == true && mounted) await _reset();
  }

  void _previewPatterns() {
    // Opening the preview can be the first read, before a round has started.
    final samples = _planner.templates().then((bank) {
      if (mounted) setState(() {});
      return bank;
    }, onError: (_) => null);
    showDialog<void>(
        context: context, builder: (_) => PatternPreview(samples: samples));
  }

  Future<void> _changeSkin() async {
    final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
                title: const Text('重新学习图案？'),
                content: const Text('清除旧图案和本局断点，保留跨局地图记忆。'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: const Text('取消')),
                  FilledButton(
                      onPressed: () => Navigator.pop(context, true),
                      child: const Text('重新学习'))
                ]));
    if (ok == true && mounted) await _reset(clearPatterns: true);
  }
}
