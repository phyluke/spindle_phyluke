import 'package:flutter/material.dart';
import 'package:spindle/core/theme/app_palette.dart';

class SpindleWordmark extends StatelessWidget {
  const SpindleWordmark({
    super.key,
    this.size = 28,
    this.showSubtitle = false,
    this.subtitle = 'SSH workspaces',
  });

  final double size;
  final bool showSubtitle;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SpindleGlyph(size: size * 0.95),
        SizedBox(width: size * 0.4),
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'S P I И D L E',
              style: theme.textTheme.headlineSmall?.copyWith(
                fontSize: size * 0.78,
                height: 1,
                fontWeight: FontWeight.w900,
                letterSpacing: -0.4,
              ),
            ),
            if (showSubtitle) ...[
              SizedBox(height: size * 0.18),
              Text(
                subtitle,
                style: theme.textTheme.labelMedium?.copyWith(
                  fontSize: size * 0.4,
                  color: theme.colorScheme.onSurfaceVariant,
                  letterSpacing: 0.6,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

class SpindleGlyph extends StatelessWidget {
  const SpindleGlyph({super.key, this.size = 28, this.color});

  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return const SizedBox.shrink();
  }
}


class SpindleSectionLabel extends StatelessWidget {
  const SpindleSectionLabel(this.label, {super.key});

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Text(
      label.toUpperCase(),
      style: theme.textTheme.labelSmall?.copyWith(
        letterSpacing: 1.1,
        fontWeight: FontWeight.w700,
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
  }
}

class SpindleBackdrop extends StatelessWidget {
  const SpindleBackdrop({
    super.key,
    required this.palette,
    required this.child,
  });

  final AppPalette palette;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [colorScheme.surface, colorScheme.surfaceContainerLow],
        ),
      ),
      child: child,
    );
  }
}
