import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import '../models/chart_analysis.dart';

/// Fetches candlestick data from the Binance REST API.
///
/// api.binance.com refuses requests from some regions (HTTP 451 / 403 —
/// notably the United States), which broke live charts, the pair list and
/// price alerts there. Requests now fall back through:
///   1. api.binance.com          (global)
///   2. data-api.binance.vision  (Binance's public market-data mirror)
///   3. api.binance.us           (Binance.US, for US users)
/// The first host that works is remembered for the rest of the session.
class BinanceService {
  static final BinanceService instance = BinanceService._();
  BinanceService._();

  static const List<String> _hosts = [
    'https://api.binance.com',
    'https://data-api.binance.vision',
    'https://api.binance.us',
  ];
  int _hostIndex = 0;

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 30),
    ),
  );

  bool _shouldTryNextHost(DioException e) {
    final status = e.response?.statusCode;
    if (status == 451 || status == 403) return true; // geo-blocked
    return e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout;
  }

  /// GET [path] on the current host, falling back to the next host when the
  /// current one is geo-blocked or unreachable.
  Future<Response<dynamic>> _get(String path,
      {Map<String, dynamic>? queryParameters}) async {
    DioException? lastError;
    for (var attempt = 0; attempt < _hosts.length; attempt++) {
      final i = (_hostIndex + attempt) % _hosts.length;
      try {
        final res = await _dio.get('${_hosts[i]}$path',
            queryParameters: queryParameters);
        _hostIndex = i; // remember the working host
        return res;
      } on DioException catch (e) {
        lastError = e;
        if (!_shouldTryNextHost(e)) rethrow;
      }
    }
    throw lastError!;
  }

  /// Fetch OHLCV candles for [symbol] at [interval]
  /// [limit] max 1000
  Future<List<CandleData>> getKlines({
    required String symbol,
    required String interval,
    int limit = 200,
  }) async {
    final response = await _get(
      '/api/v3/klines',
      queryParameters: {
        'symbol': symbol.toUpperCase(),
        'interval': interval,
        'limit': limit,
      },
    );

    if (response.statusCode == 200) {
      final raw = response.data as List<dynamic>;
      return raw
          .map((e) => CandleData.fromBinance(e as List<dynamic>))
          .toList();
    } else {
      throw DioException(
        requestOptions: response.requestOptions,
        message: 'Binance error: ${response.statusCode}',
      );
    }
  }

  /// Fetch 24h price ticker info
  Future<Map<String, dynamic>> getTicker(String symbol) async {
    final response = await _get(
      '/api/v3/ticker/24hr',
      queryParameters: {'symbol': symbol.toUpperCase()},
    );
    return response.data as Map<String, dynamic>;
  }

  /// Search all USDT pairs (for the search box)
  Future<List<String>> getAllUsdtPairs() async {
    final response = await _get('/api/v3/exchangeInfo');
    if (response.statusCode == 200) {
      final data = response.data as Map<String, dynamic>;
      final symbols = (data['symbols'] as List<dynamic>)
          .where((s) =>
              (s['quoteAsset'] as String) == 'USDT' &&
              (s['status'] as String) == 'TRADING')
          .map((s) => s['symbol'] as String)
          .toList()
        ..sort();
      return symbols;
    }
    return [];
  }
}
