import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../constants/relation_list.dart';
import 'person_form_data.dart';

/// 人员编辑页的通用表单组件。
///
/// 从 `person_edit_page.dart` 抽出来：只负责布局与交互外观，
/// 不持有业务状态，传入什么就渲染什么。
class PersonFormWidgets {
  const PersonFormWidgets._();

  static Widget section(String title, List<Widget> children) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(children: children),
          ),
        ),
      ],
    );
  }

  static Widget textField({
    required TextEditingController controller,
    required String label,
    String? Function(String?)? validator,
    TextInputType? keyboardType,
    List<TextInputFormatter>? inputFormatters,
    int maxLines = 1,
    bool enabled = true,
    bool readOnly = false,
    String? hintText,
    RegExp? pasteFilter,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: TextFormField(
        controller: controller,
        readOnly: readOnly,
        decoration: InputDecoration(
          labelText: label,
          hintText: hintText,
          border: const OutlineInputBorder(),
          filled: !enabled,
          suffixIcon: (pasteFilter != null && enabled && !readOnly)
              ? _PasteButton(controller: controller, filter: pasteFilter)
              : null,
        ),
        validator: validator,
        keyboardType: keyboardType,
        inputFormatters: inputFormatters,
        maxLines: maxLines,
        enabled: enabled,
      ),
    );
  }

  static Widget dropdown({
    required String? value,
    required String label,
    required List<String> items,
    required void Function(String?) onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: DropdownButtonFormField<String>(
        value: value?.isEmpty == true ? null : value,
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
        ),
        menuMaxHeight: 300,
        items: items.map((item) {
          return DropdownMenuItem(
            value: item.isEmpty ? null : item,
            child: Text(item.isEmpty ? '请选择' : item),
          );
        }).toList(),
        onChanged: onChanged,
      ),
    );
  }

  /// 与户主关系：标准下拉；存量不在标准列表的旧值自动并入选项，避免丢失。
  static Widget relationDropdown({
    required String current,
    required void Function(String?) onChanged,
  }) {
    final items = <String>[...kRelations];
    if (current.isNotEmpty && !items.contains(current)) {
      items.insert(0, current);
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: DropdownButtonFormField<String>(
        initialValue: current.isEmpty ? null : current,
        decoration: const InputDecoration(
          labelText: '与户主关系',
          border: OutlineInputBorder(),
        ),
        items: [
          for (final r in items) DropdownMenuItem(value: r, child: Text(r)),
        ],
        onChanged: onChanged,
      ),
    );
  }

  static Widget gradeDropdown({
    required String? value,
    required void Function(String?) onChanged,
  }) {
    final normalized = value != null && value.isEmpty ? null : value;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: DropdownButtonFormField<String>(
        value: normalized,
        menuMaxHeight: 300,
        decoration: const InputDecoration(
          labelText: '年级',
          border: OutlineInputBorder(),
        ),
        items: [
          const DropdownMenuItem(value: null, child: Text('请选择')),
          ...kGradeOptions.entries.map((e) => DropdownMenuItem(
                value: e.key,
                child: Text(e.value),
              )),
        ],
        onChanged: onChanged,
      ),
    );
  }
}

/// 输入框右侧常驻的“粘贴”按钮。
///
/// 安卓上长按输入框弹出的系统菜单偶尔不再出现（第二次长按没有“粘贴”），
/// 电话、身份证这类高频粘贴的字段留一个固定入口，点一下直接把剪贴板写进去，
/// 不依赖长按菜单，也不受系统剪贴板菜单收起的影响。
class _PasteButton extends StatelessWidget {
  const _PasteButton({required this.controller, required this.filter});

  final TextEditingController controller;

  /// 允许粘贴进来的字符，例如电话是数字、身份证是数字加 X。
  final RegExp filter;

  static const _fullWidth = '０１２３４５６７８９Ｘｘ';
  static const _halfWidth = '0123456789Xx';

  /// 全角数字转半角，再按 [filter] 过滤掉空格、横杠、加号等无用字符。
  String _normalize(String raw) {
    final buffer = StringBuffer();
    for (final ch in raw.split('')) {
      final index = _fullWidth.indexOf(ch);
      buffer.write(index >= 0 ? _halfWidth[index] : ch);
    }
    return buffer
        .toString()
        .split('')
        .where((c) => filter.hasMatch(c))
        .join();
  }

  Future<void> _paste(BuildContext context) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    String raw = '';
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      raw = data?.text ?? '';
    } catch (_) {
      raw = '';
    }

    final text = _normalize(raw);
    if (text.isEmpty) {
      messenger?.showSnackBar(
        const SnackBar(content: Text('剪贴板里没有可粘贴的数字，请先复制号码')),
      );
      return;
    }

    final value = controller.value;
    final selection = value.selection;
    final start = selection.isValid ? selection.start : value.text.length;
    final end = selection.isValid ? selection.end : value.text.length;
    controller.value = TextEditingValue(
      text: value.text.replaceRange(start, end, text),
      selection: TextSelection.collapsed(offset: start + text.length),
    );
  }

  @override
  Widget build(BuildContext context) {
    return IconButton(
      icon: const Icon(Icons.content_paste, size: 18),
      tooltip: '粘贴',
      visualDensity: VisualDensity.compact,
      onPressed: () => _paste(context),
    );
  }
}
