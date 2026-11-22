import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:population_mobile/services/offline_data_service.dart';
import 'package:population_mobile/services/person_offline_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers.dart';

void main() {
  ensureTestBinding();

  late Directory tempDir;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('person_offline_test_');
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

  test('下载全部人员→落盘→断网查询→清除，全链路可用', () async {
    resetApiClientState();
    final persons = List.generate(500, (i) {
      return <String, dynamic>{
        'id_card': '5201001990${(i % 12 + 1).toString().padLeft(2, '0')}'
            '${(i % 28 + 1).toString().padLeft(2, '0')}${i.toString().padLeft(4, '0')}',
        'name': '离线村民$i',
        'hu_hao': 'H${(i ~/ 4).toString().padLeft(4, '0')}',
        'phone': '138${i.toString().padLeft(8, '0')}',
        'address': '测试村${i % 6 + 1}组',
        'group_name': '${i % 6 + 1}组',
        'relation': i % 4 == 0 ? '户主' : '配偶',
        'age': '${20 + i % 60}',
        'is_dead': '否',
        'remark': '离线体积测试',
        'updated_at': '2026-11-21 23:00:00',
      };
    });
    installMockAdapter((options) async {
      if (options.path == '/api/persons/lookup-all') {
        return jsonResponse({'persons': persons, 'total': persons.length});
      }
      return jsonResponse({'error': 'not found'}, statusCode: 404);
    });

    final sw = Stopwatch()..start();
    final info = await PersonOfflineStore.instance.downloadAll();
    sw.stop();

    expect(info.count, 500);
    expect(info.bytes, greaterThan(10 * 1024));
    expect(info.savedAt, isNotNull);
    // 500 人小样本落盘应在 5 秒内（真机 3000+ 人另算网络耗时）
    expect(sw.elapsed.inSeconds, lessThan(5));

    final file = File('${tempDir.path}/offline/persons_all.json');
    expect(await file.exists(), isTrue);
    final head = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    expect(head['count'], 500);
    expect(head['persons'], isA<List>());

    // 重新读头，不依赖内存
    final info2 = await PersonOfflineStore.instance.info();
    expect(info2.count, 500);

    final byId = await PersonOfflineStore.instance.search(
      persons.first['id_card'] as String,
    );
    expect(byId.length, 1);
    expect(byId.first.name, persons.first['name']);

    final byPhone = await PersonOfflineStore.instance.search(
      persons.last['phone'] as String,
    );
    expect(byPhone.length, 1);
    expect(byPhone.first.name, persons.last['name']);

    final byName = await PersonOfflineStore.instance.search('离线村民49');
    expect(byName.map((p) => p.name), contains('离线村民49'));

    final byHuHao = await PersonOfflineStore.instance.search('H0001');
    expect(byHuHao.length, greaterThanOrEqualTo(4));

    await PersonOfflineStore.instance.clear();
    expect((await PersonOfflineStore.instance.info()).isEmpty, isTrue);
    expect(await file.exists(), isFalse);
  });

  test('离线修改合并回快照→立刻可查新值→未提交字段不丢', () async {
    resetApiClientState();
    final persons = <Map<String, dynamic>>[
      {
        'id_card': '520100199001011234',
        'name': '张三',
        'phone': '13800001111',
        'hu_hao': 'H0001',
        'social_card1': '6222000011112222',
        'migration_place': '浙江',
        'education': {'school_name': '旧小学', 'class_name': '一班'},
        'updated_at': '2026-11-21 23:00:00',
      },
      {
        'id_card': '520100198001019999',
        'name': '李四',
        'phone': '13900003333',
      },
    ];
    installMockAdapter((options) async {
      if (options.path == '/api/persons/lookup-all') {
        return jsonResponse({'persons': persons, 'total': persons.length});
      }
      return jsonResponse({'error': 'not found'}, statusCode: 404);
    });

    await PersonOfflineStore.instance.downloadAll();
    final applied = await PersonOfflineStore.instance.applyLocalPerson(
      {
        'id_card': '520100199001011234',
        'name': '张三',
        'phone': '13900009999',
        '__education': {'school_name': '新小学', 'grade': '三年级'},
      },
    );
    expect(applied, isTrue);

    final updated = await PersonOfflineStore.instance.getByIdCard(
      '520100199001011234',
    );
    expect(updated, isNotNull);
    expect(updated!.phone, '13900009999');
    expect(updated.socialCard1, '6222000011112222');
    expect(updated.education?.schoolName, '新小学');
    expect(updated.education?.className, '一班');

    final byNewPhone = await PersonOfflineStore.instance.search('13900009999');
    expect(byNewPhone.length, 1);
    expect(byNewPhone.first.name, '张三');

    final file = File('${tempDir.path}/offline/persons_all.json');
    final head = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    final saved = (head['persons'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((p) => p['id_card'] == '520100199001011234');
    expect(saved.containsKey('__education'), isFalse);
    expect(saved['social_card1'], '6222000011112222');
    expect(saved['local_updated_at'], isNotNull);
  });

  test('离线新增家庭成员→同户快照可查；再删除→快照和队列都清掉', () async {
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
              'relation': '户主',
            },
          ],
          'total': 1,
        });
      }
      return jsonResponse({'error': 'not found'}, statusCode: 404);
    });
    await PersonOfflineStore.instance.downloadAll();

    await OfflineDataService().savePersonOffline(
      {
        'id_card': '520100199203080019',
        'name': '李四',
        'hu_hao': 'H0001',
        'relation': '配偶',
      },
      isCreate: true,
    );

    final family = await PersonOfflineStore.instance.getFamilyRawByHuHao('H0001');
    expect(family, hasLength(2));
    expect(
      family.any((p) => p['id_card'] == '520100199203080019'),
      isTrue,
    );
    final created = await PersonOfflineStore.instance.getByIdCard(
      '520100199203080019',
    );
    expect(created?.name, '李四');
    expect(await OfflineDataService().getPendingOperations(), hasLength(1));

    await OfflineDataService().deletePersonOffline('520100199203080019');
    final afterDelete =
        await PersonOfflineStore.instance.getFamilyRawByHuHao('H0001');
    expect(afterDelete, hasLength(1));
    expect(
      await PersonOfflineStore.instance.getByIdCard('520100199203080019'),
      isNull,
    );
    final pending = await OfflineDataService().getPendingOperations();
    expect(pending, hasLength(2));
    expect(pending.last.type.name, 'delete');
  });

  test('完整离线包含补贴/就读/照片清单，同户成员字段可离线拼齐', () async {
    resetApiClientState();
    const idCard = '520100199205051234';
    installMockAdapter((options) async {
      if (options.path == '/api/persons/lookup-all') {
        expect(options.queryParameters['with_subsidies'], '1');
        expect(options.queryParameters['with_education'], '1');
        return jsonResponse({
          'persons': [
            {
              'id_card': idCard,
              'name': '王五',
              'hu_hao': 'H9001',
              'relation': '户主',
              'phone': '13800002222',
            },
            {
              'id_card': '520100199805051235',
              'name': '王小明',
              'hu_hao': 'H9001',
              'relation': '儿子',
            },
          ],
          'total': 2,
          'subsidies': {
            idCard: {
              'id_card': idCard,
              'person_name': '王五',
              'total_count': 1,
              'truncated': false,
              'by_module': [
                {
                  'module': 'land_subsidy',
                  'label': '地力补贴',
                  'count': 1,
                  'total_amount': '120.00',
                },
              ],
              'records': [
                {
                  'module': 'land_subsidy',
                  'label': '地力补贴',
                  'period': '${DateTime.now().year}',
                  'amount': '120.00',
                  'payment_status': '成功',
                },
              ],
            },
          },
          'educations': {
            '520100199805051235': {
              'school_name': '测试小学',
              'grade': '三年级',
              'class_name': '二班',
            },
          },
        });
      }
      return jsonResponse({'error': 'not found'}, statusCode: 404);
    });

    final info = await PersonOfflineStore.instance.downloadAllFull();
    expect(info.count, 2);
    expect(info.subsidyCount, 1);
    expect(info.educationCount, 1);

    final subsidies = await PersonOfflineStore.instance.getSubsidies(idCard);
    expect(subsidies?['total_count'], 1);
    expect((subsidies?['records'] as List).single['amount'], '120.00');

    final family = await PersonOfflineStore.instance.getFamilyRawByHuHao('H9001');
    expect(family, hasLength(2));
    final head = family.firstWhere((p) => p['id_card'] == idCard);
    expect(head['subsidy_amount'], '120.00');
    final child = family.firstWhere(
      (p) => p['id_card'] == '520100199805051235',
    );
    expect(child['student_mark'], '三年级 测试小学');

    await PersonOfflineStore.instance.savePhotoManifest([
      {
        'id_card': idCard,
        'photo_type': '身份证',
        'file_name': '$idCard.jpg',
        'url': '/api/photo/$idCard.jpg',
        'size': 10,
      },
    ]);
    expect((await PersonOfflineStore.instance.info()).photoCount, 1);
    expect(
      await PersonOfflineStore.instance.getPhotoManifest(idCard),
      hasLength(1),
    );
  });

  test('身份证末位小写 x 的补贴/就读键按大写归一读写', () async {
    resetApiClientState();
    const lower = '52010019900101123x';
    const upper = '52010019900101123X';
    installMockAdapter((options) async {
      if (options.path == '/api/persons/lookup-all') {
        return jsonResponse({
          'persons': [
            {
              'id_card': lower,
              'name': '小写X',
              'hu_hao': 'HX001',
              'education': {
                'school_name': '测试小学',
                'grade': '三年级',
              },
            },
          ],
          'total': 1,
          'subsidies': {
            lower: {
              'id_card': lower,
              'total_count': 1,
              'records': [
                {
                  'module': 'land_subsidy',
                  'period': '${DateTime.now().year}',
                  'amount': '120.00',
                },
              ],
            },
          },
          'educations': {
            lower: {'school_name': '测试小学', 'grade': '三年级'},
          },
        });
      }
      return jsonResponse({'error': 'not found'}, statusCode: 404);
    });

    await PersonOfflineStore.instance.downloadAllFull();

    expect((await PersonOfflineStore.instance.getSubsidies(lower))?['total_count'], 1);
    expect((await PersonOfflineStore.instance.getSubsidies(upper))?['total_count'], 1);
    expect(
      (await PersonOfflineStore.instance.getEducation(lower))?['school_name'],
      '测试小学',
    );

    await PersonOfflineStore.instance.applyLocalPerson({
      'id_card': lower,
      'name': '小写X',
      '__education': {'school_name': '新小学', 'grade': '四年级'},
    });
    expect(
      (await PersonOfflineStore.instance.getEducation(upper))?['school_name'],
      '新小学',
    );

    await PersonOfflineStore.instance.removeByIdCard(lower);
    expect(await PersonOfflineStore.instance.getSubsidies(upper), isNull);
    expect(await PersonOfflineStore.instance.getEducation(upper), isNull);
  });

  test('离线编辑走队列时同时回写快照', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    resetApiClientState();
    installMockAdapter((options) async {
      if (options.path == '/api/persons/lookup-all') {
        return jsonResponse({
          'persons': [
            {
              'id_card': '520100199001011234',
              'name': '张三',
              'phone': '13800001111',
              'social_card1': '6222000011112222',
            },
          ],
          'total': 1,
        });
      }
      return jsonResponse({'error': 'not found'}, statusCode: 404);
    });

    await PersonOfflineStore.instance.downloadAll();
    await OfflineDataService().savePersonOffline(
      {
        'id_card': '520100199001011234',
        'name': '张三',
        'phone': '13900009999',
      },
      isCreate: false,
      baseUpdatedAt: '2026-11-21 23:00:00',
    );

    final pending = await OfflineDataService().getPendingOperations();
    expect(pending, hasLength(1));
    expect(pending.single.data['phone'], '13900009999');

    final snapshot = await PersonOfflineStore.instance.getByIdCard(
      '520100199001011234',
    );
    expect(snapshot?.phone, '13900009999');
    expect(snapshot?.socialCard1, '6222000011112222');
    final info = await PersonOfflineStore.instance.info();
    expect(info.localModifiedAt, isNotNull);
  });
}
