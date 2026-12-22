import 'dart:async';
import 'dart:ui' show PlatformDispatcher;

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import 'core/constants/app_constants.dart';
import 'core/navigation/ad_navigator_observer.dart';
import 'core/theme/app_theme.dart';
import 'features/providers.dart';
import 'features/splash/splash_screen.dart';
import 'providers/ads_provider.dart';
import 'services/alerts_background.dart';
import 'services/alerts_service.dart';
import 'services/analytics_service.dart';
import 'services/screen_tracker.dart';
import 'services/subscription_service.dart';
import 'services/update_service.dart';
import 'widgets/update_gate.dart';

final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // ── Logging ───────────────────────────────────────────────────────────────
  // All app logging goes through debugPrint, which is silenced in release
  // builds so nothing (API responses, IDs, purchase details) reaches logcat.
  if (kReleaseMode) {
    debugPrint = (String? message, {int? wrapWidth}) {};
  }

  // Edge-to-edge (Android 15+ enforces it for targetSdk 35+). We no longer
  // set status / navigation bar colours (deprecated APIs flagged by Play);
  // only the icon brightness is controlled, in AiChartAnalyzerApp.build().
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  unawaited(SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]));

  // ── Firebase + Crashlytics ────────────────────────────────────────────────
  await Firebase.initializeApp();
  // Report Flutter framework errors and uncaught async errors to Crashlytics
  // (previously only native Android crashes were captured).
  await FirebaseCrashlytics.instance
      .setCrashlyticsCollectionEnabled(!kDebugMode);
  // google_fonts downloads Inter on first use; a dropped connection throws
  // "Failed to load font". The text falls back to the default font and retries
  // next launch, so it is neither a crash nor worth reporting.
  bool isFontFetchNoise(Object error) =>
      error.toString().contains('Failed to load font');
  FlutterError.onError = (details) {
    if (isFontFetchNoise(details.exception)) return;
    FirebaseCrashlytics.instance.recordFlutterError(details);
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    if (!isFontFetchNoise(error)) {
      FirebaseCrashlytics.instance.recordError(error, stack, fatal: false);
    }
    return true;
  };

  // ── Providers ─────────────────────────────────────────────────────────────
  final themeProvider        = ThemeProvider();
  final historyProvider      = HistoryProvider();
  final analysisProvider     = AnalysisProvider();
  final liveChartProvider    = LiveChartProvider();
  final subscriptionProvider = SubscriptionProvider();
  final alertsProvider       = AlertsProvider();
  final adsProvider          = AdsProvider();

  // Wire callbacks
  analysisProvider.onAnalysisComplete = () => historyProvider.load();

  // ── First frame ASAP (ANR fix) ────────────────────────────────────────────
  // Previously RevenueCat setup, notification setup, the subscription refresh
  // and the alerts load were all awaited BEFORE runApp(), so the window had
  // no focused content for several seconds on slow devices/networks — the
  // "Input dispatching timed out (No focused window)" ANRs in Play vitals.
  // Now the UI starts immediately and these run in the background. The
  // splash screen already refreshes the subscription before navigating.
  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: themeProvider),
        ChangeNotifierProvider.value(value: historyProvider),
        ChangeNotifierProvider.value(value: analysisProvider),
        ChangeNotifierProvider.value(value: liveChartProvider),
        ChangeNotifierProvider.value(value: subscriptionProvider),
        ChangeNotifierProvider.value(value: alertsProvider),
        ChangeNotifierProvider.value(value: adsProvider),
      ],
      child: const AiChartAnalyzerApp(),
    ),
  );

  unawaited(_initServicesInBackground(subscriptionProvider, alertsProvider));
}

Future<void> _initServicesInBackground(
  SubscriptionProvider subscriptionProvider,
  AlertsProvider alertsProvider,
) async {
  try {
    await Future.wait([
      SubscriptionService.instance.init(),
      // Creates the notification channel (no permission prompt here — that
      // is asked on the Alerts screen) so alerts can be shown from the start.
      AlertsService.instance.init(requestPermission: false),
      AlertsBackground.initialize(),
    ]);
    await Future.wait([
      subscriptionProvider.refresh(),
      alertsProvider.load(),
    ]);
    AnalyticsService.instance.setUserTier(subscriptionProvider.isPro);
  } catch (e, st) {
    debugPrint('MyLog background init failed: $e');
    FirebaseCrashlytics.instance.recordError(e, st);
  }
}

class AiChartAnalyzerApp extends StatefulWidget {
  const AiChartAnalyzerApp({super.key});

  @override
  State<AiChartAnalyzerApp> createState() => _AiChartAnalyzerAppState();
}

class _AiChartAnalyzerAppState extends State<AiChartAnalyzerApp> {
  Timer? _alertTimer;

  @override
  void initState() {
    super.initState();

    // Poll alerts every 60 seconds while app is in foreground
    _alertTimer = Timer.periodic(const Duration(seconds: 60), (_) {
      if (mounted) context.read<AlertsProvider>().checkAlerts();
    });

    // Force-update: load installed build + cached Remote Config thresholds
    // (the fresh values are applied by AdsProvider after its RC fetch).
    unawaited(UpdateService.instance.init());

    // Initialize AdsProvider: gathers consent, fetches Remote Config,
    // and loads the first interstitial / app-open ad.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      AdsProvider.getProvider()
          // Test ads in debug/profile builds only; release builds always use
          // the real AdMob ad unit IDs.
          .initialize(navigatorKey.currentContext!, showTestAds: !kReleaseMode)
          .then((_) {
        // Ads are preloaded inside initialize() only if consent allows it.
        // (The old "loadAdsOnStart" fallback loaded ads even when consent
        // was not obtained — removed.)
        debugPrint("MyLog Got Response from AdsProvider");
      });
    });
  }

  @override
  void dispose() {
    _alertTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = context.watch<ThemeProvider>().isDark;

    // Only icon brightness — no bar colours (deprecated on Android 15+;
    // the app draws edge-to-edge behind transparent system bars).
    SystemChrome.setSystemUIOverlayStyle(SystemUiOverlayStyle(
      statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
      statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
      systemNavigationBarIconBrightness:
          isDark ? Brightness.light : Brightness.dark,
    ));

    return AppLifecycleReactor(
      child: MaterialApp(
        title: AppConstants.appName,
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light,
        darkTheme: AppTheme.dark,
        themeMode: isDark ? ThemeMode.dark : ThemeMode.light,
        navigatorKey: navigatorKey,
        // Interstitial counter (every 3rd screen change, forward or back) and
        // screen analytics (enter / exit / time on screen) both watch every
        // page route.
        navigatorObservers: [AdNavigatorObserver(), ScreenTracker.instance],
        // Observes taps and scroll depth on every screen for analytics.
        builder: (context, child) => UpdateGate(
          child: ScreenInteractionListener(
            child: child ?? const SizedBox.shrink(),
          ),
        ),
        home: const SplashScreen(),
      ),
    );
  }
}
