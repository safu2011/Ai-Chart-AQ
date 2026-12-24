import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart' show DioException;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:provider/provider.dart';
import 'package:purchases_flutter/purchases_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/constants/app_constants.dart';
import '../main.dart';
import '../models/chart_analysis.dart';
import '../models/price_alert.dart';
import '../providers/ads_provider.dart';
import '../services/alerts_background.dart';
import '../services/alerts_service.dart';
import '../services/analytics_service.dart';
import '../services/binance_service.dart';
import '../services/credits_service.dart';
import '../services/history_repository.dart';
import '../services/home_widget_service.dart';
import '../services/openai_service.dart';
import '../services/perf_service.dart';
import '../services/retention_service.dart';
import '../services/subscription_service.dart';

// ─── Theme Provider ───────────────────────────────────────────────────────────

class ThemeProvider extends ChangeNotifier {
  static const _kDarkModeKey = 'dark_mode';

  static ThemeProvider getProvider() {
    return Provider.of<ThemeProvider>(
      navigatorKey.currentContext!,
      listen: false,
    );
  }

  bool _isDark = true;
  bool get isDark => _isDark;

  ThemeProvider() {
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getBool(_kDarkModeKey);
    if (saved != null && saved != _isDark) {
      _isDark = saved;
      notifyListeners();
    }
  }

  Future<void> toggle() async {
    _isDark = !_isDark;
    AnalyticsService.instance.themeChanged(_isDark);
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kDarkModeKey, _isDark);
  }

  Future<void> setDark(bool isDark) async {
    if (_isDark == isDark) return;
    _isDark = isDark;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kDarkModeKey, _isDark);
  }
}

// ─── Analysis State ───────────────────────────────────────────────────────────

sealed class AnalysisState {
  const AnalysisState();
}

class AnalysisIdle extends AnalysisState {
  const AnalysisIdle();
}

class AnalysisLoading extends AnalysisState {
  const AnalysisLoading();
}

class AnalysisSuccess extends AnalysisState {
  final ChartAnalysis result;
  const AnalysisSuccess(this.result);
}

class AnalysisError extends AnalysisState {
  final String message;
  const AnalysisError(this.message);
}

/// No free slot / subscription credits were available when analysis was
/// attempted. Kept distinct from [AnalysisError] so the UI can route
/// straight to the paywall — there's nothing to "Try Again" with, since the
/// API was never even called.
class AnalysisNoCredits extends AnalysisState {
  const AnalysisNoCredits();
}

class AnalysisProvider extends ChangeNotifier {
  AnalysisState _state = const AnalysisIdle();
  AnalysisState get state => _state;

  VoidCallback? onAnalysisComplete;

  /// Runs the chart analysis and only consumes a credit once the API call
  /// has actually succeeded. On any failure (network error, timeout, API
  /// error, parse error) no credit is deducted, since [consumeFn] is only
  /// invoked after [OpenAiService.analyzeChart] returns successfully.
  ///
  /// [consumeFn] should be `SubscriptionProvider.consumeCredit`, supplied by
  /// the caller so this provider doesn't need a direct dependency on it.
  /// Sets [AnalysisNoCredits] (never calling the API) if there are no
  /// credits available.
  Future<void> analyze(
    File imageFile, {
    required Future<bool> Function() canAnalyzeFn,
    required Future<CreditConsumeResult> Function() consumeFn,
    List<File> extraImages = const [],
    int creditsAvailable = 1 << 30,
  }) async {
    // Multi-timeframe analysis: 1 credit per image.
    final cost = 1 + extraImages.length;
    _state = const AnalysisLoading();
    notifyListeners();
    final analytics = AnalyticsService.instance;
    final source = analytics.currentImageSource;
    final sw = Stopwatch()..start();

    // Gate up front so we never hit the network with no credits to pay for it.
    final canAnalyze = await canAnalyzeFn() && creditsAvailable >= cost;
    if (!canAnalyze) {
      analytics.analysisNoCredits(isPro: AdsProvider.isUserPro);
      analytics.outOfCredits('analysis');
      _state = const AnalysisNoCredits();
      notifyListeners();
      return;
    }
    analytics.analysisStarted(source);

    try {
      // Credit is NOT deducted yet — only a successful API response below
      // triggers consumption. Any exception here leaves credits untouched.
      final result = await PerfService.instance.trace(
        'analysis_call',
        () => OpenAiService.instance
            .analyzeChart(imageFile, extraImages: extraImages),
        attributes: {'images': '${1 + extraImages.length}'},
      );

      // API call succeeded — now, and only now, charge the credit(s).
      final consumeResult = await consumeFn();
      for (var i = 1; i < cost; i++) {
        await consumeFn();
      }
      if (consumeResult == CreditConsumeResult.noCredits) {
        analytics.analysisFailed(
            reason: 'no_credits_race', durationMs: sw.elapsedMilliseconds);
        // Extremely unlikely race (credits ran out between the gate check
        // and now — e.g. the user fired off two analyses back-to-back and
        // both passed canAnalyzeFn() before either consumed). Don't show a
        // result the user didn't pay for; fail safe with a clear message
        // instead of handing out a free analysis.
        _state = const AnalysisError(
          'You have no credits remaining. Please purchase a plan to continue.',
        );
        notifyListeners();
        return;
      }

      // Copy into app storage so the history thumbnail survives cache
      // clean-ups of the picker's temporary file.
      result.chartImagePath =
          await HistoryRepository.instance.persistImage(imageFile, result.id);
      await HistoryRepository.instance.add(result);
      onAnalysisComplete?.call();
      if (!result.isInvalidImage) {
        RetentionService.instance.onAnalysisSuccess();
        HomeWidgetService.instance.onAnalysis(result);
      }
      analytics.analysisSuccess(
        assetType: result.assetType,
        sentiment: result.sentiment,
        creditSource: consumeResult.name,
        durationMs: sw.elapsedMilliseconds,
        invalidImage: result.isInvalidImage,
      );
      _state = AnalysisSuccess(result);
    } catch (e) {
      debugPrint("Error = ${e}");
      analytics.analysisFailed(
          reason: _failureReason(e), durationMs: sw.elapsedMilliseconds);
      // No consumeFn() call on this path — failed analyses are free.
      _state = AnalysisError(OpenAiService.friendlyError(e));
    }
    notifyListeners();
  }

  static String _failureReason(Object e) {
    if (e is DioException) {
      final code = e.response?.statusCode;
      if (code != null) return 'http_$code';
      return 'network_${e.type.name}';
    }
    if (e is FormatException) return 'parse_error';
    if (e is AnalysisServiceUnavailable) return 'service_unavailable';
    if (e is SocketException) return 'offline';
    return e.runtimeType.toString();
  }

  void reset() {
    _state = const AnalysisIdle();
    notifyListeners();
  }
}

// ─── History Provider ─────────────────────────────────────────────────────────

enum LoadState { idle, loading, loaded, error }

class HistoryProvider extends ChangeNotifier {
  LoadState _loadState = LoadState.idle;
  List<ChartAnalysis> _items = [];
  String _error = '';

  LoadState get loadState => _loadState;
  List<ChartAnalysis> get items => _items;
  String get error => _error;

  Future<void> load() async {
    _loadState = LoadState.loading;
    notifyListeners();
    try {
      _items = await HistoryRepository.instance.loadAll();
      _loadState = LoadState.loaded;
    } catch (e) {
      _error = e.toString();
      _loadState = LoadState.error;
    }
    notifyListeners();
  }

  Future<void> clearAll() async {
    AnalyticsService.instance.historyCleared();
    await HistoryRepository.instance.clearAll();
    await load();
  }

  Future<void> delete(String id) async {
    AnalyticsService.instance.historyItemDelete();
    await HistoryRepository.instance.delete(id);
    _items = _items.where((a) => a.id != id).toList();
    notifyListeners();
  }
}

// ─── Live Chart Provider ──────────────────────────────────────────────────────

class LiveChartProvider extends ChangeNotifier {
  static const _kFavoritesKey = 'favorite_pairs';

  String _selectedPair = 'BTCUSDT';
  String _selectedInterval = '1h';
  List<String> _favoritePairs = [];
  List<String> _recentPairs = [];

  List<String> _allPairs = AppConstants.cryptoPairs;
  bool _pairsLoading = false;
  bool _pairsLoaded = false;

  LoadState _candleState = LoadState.idle;
  List<CandleData> _candles = [];
  String _candleError = '';

  LoadState _tickerState = LoadState.idle;
  Map<String, dynamic> _ticker = {};
  String _tickerError = '';

  String get selectedPair => _selectedPair;
  String get selectedInterval => _selectedInterval;
  List<String> get favoritePairs => _favoritePairs;
  List<String> get recentPairs => _recentPairs;
  List<String> get allPairs => _allPairs;
  bool get pairsLoading => _pairsLoading;

  LoadState get candleState => _candleState;
  List<CandleData> get candles => _candles;

  /// True when [candles] came from the offline cache (network failed).
  bool get candlesFromCache => _candlesFromCache;
  bool _candlesFromCache = false;
  String get candleError => _candleError;

  LoadState get tickerState => _tickerState;
  Map<String, dynamic> get ticker => _ticker;
  String get tickerError => _tickerError;

  LiveChartProvider() {
    _loadFavorites();
    _fetchAllPairs();
  }

  Future<void> _loadFavorites() async {
    final prefs = await SharedPreferences.getInstance();
    _favoritePairs = prefs.getStringList(_kFavoritesKey) ?? [];
    notifyListeners();
  }

  Future<void> _fetchAllPairs() async {
    if (_pairsLoading || _pairsLoaded) return;
    _pairsLoading = true;
    notifyListeners();
    try {
      final pairs = await BinanceService.instance.getAllUsdtPairs();
      if (pairs.isNotEmpty) {
        _allPairs = pairs;
        _pairsLoaded = true;
      }
    } catch (_) {
    } finally {
      _pairsLoading = false;
      notifyListeners();
    }
  }

  Future<void> refreshAllPairs() async {
    _pairsLoaded = false;
    await _fetchAllPairs();
  }

  void selectPair(String pair) {
    AnalyticsService.instance.pairSelected(pair);
    _selectedPair = pair;
    _addRecent(pair);
    notifyListeners();
    fetchData();
  }

  void selectInterval(String interval) {
    AnalyticsService.instance.timeframeSelected(interval);
    _selectedInterval = interval;
    notifyListeners();
    fetchData();
  }

  void _addRecent(String pair) {
    _recentPairs =
        [pair, ..._recentPairs.where((p) => p != pair)].take(10).toList();
  }

  Future<void> toggleFavorite(String pair) async {
    AnalyticsService.instance
        .favoriteToggled(pair, !_favoritePairs.contains(pair));
    if (_favoritePairs.contains(pair)) {
      _favoritePairs = _favoritePairs.where((p) => p != pair).toList();
    } else {
      _favoritePairs = [..._favoritePairs, pair];
    }
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kFavoritesKey, _favoritePairs);
  }

  bool isFavorite(String pair) => _favoritePairs.contains(pair);

  Future<void> fetchData() async {
    await Future.wait([_fetchCandles(), _fetchTicker()]);
  }

  bool _refreshing = false;

  /// Periodic update of the open chart: no loading state, and a failed request
  /// keeps the data already on screen. Skipped while a normal load is running.
  Future<void> refreshSilently() async {
    if (_refreshing ||
        _candleState == LoadState.loading ||
        _tickerState == LoadState.loading) {
      return;
    }
    _refreshing = true;
    final pair = _selectedPair;
    final interval = _selectedInterval;
    try {
      final results = await Future.wait<Object>([
        BinanceService.instance
            .getKlines(symbol: pair, interval: interval, limit: 200),
        BinanceService.instance.getTicker(pair),
      ]);
      // The user switched pair / timeframe while this was in flight.
      if (pair != _selectedPair || interval != _selectedInterval) return;

      final candles = results[0] as List<CandleData>;
      if (candles.isEmpty) return;
      final newCandle = _candles.isEmpty ||
          _candlesFromCache ||
          _candles.last.time != candles.last.time;
      _candles = candles;
      _candlesFromCache = false;
      _candleState = LoadState.loaded;
      _ticker = results[1] as Map<String, dynamic>;
      _tickerState = LoadState.loaded;
      if (newCandle) _saveCandleCache(candles);
      notifyListeners();
    } catch (_) {
      // Keep showing the current data; the next tick retries.
    } finally {
      _refreshing = false;
    }
  }

  String get _cacheKey => 'candles_cache_${_selectedPair}_$_selectedInterval';

  Future<void> _saveCandleCache(List<CandleData> candles) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final tail = candles.length > 120
          ? candles.sublist(candles.length - 120)
          : candles;
      await prefs.setString(
        _cacheKey,
        jsonEncode([
          for (final c in tail)
            [
              c.time.millisecondsSinceEpoch,
              c.open,
              c.high,
              c.low,
              c.close,
              c.volume,
            ]
        ]),
      );
    } catch (_) {}
  }

  Future<List<CandleData>?> _loadCandleCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_cacheKey);
      if (raw == null) return null;
      final list = (jsonDecode(raw) as List).map((e) {
        final r = e as List;
        return CandleData(
          time: DateTime.fromMillisecondsSinceEpoch(r[0] as int),
          open: (r[1] as num).toDouble(),
          high: (r[2] as num).toDouble(),
          low: (r[3] as num).toDouble(),
          close: (r[4] as num).toDouble(),
          volume: (r[5] as num).toDouble(),
        );
      }).toList();
      return list.isEmpty ? null : list;
    } catch (_) {
      return null;
    }
  }

  Future<void> _fetchCandles() async {
    _candleState = LoadState.loading;
    notifyListeners();
    try {
      _candles = await PerfService.instance.trace(
        'candles_fetch',
        () => BinanceService.instance.getKlines(
          symbol: _selectedPair,
          interval: _selectedInterval,
          limit: 200,
        ),
      );
      _candlesFromCache = false;
      _candleState = LoadState.loaded;
      _saveCandleCache(_candles);
    } catch (e) {
      // Offline / API failure: fall back to the last saved candles.
      final cached = await _loadCandleCache();
      if (cached != null) {
        _candles = cached;
        _candlesFromCache = true;
        _candleState = LoadState.loaded;
      } else {
        _candleError = e.toString();
        _candleState = LoadState.error;
      }
    }
    notifyListeners();
  }

  Future<void> _fetchTicker() async {
    _tickerState = LoadState.loading;
    notifyListeners();
    try {
      _ticker = await BinanceService.instance.getTicker(_selectedPair);
      _tickerState = LoadState.loaded;
    } catch (e) {
      _tickerError = e.toString();
      _tickerState = LoadState.error;
    }
    notifyListeners();
  }
}

// ─── Subscription / Credits Provider ─────────────────────────────────────────

class SubscriptionProvider extends ChangeNotifier {
  bool _isPro = false;
  int _subscriptionCredits = 0;
  int _freeRemaining = AppConstants.freeAnalysesPerDay;
  bool _isLoading = false;
  Offerings? _offerings;
  SubscriptionTier _activeTier = SubscriptionTier.none;

  // Lifetime (one-time IAP) credits — never expire, spent before subscription
  // credits, and unaffected by subscription renewal / lapse.
  int _iapCredits = 0;
  List<StoreProduct> _iapProducts = [];
  bool _iapLoading = false;
  bool _iapLoaded = false;
  bool _iapPurchasing = false;

  bool get isPro => _isPro;
  bool? _lastTierLogged;

  /// Every Pro-status change flows through notifyListeners(), so keeping the
  /// ad gate in sync here guarantees Pro users never see any ad type.
  @override
  void notifyListeners() {
    AdsProvider.setUserIsPro(_isPro);
    if (_lastTierLogged != _isPro) {
      _lastTierLogged = _isPro;
      AnalyticsService.instance.setUserTier(_isPro);
    }
    super.notifyListeners();
  }

  int get subscriptionCredits => _subscriptionCredits;
  int get freeRemaining => _freeRemaining;
  bool get isLoading => _isLoading;
  Offerings? get offerings => _offerings;
  SubscriptionTier get activeTier => _activeTier;

  int get iapCredits => _iapCredits;
  List<StoreProduct> get iapProducts => _iapProducts;
  bool get isIapLoading => _iapLoading;
  bool get iapLoaded => _iapLoaded;
  bool get isIapPurchasing => _iapPurchasing;

  /// Combined balance shown in the UI badge: lifetime (IAP) credits plus the
  /// subscription credits (Pro) or the remaining free analyses (non-Pro).
  int get totalCredits =>
      _iapCredits + (_isPro ? _subscriptionCredits : _freeRemaining);

  /// Analyses available across ALL credit sources (IAP + subscription/free).
  int get totalAnalysesAvailable =>
      (_iapCredits / AppConstants.creditsPerAnalysis).floor() +
      analysesAvailable;

  /// Total analyses remaining (credit-based for Pro, free count for non-Pro).
  int get analysesAvailable {
    if (_isPro) {
      return (_subscriptionCredits / AppConstants.creditsPerAnalysis).floor();
    }
    return _freeRemaining;
  }

  /// Credit count to display in UI (subscription credits for Pro users).
  int get displayCredits => totalCredits;

  void setIsPro(bool value) {
    _isPro = value;
    notifyListeners();
  }

  Future<void> refresh() async {
    _isLoading = true;
    notifyListeners();

    _isPro      = await SubscriptionService.instance.isPro();
    _activeTier = await SubscriptionService.instance.getActiveSubscriptionTier();

    if (_activeTier != SubscriptionTier.none) {
      // Pull the real entitlement expiration from RevenueCat and let
      // CreditsService decide whether this is a renewal/tier-change
      // (discard + refresh) or just the same ongoing cycle (no-op).
      final info = await SubscriptionService.instance.getCustomerInfo();
      final expiration = info != null
          ? await SubscriptionService.instance.getEntitlementExpirationDate(info)
          : null;
      await CreditsService.instance.handleSubscriptionChange(
        _activeTier,
        expiration: expiration,
      );
    } else {
      // Subscription lapsed/expired/cancelled — zero out subscription credits.
      await CreditsService.instance.handleSubscriptionChange(SubscriptionTier.none);
    }

    _subscriptionCredits = await CreditsService.instance.getSubscriptionCredits();
    _freeRemaining       = await CreditsService.instance.getFreeRemaining();
    _iapCredits          = await CreditsService.instance.getIapCredits();

    _isLoading = false;
    notifyListeners();
  }

  /// Lightweight balance reload (no RevenueCat round trip). Used after
  /// credits change locally, e.g. when a rewarded-ad credit is granted.
  Future<void> reloadBalances() async {
    _subscriptionCredits = await CreditsService.instance.getSubscriptionCredits();
    _freeRemaining       = await CreditsService.instance.getFreeRemaining();
    _iapCredits          = await CreditsService.instance.getIapCredits();
    notifyListeners();
  }

  Future<void> loadOfferings() async {
    if (_isLoading && _offerings != null) return;
    _isLoading = true;
    notifyListeners();
    _offerings = await SubscriptionService.instance.fetchOfferings();
    _isLoading = false;
    notifyListeners();
  }

  Future<bool> canAnalyze() async {
    return CreditsService.instance.canAnalyze(isPro: _isPro);
  }

  Future<CreditConsumeResult> consumeCredit() async {
    final result = await CreditsService.instance.consume(isPro: _isPro);
    _subscriptionCredits = await CreditsService.instance.getSubscriptionCredits();
    _freeRemaining       = await CreditsService.instance.getFreeRemaining();
    _iapCredits          = await CreditsService.instance.getIapCredits();
    notifyListeners();
    HomeWidgetService.instance.onStats(credits: totalAnalysesAvailable);
    return result;
  }

  // ── One-time credit packs (lifetime credits) ──────────────────────────────

  /// Loads the store products for [AppConstants.iapPacks]. Uses its own
  /// loading flag so it never affects subscription screens.
  Future<void> loadIapProducts({bool force = false}) async {
    if (_iapLoading) return;
    // Only skip reloading when EVERY pack was found; a partial result (e.g.
    // products still propagating on Google Play) is retried on next open.
    if (_iapLoaded &&
        _iapProducts.length >= AppConstants.iapPacks.length &&
        !force) {
      return;
    }
    _iapLoading = true;
    notifyListeners();
    _iapProducts = await SubscriptionService.instance.fetchIapProducts(
      AppConstants.iapPacks.map((p) => p.productId).toList(),
    );
    debugPrint('MyLog IAP products fetched (${_iapProducts.length}/'
        '${AppConstants.iapPacks.length}): '
        '${_iapProducts.map((p) => '${p.identifier} @ ${p.priceString}').toList()}');
    final missing = AppConstants.iapPacks
        .where((pk) => iapProductFor(pk.productId) == null)
        .map((pk) => pk.productId)
        .toList();
    if (missing.isNotEmpty) {
      debugPrint('MyLog IAP products NOT returned by store: $missing');
    }
    _iapLoaded = true;
    _iapLoading = false;
    notifyListeners();
  }

  StoreProduct? iapProductFor(String productId) {
    for (final p in _iapProducts) {
      // Google's newer one-time products can be reported as
      // "<productId>:<purchaseOptionId>", so accept both forms.
      if (p.identifier == productId ||
          p.identifier.startsWith('$productId:')) {
        return p;
      }
    }
    return null;
  }

  /// Buys [pack] and, only after the store confirms the payment, adds its
  /// credits to the lifetime balance. Returns the credits actually added
  /// (0 if this exact transaction had already been granted).
  /// Throws on cancel/failure — callers map the error to a message.
  Future<int> purchaseIapPack(IapPack pack) async {
    final product = iapProductFor(pack.productId);
    if (product == null) {
      throw Exception('This pack is not available right now.');
    }
    _iapPurchasing = true;
    notifyListeners();
    final analytics = AnalyticsService.instance;
    analytics.purchaseStarted('credit_pack', pack.productId);
    try {
      final result = await SubscriptionService.instance.purchaseIapProduct(product);
      final granted = await CreditsService.instance.grantIapCredits(
        pack.credits,
        transactionId: result.storeTransaction.transactionIdentifier,
      );
      _iapCredits = await CreditsService.instance.getIapCredits();
      analytics.purchaseSuccess('credit_pack', pack.productId);
      return granted ? pack.credits : 0;
    } catch (e) {
      _logPurchaseError('credit_pack', pack.productId, e);
      rethrow;
    } finally {
      _iapPurchasing = false;
      notifyListeners();
    }
  }

  /// Purchases a subscription package. Grants the full credit allotment
  /// immediately on success — this is the one call site where we know with
  /// certainty the user just paid right now, so handleFreshPurchase (not
  /// handleSubscriptionChange) is used deliberately here.
  Future<void> purchasePackage(Package package) async {
    _isLoading = true;
    notifyListeners();
    final productId = package.storeProduct.identifier;
    AnalyticsService.instance.purchaseStarted('subscription', productId);
    try {
      final info = await SubscriptionService.instance.purchase(package);
      _isPro = info.entitlements.active
          .containsKey(AppConstants.rcProEntitlement);

      if (_isPro) {
        AnalyticsService.instance.purchaseSuccess('subscription', productId);
        final tier = _tierFromProductId(productId);
        _activeTier = tier;
        final expiration =
        await SubscriptionService.instance.getEntitlementExpirationDate(info);
        await CreditsService.instance.handleFreshPurchase(
          tier,
          expiration: expiration,
        );
      }
      await refresh();
    } catch (e) {
      _logPurchaseError('subscription', productId, e);
      rethrow;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> restorePurchases() async {
    _isLoading = true;
    notifyListeners();
    AnalyticsService.instance.restoreStarted();
    try {
      final info = await SubscriptionService.instance.restore();
      _isPro = info.entitlements.active
          .containsKey(AppConstants.rcProEntitlement);

      if (_isPro) {
        final tier = await SubscriptionService.instance.getActiveSubscriptionTier();
        _activeTier = tier;
        final expiration =
        await SubscriptionService.instance.getEntitlementExpirationDate(info);
        // Deliberately handleSubscriptionChange, NOT handleFreshPurchase.
        // "Restore Purchases" is exactly the action a user takes right
        // after a reinstall/cache clear — granting full credits here would
        // reopen the clear-cache exploit. If there's no local anchor yet,
        // this correctly starts credits at 0 and waits for a real renewal.
        await CreditsService.instance.handleSubscriptionChange(
          tier,
          expiration: expiration,
        );
      }
      await refresh();
      AnalyticsService.instance.restoreCompleted(isPro: _isPro);
    } catch (e) {
      AnalyticsService.instance.restoreFailed(e.runtimeType.toString());
      rethrow;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  // ── Helpers ───────────────────────────────────────────────────────────────

  static void _logPurchaseError(String type, String productId, Object e) {
    final analytics = AnalyticsService.instance;
    if (e is PlatformException) {
      final code = PurchasesErrorHelper.getErrorCode(e);
      if (code == PurchasesErrorCode.purchaseCancelledError) {
        analytics.purchaseCancelled(type, productId);
        return;
      }
      analytics.purchaseFailed(type, productId, code.name);
      return;
    }
    analytics.purchaseFailed(type, productId, e.runtimeType.toString());
  }

  static SubscriptionTier _tierFromProductId(String productId) {
    if (productId == AppConstants.rcYearlySubId ||
        productId.contains('yearly')) {
      return SubscriptionTier.yearly;
    }
    if (productId == AppConstants.rcMonthlySubId ||
        productId.contains('monthly')) {
      return SubscriptionTier.monthly;
    }
    if (productId == AppConstants.rcWeeklySubId ||
        productId.contains('weekly')) {
      return SubscriptionTier.weekly;
    }
    return SubscriptionTier.monthly;
  }

  /// Human-readable tier label.
  String get tierLabel {
    switch (_activeTier) {
      case SubscriptionTier.weekly:  return 'Weekly Pro';
      case SubscriptionTier.monthly: return 'Monthly Pro';
      case SubscriptionTier.yearly:  return 'Yearly Pro';
      case SubscriptionTier.none:    return 'Free';
    }
  }
}

// ─── Alerts Provider ──────────────────────────────────────────────────────────

class AlertsProvider extends ChangeNotifier {
  List<PriceAlert> _alerts = [];
  bool _isLoading = false;
  String _error = '';
  DateTime? _lastChecked;

  List<PriceAlert> get alerts => _alerts;
  List<PriceAlert> get activeAlerts =>
      _alerts.where((a) => a.isActive).toList();
  /// Alerts that have not fired yet: active ones plus those paused by the user.
  List<PriceAlert> get pendingAlerts =>
      _alerts.where((a) => a.isActive || a.triggeredAt == null).toList();
  List<PriceAlert> get triggeredAlerts =>
      _alerts.where((a) => !a.isActive && a.triggeredAt != null).toList();
  bool get isLoading => _isLoading;
  String get error => _error;
  DateTime? get lastChecked => _lastChecked;
  int get activeCount => activeAlerts.length;

  Future<void> load() async {
    _isLoading = true;
    notifyListeners();
    try {
      _alerts = await AlertsService.instance.loadAll();
      _error = '';
      // Keep the background checker scheduled only while alerts are active.
      // ignore: unawaited_futures
      AlertsBackground.sync(hasActiveAlerts: activeCount > 0)
          .catchError((e) => debugPrint('MyLog alerts background sync failed: $e'));
    } catch (e) {
      _error = e.toString();
    }
    _isLoading = false;
    notifyListeners();
  }

  Future<void> addAlert({
    required String pair,
    required double targetPrice,
    required AlertCondition condition,
    AlertKind kind = AlertKind.price,
  }) async {
    double? baseline;
    if (kind == AlertKind.percentFromNow) {
      final ticker = await BinanceService.instance.getTicker(pair);
      baseline = double.tryParse(ticker['lastPrice'] as String? ?? '');
      if (baseline == null) throw Exception('Could not fetch current price');
    }
    final alert = PriceAlert.create(
      pair: pair,
      targetPrice: targetPrice,
      condition: condition,
      kind: kind,
      baseline: baseline,
    );
    AnalyticsService.instance.alertCreated(pair, '${kind.name}_${condition.name}');
    await AlertsService.instance.add(alert);
    await load();
  }

  Future<void> deleteAlert(String id) async {
    AnalyticsService.instance.alertDeleted();
    await AlertsService.instance.delete(id);
    _alerts = _alerts.where((a) => a.id != id).toList();
    notifyListeners();
  }

  Future<void> toggleAlert(String id) async {
    final current = _alerts.where((a) => a.id == id);
    if (current.isNotEmpty) {
      AnalyticsService.instance.alertToggled(!current.first.isActive);
    }
    await AlertsService.instance.toggle(id);
    await load();
  }

  Future<void> checkAlerts() async {
    await AlertsService.instance.checkAlerts();
    _lastChecked = DateTime.now();
    await load();
  }
}