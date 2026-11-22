import 'dart:io';
import 'package:dio/dio.dart';
import 'package:image_picker/image_picker.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import '../config/app_config.dart';
import '../api/api_client.dart';
import '../models/offline_operation.dart';
import 'offline_data_service.dart';
import 'person_offline_store.dart';
import 'connectivity_service.dart';

class PhotoService {
  static final _dio = ApiClient().dio;
  static final _imagePicker = ImagePicker();

  static Future<XFile?> pickPhoto({required bool fromCamera}) async {
    try {
      final XFile? image = await _imagePicker.pickImage(
        source: fromCamera ? ImageSource.camera : ImageSource.gallery,
        maxWidth: 1920,
        maxHeight: 1920,
        imageQuality: 85,
      );

      return image;
    } catch (e) {
      debugPrint('选择照片失败: $e');
      return null;
    }
  }

  static Future<List<XFile>> pickMultiplePhotos() async {
    try {
      final List<XFile> images = await _imagePicker.pickMultiImage(
        maxWidth: 1920,
        maxHeight: 1920,
        imageQuality: 85,
      );

      return images;
    } catch (e) {
      debugPrint('批量选择照片失败: $e');
      return [];
    }
  }

  static Future<Map<String, dynamic>> uploadPhoto({
    required String idCard,
    required String photoType,
    required File photoFile,
    void Function(int, int)? onProgress,
  }) async {
    try {
      final fileName =
          '${idCard}_$photoType${_getFileExtension(photoFile.path)}';

      final formData = FormData.fromMap({
        'id_card': idCard,
        'photo_type': photoType,
        'photo': await MultipartFile.fromFile(
          photoFile.path,
          filename: fileName,
        ),
      });

      final response = await _dio.post(
        '/api/upload_photo',
        data: formData,
        onSendProgress: onProgress,
      );

      if (response.statusCode == 200) {
        return {
          'success': true,
          'url': response.data['url'],
          'message': '上传成功',
        };
      } else {
        return {
          'success': false,
          'message': '上传失败',
        };
      }
    } catch (e) {
      return {
        'success': false,
        'message': '上传失败: $e',
      };
    }
  }

  static Future<List<Map<String, dynamic>>> uploadMultiplePhotos({
    required String idCard,
    required List<XFile> photos,
    required String photoType,
    void Function(int, int)? onProgress,
  }) async {
    final results = <Map<String, dynamic>>[];

    for (int i = 0; i < photos.length; i++) {
      final result = await uploadPhoto(
        idCard: idCard,
        photoType: photoType,
        photoFile: File(photos[i].path),
        onProgress: onProgress,
      );

      results.add({
        'index': i,
        'success': result['success'],
        'message': result['message'],
        'url': result['url'],
      });
    }

    return results;
  }

  static Future<List<Map<String, dynamic>>> getPhotoList(String idCard) async {
    final connected = await ConnectivityService().isConnected();
    final local = await _getOfflinePhotoList(idCard);

    if (!connected) return local;

    try {
      final response = await _dio.get('/api/photos/$idCard');
      if (response.statusCode == 200) {
        final List<dynamic> data = response.data['photos'] ?? [];
        final server = data.cast<Map<String, dynamic>>();
        return _mergeServerAndLocal(server, local);
      }
    } catch (e) {
      // 在线请求失败时仍回退到本机缓存，详情页不因网络抖动空掉。
    }
    return local;
  }

  /// 离线照片列表：已下载的服务端照片 + 尚未同步的本机新增照片。
  static Future<List<Map<String, dynamic>>> _getOfflinePhotoList(
    String idCard,
  ) async {
    final result = <String, Map<String, dynamic>>{};

    final manifest = await PersonOfflineStore.instance.getPhotoManifest(idCard);
    for (final photo in manifest) {
      final localPath = await cachedPhotoPath(idCard, photo);
      if (localPath == null) continue;
      result[photo['photo_type']] = {
        ...photo,
        'local_path': localPath,
      };
    }

    final pending = await OfflineDataService().getPendingOperations();
    final deletedTypes = pending
        .where((op) =>
            op.type == OperationType.deletePhoto && op.entityId == idCard)
        .map((op) => (op.data['photo_type'] ?? '').toString())
        .toSet();
    for (final type in deletedTypes) {
      result.remove(type);
    }

    for (final photo in await getOfflinePhotos(idCard)) {
      final type = (photo['photo_type'] ?? '').toString();
      final path = (photo['local_path'] ?? '').toString();
      if (type.isEmpty || path.isEmpty || !await File(path).exists()) continue;
      result[type] = {
        'photo_type': type,
        'local_path': path,
        'file_name': path.split(Platform.pathSeparator).last,
        'exists': true,
        'offline_pending': true,
      };
    }
    return result.values.toList();
  }

  static List<Map<String, dynamic>> _mergeServerAndLocal(
    List<Map<String, dynamic>> server,
    List<Map<String, dynamic>> local,
  ) {
    final localByType = <String, Map<String, dynamic>>{};
    for (final item in local) {
      localByType[(item['photo_type'] ?? '').toString()] = item;
    }
    final result = <Map<String, dynamic>>[];
    for (final item in server) {
      final type = (item['photo_type'] ?? '').toString();
      final cached = localByType[type];
      result.add({
        ...item,
        if (cached?['local_path'] != null) 'local_path': cached!['local_path'],
      });
    }
    for (final item in local) {
      final type = (item['photo_type'] ?? '').toString();
      if (result.any((e) => (e['photo_type'] ?? '').toString() == type)) {
        continue;
      }
      // 只补本机新增、尚未同步的照片；已同步删除的本地清单项不能被“复活”。
      if (item['offline_pending'] == true) result.add(item);
    }
    return result;
  }

  /// 拉取全部人员照片清单（离线全量包使用）。
  static Future<List<Map<String, dynamic>>> fetchPhotoManifestAll() async {
    try {
      final response = await _dio.get(
        '/api/photos/manifest-all',
        options: Options(receiveTimeout: const Duration(seconds: 120)),
      );
      if (response.statusCode != 200) {
        throw Exception('下载照片清单失败: ${response.statusCode}');
      }
      final raw = (response.data is Map)
          ? (response.data['photos'] ?? const [])
          : const [];
      return (raw as List)
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    } catch (e) {
      throw Exception('下载照片清单失败: $e');
    }
  }

  /// 照片离线缓存路径。清单里 `file_name` 是服务端文件名，按人分目录保存。
  static Future<String?> cachedPhotoPath(
    String idCard,
    Map<String, dynamic> photo,
  ) async {
    final fileName = (photo['file_name'] ?? '').toString();
    if (fileName.isEmpty) return null;
    final dir = await PersonOfflineStore.instance.photoCacheDir();
    final file = File('${dir.path}/$idCard/$fileName');
    return await file.exists() ? file.path : null;
  }

  /// 下载服务端全部照片到本机缓存。调用方负责保存照片清单。
  static Future<void> downloadAllPhotos(
    List<Map<String, dynamic>> manifest, {
    void Function(int done, int total)? onProgress,
  }) async {
    final dir = await PersonOfflineStore.instance.photoCacheDir();
    final total = manifest.length;
    for (var i = 0; i < total; i++) {
      final photo = manifest[i];
      final idCard = (photo['id_card'] ?? '').toString().trim();
      final fileName = (photo['file_name'] ?? '').toString();
      final url = (photo['url'] ?? '').toString();
      if (idCard.isEmpty || fileName.isEmpty || url.isEmpty) {
        onProgress?.call(i + 1, total);
        continue;
      }

      final personDir = Directory('${dir.path}/$idCard');
      if (!await personDir.exists()) {
        await personDir.create(recursive: true);
      }
      final file = File('${personDir.path}/$fileName');
      final expectedSize = (photo['size'] as num?)?.toInt() ?? 0;
      if (await file.exists() &&
          expectedSize > 0 &&
          await file.length() == expectedSize) {
        onProgress?.call(i + 1, total);
        continue;
      }

      try {
        await _dio.download(
          url.startsWith('http') ? url : '${AppConfig.apiBaseUrl}$url',
          file.path,
          options: Options(receiveTimeout: const Duration(seconds: 60)),
        );
      } catch (e) {
        debugPrint('下载照片失败 ${photo['file_name']}: $e');
        if (await file.exists()) {
          try {
            await file.delete();
          } catch (_) {}
        }
      }
      onProgress?.call(i + 1, total);
    }
  }

  /// 删除某人的本地照片缓存（按照片类型）。
  static Future<void> deleteCachedPhoto(String idCard, String photoType) async {
    try {
      final dir = await PersonOfflineStore.instance.photoCacheDir();
      final personDir = Directory('${dir.path}/$idCard');
      if (!await personDir.exists()) return;
      final prefix = '${idCard.trim()}_${photoType.trim()}.'.toLowerCase();
      final legacyPrefix = '${photoType.trim()}.'.toLowerCase();
      await for (final entity in personDir.list()) {
        if (entity is! File) continue;
        final name =
            entity.path.split(Platform.pathSeparator).last.toLowerCase();
        if (name.startsWith(prefix) || name.startsWith(legacyPrefix)) {
          await entity.delete();
        }
      }
    } catch (e) {
      debugPrint('删除本地照片缓存失败: $e');
    }
  }

  static Future<void> deleteCachedPhotos(
    String idCard,
    Iterable<String> photoTypes,
  ) async {
    for (final type in photoTypes) {
      await deleteCachedPhoto(idCard, type);
    }
  }

  static Future<bool> deletePhoto(String idCard, String photoType) async {
    try {
      final response = await _dio.delete('/api/photo/$idCard/$photoType');
      return response.statusCode == 200 && response.data['success'] == true;
    } catch (e) {
      return false;
    }
  }

  static String getPhotoUrl(String idCard, String photoType) {
    final baseUrl = AppConfig.apiBaseUrl;
    return '$baseUrl/api/photo/$idCard/$photoType';
  }

  static String _getFileExtension(String path) {
    final ext = path.split('.').last.toLowerCase();
    return '.$ext';
  }

  // 6c：桩实现（stub），原样返回入参 File。
  // 结论：pubspec 现有依赖中没有可做像素级重编码的图像库（无 image / flutter_image_compress），
  //   dart:io 无法直接解码/重编码 JPEG/PNG，故无法仅靠现有依赖实现真正压缩，也不引新依赖。
  //   注：pickPhoto/pickMultiplePhotos 在选图时已通过 image_picker 的
  //   maxWidth:1920 / maxHeight:1920 / imageQuality:85 完成尺寸与质量压缩，
  //   本方法作为二次压缩预留位。
  // TODO(stub): 如需进一步压缩，引入 image（纯 Dart）或 flutter_image_compress（原生）后在此实现。
  static Future<File?> compressImage(File imageFile) async {
    return imageFile;
  }

  static Future<bool> addPhotoOffline({
    required String personId,
    required File photo,
    required String photoType,
  }) async {
    try {
      final localPath = await _savePhotoLocally(photo, personId, photoType);

      final operation = OfflineOperation(
        id: OfflineDataService().generateId(),
        type: OperationType.addPhoto,
        entityType: 'person',
        entityId: personId,
        data: {
          'local_path': localPath,
          'photo_type': photoType,
          'original_filename': photo.path.split('/').last,
        },
        createdAt: DateTime.now(),
      );

      await OfflineDataService().queueOperation(operation);

      return true;
    } catch (e) {
      debugPrint('离线添加照片失败: $e');
      return false;
    }
  }

  static Future<String> _savePhotoLocally(
    File photo,
    String personId,
    String photoType,
  ) async {
    try {
      final appDir = await getApplicationDocumentsDirectory();
      final offlinePhotosDir = Directory('${appDir.path}/offline_photos');

      if (!await offlinePhotosDir.exists()) {
        await offlinePhotosDir.create(recursive: true);
      }

      final timestamp = DateTime.now().millisecondsSinceEpoch;
      final extension = photo.path.split('.').last;
      final fileName = '${personId}_${photoType}_$timestamp.$extension';
      final localPath = '${offlinePhotosDir.path}/$fileName';

      await photo.copy(localPath);

      return localPath;
    } catch (e) {
      debugPrint('保存照片到本地失败: $e');
      rethrow;
    }
  }

  static Future<bool> deletePhotoOffline({
    required String personId,
    required String photoType,
  }) async {
    try {
      final pending = await OfflineDataService().getPendingOperations();

      // 离线新增后还没同步就删除：先把待上传操作撤掉，否则列表又从队列里
      // 读回这张照片；若该类型原本有服务器照片，则继续排删除操作，避免只删掉
      // 本地替身、联网后旧服务器照片重新出现。
      final pendingAdds = pending
          .where((op) =>
              op.type == OperationType.addPhoto &&
              op.entityId == personId &&
              (op.data['photo_type'] ?? '').toString() == photoType)
          .toList();
      for (final op in pendingAdds) {
        final localPath = (op.data['local_path'] ?? '').toString();
        if (localPath.isNotEmpty) {
          try {
            final file = File(localPath);
            if (await file.exists()) await file.delete();
          } catch (_) {}
        }
        await OfflineDataService().removeOperation(op.id);
      }

      final hadServerPhoto =
          (await PersonOfflineStore.instance.getPhotoManifest(personId))
              .any((p) => (p['photo_type'] ?? '').toString() == photoType);

      await PersonOfflineStore.instance.removePhotoManifestEntry(
        personId,
        photoType,
      );

      final alreadyQueued = pending.any((op) =>
          op.type == OperationType.deletePhoto &&
          op.entityId == personId &&
          (op.data['photo_type'] ?? '').toString() == photoType);
      if (alreadyQueued) return true;

      if (pendingAdds.isNotEmpty && !hadServerPhoto) return true;

      final operation = OfflineOperation(
        id: OfflineDataService().generateId(),
        type: OperationType.deletePhoto,
        entityType: 'person',
        entityId: personId,
        data: {
          'photo_type': photoType,
        },
        createdAt: DateTime.now(),
      );

      await OfflineDataService().queueOperation(operation);

      return true;
    } catch (e) {
      debugPrint('离线删除照片失败: $e');
      return false;
    }
  }

  static Future<List<Map<String, dynamic>>> getOfflinePhotos(
    String personId,
  ) async {
    try {
      final operations = await OfflineDataService().getPendingOperations();

      return operations
          .where((op) =>
              op.type == OperationType.addPhoto && op.entityId == personId)
          .map((op) => {
                'local_path': op.data['local_path'],
                'photo_type': op.data['photo_type'],
                'status': op.status.name,
                'created_at': op.createdAt.toIso8601String(),
              })
          .toList();
    } catch (e) {
      debugPrint('获取离线照片列表失败: $e');
      return [];
    }
  }

  static Future<void> cleanSyncedOfflinePhotos() async {
    try {
      final appDir = await getApplicationDocumentsDirectory();
      final offlinePhotosDir = Directory('${appDir.path}/offline_photos');

      if (await offlinePhotosDir.exists()) {
        final operations = await OfflineDataService().getPendingOperations();
        final syncedOperations = operations
            .where((op) =>
                op.type == OperationType.addPhoto &&
                op.status == SyncStatus.synced)
            .toList();

        for (final op in syncedOperations) {
          final localPath = op.data['local_path'] as String?;
          if (localPath != null) {
            final file = File(localPath);
            if (await file.exists()) {
              await file.delete();
            }
          }
        }
      }
    } catch (e) {
      debugPrint('清理离线照片失败: $e');
    }
  }
}
