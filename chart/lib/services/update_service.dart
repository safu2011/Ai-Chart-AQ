import 'package:firebase_remote_config/firebase_remote_config.dart';
import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum UpdateStatus { none, optional, required }

/// Force / optional update logic driven by Firebase Remote Config.
///
/// Remote Config keys (both ints, compared with the app's build number, i.e.
/// the number after "+" in pubspec `version:`):
///   min_version_code     – installed build < this  → FORCED update
///   latest_version_code  – installed build < this  → optional update prompt
/// Both default to 0 (feature off). Set them in the Firebase console, e.g.
/// min_version_code = 18 blocks every build older than 18.
///
/// The last fetched values are cached, so a forced update is still enforced
/// when the app starts offline.
class UpdateService {
  UpdateService._();
  static final UpdateService instance = UpdateService._();

  static const String minVersionKey = 'min_version_code';
  static const String latestVersionKey = 'latest_version_code';

  static const String _kMin = 'rc_min_version_code';
  static const String _kLatest = 'rc_latest_version_code';
  static const String _kLastOptionalPrompt = 'update_last_optional_prompt';

  final ValueNotifier<UpdateStatus> status =
      ValueNotifier<UpdateStatus>(UpdateStatus.none);

  int _currentBuild = 0;
  int _min = 0;
  int _latest = 0;

  int get latestVersionCode => _latest;

  /// Reads the installed build number and the cached Remote Config values.
  Future<void> init() async {
    try {
      final info = await PackageInfo.fromPlatform();
      _currentBuild = int.tryParse(info.buildNumber) ?? 0;
      final prefs = await SharedPreferences.getInstance();
      _min = prefs.getInt(_kMin) ?? 0;
      _latest = prefs.getInt(_kLatest) ?? 0;
      _recompute();
    } catch (e) {
      debugPrint('MyLog UpdateService.init failed: $e');
    }
  }

  /// Call after Remote Config has been fetched + activated.
  Future<void> applyRemote(FirebaseRemoteConfig rc) async {
    try {
      if (_currentBuild == 0) {
        final info = await PackageInfo.fromPlatform();
        _currentBuild = int.tryParse(info.buildNumber) ?? 0;
      }
      _min = rc.getInt(minVersionKey);
      _latest = rc.getInt(latestVersionKey);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_kMin, _min);
      await prefs.setInt(_kLatest, _latest);
      _recompute();
    } catch (e) {
      debugPrint('MyLog UpdateService.applyRemote failed: $e');
    }
  }

  void _recompute() {
    final next = _currentBuild <= 0
        ? UpdateStatus.none
        : _currentBuild < _min
            ? UpdateStatus.required
            : _currentBuild < _latest
                ? UpdateStatus.optional
                : UpdateStatus.none;
    if (status.value != next) status.value = next;
  }

  /// Optional prompt is shown at most once per day.
  Future<bool> shouldShowOptionalPrompt() async {
    final prefs = await SharedPreferences.getInstance();
    final last = prefs.getInt(_kLastOptionalPrompt);
    if (last == null) return true;
    return DateTime.now()
            .difference(DateTime.fromMillisecondsSinceEpoch(last))
            .inHours >=
        24;
  }

  Future<void> markOptionalPromptShown() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(
        _kLastOptionalPrompt, DateTime.now().millisecondsSinceEpoch);
  }
}
