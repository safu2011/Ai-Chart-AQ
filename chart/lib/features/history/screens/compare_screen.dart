import 'package:flutter/material.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/theme/app_theme.dart';
import '../../../models/chart_analysis.dart';
import '../../../widgets/shared_widgets.dart';
import '../../../services/analytics_service.dart';

/// Side-by-side view of two saved analyses (e.g. the same pair on different
/// days, or two different pairs). Purely local, no API call.
class CompareScreen extends StatelessWidget {
  final ChartAnalysis a;
  final ChartAnalysis b;
  const CompareScreen({super.key, required this.a, required this.b});

  String _date(DateTime d) =>
      '${d.day}/${d.month} ${d.hour.toString().padLeft(2, '0')}:'
      '${d.minute.toString().padLeft(2, '0')}';

  /// One-line takeaway comparing the two analyses.
  String _verdict() {
    if (a.sentiment == b.sentiment) {
      return 'Both analyses are ${a.sentiment.toLowerCase()}.';
    }
    final diff = (a.sentimentScore - b.sentimentScore).abs();
    final stronger = a.sentimentScore >= b.sentimentScore ? a : b;
    return 'Sentiment differs (${a.sentiment} vs ${b.sentiment}); '
        '${stronger.pair} has the higher sentiment score '
        '(difference ${(diff * 100).toStringAsFixed(0)} pts).';
  }

  @override
  Widget build(BuildContext context) {
    AnalyticsService.instance.logScreen('compare_analyses', context);
    final gold = AppTheme.gold(context);

    Widget cell(String text, {bool bold = false}) => Expanded(
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Text(text,
                style: TextStyle(
                    fontSize: 12,
                    height: 1.4,
                    fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
                    color: AppColors.textPrimary)),
          ),
        );

    Widget row(String label, String left, String right, {bool bold = false}) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(label.toUpperCase(),
                style: TextStyle(
                    fontSize: 10,
                    letterSpacing: 0.6,
                    fontWeight: FontWeight.w700,
                    color: gold)),
          ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              cell(left, bold: bold),
              Container(width: 1, color: AppColors.border, height: 40),
              cell(right, bold: bold),
            ],
          ),
          const Divider(height: 1, color: AppColors.border),
        ],
      );
    }

    String pct(double v) => '${(v * 100).toStringAsFixed(0)}%';

    return Scaffold(
      backgroundColor: AppTheme.bgColor(context),
      appBar: AppTopBar(title: 'Compare'),
      body: ListView(
        padding: const EdgeInsets.all(Insets.md),
        children: [
          Container(
            padding: const EdgeInsets.all(Insets.md),
            decoration: BoxDecoration(
              color: gold.withOpacity(0.08),
              borderRadius: BorderRadius.circular(Radii.lg),
              border: Border.all(color: gold.withOpacity(0.3)),
            ),
            child: Text(_verdict(),
                style: const TextStyle(
                    fontSize: 13, color: AppColors.textPrimary, height: 1.4)),
          ),
          row('Pair', a.pair, b.pair, bold: true),
          row('Date', _date(a.timestamp), _date(b.timestamp)),
          row('Sentiment', a.sentiment, b.sentiment, bold: true),
          row('Sentiment score', pct(a.sentimentScore), pct(b.sentimentScore)),
          row('Volume', '${a.volumeLabel} (${pct(a.volumeScore)})',
              '${b.volumeLabel} (${pct(b.volumeScore)})'),
          row('Summary', a.summary, b.summary),
          row('Key levels', a.keyLevels, b.keyLevels),
          row('Risk', a.riskAnalysis, b.riskAnalysis),
          const SizedBox(height: Insets.md),
          const Text(AppConstants.disclaimer,
              style: TextStyle(fontSize: 10, color: AppColors.textMuted)),
        ],
      ),
    );
  }
}
