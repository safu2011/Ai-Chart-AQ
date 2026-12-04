import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/constants/app_constants.dart';
import '../../core/theme/app_theme.dart';
import '../../models/chart_analysis.dart';
import '../../services/analytics_service.dart';

/// In-app reporting for AI-generated output.
///
/// Google Play's AI-Generated Content policy requires apps that generate
/// content with AI to let users report or flag offensive / problematic output
/// without leaving the app's flow. Reports are emailed to the developer
/// support address (the public store contact) and the analysis id is stored
/// locally so the same result isn't reported twice.
class ReportAiResult {
  ReportAiResult._();

  static const _kReportedIds = 'reported_analysis_ids';

  static const List<String> _reasons = [
    'Offensive or inappropriate content',
    'Inaccurate or misleading analysis',
    'Looks like financial advice',
    'Not related to my chart',
    'Other',
  ];

  static Future<bool> isReported(String analysisId) async {
    final p = await SharedPreferences.getInstance();
    return (p.getStringList(_kReportedIds) ?? const []).contains(analysisId);
  }

  static Future<void> show(BuildContext context, ChartAnalysis result) async {
    String? selected;
    final commentCtrl = TextEditingController();
    AnalyticsService.instance.resultReportOpened();

    final submitted = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppTheme.cardColor(context),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl)),
      ),
      builder: (ctx) {
        final textPrimary = AppTheme.textPrimary(ctx);
        final textMuted = AppTheme.textMuted(ctx);
        return StatefulBuilder(
          builder: (ctx, setSheetState) => Padding(
            padding: EdgeInsets.only(
              left: Insets.md,
              right: Insets.md,
              top: Insets.md,
              bottom: MediaQuery.of(ctx).viewInsets.bottom + Insets.md,
            ),
            child: SafeArea(
              top: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Report this result',
                      style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: textPrimary)),
                  const SizedBox(height: 4),
                  Text(
                    'Tell us what is wrong with this AI-generated analysis. '
                    'Reports help us improve and remove problematic output.',
                    style: TextStyle(fontSize: 12, color: textMuted),
                  ),
                  const SizedBox(height: Insets.sm),
                  ..._reasons.map(
                    (r) => RadioListTile<String>(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      value: r,
                      groupValue: selected,
                      activeColor: AppTheme.gold(ctx),
                      title: Text(r,
                          style: TextStyle(fontSize: 13, color: textPrimary)),
                      onChanged: (v) => setSheetState(() => selected = v),
                    ),
                  ),
                  TextField(
                    controller: commentCtrl,
                    maxLines: 3,
                    maxLength: 500,
                    style: TextStyle(fontSize: 13, color: textPrimary),
                    decoration: InputDecoration(
                      hintText: 'Add details (optional)',
                      hintStyle: TextStyle(fontSize: 13, color: textMuted),
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: Insets.sm),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: selected == null
                          ? null
                          : () => Navigator.of(ctx).pop(true),
                      child: const Text('Send report'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );

    if (submitted != true || selected == null) return;

    await _markReported(result.id);
    AnalyticsService.instance.resultReported(selected!);

    final body = StringBuffer()
      ..writeln('Reason: $selected')
      ..writeln('Details: ${commentCtrl.text.trim()}')
      ..writeln()
      ..writeln('Analysis ID: ${result.id}')
      ..writeln('Generated: ${result.timestamp.toIso8601String()}')
      ..writeln('Pair: ${result.pair}  Sentiment: ${result.sentiment}')
      ..writeln()
      ..writeln('Summary shown to user:')
      ..writeln(result.summary);

    final uri = Uri(
      scheme: 'mailto',
      path: AppConstants.supportEmail,
      query: _encodeQuery({
        'subject': 'AI result report – ${AppConstants.appName}',
        'body': body.toString(),
      }),
    );

    bool opened = false;
    try {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}

    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text(opened
            ? 'Thanks — please send the prepared email to complete your report.'
            : 'Thanks — report saved. You can also email ${AppConstants.supportEmail}.'),
      ),
    );
  }

  static Future<void> _markReported(String id) async {
    final p = await SharedPreferences.getInstance();
    final ids = p.getStringList(_kReportedIds) ?? <String>[];
    if (!ids.contains(id)) {
      ids.add(id);
      await p.setStringList(
          _kReportedIds, ids.length > 200 ? ids.sublist(ids.length - 200) : ids);
    }
  }

  // Uri(queryParameters:) encodes spaces as '+', which many mail apps show
  // literally — encode with %20 instead.
  static String _encodeQuery(Map<String, String> params) => params.entries
      .map((e) =>
          '${Uri.encodeComponent(e.key)}=${Uri.encodeComponent(e.value)}')
      .join('&');
}
