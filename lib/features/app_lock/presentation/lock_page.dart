import 'package:flutter/material.dart';
import 'package:spindle/core/presentation/spindle_brand.dart';
import 'package:spindle/core/presentation/system_navigation_insets.dart';
import 'package:spindle/core/presentation/theme_sheet.dart';
import 'package:spindle/core/theme/theme_controller.dart';
import 'package:spindle/features/app_lock/presentation/app_lock_controller.dart';

class LockPage extends StatefulWidget {
  const LockPage({
    required this.controller,
    required this.themeController,
    super.key,
  });

  final AppLockController controller;
  final ThemeController themeController;

  @override
  State<LockPage> createState() => _LockPageState();
}

class _LockPageState extends State<LockPage> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => widget.controller.unlock(),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([widget.controller, widget.themeController]),
      builder: (context, _) {
        final status = widget.controller.status;
        final checking = status == AppLockStatus.checking;
        final unavailable = status == AppLockStatus.unavailable;
        final theme = Theme.of(context);
        final colorScheme = theme.colorScheme;
        final palette = widget.themeController.palette;

        return Scaffold(
          body: SpindleBackdrop(
            palette: palette,
            child: SafeArea(
              bottom: shouldApplyBottomSafeArea(context),
              child: Stack(
                children: [
                  Align(
                    alignment: Alignment.topRight,
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: IconButton(
                        tooltip: 'Appearance',
                        icon: const Icon(Icons.palette_outlined),
                        color: colorScheme.onSurfaceVariant,
                        onPressed: () => showThemeSheet(
                          context: context,
                          controller: widget.themeController,
                        ),
                      ),
                    ),
                  ),
                  Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 380),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const _UnlockHero(),
                            const SizedBox(height: 32),
                            const SpindleWordmark(size: 36),
                            const SizedBox(height: 14),
                            Text(
                              widget.controller.message ??
                                  'Private SSH workspaces, protected locally.',
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: unavailable
                                    ? colorScheme.error
                                    : colorScheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 32),
                            SizedBox(
                              width: double.infinity,
                              child: FilledButton.icon(
                                onPressed: checking
                                    ? null
                                    : widget.controller.unlock,
                                icon: checking
                                    ? SizedBox.square(
                                        dimension: 18,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2.4,
                                          color: colorScheme.onPrimary,
                                        ),
                                      )
                                    : const Icon(Icons.lock_open_rounded),
                                label: Text(unavailable ? 'Retry' : 'Unlock'),
                              ),
                            ),
                            if (unavailable) ...[
                              const SizedBox(height: 10),
                              SizedBox(
                                width: double.infinity,
                                child: OutlinedButton(
                                  onPressed:
                                      widget.controller.continueWithoutAuth,
                                  child: const Text('Continue without auth'),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                  Align(
                    alignment: Alignment.bottomCenter,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: Text(
                        'Local shell • Remote Hosts • Live Devices in one thread',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _UnlockHero extends StatelessWidget {
  const _UnlockHero();

  @override
  Widget build(BuildContext context) {
    return Image.asset(
      'assets/icon/spindle_lock_logo.png',
      width: 140,
      height: 140,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.high,
      semanticLabel: 'Spindle logo',
    );
  }
}
