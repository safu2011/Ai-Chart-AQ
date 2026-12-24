import 'dart:async';
import 'dart:convert';
import 'dart:developer';
import 'dart:io';

import 'package:chart/core/theme/app_theme.dart';
import 'package:firebase_remote_config/firebase_remote_config.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/constants/app_constants.dart';
import '../features/providers.dart';
import '../main.dart';
import '../services/remote_config_service.dart';
import '../services/update_service.dart';

// ─── SharedPreferences keys ───────────────────────────────────────────────────
const String _kShowAds = 'rc_show_ads';
const String _kShowCreditsFirst = 'rc_show_credits_screen_first';
// Last Remote Config values for the ad unit IDs / placement rules, applied
// instantly on the next launch (before the background fetch finishes).
const String _kRcRealAds = 'rc_real_ads_json';
const String _kRcAdsConfig = 'rc_ads_configuration_json';

// Remote Config parameter names
const String _rcRealAds = 'Real_Ads';
const String _rcAdsConfig = 'Ads_configuration';
// Credit / API key keys
const String _kChabbi = 'rc_chabbi';
const String _kWeeklyCredits = 'rc_weekly_credits';
const String _kMonthlyCredits = 'rc_monthly_credits';
const String _kYearlyCredits = 'rc_yearly_credits';

// ─── Ad configuration: Remote Config with bundled defaults ───────────────────
// Ad unit IDs ("Real_Ads") and ad-placement / frequency rules
// ("Ads_configuration") are controlled from Firebase Remote Config so they
// can be tuned without an app update. Ad loading NEVER waits for the network:
//   1. the bundled JSON below is applied immediately (also used as the
//      Remote Config in-app defaults),
//   2. the last successfully fetched Remote Config values (cached in
//      SharedPreferences) are applied on top, still synchronously at start,
//   3. the background fetch applies fresh values as soon as it completes
//      (they affect the next ad loads) and caches them for the next launch.
// Invalid / partial JSON from Remote Config is ignored key by key, so a typo
// in the console can never break ads. Keep these blobs identical to the
// values published in Remote Config.
const String _kLocalRealAdsJson = '''
{
  "androidAdId": "ca-app-pub-6600265429238791~5045662284",
  "androidInterstitialId": "ca-app-pub-6600265429238791/2574723257",
  "androidNativeId": "ca-app-pub-6600265429238791/8948559914",
  "androidAppOpenId": "ca-app-pub-6600265429238791/1397372955",
  "androidBannerId": "ca-app-pub-6600265429238791/1696755858",
  "androidBannerIdCollapsable": "ca-app-pub-6600265429238791/1696755858",
  "androidRewardAdId": "ca-app-pub-6600265429238791/1505184160"
}
''';

// Ad frequency rules:
//   - an interstitial is shown on every 3rd screen change (forward OR back,
//     see AdNavigatorObserver); the 3-change counter restarts after each ad,
//     with no extra time gap,
//   - at most 15 full-screen ads per session,
//   - after 3 ad clicks in one session, no more ads are shown that session.
const String _kLocalAdsConfigJson = '''
{
  "userInteractionCounterLimit": 3,
  "interstital_timer_in_seconds": 0,
  "ads_show_counter_limit": 15,
  "ads_clicked_counter_limit": 3,
  "splash_screen_continue_ad_type": 1,
  "splash_screen_bottom_ad": 0,
  "on_boarding_screen_bottom_ad": 5,
  "home_screen_middle": 5,
  "history_screen_top": 5,
  "alerts_screen_top": 0,
  "settings_screen_bottom": 0,
  "live_chart_screen_top": 5,
  "analysis_result_screen_middle": 1,
  "exit_screen_top": 0
}
''';

class AdsProvider extends ChangeNotifier {
  // ── Ad gating ──────────────────────────────────────────────────────────────
  // Ads are shown only when ALL of these are true:
  //   1. Remote Config "SHOW_ADS" is on (kill switch),
  //   2. the user is NOT a Pro subscriber (paywall promises "Ad-free"),
  //   3. UMP consent allows ad requests (EEA/UK/CH consent requirement).
  // Every ad code path checks SHOW_ADS, so this single getter covers
  // interstitials, app-open, rewarded, native and banner ads.
  static bool _remoteShowAds = true;
  static bool _userIsPro = false;
  static bool _consentAllowsAds = false;
  static bool _mobileAdsInitialized = false;

  static bool get SHOW_ADS =>
      _remoteShowAds && !_userIsPro && _consentAllowsAds;

  static bool get isUserPro => _userIsPro;

  /// Called by SubscriptionProvider whenever the Pro status is (re)computed.
  /// Turning Pro on immediately stops every ad type and drops preloaded
  /// full-screen ads so nothing already in memory can still be shown.
  static void setUserIsPro(bool isPro) {
    if (_userIsPro == isPro) return;
    _userIsPro = isPro;
    final ctx = navigatorKey.currentContext;
    if (isPro && ctx != null) {
      try {
        getProvider()._disposePreloadedAds();
      } catch (_) {}
    }
  }

  // Personalisation is decided by the UMP consent (TCF string read by the
  // SDK), so we do NOT force non-personalised ads here. Forcing it (the old
  // inverted flag) made every request non-personalised and cut eCPM.
  static bool isShowPersonalizedAd = true;
  bool show_remote_paywall = false;

  FirebaseRemoteConfig? remoteConfig;

  // ── Default ad unit IDs (test IDs — replaced from Remote Config) ──────────
  String androidAdId = 'ca-app-pub-3940256099942544~3347511713';
  String androidInterstitialId = 'ca-app-pub-3940256099942544/1033173712';
  String androidNativeId = 'ca-app-pub-3940256099942544/2247696110';
  String androidAppOpenId = 'ca-app-pub-3940256099942544/9257395921';
  String androidBannerId = 'ca-app-pub-3940256099942544/6300978111';
  String androidBannerIdCollapsable = 'ca-app-pub-3940256099942544/9214589741';
  String androidRewardAdId = 'ca-app-pub-3940256099942544/5224354917';

  // ── Ad type constants ─────────────────────────────────────────────────────
  int NO_AD = 0;
  int FULL_BANNER_AD = 1;
  int LARGE_BANNER_AD = 2;
  int COLLAPSABLE_BANNER_AD_TOP = 3;
  int COLLAPSABLE_BANNER_AD_BOTTOM = 4;
  int SMALL_NATIVE_AD = 5;
  int MEDIUM_NATIVE_AD = 6;

  // ── Remote-config ad-slot values (screen → ad type) ──────────────────────
  int ads_show_counter_limit = 10;
  int interstital_timer_in_seconds = 0;
  int interstital_ad_loading_screen_time_in_sec = 2;
  int ads_clicked_counter_limit = 10;
  int splash_screen_continue_ad_type = 2;
  int splash_screen_bottom_ad = 0;
  int on_boarding_screen_bottom_ad = 0;

  // Chart-app specific screen slots
  int home_screen_middle = 0;
  int history_screen_top = 0;
  int alerts_screen_top = 0;
  int settings_screen_bottom = 0;
  int live_chart_screen_top = 0;
  int analysis_result_screen_middle = 0;
  int exit_screen_top = 0;

  AppOpenAdManager? appOpenAdManager;

  InterstitialAd? _interstitialAd;
  DateTime? _interstitialLoadedAt;
  RewardedAd? rewardedAd;

  // Preloaded native ad for the home screen (requirement: pre-load
  // home_screen_middle on splash so it's ready the instant Home opens).
  NativeAd? _preloadedHomeNativeAd;
  bool _preloadingHomeNativeAd = false;

  bool isInterstitialAdLoading = false;
  bool isRewardedAdLoading = false;
  int adLoadedCount = 0;
  int adLoadedLimit = 20;

  int adsShownCounter = 0;
  int adsClickedCounter = 0;

  static int userInteractionCounter = 0;
  static int userInteractionCounterLimit = 3;

  DateTime lastInterstitialAdShownDateTime = DateTime.now();

  static final AdRequest request = AdRequest(
    keywords: <String>['finance', 'crypto', 'trading'],
    contentUrl: 'http://aichartanalyzer.com',
    nonPersonalizedAds: !isShowPersonalizedAd,
  );

  bool isRewardAdLoading = false;

  static bool loadAdsOnStart = false;

  // ── Initialize ─────────────────────────────────────────────────────────────
  Future<bool> initialize(BuildContext context, {bool showTestAds = true}) async {
    // Ad unit IDs + ad placement rules are parsed from the local JSON blobs
    // immediately — this never waits on a network call.
    _useRealAdIds = !showTestAds;
    if (_useRealAdIds) {
      _applyAdIds(_decode(_kLocalRealAdsJson), 'bundled');
    }
    _applyAdsConfig(_decode(_kLocalAdsConfigJson), 'bundled');
    await _applyCachedRemoteAdSettings();
    await _loadCachedStoreTabSetting();

    // The AdMob App ID now lives only in AndroidManifest.xml (the old
    // runtime "changeApplicationId" method channel had no effect).

    appOpenAdManager = AppOpenAdManager(androidAppOpenId);

    // Remote Config is only used for chabbi/credits/SHOW_ADS/show_remote_paywall
    // now, and it is fetched in the background in parallel — it is intentionally
    // NOT awaited here so it can never delay ad loading or ad placement.
    // ignore: unawaited_futures
    _fetchRemoteConfigInBackground(context, showTestAds: showTestAds);

    // ── Consent FIRST, then the Mobile Ads SDK ────────────────────────────
    // Google's EU User Consent Policy requires a certified CMP (UMP) to ask
    // EEA/UK/Swiss users before any ad request. The SDK is initialised and
    // ads are preloaded only when canRequestAds() is true.
    await ConsentManager.gatherConsent();
    await refreshConsentStatus();

    notifyListeners();
    return true;
  }

  /// Re-reads the UMP consent status (e.g. after the user changes their
  /// choice in Settings → Privacy options) and initialises / preloads ads
  /// only when ad requests are allowed.
  Future<void> refreshConsentStatus() async {
    final allowed = await ConsentManager.canRequestAds();
    debugPrint("MyLog canRequestAds = $allowed");
    if (!allowed) {
      _consentAllowsAds = false;
      _disposePreloadedAds();
      notifyListeners();
      return;
    }
    if (!_mobileAdsInitialized) {
      await MobileAds.instance.initialize();
      _mobileAdsInitialized = true;
    }
    _consentAllowsAds = true;
    if (SHOW_ADS) {
      // No interstitial preload here: it was requested on every launch and
      // wasted whenever the session ended before the 3rd screen change.
      // The interstitial is now preloaded only when the counter reaches
      // limit-1 (see loadAndShowInterstitialAd).
      final ctx = navigatorKey.currentContext;
      if (ctx != null) preloadHomeScreenNativeAd(ctx);
    }
    notifyListeners();
  }

  /// Drops any full-screen / native ads already loaded in memory.
  void _disposePreloadedAds() {
    _interstitialAd?.dispose();
    _interstitialAd = null;
    rewardedAd?.dispose();
    rewardedAd = null;
    _creditRewardedAd?.dispose();
    _creditRewardedAd = null;
    _preloadedHomeNativeAd?.dispose();
    _preloadedHomeNativeAd = null;
    appOpenAdManager?.dispose();
  }

  /// Debug/profile builds keep Google's test ad unit IDs.
  bool _useRealAdIds = false;

  static Map<String, dynamic>? _decode(String raw) {
    if (raw.trim().isEmpty) return null;
    try {
      final v = jsonDecode(raw);
      return v is Map<String, dynamic> ? v : null;
    } catch (e) {
      debugPrint('MyLog invalid ads JSON ignored: $e');
      return null;
    }
  }

  static int _int(Map<String, dynamic> m, String key, int fallback) {
    final v = m[key];
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v) ?? fallback;
    return fallback;
  }

  static String _id(Map<String, dynamic> m, String key, String fallback) {
    final v = m[key];
    return (v is String && v.startsWith('ca-app-pub-')) ? v : fallback;
  }

  Future<void> _loadCachedStoreTabSetting() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      RemoteConfigService.showCreditsScreenFirst =
          prefs.getBool(_kShowCreditsFirst) ??
              RemoteConfigService.showCreditsScreenFirstDefault;
    } catch (_) {}
  }

  Future<void> _applyCachedRemoteAdSettings() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_useRealAdIds) {
        _applyAdIds(_decode(prefs.getString(_kRcRealAds) ?? ''), 'cached RC');
      }
      _applyAdsConfig(
          _decode(prefs.getString(_kRcAdsConfig) ?? ''), 'cached RC');
    } catch (_) {}
  }

  void _applyAdIds(Map<String, dynamic>? idsMap, String origin) {
    if (idsMap == null) return;
    // The App ID itself lives in AndroidManifest.xml (cannot change at
    // runtime); only ad unit IDs are applied here.
    androidAdId = _id(idsMap, "androidAdId", androidAdId);
    androidInterstitialId =
        _id(idsMap, "androidInterstitialId", androidInterstitialId);
    androidNativeId = _id(idsMap, "androidNativeId", androidNativeId);
    androidAppOpenId = _id(idsMap, "androidAppOpenId", androidAppOpenId);
    appOpenAdManager?.id = androidAppOpenId;
    androidBannerId = _id(idsMap, "androidBannerId", androidBannerId);
    androidBannerIdCollapsable =
        _id(idsMap, "androidBannerIdCollapsable", androidBannerIdCollapsable);
    androidRewardAdId = _id(idsMap, "androidRewardAdId", androidRewardAdId);
    debugPrint("MyLog Ad unit IDs applied ($origin)");
  }

  void _applyAdsConfig(Map<String, dynamic>? m, String origin) {
    if (m == null) return;
    userInteractionCounterLimit =
        _int(m, "userInteractionCounterLimit", userInteractionCounterLimit);
    interstital_timer_in_seconds =
        _int(m, "interstital_timer_in_seconds", interstital_timer_in_seconds);
    ads_show_counter_limit =
        _int(m, "ads_show_counter_limit", ads_show_counter_limit);
    ads_clicked_counter_limit =
        _int(m, "ads_clicked_counter_limit", ads_clicked_counter_limit);
    splash_screen_continue_ad_type = _int(
        m, "splash_screen_continue_ad_type", splash_screen_continue_ad_type);
    splash_screen_bottom_ad =
        _int(m, "splash_screen_bottom_ad", splash_screen_bottom_ad);
    on_boarding_screen_bottom_ad =
        _int(m, "on_boarding_screen_bottom_ad", on_boarding_screen_bottom_ad);
    home_screen_middle = _int(m, "home_screen_middle", home_screen_middle);
    history_screen_top = _int(m, "history_screen_top", history_screen_top);
    alerts_screen_top = _int(m, "alerts_screen_top", alerts_screen_top);
    settings_screen_bottom =
        _int(m, "settings_screen_bottom", settings_screen_bottom);
    live_chart_screen_top =
        _int(m, "live_chart_screen_top", live_chart_screen_top);
    analysis_result_screen_middle = _int(
        m, "analysis_result_screen_middle", analysis_result_screen_middle);
    exit_screen_top = _int(m, "exit_screen_top", exit_screen_top);
    debugPrint("MyLog Ads placement config applied ($origin): $m");
  }

  /// Reads Real_Ads / Ads_configuration from the activated Remote Config,
  /// applies valid values and caches them for the next launch.
  Future<void> _applyRemoteAdSettings(SharedPreferences prefs) async {
    final rc = remoteConfig;
    if (rc == null) return;
    final adsCfgRaw = rc.getString(_rcAdsConfig);
    final adsCfg = _decode(adsCfgRaw);
    if (adsCfg != null) {
      _applyAdsConfig(adsCfg, 'Remote Config');
      await prefs.setString(_kRcAdsConfig, adsCfgRaw);
    }
    final realAdsRaw = rc.getString(_rcRealAds);
    final realAds = _decode(realAdsRaw);
    if (realAds != null) {
      if (_useRealAdIds) _applyAdIds(realAds, 'Remote Config');
      await prefs.setString(_kRcRealAds, realAdsRaw);
    }
  }

  // ── Preloaded home-screen native ad ───────────────────────────────────────
  Future<void> preloadHomeScreenNativeAd(BuildContext ctx) async {
    if (!SHOW_ADS) return;
    if (home_screen_middle != SMALL_NATIVE_AD &&
        home_screen_middle != MEDIUM_NATIVE_AD) {
      return;
    }
    if (_preloadedHomeNativeAd != null || _preloadingHomeNativeAd) return;
    _preloadingHomeNativeAd = true;
    debugPrint("MyLog Preloading home_screen_middle native ad");
    final ad = await _loadCustomNativeAd(ctx, androidNativeId);
    _preloadedHomeNativeAd = ad;
    _preloadingHomeNativeAd = false;
    debugPrint("MyLog home_screen_middle native ad preloaded = ${ad != null}");
  }

  // ── Interstitial ───────────────────────────────────────────────────────────
  /// True when a loaded interstitial is in memory and still valid. AdMob
  /// interstitials expire after 1 hour; showing an expired one fails (a
  /// matched request with no impression), so treat >55 min as stale.
  bool get _hasFreshInterstitial =>
      _interstitialAd != null &&
      _interstitialLoadedAt != null &&
      DateTime.now().difference(_interstitialLoadedAt!) <
          const Duration(minutes: 55);

  void loadInterstitialAd(Function? functionToTrigger, {String? adId}) {
    debugPrint("MyLog loadInterstitialAd called SHOW_ADS= $SHOW_ADS");
    if (SHOW_ADS) {
      if (adsShownCounter > ads_show_counter_limit) {
        isInterstitialAdLoading = false;
        return;
      }
      if (isInterstitialAdLoading) {
        if (functionToTrigger != null) functionToTrigger();
        return;
      }
      // An interstitial is already waiting in memory: a preload request must
      // not fetch (and overwrite) another one. Previously every call here
      // requested a fresh ad and silently discarded the loaded one, which is
      // why requests were ~7x the impressions.
      if (functionToTrigger == null && _hasFreshInterstitial) return;
      // Expired (>55 min old) ad: drop it before loading a replacement.
      if (_interstitialAd != null && !_hasFreshInterstitial) {
        _interstitialAd!.dispose();
        _interstitialAd = null;
      }
      isInterstitialAdLoading = true;
      debugPrint("MyLog INTERSTITIAL AD LOADING");
      InterstitialAd.load(
        adUnitId: adId ?? androidInterstitialId,
        request: request,
        adLoadCallback: InterstitialAdLoadCallback(
          onAdLoaded: (InterstitialAd ad) {
            debugPrint("MyLog INTERSTITIAL AD LOADED");
            adLoadedCount++;
            isInterstitialAdLoading = false;
            _interstitialAd?.dispose();
            _interstitialAd = ad;
            _interstitialLoadedAt = DateTime.now();
            _interstitialAd!.setImmersiveMode(true);
            if (functionToTrigger != null) {
              final ctx = navigatorKey.currentContext;
              if (ctx != null) {
                showInterstitialAd(ctx, functionToTrigger);
              } else {
                functionToTrigger();
              }
            }
          },
          onAdFailedToLoad: (LoadAdError error) {
            if (kDebugMode) debugPrint('INTERSTITIAL AD failed to load: $error.');
            _interstitialAd = null;
            isInterstitialAdLoading = false;
            if (functionToTrigger != null) {
              showInterstitialAd(
                  navigatorKey.currentContext!, functionToTrigger);
            }
            // No retry timer: the next screen-change preload retries naturally.
          },
        ),
      );
    } else {
      isInterstitialAdLoading = false;
      if (functionToTrigger != null) functionToTrigger();
    }
  }

  Future<void> loadAndShowInterstitialAd(
    Function functionToTrigger, {
    int adShowValue = 1,
    bool? showAdWithoutCounterCheck,
    String? adId,
  }) async {
    debugPrint("MYLOG = loadAndShowInterstitialAd called");
    if (adsShownCounter > ads_show_counter_limit) {
      functionToTrigger();
      return;
    }
    if (adShowValue == 0) {
      functionToTrigger();
      return;
    }
    if (SHOW_ADS) {
      int lastAdShownTimeInSeconds =
          DateTime.now().difference(lastInterstitialAdShownDateTime).inSeconds;

      if (showAdWithoutCounterCheck == null) {
        userInteractionCounter++;
      } else {
        userInteractionCounter = 100;
        lastAdShownTimeInSeconds = 999999;
      }

      if (userInteractionCounter >= userInteractionCounterLimit &&
          lastAdShownTimeInSeconds > interstital_timer_in_seconds) {
        if (!isInterstitialAdLoading && adLoadedCount < adLoadedLimit) {
          if (!_hasFreshInterstitial) {
            loadInterstitialAd(functionToTrigger, adId: adId);
          } else {
            // Timer(
            //   Duration(seconds: interstital_ad_loading_screen_time_in_sec),
            //   () async {
                isInterstitialAdLoading = false;
                final ctx = navigatorKey.currentContext;
                if (ctx != null) {
                  showInterstitialAd(ctx, functionToTrigger);
                } else {
                  functionToTrigger();
                }
            //   },
            // );
          }
        } else {
          functionToTrigger();
        }
      } else {
        if (userInteractionCounter >= userInteractionCounterLimit - 1) {
          loadInterstitialAd(null);
        }
        functionToTrigger();
      }
    } else {
      functionToTrigger();
    }
  }

  void showInterstitialAd(BuildContext ctx, Function functionToTrigger) {
    if (!SHOW_ADS) {
      functionToTrigger();
      return;
    }
    if (_interstitialAd == null) {
      functionToTrigger();
      return;
    }
    _interstitialAd!.fullScreenContentCallback = FullScreenContentCallback(
      onAdClicked: (Ad ad) {
        adsClickedCounter++;
        if (adsClickedCounter > ads_clicked_counter_limit) {
          adsShownCounter = 1000000;
        }
      },
      onAdDismissedFullScreenContent: (InterstitialAd ad) async {
        _interstitialAd = null;
        ad.dispose();
        userInteractionCounter = 0;
        functionToTrigger();
        lastInterstitialAdShownDateTime = DateTime.now();
        // Next interstitial is preloaded when the counter reaches limit-1,
        // not here (the last one of a session would never be shown).
        await Future.delayed(const Duration(seconds: 1));
        AppOpenAdManager.showAppOpenAd = true;
      },
      onAdFailedToShowFullScreenContent:
          (InterstitialAd ad, AdError error) async {
        _interstitialAd = null;
        if (kDebugMode) debugPrint('$ad onAdFailedToShowFullScreenContent: $error');
        ad.dispose();
        functionToTrigger();
        await Future.delayed(const Duration(seconds: 1));
        AppOpenAdManager.showAppOpenAd = true;
      },
    );
    AppOpenAdManager.showAppOpenAd = false;
    _interstitialAd!.show();
    adsShownCounter++;
  }

  // ── Rewarded ad for free credits ("watch ads, earn credits") ──────────────
  // Separate from the legacy loadAndShowRewardedAd() above/below, which is a
  // tap-frequency gate. This one is explicitly opted into by the user from the
  // "Earn free credits" card, so it shows an ad on every request (the daily
  // credit cap lives in CreditsService). It still honours SHOW_ADS (consent,
  // Pro, kill switch) and the session safety caps (full-screen ad cap and the
  // click cap), so a suspicious session stops getting ads.
  RewardedAd? _creditRewardedAd;
  bool _creditRewardedLoading = false;

  /// Whether the "earn credits with ads" option can be offered right now.
  bool get canOfferRewardedCredit =>
      SHOW_ADS && adsShownCounter <= ads_show_counter_limit;

  /// Set by EarnCreditCard: true once today's free-credit cap is reached, so
  /// we stop requesting rewarded ads that can't be shown.
  bool rewardedDailyCapReached = false;

  /// Preloads the rewarded ad so the button feels instant.
  void preloadRewardedForCredit() {
    if (!canOfferRewardedCredit || rewardedDailyCapReached) return;
    if (_creditRewardedAd != null || _creditRewardedLoading) return;
    _creditRewardedLoading = true;
    RewardedAd.load(
      adUnitId: androidRewardAdId,
      request: request,
      rewardedAdLoadCallback: RewardedAdLoadCallback(
        onAdLoaded: (ad) {
          _creditRewardedAd = ad;
          _creditRewardedLoading = false;
          notifyListeners();
        },
        onAdFailedToLoad: (error) {
          debugPrint('MyLog credit rewarded ad failed to load: $error');
          _creditRewardedAd = null;
          _creditRewardedLoading = false;
        },
      ),
    );
  }

  /// Shows a rewarded ad. Completes with true only when the user earned the
  /// reward (watched it to the end); false if no ad was available, it failed
  /// to show, or it was closed early.
  Future<bool> showRewardedForCredit() async {
    if (!canOfferRewardedCredit) return false;

    if (_creditRewardedAd == null) {
      preloadRewardedForCredit();
      // Wait up to ~8 s for the load to finish.
      for (var i = 0;
          i < 16 && _creditRewardedAd == null && _creditRewardedLoading;
          i++) {
        await Future.delayed(const Duration(milliseconds: 500));
      }
      if (_creditRewardedAd == null) return false;
    }

    final ad = _creditRewardedAd!;
    _creditRewardedAd = null;
    final completer = Completer<bool>();
    var earned = false;

    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdClicked: (Ad ad) {
        adsClickedCounter++;
        if (adsClickedCounter > ads_clicked_counter_limit) {
          adsShownCounter = 1000000;
        }
      },
      onAdDismissedFullScreenContent: (RewardedAd ad) async {
        ad.dispose();
        // The next ad is preloaded by EarnCreditCard once it knows whether
        // today's cap was reached (preloading here wasted a request on the
        // last ad of the day).
        // Report an earned reward at once; the wait below only covers a reward
        // callback that arrives just after the ad closes.
        if (earned && !completer.isCompleted) completer.complete(true);
        await Future.delayed(const Duration(seconds: 1));
        AppOpenAdManager.showAppOpenAd = true;
        if (!completer.isCompleted) completer.complete(earned);
      },
      onAdFailedToShowFullScreenContent: (RewardedAd ad, AdError error) async {
        debugPrint('MyLog credit rewarded ad failed to show: $error');
        ad.dispose();
        await Future.delayed(const Duration(seconds: 1));
        AppOpenAdManager.showAppOpenAd = true;
        if (!completer.isCompleted) completer.complete(false);
      },
    );

    AppOpenAdManager.showAppOpenAd = false;
    adsShownCounter++;
    ad.show(onUserEarnedReward: (adWithoutView, reward) {
      earned = true;
    });
    return completer.future;
  }

  // ── Rewarded ───────────────────────────────────────────────────────────────
  static const String _buttonClickedKey = 'rewarded_button_clicked_count';

  Future<int> _getButtonClickedCount() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(_buttonClickedKey) ?? 0;
  }

  Future<void> _setButtonClickedCount(int count) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_buttonClickedKey, count);
  }

  Future<void> loadAndShowRewardedAd(Function functionToTrigger) async {
    if (SHOW_ADS) {
      if (adsShownCounter > ads_show_counter_limit) {
        functionToTrigger();
        return;
      }
      int buttonClicked = await _getButtonClickedCount();
      buttonClicked++;
      await _setButtonClickedCount(buttonClicked);
      if (buttonClicked < 3) {
        if (buttonClicked > 1) loadRewardedAd(null);
        functionToTrigger();
        return;
      }
      await _setButtonClickedCount(0);
      if (rewardedAd == null) {
        loadRewardedAd(functionToTrigger);
      } else {
       // Timer(Duration(seconds: interstital_ad_loading_screen_time_in_sec),
        //    () async {
          showRewardAd(functionToTrigger);
        //});
      }
    } else {
      functionToTrigger();
    }
  }

  void loadRewardedAd(Function? functionToTrigger) {
    if (SHOW_ADS) {
      if (adsShownCounter > ads_show_counter_limit) return;
      if (rewardedAd == null && !isRewardAdLoading) {
        isRewardAdLoading = true;
        RewardedAd.load(
          adUnitId: androidRewardAdId,
          request: const AdRequest(),
          rewardedAdLoadCallback: RewardedAdLoadCallback(
            onAdLoaded: (rewardedAd) {
              debugPrint('REWARDED AD LOADED');
              this.rewardedAd = rewardedAd;
              if (functionToTrigger != null) showRewardAd(functionToTrigger);
              isRewardAdLoading = false;
            },
            onAdFailedToLoad: (error) {
              debugPrint('REWARDED AD LOADED Failed: $error');
              if (functionToTrigger != null) functionToTrigger();
              isRewardAdLoading = false;
            },
          ),
        );
      } else {
        if (functionToTrigger != null) functionToTrigger();
      }
    } else {
      if (functionToTrigger != null) functionToTrigger();
    }
  }

  void showRewardAd(Function functionToTrigger) {
    if (!SHOW_ADS) {
      functionToTrigger();
      return;
    }
    if (rewardedAd == null) {
      functionToTrigger();
      return;
    }
    bool rewardReceived = false;
    rewardedAd!.fullScreenContentCallback = FullScreenContentCallback(
      onAdClicked: (Ad ad) {
        adsClickedCounter++;
        if (adsClickedCounter > ads_clicked_counter_limit)
          adsShownCounter = 1000000;
      },
      onAdDismissedFullScreenContent: (ad) async {
        rewardedAd = null;
        ad.dispose();
        if (rewardReceived) functionToTrigger();
        await Future.delayed(const Duration(seconds: 1));
        AppOpenAdManager.showAppOpenAd = true;
      },
      onAdFailedToShowFullScreenContent: (ad, error) async {
        rewardReceived = true;
        ad.dispose();
        functionToTrigger();
        await Future.delayed(const Duration(seconds: 1));
        AppOpenAdManager.showAppOpenAd = true;
      },
    );
    AppOpenAdManager.showAppOpenAd = false;
    rewardedAd!.show(
      onUserEarnedReward: (ad, reward) {
        rewardReceived = true;
        debugPrint('User earned reward of ${reward.amount} type ${reward.type}');
      },
    );
    adsShownCounter++;
  }

  // ── Custom native ad (Android: uses custom XML layout via factory) ─────────
  Widget getCustomNativeAdWidget(BuildContext ctx, double width) {
    if (!SHOW_ADS) return const SizedBox();

    // If a preloaded home-screen native ad is ready, show it instantly instead
    // of waiting on a fresh load.
    var preloaded = _preloadedHomeNativeAd;
    _preloadedHomeNativeAd = null;

    return _ManagedAd<NativeAd>(
      // Handed over once: if the slot is ever rebuilt from scratch the first
      // ad has been disposed, so a new one must be loaded.
      takePreloaded: () {
        final ad = preloaded;
        preloaded = null;
        return ad;
      },
      load: () => _loadCustomNativeAd(ctx, androidNativeId),
      placeholder: (context) {
        final isDark = ThemeProvider.getProvider().isDark;
        return Container(
          height: 180,
          width: width,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: isDark
                  ? const [Color(0xFF1A1F2E), Color(0xFF0F1520)]
                  : const [Color(0xFFFFFFFF), Color(0xFFF0F4FF)],
            ),
            borderRadius: BorderRadius.circular(Radii.xl),
            border: Border.all(
                color: isDark
                    ? AppColorsDark.borderGlow
                    : AppColorsLight.borderGlow),
            boxShadow: [
              BoxShadow(
                  color: AppTheme.gold(navigatorKey.currentContext!)
                      .withOpacity(0.06),
                  blurRadius: 30,
                  offset: const Offset(0, 10))
            ],
          ),
          child: Center(
            child: Text(
              "Loading ad content...",
              style: TextStyle(
                  color: isDark ? const Color(0xFFFFFFFF) : const Color(0xFF1A1F2E),
                  fontWeight: FontWeight.w600,
                  fontSize: 12),
            ),
          ),
        );
      },
      builder: (context, ad) => Container(
        width: width,
        height: 180,
        child: AdWidget(ad: ad),
      ),
    );
  }

  Future<NativeAd?> _loadCustomNativeAd(BuildContext context, String id) async {
    debugPrint("MYLOG DARK MODE = ${ThemeProvider.getProvider().isDark}");
    final completer = Completer<NativeAd?>();
    NativeAd nativeAd = NativeAd.fromAdManagerRequest(
      adUnitId: id,
      factoryId: ThemeProvider.getProvider().isDark ? 'customNativeAdLightText':'customNativeAd',
      adManagerRequest: AdManagerAdRequest(),
      listener: NativeAdListener(
        onAdLoaded: (ad) => completer.complete(ad as NativeAd),
        onAdFailedToLoad: (ad, error) {
          debugPrint("MyLog Custom Native Ad failed: $error");
          ad.dispose();
          completer.complete(null);
        },
        onAdClicked: (Ad ad) {
          adsClickedCounter++;
          if (adsClickedCounter > ads_clicked_counter_limit)
            adsShownCounter = 1000000;
        },
        onPaidEvent: (Ad ad, double valueMicros, PrecisionType precision,
            String currencyCode) {},
      ),
    );
    nativeAd.load();
    return completer.future;
  }

  // ── Small native (iOS / template fallback) ────────────────────────────────
  Widget getSmallNativeAdWidget(BuildContext ctx, double width,
      bool adHorizontalPadding, bool adBottomPadding) {
    if (!SHOW_ADS) return const SizedBox();
    return _ManagedAd<NativeAd>(
      load: () => _loadNativeAd(ctx, androidNativeId, TemplateType.small),
      placeholder: (context) => Container(
            height: 120,
            width: width,
            margin: const EdgeInsets.symmetric(horizontal: 6),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(6.0),
              border: Border.all(color: Colors.grey.withOpacity(0.3)),
              color: Colors.transparent,
            ),
            child: const Center(
              child: Text("Fetching ad content…",
                  style: TextStyle(
                      color: Colors.grey,
                      fontWeight: FontWeight.w600,
                      fontSize: 12)),
            ),
          ),
      builder: (context, ad) => Container(
        height: 120,
        width: width,
        margin: const EdgeInsets.symmetric(horizontal: 6),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(6.0),
          border: Border.all(color: Colors.grey.withOpacity(0.3)),
          color: Colors.transparent,
        ),
        child: Center(child: AdWidget(ad: ad)),
      ),
    );
  }

  Widget getMediumNativeAdWidget(BuildContext ctx, double width,
      bool adHorizontalPadding, bool adBottomPadding) {
    if (!SHOW_ADS) return const SizedBox();
    return _ManagedAd<NativeAd>(
      load: () => _loadNativeAd(ctx, androidNativeId, TemplateType.medium),
      placeholder: (context) => Container(
            height: 355,
            width: width,
            margin: const EdgeInsets.symmetric(horizontal: 6),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(6.0),
              border: Border.all(color: Colors.grey.withOpacity(0.3)),
              color: Colors.transparent,
            ),
            child: const Center(
              child: Text("Fetching ad content…",
                  style: TextStyle(
                      color: Colors.grey,
                      fontWeight: FontWeight.w600,
                      fontSize: 12)),
            ),
          ),
      builder: (context, ad) => Container(
        height: 355,
        width: width,
        margin: EdgeInsetsDirectional.only(
          bottom: adBottomPadding ? 16 : 0,
          start: 6,
          end: 6,
        ),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(6.0),
          border: Border.all(color: Colors.grey.withOpacity(0.3)),
          color: Colors.transparent,
        ),
        child: AdWidget(ad: ad),
      ),
    );
  }

  Future<NativeAd?> _loadNativeAd(
      BuildContext context, String id, TemplateType templateType) async {
    final completer = Completer<NativeAd?>();
    NativeAd nativeAd = NativeAd(
      adUnitId: id,
      request: const AdRequest(),
      nativeAdOptions: NativeAdOptions(
        shouldRequestMultipleImages: true,
        mediaAspectRatio: MediaAspectRatio.landscape,
      ),
      nativeTemplateStyle: NativeTemplateStyle(
        templateType: templateType,
        mainBackgroundColor: Colors.white,
        cornerRadius: 16,
        callToActionTextStyle: NativeTemplateTextStyle(size: 16.0),
        primaryTextStyle: NativeTemplateTextStyle(textColor: Colors.black87),
        secondaryTextStyle: NativeTemplateTextStyle(textColor: Colors.black54),
        tertiaryTextStyle: NativeTemplateTextStyle(textColor: Colors.black45),
      ),
      listener: NativeAdListener(
        onAdClicked: (Ad ad) {
          adsClickedCounter++;
          if (adsClickedCounter > ads_clicked_counter_limit)
            adsShownCounter = 1000000;
        },
        onAdLoaded: (ad) => completer.complete(ad as NativeAd),
        onAdFailedToLoad: (ad, error) {
          debugPrint("MyLog Native Ad failed to load: $error");
          ad.dispose();
          completer.complete(null);
        },
      ),
    );
    nativeAd.load();
    return completer.future;
  }

  // ── Banner ads ─────────────────────────────────────────────────────────────
  Widget getFullBannerAd(BuildContext ctx, double width) {
    if (!SHOW_ADS) return const SizedBox();
    // Sized to the space the slot really has. The fixed 468x60 "full banner" is
    // wider than a phone screen, so the SDK refused to display it.
    return LayoutBuilder(builder: (context, constraints) {
      final slotWidth =
          constraints.maxWidth.isFinite ? constraints.maxWidth : width;
      return _ManagedAd<BannerAd>(
      load: () async {
        final size =
            // Standard (not "large") height: the slot sits between content.
            // ignore: deprecated_member_use
            await AdSize.getCurrentOrientationAnchoredAdaptiveBannerAdSize(
                slotWidth.truncate());
        if (size == null || !ctx.mounted) return null;
        return _loadBannerAd(ctx, androidBannerId, size);
      },
      placeholder: (context) => Container(
        height: 60,
        width: slotWidth,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(6.0),
          border: Border.all(color: Colors.grey.withOpacity(0.3)),
          color: Colors.white,
        ),
        child: const Center(
            child: Text("Fetching ad content…",
                style: TextStyle(
                    color: Colors.grey,
                    fontWeight: FontWeight.w600,
                    fontSize: 12))),
      ),
      builder: (context, bannerAd) {
        // Exactly the ad's size: a border would shrink the ad view and the SDK
        // hides banners that do not fit.
        return SizedBox(
          height: bannerAd.size.height.toDouble(),
          width: bannerAd.size.width.toDouble(),
          child: AdWidget(ad: bannerAd),
        );
      },
      );
    });
  }

  Widget getLargeBannerAd(BuildContext ctx, double width) {
    if (!SHOW_ADS) return const SizedBox();
    return _ManagedAd<BannerAd>(
      load: () => _loadBannerAd(ctx, androidBannerId, AdSize.largeBanner),
      placeholder: (context) => Container(
        height: 100,
        width: width,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(6.0),
          border: Border.all(color: Colors.grey.withOpacity(0.3)),
          color: Colors.white,
        ),
        child: const Center(
            child: Text("Fetching ad content…",
                style: TextStyle(
                    color: Colors.grey,
                    fontWeight: FontWeight.w600,
                    fontSize: 12))),
      ),
      builder: (context, bannerAd) {
        var height = bannerAd.size.height.toDouble();
        if (height < 0) height = 100;
        return Container(
          height: height,
          width: width,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(6.0),
            border: Border.all(color: Colors.grey.withOpacity(0.3)),
            color: Colors.white,
          ),
          child: AdWidget(ad: bannerAd),
        );
      },
    );
  }

  Future<BannerAd?> _loadBannerAd(
      BuildContext context, String id, AdSize adSize) async {
    final completer = Completer<BannerAd?>();
    BannerAd bannerAd = BannerAd(
      adUnitId: id,
      size: adSize,
      request: const AdRequest(),
      listener: BannerAdListener(
        onAdClicked: (Ad ad) {
          adsClickedCounter++;
          if (adsClickedCounter > ads_clicked_counter_limit)
            adsShownCounter = 1000000;
        },
        onAdLoaded: (ad) => completer.complete(ad as BannerAd),
        onAdFailedToLoad: (ad, error) {
          debugPrint("MyLog banner Ad failed to load: $error");
          ad.dispose();
          completer.complete(null);
        },
      ),
    );
    bannerAd.load();
    return completer.future;
  }

  // ── Collapsible banner ─────────────────────────────────────────────────────
  Widget getCollapsibleBannerAdWidget(String position, double width) {
    return CollapsibleBannerAdWidget(
        position, width, androidBannerIdCollapsable);
  }

  // ── Remote Config ──────────────────────────────────────────────────────────
  getShowAdsFromRemoteConfig() {
    if (remoteConfig != null) {
      _remoteShowAds = remoteConfig!.getBool("SHOW_ADS");
      show_remote_paywall = remoteConfig!.getBool("show_remote_paywall");
    }
    debugPrint("MyLog SHOW_ADS getShowAdsFromRemoteConfig = $SHOW_ADS");
  }

  /// Fetches Remote Config in the background for the values that are still
  /// remote-driven: chabbi (OpenAI key), credit amounts, SHOW_ADS and
  /// show_remote_paywall. This is called WITHOUT `await` from initialize(),
  /// so ad unit IDs / ad placement (parsed locally) and ad loading are never
  /// blocked or delayed by this network call.
  Future<void> _fetchRemoteConfigInBackground(BuildContext ctx,
      {bool? showTestAds}) async {
    log("Fetching Remote Config in background (chabbi/credits/SHOW_ADS only)");
    try {
      remoteConfig = await setupRemoteConfig();
      if (remoteConfig == null) {
        debugPrint(
            "MyLog remote config was null — loading cached chabbi/credits/SHOW_ADS");
        await _loadCachedChabbiAndCredits();
        notifyListeners();
        return;
      }

      getShowAdsFromRemoteConfig();
      // Force / optional update thresholds.
      // ignore: unawaited_futures
      UpdateService.instance.applyRemote(remoteConfig!);

      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kShowAds, _remoteShowAds);

      // ── Ad unit IDs + placement / frequency rules ──────────────────────
      await _applyRemoteAdSettings(prefs);

      // ── Store screen: which tab opens first ─────────────────────────────
      RemoteConfigService.showCreditsScreenFirst = remoteConfig!
          .getBool(RemoteConfigService.showCreditsScreenFirstKey);
      await prefs.setBool(
          _kShowCreditsFirst, RemoteConfigService.showCreditsScreenFirst);

      // ── OpenAI key (chabbi) ────────────────────────────────────────────
      final chabbi = remoteConfig!.getString('chabbi');
      if (chabbi.isNotEmpty) {
        await prefs.setString(_kChabbi, chabbi);
        debugPrint("MyLog chabbi fetched and cached from Remote Config");
      }

      // ── Credits per subscription cycle ──────────────────────────────────
      final weeklyCredits = remoteConfig!.getInt('weekly_credits_per_cycle');
      final monthlyCredits = remoteConfig!.getInt('monthly_credits_per_cycle');
      final yearlyCredits = remoteConfig!.getInt('yearly_credits_per_cycle');
      if (weeklyCredits > 0) {
        await prefs.setInt(_kWeeklyCredits, weeklyCredits);
      }
      if (monthlyCredits > 0) {
        await prefs.setInt(_kMonthlyCredits, monthlyCredits);
      }
      if (yearlyCredits > 0) {
        await prefs.setInt(_kYearlyCredits, yearlyCredits);
      }
      debugPrint(
          "MyLog Remote Config (background) applied: SHOW_ADS=$SHOW_ADS show_remote_paywall=$show_remote_paywall w=$weeklyCredits m=$monthlyCredits y=$yearlyCredits");
      notifyListeners();
    } catch (e) {
      debugPrint("MyLog Remote Config background fetch ERROR = $e");
      await _loadCachedChabbiAndCredits();
      notifyListeners();
    }
  }

  /// Loads the last-known SHOW_ADS flag from SharedPreferences so the app
  /// works fully offline. chabbi/credits already fall back to
  /// RemoteConfigService's own cached-value + AppConstants defaults.
  Future<void> _loadCachedChabbiAndCredits() async {
    final prefs = await SharedPreferences.getInstance();
    _remoteShowAds = prefs.getBool(_kShowAds) ?? _remoteShowAds;
    debugPrint("MyLog Loaded cached SHOW_ADS from SharedPreferences (offline)");
  }

  Future<FirebaseRemoteConfig> setupRemoteConfig() async {
    final remoteConfig = FirebaseRemoteConfig.instance;
    await remoteConfig.setConfigSettings(
      RemoteConfigSettings(
        fetchTimeout: const Duration(seconds: 5),
        // 30 s in debug for quick testing; 1 h in release (avoids fetch
        // throttling and keeps usage inside Remote Config's free tier).
        minimumFetchInterval:
            kReleaseMode ? const Duration(hours: 1) : const Duration(seconds: 30),
      ),
    );
    // In-app defaults = the bundled values, so getString() never returns ''.
    await remoteConfig.setDefaults(const {
      _rcRealAds: _kLocalRealAdsJson,
      _rcAdsConfig: _kLocalAdsConfigJson,
      'SHOW_ADS': true,
      'show_remote_paywall': false,
      // Force / optional update (0 = off). See UpdateService.
      UpdateService.minVersionKey: 0,
      UpdateService.latestVersionKey: 0,
      RemoteConfigService.showCreditsScreenFirstKey:
          RemoteConfigService.showCreditsScreenFirstDefault,
    });
    try {
      await remoteConfig.fetchAndActivate();
    } catch (e) {
      debugPrint("MyLog Remote Config fetch failed: $e");
    }
    return remoteConfig;
  }

  // ── Main ad widget dispatcher ─────────────────────────────────────────────
  /// Call once per screen and keep the result: each call is a new ad slot.
  /// The slot keeps its loaded ad when it moves in a list or scrolls away.
  Widget getAdWidget(int type) {
    if (!SHOW_ADS || type == NO_AD) return const SizedBox();
    return KeepAliveAdSlot(key: GlobalKey(), child: _buildAdWidget(type));
  }

  Widget _buildAdWidget(int type) {
    final context = navigatorKey.currentContext;
    if (context == null) return const SizedBox();
    final double width =
        MediaQuery.of(context).size.width.truncate().toDouble();
    if (type == FULL_BANNER_AD) {
      return getFullBannerAd(context, width);
    } else if (type == LARGE_BANNER_AD) {
      return getLargeBannerAd(context, width);
    } else if (type == COLLAPSABLE_BANNER_AD_TOP) {
      return CollapsibleBannerAdWidget(
          "top", width, androidBannerIdCollapsable);
    } else if (type == COLLAPSABLE_BANNER_AD_BOTTOM) {
      return CollapsibleBannerAdWidget(
          "bottom", width, androidBannerIdCollapsable);
    } else if (type == SMALL_NATIVE_AD) {
      if (Platform.isAndroid) {
        return getCustomNativeAdWidget(context, width);
      }
      return getSmallNativeAdWidget(context, width, false, false);
    } else if (type == MEDIUM_NATIVE_AD) {
      return getMediumNativeAdWidget(context, width, false, false);
    } else {
      debugPrint("MyLog SizedBox returned in getAdWidget (NO_AD type=$type)");
      return const SizedBox();
    }
  }

  static AdsProvider getProvider() {
    return Provider.of<AdsProvider>(
      navigatorKey.currentContext!,
      listen: false,
    );
  }
}

// ─── CollapsibleBannerAdWidget ────────────────────────────────────────────────
class CollapsibleBannerAdWidget extends StatefulWidget {
  final String? bannerType;
  final double width;
  final String adId;

  const CollapsibleBannerAdWidget(this.bannerType, this.width, this.adId,
      {super.key});

  @override
  State<CollapsibleBannerAdWidget> createState() =>
      _CollapsibleBannerAdWidgetState();
}

class _CollapsibleBannerAdWidgetState extends State<CollapsibleBannerAdWidget> {
  bool isCollapsibleBannerAdFailed = false;
  bool isCollapsibleBannerAdLoaded = false;
  BannerAd? _bannerAd;

  Future<void> _setCollapsibleBannerAd() async {
    final size = await AdSize.getCurrentOrientationAnchoredAdaptiveBannerAdSize(
      widget.width.truncate(),
    );
    if (size == null) return;

    AdRequest adRequest = widget.bannerType != null
        ? AdRequest(extras: {"collapsible": widget.bannerType!})
        : const AdRequest();

    _bannerAd = BannerAd(
      adUnitId: widget.adId,
      request: adRequest,
      size: size,
      listener: BannerAdListener(
        onAdLoaded: (ad) {
          if (mounted) setState(() => isCollapsibleBannerAdLoaded = true);
        },
        onAdFailedToLoad: (ad, err) {
          if (mounted) setState(() => isCollapsibleBannerAdFailed = true);
          _bannerAd = null;
          ad.dispose();
        },
        onAdClicked: (Ad ad) {
          AdsProvider.getProvider().adsClickedCounter++;
          if (AdsProvider.getProvider().adsClickedCounter >
              AdsProvider.getProvider().ads_clicked_counter_limit) {
            AdsProvider.getProvider().adsShownCounter = 1000000;
          }
        },
      ),
    )..load();
  }

  @override
  void initState() {
    super.initState();
    if (AdsProvider.SHOW_ADS) {
      _setCollapsibleBannerAd();
    } else {
      setState(() => isCollapsibleBannerAdFailed = true);
    }
  }

  @override
  void dispose() {
    _bannerAd?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_bannerAd != null && isCollapsibleBannerAdLoaded) {
      return Container(
        width: _bannerAd!.size.width.toDouble(),
        height: _bannerAd!.size.height.toDouble(),
        color: Colors.transparent,
        child: AdWidget(ad: _bannerAd!),
      );
    }
    if (isCollapsibleBannerAdFailed) return const SizedBox();
    return Container(
      height: 70,
      width: widget.width,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(6.0),
        border: Border.all(color: Colors.grey.withOpacity(0.3)),
        color: Colors.white,
      ),
      child: const Center(
        child: Text("Fetching ad content…",
            style: TextStyle(
                fontSize: 12, color: Colors.grey, fontWeight: FontWeight.w600)),
      ),
    );
  }
}

// ─── AppOpenAdManager ─────────────────────────────────────────────────────────
class AppOpenAdManager {
  AppOpenAd? _appOpenAd;
  String id;
  bool appGoneInBackGround = false;
  static bool showAppOpenAd = true;

  AppOpenAdManager(this.id);

  void dispose() {
    _appOpenAd?.dispose();
    _appOpenAd = null;
    appGoneInBackGround = false;
  }

  void loadAndShowApOpenAd(Function? functionToCall, {String? adID}) {
    if (!AdsProvider.SHOW_ADS) {
      if (functionToCall != null) functionToCall();
      return;
    }
    if (!showAppOpenAd || !appGoneInBackGround) return;

    if (_appOpenAd == null) {
      loadApOpenAd(functionToCall, adId: adID, showAdAfterLoading: true);
    } else {
      //Timer(const Duration(seconds: 2), () async {
        showAppOpenAdIfAvailable(functionToCall);
     // });
    }
  }

  void loadApOpenAd(Function? functionToCall,
      {String? adId, bool showAdAfterLoading = false}) {
    if (!AdsProvider.SHOW_ADS) {
      if (functionToCall != null) functionToCall();
      return;
    }
    if (_appOpenAd == null) {
      AppOpenAd.load(
        adUnitId: adId ?? id,
        request: const AdRequest(),
        adLoadCallback: AppOpenAdLoadCallback(
          onAdLoaded: (ad) {
            debugPrint("MyLog _appOpenAd loaded");
            _appOpenAd = ad;
            if (showAdAfterLoading) showAppOpenAdIfAvailable(functionToCall);
          },
          onAdFailedToLoad: (error) {
            debugPrint("MyLog _appOpenAd error : $error");
            appGoneInBackGround = false;
            _appOpenAd = null;
            if (showAdAfterLoading && functionToCall != null) functionToCall();
          },
        ),
      );
    }
  }

  void showAppOpenAdIfAvailable(Function? functionToCall) {
    if (_appOpenAd == null) return;
    _appOpenAd!.fullScreenContentCallback = FullScreenContentCallback(
      onAdShowedFullScreenContent: (ad) {},
      onAdDismissedFullScreenContent: (ad) {
        ad.dispose();
        _appOpenAd = null;
        if (functionToCall != null) functionToCall();
      },
      onAdFailedToShowFullScreenContent: (ad, error) {
        _appOpenAd = null;
        ad.dispose();
        if (functionToCall != null) functionToCall();
      },
    );
    try {
      if (appGoneInBackGround) {
        _appOpenAd!.show();
        appGoneInBackGround = false;
      }
    } catch (e) {
      debugPrint("MyLog AppOpenAd show ERROR: $e");
    }
  }
}

// ─── ConsentManager ───────────────────────────────────────────────────────────
class ConsentManager {
  static Future<void> gatherConsent({
    String? testDeviceHashedId,
    bool forceTestEEA = false,
  }) async {
    final params = ConsentRequestParameters();
    if (testDeviceHashedId != null) {
      params.consentDebugSettings = ConsentDebugSettings(
        debugGeography: forceTestEEA
            ? DebugGeography.debugGeographyEea
            : DebugGeography.debugGeographyDisabled,
        testIdentifiers: [testDeviceHashedId],
      );
    }
    final completer = Completer<void>();
    ConsentInformation.instance.requestConsentInfoUpdate(
      params,
      () async {
        if (await ConsentInformation.instance.isConsentFormAvailable()) {
          final formCompleter = Completer<void>();
          ConsentForm.loadAndShowConsentFormIfRequired((FormError? formError) {
            if (formError != null) {
              debugPrint(
                  'Form error: ${formError.errorCode} - ${formError.message}');
            }
            formCompleter.complete();
          });
          await formCompleter.future;
        }
        completer.complete();
      },
      (FormError error) {
        debugPrint('UMP consent error: ${error.errorCode} - ${error.message}');
        completer.complete();
      },
    );
    return completer.future;
  }

  static Future<bool> canRequestAds() async {
    return await ConsentInformation.instance.canRequestAds();
  }

  /// True when the user is in a region where UMP requires a permanent
  /// "Privacy options" entry point (EEA / UK / Switzerland).
  static Future<bool> isPrivacyOptionsRequired() async {
    return await ConsentInformation.instance
            .getPrivacyOptionsRequirementStatus() ==
        PrivacyOptionsRequirementStatus.required;
  }

  static Future<void> showPrivacyOptionsForm() async {
    final completer = Completer<void>();
    ConsentForm.showPrivacyOptionsForm((FormError? formError) {
      if (formError != null) {
        debugPrint(
            'Privacy form error: ${formError.errorCode} - ${formError.message}');
      }
      completer.complete();
    });
    return completer.future;
  }

  static Future<void> resetConsent() async {
    await ConsentInformation.instance.reset();
  }
}

// ─── AppLifecycleReactor ──────────────────────────────────────────────────────
class AppLifecycleReactor extends StatefulWidget {
  final Widget child;

  const AppLifecycleReactor({required this.child, super.key});

  @override
  State<AppLifecycleReactor> createState() => _AppLifecycleReactorState();
}

class _AppLifecycleReactorState extends State<AppLifecycleReactor>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // App-open ads are shown on return to the app ONLY after a long absence.
  // Short trips out of the app (gallery / camera picker, share sheet, Play
  // billing, an ad's landing page, notification shade) must never trigger
  // one — those were a major source of accidental clicks.
  static const Duration _minBackgroundTime = Duration(minutes: 30);
  static const Duration _minGapBetweenAppOpenAds = Duration(hours: 1);
  static DateTime? _hiddenAt;
  static DateTime? _lastAppOpenShownAt;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final manager = AdsProvider.getProvider().appOpenAdManager;
    if (state == AppLifecycleState.hidden) {
      _hiddenAt = DateTime.now();
      manager?.appGoneInBackGround = true;
      return;
    }
    if (state != AppLifecycleState.resumed) return;

    final now = DateTime.now();
    final longAbsence = _hiddenAt != null &&
        now.difference(_hiddenAt!) >= _minBackgroundTime;
    final capOk = _lastAppOpenShownAt == null ||
        now.difference(_lastAppOpenShownAt!) >= _minGapBetweenAppOpenAds;
    _hiddenAt = null;

    if (AdsProvider.SHOW_ADS && longAbsence && capOk) {
      _lastAppOpenShownAt = now;
      manager?.loadAndShowApOpenAd(null);
    } else {
      manager?.appGoneInBackGround = false;
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}


// ─── KeepAliveAdSlot ──────────────────────────────────────────────────────────
/// Preserves an ad slot's state so its ad is loaded only once per screen.
/// The GlobalKey given by getAdWidget() lets the slot change position when
/// cards appear above it; the keep-alive stops lists from discarding it when
/// it scrolls out of view.
class KeepAliveAdSlot extends StatefulWidget {
  final Widget child;
  const KeepAliveAdSlot({required this.child, super.key});

  @override
  State<KeepAliveAdSlot> createState() => _KeepAliveAdSlotState();
}

class _KeepAliveAdSlotState extends State<KeepAliveAdSlot>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

// ─── _ManagedAd ───────────────────────────────────────────────────────────────
/// Loads a banner / native ad ONCE per widget lifetime and disposes it when
/// the widget leaves the tree. Replaces the old FutureBuilder, which never
/// disposed its ads (memory leak, and an ad that finished loading after the
/// screen was closed was still counted as a matched-but-unshown request).
class _ManagedAd<T extends Ad> extends StatefulWidget {
  final T? Function()? takePreloaded;
  final Future<T?> Function() load;
  final WidgetBuilder placeholder;
  final Widget Function(BuildContext, T) builder;

  const _ManagedAd({
    required this.load,
    required this.placeholder,
    required this.builder,
    this.takePreloaded,
    super.key,
  });

  @override
  State<_ManagedAd<T>> createState() => _ManagedAdState<T>();
}

class _ManagedAdState<T extends Ad> extends State<_ManagedAd<T>> {
  T? _ad;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    final preloaded = widget.takePreloaded?.call();
    if (preloaded != null) {
      _ad = preloaded;
    } else {
      widget.load().then((ad) {
        if (!mounted) {
          ad?.dispose(); // screen closed before the ad arrived
          return;
        }
        setState(() {
          _ad = ad;
          _failed = ad == null;
        });
      });
    }
  }

  @override
  void dispose() {
    _ad?.dispose();
    _ad = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) return const SizedBox();
    final ad = _ad;
    if (ad == null) return widget.placeholder(context);
    return widget.builder(context, ad);
  }
}
