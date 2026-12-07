import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/timezone.dart' as tz;

import 'analytics_service.dart';

/// Retention helpers: daily-open streaks and day-1 / day-3 reminder
/// notifications.
///
/// Reminders are plain local notifications (no server, no cost). They are
/// re-scheduled from "now" every time the app is opened, so a user who opens
/// the app daily never sees them; they only fire after 1 and 3 days of
/// inactivity. The notification permission is requested once, after the
/// user's first analysis (never on first launch).
class RetentionService {
  RetentionService._();
  static final RetentionService instance = RetentionService._();

  static const _kEnabled = 'reminders_enabled';
  static const _kStreakLast = 'streak_last_day';
  static const _kStreakCount = 'streak_count';
  static const _kStreakBest = 'streak_best';
  static const _kAnalysesDone = 'retention_analyses_done';
  static const _kPermissionAsked = 'reminder_permission_asked';

  static const int _idDay1 = 9101;
  static const int _idDay3 = 9103;
  static const String _channelId = 'reminders';

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  bool _ready = false;

  // ── Settings ──────────────────────────────────────────────────────────────

  Future<bool> remindersEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_kEnabled) ?? true;
  }

  Future<void> setRemindersEnabled(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kEnabled, enabled);
    if (enabled) {
      await scheduleReminders();
    } else {
      await cancelReminders();
    }
  }

  // ── Streak ────────────────────────────────────────────────────────────────

  static String _dayKey(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  /// Records an app open for today and returns the current streak (days in a
  /// row the app was opened).
  Future<int> recordAppOpen() async {
    final prefs = await SharedPreferences.getInstance();
    final now = DateTime.now();
    final today = _dayKey(now);
    final last = prefs.getString(_kStreakLast);
    var count = prefs.getInt(_kStreakCount) ?? 0;

    if (last != today) {
      final yesterday = _dayKey(DateTime(now.year, now.month, now.day - 1));
      count = (last == yesterday) ? count + 1 : 1;
      await prefs.setString(_kStreakLast, today);
      await prefs.setInt(_kStreakCount, count);
      final best = prefs.getInt(_kStreakBest) ?? 0;
      if (count > best) await prefs.setInt(_kStreakBest, count);
    }
    return count == 0 ? 1 : count;
  }

  Future<int> bestStreak() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(_kStreakBest) ?? 0;
  }

  // ── Analyses counter ──────────────────────────────────────────────────────

  Future<int> analysesDone() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(_kAnalysesDone) ?? 0;
  }

  /// Call after every successful (valid) analysis.
  Future<void> onAnalysisSuccess() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kAnalysesDone, (prefs.getInt(_kAnalysesDone) ?? 0) + 1);
  }

  // ── Reminders ─────────────────────────────────────────────────────────────

  /// Call when the Home screen opens: updates the streak, asks for the
  /// notification permission once (only after the first analysis) and
  /// re-schedules the inactivity reminders. Returns the streak.
  Future<int> onHomeOpened() async {
    final streak = await recordAppOpen();
    try {
      if (!Platform.isAndroid) return streak;
      final prefs = await SharedPreferences.getInstance();
      final asked = prefs.getBool(_kPermissionAsked) ?? false;
      if (!asked && (prefs.getInt(_kAnalysesDone) ?? 0) >= 1) {
        await prefs.setBool(_kPermissionAsked, true);
        if (!await Permission.notification.isGranted) {
          final status = await Permission.notification.request();
          AnalyticsService.instance.notificationPermission(status.isGranted);
        }
      }
      await scheduleReminders();
    } catch (e) {
      debugPrint('MyLog retention onHomeOpened failed: $e');
    }
    return streak;
  }

  Future<void> _ensureReady() async {
    if (_ready) return;
    await _plugin.initialize(
        settings: const InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
    ));
    final android = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    await android?.createNotificationChannel(const AndroidNotificationChannel(
      _channelId,
      'Reminders',
      description: 'Occasional reminders to check your charts',
      importance: Importance.defaultImportance,
    ));
    _ready = true;
  }

  Future<void> scheduleReminders() async {
    try {
      if (!Platform.isAndroid) return;
      if (!await remindersEnabled()) {
        await cancelReminders();
        return;
      }
      // Without the permission (Android 13+) scheduled notifications are
      // dropped silently, so don't bother scheduling.
      if (!await Permission.notification.isGranted) return;

      await _ensureReady();
      await _plugin.cancel(id: _idDay1);
      await _plugin.cancel(id: _idDay3);

      final now = tz.TZDateTime.now(tz.UTC);
      await _schedule(
        id: _idDay1,
        when: now.add(const Duration(days: 1)),
        title: 'Ready for your next chart?',
        body: 'Upload a screenshot and get an AI breakdown in seconds.',
      );
      await _schedule(
        id: _idDay3,
        when: now.add(const Duration(days: 3)),
        title: 'Markets have moved',
        body: 'Check live charts or set a price alert so you never miss a '
            'key level.',
      );
    } catch (e) {
      debugPrint('MyLog schedule reminders failed: $e');
    }
  }

  Future<void> _schedule({
    required int id,
    required tz.TZDateTime when,
    required String title,
    required String body,
  }) {
    return _plugin.zonedSchedule(
      id: id,
      title: title,
      body: body,
      scheduledDate: when,
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(
          _channelId,
          'Reminders',
          channelDescription: 'Occasional reminders to check your charts',
          importance: Importance.defaultImportance,
          priority: Priority.defaultPriority,
        ),
      ),
      // Inexact: no SCHEDULE_EXACT_ALARM permission needed.
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
    );
  }

  Future<void> cancelReminders() async {
    try {
      await _ensureReady();
      await _plugin.cancel(id: _idDay1);
      await _plugin.cancel(id: _idDay3);
    } catch (e) {
      debugPrint('MyLog cancel reminders failed: $e');
    }
  }
}
