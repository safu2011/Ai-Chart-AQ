import 'package:flutter/material.dart';

import '../main.dart' show navigatorKey;
import '../services/rating_service.dart';
import '../services/update_service.dart';

/// Wraps the whole app (MaterialApp.builder). When UpdateService says the
/// installed build is below `min_version_code`, the app is replaced by a
/// blocking "Update required" screen. For `latest_version_code` it shows a
/// dismissible dialog once a day.
class UpdateGate extends StatefulWidget {
  final Widget child;
  const UpdateGate({required this.child, super.key});

  @override
  State<UpdateGate> createState() => _UpdateGateState();
}

class _UpdateGateState extends State<UpdateGate> {
  bool _optionalShownThisSession = false;

  @override
  void initState() {
    super.initState();
    UpdateService.instance.status.addListener(_onStatus);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onStatus());
  }

  @override
  void dispose() {
    UpdateService.instance.status.removeListener(_onStatus);
    super.dispose();
  }

  Future<void> _onStatus() async {
    if (UpdateService.instance.status.value != UpdateStatus.optional) return;
    if (_optionalShownThisSession) return;
    if (!await UpdateService.instance.shouldShowOptionalPrompt()) return;
    final ctx = navigatorKey.currentContext;
    if (ctx == null || !mounted) return;
    _optionalShownThisSession = true;
    await UpdateService.instance.markOptionalPromptShown();
    if (!ctx.mounted) return;
    showDialog<void>(
      context: ctx,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('Update available'),
        content: const Text(
            'A new version of Chart AI is available with improvements and fixes.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(),
            child: const Text('Later'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.of(dialogCtx).pop();
              RatingService.instance.openPlayStore();
            },
            child: const Text('Update'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<UpdateStatus>(
      valueListenable: UpdateService.instance.status,
      builder: (context, status, _) {
        // The app stays mounted underneath (other code uses navigatorKey),
        // an opaque full-screen overlay blocks every interaction.
        return Stack(
          children: [
            widget.child,
            if (status == UpdateStatus.required)
              const Positioned.fill(child: _ForceUpdateScreen()),
          ],
        );
      },
    );
  }
}

class _ForceUpdateScreen extends StatelessWidget {
  const _ForceUpdateScreen();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Material(
        color: theme.scaffoldBackgroundColor,
        child: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.system_update,
                      size: 72, color: theme.colorScheme.primary),
                  const SizedBox(height: 24),
                  Text('Update required',
                      style: theme.textTheme.headlineSmall
                          ?.copyWith(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 12),
                  Text(
                    'This version of Chart AI is no longer supported. '
                    'Please update from Google Play to continue.',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 28),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: () => RatingService.instance.openPlayStore(),
                      child: const Padding(
                        padding: EdgeInsets.symmetric(vertical: 14),
                        child: Text('Update now'),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
