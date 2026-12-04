import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:workmanager/workmanager.dart';

import 'alerts_service.dart';

/// Background price-alert checks.
///
/// Before this, alerts were only evaluated by a 60-second timer while the app
/// was open, so they never fired once the user left the app. Android's
/// WorkManager now runs [AlertsService.checkAlerts] roughly every 15 minutes
/// (the minimum Android allows; the OS may delay it further to save battery)
/// whenever the device has network, even when the app is closed.

const String _kAlertsTaskUniqueName = 'price_alerts_periodic';
const String _kAlertsTaskName = 'checkPriceAlerts';

/// Entry point for the WorkManager background isolate. Must be a top-level
/// function annotated with vm:entry-point so it survives tree shaking.
@pragma('vm:entry-point')
void alertsCallbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    WidgetsFlutterBinding.ensureInitialized();
    try {
      // No permission prompt from the background (there is no Activity).
      await AlertsService.instance.init(requestPermission: false);
      await AlertsService.instance.checkAlerts();
    } catch (e) {
      debugPrint('MyLog background alert check failed: $e');
    }
    // Always report success: a failed fetch is simply retried next period.
    return true;
  });
}

class AlertsBackground {
  AlertsBackground._();

  static bool _initialized = false;

  /// Call once at startup (main isolate).
  static Future<void> initialize() async {
    if (!Platform.isAndroid || _initialized) return;
    await Workmanager().initialize(alertsCallbackDispatcher);
    _initialized = true;
  }

  /// Schedules the periodic check while at least one alert is active and
  /// cancels it when none are, so no background work runs needlessly.
  static Future<void> sync({required bool hasActiveAlerts}) async {
    if (!Platform.isAndroid) return;
    await initialize();
    if (hasActiveAlerts) {
      await Workmanager().registerPeriodicTask(
        _kAlertsTaskUniqueName,
        _kAlertsTaskName,
        frequency: const Duration(minutes: 15),
        constraints: Constraints(networkType: NetworkType.connected),
      );
    } else {
      await Workmanager().cancelByUniqueName(_kAlertsTaskUniqueName);
    }
  }
}
