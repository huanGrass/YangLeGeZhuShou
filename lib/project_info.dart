import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'failure.dart' show images;
import 'preview.dart' show ink, green, muted, line, mint;
import 'project_link.dart';
import 'updates.dart';

const _gift = 'assets/wechat-appreciation.jpg';
const _giftBackground = Color(0xfffff7e3);
const _giftBorder = Color(0xffeddfbd);
const _giftInk = Color(0xff684212);
const _giftHeart = Color(0xffd27831);

void _showGift(BuildContext context, bool desktop) {
  showDialog<void>(
      context: context, builder: (_) => _GiftDialog(desktop: desktop));
}

class ProjectShortcuts extends StatelessWidget {
  const ProjectShortcuts({
    super.key,
    required this.desktop,
    required this.hasUpdate,
    required this.onUpdates,
  });

  final bool desktop, hasUpdate;
  final VoidCallback onUpdates;

  @override
  Widget build(BuildContext context) {
    // Use the cached manifest so the home screen never decodes the QR poster.
    return FutureBuilder<AssetManifest>(
        future:
            AssetManifest.loadFromAssetBundle(DefaultAssetBundle.of(context)),
        builder: (context, snapshot) => Row(children: [
              if (snapshot.data?.getAssetVariants(_gift) != null) ...[
                _button(Icons.favorite_rounded, '赞赏作者',
                    () => _showGift(context, desktop),
                    background: _giftBackground,
                    border: _giftBorder,
                    foreground: _giftInk,
                    iconColor: _giftHeart),
                const SizedBox(width: 12),
              ],
              _button(Icons.system_update_alt_rounded,
                  hasUpdate ? '发现新版本' : '检查更新', onUpdates),
            ]));
  }

  Widget _button(IconData icon, String label, VoidCallback action,
          {Color background = Colors.white,
          Color border = line,
          Color foreground = green,
          Color iconColor = green}) =>
      Expanded(
          child: OutlinedButton(
              onPressed: action,
              style: OutlinedButton.styleFrom(
                  backgroundColor: background,
                  foregroundColor: foreground,
                  side: BorderSide(color: border),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16)),
                  minimumSize: Size(0, desktop ? 48 : 56),
                  visualDensity: VisualDensity.standard,
                  padding: const EdgeInsets.all(10)),
              child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(icon, color: iconColor, size: 19),
                    const SizedBox(width: 8),
                    Text(label,
                        style: const TextStyle(
                            fontSize: 14, fontWeight: FontWeight.w600)),
                  ]))));
}

class ProjectInfoPage extends StatelessWidget {
  const ProjectInfoPage({
    super.key,
    required this.desktop,
    required this.onUpdates,
    this.openLink = openProjectLink,
    this.qqGroup = projectQqGroup,
  });

  final bool desktop;
  final VoidCallback onUpdates;
  final Future<void> Function(String) openLink;
  final String qqGroup;

  Future<void> _copyGroup(BuildContext context) async {
    var message = '群号已复制，请在 QQ 中搜索群聊';
    try {
      await Clipboard.setData(ClipboardData(text: qqGroup));
    } on PlatformException {
      message = '复制失败，请在 QQ 中搜索群号 $qqGroup';
    }
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _visit(BuildContext context, String path) async {
    try {
      await openLink(path);
    } catch (_) {
      if (context.mounted) await showProjectUrl(context, '$projectUrl$path');
    }
  }

  @override
  Widget build(BuildContext context) {
    final tight = MediaQuery.sizeOf(context).height -
            MediaQuery.paddingOf(context).vertical <
        620;
    final gap = SizedBox(height: tight ? 12 : 16);
    return _Page('项目信息', [
      _identity(tight),
      gap,
      _Menu([
        _Link(Icons.system_update_alt_rounded, '检查更新', onUpdates),
        _Link(Icons.history_rounded, '版本说明', () => _notes(context)),
        _Link(Icons.language_rounded, '项目主页', () => _visit(context, ''),
            detail: 'GitHub', trailing: Icons.north_east_rounded),
        if (qqGroup.isNotEmpty)
          _Link(Icons.groups_outlined, 'QQ 群', () => _copyGroup(context),
              subtitle: '反馈问题或建议',
              detail: qqGroup,
              trailing: Icons.copy_rounded,
              hint: '复制群号'),
      ]),
      // A checkout without the optional, private JPEG has no donation UI.
      Image.asset(_gift,
          excludeFromSemantics: true,
          errorBuilder: (_, __, ___) => const SizedBox.shrink(),
          frameBuilder: (context, image, frame, _) => frame == null
              ? const SizedBox.shrink()
              : Column(children: [
                  gap,
                  _SupportCard(image: image, desktop: desktop, tight: tight),
                ])),
    ]);
  }

  Widget _identity(bool tight) {
    final size = tight ? 60.0 : 70.0;
    return DecoratedBox(
      decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xff135541), Color(0xff0b372f)])),
      child: Stack(alignment: Alignment.centerLeft, children: [
        for (final offset in [0.0, 19.0, 38.0])
          Positioned(
              right: -38 + offset,
              top: -24 - offset * .55,
              child: Transform.rotate(
                  angle: .38,
                  child: Container(
                      width: 102,
                      height: 102,
                      decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(26),
                          border: Border.all(
                              color: const Color(0x2095eabe), width: 1.6))))),
        Padding(
          padding: EdgeInsets.all(tight ? 16 : 20),
          child: Row(children: [
            Image.asset('assets/app_icon.png',
                width: size, height: size, excludeFromSemantics: true),
            const SizedBox(width: 14),
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  const FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(appName,
                          style: TextStyle(
                              color: Colors.white,
                              fontSize: 21,
                              fontWeight: FontWeight.w800))),
                  const SizedBox(height: 6),
                  Wrap(
                      spacing: 10,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        const Text('huanGrass',
                            style: TextStyle(
                                color: Color(0xffceecdd), fontSize: 14)),
                        Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                                color: const Color(0x22d0ffe7),
                                borderRadius: BorderRadius.circular(6)),
                            child: const Text('v$appVersion',
                                style: TextStyle(
                                    fontSize: 12,
                                    color: Color(0xffe3f9eb),
                                    fontWeight: FontWeight.w600))),
                      ]),
                ])),
          ]),
        ),
      ]),
    );
  }
}

class _Page extends StatelessWidget {
  const _Page(this.title, this.children);
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final tight = MediaQuery.sizeOf(context).width < 360;
    return CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): () =>
              Navigator.maybePop(context),
        },
        child: Focus(
          autofocus: true,
          child: Scaffold(
              body: SafeArea(
                  child: Align(
                      alignment: Alignment.topCenter,
                      child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 500),
                          child: Column(children: [
                            SizedBox(
                                height: 54,
                                child: NavigationToolbar(
                                    leading: TextButton.icon(
                                        onPressed: () =>
                                            Navigator.maybePop(context),
                                        icon: const Icon(
                                            Icons.arrow_back_ios_new_rounded,
                                            size: 16),
                                        label: const Text('返回')),
                                    middle: Text(title,
                                        style: const TextStyle(
                                            fontSize: 18,
                                            fontWeight: FontWeight.w700)))),
                            Expanded(
                                child: ListView(
                                    padding: EdgeInsets.fromLTRB(
                                        tight ? 12 : 16,
                                        6,
                                        tight ? 12 : 16,
                                        16),
                                    children: children)),
                          ]))))),
        ));
  }
}

class _Menu extends StatelessWidget {
  const _Menu(this.links);
  final List<_Link> links;

  @override
  Widget build(BuildContext context) => Material(
      color: Colors.white,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: const BorderSide(color: line)),
      child: Column(children: [
        for (final link in links) ...[
          if (link != links.first)
            const Divider(height: 1, indent: 58, endIndent: 16, color: line),
          link,
        ],
      ]));
}

class _Link extends StatelessWidget {
  const _Link(this.icon, this.title, this.action,
      {this.subtitle,
      this.detail,
      this.trailing = Icons.chevron_right_rounded,
      this.hint});
  final IconData icon;
  final String title;
  final VoidCallback action;
  final String? subtitle, detail;
  final IconData trailing;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height < 620 ? 52.0 : 60.0;
    return InkWell(
        onTap: action,
        child: Container(
            constraints: BoxConstraints(minHeight: height),
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 7),
            child: Row(children: [
              Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                      color: mint, borderRadius: BorderRadius.circular(10)),
                  child: Icon(icon, size: 19, color: green)),
              const SizedBox(width: 11),
              Expanded(
                  child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    Text(title,
                        style: const TextStyle(
                            color: ink,
                            fontWeight: FontWeight.w600,
                            fontSize: 15)),
                    if (subtitle != null) ...[
                      const SizedBox(height: 2),
                      Text(subtitle!,
                          style: const TextStyle(color: muted, fontSize: 12)),
                    ],
                  ])),
              if (detail != null)
                Text(detail!,
                    style: const TextStyle(color: muted, fontSize: 13)),
              const SizedBox(width: 6),
              Icon(trailing,
                  color: muted,
                  semanticLabel: hint,
                  size: trailing == Icons.chevron_right_rounded ? 21 : 17),
            ])));
  }
}

void _push(BuildContext context, String title, List<Widget> children) {
  Navigator.push<void>(
      context, MaterialPageRoute(builder: (_) => _Page(title, children)));
}

void showTroubleshooting(BuildContext context,
    {required bool desktop, bool expandWaiting = false}) {
  _push(context, '疑难解答', [
    if (desktop)
      const _Question('找不到游戏或选错窗口？', [
        '点首页的「选择窗口」，按标题、尺寸和位置选中游戏窗口。列表里没有时，先还原游戏窗口再点「刷新」。',
        '手动选择后只跟踪该窗口。游戏窗口关闭后请重新选择并启动提示，或选「自动查找」恢复默认方式。',
        '每个窗口分别记录步数、道具和断点。切回原窗口即可继续，「清空本局」只影响当前窗口。',
      ])
    else
      _Question(
        '一直显示「等待游戏画面」？',
        const [
          '进入第二关后，看不到小羊就检查悬浮窗权限。',
          '共享异常时助手会自动尝试重连。点黄色感叹号可查看原因，回到助手可查看记录或重新授权。',
          '点悬浮球或首页的「保存诊断图」可保留报错时的共享画面。画面可能包含其他应用，分享前请给个人信息打码。',
          '手机上看着清晰，共享画面却模糊或空白？请检查系统的「屏幕共享保护」是否保护了微信或抖音，并确认已共享整个屏幕。',
        ],
        expanded: expandWaiting,
      ),
    _Question('玩到一半识别不了？', [
      '先等变色动画结束。背景变了就切回「经典主题」。',
      '取牌无法确认时请先停手，助手会保留进度并自动核对。仍未恢复可保存诊断图，再到游戏中重开一局。',
      desktop
          ? '换了整套图案才点「更换图案包」，重新学习会清除旧图案和所有窗口的断点。'
          : '换了整套图案才点「更换图案包」，重新学习会清除旧图案和本局断点。',
    ]),
  ]);
}

class _Question extends StatelessWidget {
  const _Question(this.title, this.paragraphs, {this.expanded = false});
  final String title;
  final List<String> paragraphs;
  final bool expanded;

  @override
  Widget build(BuildContext context) {
    final shape = RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: line));
    return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: ExpansionTile(
          key: PageStorageKey(title),
          initiallyExpanded: expanded,
          shape: shape,
          collapsedShape: shape,
          backgroundColor: Colors.white,
          collapsedBackgroundColor: Colors.white,
          collapsedIconColor: green,
          title: Text(title,
              style:
                  const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Divider(height: 1, color: line),
            for (final paragraph in paragraphs)
              Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(paragraph,
                      style: const TextStyle(fontSize: 14, height: 1.6))),
          ],
        ));
  }
}

void _notes(BuildContext context) {
  const history = [
    (
      '2.0.6',
      'Windows 和安卓会按金框推荐的牌判断是否需要复活。取牌后会占满第七格，且不能立即三消或触发闪电领奖时，提前显示「这一步需要复活」。\n\n'
          '撤回后，接下来两步会尽量避开刚退回的那张牌。若重新取回可以三消，仍可推荐。\n\n'
          '「本局统计」新增「取牌核对」，默认使用「自动校准」。复活后明牌延迟出现等情况下，助手可以根据牌面和上次推荐推算进度，保留已确认的断点。只想在核对成功后继续提示，可选「严格核对」。\n\n'
          '改进闪电领奖后叠牌变化的核对。在完整匹配的部分大世界地图上，调整追闪电的时机、开堆顺序和道具选择。'
    ),
    (
      '2.0.5',
      '闪电关按匹配到的云图目标计数。需要 12 张闪电时，收集到第 10 张后会继续推荐。修复只差最后一张、场上仍有有效闪电却停推的问题。\n\n'
          '改进 12 张闪电关的开堆和道具选择。领奖后重新估计牌堆深度，优先考虑移出区能参与的配对。\n\n'
          '变色牌采样位置略有偏移时，会用附近像素复核（R06）。图案大小不同时，结合缩放和颜色复核（R07）。改进蓝色底边残留导致同一图案在牌面和底槽被认成两种牌的问题。\n\n'
          '变色关连续取两张普通牌触发三消和变色时，若能确认取牌顺序和结果，助手会接着提示（P01）。\n\n'
          '未匹配完整地图时，改进拐弯叠牌露出相同图案后的取牌核对（P04）。已匹配完整地图时的修复自 2.0.2 起提供。'
    ),
    (
      '2.0.4',
      '更新选牌策略（R2）。完整匹配云图后自动启用，无需修改设置。\n\n'
          '普通关结合已见牌和每种图案的总张数，估计还有多少张同图案牌未露出，比较先翻哪一堆更容易接着消除。\n\n'
          '底槽已有 4～6 张牌时，部分局面会多推演几种取牌顺序。没有明确的三消路线时，还会比较继续取牌和使用道具的效果。闪电倒计时期间仍优先抢闪电。\n\n'
          '变色关会区分普通牌和变色牌。能确认某种图案只出现在变色牌上时，会调整取牌和移开遮挡牌的顺序。\n\n'
          '闪电关会区分固定和随机闪电，洗牌时考虑倒计时是否已结束。领奖后重新估计剩余牌，核对移出区还能用哪些牌。\n\n'
          '在完整匹配云图的 30 种布局、30,720 局配对模拟中，2.0.2 和 R2 的通关率分别为 63.01% 和 69.14%。模拟结果仅供参考，实际通关率会随地图、发牌和操作变化。'
    ),
    (
      '2.0.3',
      '改进普通关卡的取牌核对（P01）。复活或移出后，连续取走暂存区和牌面上的牌时，助手会一起核对底槽和剩余牌位。\n\n'
          '如果漏过多层牌，无法还原中间步数，但能确认牌面衔接且明牌可三消，助手会保留原断点，按当前牌面继续给出单步提示。步数从重新接入时开始计算。'
    ),
    (
      '2.0.2',
      '修复叠牌转弯时，取牌后露出相同图案，助手仍提示等待的问题（P04）。\n\n'
          '改进换局、连续取牌和取走移出区的牌后对牌面的核对（P01）。减少同一图案在变色牌和普通牌上大小不同导致的图案库超限提示（R07）。'
    ),
    (
      '2.0.1',
      '修复部分变色关匹配完整云图后仍未启用专用选牌策略的问题。遇到 21 张变色牌的地图时，助手会按实际数量推演变色后的牌面，复核选牌和道具建议。'
    ),
    (
      '2.0.0',
      '独立安装，可与 1.x 共存。名称和图标保持不变，首页可查看版本号。两版分别保存图案库、地图记忆和设置。安卓首次使用需重新授权。\n\n'
          '改进多步推荐中的取牌核对和遮挡判断。共享画面异常时，安卓可手动保存带有当时画面的诊断图，分享前请遮住个人信息。\n\n'
          '新增快速道具复核方案，按地图测试结果选用。已有的完整复核方案仍然可用。'
    ),
    (
      '1.0.17',
      '每日挑战和大世界的云地图已更换下载地址。请升级到 1.0.17 或更高版本，继续同步每天的新地图。\n\n'
          '改进牌面和底槽的图案识别。核对牌面后，助手会自动修正部分位置偏移的旧图案，无需清空图案库。\n\n'
          '安卓新增共享画面模糊提示（C07），方便排查屏幕共享保护。两端都改进了底槽识别失败时的提示。\n\n'
          '本版移除「合了个十」提示，专注于《羊了个羊》的识别和选牌。'
    ),
    (
      '1.0.16',
      '新增「合了个十」提示。按金框拖选，蓝框预告下一组。助手会在本机保存完整开局和路线，改走其他组合后会重新规划。\n\n'
          '改进普通玩法开局选牌、拆堆和道具使用。单步和多步优先核对每一步的预期牌面。多步推荐中途停手，牌面符合预期就保留剩余编号。Windows 上飞牌短暂遮住后续目标时也会保留提示。\n\n'
          'Windows 新增启动检查和窗口权限诊断。安卓共享异常时会尝试重连，点悬浮球可查看原因并重新检测。两端都可在首页点「查看记录」回看最近一次异常。'
    ),
    (
      '1.0.15',
      'Windows 和安卓新增「多步推荐」，默认关闭。在「本局统计」中开启后，普通玩法完整匹配地图时，部分牌面会标出 2～6 张可连点的明牌。按编号先点金框，再点蓝框。点完一组或中途停手约 0.8 秒，助手会重新核对牌面。\n\n'
          '「前三」和「全部」保留更多牌的初选分。常规复核以初选最高分为基准，金框显示本步最高分。改进洗牌、盲堆变化和连续取牌后的进度核对，优化完整地图下的选牌计算。'
    ),
    (
      '1.0.14',
      '普通玩法完整匹配地图后，助手会按布局选择策略。遇到两组深牌堆时，改进开局拆堆、中盘选牌和道具使用时机。修复部分浅绿色闪电牌漏识别的问题。\n\n'
          '改进复活、连续取牌和原位露出相同图案后的进度核对。无法确认时保留上次进度，诊断图会对比前后牌面。安卓提示更新超时延长至 10 秒，诊断图新增各阶段耗时。\n\n'
          '首页「本局统计」下方新增「检查更新」和「赞赏作者」入口。'
    ),
    (
      '1.0.13',
      'Windows 新增「选择窗口」。多个游戏窗口分别记录步数、道具和断点，切回原窗口可继续核对。旧版 Windows 断点没有窗口信息，升级后保留图案库和地图记忆，从当前牌面重新核对。\n\n'
          '改进灰色和木质底槽识别，减少像素噪声引起的误报。改进盲堆取牌、移出、复活和重开后的进度核对。保存诊断图时优先保留触发异常的画面。'
    ),
    (
      '1.0.12',
      '游戏上方会显示持续出现的识别问题和排查建议。底槽识别失败时标出对应格子，疑似主题不兼容时提醒切回「经典主题」。安卓改进共享画面为空时的提示。首页或安卓悬浮球可保存诊断图。\n\n'
          '开局匹配闪电云图后，如果最多只能错过 2 张闪电，助手会从开局优先收集闪电，同时检查底槽是否安全。其他闪电局沿用原来的选牌策略。'
    ),
    (
      '1.0.11',
      '改进普通、闪电和变色玩法的选牌策略。修复领奖后残留闪电牌可能导致的识别异常，改进盲堆取牌、移出和复活后的进度核对。复活已用或无法确认时，「前三」和「全部」也会过滤填满底槽却无法三消或领奖的走法。'
    ),
    (
      '1.0.10',
      '修复底槽中带完整浅色边框的闪电牌可能被当成普通牌的问题。收集第 10 张闪电后，助手会等待奖励结算，再给出下一步提示。改进领奖前后的断点恢复，减少失步和重复计步。'
    ),
    (
      '1.0.9',
      '首页隐藏「当前玩法」选项，助手自动识别普通、闪电和变色玩法。改进盲堆取牌核对和断点恢复，减少轻微偏移引起的误报和重复计步。改善半遮挡变色牌的识别，减少将动画中的缩小图案误存到本地图库的情况。道具用完后，底槽已有 4 张牌且没有确定的三消路线时，提示「试探」，安卓金框也会标出「试探」。'
    ),
    (
      '1.0.8',
      '改进盲堆和变色牌的取牌核对，自动纠正部分位置和层数偏差，减少误报和多余等待。加快评分和长局恢复。首页新增「本地图案」预览和「疑难解答」，「检查更新」移到「更多」。安卓等待游戏画面超过 10 秒时可直接查看排查方法。'
    ),
    (
      '1.0.7',
      '改进变色牌识别，减少画面缩小后金边变暗、上边缘被邻牌遮住时的漏识。修复取走牌面上的牌时，盲堆轻微抖动可能导致助手误报「还不能确定取走了哪张牌」的问题。'
    ),
    (
      '1.0.6',
      '盲堆连续出现相同图案时，助手会结合牌堆移动和地图自动核对。改进了普通、变色和闪电关的选牌策略，优化了残局试探提示和灰色、木质底槽的识别。'
    ),
    (
      '1.0.5',
      'Windows 和安卓自动同步当天的每日挑战和大世界地图。第二关开局匹配后即可使用完整的牌位和遮挡关系。点「云图已同步」可查看详情。断网时优先使用当天缓存，未匹配时继续使用本地记忆。'
    ),
    (
      '1.0.4',
      '安卓减少了临近通关时因小羊走动而一直等待画面稳定的情况。两端改进了变色牌浅色金边和蓝色图案的识别，修复了部分设备上绿色底槽偏色导致识别失败的问题。'
    ),
    (
      '1.0.3',
      '修复长屏上方漏牌、木质底槽偏色时识别失败的问题。开局漏识的牌可在画面完整后补齐。安卓点开小羊可查看识别状态，异常持续 3 秒后会显示黄色感叹号。'
    ),
    ('1.0.2', '修复同图重开时盲堆位置偏移、复活后移出再启动助手时进度接不上的问题。更新弹窗新增 QQ 群下载提示。'),
    (
      '1.0.1',
      '建议使用移出、撤回或洗牌时，Windows 和安卓都会用动态金框和四个箭头标出对应按钮。按钮变灰或位置不明确时，只显示文字提示。'
    ),
    (
      '1.0.0',
      '羊了个助手首版。支持 Windows 和安卓，从第二关开始用金框标出下一张推荐牌。支持普通、闪电和变色玩法，可学习自定义图案和地图结构。'
    ),
  ];
  _push(context, '版本说明', [
    for (final (version, note) in history)
      Padding(
          padding: const EdgeInsets.only(bottom: 20, left: 5, right: 5),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('v$version${version == appVersion ? '  ·  当前版本' : ''}',
                style: const TextStyle(
                    fontWeight: FontWeight.w700, fontSize: 16, color: green)),
            const SizedBox(height: 6),
            Text(note, style: const TextStyle(fontSize: 14, height: 1.65)),
          ])),
  ]);
}

// Display the square inside the original 1152 px WeChat poster. Only the
// viewport changes. Saving to the phone always uses the original JPEG.
Widget _code(Widget image, double size) => SizedBox.square(
    dimension: size,
    child: ClipRect(
        child: FittedBox(
      child: SizedBox.square(
          dimension: 502,
          child: Stack(children: [
            Positioned(
                left: -325, top: -190, width: 1152, height: 1152, child: image),
          ])),
    )));

class _SupportCard extends StatelessWidget {
  const _SupportCard(
      {required this.image, required this.desktop, required this.tight});
  final Widget image;
  final bool desktop, tight;

  @override
  Widget build(BuildContext context) {
    return Material(
        clipBehavior: Clip.antiAlias,
        color: _giftBackground,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: const BorderSide(color: _giftBorder)),
        child: InkWell(
          onTap: () => _showGift(context, desktop),
          child: Padding(
              padding: EdgeInsets.all(tight ? 14 : 18),
              child: Row(children: [
                Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      const Row(children: [
                        Icon(Icons.favorite_rounded,
                            size: 19, color: _giftHeart),
                        SizedBox(width: 6),
                        Flexible(
                            child: Text('支持作者',
                                style: TextStyle(
                                    fontSize: 16,
                                    color: _giftInk,
                                    fontWeight: FontWeight.w700))),
                      ]),
                      const SizedBox(height: 5),
                      const Text('免费开源，赞赏随心。',
                          style: TextStyle(
                              fontSize: 13,
                              color: Color(0xff846338),
                              height: 1.5)),
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                            color: const Color(0xffffe5a1),
                            borderRadius: BorderRadius.circular(10)),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          const Icon(Icons.zoom_in_rounded,
                              size: 18, color: _giftInk),
                          const SizedBox(width: 4),
                          Flexible(
                              child: Text(desktop ? '放大赞赏码' : '查看赞赏码',
                                  style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      color: _giftInk))),
                        ]),
                      ),
                    ])),
                const SizedBox(width: 8),
                Container(
                    padding: const EdgeInsets.all(5),
                    decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(14)),
                    child: _code(image, tight ? 90 : 106)),
              ])),
        ));
  }
}

class _GiftDialog extends StatefulWidget {
  const _GiftDialog({required this.desktop});
  final bool desktop;
  @override
  State<_GiftDialog> createState() => _GiftDialogState();
}

class _GiftDialogState extends State<_GiftDialog> {
  bool _saving = false;
  String? _message;

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      final data = await rootBundle.load(_gift);
      final where = await images.invokeMethod<String>('saveImage', {
        'name': 'tile-appreciation.jpg',
        'bytes':
            data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      });
      _message = where == null ? null : '已保存到$where';
    } catch (_) {
      _message = '保存失败，请重试或手动截图。';
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => Dialog(
      insetPadding: const EdgeInsets.all(18),
      backgroundColor: Colors.white,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 352),
        child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 22),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Row(children: [
                const Expanded(
                    child: Text('微信赞赏',
                        style: TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 18))),
                IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded)),
              ]),
              const SizedBox(height: 6),
              _code(Image.asset(_gift, semanticLabel: '微信赞赏码'), 268),
              const SizedBox(height: 16),
              Text(
                  _message ??
                      (widget.desktop
                          ? '用微信扫一扫，感谢你的支持！'
                          : '保存后，打开微信扫一扫，从相册选择图片。'),
                  textAlign: TextAlign.center,
                  style:
                      const TextStyle(color: muted, fontSize: 14, height: 1.5)),
              if (!widget.desktop) ...[
                const SizedBox(height: 14),
                FilledButton.icon(
                    onPressed: _saving ? null : _save,
                    style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 20, vertical: 12)),
                    icon: const Icon(Icons.save_alt_rounded, size: 19),
                    label: Text(_saving ? '正在保存…' : '保存到相册')),
              ]
            ])),
      ));
}
