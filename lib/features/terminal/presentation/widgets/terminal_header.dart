import 'package:flutter/material.dart';
import 'package:spindle/core/theme/app_palette.dart';
import 'package:spindle/features/terminal/presentation/terminal_session_controller.dart';

class TerminalHeader extends StatelessWidget {
  const TerminalHeader({
    required this.session,
    required this.palette,
    required this.brightness,
    required this.onBack,
    required this.onReconnect,
    required this.onCopyOutput,
    required this.onPasteClipboard,
    required this.onClearOutput,
    super.key,
  });

  final TerminalSessionController session;
  final AppPalette palette;
  final Brightness brightness;
  final VoidCallback onBack;
  final VoidCallback onReconnect;
  final VoidCallback onCopyOutput;
  final VoidCallback onPasteClipboard;
  final VoidCallback onClearOutput;

  @override
  Widget build(BuildContext context) {
    final foreground = palette.foregroundFor(brightness);
    final muted = palette.mutedForegroundFor(brightness);
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
      decoration: BoxDecoration(
        color: palette.canvasFor(brightness),
        border: Border(
          bottom: BorderSide(color: palette.hairlineFor(brightness)),
        ),
      ),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Machines',
            color: foreground,
            icon: const Icon(Icons.arrow_back_rounded),
            onPressed: onBack,
          ),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  session.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: foreground,
                    fontWeight: FontWeight.w800,
                    fontSize: 15,
                    letterSpacing: -0.1,
                  ),
                ),
                Text(
                  session.host.endpoint,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: 'monospace',
                    color: muted,
                    fontSize: 11.5,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Copy terminal output',
            color: foreground,
            icon: const Icon(Icons.copy_rounded),
            onPressed: onCopyOutput,
          ),
          IconButton(
            tooltip: 'Paste clipboard into terminal',
            color: foreground,
            icon: const Icon(Icons.content_paste_rounded),
            onPressed: onPasteClipboard,
          ),
          IconButton(
            tooltip: 'Clear terminal',
            color: foreground,
            icon: const Icon(Icons.delete_sweep_outlined),
            onPressed: onClearOutput,
          ),
          IconButton(
            tooltip: 'Reconnect',
            color: foreground,
            icon: const Icon(Icons.refresh_rounded),
            onPressed: onReconnect,
          ),
        ],
      ),
    );
  }
}
