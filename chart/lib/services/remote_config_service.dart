import 'package:shared_preferences/shared_preferences.dart';

// SharedPreferences keys (mirrored from AdsProvider for read access)
const String _kChabbi        = 'rc_chabbi';
const String _kWeeklyCredits = 'rc_weekly_credits';
const String _kMonthlyCredits= 'rc_monthly_credits';
const String _kYearlyCredits = 'rc_yearly_credits';

/// Provides access to Remote Config values that were fetched and cached by
/// AdsProvider.initRemoteConfig(). Falls back to AppConstants hardcoded
/// defaults when no internet has been available yet.
class RemoteConfigService {
  RemoteConfigService._();
  static final RemoteConfigService instance = RemoteConfigService._();

  /// Remote Config key: which tab the merged Store screen opens on.
  /// true  → "Credits" tab pre-selected
  /// false → "Subscription" tab pre-selected
  static const String showCreditsScreenFirstKey = 'showCreditsScreenFirst';

  /// Default used until Remote Config has been fetched once (also set as the
  /// Remote Config in-app default). Credits first: credit packs are what
  /// currently sell.
  static const bool showCreditsScreenFirstDefault = true;

  /// Current value, readable synchronously when the Store screen opens.
  /// Loaded from the SharedPreferences cache at startup and refreshed after
  /// each Remote Config fetch (see AdsProvider).
  static bool showCreditsScreenFirst = showCreditsScreenFirstDefault;

  /// Returns the OpenAI API key (chabbi).
  /// Priority: SharedPreferences cache → AppConstants.chabbi (compile-time fallback).
  Future<String> getChabbi(String fallback) async {
    final prefs = await SharedPreferences.getInstance();
    final cached = prefs.getString(_kChabbi);
    if (cached != null && cached.isNotEmpty) return cached;
    return fallback;
  }

  /// Returns weeklyCreditsPerCycle from Remote Config cache.
  Future<int> getWeeklyCredits(int fallback) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(_kWeeklyCredits) ?? fallback;
  }

  /// Returns monthlyCreditsPerCycle from Remote Config cache.
  Future<int> getMonthlyCredits(int fallback) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(_kMonthlyCredits) ?? fallback;
  }

  /// Returns yearlyCreditsPerCycle from Remote Config cache.
  Future<int> getYearlyCredits(int fallback) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(_kYearlyCredits) ?? fallback;
  }
}
