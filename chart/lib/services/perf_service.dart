import 'package:firebase_performance/firebase_performance.dart';
import 'package:flutter/foundation.dart';

/// Thin wrapper around Firebase Performance custom traces. Every failure is
/// swallowed: performance monitoring must never affect the app.
class PerfService {
  PerfService._();
  static final PerfService instance = PerfService._();

  /// Runs [action] inside a trace called [name] and returns its result.
  /// [attributes] (e.g. {'images': '2'}) are attached to the trace.
  Future<T> trace<T>(
    String name,
    Future<T> Function() action, {
    Map<String, String> attributes = const {},
  }) async {
    Trace? t;
    try {
      t = FirebasePerformance.instance.newTrace(name);
      for (final e in attributes.entries) {
        t.putAttribute(e.key, e.value);
      }
      await t.start();
    } catch (e) {
      debugPrint('MyLog perf start failed ($name): $e');
      t = null;
    }
    try {
      final result = await action();
      t?.putAttribute('outcome', 'success');
      return result;
    } catch (_) {
      t?.putAttribute('outcome', 'error');
      rethrow;
    } finally {
      try {
        await t?.stop();
      } catch (_) {}
    }
  }
}
