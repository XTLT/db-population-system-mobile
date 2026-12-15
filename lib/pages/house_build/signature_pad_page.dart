import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:sensors_plus/sensors_plus.dart';

/// 一次手写签名结果：PNG base64（透明底）+ 签名时间。
class SignatureCapture {
  final String base64Png;
  final String signedAt;

  const SignatureCapture({required this.base64Png, required this.signedAt});
}

/// 手机握持方向（按重力加速度判断）。
enum _HoldOrientation {
  portraitUp,
  portraitDown,
  landscapeLeft,
  landscapeRight,
  unknown,
}

/// 申请人手写签名页。确认后返回透明底 PNG base64。
///
/// 横屏书写时触摸坐标可能与画布方向错位，导出前按物理握持方向自动转正；
/// 预览页仍保留“旋转 90° / 重签”兜底，避免自动判断把签名转成倒置。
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

  StreamSubscription<AccelerometerEvent>? _motionSub;
  _HoldOrientation _hold = _HoldOrientation.unknown;

  @override
  void initState() {
    super.initState();
    _motionSub = accelerometerEventStream().listen(
      _onMotion,
      onError: (_) => _hold = _HoldOrientation.unknown,
      cancelOnError: false,
    );
  }

  @override
  void dispose() {
    _motionSub?.cancel();
    super.dispose();
  }

  void _onMotion(AccelerometerEvent event) {
    const double threshold = 4.0; // m/s²，低于视为平放/抖动
    final double ax = event.x;
    final double ay = event.y;
    if (ay.abs() >= ax.abs()) {
      if (ay <= -threshold) {
        _hold = _HoldOrientation.portraitUp;
      } else if (ay >= threshold) {
        _hold = _HoldOrientation.portraitDown;
      } else {
        _hold = _HoldOrientation.unknown;
      }
    } else {
      if (ax >= threshold) {
        _hold = _HoldOrientation.landscapeLeft;
      } else if (ax <= -threshold) {
        _hold = _HoldOrientation.landscapeRight;
      } else {
        _hold = _HoldOrientation.unknown;
      }
    }
  }

  bool get _hasInk => _strokes.any((stroke) => stroke.isNotEmpty);

  /// 笔迹包围盒（画板局部坐标）。
  Rect? get _inkBounds {
    double? l, t, r, b;
    for (final stroke in _strokes) {
      for (final point in stroke) {
        l = l == null ? point.dx : math.min(l, point.dx);
        r = r == null ? point.dx : math.max(r, point.dx);
        t = t == null ? point.dy : math.min(t, point.dy);
        b = b == null ? point.dy : math.max(b, point.dy);
      }
    }
    if (l == null || t == null || r == null || b == null) return null;
    return Rect.fromLTRB(l, t, r, b);
  }

  /// 自动判断需要旋转的四分之一圈数：0 不转、1 顺时针 90°、2 倒置、3 逆时针 90°。
  int _autoQuarter() {
    final bounds = _inkBounds;
    if (bounds == null) return 0;
    // 正常横向签名笔迹宽 ≥ 高；明显竖长说明被侧翻，才需要按握持方向转正。
    final bool sideways = bounds.height > bounds.width * 1.05;
    if (!sideways) return 0;
    switch (_hold) {
      case _HoldOrientation.portraitUp:
        return 0;
      case _HoldOrientation.portraitDown:
        return 2;
      case _HoldOrientation.landscapeLeft:
        return 1; // 顺时针 90°，方向映射以 50 真机实测为准
      case _HoldOrientation.landscapeRight:
        return 3; // 逆时针 90°，方向映射以 50 真机实测为准
      case _HoldOrientation.unknown:
        return 1;
    }
  }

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

  String _timestamp() {
    final now = DateTime.now();
    return '${now.year.toString().padLeft(4, '0')}-'
        '${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')} '
        '${now.hour.toString().padLeft(2, '0')}:'
        '${now.minute.toString().padLeft(2, '0')}:'
        '${now.second.toString().padLeft(2, '0')}';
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
      final raw = await boundary.toImage(pixelRatio: 2.0);
      final normalized = await rotateQuarter(raw, _autoQuarter());
      raw.dispose();
      final data = await normalized.toByteData(format: ui.ImageByteFormat.png);
      normalized.dispose();
      if (data == null) {
        _toast('签名图片生成失败，请重试');
        return;
      }
      final bytes = data.buffer.asUint8List();
      final signedAt = _timestamp();
      if (!mounted) return;
      final confirmed = await _showPreview(bytes);
      if (confirmed == null || !mounted) return;
      Navigator.of(context).pop(
        SignatureCapture(
          base64Png: base64Encode(confirmed),
          signedAt: signedAt,
        ),
      );
    } catch (e) {
      _toast('签名图片生成失败：$e');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<Uint8List?> _showPreview(Uint8List sourcePng) async {
    return showDialog<Uint8List>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) =>
          _SignaturePreviewDialog(sourcePng: sourcePng),
    );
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
                '请在下方框内手写姓名，方向会自动校正；预览不对可手动旋转。'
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

/// 签名预览弹窗：自动转正后再核对，可手动旋转 90° 或放弃重签。
class _SignaturePreviewDialog extends StatefulWidget {
  final Uint8List sourcePng;

  const _SignaturePreviewDialog({required this.sourcePng});

  @override
  State<_SignaturePreviewDialog> createState() => _SignaturePreviewState();
}

class _SignaturePreviewState extends State<_SignaturePreviewDialog> {
  ui.Image? _source;
  ui.Image? _preview;
  int _quarter = 0;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _decode();
  }

  Future<void> _decode() async {
    final codec = await ui.instantiateImageCodec(widget.sourcePng);
    final frame = await codec.getNextFrame();
    _source = frame.image;
    await _applyRotation();
    if (mounted) setState(() => _ready = true);
  }

  Future<void> _applyRotation() async {
    final source = _source;
    if (source == null) return;
    final next = await rotateQuarter(source, _quarter);
    final old = _preview;
    _preview = next;
    if (old != null && old != source) old.dispose();
  }

  Future<void> _rotate() async {
    _quarter = (_quarter + 1) % 4;
    await _applyRotation();
    if (mounted) setState(() {});
  }

  Future<Uint8List> _currentPng() async {
    final preview = _preview!;
    final data = await preview.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  }

  @override
  void dispose() {
    if (_preview != null && _preview != _source) _preview!.dispose();
    _source?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('确认签名方向'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: 180,
            child: _ready && _preview != null
                ? RawImage(image: _preview)
                : const Center(child: CircularProgressIndicator()),
          ),
          const SizedBox(height: 8),
          const Text(
            '方向不对可点“旋转 90°”，确认无误后再保存。',
            style: TextStyle(fontSize: 12, color: Colors.grey),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(null),
          child: const Text('重签'),
        ),
        OutlinedButton.icon(
          onPressed: _ready ? _rotate : null,
          icon: const Icon(Icons.rotate_right),
          label: const Text('旋转 90°'),
        ),
        FilledButton(
          onPressed: _ready
              ? () async => Navigator.of(context).pop(await _currentPng())
              : null,
          child: const Text('确认'),
        ),
      ],
    );
  }
}

/// 把 [src] 按四分之一圈数旋转后返回新图；[quarter] 为 0 时原样返回。
///
/// 1 = 顺时针 90°，2 = 180°，3 = 逆时针 90°。
Future<ui.Image> rotateQuarter(ui.Image src, int quarter) async {
  final q = quarter % 4;
  if (q == 0) return src;
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final w = src.width.toDouble();
  final h = src.height.toDouble();
  double targetW, targetH;
  switch (q) {
    case 1:
      targetW = h;
      targetH = w;
      canvas.translate(h, 0);
      canvas.rotate(math.pi / 2);
      break;
    case 2:
      targetW = w;
      targetH = h;
      canvas.translate(w, h);
      canvas.rotate(math.pi);
      break;
    case 3:
      targetW = h;
      targetH = w;
      canvas.translate(0, w);
      canvas.rotate(-math.pi / 2);
      break;
    default:
      targetW = w;
      targetH = h;
  }
  canvas.drawImage(src, Offset.zero, Paint());
  final picture = recorder.endRecording();
  return picture.toImage(targetW.round(), targetH.round());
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
