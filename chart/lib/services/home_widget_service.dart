import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:home_widget/home_widget.dart';

import '../models/chart_analysis.dart';

/// Pushes the latest analysis, credits and streak to the Android home-screen
/// widget (see android/.../ChartWidgetProvider.kt). Safe to call anywhere:
/// every failure is swallowed so it can never break the app.
class HomeWidgetService {
  HomeWidgetService._();
  static final HomeWidgetService instance = HomeWidgetService._();

  static const String _androidProvider = 'ChartWidgetProvider';

  String? _title;
  String? _sentiment;
  int? _credits;
  int? _streak;

  /// Call after an analysis succeeds.
  Future<void> onAnalysis(ChartAnalysis a) async {
    if (a.isInvalidImage) return;
    _title = a.timeframe.isEmpty ? a.pair : '${a.pair} · ${a.timeframe}';
    _sentiment = '${a.sentiment} · ${(a.sentimentScore * 100).round()}%';
    await _push();
  }

  /// Call when credits or the streak change (Home opens, after analysis).
  Future<void> onStats({int? credits, int? streak}) async {
    if (credits != null) _credits = credits;
    if (streak != null) _streak = streak;
    await _push();
  }

  Future<void> _push() async {
    if (!Platform.isAndroid) return;
    try {
      if (_title != null) {
        await HomeWidget.saveWidgetData<String>('widget_title', _title!);
      }
      if (_sentiment != null) {
        await HomeWidget.saveWidgetData<String>(
            'widget_sentiment', _sentiment!);
      }
      final parts = <String>[
        if (_credits != null) '${_credits!} credits left',
        if (_streak != null && _streak! >= 2) '$_streak-day streak',
      ];
      await HomeWidget.saveWidgetData<String>(
          'widget_footer', parts.join('  ·  '));
      await HomeWidget.updateWidget(androidName: _androidProvider);
    } catch (e) {
      debugPrint('MyLog home widget update failed: $e');
    }
  }
}
