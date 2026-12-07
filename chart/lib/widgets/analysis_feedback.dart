import 'package:flutter/material.dart';

import '../core/constants/app_constants.dart';
import '../core/theme/app_theme.dart';
import '../services/analytics_service.dart';

/// "Was this analysis helpful?" thumbs up/down row. Logs one analytics event
/// per result so output quality can be tracked in GA4.
class AnalysisFeedback extends StatefulWidget {
  const AnalysisFeedback({super.key, required this.assetType});
  final String assetType;

  @override
  State<AnalysisFeedback> createState() => _AnalysisFeedbackState();
}

class _AnalysisFeedbackState extends State<AnalysisFeedback> {
  bool? _helpful;

  void _vote(bool helpful) {
    if (_helpful != null) return;
    setState(() => _helpful = helpful);
    AnalyticsService.instance.analysisFeedback(
        helpful: helpful, assetType: widget.assetType);
  }

  @override
  Widget build(BuildContext context) {
    final gold = AppTheme.gold(context);
    if (_helpful != null) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: Insets.sm),
        child: Center(
          child: Text('Thanks for your feedback!',
              style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
        ),
      );
    }
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        const Text('Was this analysis helpful?',
            style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
        IconButton(
          tooltip: 'Helpful',
          icon: Icon(Icons.thumb_up_alt_outlined, color: gold, size: 20),
          onPressed: () => _vote(true),
        ),
        IconButton(
          tooltip: 'Not helpful',
          icon: Icon(Icons.thumb_down_alt_outlined, color: gold, size: 20),
          onPressed: () => _vote(false),
        ),
      ],
    );
  }
}
