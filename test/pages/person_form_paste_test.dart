import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:population_mobile/pages/person/person_form_widgets.dart';

/// 输入框右侧“粘贴”按钮：点一下就把剪贴板内容写进输入框。
///
/// 这条路径不经过安卓长按菜单，所以系统菜单第二次不弹时也能粘贴。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  void mockClipboard(WidgetTester tester, String? text) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.getData') {
          return text == null ? null : <String, dynamic>{'text': text};
        }
        return null;
      },
    );
  }

  Widget buildField(TextEditingController controller, {RegExp? filter}) {
    return MaterialApp(
      home: Scaffold(
        body: PersonFormWidgets.textField(
          controller: controller,
          label: '电话',
          pasteFilter: filter ?? RegExp(r'[0-9]'),
        ),
      ),
    );
  }

  testWidgets('电话框点粘贴：去掉空格后写入', (tester) async {
    final controller = TextEditingController();
    mockClipboard(tester, '138 0013 8000');

    await tester.pumpWidget(buildField(controller));
    await tester.tap(find.byIcon(Icons.content_paste));
    await tester.pumpAndSettle();

    expect(controller.text, '13800138000');
    controller.dispose();
  });

  testWidgets('全角数字也能粘贴成半角', (tester) async {
    final controller = TextEditingController();
    mockClipboard(tester, '１３８００１３８０００');

    await tester.pumpWidget(buildField(controller));
    await tester.tap(find.byIcon(Icons.content_paste));
    await tester.pumpAndSettle();

    expect(controller.text, '13800138000');
    controller.dispose();
  });

  testWidgets('连续粘贴两次都能生效', (tester) async {
    final controller = TextEditingController();
    mockClipboard(tester, '13800138001');

    await tester.pumpWidget(buildField(controller));
    await tester.tap(find.byIcon(Icons.content_paste));
    await tester.pumpAndSettle();
    expect(controller.text, '13800138001');

    // 选中全部后再粘贴，模拟“替换成新号码”
    controller.selection = TextSelection(
      baseOffset: 0,
      extentOffset: controller.text.length,
    );
    mockClipboard(tester, '13800138002');
    await tester.tap(find.byIcon(Icons.content_paste));
    await tester.pumpAndSettle();

    expect(controller.text, '13800138002');
    controller.dispose();
  });

  testWidgets('剪贴板没有文字时给出提示且不改动内容', (tester) async {
    final controller = TextEditingController(text: '138');
    mockClipboard(tester, null);

    await tester.pumpWidget(buildField(controller));
    await tester.tap(find.byIcon(Icons.content_paste));
    await tester.pumpAndSettle();

    expect(controller.text, '138');
    expect(find.text('剪贴板里没有可粘贴的数字，请先复制号码'), findsOneWidget);
    controller.dispose();
  });

  testWidgets('身份证框保留 X，过滤横杠空格', (tester) async {
    final controller = TextEditingController();
    mockClipboard(tester, '520325 19900101 123X');

    await tester.pumpWidget(buildField(controller, filter: RegExp(r'[0-9Xx]')));
    await tester.tap(find.byIcon(Icons.content_paste));
    await tester.pumpAndSettle();

    expect(controller.text, '52032519900101123X');
    controller.dispose();
  });
}