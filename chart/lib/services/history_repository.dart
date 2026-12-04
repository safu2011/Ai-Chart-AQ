import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/chart_analysis.dart';

/// Persists analysis history locally using SharedPreferences.
///
/// Chart images are copied into the app's own documents folder
/// (`analysis_images/`) so history thumbnails keep working after Android
/// clears the image picker's cache. Images are deleted together with their
/// history entry.
class HistoryRepository {
  static final HistoryRepository instance = HistoryRepository._();
  HistoryRepository._();

  static const String _key = 'chart_analysis_history_v2';
  static const String _imagesDir = 'analysis_images';
  static const int _maxItems = 100;

  Future<Directory> _imagesDirectory() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docs.path, _imagesDir));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// Copies [source] into app storage as `<analysisId><ext>` and returns the
  /// new path. Falls back to the original path if the copy fails.
  Future<String> persistImage(File source, String analysisId) async {
    try {
      final dir = await _imagesDirectory();
      final ext = p.extension(source.path).isNotEmpty
          ? p.extension(source.path)
          : '.png';
      final target = File(p.join(dir.path, '$analysisId$ext'));
      await source.copy(target.path);
      return target.path;
    } catch (e) {
      debugPrint('MyLog could not persist chart image: $e');
      return source.path;
    }
  }

  Future<void> _deleteImage(ChartAnalysis a) async {
    final path = a.chartImagePath;
    // Only delete files we own (never the user's gallery originals).
    if (path == null || !path.contains('${p.separator}$_imagesDir${p.separator}')) {
      return;
    }
    try {
      final f = File(path);
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  Future<List<ChartAnalysis>> loadAll() async {
    final prefs = await SharedPreferences.getInstance();
    final data = prefs.getStringList(_key) ?? [];
    return data
        .map((e) {
          try {
            return ChartAnalysis.decode(e);
          } catch (_) {
            return null;
          }
        })
        .whereType<ChartAnalysis>()
        .toList();
  }

  Future<void> add(ChartAnalysis analysis) async {
    final prefs = await SharedPreferences.getInstance();
    final existing = await loadAll();
    final updated = [analysis, ...existing];
    final trimmed = updated.take(_maxItems).toList();
    for (final dropped in updated.skip(_maxItems)) {
      await _deleteImage(dropped);
    }
    await prefs.setStringList(_key, trimmed.map((e) => e.encode()).toList());
  }

  Future<void> delete(String id) async {
    final prefs = await SharedPreferences.getInstance();
    final existing = await loadAll();
    for (final a in existing.where((e) => e.id == id)) {
      await _deleteImage(a);
    }
    final updated = existing.where((e) => e.id != id).toList();
    await prefs.setStringList(_key, updated.map((e) => e.encode()).toList());
  }

  Future<void> clearAll() async {
    final prefs = await SharedPreferences.getInstance();
    for (final a in await loadAll()) {
      await _deleteImage(a);
    }
    await prefs.remove(_key);
  }
}
