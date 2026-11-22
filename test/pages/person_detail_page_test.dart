// 人员详情页 widget 测试
// 覆盖：基本信息字段渲染、加载失败重试、家庭成员 Tab
// 网络：PersonApi.getPersonDetail -> GET /api/person/:idCard
//       PersonApi.getFamilyMembers  -> GET /api/family/:huHao
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:population_mobile/models/person.dart';
import 'package:population_mobile/pages/person/person_detail_page.dart';
import 'package:population_mobile/services/person_offline_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers.dart';

void main() {
  ensureTestBinding();

  late Directory tempDir;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('person_detail_test_');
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

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    resetApiClientState();
    mockConnectivityCheckResults = ['wifi'];
    await PersonOfflineStore.instance.clear();
    // 预置一个空离线包并让 Store 载入内存，避免 widget 测试里的 fake async
    // 与真实文件 IO 互相卡住，导致 3 秒离线超时被提前触发。
    final offlineDir = Directory('${tempDir.path}/offline');
    if (!await offlineDir.exists()) {
      await offlineDir.create(recursive: true);
    }
    await File('${offlineDir.path}/persons_all.json').writeAsString(
      jsonEncode({'version': 3, 'persons': <Object>[]}),
    );
    await PersonOfflineStore.instance.info();
  });

  const idCard = '110101199001011234';

  testWidgets('加载中先显示进度，完成后渲染基本信息字段', (tester) async {
    installMockAdapter((options) async {
      if (options.path == '/api/person/$idCard') {
        return jsonResponse({
          'person': {
            'id_card': idCard,
            'name': '张三',
            'age': '35',
            'is_dead': '否',
            'hu_hao': 'H001',
            'relation': '户主',
            'phone': '13800138000',
            'address': 'XX村1号',
            'poor_type': '脱贫户',
            'disability': '是',
            'disability_type': '肢体',
            'dis_level': '三级',
            'dibao': '否',
            'tekun': '否',
          },
        });
      }
      if (options.path == '/api/family/H001') {
        return jsonResponse({'members': []});
      }
      return jsonResponse({'error': 'not found'}, statusCode: 404);
    });

    await tester.pumpWidget(const MaterialApp(
      home: PersonDetailPage(idCard: idCard),
    ));

    // 首帧应处于加载态
    expect(find.byType(CircularProgressIndicator), findsWidgets);

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    // 姓名同时出现在 AppBar 标题与基本信息大标题，共 2 处
    expect(find.text('张三'), findsNWidgets(2));
    expect(find.textContaining(idCard), findsWidgets);
    expect(find.text('13800138000'), findsOneWidget);
    expect(find.text('XX村1号'), findsOneWidget);
    expect(find.text('脱贫户'), findsOneWidget);
    // disability == '是' 时应展开残疾类型/等级
    expect(find.text('肢体'), findsOneWidget);
    expect(find.text('三级'), findsOneWidget);
    expect(find.text('身份信息'), findsOneWidget);
    expect(find.text('社会保障'), findsOneWidget);
  });

  testWidgets('详情接口失败时显示错误提示与重试按钮', (tester) async {
    installMockAdapter((options) async {
      if (options.path == '/api/person/$idCard') {
        return jsonResponse({'error': '未找到该人员'}, statusCode: 404);
      }
      return jsonResponse({'error': 'not found'}, statusCode: 404);
    });

    await tester.pumpWidget(const MaterialApp(
      home: PersonDetailPage(idCard: idCard),
    ));
    await tester.pump();
    // 在线失败后会先尝试本地快照回退，最多等 3 秒再显示错误。
    await tester.pump(const Duration(seconds: 4));

    expect(find.textContaining('加载失败'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
  });

  testWidgets('切换到家庭成员 Tab 渲染成员列表', (tester) async {
    installMockAdapter((options) async {
      if (options.path == '/api/person/$idCard') {
        return jsonResponse({
          'person': {
            'id_card': idCard,
            'name': '张三',
            'age': '35',
            'is_dead': '否',
            'hu_hao': 'H001',
            'relation': '户主',
          },
        });
      }
      if (options.path == '/api/family/H001') {
        return jsonResponse({
          'members': [
            {
              'id_card': '110101199001011235',
              'name': '李四',
              'relation': '配偶',
              'is_dead': '否',
            },
          ],
        });
      }
      return jsonResponse({'error': 'not found'}, statusCode: 404);
    });

    await tester.pumpWidget(const MaterialApp(
      home: PersonDetailPage(idCard: idCard),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    await tester.tap(find.text('家庭成员'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('李四'), findsOneWidget);
    expect(find.textContaining('配偶'), findsOneWidget);
  });

  testWidgets('网络恢复后离线详情自动切回在线', (tester) async {
    mockConnectivityCheckResults = ['none'];
    installMockAdapter((options) async {
      if (options.path == '/api/person/$idCard') {
        return jsonResponse({
          'person': {
            'id_card': idCard,
            'name': '在线张三',
            'age': '35',
            'is_dead': '否',
            'hu_hao': 'H001',
            'phone': '13900139000',
          },
        });
      }
      if (options.path == '/api/family/H001') {
        return jsonResponse({'members': []});
      }
      if (options.path == '/api/person/$idCard/subsidies') {
        return jsonResponse({
          'id_card': idCard,
          'person_name': '在线张三',
          'total_count': 0,
          'records': [],
          'by_module': [],
        });
      }
      return jsonResponse({'error': 'not found'}, statusCode: 404);
    });

    await tester.pumpWidget(
      MaterialApp(
        home: PersonDetailPage(
          idCard: idCard,
          preferOffline: true,
          initialPerson: Person(
            idCard: idCard,
            name: '离线张三',
            huHao: 'H001',
            phone: '13800138000',
          ),
        ),
      ),
    );
    await tester.pump();
    // 离线读取要走真实文件 IO，先给异步任务一点真实时间，避免 fake async
    // 直接把 3 秒超时推到前台。
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pumpAndSettle(const Duration(milliseconds: 100));

    expect(find.text('离线张三'), findsWidgets);
    expect(find.textContaining('离线数据 ·'), findsOneWidget);

    mockConnectivityCheckResults = ['wifi'];
    await emitMockConnectivity(['wifi']);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('在线张三'), findsWidgets);
    expect(find.textContaining('离线数据 ·'), findsNothing);
  });
}
