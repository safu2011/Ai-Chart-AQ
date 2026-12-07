import 'dart:convert';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/price_alert.dart';
import 'binance_service.dart';

/// Manages price alerts and local notifications.
///
/// Alerts are persisted in SharedPreferences as JSON.
/// A background poll is triggered by [checkAlerts] — call this periodically
/// (e.g. from a timer or WorkManager in a real app).
class AlertsService {
  static final AlertsService instance = AlertsService._();
  AlertsService._();

  static const _kAlertsKey = 'price_alerts';

  final _notifications = FlutterLocalNotificationsPlugin();
  bool _notifInitialized = false;

  // ── Init ──────────────────────────────────────────────────────────────────

  /// [requestPermission] is false when called from the background isolate
  /// (no Activity to show the Android 13+ permission prompt) or at app start
  /// (the prompt is shown when the user opens the Alerts screen instead).
  Future<void> init({bool requestPermission = true}) async {
    if (_notifInitialized) return;

    const androidSettings =
        AndroidInitializationSettings('@mipmap/ic_launcher');
    const iosSettings = DarwinInitializationSettings(
      requestAlertPermission: true,
      requestBadgePermission: true,
      requestSoundPermission: true,
    );

    await _notifications.initialize(
      settings:
          const InitializationSettings(android: androidSettings, iOS: iosSettings),
      onDidReceiveNotificationResponse: (_) {},
    );

    // Create the Android notification channel explicitly
    final androidPlugin = _notifications
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();
    await androidPlugin?.createNotificationChannel(
      const AndroidNotificationChannel(
        'price_alerts',
        'Price Alerts',
        description: 'Notifies when your price alert targets are hit',
        importance: Importance.high,
        playSound: true,
      ),
    );

    // Request POST_NOTIFICATIONS permission on Android 13+
    if (requestPermission) {
      await androidPlugin?.requestNotificationsPermission();
    }

    _notifInitialized = true;
  }

  Future<bool> isNotificationPermissionGranted() async {
    final status = await Permission.notification.status;
    return status.isGranted;
  }

  // ── CRUD ──────────────────────────────────────────────────────────────────

  Future<List<PriceAlert>> loadAll() async {
    final p = await SharedPreferences.getInstance();
    // The background isolate and the UI isolate each keep a cache; reload so
    // both always see the latest alerts / triggered state.
    await p.reload();
    final raw = p.getStringList(_kAlertsKey) ?? [];
    return raw
        .map((s) => PriceAlert.fromJson(jsonDecode(s) as Map<String, dynamic>))
        .toList();
  }

  Future<void> add(PriceAlert alert) async {
    final alerts = await loadAll();
    alerts.add(alert);
    await _save(alerts);
  }

  Future<void> delete(String id) async {
    final alerts = await loadAll();
    await _save(alerts.where((a) => a.id != id).toList());
  }

  Future<void> toggle(String id) async {
    final alerts = await loadAll();
    final idx = alerts.indexWhere((a) => a.id == id);
    if (idx == -1) return;
    alerts[idx] = alerts[idx].copyWith(isActive: !alerts[idx].isActive);
    await _save(alerts);
  }

  Future<void> markTriggered(String id) async {
    final alerts = await loadAll();
    final idx = alerts.indexWhere((a) => a.id == id);
    if (idx == -1) return;
    alerts[idx] = alerts[idx].copyWith(
      isActive: false,
      triggeredAt: DateTime.now(),
    );
    await _save(alerts);
  }

  Future<void> _save(List<PriceAlert> alerts) async {
    final p = await SharedPreferences.getInstance();
    await p.setStringList(
      _kAlertsKey,
      alerts.map((a) => jsonEncode(a.toJson())).toList(),
    );
  }

  // ── Alert Checking ────────────────────────────────────────────────────────

  /// Check all active alerts against current market prices.
  /// Call this on a timer (every 30–60 seconds when app is in foreground).
  Future<void> checkAlerts() async {
    bool result = await isNotificationPermissionGranted();
    if (!result){
      return;
    }
    if (!_notifInitialized) await init();

    final alerts = await loadAll();
    final active = alerts.where((a) => a.isActive).toList();
    if (active.isEmpty) return;

    // Group by pair to minimise API calls
    final pairs = active.map((a) => a.pair).toSet();
    final prices = <String, double>{};
    final change24h = <String, double>{};

    for (final pair in pairs) {
      try {
        final ticker = await BinanceService.instance.getTicker(pair);
        final price = double.tryParse(ticker['lastPrice'] as String? ?? '');
        if (price != null) prices[pair] = price;
        final pct =
            double.tryParse(ticker['priceChangePercent'] as String? ?? '');
        if (pct != null) change24h[pair] = pct;
      } catch (_) {
        // Silently skip if ticker fetch fails
      }
    }

    // RSI is only fetched for pairs that have an active RSI alert.
    final rsiValues = <String, double>{};
    for (final pair in active
        .where((a) => a.kind == AlertKind.rsi)
        .map((a) => a.pair)
        .toSet()) {
      try {
        final candles = await BinanceService.instance
            .getKlines(symbol: pair, interval: '1h', limit: 100);
        final rsi = computeRsi(candles.map((c) => c.close).toList());
        if (rsi != null) rsiValues[pair] = rsi;
      } catch (_) {}
    }

    for (final alert in active) {
      final currentPrice = prices[alert.pair];
      if (currentPrice == null) continue;

      // [value] is what is compared with the threshold, [shown] the text for
      // the notification.
      double? value;
      String shown = '';
      switch (alert.kind) {
        case AlertKind.price:
          value = currentPrice;
          shown = '\$${currentPrice.toStringAsFixed(2)}';
          break;
        case AlertKind.change24h:
          value = change24h[alert.pair];
          shown = '${value?.toStringAsFixed(2)}% in 24h';
          break;
        case AlertKind.percentFromNow:
          final base = alert.baseline;
          if (base != null && base > 0) {
            value = (currentPrice - base) / base * 100;
          }
          shown = '${value?.toStringAsFixed(2)}% since alert was set';
          break;
        case AlertKind.rsi:
          value = rsiValues[alert.pair];
          shown = 'RSI ${value?.toStringAsFixed(1)}';
          break;
      }
      if (value == null) continue;

      // For percentage kinds "below" means a drop of X%, so compare to -X.
      final isPercent = alert.kind == AlertKind.change24h ||
          alert.kind == AlertKind.percentFromNow;
      final threshold = (isPercent && alert.condition == AlertCondition.below)
          ? -alert.targetPrice
          : alert.targetPrice;

      final triggered = alert.condition == AlertCondition.above
          ? value >= threshold
          : value <= threshold;

      if (triggered) {
        await _fireNotification(alert, currentPrice, shown);
        await markTriggered(alert.id);
      }
    }
  }

  /// Wilder RSI (period 14) from a list of closing prices, oldest first.
  /// Returns null when there are not enough candles.
  static double? computeRsi(List<double> closes, {int period = 14}) {
    if (closes.length <= period) return null;
    double gain = 0, loss = 0;
    for (var i = 1; i <= period; i++) {
      final d = closes[i] - closes[i - 1];
      if (d >= 0) {
        gain += d;
      } else {
        loss -= d;
      }
    }
    var avgGain = gain / period;
    var avgLoss = loss / period;
    for (var i = period + 1; i < closes.length; i++) {
      final d = closes[i] - closes[i - 1];
      avgGain = (avgGain * (period - 1) + (d > 0 ? d : 0)) / period;
      avgLoss = (avgLoss * (period - 1) + (d < 0 ? -d : 0)) / period;
    }
    if (avgLoss == 0) return 100;
    final rs = avgGain / avgLoss;
    return 100 - 100 / (1 + rs);
  }

  // ── Notifications ─────────────────────────────────────────────────────────

  Future<void> _fireNotification(
      PriceAlert alert, double currentPrice, String shown) async {
    if (!_notifInitialized) return;

    final conditionWord =
        alert.condition == AlertCondition.above ? 'above' : 'below';
    final title = '${alert.pair} Alert Triggered 🔔';
    final String body;
    switch (alert.kind) {
      case AlertKind.price:
        body = '${alert.pair} is now $shown — $conditionWord your target of '
            '\$${alert.targetPrice.toStringAsFixed(2)}';
        break;
      case AlertKind.rsi:
        body = '${alert.pair} $shown (1h) — $conditionWord your level of '
            '${alert.targetPrice.toStringAsFixed(0)}';
        break;
      default:
        body = '${alert.pair}: $shown — ${alert.condition == AlertCondition.above ? 'up' : 'down'} '
            'beyond your ${alert.targetPrice.toStringAsFixed(1)}% trigger '
            '(now \$${currentPrice.toStringAsFixed(2)})';
    }

    await _notifications.show(
      id: alert.id.hashCode,
      title: title,
      body: body,
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(
          'price_alerts',
          'Price Alerts',
          channelDescription: 'Notifies when your price alert targets are hit',
          importance: Importance.high,
          priority: Priority.high,
          icon: '@mipmap/ic_launcher',
          playSound: true,
          enableVibration: true,
        ),
        iOS: DarwinNotificationDetails(
          presentAlert: true,
          presentBadge: true,
          presentSound: true,
        ),
      ),
    );
  }

  Future<bool> requestPermission() async {
    final iosResult = await _notifications
        .resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin>()
        ?.requestPermissions(alert: true, badge: true, sound: true);

    final androidResult = await _notifications
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.requestNotificationsPermission();

    return (iosResult ?? true) && (androidResult ?? true);
  }
}


//   // ── CRUD ──────────────────────────────────────────────────────────────────
//
//   Future<List<PriceAlert>> loadAll() async {
//     final p = await SharedPreferences.getInstance();
//     final raw = p.getStringList(_kAlertsKey) ?? [];
//     return raw
//         .map((s) => PriceAlert.fromJson(jsonDecode(s) as Map<String, dynamic>))
//         .toList();
//   }
//
//   Future<void> add(PriceAlert alert) async {
//     final alerts = await loadAll();
//     alerts.add(alert);
//     await _save(alerts);
//   }
//
//   Future<void> delete(String id) async {
//     final alerts = await loadAll();
//     await _save(alerts.where((a) => a.id != id).toList());
//   }
//
//   Future<void> toggle(String id) async {
//     final alerts = await loadAll();
//     final idx = alerts.indexWhere((a) => a.id == id);
//     if (idx == -1) return;
//     alerts[idx] = alerts[idx].copyWith(isActive: !alerts[idx].isActive);
//     await _save(alerts);
//   }
//
//   Future<void> markTriggered(String id) async {
//     final alerts = await loadAll();
//     final idx = alerts.indexWhere((a) => a.id == id);
//     if (idx == -1) return;
//     alerts[idx] = alerts[idx].copyWith(
//       isActive: false,
//       triggeredAt: DateTime.now(),
//     );
//     await _save(alerts);
//   }
//
//   Future<void> _save(List<PriceAlert> alerts) async {
//     final p = await SharedPreferences.getInstance();
//     await p.setStringList(
//       _kAlertsKey,
//       alerts.map((a) => jsonEncode(a.toJson())).toList(),
//     );
//   }
//
//   // ── Alert Checking ────────────────────────────────────────────────────────
//
//   /// Check all active alerts against current market prices.
//   /// Call this on a timer (every 30–60 seconds when app is in foreground).
//   Future<void> checkAlerts() async {
//     final alerts = await loadAll();
//     final active = alerts.where((a) => a.isActive).toList();
//     if (active.isEmpty) return;
//
//     // Group by pair to minimise API calls
//     final pairs = active.map((a) => a.pair).toSet();
//     final prices = <String, double>{};
//
//     for (final pair in pairs) {
//       try {
//         final ticker = await BinanceService.instance.getTicker(pair);
//         final price = double.tryParse(ticker['lastPrice'] as String? ?? '');
//         if (price != null) prices[pair] = price;
//       } catch (_) {
//         // Silently skip if ticker fetch fails
//       }
//     }
//
//     for (final alert in active) {
//       final currentPrice = prices[alert.pair];
//       if (currentPrice == null) continue;
//
//       bool triggered = false;
//       if (alert.condition == AlertCondition.above &&
//           currentPrice >= alert.targetPrice) {
//         triggered = true;
//       } else if (alert.condition == AlertCondition.below &&
//           currentPrice <= alert.targetPrice) {
//         triggered = true;
//       }
//
//       if (triggered) {
//         await _fireNotification(alert, currentPrice);
//         await markTriggered(alert.id);
//       }
//     }
//   }
//
//   // ── Notifications ─────────────────────────────────────────────────────────
//
//   Future<void> _fireNotification(PriceAlert alert, double currentPrice) async {
//     if (!_notifInitialized) return;
//
//     final conditionWord =
//         alert.condition == AlertCondition.above ? 'above' : 'below';
//     final title = '${alert.pair} Alert Triggered 🔔';
//     final body =
//         '${alert.pair} is now \$${currentPrice.toStringAsFixed(2)} — '
//         '$conditionWord your target of \$${alert.targetPrice.toStringAsFixed(2)}';
//
//     await _notifications.show(
//       alert.id.hashCode,
//       title,
//       body,
//       const NotificationDetails(
//         android: AndroidNotificationDetails(
//           'price_alerts',
//           'Price Alerts',
//           channelDescription: 'Notifies when your price alert targets are hit',
//           importance: Importance.high,
//           priority: Priority.high,
//           icon: '@mipmap/ic_launcher',
//         ),
//         iOS: DarwinNotificationDetails(
//           presentAlert: true,
//           presentBadge: true,
//           presentSound: true,
//         ),
//       ),
//     );
//   }
//
//   Future<bool> requestPermission() async {
//     final result = await _notifications
//         .resolvePlatformSpecificImplementation<
//             IOSFlutterLocalNotificationsPlugin>()
//         ?.requestPermissions(alert: true, badge: true, sound: true);
//     return result ?? true; // Android doesn't need explicit permission < API 33
//   }
// }
