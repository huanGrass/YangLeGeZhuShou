import 'package:flutter/material.dart';
import 'failure.dart';
import 'preview.dart';
import 'project_info.dart';
import 'session.dart';
import 'updates.dart' show appName, appVersion;

class AssistantHome extends StatelessWidget {
  const AssistantHome({
    super.key,
    required this.running,
    required this.starting,
    required this.notice,
    this.showWaitingHelp = false,
    this.lastWarning,
    required this.stats,
    this.tenOpeningSaved,
    this.cloudStatus,
    this.onCloud,
    required this.inventory,
    required this.onToggle,
    this.onResume,
    this.onReauthorize,
    required this.limit,
    required this.onLimit,
    this.multiStep = false,
    this.onMultiStep,
    required this.onItem,
    required this.onReset,
    this.patternCount,
    this.onPreview,
    required this.onChangeSkin,
    this.canFinish = false,
    required this.onUpdates,
    this.hasUpdate = false,
    this.onNewRound,
    this.desktop = false,
    this.onChooseWindow,
    this.windowTitle,
    this.windowAccess,
    this.issue,
    this.saving = false,
    this.onSave,
    this.onDiagnostic,
    this.onInspect,
  });
  final bool running, starting, hasUpdate, desktop, saving;
  final VoidCallback? onChooseWindow;
  final String? windowTitle;
  final String? windowAccess;
  final String notice;
  final bool showWaitingHelp;
  final String? lastWarning;
  final Map<String, dynamic> stats;
  final Future<bool>? tenOpeningSaved;
  final String? cloudStatus;
  final VoidCallback? onCloud;
  final Map<String, bool> inventory;
  final VoidCallback? onToggle, onSave, onResume, onDiagnostic;
  final VoidCallback? onReauthorize;
  final VoidCallback? onInspect;
  final int limit;
  final bool canFinish;
  final ValueChanged<String>? onItem;
  final ValueChanged<int> onLimit;
  final bool multiStep;
  final ValueChanged<bool>? onMultiStep;
  final int? patternCount;
  final VoidCallback? onReset, onPreview, onChangeSkin;
  final VoidCallback onUpdates;
  final VoidCallback? onNewRound;
  final FrameIssue? issue;

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height -
        MediaQuery.paddingOf(context).vertical;
    final compact = desktop ? height < 560 || issue != null : height < 610;
    final content = Column(mainAxisSize: MainAxisSize.min, children: [
      _heading(context),
      SizedBox(height: compact ? 4 : 12),
      _launcher(context, compact),
      if ((!desktop || onInspect != null) &&
          lastWarning != null &&
          issue == null)
        Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(children: [
              const Icon(Icons.history_rounded,
                  size: 16, color: Color(0xff815127)),
              const SizedBox(width: 6),
              Expanded(
                  child: Text('最近一次异常 · $lastWarning',
                      style: const TextStyle(
                          fontSize: 13, color: Color(0xff815127)))),
              if (onInspect != null) _inspect(),
            ])),
      if (issue != null) ...[const SizedBox(height: 12), _error(issue!)],
      SizedBox(height: compact ? 8 : 14),
      _stats(compact),
      SizedBox(height: compact ? 8 : 14),
      ProjectShortcuts(
          desktop: desktop, hasUpdate: hasUpdate, onUpdates: onUpdates),
    ]);
    return Scaffold(
        body: SafeArea(
            child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: desktop ? 460 : 500),
                    child: !desktop
                        ? SingleChildScrollView(
                            padding: compact
                                ? const EdgeInsets.fromLTRB(12, 3, 12, 6)
                                : const EdgeInsets.fromLTRB(18, 10, 18, 20),
                            child: content)
                        : LayoutBuilder(builder: (context, size) {
                            final panel = SizedBox(
                                width: size.maxWidth.clamp(350.0, 460.0),
                                child: Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                        16, 10, 16, 14),
                                    child: content));
                            return FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.topCenter,
                                child: panel);
                          })))));
  }

  Widget _heading(BuildContext context) {
    final title = _fit(const Text(appName,
        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 19)));
    final identity = desktop
        ? title
        : Wrap(
            spacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
                title,
                _fit(Text('v$appVersion',
                    textScaler: MediaQuery.textScalerOf(context)
                        .clamp(maxScaleFactor: 1.2),
                    style: const TextStyle(
                        color: muted,
                        fontSize: 12,
                        fontWeight: FontWeight.w500))),
              ]);
    return LayoutBuilder(
        builder: (context, size) => Row(children: [
              Image.asset('assets/app_icon.png',
                  width: 36, height: 36, excludeFromSemantics: true),
              const SizedBox(width: 10),
              Expanded(child: identity),
              // Leave room for the title even at the largest system font size.
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: size.maxWidth * .54),
                child: _headingActions(context),
              ),
            ]));
  }

  Widget _headingActions(BuildContext context) =>
      Row(mainAxisSize: MainAxisSize.min, children: [
        Flexible(
            flex: 6,
            child: TextButton(
                style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8)),
                onPressed: () => showTroubleshooting(context, desktop: desktop),
                child: _fit(const Text('疑难解答')))),
        const SizedBox(width: 4),
        Flexible(
            flex: 5,
            child: Badge(
              isLabelVisible: hasUpdate,
              smallSize: 8,
              alignment: const Alignment(.85, -.72),
              child: TextButton(
                onPressed: () => Navigator.of(context).push<void>(
                    MaterialPageRoute(
                        builder: (_) => ProjectInfoPage(
                            desktop: desktop, onUpdates: onUpdates))),
                style: TextButton.styleFrom(
                    minimumSize: const Size(56, 34),
                    padding: const EdgeInsets.only(left: 11, right: 5),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                    backgroundColor: mint),
                child:
                    _fit(const Row(mainAxisSize: MainAxisSize.min, children: [
                  Text('更多', style: TextStyle(fontWeight: FontWeight.w600)),
                  Icon(Icons.chevron_right_rounded, size: 17),
                ])),
              ),
            )),
      ]);

  Widget _inspect() => TextButton(
        style: TextButton.styleFrom(
          minimumSize: const Size(72, 34),
          padding: const EdgeInsets.symmetric(horizontal: 6),
          visualDensity: VisualDensity.compact,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        onPressed: onInspect,
        child: const Text('查看记录', style: TextStyle(fontSize: 13)),
      );

  Widget _error(FrameIssue issue) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 13),
      decoration: BoxDecoration(
          color: const Color(0xfffff5e8),
          border: Border.all(color: const Color(0xffecd4b1)),
          borderRadius: BorderRadius.circular(16)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const Icon(Icons.error_outline_rounded,
              size: 19, color: Color(0xff9e470e)),
          const SizedBox(width: 7),
          Expanded(
              child: Text(issue.title,
                  style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: Color(0xff813c0c)))),
          Text(issue.code,
              style: const TextStyle(fontSize: 12, color: Color(0xff813c0c))),
          if (onInspect != null) _inspect(),
        ]),
        const SizedBox(height: 5),
        Text(issue.detail,
            style: const TextStyle(
                fontSize: 13, height: 1.45, color: Color(0xff77471e))),
        if (onReauthorize != null)
          OutlinedButton(
            onPressed: onReauthorize,
            child: const Text('重新授权'),
          ),
        if (onDiagnostic != null || issue.frame != null) ...[
          if (onDiagnostic != null) ...[
            const SizedBox(height: 5),
            Text(
                issue.frame == null
                    ? '没有可导出的游戏画面，诊断图只含文字。'
                    : '反馈时建议保存诊断图。异常截图只保留原画面。',
                style: const TextStyle(
                    fontSize: 12, height: 1.35, color: Color(0xff77471e))),
          ],
          const SizedBox(height: 9),
          Row(children: [
            if (onDiagnostic != null)
              Expanded(
                  child: FilledButton(
                style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 10)),
                onPressed: saving ? null : onDiagnostic,
                child: _fit(Text(saving ? '正在保存…' : '保存诊断图')),
              )),
            if (issue.frame != null) ...[
              const SizedBox(width: 8),
              Expanded(
                  child: OutlinedButton(
                style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 9),
                    foregroundColor: const Color(0xff7b390c),
                    side: const BorderSide(color: Color(0xffdeb580))),
                onPressed: saving ? null : onSave,
                child: _fit(const Text('保存异常截图')),
              ))
            ],
          ]),
        ],
        if (onNewRound != null) ...[
          const SizedBox(height: 7),
          TextButton(
            onPressed: onNewRound,
            style: TextButton.styleFrom(backgroundColor: mint),
            child: _fit(const Text('已在游戏中重开，按新局评分')),
          )
        ],
      ]));

  Widget _launcher(BuildContext context, bool compact) {
    final paused = onResume != null;
    final status = starting
        ? '等待系统授权'
        : paused
            ? '已暂停识别'
            : running
                ? '提示已启动'
                : '等待启动';
    final helper = notice.isNotEmpty
        ? notice
        : starting
            ? '请确认悬浮窗和屏幕共享权限。'
            : running
                ? '等待第二关牌面。'
                : '';
    final button = starting
        ? '等待授权'
        : !running
            ? '启动提示'
            : desktop
                ? '停止提示'
                : '停止提示并结束共享';
    return Container(
        padding: EdgeInsets.all(compact
            ? 11
            : desktop
                ? 17
                : 20),
        decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(desktop ? 20 : 24),
            gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xff0f493d), Color(0xff0c342e)])),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(
                paused
                    ? Icons.pause_circle_outline
                    : running
                        ? Icons.sensors_rounded
                        : Icons.center_focus_strong_rounded,
                color: const Color(0xff91e7bf),
                size: 28),
            const SizedBox(width: 10),
            Expanded(
                child: Text(status,
                    style: TextStyle(
                        color: Colors.white,
                        fontSize: desktop || compact ? 21 : 23,
                        fontWeight: FontWeight.bold))),
            if (paused)
              TextButton(
                  onPressed: onResume,
                  style: TextButton.styleFrom(foregroundColor: gold),
                  child: const Text('继续识别')),
            if (desktop && onChooseWindow != null)
              TextButton.icon(
                  onPressed: onChooseWindow,
                  style: TextButton.styleFrom(
                      foregroundColor: Colors.white,
                      backgroundColor: const Color(0x22ffffff),
                      minimumSize: const Size(0, 32),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                  icon: const Icon(Icons.web_asset_rounded, size: 17),
                  label: const Text('选择窗口')),
          ]),
          if (helper.isNotEmpty) ...[
            SizedBox(height: compact ? 3 : 8),
            Text(helper,
                style: const TextStyle(
                    fontSize: 13, height: 1.5, color: Color(0xffd2e9de))),
          ],
          if (showWaitingHelp)
            TextButton(
                onPressed: () => showTroubleshooting(context,
                    desktop: false, expandWaiting: true),
                style: TextButton.styleFrom(
                    padding: EdgeInsets.zero, foregroundColor: gold),
                child: const Row(mainAxisSize: MainAxisSize.min, children: [
                  Flexible(child: Text('查看解决方法')),
                  Icon(Icons.chevron_right_rounded, size: 18),
                ])),
          SizedBox(
              height: compact
                  ? 7
                  : desktop
                      ? 12
                      : 18),
          SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                  onPressed: starting ? null : onToggle,
                  style: FilledButton.styleFrom(
                      backgroundColor: running ? Colors.white : gold,
                      foregroundColor: ink,
                      disabledBackgroundColor: mint,
                      disabledForegroundColor: green,
                      padding: EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: compact
                              ? 9
                              : desktop
                                  ? 12
                                  : 14)),
                  icon: Icon(
                      running ? Icons.stop_rounded : Icons.play_arrow_rounded),
                  label: Text(button,
                      style: const TextStyle(
                          fontWeight: FontWeight.w800, fontSize: 17)))),
          SizedBox(height: compact ? 5 : 9),
          Center(
              child: Tooltip(
                  message: [
                    if (windowTitle != null) windowTitle!,
                    if (windowAccess != null) windowAccess!
                  ].join('\n'),
                  child: Text(
                      windowTitle == null
                          ? '分析牌局，推荐当前最优走法。'
                          : '已选窗口 · $windowTitle',
                      maxLines: windowTitle == null ? null : 1,
                      overflow:
                          windowTitle == null ? null : TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          fontSize: 13,
                          height: 1.4,
                          color: Color(0xffc2ded3))))),
        ]));
  }

  Widget _stats(bool compact) {
    if (stats['tenScore'] != null) {
      final opening = stats['tenOpening'];
      return Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
              color: Colors.white,
              border: Border.all(color: line),
              borderRadius: BorderRadius.circular(18)),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _fit(Text('合了个十 · 预计 ${stats['tenScore']} 分',
                style: const TextStyle(
                    fontSize: 19, fontWeight: FontWeight.w800, color: green))),
            const Divider(height: 20, color: line),
            _row(
                '开局路线',
                _fit(Row(mainAxisSize: MainAxisSize.min, children: [
                  Text(opening == null ? '中途接入' : '可消 $opening 分',
                      style: _value),
                  if (opening != null && tenOpeningSaved != null)
                    FutureBuilder<bool>(
                        key: ObjectKey(tenOpeningSaved),
                        future: tenOpeningSaved,
                        builder: (context, result) => Text(
                            switch (result.data) {
                              true => '  ·  牌面已保存',
                              false => '  ·  牌面保存失败',
                              null => '  ·  正在保存牌面',
                            },
                            style: _meta.copyWith(
                                color: result.data == false
                                    ? const Color(0xffa74120)
                                    : green))),
                ]))),
            const SizedBox(height: 8),
            _row(
                '当前进度',
                _fit(Text(
                    '已消 ${stats['tenEaten']} 分 · 还可消 ${stats['tenLeft']} 分',
                    style: _value))),
            const SizedBox(height: 8),
            _row('剩余步数', _fit(Text('${stats['tenSteps']} 步', style: _value))),
            const Divider(height: 20, color: line),
            const Text('按金框拖选，蓝框预告下一组。预计分数按完整路线计算，未计入倒计时。', style: _meta),
          ]));
    }
    final intro = stats['intro'] == true;
    final remaining = items.keys.where((k) => inventory[k] ?? true).length;
    final hasData = !intro && stats.isNotEmpty;
    return Container(
        padding: compact
            ? const EdgeInsets.fromLTRB(12, 4, 12, 2)
            : const EdgeInsets.fromLTRB(15, 9, 15, 7),
        decoration: BoxDecoration(
            color: Colors.white,
            border: Border.all(color: line),
            borderRadius: BorderRadius.circular(desktop ? 18 : 21)),
        child: Column(children: [
          _statsHeader(intro),
          Divider(height: compact ? 16 : 20, color: line),
          _row('牌面评分',
              _options(const {1: '最优', 3: '前三', 110: '全部'}, limit, onLimit)),
          MergeSemantics(
              child: InkWell(
            onTap: onMultiStep == null ? null : () => onMultiStep!(!multiStep),
            child: _row(
                '多步推荐',
                Row(children: [
                  Expanded(
                      child: DefaultTextStyle.merge(
                          style: const TextStyle(
                              fontSize: 12, height: 1.3, color: muted),
                          child: const Wrap(children: [
                            Text('最多连点 6 张，'),
                            Text('会略微降低通关率'),
                          ]))),
                  Switch(
                      value: multiStep,
                      activeTrackColor: green,
                      onChanged: onMultiStep),
                ])),
          )),
          _row(
              '可用道具',
              SizedBox(
                  height: _height,
                  child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final e in items.entries) ...[
                          if (e.key != items.keys.first)
                            const SizedBox(width: 4),
                          _item(e.key, e.value),
                        ]
                      ])),
              note: hasData ? '$remaining / 4' : null),
          Divider(
              height: compact
                  ? 16
                  : desktop
                      ? 22
                      : 26,
              color: line),
          _row(
              '地图记忆',
              Row(children: [
                Expanded(child: _fit(Text(_mapSummary, style: _value))),
                if (cloudStatus != null) _action(cloudStatus!, onCloud),
              ])),
          const SizedBox(height: 2),
          _row('本地图案', _patterns()),
        ]));
  }

  Widget _statsHeader(bool intro) {
    final steps = stats['verifiedSteps'];
    final bolts = stats['collected'] ?? 0;
    return SizedBox(
        height: _height,
        child: Row(children: [
          Expanded(
              child: _fit(Row(mainAxisSize: MainAxisSize.min, children: [
            const Text('本局统计',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
            if (!intro && steps != null) ...[
              const SizedBox(width: 10),
              Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                      color: mint, borderRadius: BorderRadius.circular(7)),
                  child: Text(
                      stats['learning'] == false
                          ? '接入后 $steps 步'
                          : '已走 $steps 步',
                      style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 12,
                          color: green))),
            ],
            if (!intro && stats['profile'] == 'gold') ...[
              const SizedBox(width: 6),
              const Icon(Icons.bolt_rounded,
                  size: 18, color: Color(0xffcc7c00)),
              Text('$bolts 张', semanticsLabel: '已收集闪电 $bolts 张', style: _value),
            ],
          ]))),
          if (!intro && stats.isNotEmpty)
            _action(canFinish ? '确认已通关' : '清空本局', onReset),
        ]));
  }

  static const _meta = TextStyle(fontSize: 13, color: muted);
  static const _value =
      TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: ink);
  double get _height => desktop ? 36 : 40;

  Widget _row(String label, Widget value, {String? note}) => Row(children: [
        SizedBox(
            width: 66,
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              _fit(Text(label, style: _meta)),
              if (note != null)
                _fit(Text(note,
                    style: const TextStyle(
                        fontSize: 12,
                        height: 1.15,
                        color: green,
                        fontWeight: FontWeight.w600))),
            ])),
        Expanded(child: value)
      ]);

  Widget _fit(Widget child) => FittedBox(
      fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: child);

  Widget _action(String title, VoidCallback? action) => TextButton(
      onPressed: action,
      style: TextButton.styleFrom(
          foregroundColor: green,
          padding: const EdgeInsets.symmetric(horizontal: 5),
          minimumSize: Size(0, _height),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap),
      child: _fit(Text(title,
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600))));

  Widget _options<T>(
          Map<T, String> choices, T selected, ValueChanged<T>? change) =>
      Container(
        height: _height,
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
            color: const Color(0xfff2f5f1),
            borderRadius: BorderRadius.circular(10)),
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (final e in choices.entries)
            Expanded(
                child: Semantics(
                    selected: e.key == selected,
                    child: TextButton(
                      style: _button(
                          e.key == selected ? green : Colors.transparent),
                      onPressed: change == null
                          ? null
                          : () {
                              if (e.key != selected) change(e.key);
                            },
                      child: _fit(Text(e.value,
                          style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color:
                                  e.key == selected ? Colors.white : muted))),
                    ))),
        ]),
      );

  ButtonStyle _button(Color fill) => TextButton.styleFrom(
      minimumSize: Size.zero,
      padding: EdgeInsets.zero,
      backgroundColor: fill,
      disabledBackgroundColor: fill,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)));

  Widget _item(String key, String title) {
    final available = inventory[key] ?? true;
    return Expanded(
        child: Semantics(
            checked: available,
            child: TextButton(
              style: _button(available ? mint : const Color(0xfff1f2ef)),
              onPressed: onItem == null ? null : () => onItem!(key),
              child: _fit(Row(mainAxisSize: MainAxisSize.min, children: [
                if (available)
                  const Icon(Icons.check_rounded, size: 14, color: green),
                Text(title,
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: available ? green : muted,
                        decoration:
                            available ? null : TextDecoration.lineThrough))
              ])),
            )));
  }

  String get _mapSummary {
    if (stats['intro'] == true || stats.isEmpty) return '从第二关开局开始记录';
    if (stats['outOfSync'] == true) return '已保留上次确认的记录';
    final cloud = stats['cloudMap'];
    if (cloud != null) {
      final kind = cloud['kind'] == 'daily' ? '每日挑战' : '大世界';
      return '已匹配$kind · ${stats["known"]} 张';
    }
    if (stats['learning'] == false) return '中途接入，本局不记录地图';
    if (stats['known'] == null) return '等待识别';
    final prefix = stats['paid'] == true
        ? '领奖前'
        : stats['complete'] == true
            ? '已记全'
            : stats['matched'] == true
                ? '同图已记'
                : '已记';
    return '$prefix ${stats['known']} 个牌位';
  }

  Widget _patterns() {
    final count = patternCount ?? stats['patterns'] as int?;
    final label = count == null ? '未读取' : '$count / $patternCapacity';
    return LayoutBuilder(builder: (context, size) {
      return Row(children: [
        Expanded(child: LayoutBuilder(builder: (_, remaining) {
          final text = _fit(Text(label, style: _value));
          if (remaining.maxWidth < 85) {
            return Align(alignment: Alignment.centerLeft, child: text);
          }
          return Row(children: [
            ConstrainedBox(
                constraints: BoxConstraints(maxWidth: remaining.maxWidth * .60),
                child: text),
            const SizedBox(width: 7),
            Expanded(
                child: LinearProgressIndicator(
                    value: (count ?? 0) / patternCapacity,
                    borderRadius: BorderRadius.circular(5),
                    minHeight: 5,
                    color: green,
                    backgroundColor: line)),
          ]);
        })),
        const SizedBox(width: 6),
        ConstrainedBox(
            constraints: BoxConstraints(maxWidth: size.maxWidth * .24),
            child: _action('预览', onPreview)),
        const SizedBox(width: 6),
        ConstrainedBox(
            constraints: BoxConstraints(maxWidth: size.maxWidth * .44),
            child: _action('更换图案包', onChangeSkin)),
      ]);
    });
  }
}
