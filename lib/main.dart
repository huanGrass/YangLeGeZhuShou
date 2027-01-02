import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';
import 'cloud_maps.dart';
import 'diagnostic.dart';
import 'failure.dart';
import 'frame_stability.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'engine.dart';
import 'game_hints.dart';
import 'game_window.dart';
import 'home.dart';
import 'live_timing.dart' show LiveTiming, LiveTrace;
import 'mobile.dart';
import 'pattern_preview.dart';
import 'preview.dart';
import 'project_link.dart';
import 'round.dart';
import 'planner.dart';
import 'session.dart';
import 'updates.dart';
import 'update_dialog.dart';
import 'window_picker.dart';

void main() => runApp(const TileApp());

Future<Directory> _dataFolder() async => (await memoryFolder()).parent;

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
  const ReviewPage(
      {super.key,
      required this.grab,
      this.save,
      this.cloud,
      this.live,
      this.loadWindows = listGameWindows,
      this.windowAccess,
      this.hints,
      this.planner});
  final CaptureFrame? grab;
  final SaveFrame? save;
  final CloudMaps? cloud;
  final MethodChannel? live;
  final Future<List<GameWindow>> Function() loadWindows;
  final WindowAccess? Function(WindowKey)? windowAccess;
  final Planner? planner;
  final GameHints? hints;
  @override
  State<ReviewPage> createState() => _ReviewState();
}

class _ReviewState extends State<ReviewPage> {
  late final _hints = widget.hints ?? GameHints();
  GameWindow? _window;
  WindowAccess? _selectedAccess;
  WindowKey? _source;
  bool _hasUpdate = false;
  final _updates = UpdateChecker(
      Platform.isAndroid
          ? Abi.current() == Abi.androidX64
              ? PackageTarget.x64
              : PackageTarget.arm64
          : PackageTarget.windows,
      () async => File('${(await _dataFolder()).path}/update-check.json'));
  late final _cloud = widget.cloud ??
      CloudMaps(
        () async => File('${(await _dataFolder()).path}/cloud-map-v2.json.gz'),
        legacyCache: () async =>
            File('${(await _dataFolder()).path}/cloud-map-v1.json.gz'),
      );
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
    if (mounted && _live != null && _monitor && _status['cloudMap'] != null) {
      await _live.invokeMethod<void>('refreshOpening');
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

  late final _live = widget.live ?? (Platform.isAndroid ? images : null);
  late final _planner = widget.planner ??
      Planner(memoryOnly: Platform.environment.containsKey('FLUTTER_TEST'));
  Map<String, bool> _items = {for (final key in items.keys) key: true};
  Map<String, dynamic> _status = {};
  ScanResult? _position;
  PickRun? _continuing;
  bool _fastCapture = false;
  Board? get _board => _position?.board;
  int? _liveId;
  LiveTrace? _liveTrace;
  Board? _processingBoard;
  final _stability = FrameStability();
  Timer? _timer;
  Timer? _moveWait;
  FrameIssue? _pendingMove;
  Timer? _gameWait;
  bool get _reviewMove =>
      _monitor && !_mobilePaused && _active && _moveWait?.isActive == false;
  bool _manual = false, _monitor = false, _starting = false, _saving = false;
  bool _mobilePaused = false;
  bool _reauthorizing = false;
  bool _landscape = false;
  String? _lastLiveWarning;
  int _version = 0;
  late int _limit = _live == null ? 3 : 1;
  bool? _multiStepPreference;
  bool get _multiStep => _multiStepPreference ?? false;
  bool? _calibrationPreference;
  bool get _autoCalibrate => _calibrationPreference ?? true;
  Completer<void>? _sampling;
  String _notice = '';
  Diagnostic? _report;
  ({String code, String text})? _lastDiagnosis;
  final _history = DiagnosticHistory();
  String? _pendingHistory;
  String? _system, _resolution;
  FrameIssue? get _issue => _report?.issue;
  bool get _sharingIssue =>
      _live != null &&
      const {'C01', 'C02', 'C04', 'C05', 'C06', 'C07'}.contains(_issue?.code);

  set _issue(FrameIssue? value) {
    if (identical(value, _issue)) return;
    _report?.elapsed.stop();
    if (_report case final report? when value == null) {
      _lastDiagnosis = (code: report.issue.code, text: report.description);
    }
    _report = value == null
        ? null
        : Diagnostic(value, _status, _planner.patternCount,
            system: _system,
            resolution: _resolution,
            history: identical(value, _pendingMove) && _pendingHistory != null
                ? _pendingHistory!
                : _history.snapshot(multiStep: _multiStep));
  }

  bool _accepted = false;
  bool _betweenBoards = false;
  bool get _intro => _status['intro'] == true;
  bool get _active => _board?.valid == true && _accepted && !_manual;
  bool _current(int version) => mounted && _monitor && version == _version;

  Future<bool> _save({bool diagnostic = false, bool floating = false}) async {
    final report = _report;
    final frame = report?.issue.frame;
    if (report == null || !diagnostic && frame == null || _saving) return false;
    setState(() => _saving = true);
    try {
      final location = diagnostic
          ? await savePng(await report.encode())
          : await (widget.save ?? saveFailure)(frame!);
      if (!floating && mounted && location != null) {
        final reminder = frame == null ? '' : '，分享前请给个人信息打码';
        _message('${diagnostic ? "诊断图" : "异常截图"}已保存到$location$reminder');
      }
      return location != null;
    } catch (_) {
      if (!floating && mounted)
        _message(Platform.isWindows
            ? '保存失败，请检查工具目录的写入权限和可用空间。'
            : '保存失败，请检查可用空间后重试。');
      return false;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _message(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _showDiagnosis() async {
    // Freeze the text before opening. Captures can continue behind the dialog.
    final text = _report?.description ?? _lastDiagnosis?.text;
    if (text == null) return;
    final copy = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('诊断记录'),
        content: SingleChildScrollView(
          child: SelectableText(text,
              style: const TextStyle(fontSize: 14, height: 1.5)),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context), child: const Text('关闭')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('复制文字')),
        ],
      ),
    );
    if (copy != true || !mounted) return;
    try {
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted) _message('已复制诊断文字，不含截图');
    } catch (_) {
      if (mounted) _message('复制失败，可在诊断记录中选中文字复制');
    }
  }

  Future<void> _loadPreferences() async {
    try {
      final file = File('${(await _dataFolder()).path}/auto-calibrate.txt');
      if (mounted &&
          _calibrationPreference == null &&
          file.existsSync() &&
          file.readAsStringSync().trim() == '0') {
        _setPreference(false, calibration: true, save: false);
      }
    } on Exception {
      // Auto calibration is enabled on first launch.
    }
    try {
      final file = File('${(await _dataFolder()).path}/multi-step.txt');
      if (!mounted || _multiStepPreference != null) return;
      if (file.existsSync() && file.readAsStringSync().trim() == '1') {
        _setPreference(true, save: false);
      }
    } on Exception {
      // Missing or unreadable preferences leave single-step hints enabled.
    }
  }

  Future<void> _setPreference(bool enabled,
      {bool calibration = false, bool save = true}) async {
    _hints.clear();
    setState(() {
      if (calibration) {
        _calibrationPreference = enabled;
        _cancelMoveWait();
      } else {
        _multiStepPreference = enabled;
      }
      if (_monitor && !_manual && (_issue == null || calibration)) {
        _version++;
        _stability.reset();
        _retirePosition();
      }
    });
    if (_monitor && _live != null) {
      unawaited(_live.invokeMethod<void>('refreshOpening'));
    }
    if (save && !Platform.environment.containsKey('FLUTTER_TEST')) {
      try {
        final name = calibration ? 'auto-calibrate' : 'multi-step';
        final file = File('${(await _dataFolder()).path}/$name.txt');
        file.parent.createSync(recursive: true);
        file.writeAsStringSync(
            (calibration ? _autoCalibrate : _multiStep) ? '1' : '0');
      } on Exception {
        if (mounted) _message('${calibration ? "取牌核对" : "多步推荐"}设置仅在本次运行生效。');
      }
    }
  }

  Future<Map<String, dynamic>> _plan(Board b,
      [Map<String, dynamic> options = const {}, PlanProgress? progress]) async {
    // Also check on capture in case the device was asleep at midnight.
    if (_syncDay != null && _syncDay != mapDay(DateTime.now())) _syncMaps();
    return b.observed.isEmpty
        ? <String, dynamic>{}
        : await _planner.send(
            b,
            {
              if (_betweenBoards) 'returned': true,
              if (_multiStep) 'multiStep': true,
              'autoCalibrate': _autoCalibrate,
              ...options,
            },
            progress);
  }

  // A published report owns its frame independently of the timer.
  // The player may switch back to the assistant or stop before saving.
  void _cancelMoveWait() {
    _moveWait?.cancel();
    _moveWait = null;
    _pendingMove = null;
    _pendingHistory = null;
  }

  void _retirePosition() {
    _continuing = null;
    _accepted = false;
    _liveId = null;
    final b = _board;
    if (b != null) _position = (board: b, pixels: null);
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

  FrameIssue? _blockingIssue(Board board) {
    final issue = FrameIssue.fromAdvice(board);
    if (_autoCalibrate &&
        issue?.code == 'P02' &&
        (board.best != null || board.advice['item'] != null)) return null;
    return issue;
  }

  void _accept(ScanResult frame, {int? liveId, LiveTiming? timing}) {
    final b = frame.board;
    final result = b.advice;
    _history.observe(b);
    // A stationary board may never produce another scan. Give a slide time
    // to finish, then show a diagnostic without changing the verified game.
    final ambiguous = FrameIssue.awaitingPick(b);
    if (!ambiguous ||
        _board?.window != b.window ||
        _board?.width != b.width ||
        _board?.height != b.height ||
        _status['verifiedSteps'] != result['verifiedSteps']) {
      _cancelMoveWait();
    }
    if (ambiguous) {
      // Keep only the accepted sample while waiting. A later grab could
      // already show another board when the user saves the diagnostic.
      if (_pendingMove?.frame == null) {
        _pendingHistory = _history.snapshot(multiStep: _multiStep);
        _pendingMove = FrameIssue.describe('move', b)
            .withPixels(b, frame.pixels, timing: timing);
      }
      _moveWait ??= Timer(Duration(seconds: _live == null ? 3 : 10), () {
        if (mounted && _reviewMove) setState(() => _issue = _pendingMove);
      });
    }
    _position = frame;
    _liveId = liveId;
    _accepted = true;
    _status = result;
    _betweenBoards = _intro;
    if (_intro) _items = {for (final name in items.keys) name: true};
    final inventory = result['inventory'];
    if (inventory is Map) _items = Map<String, bool>.from(inventory);
    _notice = '';
    _issue = _reviewMove
        ? _pendingMove
        : _blockingIssue(b)?.withPixels(b, frame.pixels, timing: timing);
    final warning = FrameIssue.fromAdvice(b);
    if (_issue == null && warning != null) {
      _lastDiagnosis =
          (code: warning.code, text: '${warning.title} · ${warning.detail}');
    }
    if (result['scoreFailure'] case final String code) {
      _lastDiagnosis = (code: code, text: '$code · 评分未及时完成，已按当前明牌快速推荐');
    }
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
    final frame = _position!;
    final b = frame.board;
    final id = _liveId;
    final trace = id == null ? null : LiveTrace.rescore(id);
    final version = _version;
    _hints.clear();
    setState(() => _manual = true);
    try {
      final result = await _plan(b, options, trace?.planning);
      trace?.finish();
      if (!_current(version)) return;
      if (b.observed.isNotEmpty) b.apply(result);
      final needsImage =
          FrameIssue.awaitingPick(b) || _blockingIssue(b) != null;
      final original = needsImage ? await _forDiagnostic(frame, id) : frame;
      if (_current(version))
        _accept(original,
            liveId: id, timing: needsImage ? trace?.snapshot() : null);
    } catch (e) {
      trace?.finish();
      if (!_current(version)) return;
      final original = await _forDiagnostic(frame, id);
      if (!_current(version)) return;
      _cancelMoveWait();
      _issue = FrameIssue.describe(e == 'patterns' ? 'patterns' : 'planner', b)
          .withPixels(b, original.pixels, timing: trace?.snapshot());
      _retirePosition();
    } finally {
      if (mounted) setState(() => _manual = false);
    }
  }

  // On Android only request a full-size copy for a diagnostic. The service
  // will return the saved scan with this exact ID or no pixels at all.
  Future<ScanResult> _forDiagnostic(ScanResult frame, int? id) async {
    if (frame.pixels != null || id == null) return frame;
    try {
      final pixels = await _live?.invokeMethod<Uint8List>('storedPixels', id);
      return (board: frame.board, pixels: pixels);
    } on PlatformException {
      return frame;
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final testing = Platform.environment.containsKey('FLUTTER_TEST');
      if (!testing || widget.cloud != null) _syncMaps();
      if (!testing) {
        _loadPreferences();
        _checkAtStartup();
      }
    });
    if (_live != null) {
      _live.setMethodCallHandler((call) async {
        switch (call.method) {
          case 'liveStarted':
            final device = call.arguments as Map?;
            _system = device?['system'];
            _resolution = device?['resolution'];
            _setGameWaiting(true);
            setState(() => _startSession());
          case 'liveStopped':
            _setGameWaiting(false);
            final reason = call.arguments as String? ?? '';
            final restart = _reauthorizing && reason.isEmpty;
            _reauthorizing = false;
            setState(() => _stopSession(reason));
            if (restart) await _toggle();
          case 'livePaused':
            if (_monitor) {
              setState(() {
                _cancelMoveWait();
                _liveTrace = null;
                _processingBoard = null;
                _version++;
                _mobilePaused = call.arguments == true;
                _setGameWaiting(!_mobilePaused);
                _notice = _mobilePaused ? '系统仍在共享屏幕，继续识别无需重新授权。' : '等待游戏牌面…';
              });
            }
          case 'liveLandscape':
            if (_monitor) {
              setState(() {
                _version++;
                _landscape = call.arguments == true;
                _waitForBoard();
                _setGameWaiting(!_landscape && !_mobilePaused);
                if (_landscape) _notice = '横屏期间暂停识别，恢复竖屏后继续。';
                if (_mobilePaused) _notice = '已暂停识别';
              });
            }
          case 'liveWaiting':
            if (_monitor && !_manual && !_mobilePaused) {
              _setGameWaiting(true);
              setState(_waitForBoard);
            }
          case 'liveProgress':
            final update = call.arguments as Map;
            if (_monitor &&
                !_mobilePaused &&
                _active &&
                _liveId == update['id']) {
              _history.progress(_board!.pickOffset + (update['skipped'] as int),
                  _board!.groupLength);
            }
          case 'liveDrawn':
            final draw = call.arguments as Map;
            if (_monitor && !_mobilePaused) {
              _report?.recordDisplay(draw['id'] as int, draw['timing'] as Map);
            }
          case 'liveWarning':
            if (_monitor && !_mobilePaused && !_landscape && mounted) {
              final warning = call.arguments as Map;
              final cause = warning['cause'] as String?;
              final id = warning['id'] as int?;
              final native = warning['timing'] as Map?;
              final trace = _liveTrace?.id == id ? _liveTrace : null;
              final timing = trace?.snapshot(native) ??
                  (native != null && id != null
                      ? LiveTrace.fromWarning(id, native)
                      : null);
              setState(() {
                _lastLiveWarning = warning['text'] as String;
                if (cause == 'move') {
                  if (_active &&
                      _liveId == warning['id'] &&
                      _pendingMove != null) {
                    _issue = _pendingMove;
                    if (native != null)
                      _report?.recordDisplay(_liveId!, native);
                  }
                } else if (cause == 'overlay' || cause == 'timeout') {
                  // A failed attempt to display an existing error must not
                  // replace the original diagnosis and its captured image.
                  if (_issue != null && cause == 'overlay') {
                    if (id != null && native != null)
                      _report?.recordDisplay(id, native);
                    return;
                  }
                  final b = _liveId == id && id != null
                      ? _board
                      : trace != null
                          ? _processingBoard
                          : null;
                  final source = b ?? _liveBoard(warning);
                  _issue = FrameIssue.describe(cause!, source).withPixels(
                      source, warning['pixels'] as Uint8List?,
                      timing: timing, sharedScreen: true);
                  _notice = '';
                } else if (cause != null) {
                  _cancelMoveWait();
                  _retirePosition();
                  var issue = FrameIssue.describe(cause, null);
                  if (timing != null) issue = issue.withTiming(timing);
                  final pixels = warning['pixels'];
                  if (pixels is Uint8List &&
                      const {'C02', 'C04', 'C06', 'C07'}.contains(issue.code)) {
                    // This is the shared screen at diagnosis, independent of
                    // the last board and any later switches between apps.
                    issue = issue.withPixels(
                        _liveBoard(warning, projection: true), pixels,
                        sharedScreen: true);
                  }
                  _issue = issue;
                  _notice = '';
                }
              });
              if (cause != null &&
                  (cause != 'move' ||
                      _liveId == warning['id'] && _issue?.code == 'P04'))
                return _report?.banner;
            }
          case 'saveDiagnostic':
            return _save(diagnostic: true, floating: true);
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
    _live?.setMethodCallHandler(null);
    super.dispose();
  }

  void _startSession() {
    _history.clear();
    _landscape = false;
    _version++;
    _liveTrace = null;
    _processingBoard = null;
    _cancelMoveWait();
    _lastLiveWarning = null;
    _mobilePaused = false;
    _monitor = true;
    _starting = false;
    _retirePosition();
    _stability.reset();
    _issue = null;
    _lastDiagnosis = null;
    _notice = '等待游戏牌面…';
  }

  void _stopSession([String reason = '']) {
    _version++;
    _liveTrace = null;
    _processingBoard = null;
    _cancelMoveWait();
    _retirePosition();
    _mobilePaused = false;
    _timer?.cancel();
    _hints.close();
    _monitor = _starting = false;
    _report?.elapsed.stop();
    _stability.reset();
    _notice = reason;
    // Retain the last failed frame so the player can stop sharing before saving.
  }

  Future<void> _chooseWindow() async {
    final choice = await showDialog<WindowChoice>(
        context: context,
        builder: (_) =>
            WindowPicker(current: _window, load: widget.loadWindows));
    if (!mounted || choice == null) return;
    final picked = choice.window;
    final lookup =
        widget.windowAccess ?? (widget.grab == null ? readWindowAccess : null);
    final access = picked == null
        ? null
        : lookup?.call((handle: picked.handle, pid: picked.pid));
    if (_window == picked) {
      setState(() => _selectedAccess = access);
      return;
    }
    setState(() {
      _version++;
      _window = picked;
      _selectedAccess = access;
      _changeSource();
      _notice = _monitor ? '等待游戏牌面…' : '';
    });
    if (_monitor) _grab();
  }

  // The planner owns each window's progress. While a different window is
  // settling, never display the old inventory or let a reset target it.
  void _changeSource() {
    _waitForBoard();
    _lastDiagnosis = null;
    _history.clear();
    _source = null;
    _position = null;
    _status = {};
    _items = {for (final key in items.keys) key: true};
  }

  // Sample faster while following a numbered group of picks.
  void _scheduleGrabs(bool fast) {
    if (_timer?.isActive == true && fast == _fastCapture) return;
    _timer?.cancel();
    _fastCapture = fast;
    _timer = Timer.periodic(
        Duration(milliseconds: fast ? 160 : 360), (_) => _grab());
  }

  Future<void> _toggle() async {
    if (_starting) return;
    if (_live == null) {
      if (_monitor) {
        setState(() => _stopSession());
      } else {
        setState(_startSession);
        _scheduleGrabs(false);
        _grab();
      }
      return;
    }
    try {
      if (_monitor) {
        await _live.invokeMethod('stopLive');
        return;
      }
      setState(() {
        _starting = true;
        _notice = '';
      });
      await _planner.templates();
      if (mounted) await _live.invokeMethod('startLive');
    } catch (_) {
      if (mounted)
        setState(() {
          _starting = false;
          _notice = _monitor ? '请从系统通知栏停止共享。' : '启动失败，请检查悬浮窗和屏幕共享权限。';
        });
    }
  }

  Future<void> _reauthorize() async {
    if (_reauthorizing || !_monitor || _starting || _live == null) return;
    // The old service must relinquish its display before requesting consent.
    // Only this explicit tap can restart sharing after liveStopped.
    _reauthorizing = true;
    try {
      await _live.invokeMethod('stopLive');
    } on PlatformException {
      _reauthorizing = false;
      if (mounted) _message('请从通知栏停止共享，再点「启动提示」。');
    }
  }

  Future<void> _resumeLive() async {
    try {
      await _live?.invokeMethod('resumeLive');
    } on PlatformException {
      if (mounted) _message('无法继续识别，请停止共享后重新启动。');
    }
  }

  // Keep both dimensions with the exact frame, even if a warning precedes
  // the recognition result or that result cannot be decoded.
  Board _liveBoard(Map packet,
          {Map<String, dynamic>? scan, bool projection = false}) =>
      Board(
          scan ??
              {
                'w': packet['w'] ?? 0,
                'h': packet['h'] ?? 0,
                'error': 'scan',
                'offBoard': projection,
                'trayY': 0,
                'cards': [],
                'hand': []
              },
          captureWidth: packet['captureWidth'],
          captureHeight: packet['captureHeight']);

  Future<Uint8List?> _errorPixels(int id) async {
    try {
      return await _live?.invokeMethod<Uint8List>('errorPixels', id);
    } on PlatformException {
      // An unavailable copy can still report text. A null reply from the
      // service instead means that this scan has been superseded.
      return Uint8List(0);
    }
  }

  Map<String, dynamic> _liveFailure(FrameIssue issue) {
    _cancelMoveWait();
    _retirePosition();
    _issue = issue;
    _notice = '';
    return {
      'marks': const [],
      'issue': issue.title,
      'detail': issue.detail,
      'diagnostic': _report!.banner,
    };
  }

  Future<Map<String, dynamic>?> _liveFrame(Map packet) async {
    if (!_monitor ||
        _mobilePaused ||
        _landscape ||
        _manual ||
        _sampling != null) return null;
    final version = _version;
    final id = packet['id'] as int;
    final trace = _liveTrace = LiveTrace(id, packet['timing'] as Map?);
    _processingBoard = null;
    final done = _sampling = Completer<void>();
    Board? b;
    Uint8List? pixels;
    try {
      b = _liveBoard(packet, scan: jsonDecode(packet['json'] as String));
      _processingBoard = b;
      FrameIssue? problem;
      Map<String, dynamic>? result;
      if (b.valid && b.observed.isNotEmpty) {
        try {
          // Wait before planning can update the checkpoint or gallery.
          // The service invalidates this exact scan if the animation resumes.
          if (_planner.needsExtraSettle(b, _board)) {
            trace.enter('settle');
            final stable = await _live?.invokeMethod<bool>('boardStable', id);
            if (!_current(version) || stable != true) return null;
          }
          trace.enter('queue');
          result = await _plan(b, const {}, trace.planning);
          if (!_current(version)) return null;
          b.apply(result);
          problem = _blockingIssue(b);
        } catch (e) {
          result = null;
          problem = FrameIssue.describe(e is String ? e : 'planner', b);
        } finally {
          trace.enter(null);
        }
      } else {
        problem = FrameIssue.describe(b.error, b);
      }
      if (!_current(version)) return null;
      if (problem != null || FrameIssue.awaitingPick(b)) {
        // A static board may never emit another image. Secure the exact
        // frame before replying, even when the P04 timer is still pending.
        trace.enter('confirm');
        pixels = await _errorPixels(id);
        trace.enter(null);
        if (!_current(version) || pixels == null) return null;
      }
      if (result == null) {
        return _liveFailure(problem!.withPixels(b, pixels,
            timing: trace.snapshot(), sharedScreen: true));
      }
      _accept((board: b, pixels: pixels),
          liveId: id, timing: pixels != null ? trace.snapshot() : null);
      final hints = mobileHints(b, _limit);
      return {
        ...hints,
        'count': b.tiles.length,
        if (result['intro'] == true) 'intro': true,
        if (problem != null) ...{
          'diagnostic': _report?.banner,
          if (result['outOfSync'] == true) 'tip': '',
          'issue': problem.title,
          'detail': problem.detail
        },
        if (hints.isNotEmpty && result['outOfSync'] != true)
          'watch': mobileWatchAreas(b),
        'bank': await _planner.templates(),
      };
    } catch (_) {
      if (!_current(version)) return null;
      if (pixels == null) {
        trace.enter('confirm');
        pixels = await _errorPixels(id);
        trace.enter(null);
      }
      if (!_current(version) || pixels == null) return null;
      final source = b ?? _liveBoard(packet);
      return _liveFailure(FrameIssue.describe('scan', source).withPixels(
          source, pixels,
          timing: trace.snapshot(), sharedScreen: true));
    } finally {
      trace.finish();
      _processingBoard = null;
      _sampling = null;
      done.complete();
      if (mounted) setState(() {});
    }
  }

  // Leaving a board retires the overlay and its image, keeping the checkpoint.
  void _waitForBoard() {
    _history.waiting();
    _liveTrace = null;
    _processingBoard = null;
    _cancelMoveWait();
    _hints.clear();
    _retirePosition();
    _stability.reset();
    _betweenBoards = true;
    _issue = null;
    _notice = '等待进入游戏，牌面稳定后自动继续。';
  }

  String get _messageText {
    if (_notice.isNotEmpty || !_monitor) return _notice;
    if (_sharingIssue) return '请按下方提示排查，切回游戏后会继续检测。';
    if (_reviewMove) return '取牌还未确认，请先不要点牌。';
    if (_active &&
        _status['awaitingMove'] == true &&
        _status['outOfSync'] != true) {
      return '等待闪电奖励结算，请先不要点牌。';
    }
    if (_status['awaitingMove'] == true && _active) return '等待牌面稳定，自动核对取牌。';
    if (_status['outOfSync'] == true && _active) return '等待核对上一步';
    if (_issue != null && !_active) return '等待重新识别';
    if (_intro) return '第一关已跳过，等待第二关。';
    if (!_active) return '正在核对牌面…';
    if (_board!.best == null && _board!.advice['item'] == null) {
      return _board!.advice['risk'] as String? ?? '当前没有安全选择，请核对底槽和道具。';
    }
    if (_live != null) return '正在监测牌面';
    return _hints.displayed ? '已在游戏中标记' : '切回游戏后显示标记';
  }

  void _settling() {
    _hints.clear();
    _issue = null;
    _notice = '正在核对牌面…';
  }

  bool _readyForPlan(Board b) =>
      _stability.readyForMove &&
      (_stability.readyForAnimation || !_planner.needsExtraSettle(b, _board));

  Future<void> _grab() async {
    if (!_monitor || _manual || _sampling != null) return;
    final wasNumbered =
        _continuing != null || (_active && _board!.numbered.isNotEmpty);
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
      var saved = _issue?.frame != null && _stability.readyForIssue;
      final f = sample = grab == null
          ? await capture(
              true, previous, bank, saved ? _stability : null, _window)
          : await grab(true, previous);
      if (!_current(version)) return;
      final b = f.board;
      // Automatic mode can follow a different foreground game without a
      // picker event. Use the identity returned by this exact capture.
      if (_source != null && _source != b.window) {
        _changeSource();
        saved = false;
      }
      _source = b.window;
      if (b.offBoard && b.theme.isEmpty && b.error != 'blank') {
        _waitForBoard();
        return;
      }
      if (saved &&
          f.pixels == null &&
          !_active &&
          !b.offBoard &&
          _issue?.sample?.board.error == b.error) {
        await _showFailure(b);
        return;
      }
      bool replacing = false;
      if (_multiStep && _issue == null && wasNumbered && f.pixels != null) {
        final run = _continuing ??
            (_active && _board!.numbered.isNotEmpty
                ? PickRun(_position!)
                : null);
        if (run != null) {
          final following = run.follow(f);
          // No confirmed step yet. Leave the original image in place during
          // a short noisy interval and check it again on the next capture.
          if (following && run.skipped == 0) {
            _continuing = run;
            return;
          }
          if (following || run.refreshDue) {
            final consumed = run.origin.board.pickOffset + run.skipped;
            _history.progress(consumed, run.origin.board.groupLength);
            _retirePosition();
            // Even a readable frame can contain a covered numbered face.
            // Do not let it count towards a stable plan or checkpoint.
            if (run.settled) {
              _stability.observe('valid', b, f.pixels);
            } else {
              _stability.reset();
            }
            phase = 'overlay';
            await _hints.showRemaining(run.origin.board, b, run.skipped);
            if (!_current(version)) return;
            if (following || !_readyForPlan(b)) {
              _continuing = run;
              _notice = '按编号继续点第 ${consumed + 1} 张';
              return;
            }
            // A pause only asks for a fresh score. Keep the checked outline
            // until sync replaces it, even when the next choice is identical.
            replacing = true;
          }
        }
      }
      if (!b.valid) throw b.error.isEmpty ? 'board' : b.error;
      if (f.pixels != null) {
        if (!replacing) {
          _hints.clear();
          _retirePosition();
          _stability.observe('valid', b, f.pixels);
          if (!_readyForPlan(b)) return _settling();
        }
        phase = 'planner';
        // A transient mismatch must not replace the confirmed board or show
        // recovery actions. Reuse its verdict only on the same position.
        final candidate = _stability.pending ?? f;
        if (_stability.pending == null) {
          final result = await _plan(b);
          if (!_current(version)) return;
          if (b.observed.isNotEmpty) b.apply(result);
        }
        final result = candidate.board.advice;
        final warning = result['issue'];
        if ((result['outOfSync'] == true && result['awaitingMove'] != true ||
                warning is String &&
                    warning.isNotEmpty &&
                    _blockingIssue(candidate.board) != null) &&
            !_stability.readyForIssue) {
          _stability.pending = candidate;
          return _settling();
        }
        _stability.pending = null;
        _accept(candidate);
        if (_issue == null) _stability.reset();
      } else {
        if (!_active) return;
        // A duplicate of the original board ends any pre-move uncertainty.
        _continuing = null;
      }
      if (_report != null) {
        await _showFailure(b);
        return;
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
      // Duplicate captures only carry a fresh window timestamp. The marker
      // being renewed belongs to the matching accepted observation.
      if (phase == 'overlay' &&
          sample != null &&
          sample.pixels == null &&
          _board?.sameAs(sample.board) == true) sample = _position;
      _cancelMoveWait();
      _retirePosition();
      final failure = e is WindowCaptureFailure ? e : null;
      if (failure != null) {
        if (_source != null && _source != failure.window) _changeSource();
        _source = failure.window;
        if (_window != null) _selectedAccess = failure.access;
        if (failure.blankBoard case final blank?) {
          sample = (board: blank, pixels: null);
        }
      }
      final code = failure != null
          ? (failure.stage == CaptureStage.blank ? 'blank' : 'grab')
          : e is String
              ? e
              : phase;
      if (code == 'waiting') {
        _waitForBoard();
        if (_window != null) _notice = '等待所选窗口显示游戏牌面。';
      } else if (code == 'closed') {
        _stopSession('所选窗口已关闭，请重新选择窗口。');
      } else if (code == 'window') {
        _waitForBoard();
        _notice = _window == null ? '等待游戏窗口，打开后自动继续。' : '所选窗口不可见，还原后自动继续。';
      } else if (code == 'focus') {
        _hints.clear();
        _notice = _window == null ? '已暂停，切回游戏后继续。' : '已暂停，切回所选窗口后继续。';
        _stability.reset();
      } else {
        if (phase == 'scan' && (sample != null || code != 'scan')) {
          // PrintWindow can alternate between refusing a request and
          // returning a blank image. Count only consecutive observations
          // with the same confirmed privilege gap on this exact window.
          if (failure?.possiblePermissionIssue == true) {
            _stability.observe('permission', null, null);
          } else {
            _stability.observe(
                failure?.stage.name ?? code, sample?.board, sample?.pixels);
          }
          if (!_stability.readyForIssue) return _settling();
        } else if (phase == 'planner' &&
            (code == 'patterns' || code == 'motion')) {
          if (!_stability.readyForIssue) return _settling();
        } else {
          _stability.reset();
        }
        final problem = failure == null
            ? FrameIssue.describe(code, sample?.board)
            : FrameIssue.fromCapture(failure);
        // A persistent failure keeps exactly its first confirmed screenshot.
        if (_issue?.title != problem.title ||
            _issue?.detail != problem.detail ||
            _issue?.captureFacts != problem.captureFacts ||
            _issue?.sample?.board.width != sample?.board.width ||
            _issue?.sample?.board.height != sample?.board.height ||
            _issue?.sample?.board.window != sample?.board.window ||
            _issue?.frame == null &&
                sample?.pixels != null &&
                code != 'blank') {
          _issue = sample == null
              ? problem
              : problem.withPixels(sample.board, sample.pixels);
        }
        _notice = '';
        if (sample == null || code == 'overlay') {
          _hints.clear();
        } else {
          await _showFailure(sample.board);
        }
      }
    } finally {
      _sampling = null;
      done.complete();
      if (mounted && _monitor && _live == null) {
        // Read the second (confirmation) frame promptly after the last tap.
        final confirming = wasNumbered &&
            !_active &&
            _source == sample?.board.window &&
            sample?.board.valid == true;
        _scheduleGrabs(_multiStep &&
            _issue == null &&
            (confirming ||
                _continuing != null ||
                _active && _board!.numbered.isNotEmpty));
      }
      if (mounted && prior != (_messageText, _issue, _board)) setState(() {});
    }
  }

  Future<void> _showFailure(Board frame) async {
    final report = _report;
    if (report == null) return;
    try {
      await _hints.showFailure(frame, report, limit: _limit);
    } catch (_) {
      // A missing overlay must not overwrite the original diagnostic.
      _hints.clear();
    }
  }

  @override
  Widget build(BuildContext context) => AssistantHome(
        desktop: _live == null,
        onChooseWindow:
            Platform.isWindows && _live == null ? _chooseWindow : null,
        windowTitle: _window?.title,
        windowAccess: _selectedAccess?.summary,
        running: _monitor,
        starting: _starting,
        notice: _messageText,
        showWaitingHelp: _gameWait?.isActive == false,
        lastWarning: _lastDiagnosis?.code ?? _lastLiveWarning,
        onInspect:
            _report != null || _lastDiagnosis != null ? _showDiagnosis : null,
        onResume: _mobilePaused ? _resumeLive : null,
        onReauthorize:
            _sharingIssue && _monitor && !_starting ? _reauthorize : null,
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
        limit: _limit,
        multiStep: _multiStep,
        onMultiStep: _manual ? null : _setPreference,
        autoCalibrate: _autoCalibrate,
        onAutoCalibrate:
            _manual ? null : (v) => _setPreference(v, calibration: true),
        onLimit: (v) {
          _hints.clear();
          setState(() => _limit = v);
        },
        onItem: _active && !_intro && _status['outOfSync'] != true
            ? (key) => _adjust({
                  'items': {key: !(_items[key] ?? true)}
                })
            : null,
        onReset: _manual || _intro || _status.isEmpty ? null : _resetRound,
        canFinish: _canFinish,
        patternCount: _planner.patternCount,
        onPreview: _manual ? null : _previewPatterns,
        onChangeSkin: _manual ? null : _changeSkin,
        onUpdates: _checkUpdates,
        hasUpdate: _hasUpdate,
        issue: _issue,
        saving: _saving,
        onSave: () => _save(),
        onDiagnostic: _report == null ? null : () => _save(diagnostic: true),
        onNewRound: _active &&
                _status['outOfSync'] == true &&
                _status['awaitingMove'] != true &&
                _board!.tiles.length >= 2 &&
                _board!.hand.isEmpty &&
                !_board!.observed.any((c) => c['reserve'] == true)
            ? () => _adjust({'newRound': true})
            : null,
      );

  Future<void> _reset(
      {bool clearPatterns = false, bool victory = false}) async {
    final source = _source;
    if (_sampling != null) await _sampling!.future;
    if (!mounted || _manual || !clearPatterns && source != _source) return;
    final frame = _active ? _position : null;
    final id = _liveId;
    _hints.clear();
    _cancelMoveWait();
    final version = ++_version;
    _stability.reset();
    setState(() => _manual = true);
    try {
      await _planner.send(null, {
        'clearPatterns': clearPatterns,
        'victory': victory,
        if (source != null) 'window': source,
      });
      if (!mounted || version != _version) return;
      _retirePosition();
      _betweenBoards = false;
      _history.clear();
      _issue = null;
      _lastDiagnosis = null;
      _lastLiveWarning = null;
      _position = null;
      _items = {for (final key in items.keys) key: true};
      _status = {};
      _notice = '';
    } catch (_) {
      if (!mounted || version != _version) return;
      final issue = FrameIssue.describe('planner', frame?.board);
      final source = frame == null ? null : await _forDiagnostic(frame, id);
      if (!mounted || version != _version) return;
      _issue = source == null
          ? issue
          : issue.withPixels(source.board, source.pixels);
    } finally {
      if (mounted) setState(() => _manual = false);
    }
  }

  bool get _canFinish =>
      !_intro &&
      _status['outOfSync'] != true &&
      _board?.tiles.length == 1 &&
      _board?.hand.length == 2;

  Future<void> _resetRound() async {
    final source = _source;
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
    if (ok == true && mounted && source == _source) await _reset();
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
                content: Text(_live == null
                    ? '清除旧图案和所有游戏窗口的断点，保留跨局地图记忆。'
                    : '清除旧图案和本局断点，保留跨局地图记忆。'),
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
