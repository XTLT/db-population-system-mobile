import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../api/person_api.dart';
import '../models/person.dart';

/// 全部人员离线数据：整包下载到应用文档目录，断网时按姓名/身份证/户号/电话查询。
///
/// 只存服务端 `/api/persons/lookup-all` 的原始字段（全部人员、全部字段）。
/// 数据量可达数 MB，因此不用 SharedPreferences，落 JSON 文件 + 内存缓存。
class PersonOfflineStore {
  PersonOfflineStore._();

  static final PersonOfflineStore instance = PersonOfflineStore._();

  static const int _formatVersion = 1;
  static const int _searchLimit = 300;

  List<Map<String, dynamic>>? _memory;
  Map<String, Map<String, dynamic>> _subsidies = {};
  Map<String, Map<String, dynamic>> _educations = {};
  List<Map<String, dynamic>> _photoManifest = [];
  DateTime? _savedAt;
  DateTime? _localModifiedAt;

  Future<File> _dataFile() async {
    final dir = await getApplicationDocumentsDirectory();
    final offlineDir = Directory('${dir.path}/offline');
    if (!await offlineDir.exists()) {
      await offlineDir.create(recursive: true);
    }
    return File('${offlineDir.path}/persons_all.json');
  }

  /// 读取人数/时间/体积；首次读取时解析一次大 JSON 并缓存到内存，后续直接复用。
  Future<OfflinePersonInfo> info() async {
    if (_memory != null) {
      final file = await _dataFile();
      final size = await file.exists() ? await file.length() : 0;
      return OfflinePersonInfo(
        count: _memory!.length,
        savedAt: _savedAt,
        bytes: size,
        localModifiedAt: _localModifiedAt,
        subsidyCount: _subsidies.length,
        educationCount: _educations.length,
        photoCount: _photoManifest.length,
        photoBytes: await _photoCacheBytes(),
      );
    }
    final file = await _dataFile();
    if (!await file.exists()) return OfflinePersonInfo.empty();
    try {
      final raw = await file.readAsString();
      final data = jsonDecode(raw) as Map<String, dynamic>;
      final rawPersons = (data['persons'] as List?) ?? const [];
      final persons = rawPersons
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      _memory = persons;
      _subsidies = _readNestedMap(data['subsidies']);
      _educations = _readNestedMap(data['educations']);
      _photoManifest = _readList(data['photo_manifest']);
      _savedAt = DateTime.tryParse(data['saved_at']?.toString() ?? '');
      _localModifiedAt =
          DateTime.tryParse(data['local_modified_at']?.toString() ?? '');
      return OfflinePersonInfo(
        count: persons.length,
        savedAt: _savedAt,
        bytes: await file.length(),
        localModifiedAt: _localModifiedAt,
        subsidyCount: _subsidies.length,
        educationCount: _educations.length,
        photoCount: _photoManifest.length,
        photoBytes: await _photoCacheBytes(),
      );
    } catch (_) {
      return OfflinePersonInfo.empty();
    }
  }

  /// 下载/更新全部人员数据。成功后自动刷新内存缓存。
  ///
  /// 这是兼容旧调用的“只下人员”入口；设置页现在使用 [downloadAllFull]，
  /// 同时下载补贴、就读和照片清单。
  Future<OfflinePersonInfo> downloadAll() async {
    final persons = await PersonApi.fetchAllPersons();
    _subsidies = {};
    _educations = {};
    _photoManifest = [];
    return _saveBundle(persons: persons);
  }

  /// 下载完整离线包：人员 + 补贴 + 就读信息。
  ///
  /// 照片清单和照片文件由 [PhotoService] 另行下载，避免把大文件塞进
  /// 人员 JSON；调用方随后用 [savePhotoManifest] 写回清单。
  Future<OfflinePersonInfo> downloadAllFull() async {
    final bundle = await PersonApi.fetchOfflineBundle();
    final persons = _readList(bundle['persons']);
    _subsidies = _readNestedMap(bundle['subsidies']);
    _educations = _readNestedMap(bundle['educations']);
    _photoManifest = _readList(bundle['photo_manifest']);
    return _saveBundle(persons: persons);
  }

  Future<OfflinePersonInfo> _saveBundle({
    required List<Map<String, dynamic>> persons,
  }) async {
    final file = await _dataFile();
    final payload = jsonEncode({
      'version': _formatVersion,
      'saved_at': DateTime.now().toIso8601String(),
      'count': persons.length,
      'persons': persons,
      'subsidies': _subsidies,
      'educations': _educations,
      'photo_manifest': _photoManifest,
    });
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(payload, flush: true);
    await tmp.rename(file.path);
    _memory = persons;
    _savedAt = DateTime.now();
    _localModifiedAt = null;
    final size = await file.length();
    return OfflinePersonInfo(
      count: persons.length,
      savedAt: _savedAt,
      bytes: size,
      subsidyCount: _subsidies.length,
      educationCount: _educations.length,
      photoCount: _photoManifest.length,
      photoBytes: await _photoCacheBytes(),
    );
  }

  Future<void> clear() async {
    _memory = null;
    _subsidies = {};
    _educations = {};
    _photoManifest = [];
    _savedAt = null;
    _localModifiedAt = null;
    final file = await _dataFile();
    if (await file.exists()) await file.delete();
    final photoDir = await _photoCacheDir();
    if (await photoDir.exists()) await photoDir.delete(recursive: true);
  }

  Future<List<Map<String, dynamic>>> _load() async {
    if (_memory != null) return _memory!;
    final file = await _dataFile();
    if (!await file.exists()) return const [];
    try {
      final data =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      final list = (data['persons'] as List? ?? const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      _memory = list;
      _subsidies = _readNestedMap(data['subsidies']);
      _educations = _readNestedMap(data['educations']);
      _photoManifest = _readList(data['photo_manifest']);
      _savedAt = DateTime.tryParse(data['saved_at']?.toString() ?? '');
      _localModifiedAt =
          DateTime.tryParse(data['local_modified_at']?.toString() ?? '');
      return list;
    } catch (_) {
      return const [];
    }
  }

  /// 离线查询。输入可以是姓名（模糊）、身份证/户号/电话（精确或后几位）。
  Future<List<Person>> search(String input) async {
    final persons = await _load();
    if (persons.isEmpty) return [];
    final hits = filterPersons(persons, input, limit: _searchLimit);
    return hits.map((e) => Person.fromJson(e)).toList();
  }

  /// 按身份证号取本地快照中的最新人员（本地修改后无需重新下载）。
  Future<Person?> getByIdCard(String idCard) async {
    final key = idCard.trim().toUpperCase();
    if (key.isEmpty) return null;
    for (final p in await _load()) {
      if ((p['id_card'] ?? '').toString().trim().toUpperCase() == key) {
        final raw = Map<String, dynamic>.from(p);
        final edu = _educations[key];
        if (edu != null && raw['education'] == null) {
          raw['education'] = edu;
        }
        return Person.fromJson(raw);
      }
    }
    return null;
  }

  /// 离线详情用：按户号取同户成员原始字段，并补上在线详情里的
  /// `subsidy_amount`（当年地力补贴合计）与 `student_mark`。
  Future<List<Map<String, dynamic>>> getFamilyRawByHuHao(String huHao) async {
    final key = huHao.trim();
    if (key.isEmpty) return const [];
    final result = <Map<String, dynamic>>[];
    for (final p in await _load()) {
      if ((p['hu_hao'] ?? '').toString().trim() != key) continue;
      final raw = Map<String, dynamic>.from(p);
      final idCard = (p['id_card'] ?? '').toString().trim();
      final edu = _educations[idCard.toUpperCase()];
      if (edu != null) raw['education'] = edu;
      raw['subsidy_amount'] = _currentYearLandSubsidy(idCard);
      raw['student_mark'] = _studentMark(edu);
      result.add(raw);
    }
    return result;
  }

  Future<Map<String, dynamic>?> getSubsidies(String idCard) async {
    await _load();
    return _subsidies[idCard.trim().toUpperCase()] ?? _subsidies[idCard.trim()];
  }

  Future<Map<String, dynamic>?> getEducation(String idCard) async {
    await _load();
    return _educations[idCard.trim().toUpperCase()] ??
        _educations[idCard.trim()];
  }

  Future<List<Map<String, dynamic>>> getPhotoManifest(String idCard) async {
    await _load();
    final key = idCard.trim().toUpperCase();
    return _photoManifest
        .where(
            (e) => (e['id_card'] ?? '').toString().trim().toUpperCase() == key)
        .toList();
  }

  Future<void> savePhotoManifest(List<Map<String, dynamic>> manifest) async {
    _photoManifest = List<Map<String, dynamic>>.from(manifest);
    if (_memory != null) {
      await _persist();
    }
  }

  /// 删除单张照片的清单记录，避免本地删完、同步成功后旧清单又把照片带回来。
  Future<void> removePhotoManifestEntry(
    String idCard,
    String photoType,
  ) async {
    await _load();
    final key = idCard.trim().toUpperCase();
    final type = photoType.trim();
    _photoManifest.removeWhere(
      (e) =>
          (e['id_card'] ?? '').toString().trim().toUpperCase() == key &&
          (e['photo_type'] ?? '').toString().trim() == type,
    );
    await _persist();
  }

  /// 离线删除人员：从快照移除，并把对应照片缓存一并清掉。
  Future<bool> removeByIdCard(
    String idCard, {
    bool markLocalModified = true,
  }) async {
    final persons = _memory ?? await _load();
    if (persons.isEmpty) return false;
    final key = idCard.trim().toUpperCase();
    if (key.isEmpty) return false;
    final before = persons.length;
    persons.removeWhere(
      (p) => (p['id_card'] ?? '').toString().trim().toUpperCase() == key,
    );
    if (persons.length == before) return false;
    if (markLocalModified) _localModifiedAt = DateTime.now();
    _subsidies.remove(key);
    _educations.remove(key);
    try {
      await _persist();
    } catch (_) {
      return false;
    }
    final dir = await _photoCacheDir();
    // 旧快照/旧照片缓存可能按身份证原始大小写建目录，大小写都尝试删。
    for (final dirKey in {key, idCard.trim()}) {
      if (dirKey.isEmpty) continue;
      final personDir = Directory('${dir.path}/$dirKey');
      if (await personDir.exists()) {
        try {
          await personDir.delete(recursive: true);
        } catch (_) {}
      }
    }
    return true;
  }

  /// 把一次本地保存合并进全量快照。
  ///
  /// 只更新 payload 里出现的字段，保留快照里原有的社保卡、迁出、变更时间等
  /// 未在编辑表单中出现的字段；`__education` 合并进 `education` 对象。
  /// 内存尚未加载快照时直接返回 false；没有快照或身份证为空返回 false
  /// （不影响离线队列保存，后续下载时会重放未同步操作）。
  /// 这里刻意不读盘：避免在 Widget 测试或启动早期触发 path_provider 卡住。
  Future<bool> applyLocalPerson(
    Map<String, dynamic> data, {
    bool isCreate = false,
    bool markLocalModified = true,
  }) async {
    final persons = _memory;
    if (persons == null || persons.isEmpty) return false;
    final id = (data['id_card'] ?? '').toString().trim().toUpperCase();
    if (id.isEmpty) return false;

    final index = persons.indexWhere(
      (p) => (p['id_card'] ?? '').toString().trim().toUpperCase() == id,
    );
    final now = DateTime.now().toIso8601String();
    Map<String, dynamic> merged;
    if (index >= 0) {
      merged = mergePerson(persons[index], data);
      merged['id_card'] = id;
      merged['local_updated_at'] = now;
      persons[index] = merged;
    } else if (isCreate) {
      merged = mergePerson(<String, dynamic>{'id_card': id}, data);
      merged['id_card'] = id;
      merged['local_updated_at'] = now;
      persons.add(merged);
    } else {
      return false;
    }
    final education = merged['education'];
    if (education is Map) {
      // JSON 里的就读/补贴按身份证大写键索引，小写 x 必须归一，否则读不到。
      _educations[id] = Map<String, dynamic>.from(education);
    }

    if (markLocalModified) _localModifiedAt = DateTime.now();
    try {
      await _persist();
    } catch (_) {
      // 文件写失败不回滚内存：本次编辑已进离线队列，联网后仍会同步。
      return false;
    }
    return true;
  }

  /// 纯函数：把编辑表单 payload 合并到快照记录。
  static Map<String, dynamic> mergePerson(
    Map<String, dynamic> existing,
    Map<String, dynamic> update,
  ) {
    final merged = Map<String, dynamic>.from(existing);
    final educationUpdate = update['__education'];
    for (final entry in update.entries) {
      if (entry.key == '__education') continue;
      merged[entry.key] = entry.value;
    }
    if (educationUpdate is Map) {
      final oldEducation = merged['education'];
      merged['education'] = <String, dynamic>{
        if (oldEducation is Map) ...Map<String, dynamic>.from(oldEducation),
        ...Map<String, dynamic>.from(educationUpdate),
      };
    }
    return merged;
  }

  Future<void> _persist() async {
    final persons = _memory;
    if (persons == null) return;
    final file = await _dataFile();
    final payload = jsonEncode({
      'version': _formatVersion,
      'saved_at': (_savedAt ?? DateTime.now()).toIso8601String(),
      'local_modified_at': _localModifiedAt?.toIso8601String(),
      'count': persons.length,
      'persons': persons,
      'subsidies': _subsidies,
      'educations': _educations,
      'photo_manifest': _photoManifest,
    });
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(payload, flush: true);
    await tmp.rename(file.path);
  }

  static List<Map<String, dynamic>> _readList(dynamic raw) {
    if (raw is! List) return [];
    return raw
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  static Map<String, Map<String, dynamic>> _readNestedMap(dynamic raw) {
    if (raw is! Map) return {};
    final result = <String, Map<String, dynamic>>{};
    for (final entry in raw.entries) {
      final key = entry.key.toString().trim().toUpperCase();
      if (key.isEmpty || entry.value is! Map) continue;
      result[key] = Map<String, dynamic>.from(entry.value as Map);
    }
    return result;
  }

  Future<Directory> _photoCacheDir() async {
    final dir = await getApplicationDocumentsDirectory();
    final photoDir = Directory('${dir.path}/offline/photos_cache');
    if (!await photoDir.exists()) {
      await photoDir.create(recursive: true);
    }
    return photoDir;
  }

  /// 照片缓存目录，供 PhotoService 下载后写入。
  Future<Directory> photoCacheDir() => _photoCacheDir();

  Future<int> _photoCacheBytes() async {
    try {
      final dir = await _photoCacheDir();
      var total = 0;
      await for (final entity
          in dir.list(recursive: true, followLinks: false)) {
        if (entity is File) total += await entity.length();
      }
      return total;
    } catch (_) {
      return 0;
    }
  }

  String _currentYearLandSubsidy(String idCard) {
    final data = _subsidies[idCard.trim().toUpperCase()];
    if (data == null) return '';
    final records = data['records'];
    if (records is! List) return '';
    final year = DateTime.now().year.toString();
    var total = 0.0;
    for (final record in records) {
      if (record is! Map) continue;
      if ((record['module'] ?? '') != 'land_subsidy') continue;
      if (!(record['period'] ?? '').toString().startsWith(year)) continue;
      final amount =
          (record['amount'] ?? '').toString().replaceAll(',', '').trim();
      total += double.tryParse(amount) ?? 0.0;
    }
    return total > 0 ? total.toStringAsFixed(2) : '';
  }

  String _studentMark(Map<String, dynamic>? edu) {
    if (edu == null) return '';
    final school = (edu['school_name'] ?? '').toString().trim();
    final grade = (edu['grade'] ?? '').toString().trim();
    if (school.isEmpty && grade.isEmpty) return '';
    if (grade.isEmpty) return school;
    if (school.isEmpty) return grade;
    return '$grade $school';
  }

  /// 所有人员离线修改已同步成功后，清掉“本地已修改”标记。
  Future<void> markSynced() async {
    if (_localModifiedAt == null) return;
    _localModifiedAt = null;
    try {
      await _persist();
    } catch (_) {}
  }

  DateTime? get lastSavedAt => _savedAt;

  /// 纯函数，便于单测：不依赖文件系统与网络。
  static List<Map<String, dynamic>> filterPersons(
    List<Map<String, dynamic>> persons,
    String input, {
    int limit = _searchLimit,
  }) {
    final q = input.trim();
    if (q.isEmpty) return const [];
    final upper = q.toUpperCase();
    final lower = q.toLowerCase();

    String text(Map<String, dynamic> p, String key) =>
        (p[key] ?? '').toString().trim();

    bool exact(Map<String, dynamic> p) {
      final id = text(p, 'id_card').toUpperCase();
      final phone = text(p, 'phone');
      final huHao = text(p, 'hu_hao');
      return id == upper || phone == q || huHao == q;
    }

    bool fuzzy(Map<String, dynamic> p) {
      bool has(String key) {
        final v = text(p, key);
        if (v.isEmpty) return false;
        return v.toLowerCase().contains(lower) ||
            v.toUpperCase().contains(upper);
      }

      if (has('name')) return true;
      if (has('phone')) return true;
      if (has('hu_hao')) return true;
      if (has('id_card')) return true;
      if (has('address')) return true;
      if (has('group_name')) return true;
      return false;
    }

    final exactHits = <Map<String, dynamic>>[];
    final fuzzyHits = <Map<String, dynamic>>[];
    for (final p in persons) {
      if (exact(p)) {
        exactHits.add(p);
      } else if (fuzzy(p)) {
        fuzzyHits.add(p);
      }
      if (exactHits.length >= limit) break;
    }
    return [...exactHits, ...fuzzyHits].take(limit).toList();
  }
}

class OfflinePersonInfo {
  final int count;
  final DateTime? savedAt;
  final int bytes;
  final DateTime? localModifiedAt;
  final int subsidyCount;
  final int educationCount;
  final int photoCount;
  final int photoBytes;

  const OfflinePersonInfo({
    required this.count,
    required this.savedAt,
    required this.bytes,
    this.localModifiedAt,
    this.subsidyCount = 0,
    this.educationCount = 0,
    this.photoCount = 0,
    this.photoBytes = 0,
  });

  const OfflinePersonInfo.empty()
      : count = 0,
        savedAt = null,
        bytes = 0,
        localModifiedAt = null,
        subsidyCount = 0,
        educationCount = 0,
        photoCount = 0,
        photoBytes = 0;

  bool get isEmpty => count <= 0;

  bool get hasLocalChanges => localModifiedAt != null;
}
