import 'package:flutter/material.dart';

import '../../core/constants/app_constants.dart';
import '../../core/theme/app_theme.dart';
import '../../services/analytics_service.dart';
import '../../services/forex_rates_service.dart';
import '../../widgets/shared_widgets.dart';

/// Daily forex reference rates (Frankfurter) as a line chart.
/// One value per day: no candles and no live prices.
class ForexScreen extends StatefulWidget {
  const ForexScreen({super.key});

  @override
  State<ForexScreen> createState() => _ForexScreenState();
}

class _ForexScreenState extends State<ForexScreen> {
  static const Map<String, int> _ranges = {
    '1M': 30,
    '3M': 90,
    '6M': 180,
    '1Y': 365,
    '5Y': 1825,
  };

  String _base = 'EUR';
  String _quote = 'USD';
  String _range = '3M';

  List<RatePoint> _points = const [];
  bool _loading = true;
  bool _fromCache = false;
  String? _error;
  int? _touchIndex;

  @override
  void initState() {
    super.initState();
    AnalyticsService.instance.logScreen('forex', context);
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
      _touchIndex = null;
    });
    try {
      final series = await ForexRatesService.instance
          .getSeries(_base, _quote, _ranges[_range]!);
      if (!mounted) return;
      setState(() {
        _points = series.points;
        _fromCache = series.fromCache;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _points = const [];
        _error = 'Could not load rates. Check your connection and try again.';
        _loading = false;
      });
    }
  }

  void _swap() {
    setState(() {
      final t = _base;
      _base = _quote;
      _quote = t;
    });
    _load();
  }

  String _fmt(double v) => v >= 100 ? v.toStringAsFixed(2) : v.toStringAsFixed(4);

  String _date(DateTime d) => '${d.day}/${d.month}/${d.year}';

  Widget _picker(String value, ValueChanged<String> onChanged) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: AppTheme.cardColor(context),
          borderRadius: BorderRadius.circular(Radii.md),
          border: Border.all(color: AppTheme.borderColor(context)),
        ),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            value: value,
            isExpanded: true,
            dropdownColor: AppTheme.cardColor(context),
            items: ForexRatesService.currencies
                .map((c) => DropdownMenuItem(value: c, child: Text(c)))
                .toList(),
            onChanged: (v) {
              if (v != null) onChanged(v);
            },
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final gold = AppTheme.gold(context);
    final hasData = _points.length >= 2;
    final shown = (_touchIndex != null && _touchIndex! < _points.length)
        ? _points[_touchIndex!]
        : (_points.isNotEmpty ? _points.last : null);
    final first = _points.isNotEmpty ? _points.first.rate : 0.0;
    final change = (shown != null && first > 0)
        ? (shown.rate - first) / first * 100
        : 0.0;
    final up = change >= 0;
    final lineColor = up ? AppTheme.emerald(context) : AppTheme.red(context);

    return Scaffold(
      backgroundColor: AppTheme.bgColor(context),
      appBar: AppTopBar(title: 'Forex Rates'),
      body: ListView(
        padding: const EdgeInsets.all(Insets.md),
        children: [
          Row(
            children: [
              _picker(_base, (v) {
                if (v == _quote) {
                  _quote = _base;
                }
                setState(() => _base = v);
                _load();
              }),
              IconButton(
                tooltip: 'Swap',
                icon: Icon(Icons.swap_horiz_rounded, color: gold),
                onPressed: _swap,
              ),
              _picker(_quote, (v) {
                if (v == _base) {
                  _base = _quote;
                }
                setState(() => _quote = v);
                _load();
              }),
            ],
          ),
          const SizedBox(height: Insets.md),
          if (shown != null) ...[
            Text('$_base/$_quote',
                style: const TextStyle(
                    fontSize: 13, color: AppColors.textSecondary)),
            const SizedBox(height: 2),
            Text(_fmt(shown.rate),
                style: const TextStyle(
                    fontSize: 30, fontWeight: FontWeight.w800)),
            Text(
              '${up ? '+' : ''}${change.toStringAsFixed(2)}% over $_range'
              '  ·  ${_date(shown.date)}',
              style: TextStyle(
                  fontSize: 12, fontWeight: FontWeight.w600, color: lineColor),
            ),
          ],
          const SizedBox(height: Insets.md),
          SizedBox(
            height: 240,
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(_error!,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                    color: AppColors.textSecondary)),
                            TextButton(
                                onPressed: _load, child: const Text('Retry')),
                          ],
                        ),
                      )
                    : !hasData
                        ? const Center(child: Text('Not enough data'))
                        : LayoutBuilder(builder: (context, c) {
                            void touch(double dx) {
                              final i = ((dx / c.maxWidth) *
                                      (_points.length - 1))
                                  .round()
                                  .clamp(0, _points.length - 1);
                              setState(() => _touchIndex = i);
                            }

                            return GestureDetector(
                              onTapDown: (d) => touch(d.localPosition.dx),
                              onHorizontalDragUpdate: (d) =>
                                  touch(d.localPosition.dx),
                              onHorizontalDragEnd: (_) =>
                                  setState(() => _touchIndex = null),
                              child: CustomPaint(
                                size: Size(c.maxWidth, 240),
                                painter: _LinePainter(
                                  points: _points,
                                  color: lineColor,
                                  touchIndex: _touchIndex,
                                  gridColor: AppTheme.borderColor(context),
                                  textColor: AppColors.textSecondary,
                                ),
                              ),
                            );
                          }),
          ),
          const SizedBox(height: Insets.sm),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              for (final r in _ranges.keys)
                ChoiceChip(
                  label: Text(r),
                  selected: _range == r,
                  onSelected: (_) {
                    setState(() => _range = r);
                    _load();
                  },
                ),
            ],
          ),
          if (_fromCache)
            const Padding(
              padding: EdgeInsets.only(top: Insets.sm),
              child: Text('Offline: showing the last saved rates',
                  style:
                      TextStyle(fontSize: 11, color: AppColors.textSecondary)),
            ),
          const SizedBox(height: Insets.lg),
          const Text(
              'Daily reference rates published by central banks and official '
              'sources, not live trading prices. One value per day, so there '
              'are no candles. Not financial advice.',
              style: TextStyle(
                  fontSize: 11, color: AppColors.textSecondary, height: 1.4)),
          const SizedBox(height: 4),
          const Text('Exchange rates: Frankfurter (frankfurter.dev)',
              style: TextStyle(fontSize: 11, color: AppColors.textMuted)),
        ],
      ),
    );
  }
}

class _LinePainter extends CustomPainter {
  final List<RatePoint> points;
  final Color color;
  final Color gridColor;
  final Color textColor;
  final int? touchIndex;

  _LinePainter({
    required this.points,
    required this.color,
    required this.gridColor,
    required this.textColor,
    required this.touchIndex,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (points.length < 2) return;
    var lo = points.first.rate, hi = points.first.rate;
    for (final p in points) {
      if (p.rate < lo) lo = p.rate;
      if (p.rate > hi) hi = p.rate;
    }
    if (hi == lo) {
      hi += 1e-6;
      lo -= 1e-6;
    }
    final pad = (hi - lo) * 0.08;
    lo -= pad;
    hi += pad;

    double x(int i) => i / (points.length - 1) * size.width;
    double y(double v) => size.height - (v - lo) / (hi - lo) * size.height;

    // Grid lines with min / max labels.
    final grid = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    for (var g = 0; g <= 3; g++) {
      final gy = size.height * g / 3;
      canvas.drawLine(Offset(0, gy), Offset(size.width, gy), grid);
    }
    void label(double value, double dy) {
      final tp = TextPainter(
        text: TextSpan(
            text: value >= 100
                ? value.toStringAsFixed(2)
                : value.toStringAsFixed(4),
            style: TextStyle(fontSize: 10, color: textColor)),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(4, dy));
    }

    label(hi, 2);
    label(lo, size.height - 14);

    final path = Path()..moveTo(x(0), y(points.first.rate));
    for (var i = 1; i < points.length; i++) {
      path.lineTo(x(i), y(points[i].rate));
    }

    final fill = Path.from(path)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [color.withOpacity(0.25), color.withOpacity(0.0)],
        ).createShader(Offset.zero & size),
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeJoin = StrokeJoin.round,
    );

    if (touchIndex != null && touchIndex! < points.length) {
      final tx = x(touchIndex!);
      canvas.drawLine(
          Offset(tx, 0),
          Offset(tx, size.height),
          Paint()
            ..color = color.withOpacity(0.6)
            ..strokeWidth = 1);
      canvas.drawCircle(
          Offset(tx, y(points[touchIndex!].rate)), 4, Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(covariant _LinePainter old) =>
      old.points != points ||
      old.touchIndex != touchIndex ||
      old.color != color;
}
