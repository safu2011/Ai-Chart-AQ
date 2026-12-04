import 'package:flutter/material.dart';

import '../../main.dart' show navigatorKey;
import '../../providers/ads_provider.dart';

/// Feeds screen changes into the interstitial frequency counter.
///
/// To keep ads at natural break points (and to cut accidental clicks):
///   - only FORWARD navigation (push / replace) counts — going back never
///     triggers an interstitial,
///   - opening a purchase screen (paywall / credit packs) never triggers one,
///   - AdsProvider still enforces the counter limit (5 screen changes), the
///     120-second minimum gap, the per-session cap and the click cap.
///   - Pro users never get ads (AdsProvider.SHOW_ADS is false for them).
///
/// Only full-screen page routes are counted. Dialogs, bottom sheets and menus
/// (PopupRoutes) are ignored, as is the very first route (splash).
class AdNavigatorObserver extends NavigatorObserver {
  /// Route names given to routes that open the merged StoreScreen
  /// (Credits + Subscription tabs). Both are kept for existing call sites.
  static const String paywallRouteName = '/paywall';

  static const String creditPacksRouteName = '/credit-packs';

  static const Set<String> _noAdRoutes = {
    paywallRouteName,
    creditPacksRouteName,
  };

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute == null) return; // initial route (splash)
    if (route is! PageRoute) return;
    if (_noAdRoutes.contains(route.settings.name)) return;
    _checkAd();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (oldRoute == null || newRoute is! PageRoute) return;
    if (_noAdRoutes.contains(newRoute.settings.name)) return;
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
