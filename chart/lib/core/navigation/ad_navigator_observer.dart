import 'package:flutter/material.dart';

import '../../main.dart' show navigatorKey;
import '../../providers/ads_provider.dart';

/// Feeds screen changes into the interstitial frequency counter.
///
/// EVERY full-screen navigation counts, forward (push / replace) AND
/// backward (pop). AdsProvider shows an interstitial on every 3rd one
/// (`userInteractionCounterLimit` in the Remote Config "Ads_configuration"),
/// subject to its minimum gap (`interstital_timer_in_seconds`), the
/// per-session cap and the click cap. Pro users never get ads
/// (AdsProvider.SHOW_ADS is false for them).
///
/// Never counted (and never a trigger):
///   - the purchase screens (paywall / credit packs) and the exit screen,
///     in either direction,
///   - dialogs, bottom sheets and menus (PopupRoutes),
///   - non-opaque overlay pages (e.g. the fullscreen chart),
///   - the very first route (splash).
class AdNavigatorObserver extends NavigatorObserver {
  /// Route names given to routes that open the merged StoreScreen
  /// (Credits + Subscription tabs). Both are kept for existing call sites.
  static const String paywallRouteName = '/paywall';

  static const String creditPacksRouteName = '/credit-packs';

  /// The "are you sure you want to exit" screen.
  static const String exitRouteName = '/exit';

  static const Set<String> _noAdRoutes = {
    paywallRouteName,
    creditPacksRouteName,
    exitRouteName,
  };

  static bool _countable(Route<dynamic>? r) =>
      r is PageRoute && r.opaque && !_noAdRoutes.contains(r.settings.name);

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute == null) return; // initial route (splash)
    if (!_countable(route)) return;
    _checkAd();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (oldRoute == null || !_countable(newRoute)) return;
    _checkAd();
  }

  /// Going back counts too. The route being closed decides: leaving a
  /// purchase / exit screen never triggers an ad.
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute == null) return;
    if (!_countable(route)) return;
    _checkAd();
  }

  void _checkAd() {
    if (!AdsProvider.SHOW_ADS) return;
    // Defer to after the frame so we never trigger an ad in the middle of the
    // navigator's own build/transition setup.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (navigatorKey.currentContext == null) return;
      AdsProvider.getProvider().loadAndShowInterstitialAd(() {});
    });
  }
}
