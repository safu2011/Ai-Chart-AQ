import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// First-run "try a sample chart" offer.
///
/// The user is asked whether they want to spend one of their free analyses
/// on a bundled sample chart (a real AI analysis, so they see the full
/// result). The offer is shown once: accepting, dismissing, or running their
/// own first analysis all mark it as done.
class SampleChartService {
  SampleChartService._();

  static const String assetPath = 'assets/sample/sample_chart.png';
  static const String _kDone = 'sample_chart_done';

  static Future<bool> isDone() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_kDone) ?? false;
  }

  static Future<void> markDone() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kDone, true);
  }

  /// Copies the bundled sample chart into the temp folder so it can be
  /// handled like any other picked image file.
  static Future<File> materialize() async {
    final data = await rootBundle.load(assetPath);
    final dir = await getTemporaryDirectory();
    final file = File(p.join(dir.path, 'sample_chart.png'));
    await file.writeAsBytes(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      flush: true,
    );
    return file;
  }
}
