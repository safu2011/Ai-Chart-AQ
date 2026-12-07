import 'package:firebase_analytics/firebase_analytics.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/widgets.dart';

import 'screen_tracker.dart';

/// Central Firebase Analytics wrapper.
///
/// Every call is fire-and-forget and fully guarded: analytics can never throw
/// into, delay or alter app behaviour.
///
/// Event naming: snake_case, ≤ 40 chars, parameters ≤ 100 chars. Events are
/// grouped so GA4 *Funnel exploration* can be built directly from them —
/// see docs/analytics_events.md in the project for the full map and the
/// suggested funnels.
///
/// Purchases: Google Play purchases are already logged automatically by the
/// Firebase SDK as `in_app_purchase` (with value + currency), which is the
/// event imported into Google Ads. The old custom `purchase` event duplicated
/// that revenue in GA4, so it is no longer sent — the purchase funnel uses
/// `purchase_started` / `purchase_success` / `purchase_cancelled` /
/// `purchase_failed` instead (no revenue values, so nothing double-counts).
class AnalyticsService {
  static final AnalyticsService instance = AnalyticsService._();
  AnalyticsService._();

  FirebaseAnalytics get _fa => FirebaseAnalytics.instance;

  /// Resets the analytics app-instance ID and clears collected analytics
  /// data on the device (used by "Delete my data").
  Future<void> resetData() async {
    try {
      await _fa.resetAnalyticsData();
    } catch (e) {
      debugPrint('MyLog analytics reset failed: $e');
    }
  }

  /// Where the image currently being analysed came from
  /// (gallery | camera | share | file | retry | sample). Set when the image is picked.
  String currentImageSource = 'unknown';

  // ── Core helpers ──────────────────────────────────────────────────────────

  Future<void> logEvent(String name, [Map<String, Object?>? params]) async {
    try {
      final clean = <String, Object>{};
      params?.forEach((k, v) {
        if (v == null) return;
        if (v is String) {
          clean[k] = v.length > 100 ? v.substring(0, 100) : v;
        } else if (v is bool) {
          clean[k] = v ? 1 : 0; // GA4 params must be String or num
        } else if (v is num) {
          clean[k] = v;
        } else {
          clean[k] = v.toString();
        }
      });
      await _fa.logEvent(name: name, parameters: clean.isEmpty ? null : clean);
    } catch (e) {
      debugPrint('MyLog analytics "$name" failed: $e');
    }
  }

  /// Names the screen the caller is on. Call from initState with the State's
  /// `context`: the name is bound to the screen's route so [ScreenTracker]
  /// can log enter / exit / time-on-screen (also when the user comes BACK to
  /// it). Without a context it only logs the Firebase screen_view.
  ///
  /// Flutter renders every screen inside one Android activity, so without
  /// this GA4 shows everything as "MainActivity".
  Future<void> logScreen(String screenName, [BuildContext? context]) async {
    if (context == null) {
      await rawScreenView(screenName);
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      try {
        final route = context.mounted ? ModalRoute.of(context) : null;
        ScreenTracker.instance.bind(route, screenName);
      } catch (e) {
        debugPrint('MyLog analytics bind "$screenName" failed: $e');
        rawScreenView(screenName);
      }
    });
  }

  /// The plain Firebase screen_view (used by ScreenTracker on every enter).
  Future<void> rawScreenView(String screenName) async {
    try {
      await _fa.logScreenView(
          screenName: screenName, screenClass: screenName);
    } catch (e) {
      debugPrint('MyLog analytics screen "$screenName" failed: $e');
    }
  }

  /// Generic button / card tap on the current screen. Use for every main
  /// call-to-action so GA4 funnels can show which element leads onward.
  void cta(String element, [Map<String, Object?>? extra]) => logEvent('cta_tap', {
        'screen': ScreenTracker.instance.currentScreen,
        'element': element,
        ...?extra,
      });

  /// User property for segmenting every report by free vs Pro.
  Future<void> setUserTier(bool isPro) async {
    try {
      await _fa.setUserProperty(name: 'user_tier', value: isPro ? 'pro' : 'free');
    } catch (_) {}
  }

  // ── Onboarding ────────────────────────────────────────────────────────────
  void onboardingStart() => logEvent('onboarding_start');
  void onboardingComplete({required bool skipped, int? stepReached}) =>
      logEvent(skipped ? 'onboarding_skip' : 'onboarding_complete',
          {'step': stepReached});
  void getStartedTap({required bool firstLaunch}) =>
      logEvent('get_started_tap', {'first_launch': firstLaunch});

  // ── Rewarded ads → credits ────────────────────────────────────────────────
  void rewardedOfferView(String source) =>
      logEvent('rewarded_offer_view', {'source': source});
  void rewardedAdRequested(String source) =>
      logEvent('rewarded_ad_requested', {'source': source});
  void rewardedAdCompleted({required int adsWatched, required bool granted}) =>
      logEvent('rewarded_ad_completed',
          {'ads_watched': adsWatched, 'credit_granted': granted});
  void rewardedAdUnavailable(String reason) =>
      logEvent('rewarded_ad_unavailable', {'reason': reason});
  void rewardedAdClosedEarly() => logEvent('rewarded_ad_closed_early');
  void rewardedCapReached() => logEvent('rewarded_cap_reached');

  // ── Sample chart (first-run offer) ────────────────────────────────────────
  void sampleChartOffered() => logEvent('sample_chart_offered');
  void sampleChartAccepted() => logEvent('sample_chart_accepted');
  void sampleChartDismissed() => logEvent('sample_chart_dismissed');

  // ── Core analysis funnel ──────────────────────────────────────────────────
  /// source: gallery | camera | share | file
  void imageSourceSelected(String source) =>
      logEvent('image_source_selected', {'source': source});
  void imageSelected(String source) =>
      logEvent('image_selected', {'source': source});
  void imagePickCancelled(String source) =>
      logEvent('image_pick_cancelled', {'source': source});
  void analysisStarted(String source) =>
      logEvent('analysis_started', {'source': source});
  void analysisSuccess({
    required String assetType,
    required String sentiment,
    required String creditSource,
    required int durationMs,
    required bool invalidImage,
  }) =>
      logEvent('analysis_success', {
        'asset_type': assetType,
        'sentiment': sentiment,
        'credit_source': creditSource,
        'duration_ms': durationMs,
        'invalid_image': invalidImage,
      });
  void analysisFailed({required String reason, required int durationMs}) =>
      logEvent('analysis_failed', {'reason': reason, 'duration_ms': durationMs});
  void analysisNoCredits({required bool isPro}) =>
      logEvent('analysis_no_credits', {'is_pro': isPro});
  void resultShare() => logEvent('result_share');
  void resultReportOpened() => logEvent('result_report_open');
  void resultReported(String reason) =>
      logEvent('result_report_sent', {'reason': reason});
  void outOfCredits(String where) =>
      logEvent('out_of_credits', {'where': where});

  // ── Monetisation funnel ───────────────────────────────────────────────────
  /// Merged Store screen opened. initial_tab: credits | subscription
  /// (decided by Remote Config showCreditsScreenFirst).
  void storeView(String source, String initialTab) => logEvent(
      'store_view', {'source': source, 'initial_tab': initialTab});
  /// User switched tabs inside the Store screen.
  void storeTabSelected(String tab) =>
      logEvent('store_tab_selected', {'tab': tab});
  /// source: home | settings | analysis_result | credits_badge | launch | ...
  void paywallView(String source) =>
      logEvent('paywall_view', {'source': source});
  void paywallPlanSelected(String plan) =>
      logEvent('paywall_plan_selected', {'plan': plan});
  void creditPacksView(String source) =>
      logEvent('credit_packs_view', {'source': source});
  void creditPackSelected(String productId) =>
      logEvent('credit_pack_selected', {'product_id': productId});
  /// type: subscription | credit_pack
  void purchaseStarted(String type, String productId) => logEvent(
      'purchase_started', {'type': type, 'product_id': productId});
  void purchaseSuccess(String type, String productId) => logEvent(
      'purchase_success', {'type': type, 'product_id': productId});
  void purchaseCancelled(String type, String productId) => logEvent(
      'purchase_cancelled', {'type': type, 'product_id': productId});
  void purchaseFailed(String type, String productId, String error) =>
      logEvent('purchase_failed',
          {'type': type, 'product_id': productId, 'error': error});
  void restoreStarted() => logEvent('restore_started');
  void restoreCompleted({required bool isPro}) =>
      logEvent('restore_completed', {'is_pro': isPro});
  void restoreFailed(String error) =>
      logEvent('restore_failed', {'error': error});

  // ── Live chart ────────────────────────────────────────────────────────────
  void pairSelected(String pair) => logEvent('chart_pair_selected', {'pair': pair});
  void timeframeSelected(String interval) =>
      logEvent('chart_timeframe_selected', {'interval': interval});
  void favoriteToggled(String pair, bool nowFavorite) => logEvent(
      'chart_favorite_toggled', {'pair': pair, 'favorite': nowFavorite});

  // ── Price alerts ──────────────────────────────────────────────────────────
  void alertCreated(String pair, String condition) => logEvent(
      'alert_created', {'pair': pair, 'condition': condition});
  void alertDeleted() => logEvent('alert_deleted');
  void alertToggled(bool active) =>
      logEvent('alert_toggled', {'active': active});
  void analysisFeedback({required bool helpful, required String assetType}) =>
      logEvent('analysis_feedback',
          {'helpful': helpful ? 1 : 0, 'asset_type': assetType});

  void notificationPermission(bool granted) =>
      logEvent('notification_permission', {'granted': granted});

  // ── History ───────────────────────────────────────────────────────────────
  void historyItemOpen() => logEvent('history_item_open');
  void historyItemDelete() => logEvent('history_item_delete');
  void historyCleared() => logEvent('history_cleared');

  // ── Settings / misc ───────────────────────────────────────────────────────
  void themeChanged(bool dark) =>
      logEvent('theme_changed', {'mode': dark ? 'dark' : 'light'});
  void guideOpened(String source) =>
      logEvent('guide_opened', {'source': source});
  void ratePromptShown(String type) =>
      logEvent('rate_prompt_shown', {'type': type});
  void rateTap(String source) => logEvent('rate_tap', {'source': source});
  void privacyOptionsOpened() => logEvent('privacy_options_opened');
  void exitConfirmed() => logEvent('exit_confirmed');
}
