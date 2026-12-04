import 'dart:io';

import 'package:purchases_flutter/purchases_flutter.dart';

import '../core/constants/app_constants.dart';

/// Subscription tier derived from active entitlement + product identifier.
enum SubscriptionTier {
  none,    // No active subscription
  weekly,  // weekly:weekly
  monthly, // monthly:monthly
  yearly,  // yearly:yearly
}

/// Wraps RevenueCat SDK — all IAP and subscription logic lives here.
class SubscriptionService {
  static final SubscriptionService instance = SubscriptionService._();
  SubscriptionService._();

  Future<void>? _initFuture;

  /// Idempotent and safe to call concurrently: RevenueCat is configured once
  /// and every caller awaits the same future. Startup no longer blocks the
  /// first frame on this (ANR fix) — each RevenueCat call below awaits it.
  Future<void> init() => _initFuture ??= _configure();

  Future<void> _configure() async {
    await Purchases.setLogLevel(LogLevel.warn);
    final config = PurchasesConfiguration(
      Platform.isAndroid
          ? AppConstants.revenueCatApiKeyAndroid
          : AppConstants.revenueCatApiKeyIos,
    );
    await Purchases.configure(config);
  }

  Future<bool> isPro() async {
    try {
      await init();
      final info = await Purchases.getCustomerInfo();
      return info.entitlements.active.containsKey(AppConstants.rcProEntitlement);
    } catch (_) {
      return false;
    }
  }

  Future<SubscriptionTier> getActiveSubscriptionTier() async {
    try {
      await init();
      final info = await Purchases.getCustomerInfo();
      if (!info.entitlements.active.containsKey(AppConstants.rcProEntitlement)) {
        return SubscriptionTier.none;
      }
      final activeSubscriptions = info.activeSubscriptions;
      for (final productId in activeSubscriptions) {
        if (productId == AppConstants.rcYearlySubId || productId.contains('yearly')) {
          return SubscriptionTier.yearly;
        }
        if (productId == AppConstants.rcMonthlySubId || productId.contains('monthly')) {
          return SubscriptionTier.monthly;
        }
        if (productId == AppConstants.rcWeeklySubId || productId.contains('weekly')) {
          return SubscriptionTier.weekly;
        }
      }
      return SubscriptionTier.monthly;
    } catch (_) {
      return SubscriptionTier.none;
    }
  }

  /// Returns credits allotted per cycle for a given tier.
  int creditsForTier(SubscriptionTier tier) {
    switch (tier) {
      case SubscriptionTier.weekly:  return AppConstants.weeklyCreditsPerCycle;
      case SubscriptionTier.monthly: return AppConstants.monthlyCreditsPerCycle;
      case SubscriptionTier.yearly:  return AppConstants.yearlyCreditsPerCycle;
      case SubscriptionTier.none:    return 0;
    }
  }

  /// The renewal/expiration timestamp RevenueCat reports for the active
  /// "pro" entitlement. Used as the anchor to detect a new billing cycle.
  Future<DateTime?> getEntitlementExpirationDate(CustomerInfo info) async {
    final ent = info.entitlements.active[AppConstants.rcProEntitlement];
    if (ent == null) return null;
    final raw = ent.expirationDate; // ISO8601 string from RC
    if (raw == null) return null;
    return DateTime.tryParse(raw);
  }

  Future<Offerings?> fetchOfferings() async {
    try {
      await init();
      return await Purchases.getOfferings();
    } catch (_) {
      return null;
    }
  }

  Future<CustomerInfo> purchase(Package package) async {
    await init();
    final result = await Purchases.purchase(
      PurchaseParams.package(package),
    );
    // Revenue is logged automatically by Firebase as `in_app_purchase`
    // (imported into Google Ads) — no duplicate custom purchase event.
    return result.customerInfo;
  }

  // ── One-time (consumable) credit packs ────────────────────────────────────

  /// Fetches the consumable credit-pack products from the store. Returns an
  /// empty list if they are not configured / the network is unavailable.
  Future<List<StoreProduct>> fetchIapProducts(List<String> productIds) async {
    try {
      await init();
      return await Purchases.getProducts(
        productIds,
        productCategory: ProductCategory.nonSubscription,
      );
    } catch (_) {
      return [];
    }
  }

  /// Purchases a consumable credit pack. RevenueCat consumes it automatically,
  /// so the same pack can be bought again and again.
  Future<PurchaseResult> purchaseIapProduct(StoreProduct product) async {
    await init();
    final result =
        await Purchases.purchase(PurchaseParams.storeProduct(product));
    // Revenue is logged automatically by Firebase as `in_app_purchase`
    // (imported into Google Ads) — no duplicate custom purchase event.
    return result;
  }

  Future<CustomerInfo> restore() async {
    await init();
    return Purchases.restorePurchases();
  }

  Future<CustomerInfo?> getCustomerInfo() async {
    try {
      await init();
      return await Purchases.getCustomerInfo();
    } catch (_) {
      return null;
    }
  }
}