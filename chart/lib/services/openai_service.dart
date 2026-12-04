import 'package:flutter/foundation.dart';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';

import '../core/constants/app_constants.dart';
import '../models/chart_analysis.dart';
import 'remote_config_service.dart';

/// Handles all communication with the OpenAI Vision API.
///
/// The API key (chabbi) is resolved at call-time via [RemoteConfigService],
/// which returns the Remote Config cached value or falls back to the
/// compile-time constant [AppConstants.chabbi] when offline.
class OpenAiService {
  static final OpenAiService instance = OpenAiService._();
  OpenAiService._();

  late final Dio _dio = Dio(
    BaseOptions(
      baseUrl: AppConstants.openAiBaseUrl,
      connectTimeout: const Duration(seconds: 30),
      receiveTimeout: const Duration(seconds: 90),
    ),
  );

  /// Infer MIME type from file extension (avoids the mime package).
  static String _mimeFromPath(String path) {
    final ext = path.toLowerCase().split('.').last;
    switch (ext) {
      case 'jpg':
      case 'jpeg':
        return 'image/jpeg';
      case 'png':
        return 'image/png';
      case 'gif':
        return 'image/gif';
      case 'webp':
        return 'image/webp';
      default:
        return 'image/png';
    }
  }

  /// The structured prompt — instructs GPT-4o-mini to return strict JSON only.
  static const String _analysisPrompt = '''
You are an expert financial chart analyst specialising in technical analysis.
Analyse the provided chart image and return ONLY a JSON object — no markdown fences, no preamble, no extra text.

JSON structure (all fields required):
{
  "asset_type": "<Crypto | Forex | Stocks | Unknown>",
  "pair": "<detected trading pair or 'Unknown'>",
  "sentiment": "<Bullish | Bearish | Neutral>",
  "sentiment_score": <0.0 to 1.0>,
  "volume_score": <0.0 to 1.0>,
  "volume_label": "<Low | Medium | High>",
  "summary": "<2–3 sentence overall market summary>",
  "key_levels": "<markdown bullet list of support and resistance levels>",
  "trade_scenario": "<markdown describing bullish and bearish trade setups>",
  "risk_analysis": "<markdown risk assessment including risk level: Low/Medium/High>",
  "final_notes": "<markdown closing technical observations>",
  "raw_markdown": "<complete analysis in markdown with these exact section headings:\\n## Overall Summary\\n## Market Sentiment\\n## Key Levels\\n## Trade Scenario\\n## Risk Analysis\\n## Final Notes>"
}

Analyse these aspects if visible on the chart:
- Trend direction (uptrend / downtrend / sideways)
- Market structure (higher highs/lows, consolidation, range)
- Key support and resistance levels (price values if readable)
- Breakout and breakdown possibilities
- Candlestick patterns (doji, hammer, engulfing, shooting star, etc.)
- Chart patterns (H&S, double top/bottom, wedge, triangle, flag, pennant, etc.)
- RSI observations (overbought/oversold) if indicator is visible
- MACD observations (crossovers, divergence) if indicator is visible
- EMA/SMA overlay observations if visible
- Volume and momentum analysis
- Bullish vs bearish probability estimate
- Overall risk level

If the image is not a financial chart, set sentiment to "Neutral", sentiment_score to 0.5, and explain in summary that a valid chart image is required.
''';

  /// Analyse a chart [imageFile] using GPT-4o Vision.
  ///
  /// The API key is resolved at call-time: Remote Config cache takes priority,
  /// falling back to the compile-time [AppConstants.chabbi] when offline.
  Future<ChartAnalysis> analyzeChart(File imageFile) async {
    final apiKey = await RemoteConfigService.instance.getChabbi(AppConstants.chabbi);
    if (apiKey.isEmpty || apiKey == 'YOUR_API_KEY_HERE') {
      // Internal configuration problem — never shown verbatim to users.
      throw const AnalysisServiceUnavailable();
    }

    final mimeType = _mimeFromPath(imageFile.path);
    final bytes = await imageFile.readAsBytes();
    // Base64-encoding a multi-MB screenshot on the UI isolate caused jank and
    // contributed to ANRs — do it on a background isolate.
    final base64Image = await compute(base64Encode, bytes);
    final dataUrl = 'data:$mimeType;base64,$base64Image';

    final response = await _dio.post(
      '/chat/completions',
      options: Options(
        headers: {
          'Authorization': 'Bearer $apiKey',
          'Content-Type': 'application/json',
        },
      ),
      data: {
        'model': AppConstants.openAiModel,
        'max_tokens': 2000,
        // Forces a syntactically valid JSON object so a paid API call is
        // never wasted on an unparseable reply.
        'response_format': {'type': 'json_object'},
        'messages': [
          {
            'role': 'user',
            'content': [
              {'type': 'text', 'text': _analysisPrompt},
              {
                'type': 'image_url',
                'image_url': {'url': dataUrl, 'detail': 'high'},
              },
            ],
          },
        ],
      },
    );

    debugPrint("MyLog OpenAI status = ${response.statusCode}");
    if (response.statusCode == 200) {
      final data = response.data as Map<String, dynamic>;

      // ── Token usage + cost of this API hit (logged before parsing so a
      // billed request is recorded even if the JSON parse below fails). ──
      _logUsageAndCost(data);

      String answer =
          (data['choices'] as List).first['message']['content'] as String;

      // Strip markdown code fences if the model adds them despite instructions.
      answer = answer.trim();
      if (answer.startsWith('```')) {
        answer = answer
            .replaceAll(RegExp(r'^```json\s*', multiLine: true), '')
            .replaceAll(RegExp(r'^```\s*', multiLine: true), '')
            .replaceAll('```', '')
            .trim();
      }

      final Map<String, dynamic> parsed =
          jsonDecode(answer) as Map<String, dynamic>;
      return ChartAnalysis.fromAiJson(parsed);
    } else {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: 'OpenAI API error: ${response.statusCode}',
      );
    }
  }

  /// Prints token usage and the USD cost of one OpenAI call.
  /// Cost = uncached input + cached input + output, each at its per-1M rate.
  static void _logUsageAndCost(Map<String, dynamic> data) {
    final usage = data['usage'];
    if (usage is! Map) {
      debugPrint('MyLog Token usage unavailable: no "usage" field in OpenAI response');
      return;
    }
    final int promptTokens = (usage['prompt_tokens'] as num?)?.toInt() ?? 0;
    final int completionTokens =
        (usage['completion_tokens'] as num?)?.toInt() ?? 0;
    final int totalTokens =
        (usage['total_tokens'] as num?)?.toInt() ?? (promptTokens + completionTokens);
    final details = usage['prompt_tokens_details'];
    final int cachedTokens =
        details is Map ? ((details['cached_tokens'] as num?)?.toInt() ?? 0) : 0;
    final int uncachedPrompt = promptTokens - cachedTokens;

    final double inputCost =
        uncachedPrompt / 1e6 * AppConstants.openAiInputPricePer1M;
    final double cachedCost =
        cachedTokens / 1e6 * AppConstants.openAiCachedInputPricePer1M;
    final double outputCost =
        completionTokens / 1e6 * AppConstants.openAiOutputPricePer1M;
    final double totalCost = inputCost + cachedCost + outputCost;

    debugPrint('MyLog Chart analysis token usage [${AppConstants.openAiModel}] -> '
        'input(prompt+image)=$promptTokens (cached=$cachedTokens), '
        'output=$completionTokens, total=$totalTokens');
    debugPrint('MyLog Chart analysis API hit cost -> '
        'input=\$${inputCost.toStringAsFixed(6)} + '
        'cached=\$${cachedCost.toStringAsFixed(6)} + '
        'output=\$${outputCost.toStringAsFixed(6)} = '
        'TOTAL \$${totalCost.toStringAsFixed(6)} USD');
  }

  /// Convert any caught error into a user-friendly message.
  static String friendlyError(Object error) {
    if (error is DioException) {
      if (error.type == DioExceptionType.connectionTimeout ||
          error.type == DioExceptionType.receiveTimeout) {
        return 'Request timed out. Please check your internet connection and try again.';
      }
      final status = error.response?.statusCode;

      if (status == 401 || status == 403) {
        return 'The analysis service is temporarily unavailable. '
            'Please try again later. You have not been charged.';
      }
      if (status == 429) {
        return 'Rate limit exceeded. Please wait a moment and try again.';
      }
      if (status != null && status >= 500) {
        return 'The analysis service is busy. Please try again in a moment. '
            'You have not been charged.';
      }
      if (status == 413) {
        return 'Image is too large. Please use a smaller or compressed image.';
      }
      return 'Something went wrong while analysing your chart. '
          'Please try again. You have not been charged.';
    }
    if (error is SocketException) {
      return 'No internet connection. Please check your network.';
    }
    if (error is AnalysisServiceUnavailable) {
      return 'The analysis service is temporarily unavailable. '
          'Please try again later. You have not been charged.';
    }
    if (error is FormatException) {
      return 'We could not read the analysis result. Please try again. '
          'You have not been charged.';
    }
    return 'An unexpected error occurred. Please try again.';
  }
}

/// Thrown when the analysis backend is not configured / not reachable for a
/// reason the user cannot fix (e.g. missing or revoked API key).
class AnalysisServiceUnavailable implements Exception {
  const AnalysisServiceUnavailable();
  @override
  String toString() => 'AnalysisServiceUnavailable';
}
