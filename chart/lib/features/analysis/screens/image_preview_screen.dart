import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:provider/provider.dart';
import 'package:flutter/rendering.dart';
import 'package:image_picker/image_picker.dart';


import '../../../core/constants/app_constants.dart';
import '../../../core/theme/app_theme.dart';
import '../../../widgets/shared_widgets.dart';
import '../../providers.dart';
import 'analysis_result_screen.dart';
import '../../../services/analytics_service.dart';

enum _DrawTool { none, pen, line, rect, crop }

class _DrawPoint {
  final Offset offset;
  final Color color;
  final double strokeWidth;
  final bool isLineStart;
  const _DrawPoint(this.offset, this.color, this.strokeWidth,
      {this.isLineStart = false});
}

class ImagePreviewScreen extends StatefulWidget {
  final File imageFile;
  const ImagePreviewScreen({super.key, required this.imageFile});

  @override
  State<ImagePreviewScreen> createState() =>
      _ImagePreviewScreenState();
}

class _ImagePreviewScreenState extends State<ImagePreviewScreen> {
  final GlobalKey _repaintKey = GlobalKey();

  /// Extra timeframe images for a multi-timeframe analysis (max 2).
  final List<File> _extraImages = [];

  @override
  void initState() {
    super.initState();
    AnalyticsService.instance.logScreen('image_preview', context);
  }

  _DrawTool _selectedTool = _DrawTool.none;
  Color _drawColor = AppColors.emerald;
  double _strokeWidth = 2.5;

  final List<List<_DrawPoint>> _strokes = [];
  List<_DrawPoint> _currentStroke = [];

  bool _showDisclaimer = true;

  // Crop state
  Offset? _cropStart;
  Offset? _cropEnd;
  bool _isCropping = false;
  Size? _imageRenderSize;
  Offset? _imageRenderOffset;
  final GlobalKey _imageContainerKey = GlobalKey();

  final List<Color> _colorPalette = [
    AppColors.emerald,
    AppColors.red,
    AppColors.gold,
    AppColors.blue,
    Colors.white,
    Colors.orange,
  ];

  /// Returns the rendered size and top-left offset of the image within the container
  void _measureImageRender() {
    final ctx = _imageContainerKey.currentContext;
    if (ctx == null) return;
    final box = ctx.findRenderObject() as RenderBox?;
    if (box == null) return;
    _imageRenderSize = box.size;
    _imageRenderOffset = box.localToGlobal(Offset.zero);
  }

  Future<void> _applyCrop() async {
    if (_cropStart == null || _cropEnd == null) {
      AppConstants.showErrorToast(context, "Please select area to crop first");
      return;
    }

    final minX = _cropStart!.dx < _cropEnd!.dx ? _cropStart!.dx : _cropEnd!.dx;
    final minY = _cropStart!.dy < _cropEnd!.dy ? _cropStart!.dy : _cropEnd!.dy;
    final maxX = _cropStart!.dx > _cropEnd!.dx ? _cropStart!.dx : _cropEnd!.dx;
    final maxY = _cropStart!.dy > _cropEnd!.dy ? _cropStart!.dy : _cropEnd!.dy;

    if ((maxX - minX) < 10 || (maxY - minY) < 10) {
      AppConstants.showErrorToast(context, "Please select area to crop first");
      return;
    }

    // Get the container size that holds the image
    final ctx = _imageContainerKey.currentContext;
    if (ctx == null) return;
    final box = ctx.findRenderObject() as RenderBox?;
    if (box == null) return;
    final containerSize = box.size;

    // Load the original image to get its real dimensions
    final bytes = await widget.imageFile.readAsBytes();
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    final imgW = frame.image.width.toDouble();
    final imgH = frame.image.height.toDouble();

    // BoxFit.contain logic: compute actual rendered image rect inside container
    final containerAspect = containerSize.width / containerSize.height;
    final imgAspect = imgW / imgH;
    double renderW, renderH, renderX, renderY;
    if (imgAspect > containerAspect) {
      renderW = containerSize.width;
      renderH = containerSize.width / imgAspect;
      renderX = 0;
      renderY = (containerSize.height - renderH) / 2;
    } else {
      renderH = containerSize.height;
      renderW = containerSize.height * imgAspect;
      renderX = (containerSize.width - renderW) / 2;
      renderY = 0;
    }

    // Map tap coordinates (within container) to image pixel coordinates
    final scaleX = imgW / renderW;
    final scaleY = imgH / renderH;

    int cropX = ((minX - renderX) * scaleX).round().clamp(0, imgW.toInt());
    int cropY = ((minY - renderY) * scaleY).round().clamp(0, imgH.toInt());
    int cropW = ((maxX - minX) * scaleX).round().clamp(1, imgW.toInt() - cropX);
    int cropH = ((maxY - minY) * scaleY).round().clamp(1, imgH.toInt() - cropY);

    // Use ui.Canvas to crop
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final srcRect = Rect.fromLTWH(
        cropX.toDouble(), cropY.toDouble(), cropW.toDouble(), cropH.toDouble());
    final dstRect = Rect.fromLTWH(0, 0, cropW.toDouble(), cropH.toDouble());
    canvas.drawImageRect(frame.image, srcRect, dstRect, Paint());
    final picture = recorder.endRecording();
    final croppedImage = await picture.toImage(cropW, cropH);
    final byteData =
        await croppedImage.toByteData(format: ui.ImageByteFormat.png);
    final croppedBytes = byteData!.buffer.asUint8List();

    final dir = Directory.systemTemp;
    final croppedFile = File(
        '${dir.path}/cropped_${DateTime.now().millisecondsSinceEpoch}.png');
    await croppedFile.writeAsBytes(croppedBytes);

    if (!mounted) return;
    AnalyticsService.instance.logEvent('image_cropped');
    // Replace the image and reset crop state
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => ImagePreviewScreen(imageFile: croppedFile),
      ),
    );
  }

  Future<File> _captureAnnotated() async {
    final boundary = _repaintKey.currentContext!.findRenderObject()
        as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 2.0);
    final byteData =
        await image.toByteData(format: ui.ImageByteFormat.png);
    final bytes = byteData!.buffer.asUint8List();
    final dir = Directory.systemTemp;
    final file = File(
        '${dir.path}/annotated_${DateTime.now().millisecondsSinceEpoch}.png');
    await file.writeAsBytes(bytes);
    return file;
  }

  Widget _buildTimeframeRow() {
    return Padding(
      padding: const EdgeInsets.only(bottom: Insets.sm),
      child: Row(
        children: [
          for (var i = 0; i < _extraImages.length; i++)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Image.file(_extraImages[i],
                        width: 44, height: 44, fit: BoxFit.cover),
                  ),
                  Positioned(
                    right: -6,
                    top: -6,
                    child: GestureDetector(
                      onTap: () => setState(() => _extraImages.removeAt(i)),
                      child: const CircleAvatar(
                        radius: 9,
                        backgroundColor: AppColors.red,
                        child: Icon(Icons.close, size: 12, color: Colors.white),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if (_extraImages.length < 2)
            TextButton.icon(
              onPressed: _addTimeframe,
              icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
              label: const Text('Add another timeframe (+1 credit)',
                  style: TextStyle(fontSize: 12)),
            ),
        ],
      ),
    );
  }

  bool _picking = false;

  Future<void> _addTimeframe() async {
    if (_extraImages.length >= 2 || _picking) return;
    _picking = true;
    XFile? x;
    try {
      x = await ImagePicker()
          .pickImage(source: ImageSource.gallery, imageQuality: 90);
    } on PlatformException catch (e) {
      debugPrint('MyLog add timeframe pick failed: ${e.code}');
      return;
    } finally {
      _picking = false;
    }
    if (x == null || !mounted) return;
    setState(() => _extraImages.add(File(x!.path)));
    AnalyticsService.instance
        .logEvent('multi_timeframe_added', {'count': _extraImages.length});
  }

  void _onAnalyze() async {
    if (!mounted) return;
    File fileToAnalyze;
    if (_strokes.isNotEmpty) {
      fileToAnalyze = await _captureAnnotated();
    } else {
      fileToAnalyze = widget.imageFile;
    }

    AnalyticsService.instance.logEvent('image_preview_confirm', {
      'annotated': _strokes.isNotEmpty,
      'source': AnalyticsService.instance.currentImageSource,
    });
    context.read<AnalysisProvider>().reset();
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) =>
            AnalysisResultScreen(
                imageFile: fileToAnalyze,
                extraImages: List<File>.of(_extraImages)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.bgColor(context),
      appBar: AppTopBar(
        title: 'Preview & Markup',
        actions: [
          if (_strokes.isNotEmpty)
            TextButton(
              onPressed: () {
                setState(() {
                  _strokes.clear();
                  _currentStroke = [];
                });
              },
              child: const Text('Clear',
                  style: TextStyle(color: AppColors.textSecondary, fontSize: 13)),
            ),
        ],
      ),
      body: Column(
        children: [
          // Chart preview with drawing overlay
          Expanded(
            child: Stack(
              children: [
                RepaintBoundary(
                  key: _repaintKey,
                  child: Stack(
                    children: [
                      // Image
                      Positioned.fill(
                        child: KeyedSubtree(
                          key: _imageContainerKey,
                          child: Image.file(
                          widget.imageFile,
                          fit: BoxFit.contain,
                        ),
                        ),
                      ),
                      // Drawing canvas
                      Positioned.fill(
                        child: GestureDetector(
                          onPanStart: (_selectedTool == _DrawTool.none || _selectedTool == _DrawTool.crop)
                              ? null
                              : (d) {
                                  setState(() {
                                    _currentStroke = [
                                      _DrawPoint(d.localPosition,
                                          _drawColor, _strokeWidth,
                                          isLineStart: true)
                                    ];
                                  });
                                },
                          onPanUpdate: (_selectedTool == _DrawTool.none || _selectedTool == _DrawTool.crop)
                              ? null
                              : (d) {
                                  setState(() {
                                    _currentStroke.add(_DrawPoint(
                                        d.localPosition,
                                        _drawColor,
                                        _strokeWidth));
                                  });
                                },
                          onPanEnd: (_selectedTool == _DrawTool.none || _selectedTool == _DrawTool.crop)
                              ? null
                              : (d) {
                                  setState(() {
                                    if (_currentStroke.isNotEmpty) {
                                      _strokes.add(
                                          List.from(_currentStroke));
                                    }
                                    _currentStroke = [];
                                  });
                                },
                          child: CustomPaint(
                            painter: _DrawingPainter(
                              strokes: _strokes,
                              currentStroke: _currentStroke,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                // Crop selection overlay — outside RepaintBoundary so it's
                // not baked into the annotated image export
                if (_selectedTool == _DrawTool.crop)
                  Positioned.fill(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onPanStart: (d) {
                        setState(() {
                          _cropStart = d.localPosition;
                          _cropEnd = d.localPosition;
                          _isCropping = true;
                        });
                      },
                      onPanUpdate: (d) {
                        setState(() => _cropEnd = d.localPosition);
                      },
                      onPanEnd: (_) {
                        setState(() => _isCropping = false);
                      },
                      child: _cropStart != null && _cropEnd != null
                          ? CustomPaint(
                              painter: _CropOverlayPainter(
                                start: _cropStart!,
                                end: _cropEnd!,
                              ),
                            )
                          : const SizedBox.expand(),
                    ),
                  ),
              ],
            ),
          ),

          // Crop apply bar
          if (_selectedTool == _DrawTool.crop &&
              _cropStart != null &&
              _cropEnd != null)
            Container(
              padding: const EdgeInsets.symmetric(
                  horizontal: Insets.md, vertical: Insets.sm),
              decoration: const BoxDecoration(
                color: AppColors.surface,
                border: Border(
                    top: BorderSide(color: AppColors.border, width: 0.5)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: OutlineButton(
                      label: 'Cancel',
                      icon: const Icon(Icons.close_rounded,
                          size: 18, color: AppColors.textSecondary),
                      onTap: () => setState(() {
                        _cropStart = null;
                        _cropEnd = null;
                        _selectedTool = _DrawTool.none;
                      }),
                    ),
                  ),
                  const SizedBox(width: Insets.sm),
                  Expanded(
                    flex: 2,
                    child: GradientButton(
                      label: 'Apply Crop',
                      icon: const Icon(Icons.crop_rounded,
                          color: AppColors.bg, size: 16),
                      onTap: _applyCrop,
                    ),
                  ),
                ],
              ),
            ),

          // Toolbar
          Container(
            padding: const EdgeInsets.symmetric(
                horizontal: Insets.md, vertical: Insets.sm),
            decoration: const BoxDecoration(
              color: AppColors.surface,
              border:
                  Border(top: BorderSide(color: AppColors.border, width: 0.5)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Tool row
                Row(
                  children: [
                    const Text('Markup:',
                        style: TextStyle(
                            fontSize: 12, color: AppColors.textSecondary)),
                    const SizedBox(width: 8),
                    _ToolBtn(
                      icon: Icons.touch_app_outlined,
                      label: 'None',
                      selected: _selectedTool == _DrawTool.none,
                      onTap: () =>
                          setState(() => _selectedTool = _DrawTool.none),
                    ),
                    const SizedBox(width: 6),
                    _ToolBtn(
                      icon: Icons.edit_rounded,
                      label: 'Draw',
                      selected: _selectedTool == _DrawTool.pen,
                      onTap: () =>
                          setState(() => _selectedTool = _DrawTool.pen),
                    ),
                    const SizedBox(width: 6),
                    _ToolBtn(
                      icon: Icons.crop_rounded,
                      label: 'Crop',
                      selected: _selectedTool == _DrawTool.crop,
                      onTap: () {
                        setState(() {
                          _selectedTool = _DrawTool.crop;
                          _cropStart = Offset.zero;
                          _cropEnd = Offset.zero;
                        });
                      },
                    ),
                    // const SizedBox(width: 6),
                    // _ToolBtn(
                    //   icon: Icons.horizontal_rule_rounded,
                    //   label: 'Line',
                    //   selected: _selectedTool == _DrawTool.line,
                    //   onTap: () =>
                    //       setState(() => _selectedTool = _DrawTool.line),
                    // ),
                    const Spacer(),
                    // Stroke width — only shown when a drawing tool is active
                    if (_selectedTool == _DrawTool.pen)
                      GestureDetector(
                        onTap: () => setState(() =>
                            _strokeWidth = _strokeWidth == 2.5 ? 4.5 : 2.5),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: AppColors.card,
                            borderRadius:
                                BorderRadius.circular(Radii.sm),
                            border:
                                Border.all(color: AppColors.border),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.line_weight_rounded,
                                  size: 14,
                                  color: AppColors.textSecondary),
                              const SizedBox(width: 4),
                              Text(
                                  _strokeWidth == 2.5
                                      ? 'Thin'
                                      : 'Thick',
                                  style: const TextStyle(
                                      fontSize: 11,
                                      color: AppColors.textSecondary)),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                if(_selectedTool == _DrawTool.pen)
                Row(
                  children: [
                    const Text('Color:',
                        style: TextStyle(
                            fontSize: 12, color: AppColors.textSecondary)),
                    const SizedBox(width: 8),
                    ..._colorPalette.map((c) => GestureDetector(
                          onTap: () => setState(() => _drawColor = c),
                          child: Container(
                            margin: const EdgeInsets.only(right: 6),
                            width: 22,
                            height: 22,
                            decoration: BoxDecoration(
                              color: c,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: _drawColor == c
                                    ? Colors.white
                                    : Colors.transparent,
                                width: 2,
                              ),
                            ),
                          ),
                        )),
                  ],
                ),
              ],
            ),
          ),

          // Disclaimer + CTA
          Container(
            padding: const EdgeInsets.all(Insets.md),
            color: AppColors.bg,
            child: Column(
              children: [
                if (_showDisclaimer)
                  DisclaimerBanner(
                    text: AppConstants.analysisDisclaimer,
                  ),
                if (_showDisclaimer) const SizedBox(height: Insets.md),
                _buildTimeframeRow(),
                Row(
                  children: [
                    Expanded(
                      child: OutlineButton(
                        label: 'Retake',
                        icon: const Icon(Icons.refresh_rounded,
                            size: 16, color: AppColors.textSecondary),
                        onTap: () => Navigator.of(context).pop(),
                      ),
                    ),
                    const SizedBox(width: Insets.sm),
                    Expanded(
                      flex: 2,
                      child: GradientButton(
                        label: _extraImages.isEmpty
                            ? 'Analyze Chart'
                            : 'Analyze (${1 + _extraImages.length} credits)',
                        icon: const Icon(Icons.auto_awesome_rounded,
                            color: AppColors.bg, size: 16),
                        onTap: _onAnalyze,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ToolBtn extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _ToolBtn({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: selected
              ? AppColors.gold.withOpacity(0.15)
              : AppColors.card,
          borderRadius: BorderRadius.circular(Radii.sm),
          border: Border.all(
            color: selected ? AppColors.gold.withOpacity(0.5) : AppColors.border,
          ),
        ),
        child: Row(
          children: [
            Icon(icon,
                size: 13,
                color:
                    selected ? AppColors.gold : AppColors.textSecondary),
            const SizedBox(width: 4),
            Text(label,
                style: TextStyle(
                    fontSize: 11,
                    color: selected
                        ? AppColors.gold
                        : AppColors.textSecondary)),
          ],
        ),
      ),
    );
  }
}

class _DrawingPainter extends CustomPainter {
  final List<List<_DrawPoint>> strokes;
  final List<_DrawPoint> currentStroke;

  const _DrawingPainter({
    required this.strokes,
    required this.currentStroke,
  });

  @override
  void paint(Canvas canvas, Size size) {
    for (final stroke in [...strokes, currentStroke]) {
      if (stroke.isEmpty) continue;
      final paint = Paint()
        ..color = stroke.first.color
        ..strokeWidth = stroke.first.strokeWidth
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;

      final path = Path();
      path.moveTo(stroke.first.offset.dx, stroke.first.offset.dy);
      for (int i = 1; i < stroke.length; i++) {
        path.lineTo(stroke[i].offset.dx, stroke[i].offset.dy);
      }
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(_DrawingPainter old) => true;
}

class _CropOverlayPainter extends CustomPainter {
  final Offset start;
  final Offset end;

  const _CropOverlayPainter({required this.start, required this.end});

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromPoints(start, end);

    // Dim everything outside the crop rect
    final dimPaint = Paint()..color = Colors.black.withOpacity(0.5);
    final path = Path()
      ..addRect(Rect.fromLTWH(0, 0, size.width, size.height))
      ..addRect(rect)
      ..fillType = PathFillType.evenOdd;
    canvas.drawPath(path, dimPaint);

    // Crop border
    final borderPaint = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    canvas.drawRect(rect, borderPaint);

    // Rule-of-thirds grid
    final gridPaint = Paint()
      ..color = Colors.white.withOpacity(0.35)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.8;
    final w3 = rect.width / 3;
    final h3 = rect.height / 3;
    for (int i = 1; i < 3; i++) {
      canvas.drawLine(
          Offset(rect.left + w3 * i, rect.top),
          Offset(rect.left + w3 * i, rect.bottom),
          gridPaint);
      canvas.drawLine(
          Offset(rect.left, rect.top + h3 * i),
          Offset(rect.right, rect.top + h3 * i),
          gridPaint);
    }

    // Corner handles
    const handleLen = 16.0;
    const handleWidth = 2.5;
    final handlePaint = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = handleWidth
      ..strokeCap = StrokeCap.round;

    final corners = [
      [rect.topLeft, const Offset(handleLen, 0), const Offset(0, handleLen)],
      [rect.topRight, const Offset(-handleLen, 0), const Offset(0, handleLen)],
      [rect.bottomLeft, const Offset(handleLen, 0), const Offset(0, -handleLen)],
      [rect.bottomRight, const Offset(-handleLen, 0), const Offset(0, -handleLen)],
    ];

    for (final c in corners) {
      final origin = c[0] as Offset;
      canvas.drawLine(origin, origin + (c[1] as Offset), handlePaint);
      canvas.drawLine(origin, origin + (c[2] as Offset), handlePaint);
    }
  }

  @override
  bool shouldRepaint(_CropOverlayPainter old) =>
      old.start != start || old.end != end;
}
