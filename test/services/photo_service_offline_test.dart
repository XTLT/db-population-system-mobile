import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:population_mobile/services/offline_data_service.dart';
import 'package:population_mobile/services/person_offline_store.dart';
import 'package:population_mobile/services/photo_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers.dart';

void main() {
  ensureTestBinding();

  late Directory tempDir;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('photo_offline_test_');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async {
        if (call.method == 'getApplicationDocumentsDirectory') {
          return tempDir.path;
        }
        return null;
      },
    );
  });

  tearDownAll(() async {
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  Future<void> seedStore() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    resetApiClientState();
    installMockAdapter((options) async {
      if (options.path == '/api/persons/lookup-all') {
        return jsonResponse({
          'persons': [
            {
              'id_card': '520100199001011234',
              'name': '张三',
              'hu_hao': 'H0001',
            },
          ],
          'total': 1,
        });
      }
      return jsonResponse({'error': 'not found'}, statusCode: 404);
    });
    await PersonOfflineStore.instance.downloadAll();
  }

  test('离线新增照片后删除：撤掉待上传操作并删本地文件', () async {
    await seedStore();
    final source = File('${tempDir.path}/source.jpg')
      ..writeAsBytesSync([1, 2, 3]);
    final saved = await PhotoService.addPhotoOffline(
      personId: '520100199001011234',
      photo: source,
      photoType: '身份证',
    );
    expect(saved, isTrue);
    final pending = await OfflineDataService().getPendingOperations();
    expect(pending, hasLength(1));
    final localPath = pending.single.data['local_path'] as String;
    expect(await File(localPath).exists(), isTrue);

    final deleted = await PhotoService.deletePhotoOffline(
      personId: '520100199001011234',
      photoType: '身份证',
    );
    expect(deleted, isTrue);
    expect(await OfflineDataService().getPendingOperations(), isEmpty);
    expect(await File(localPath).exists(), isFalse);
  });

  test('离线替换服务器已有照片后删除：撤掉待上传并保留删除操作', () async {
    await seedStore();
    await PersonOfflineStore.instance.savePhotoManifest([
      {
        'id_card': '520100199001011234',
        'photo_type': '身份证',
        'file_name': '520100199001011234_身份证.jpg',
        'url': '/api/photo/520100199001011234/身份证',
      },
    ]);
    final source = File('${tempDir.path}/source2.jpg')
      ..writeAsBytesSync([4, 5, 6]);
    await PhotoService.addPhotoOffline(
      personId: '520100199001011234',
      photo: source,
      photoType: '身份证',
    );

    final deleted = await PhotoService.deletePhotoOffline(
      personId: '520100199001011234',
      photoType: '身份证',
    );
    expect(deleted, isTrue);
    final pending = await OfflineDataService().getPendingOperations();
    expect(pending, hasLength(1));
    expect(pending.single.type.name, 'deletePhoto');
    expect(pending.single.data['photo_type'], '身份证');
  });
}
