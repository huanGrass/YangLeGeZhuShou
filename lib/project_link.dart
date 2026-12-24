import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'failure.dart' show images;
import 'updates.dart';

const projectQqGroup = '729752949';

Future<void> openProjectLink(String path) async {
  if (!RegExp(r'^(?:/releases(?:/tag/[0-9a-zA-Z.+_-]{1,100})?)?$')
      .hasMatch(path)) {
    throw ArgumentError.value(path, 'path');
  }
  if (Platform.isAndroid) {
    return images.invokeMethod<void>('openProject', path);
  }
  final system = Platform.environment['SystemRoot'] ?? r'C:\Windows';
  await Process.start('$system/explorer.exe', ['$projectUrl$path'],
      mode: ProcessStartMode.detached);
}

Future<void> showProjectUrl(BuildContext context, String url) =>
    showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
              scrollable: true,
              title: const Text('无法打开浏览器'),
              content: SelectableText(url),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('关闭')),
                FilledButton(
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: url));
                      if (ctx.mounted) Navigator.pop(ctx);
                    },
                    child: const Text('复制链接')),
              ],
            ));
