import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';

/// 村证书仓库。
///
/// 一村一套部署，每村一套证书（server.crt / client.crt / client.key）。
/// APK 里内置的是"打包时那个村"的证书；换村时不必重装 APK，
/// 只需在设置页导入该村的三个证书文件，导入的证书优先于内置证书。
class CertStore {
  static const String assetDir = 'assets/certs';
  static const List<String> fileNames = ['server.crt', 'client.crt', 'client.key'];

  static Directory? _dir;

  /// 导入证书存放目录：应用私有目录/certs（不随卸载以外的方式被覆盖）
  static Future<Directory> dir() async {
    if (_dir != null) return _dir!;
    final docs = await getApplicationDocumentsDirectory();
    final d = Directory('${docs.path}${Platform.pathSeparator}certs');
    if (!await d.exists()) {
      await d.create(recursive: true);
    }
    _dir = d;
    return d;
  }

  /// 读取证书：先找导入的，再回落到 APK 内置的
  static Future<Uint8List?> load(String name) async {
    try {
      final d = await dir();
      final f = File('${d.path}${Platform.pathSeparator}$name');
      if (await f.exists()) {
        final bytes = await f.readAsBytes();
        if (bytes.isNotEmpty) return bytes;
      }
    } catch (_) {
      // 读不到导入证书就回落内置证书
    }
    try {
      final data = await rootBundle.load('$assetDir/$name');
      return data.buffer.asUint8List();
    } catch (_) {
      return null;
    }
  }

  /// 当前是否有导入的证书（true 表示用的不是打包内置证书）
  static Future<bool> hasImported() async {
    try {
      final d = await dir();
      for (final name in fileNames) {
        if (await File('${d.path}${Platform.pathSeparator}$name').exists()) {
          return true;
        }
      }
    } catch (_) {}
    return false;
  }

  /// 当前实际使用的证书来源描述，用于设置页显示
  static Future<String> statusText() async {
    final imported = await hasImported();
    return imported ? '已导入本村证书' : '使用内置证书（打包时的村）';
  }

  /// 从用户选择的文件里导入证书；返回 (已导入, 仍缺少)
  static Future<(List<String>, List<String>)> importFromFiles(
      List<String> paths) async {
    final d = await dir();
    final imported = <String>[];
    for (final p in paths) {
      final name = p.split(RegExp(r'[\\/]')).last.trim();
      if (!fileNames.contains(name)) continue;
      final target = File('${d.path}${Platform.pathSeparator}$name');
      await target.writeAsBytes(await File(p).readAsBytes(), flush: true);
      imported.add(name);
    }
    final missing = <String>[];
    for (final name in fileNames) {
      if (!await File('${d.path}${Platform.pathSeparator}$name').exists()) {
        missing.add(name);
      }
    }
    return (imported, missing);
  }

  /// 清除导入的证书，回到 APK 内置证书
  static Future<void> clearImported() async {
    final d = await dir();
    for (final name in fileNames) {
      final f = File('${d.path}${Platform.pathSeparator}$name');
      if (await f.exists()) {
        await f.delete();
      }
    }
  }
}