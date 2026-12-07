import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'analytics_service.dart';

/// Screen-level analytics for funnels and engagement.
///
/// One tracker covers EVERY screen without touching each screen's logic:
///   - it is a NavigatorObserver, so it sees every page push / pop / replace
///     (dialogs and bottom sheets are ignored),
///   - screens name themselves with `AnalyticsService.logScreen('name', context)`
///     in initState (the name is bound to their route), so going BACK to a
///     screen is recognised too,
///   - [ScreenInteractionListener] (wrapped around the app in main.dart)
///     feeds taps and scroll depth into the current visit.
///
/// Events (all carry `screen`):
///   screen_enter        from, nav_type (launch|forward|back|replace|tab),
///                       nav_index, returning
///   screen_exit         to, nav_type, duration_ms, duration_bucket, taps,
///                       scroll_pct, nav_index
///   screen_bounce       left within 3 s without a single tap
///   screen_first_tap    time_to_first_tap_ms
///   screen_scroll       percent (25 / 50 / 75 / 100, once per visit)
///   screen_background   app sent to background while on the screen
///   screen_resume       away_ms
///   session_depth       screens (3 / 5 / 10 / 20), unique_screens
///
/// Time on screen counts only while the app is in the foreground (and not
/// while a full-screen ad covers it, because the activity is paused then).
class ScreenTracker extends NavigatorObserver with WidgetsBindingObserver {
  ScreenTracker._() {
    WidgetsBinding.instance.addObserver(this);
  }
  static final ScreenTracker instance = ScreenTracker._();

  static const List<int> _scrollSteps = [25, 50, 75, 100];
  static const List<int> _depthSteps = [3, 5, 10, 20];

  final Expando<String> _names = Expando<String>('screenName');
  final Set<String> _seen = <String>{};
  _Visit? _cur;
  int _navIndex = 0;
  int _screensViewed = 0;
  DateTime? _backgroundedAt;

  /// Name of the screen the user is on now ('unknown' until it names itself).
  String get currentScreen => _cur?.name ?? 'unknown';

  final AnalyticsService _a = AnalyticsService.instance;

  // ── Binding from screens ──────────────────────────────────────────────────

  /// Called (via AnalyticsService.logScreen) once the screen's route exists.
  void bind(Route<dynamic>? route, String name) {
    if (route == null) {
      _a.rawScreenView(name);
      return;
    }
    _names[route] = name;
    final v = _cur;
    if (v != null && identical(v.route, route)) {
      v.name = name;
      _announce(v);
    }
  }

  /// For screens that show several logical screens on one route (Store tabs).
  void switchTo(String name) {
    final v = _cur;
    if (v == null) {
      _a.rawScreenView(name);
      return;
    }
    if (v.name == null) {
      _names[v.route] = name;
      v.name = name;
      _announce(v);
      return;
    }
    if (v.name == name) return;
    final from = v.name;
    _end(v, to: name, navType: 'tab');
    _names[v.route] = name;
    _begin(v.route, 'tab', from);
  }

  // ── NavigatorObserver ─────────────────────────────────────────────────────

  /// Full-screen opaque page routes only (not dialogs, sheets or overlays).
  static bool _isScreen(Route<dynamic>? r) => r is PageRoute && r.opaque;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (!_isScreen(route)) return;
    final from = _cur?.name;
    final prev = _cur;
    if (prev != null) _end(prev, to: null, navType: 'forward');
    _begin(route, prev == null ? 'launch' : 'forward', from);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (!_isScreen(newRoute)) return;
    final from = _cur?.name;
    final prev = _cur;
    if (prev != null) _end(prev, to: null, navType: 'replace');
    _begin(newRoute!, 'replace', from);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (!_isScreen(route)) return;
    final cur = _cur;
    if (cur == null || !identical(cur.route, route)) return;
    _end(cur, to: previousRoute == null ? null : _names[previousRoute],
        navType: 'back');
    if (_isScreen(previousRoute)) {
      _begin(previousRoute!, 'back', cur.name);
    } else {
      _cur = null;
    }
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    final cur = _cur;
    if (cur == null || !identical(cur.route, route)) return;
    _end(cur, to: null, navType: 'removed');
    if (_isScreen(previousRoute)) {
      _begin(previousRoute!, 'back', cur.name);
    } else {
      _cur = null;
    }
  }

  // ── Visit lifecycle ───────────────────────────────────────────────────────

  void _begin(Route<dynamic> route, String navType, String? from) {
    final v = _Visit(route, _names[route], navType, from);
    _cur = v;
    if (v.name != null) _announce(v);
  }

  void _announce(_Visit v) {
    if (v.announced || v.name == null) return;
    v.announced = true;
    _navIndex++;
    v.navIndex = _navIndex;
    final returning = _seen.contains(v.name);
    _seen.add(v.name!);
    _screensViewed++;
    _a.rawScreenView(v.name!);
    _a.logEvent('screen_enter', {
      'screen': v.name,
      'from': v.from ?? 'none',
      'nav_type': v.navType,
      'nav_index': v.navIndex,
      'returning': returning,
    });
    if (_depthSteps.contains(_screensViewed)) {
      _a.logEvent('session_depth',
          {'screens': _screensViewed, 'unique_screens': _seen.length});
    }
  }

  void _end(_Visit v, {String? to, required String navType}) {
    if (v.ended) return;
    v.name ??= (v.route.settings.name ?? 'unknown');
    _announce(v);
    v.ended = true;
    v.watch.stop();
    final ms = math.min(v.watch.elapsedMilliseconds, 30 * 60 * 1000);
    _a.logEvent('screen_exit', {
      'screen': v.name,
      'to': to ?? 'unknown',
      'nav_type': navType,
      'duration_ms': ms,
      'duration_bucket': _bucket(ms),
      'taps': v.taps,
      'scroll_pct': v.maxScroll,
      'nav_index': v.navIndex,
    });
    if (ms < 3000 && v.taps == 0 && v.navType != 'launch') {
      _a.logEvent('screen_bounce', {'screen': v.name, 'duration_ms': ms});
    }
  }

  static String _bucket(int ms) {
    if (ms < 3000) return '0-3s';
    if (ms < 10000) return '3-10s';
    if (ms < 30000) return '10-30s';
    if (ms < 60000) return '30-60s';
    if (ms < 180000) return '1-3m';
    return '3m+';
  }

  // ── Interaction feed (from ScreenInteractionListener) ─────────────────────

  void onTap() {
    final v = _cur;
    if (v == null || v.ended) return;
    v.taps++;
    if (!v.firstTapLogged) {
      v.firstTapLogged = true;
      _a.logEvent('screen_first_tap', {
        'screen': v.name ?? 'unknown',
        'time_to_first_tap_ms': v.watch.elapsedMilliseconds,
      });
    }
  }

  void onScroll(double pixels, double maxExtent) {
    final v = _cur;
    if (v == null || v.ended || maxExtent <= 0) return;
    final pct = (pixels / maxExtent * 100).clamp(0, 100).round();
    if (pct > v.maxScroll) v.maxScroll = pct;
    for (final s in _scrollSteps) {
      if (pct >= s && v.scrollLogged.add(s)) {
        _a.logEvent('screen_scroll', {'screen': v.name ?? 'unknown', 'percent': s});
      }
    }
  }

  // ── App lifecycle ─────────────────────────────────────────────────────────

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final v = _cur;
    if (v == null) return;
    if (state == AppLifecycleState.paused) {
      v.watch.stop();
      _backgroundedAt = DateTime.now();
      _a.logEvent('screen_background', {
        'screen': v.name ?? 'unknown',
        'duration_ms': v.watch.elapsedMilliseconds,
      });
    } else if (state == AppLifecycleState.resumed && _backgroundedAt != null) {
      final away = DateTime.now().difference(_backgroundedAt!).inMilliseconds;
      _backgroundedAt = null;
      if (!v.ended) v.watch.start();
      _a.logEvent('screen_resume',
          {'screen': v.name ?? 'unknown', 'away_ms': away});
    }
  }
}

class _Visit {
  _Visit(this.route, this.name, this.navType, this.from);
  final Route<dynamic> route;
  String? name;
  final String navType;
  final String? from;
  final Stopwatch watch = Stopwatch()..start();
  bool announced = false;
  bool ended = false;
  bool firstTapLogged = false;
  int navIndex = 0;
  int taps = 0;
  int maxScroll = 0;
  final Set<int> scrollLogged = <int>{};
}

/// Wrap the whole app (MaterialApp.builder) so taps and vertical scroll depth
/// on every screen reach [ScreenTracker]. Purely observational: it never
/// absorbs a gesture or scroll notification.
class ScreenInteractionListener extends StatefulWidget {
  final Widget child;
  const ScreenInteractionListener({super.key, required this.child});

  @override
  State<ScreenInteractionListener> createState() =>
      _ScreenInteractionListenerState();
}

class _ScreenInteractionListenerState extends State<ScreenInteractionListener> {
  Offset? _downPos;
  int _downAt = 0;

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (e) {
        _downPos = e.position;
        _downAt = DateTime.now().millisecondsSinceEpoch;
      },
      onPointerUp: (e) {
        final p = _downPos;
        _downPos = null;
        if (p == null) return;
        final quick = DateTime.now().millisecondsSinceEpoch - _downAt < 600;
        if (quick && (e.position - p).distance < 18) {
          ScreenTracker.instance.onTap();
        }
      },
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) {
          if (n is ScrollUpdateNotification &&
              n.metrics.axis == Axis.vertical) {
            ScreenTracker.instance
                .onScroll(n.metrics.pixels, n.metrics.maxScrollExtent);
          }
          return false;
        },
        child: widget.child,
      ),
    );
  }
}
