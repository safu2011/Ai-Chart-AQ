import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/constants/app_constants.dart';
import '../core/theme/app_theme.dart';
import '../features/providers.dart';
import '../providers/ads_provider.dart';
import '../services/analytics_service.dart';
import '../services/credits_service.dart';

/// "Watch ads, earn free credits" card.
///
/// Rule (see AppConstants): [AppConstants.rewardedAdsPerCredit] ads = 1
/// credit, at most [AppConstants.rewardedCreditsPerDay] credits per day.
/// Hidden for Pro users and whenever ads cannot be served (no consent, ads
/// switched off, or the session ad/click safety cap was reached).
class EarnCreditCard extends StatefulWidget {
  const EarnCreditCard({super.key, required this.source});

  /// Where the card is shown (analytics): home | store | no_credits
  final String source;

  @override
  State<EarnCreditCard> createState() => _EarnCreditCardState();
}

class _EarnCreditCardState extends State<EarnCreditCard> {
  final _progress = CreditsService.instance.rewardedProgress;
  bool _busy = false;
  bool _viewLogged = false;

  @override
  void initState() {
    super.initState();
    _progress.addListener(_onProgress);
    _load();
  }

  @override
  void dispose() {
    _progress.removeListener(_onProgress);
    super.dispose();
  }

  void _onProgress() => setState(() {});

  Future<void> _load() async {
    final progress = await CreditsService.instance.getRewardedProgress();
    if (!mounted) return;
    final ads = AdsProvider.getProvider();
    ads.rewardedDailyCapReached = progress.capReached;
    if (!progress.capReached && ads.canOfferRewardedCredit) {
      // Not preloaded here any more: only users who tap "watch" ever see
      // the ad, so showRewardedForCredit() loads it on demand.
      if (!_viewLogged) {
        _viewLogged = true;
        AnalyticsService.instance.rewardedOfferView(widget.source);
      }
    }
  }

  Future<void> _watch() async {
    if (_busy) return;
    final messenger = ScaffoldMessenger.of(context);
    final sub = context.read<SubscriptionProvider>();
    final analytics = AnalyticsService.instance;
    final ads = AdsProvider.getProvider();

    setState(() => _busy = true);
    analytics.rewardedAdRequested(widget.source);

    final earned = await ads.showRewardedForCredit();

    if (!earned) {
      if (!mounted) return;
      if (!ads.canOfferRewardedCredit) {
        analytics.rewardedAdUnavailable('not_allowed');
      } else {
        analytics.rewardedAdUnavailable('no_fill_or_closed');
      }
      messenger.showSnackBar(const SnackBar(
        content: Text(
            'No reward this time. Watch the full ad to earn credit, or try '
            'again in a moment.'),
      ));
      setState(() => _busy = false);
      return;
    }

    // Saved even if the user already left this screen: the ad was watched.
    final progress = await CreditsService.instance.registerRewardedAdWatched();
    analytics.rewardedAdCompleted(
        adsWatched: progress.adsWatched, granted: progress.creditGranted);
    if (progress.capReached) analytics.rewardedCapReached();
    ads.rewardedDailyCapReached = progress.capReached;
    await sub.reloadBalances();
    if (mounted) setState(() => _busy = false);
    if (!messenger.mounted) return;

    if (progress.creditGranted) {
      messenger.showSnackBar(const SnackBar(
        content: Text('You earned 1 free credit!'),
      ));
    } else {
      final remaining = AppConstants.rewardedAdsPerCredit - progress.adsWatched;
      messenger.showSnackBar(SnackBar(
        content: Text(
            'Ad watched. $remaining more ${remaining == 1 ? 'ad' : 'ads'} '
            'for a free credit.'),
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    // Re-evaluate when Pro status / ad state changes.
    final isPro = context.watch<SubscriptionProvider>().isPro;
    final progress = _progress.value;
    if (isPro || progress == null) return const SizedBox.shrink();

    final ads = AdsProvider.getProvider();
    final capReached = progress.capReached;
    // When the daily cap is reached keep the card visible (so users know
    // when to come back); otherwise only show it when an ad can be served.
    if (!capReached && !ads.canOfferRewardedCredit) {
      return const SizedBox.shrink();
    }

    final gold = AppTheme.gold(context);
    final textPrimary = AppTheme.textPrimary(context);
    final textSecondary = AppTheme.textSecondary(context);
    final perCredit = AppConstants.rewardedAdsPerCredit;

    final title = capReached
        ? 'Free credits claimed for today'
        : 'Earn a free credit';
    final subtitle = capReached
        ? 'Come back tomorrow to earn more.'
        : 'Watch $perCredit short ads = 1 credit '
            '(${progress.adsWatched}/$perCredit watched) · '
            '${progress.creditsLeftToday} left today';

    return Padding(
      padding: const EdgeInsets.only(bottom: Insets.md),
      child: Container(
      padding: const EdgeInsets.symmetric(
          horizontal: Insets.md, vertical: Insets.sm + 4),
      decoration: BoxDecoration(
        color: AppTheme.cardColor(context),
        borderRadius: BorderRadius.circular(Radii.lg),
        border: Border.all(color: gold.withOpacity(0.35)),
      ),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: gold.withOpacity(0.12),
              shape: BoxShape.circle,
            ),
            child: Icon(Icons.play_circle_fill_rounded, color: gold, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: textPrimary)),
                const SizedBox(height: 2),
                Text(subtitle,
                    style: TextStyle(
                        fontSize: 11, color: textSecondary, height: 1.3)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (!capReached)
            SizedBox(
              height: 34,
              child: ElevatedButton(
                onPressed: _busy ? null : _watch,
                style: ElevatedButton.styleFrom(
                  backgroundColor: gold,
                  foregroundColor: AppTheme.bgColor(context),
                  elevation: 0,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(Radii.full)),
                ),
                child: _busy
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('Watch ad',
                        style: TextStyle(
                            fontSize: 12, fontWeight: FontWeight.w700)),
              ),
            ),
        ],
      ),
    ),
    );
  }
}
