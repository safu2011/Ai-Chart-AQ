import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// One daily reference rate.
class RatePoint {
  final DateTime date;
  final double rate;
  const RatePoint(this.date, this.rate);
}

/// Daily forex reference rates from Frankfurter (api.frankfurter.dev).
///
/// Free, no API key, free for commercial use per Frankfurter's FAQ, no
/// quotas (only abuse rate-limiting) and no SLA, so responses are cached
/// locally and used as an offline fallback.
///
/// These are central-bank reference rates published once or a few times a
/// day, NOT live trading prices, and there are no candles (one value per
/// day). Do not present them as tradable quotes.
class ForexRatesService {
  ForexRatesService._();
  static final ForexRatesService instance = ForexRatesService._();

  static const String _base = 'https://api.frankfurter.dev/v2';

  /// Currencies offered in the pair pickers (all supported by Frankfurter).
  static const List<String> currencies = [
    'EUR', 'USD', 'GBP', 'JPY', 'CHF', 'AUD', 'CAD', 'NZD', 'CNY', 'INR',
    'PKR', 'TRY', 'SEK', 'NOK', 'MXN', 'BRL', 'ZAR', 'SGD', 'HKD', 'KRW',
  ];

  final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 12),
    receiveTimeout: const Duration(seconds: 20),
  ));

  /// Daily closing rates for [base]/[quote] over the last [days] days,
  /// oldest first. Longer ranges are downsampled to weekly points.
  ///
  /// Set [fromCache] on the result when the network failed and saved data
  /// was returned instead. Throws when there is neither network nor cache.
  Future<ForexSeries> getSeries(String base, String quote, int days) async {
    final key = 'forex_cache_${base}_${quote}_$days';
    final now = DateTime.now().toUtc();
    final from = now.subtract(Duration(days: days));
    String d(DateTime t) =>
        '${t.year}-${t.month.toString().padLeft(2, '0')}-'
        '${t.day.toString().padLeft(2, '0')}';

    final params = <String, dynamic>{
      'base': base,
      'quotes': quote,
      'from': d(from),
      'to': d(now),
      if (days > 400) 'group': 'week',
    };

    try {
      final res = await _dio.get('$_base/rates', queryParameters: params);
      final points = _parse(res.data);
      if (points.isEmpty) throw StateError('No rates returned');
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        key,
        jsonEncode([
          for (final p in points) [p.date.millisecondsSinceEpoch, p.rate]
        ]),
      );
      return ForexSeries(points, fromCache: false);
    } catch (_) {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(key);
      if (raw != null) {
        final list = (jsonDecode(raw) as List).map((e) {
          final r = e as List;
          return RatePoint(
            DateTime.fromMillisecondsSinceEpoch(r[0] as int, isUtc: true),
            (r[1] as num).toDouble(),
          );
        }).toList();
        if (list.isNotEmpty) return ForexSeries(list, fromCache: true);
      }
      rethrow;
    }
  }

  List<RatePoint> _parse(dynamic data) {
    final list = data is String ? jsonDecode(data) : data;
    final out = <RatePoint>[];
    for (final e in (list as List)) {
      final m = e as Map<String, dynamic>;
      final rate = (m['rate'] as num?)?.toDouble();
      final date = DateTime.tryParse(m['date'] as String? ?? '');
      if (rate != null && date != null) out.add(RatePoint(date, rate));
    }
    out.sort((a, b) => a.date.compareTo(b.date));
    return out;
  }
}

class ForexSeries {
  final List<RatePoint> points;
  final bool fromCache;
  const ForexSeries(this.points, {required this.fromCache});
}
