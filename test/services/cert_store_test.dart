import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:population_mobile/services/cert_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('导入的证书优先于内置证书，清除后回落内置', () async {
    final docs = Directory.systemTemp.createTempSync('cert_docs');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => docs.path,
    );

    // 初始：没有导入证书，用的是打包内置证书
    expect(await CertStore.hasImported(), isFalse);
    expect(await CertStore.statusText(), contains('内置'));

    // 模拟用户选中的三个证书文件
    final src = Directory.systemTemp.createTempSync('cert_src');
    final names = ['server.crt', 'client.crt', 'client.key'];
    for (final n in names) {
      File('${src.path}${Platform.pathSeparator}$n')
          .writeAsStringSync('IMPORTED-$n');
    }

    final (imported, missing) = await CertStore.importFromFiles(
      names.map((n) => '${src.path}${Platform.pathSeparator}$n').toList(),
    );
    expect(imported.toSet(), names.toSet());
    expect(missing, isEmpty);
    expect(await CertStore.hasImported(), isTrue);
    expect(await CertStore.statusText(), contains('已导入'));

    // 读取时应当拿到导入的证书，而不是 assets 里的
    final server = await CertStore.load('server.crt');
    expect(String.fromCharCodes(server!), 'IMPORTED-server.crt');

    // 清除后回落到内置证书
    await CertStore.clearImported();
    expect(await CertStore.hasImported(), isFalse);
    final builtin = await CertStore.load('server.crt');
    expect(String.fromCharCodes(builtin!), contains('BEGIN CERTIFICATE'));
  });

  test('只选了一部分证书时报告缺失文件', () async {
    final docs = Directory.systemTemp.createTempSync('cert_docs2');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => docs.path,
    );
    await CertStore.clearImported();

    final src = Directory.systemTemp.createTempSync('cert_src2');
    final only = File('${src.path}${Platform.pathSeparator}server.crt')
      ..writeAsStringSync('ONLY-SERVER');

    final (imported, missing) =
        await CertStore.importFromFiles([only.path]);
    expect(imported, ['server.crt']);
    expect(missing.toSet(), {'client.crt', 'client.key'});

    await CertStore.clearImported();
  });
}