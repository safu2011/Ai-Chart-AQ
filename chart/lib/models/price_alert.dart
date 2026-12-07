import 'dart:convert';

enum AlertCondition { above, below }

/// What an alert watches. [targetPrice] holds the threshold for every kind:
/// a price (price), a percentage (percentFromNow, change24h) or an RSI level
/// (rsi, 1h candles, period 14).
enum AlertKind { price, percentFromNow, change24h, rsi }

class PriceAlert {
  final String id;
  final String pair;
  final double targetPrice;
  final AlertCondition condition;
  final bool isActive;
  final DateTime createdAt;
  final DateTime? triggeredAt;
  final AlertKind kind;

  /// Price when a percentFromNow alert was created.
  final double? baseline;

  const PriceAlert({
    required this.id,
    required this.pair,
    required this.targetPrice,
    required this.condition,
    required this.isActive,
    required this.createdAt,
    this.triggeredAt,
    this.kind = AlertKind.price,
    this.baseline,
  });

  factory PriceAlert.create({
    required String pair,
    required double targetPrice,
    required AlertCondition condition,
    AlertKind kind = AlertKind.price,
    double? baseline,
  }) {
    return PriceAlert(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      pair: pair,
      targetPrice: targetPrice,
      condition: condition,
      isActive: true,
      createdAt: DateTime.now(),
      kind: kind,
      baseline: baseline,
    );
  }

  PriceAlert copyWith({
    bool? isActive,
    DateTime? triggeredAt,
  }) {
    return PriceAlert(
      id: id,
      pair: pair,
      targetPrice: targetPrice,
      condition: condition,
      isActive: isActive ?? this.isActive,
      createdAt: createdAt,
      triggeredAt: triggeredAt ?? this.triggeredAt,
      kind: kind,
      baseline: baseline,
    );
  }

  factory PriceAlert.fromJson(Map<String, dynamic> json) {
    return PriceAlert(
      id: json['id'] as String,
      pair: json['pair'] as String,
      targetPrice: (json['target_price'] as num).toDouble(),
      condition: json['condition'] == 'above'
          ? AlertCondition.above
          : AlertCondition.below,
      isActive: json['is_active'] as bool,
      createdAt: DateTime.parse(json['created_at'] as String),
      triggeredAt: json['triggered_at'] != null
          ? DateTime.parse(json['triggered_at'] as String)
          : null,
      kind: AlertKind.values.firstWhere(
        (k) => k.name == json['kind'],
        orElse: () => AlertKind.price,
      ),
      baseline: (json['baseline'] as num?)?.toDouble(),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'pair': pair,
        'target_price': targetPrice,
        'condition': condition == AlertCondition.above ? 'above' : 'below',
        'is_active': isActive,
        'created_at': createdAt.toIso8601String(),
        'triggered_at': triggeredAt?.toIso8601String(),
        'kind': kind.name,
        'baseline': baseline,
      };
}
