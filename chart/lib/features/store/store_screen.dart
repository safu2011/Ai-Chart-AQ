import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/constants/app_constants.dart';
import '../../core/theme/app_theme.dart';
import '../../services/analytics_service.dart';
import '../../services/screen_tracker.dart';
import '../../services/remote_config_service.dart';
import '../../widgets/shared_widgets.dart';
import '../iap/credit_packs_screen.dart';
import '../paywall/paywall_screen.dart';
import '../providers.dart';

/// Single purchase screen with two tabs: **Credits** (one-time packs) and
/// **Subscription** (Pro plans). Replaces the separate CreditPacksScreen and
/// PaywallScreen.
///
/// Which tab is pre-selected is controlled by the Remote Config boolean
/// `showCreditsScreenFirst`:
///   true  → Credits tab
///   false → Subscription tab
class StoreScreen extends StatefulWidget {
  const StoreScreen({super.key, this.source = 'unknown'});

  /// Where the screen was opened from (analytics funnel breakdown).
  final String source;

  @override
  State<StoreScreen> createState() => _StoreScreenState();
}

class _StoreScreenState extends State<StoreScreen>
    with SingleTickerProviderStateMixin {
  static const int _creditsTab = 0;
  static const int _subscriptionTab = 1;

  late final TabController _tabController;
  final Set<int> _viewedTabs = {};

  @override
  void initState() {
    super.initState();
    final initialIndex = RemoteConfigService.showCreditsScreenFirst
        ? _creditsTab
        : _subscriptionTab;
    _tabController = TabController(
      length: 2,
      vsync: this,
      initialIndex: initialIndex,
    );
    _tabController.addListener(_onTabChanged);

    AnalyticsService.instance.storeView(widget.source, _tabName(initialIndex));
    _logTabView(initialIndex);
  }

  String _tabName(int i) => i == _creditsTab ? 'credits' : 'subscription';

  void _onTabChanged() {
    // Fires twice per change (animation start + end); act once it settles.
    if (_tabController.indexIsChanging) return;
    final i = _tabController.index;
    AnalyticsService.instance.storeTabSelected(_tabName(i));
    _logTabView(i);
  }

  /// Keeps the existing funnel events: screen views per tab plus the first
  /// `credit_packs_view` / `paywall_view` of each tab in this visit.
  void _logTabView(int i) {
    final analytics = AnalyticsService.instance;
    ScreenTracker.instance.switchTo(i == _creditsTab ? 'credit_packs' : 'paywall');
    if (_viewedTabs.add(i)) {
      if (i == _creditsTab) {
        analytics.creditPacksView(widget.source);
      } else {
        analytics.paywallView(widget.source);
      }
    }
  }

  @override
  void dispose() {
    _tabController.removeListener(_onTabChanged);
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sub = context.watch<SubscriptionProvider>();
    // Block back navigation and tab switching while a purchase is running.
    final busy = sub.isIapPurchasing || sub.isLoading;
    final gold = AppTheme.gold(context);

    return PopScope(
      canPop: !busy,
      child: Scaffold(
        backgroundColor: AppTheme.bgColor(context),
        appBar: AppTopBar(
          title: 'Credits & Pro',
          showBack: !busy,
        ),
        body: Column(
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(
                  Insets.md, Insets.sm, Insets.md, 0),
              child: Container(
                decoration: BoxDecoration(
                  color: AppTheme.cardColor(context),
                  borderRadius: BorderRadius.circular(Radii.full),
                  border: Border.all(color: AppTheme.borderColor(context)),
                ),
                padding: const EdgeInsets.all(4),
                child: IgnorePointer(
                  ignoring: busy,
                  child: TabBar(
                    controller: _tabController,
                    indicatorSize: TabBarIndicatorSize.tab,
                    dividerColor: Colors.transparent,
                    indicator: BoxDecoration(
                      color: gold,
                      borderRadius: BorderRadius.circular(Radii.full),
                    ),
                    labelColor: AppTheme.bgColor(context),
                    unselectedLabelColor: AppTheme.textSecondary(context),
                    labelStyle: const TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w700),
                    unselectedLabelStyle: const TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w600),
                    tabs: const [
                      Tab(
                        height: 40,
                        iconMargin: EdgeInsets.zero,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.bolt_rounded, size: 16),
                            SizedBox(width: 6),
                            Text('Credits'),
                          ],
                        ),
                      ),
                      Tab(
                        height: 40,
                        iconMargin: EdgeInsets.zero,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.workspace_premium_rounded, size: 16),
                            SizedBox(width: 6),
                            Text('Subscription'),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Expanded(
              child: TabBarView(
                controller: _tabController,
                // No swiping mid-purchase.
                physics: busy ? const NeverScrollableScrollPhysics() : null,
                children: const [
                  CreditPacksTab(),
                  SubscriptionTab(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
