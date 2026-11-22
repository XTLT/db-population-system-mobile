import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// 一次手写签名结果：PNG base64（透明底）+ 签名时间。
class SignatureCapture {
  final String base64Png;
  final String signedAt;

  const SignatureCapture({required this.base64Png, required this.signedAt});
}

/// 申请人手写签名页。确认后返回透明底 PNG base64。
class SignaturePadPage extends StatefulWidget {
  final String title;

  const SignaturePadPage({super.key, this.title = '申请人手写签名'});

  @override
  State<SignaturePadPage> createState() => _SignaturePadPageState();
}

class _SignaturePadPageState extends State<SignaturePadPage> {
  final GlobalKey _boundaryKey = GlobalKey();
  final List<List<Offset>> _strokes = [];
  List<Offset>? _currentStroke;
  bool _exporting = false;

  bool get _hasInk => _strokes.any((stroke) => stroke.isNotEmpty);

  void _start(Offset point) {
    setState(() {
      _currentStroke = [point];
      _strokes.add(_currentStroke!);
    });
  }

  void _extend(Offset point) {
    final stroke = _currentStroke;
    if (stroke == null) return;
    setState(() => stroke.add(point));
  }

  void _end() {
    _currentStroke = null;
  }

  void _clear() {
    setState(() {
      _strokes.clear();
      _currentStroke = null;
    });
  }

  Future<void> _confirm() async {
    if (!_hasInk) {
      _toast('请先在签名框内手写签名');
      return;
    }
    setState(() => _exporting = true);
    try {
      final boundary = _boundaryKey.currentContext?.findRenderObject()
          as RenderRepaintBoundary?;
      if (boundary == null) {
        _toast('签名画板尚未准备好，请重试');
        return;
      }
      final image = await boundary.toImage(pixelRatio: 2.0);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      if (data == null) {
        _toast('签名图片生成失败，请重试');
        return;
      }
      final bytes = data.buffer.asUint8List();
      final now = DateTime.now();
      final signedAt = '${now.year.toString().padLeft(4, '0')}-'
          '${now.month.toString().padLeft(2, '0')}-'
          '${now.day.toString().padLeft(2, '0')} '
          '${now.hour.toString().padLeft(2, '0')}:'
          '${now.minute.toString().padLeft(2, '0')}:'
          '${now.second.toString().padLeft(2, '0')}';
      if (!mounted) return;
      Navigator.of(context).pop(
        SignatureCapture(base64Png: base64Encode(bytes), signedAt: signedAt),
      );
    } catch (e) {
      _toast('签名图片生成失败：$e');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: SafeArea(
        child: Column(
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Text(
                '请申请人在下方框内手写姓名。确认后签名图只嵌入申请表 PDF；'
                '村负责人和五个审批机构仍保留打印后手写/盖章，Excel 保留空白手签位。',
                style: TextStyle(fontSize: 12, color: Colors.grey),
              ),
            ),
            Expanded(
              child: Container(
                margin: const EdgeInsets.symmetric(horizontal: 16),
                decoration: BoxDecoration(
                  color: Colors.white,
                  border: Border.all(color: Colors.grey.shade400),
                  borderRadius: BorderRadius.circular(6),
                ),
                clipBehavior: Clip.antiAlias,
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: RepaintBoundary(
                        key: _boundaryKey,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onPanStart: (details) => _start(details.localPosition),
                          onPanUpdate: (details) => _extend(details.localPosition),
                          onPanEnd: (_) => _end(),
                          onPanCancel: _end,
                          child: CustomPaint(
                            painter: _SignaturePainter(_strokes),
                            size: Size.infinite,
                          ),
                        ),
                      ),
                    ),
                    if (!_hasInk)
                      const Positioned.fill(
                        child: IgnorePointer(
                          child: Center(
                            child: Text(
                              '请在此处签名',
                              style: TextStyle(fontSize: 16, color: Colors.black26),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _exporting ? null : _clear,
                      icon: const Icon(Icons.refresh),
                      label: const Text('清除重签'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _exporting ? null : _confirm,
                      icon: _exporting
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.check),
                      label: const Text('确认签名'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SignaturePainter extends CustomPainter {
  final List<List<Offset>> strokes;

  _SignaturePainter(this.strokes);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.black
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    for (final stroke in strokes) {
      if (stroke.isEmpty) continue;
      if (stroke.length == 1) {
        canvas.drawCircle(stroke.first, 2, paint..style = PaintingStyle.fill);
        paint.style = PaintingStyle.stroke;
        continue;
      }
      final path = Path()..moveTo(stroke.first.dx, stroke.first.dy);
      for (final point in stroke.skip(1)) {
        path.lineTo(point.dx, point.dy);
      }
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _SignaturePainter oldDelegate) => true;
}
