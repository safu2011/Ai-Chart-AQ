import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/constants/app_constants.dart';
import '../../core/theme/app_theme.dart';
import '../../services/analytics_service.dart';
import '../../widgets/shared_widgets.dart';

/// Position-size / risk calculator. Pure local maths (no network, no cost).
///
/// position size = (balance × risk%) ÷ |entry − stop|
class RiskCalculatorScreen extends StatefulWidget {
  const RiskCalculatorScreen({super.key});

  @override
  State<RiskCalculatorScreen> createState() => _RiskCalculatorScreenState();
}

class _RiskCalculatorScreenState extends State<RiskCalculatorScreen> {
  final _balance = TextEditingController();
  final _riskPct = TextEditingController(text: '1');
  final _entry = TextEditingController();
  final _stop = TextEditingController();
  final _target = TextEditingController();
  bool _logged = false;

  @override
  void initState() {
    super.initState();
    AnalyticsService.instance.logScreen('risk_calculator', context);
  }

  @override
  void dispose() {
    _balance.dispose();
    _riskPct.dispose();
    _entry.dispose();
    _stop.dispose();
    _target.dispose();
    super.dispose();
  }

  double? _n(TextEditingController c) =>
      double.tryParse(c.text.trim().replaceAll(',', '.'));

  Widget _field(String label, TextEditingController c) => Padding(
        padding: const EdgeInsets.only(bottom: Insets.sm),
        child: TextField(
          controller: c,
          onChanged: (_) => setState(() {}),
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [
            FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
          ],
          decoration: InputDecoration(
            labelText: label,
            border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(Radii.md)),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final balance = _n(_balance);
    final risk = _n(_riskPct);
    final entry = _n(_entry);
    final stop = _n(_stop);
    final target = _n(_target);

    final ready = balance != null &&
        risk != null &&
        entry != null &&
        stop != null &&
        entry != stop &&
        balance > 0 &&
        risk > 0;

    String fmt(double v) =>
        v.abs() >= 100 ? v.toStringAsFixed(2) : v.toStringAsFixed(4);

    final rows = <MapEntry<String, String>>[];
    if (ready) {
      final riskAmount = balance * risk / 100;
      final perUnit = (entry - stop).abs();
      final units = riskAmount / perUnit;
      rows
        ..add(MapEntry('Amount at risk', fmt(riskAmount)))
        ..add(MapEntry('Position size (units)', units.toStringAsFixed(4)))
        ..add(MapEntry('Position value', fmt(units * entry)));
      if (target != null && target != entry) {
        final reward = (target - entry).abs() * units;
        rows
          ..add(MapEntry('Potential reward', fmt(reward)))
          ..add(MapEntry(
              'Risk : Reward', '1 : ${((target - entry).abs() / perUnit).toStringAsFixed(2)}'));
      }
      if (!_logged) {
        _logged = true;
        AnalyticsService.instance.logEvent('risk_calculator_used', {});
      }
    }

    return Scaffold(
      backgroundColor: AppTheme.bgColor(context),
      appBar: AppTopBar(title: 'Risk Calculator'),
      body: ListView(
        padding: const EdgeInsets.all(Insets.md),
        children: [
          _field('Account balance', _balance),
          _field('Risk per trade (%)', _riskPct),
          _field('Entry price', _entry),
          _field('Stop-loss price', _stop),
          _field('Take-profit price (optional)', _target),
          const SizedBox(height: Insets.sm),
          if (ready)
            Container(
              padding: const EdgeInsets.all(Insets.md),
              decoration: BoxDecoration(
                color: AppTheme.gold(context).withOpacity(0.08),
                borderRadius: BorderRadius.circular(Radii.lg),
                border: Border.all(
                    color: AppTheme.gold(context).withOpacity(0.3)),
              ),
              child: Column(
                children: [
                  for (final r in rows)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(r.key,
                              style: const TextStyle(
                                  color: AppColors.textSecondary)),
                          Text(r.value,
                              style: const TextStyle(
                                  fontWeight: FontWeight.w700)),
                        ],
                      ),
                    ),
                ],
              ),
            )
          else
            const Text(
                'Enter balance, risk %, entry and stop-loss to see your '
                'position size.',
                style: TextStyle(color: AppColors.textSecondary)),
          const SizedBox(height: Insets.md),
          const Text(
              'For education only. Not financial advice. Ignores fees, '
              'leverage and slippage.',
              style: TextStyle(fontSize: 11, color: AppColors.textSecondary)),
        ],
      ),
    );
  }
}
