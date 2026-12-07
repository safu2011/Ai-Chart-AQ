import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:screenshot/screenshot.dart';
import 'package:share_plus/share_plus.dart';

import '../core/constants/app_constants.dart';
import '../models/chart_analysis.dart';

/// Exports an analysis as a share-card image (PNG) or a PDF report.
///
/// Both are rendered from Flutter widgets to an image first, so every
/// language and script the AI may answer in renders correctly. The PDF embeds
/// that image (built by a small hand-written PDF writer below).
class ReportExportService {
  ReportExportService._();
  static final ReportExportService instance = ReportExportService._();

  final ScreenshotController _shot = ScreenshotController();

  static const Color _bg = Color(0xFF0E1320);
  static const Color _card = Color(0xFF171E30);
  static const Color _gold = Color(0xFFE7B84B);
  static const Color _text = Color(0xFFF2F4F8);
  static const Color _muted = Color(0xFF9AA3B5);
  static const Color _green = Color(0xFF2FBF8F);
  static const Color _red = Color(0xFFE5555D);

  // ── Public API ────────────────────────────────────────────────────────────

  /// Renders a compact, shareable card and opens the share sheet.
  Future<void> shareCard(BuildContext context, ChartAnalysis a) async {
    final png = await _render(context, _cardWidget(a), width: 380);
    final file = await _write('${_slug(a)}_card.png', png);
    await Share.shareXFiles(
      [XFile(file.path, mimeType: 'image/png')],
      text: '${a.pair} AI chart analysis — ${AppConstants.appName}',
    );
  }

  /// Renders the full report, wraps it in a PDF and opens the share sheet.
  Future<void> sharePdf(BuildContext context, ChartAnalysis a) async {
    final png = await _render(context, _reportWidget(a), width: 560);
    final pdfBytes = await _pdfFromPng(png, title: '${a.pair} chart analysis');
    final file = await _write('${_slug(a)}_report.pdf', pdfBytes);
    await Share.shareXFiles(
      [XFile(file.path, mimeType: 'application/pdf')],
      text: '${a.pair} AI chart analysis — ${AppConstants.appName}',
    );
  }

  // ── Minimal PDF writer ────────────────────────────────────────────────────
  // One page the size of the rendered report, holding the image full-bleed.
  // Written by hand (PDF 1.4, Flate-compressed RGB) so the app needs no PDF /
  // image-processing package.

  Future<Uint8List> _pdfFromPng(Uint8List png, {required String title}) async {
    final codec = await ui.instantiateImageCodec(png);
    final frame = await codec.getNextFrame();
    final img = frame.image;
    final w = img.width, h = img.height;
    final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    img.dispose();
    final rgba = data!.buffer.asUint8List();
    final rgb = Uint8List(w * h * 3);
    for (var i = 0, j = 0; i < rgba.length; i += 4) {
      rgb[j++] = rgba[i];
      rgb[j++] = rgba[i + 1];
      rgb[j++] = rgba[i + 2];
    }
    final flate = Uint8List.fromList(ZLibCodec(level: 6).encode(rgb));

    const pageW = 595.0; // A4 width in points
    final pageH = pageW * h / w;
    final out = BytesBuilder();
    final offsets = <int>[];
    void put(String s) => out.add(latin1.encode(s));
    void obj(int n, String body) {
      offsets.add(out.length);
      put('$n 0 obj\n$body\nendobj\n');
    }

    final safeTitle =
        title.replaceAll(RegExp(r'[^A-Za-z0-9 ._/-]'), '').trim();
    put('%PDF-1.4\n');
    obj(1, '<< /Type /Catalog /Pages 2 0 R >>');
    obj(2, '<< /Type /Pages /Kids [3 0 R] /Count 1 >>');
    obj(
        3,
        '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 $pageW ${pageH.toStringAsFixed(2)}] '
        '/Resources << /XObject << /Im0 4 0 R >> >> /Contents 5 0 R >>');
    offsets.add(out.length);
    put('4 0 obj\n<< /Type /XObject /Subtype /Image /Width $w /Height $h '
        '/ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode '
        '/Length ${flate.length} >>\nstream\n');
    out.add(flate);
    put('\nendstream\nendobj\n');
    final content =
        'q $pageW 0 0 ${pageH.toStringAsFixed(2)} 0 0 cm /Im0 Do Q';
    obj(5, '<< /Length ${content.length} >>\nstream\n$content\nendstream');
    obj(6, '<< /Title ($safeTitle) /Producer (${AppConstants.appName.replaceAll(RegExp(r'[^A-Za-z0-9 ]'), '')}) >>');
    final xref = out.length;
    put('xref\n0 7\n0000000000 65535 f \n');
    for (final o in offsets) {
      put('${o.toString().padLeft(10, '0')} 00000 n \n');
    }
    put('trailer\n<< /Size 7 /Root 1 0 R /Info 6 0 R >>\nstartxref\n$xref\n%%EOF\n');
    return out.toBytes();
  }

  // ── Rendering helpers ─────────────────────────────────────────────────────

  Future<Uint8List> _render(BuildContext context, Widget child,
      {required double width}) {
    return _shot.captureFromLongWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: MediaQuery(
          data: const MediaQueryData(),
          child: Material(color: _bg, child: child),
        ),
      ),
      pixelRatio: 2.5,
      delay: const Duration(milliseconds: 50),
      constraints: BoxConstraints(maxWidth: width, minWidth: width),
    );
  }

  Future<File> _write(String name, List<int> bytes) async {
    final dir = await getTemporaryDirectory();
    final f = File('${dir.path}/$name');
    await f.writeAsBytes(bytes, flush: true);
    return f;
  }

  String _slug(ChartAnalysis a) {
    final base = a.pair.replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_');
    return 'analysis_${base.isEmpty ? 'chart' : base}_'
        '${DateTime.now().millisecondsSinceEpoch}';
  }

  /// Removes the markdown syntax the report text may contain.
  static String _plain(String md) {
    return md
        .replaceAll(RegExp(r'^#{1,6}\s*', multiLine: true), '')
        .replaceAll('**', '')
        .replaceAll('__', '')
        .replaceAll(RegExp(r'^\s*[-*]\s+', multiLine: true), '• ')
        .trim();
  }

  static Color _sentimentColor(ChartAnalysis a) =>
      a.isBullish ? _green : (a.isBearish ? _red : _gold);

  // ── Share card ────────────────────────────────────────────────────────────

  Widget _cardWidget(ChartAnalysis a) {
    final color = _sentimentColor(a);
    final summary = _plain(a.summary);
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: _card,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: color.withOpacity(0.5), width: 1.5),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(AppConstants.appName.toUpperCase(),
                style: const TextStyle(
                    color: _gold,
                    fontSize: 11,
                    letterSpacing: 1.2,
                    fontWeight: FontWeight.w800)),
            const SizedBox(height: 14),
            Text(
                a.timeframe.isEmpty ? a.pair : '${a.pair} · ${a.timeframe}',
                style: const TextStyle(
                    color: _text, fontSize: 26, fontWeight: FontWeight.w800)),
            const SizedBox(height: 10),
            Row(
              children: [
                _pill(a.sentiment, color),
                const SizedBox(width: 8),
                _pill('Volume ${a.volumeLabel}', _muted),
              ],
            ),
            const SizedBox(height: 16),
            _scoreBar('Sentiment score', a.sentimentScore, color),
            const SizedBox(height: 14),
            Text(
                summary.length > 280
                    ? '${summary.substring(0, 280)}…'
                    : summary,
                style: const TextStyle(
                    color: _text, fontSize: 13.5, height: 1.45)),
            const SizedBox(height: 16),
            const Text(
                'AI-generated analysis for education only. Not financial advice.',
                style: TextStyle(color: _muted, fontSize: 9.5)),
          ],
        ),
      ),
    );
  }

  Widget _pill(String text, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: color.withOpacity(0.15),
          borderRadius: BorderRadius.circular(100),
        ),
        child: Text(text,
            style: TextStyle(
                color: color, fontSize: 11.5, fontWeight: FontWeight.w700)),
      );

  Widget _scoreBar(String label, double value, Color color) {
    final v = value.clamp(0.0, 1.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label,
                style: const TextStyle(color: _muted, fontSize: 11)),
            Text('${(v * 100).round()}%',
                style: TextStyle(
                    color: color, fontSize: 11, fontWeight: FontWeight.w700)),
          ],
        ),
        const SizedBox(height: 5),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: v,
            minHeight: 6,
            backgroundColor: _bg,
            valueColor: AlwaysStoppedAnimation(color),
          ),
        ),
      ],
    );
  }

  // ── Full report ───────────────────────────────────────────────────────────

  Widget _section(String title, String body) {
    final text = _plain(body);
    if (text.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title.toUpperCase(),
              style: const TextStyle(
                  color: _gold,
                  fontSize: 11,
                  letterSpacing: 1,
                  fontWeight: FontWeight.w800)),
          const SizedBox(height: 6),
          Text(text,
              style:
                  const TextStyle(color: _text, fontSize: 13, height: 1.5)),
        ],
      ),
    );
  }

  Widget _reportWidget(ChartAnalysis a) {
    final color = _sentimentColor(a);
    final date = '${a.timestamp.day}/${a.timestamp.month}/${a.timestamp.year} '
        '${a.timestamp.hour.toString().padLeft(2, '0')}:'
        '${a.timestamp.minute.toString().padLeft(2, '0')}';
    return Padding(
      padding: const EdgeInsets.all(28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(AppConstants.appName.toUpperCase(),
              style: const TextStyle(
                  color: _gold,
                  fontSize: 12,
                  letterSpacing: 1.4,
                  fontWeight: FontWeight.w800)),
          const SizedBox(height: 4),
          Text(date, style: const TextStyle(color: _muted, fontSize: 11)),
          const SizedBox(height: 16),
          Text(a.timeframe.isEmpty ? a.pair : '${a.pair} · ${a.timeframe}',
              style: const TextStyle(
                  color: _text, fontSize: 28, fontWeight: FontWeight.w800)),
          const SizedBox(height: 10),
          Row(children: [
            _pill(a.sentiment, color),
            const SizedBox(width: 8),
            _pill(a.assetType, _muted),
            const SizedBox(width: 8),
            _pill('Volume ${a.volumeLabel}', _muted),
          ]),
          const SizedBox(height: 16),
          _scoreBar('Sentiment score', a.sentimentScore, color),
          _section('Summary', a.summary),
          _section('Key levels', a.keyLevels),
          _section('Trade scenario', a.tradeScenario),
          _section('Risk analysis', a.riskAnalysis),
          _section('Final notes', a.finalNotes),
          const SizedBox(height: 22),
          const Divider(color: _muted, height: 1),
          const SizedBox(height: 10),
          const Text(AppConstants.disclaimer,
              style: TextStyle(color: _muted, fontSize: 9.5, height: 1.4)),
        ],
      ),
    );
  }
}
