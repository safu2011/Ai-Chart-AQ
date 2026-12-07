# Analytics events — AI Chart Analysis

All events are sent through `lib/services/analytics_service.dart` (Firebase Analytics / GA4).
Every screen also logs a `screen_view` with a real screen name, so GA4 no longer shows everything as `MainActivity`.

User property: **`user_tier`** = `free` | `pro` (use it as a comparison/segment in any report).

## Screens (`screen_view` → `firebase_screen`)

`splash`, `onboarding_guide`, `home`, `image_preview`, `analysis_result`, `history`, `live_chart`, `alerts`, `settings`, `paywall` (Store → Subscription tab), `credit_packs` (Store → Credits tab), `exit`

## Events

| Area | Event | Parameters |
|---|---|---|
| Onboarding | `get_started_tap` | `first_launch` (1/0) |
| | `onboarding_start` | – |
| | `onboarding_complete` / `onboarding_skip` | `step` |
| Core analysis | `image_source_selected` | `source` (gallery / camera) |
| | `image_pick_cancelled` | `source` |
| | `image_selected` | `source` (gallery / camera / share) |
| | `image_cropped` | – |
| | `image_preview_confirm` | `annotated`, `source` |
| | `analysis_started` | `source` |
| | `analysis_success` | `asset_type`, `sentiment`, `credit_source` (iapCredit / subscriptionCredit / freeSlot), `duration_ms`, `invalid_image` |
| | `analysis_failed` | `reason` (http_401, http_429, network_*, parse_error, offline, service_unavailable, no_credits_race), `duration_ms` |
| | `analysis_no_credits` | `is_pro` |
| | `out_of_credits` | `where` |
| | `result_share` | – |
| | `result_report_open` / `result_report_sent` | `reason` |
| Monetisation | `store_view` | `source`, `initial_tab` (credits / subscription — from Remote Config `showCreditsScreenFirst`) |
| | `store_tab_selected` | `tab` |
| | `paywall_view` | `source` (home_free_card, home_pro_card, settings, …) |
| | `paywall_plan_selected` | `plan` |
| | `credit_packs_view` | `source` (launch_no_credits, home_no_credits, analysis_no_credits, credits_badge, shared_image_no_credits, analysis_result) |
| | `credit_pack_selected` | `product_id` |
| | `purchase_started` / `purchase_success` / `purchase_cancelled` / `purchase_failed` | `type` (subscription / credit_pack), `product_id`, `error` |
| | `restore_started` / `restore_completed` / `restore_failed` | `is_pro` / `error` |
| Live chart | `chart_pair_selected` | `pair` |
| | `chart_timeframe_selected` | `interval` |
| | `chart_favorite_toggled` | `pair`, `favorite` |
| Alerts | `alert_created` | `pair`, `condition` |
| | `alert_deleted`, `alert_toggled` | `active` |
| | `notification_permission` | `granted` |
| History | `history_item_open`, `history_item_delete`, `history_cleared` | – |
| Settings / misc | `theme_changed` | `mode` |
| | `guide_opened` | `source` |
| | `rate_prompt_shown` | `type` (in_app_review / dialog) |
| | `rate_tap` | `source` |
| | `privacy_options_opened` | – |
| | `exit_confirmed` | – |

Revenue: Google Play purchases are logged automatically as **`in_app_purchase`** (value + currency) — that is the event imported into Google Ads. The old custom `purchase` event was removed because it double-counted revenue.

## Suggested funnels (GA4 → Explore → Funnel exploration)

1. **First-run activation** (open funnel off, "time to next step" on):
   `first_open` → `get_started_tap` → `onboarding_complete` (or `onboarding_skip`) → `image_selected` → `analysis_started` → `analysis_success`
2. **Core analysis** (repeat users, any session):
   `screen_view (home)` → `image_source_selected` → `image_selected` → `image_preview_confirm` → `analysis_started` → `analysis_success` → `result_share`
   Breakdown by `source` and `user_tier`; check `analysis_failed.reason` for the drop between started → success.
3. **Monetisation**:
   `out_of_credits` → `store_view` → `credit_packs_view` (or `paywall_view`) → `credit_pack_selected` / `paywall_plan_selected` → `purchase_started` → `purchase_success`
   Breakdown by `source` to see which entry point converts; `purchase_cancelled` shows price friction.
4. **Feature adoption**: compare event counts per user for `screen_view` by `firebase_screen` (Engagement → Pages and screens) and the feature events (`chart_pair_selected`, `alert_created`, `history_item_open`).

Tip: after the new version has been live for a day, mark **`analysis_success`** and **`purchase_success`** as key events in GA4 (Admin → Events → star) so they appear in conversion reports.

## Screen engagement events (every screen, automatic)

Sent by `lib/services/screen_tracker.dart` for **every** screen, so funnels and
"time on screen" work everywhere without per-screen code. Every event carries
`screen` (the names listed above). Time on screen counts only while the app is
in the foreground.

| Event | Parameters | Use it to |
|---|---|---|
| `screen_enter` | `from`, `nav_type` (launch / forward / back / replace / tab), `nav_index`, `returning` | Build screen-to-screen funnels; see which screens users come back to |
| `screen_exit` | `to`, `nav_type`, `duration_ms`, `duration_bucket` (0-3s / 3-10s / 10-30s / 30-60s / 1-3m / 3m+), `taps`, `scroll_pct`, `nav_index` | Where users drop off, and how long they stay on each screen |
| `screen_bounce` | `duration_ms` | Screens left in < 3 s without a tap |
| `screen_first_tap` | `time_to_first_tap_ms` | Screens users read but do not interact with |
| `screen_scroll` | `percent` (25 / 50 / 75 / 100) | How far down a screen people scroll (ad placement) |
| `screen_background` / `screen_resume` | `duration_ms` / `away_ms` | Where users leave the app |
| `session_depth` | `screens` (3 / 5 / 10 / 20), `unique_screens` | Session length in screens |
| `cta_tap` | `element` (quick_live_chart, quick_alerts, quick_history, quick_forex, quick_risk_calculator, settings_icon, credits_card_free, credits_card_pro, settings_upgrade_pro, result_buy_credits, live_chart_analyze, live_chart_fullscreen) | Which buttons lead onward from a screen |

To use them in GA4: register `screen`, `from`, `nav_type`, `duration_bucket`, `element` as **event-scoped custom dimensions** (Admin → Custom definitions), and `duration_ms`, `taps`, `scroll_pct` as **custom metrics** (standard unit; ms for duration).

Extra funnels:
5. **Screen path**: `screen_enter(screen=home)` → `screen_enter(screen=image_preview)` → `screen_enter(screen=analysis_result)`; add `screen_exit` filtered by `duration_bucket` to find slow / abandoned screens.
6. **Ad placement review**: table of `screen_exit` average `duration_ms` and `screen_scroll` counts per `screen` — long dwell + high scroll = good native/banner slots; high `screen_bounce` = keep ad-free.

## Interstitial ads

An interstitial is shown on every **3rd screen change**, forward **or back** (`userInteractionCounterLimit = 3`, `interstital_timer_in_seconds = 0` — set in Remote Config `Ads_configuration`, which overrides the in-app defaults). Not counted: purchase screens (paywall / credit packs), the exit screen, dialogs, bottom sheets and the fullscreen chart. Per-session cap `ads_show_counter_limit` and click cap `ads_clicked_counter_limit` still apply; Pro users never see ads.

## Remote Config: `showCreditsScreenFirst` (Boolean)

Controls which tab the merged Store screen (Credits + Subscription) opens on: `true` → Credits, `false` → Subscription. In-app default: `true`. To A/B test it, create a Firebase A/B test on this parameter with `purchase_success` (or `in_app_purchase`) as the goal and compare `store_view.initial_tab`.
