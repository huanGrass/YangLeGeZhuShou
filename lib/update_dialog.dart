import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'preview.dart';
import 'project_link.dart';
import 'updates.dart';

class UpdateDialog extends StatefulWidget {
  const UpdateDialog(
      {super.key,
      required this.checker,
      required this.openPage,
      required this.onChecked});
  final UpdateChecker checker;
  final Future<void> Function(String tag) openPage;
  final ValueChanged<bool> onChecked;

  @override
  State<UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<UpdateDialog> {
  bool _checking = true;
  String? _error;
  AppRelease? _latest;
  bool get _upgrade => _latest != null && _latest!.version > currentVersion;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    try {
      final result = await widget.checker.check();
      if (!mounted) return;
      _latest = result;
      widget.onChecked(_upgrade);
    } catch (e) {
      _error = switch (e) {
        TimeoutException() => '连接 GitHub 超时，请稍后重试。',
        HttpException(message: 'GitHub 404') => '暂时无法访问发布页，项目可能还未公开。',
        HttpException(message: 'GitHub 403' || 'GitHub 429') =>
          'GitHub 暂时限制了请求频率，请稍后重试。',
        _ => '暂时无法从 GitHub 获取版本信息，请检查网络后重试。',
      };
    }
    if (mounted) setState(() => _checking = false);
  }

  Future<void> _open() async {
    try {
      await widget.openPage(_latest?.tag ?? '');
    } catch (_) {
      if (!mounted) return;
      final url = _latest?.page.toString() ?? releasesUrl;
      await showProjectUrl(context, url);
    }
  }

  @override
  Widget build(BuildContext context) {
    final latest = _latest;
    final title = _checking
        ? '正在检查更新'
        : _error != null
            ? '检查失败'
            : _upgrade
                ? '发现新版本 ${latest!.tag}'
                : '检查更新';
    final message = _error ??
        (latest == null
            ? '最近的公开版本中还没有适合这台设备的安装包。'
            : _upgrade
                ? projectQqGroup.isEmpty
                    ? '可从 GitHub 下载。'
                    : '若网站打不开，可到QQ 群 $projectQqGroup 下载'
                : latest.version == currentVersion
                    ? '已是最新版本。'
                    : '已发布的版本为 ${latest.tag}，当前版本更新，无需下载。');
    return AlertDialog(
      scrollable: true,
      title: Text(title),
      content: SizedBox(
          width: 330,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('当前版本  v$appVersion\n${widget.checker.target.label}',
                  style: const TextStyle(color: muted, height: 1.5)),
              const SizedBox(height: 16),
              if (_checking)
                const LinearProgressIndicator()
              else ...[
                if (_upgrade) ...[
                  SelectableText(message, style: const TextStyle(height: 1.5)),
                  const SizedBox(height: 10),
                  SelectableText(latest!.file,
                      style: const TextStyle(
                          color: green, fontWeight: FontWeight.w600)),
                ] else
                  Text(message, style: const TextStyle(height: 1.5)),
              ],
            ],
          )),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(_upgrade ? '稍后再说' : '关闭')),
        if (_error != null)
          TextButton(
              onPressed: () {
                setState(() {
                  _checking = true;
                  _error = null;
                });
                _check();
              },
              child: const Text('重试')),
        if (!_checking && (_upgrade || _error != null))
          FilledButton(
              onPressed: _open, child: Text(_upgrade ? '前往下载' : '打开发布页')),
      ],
    );
  }
}
