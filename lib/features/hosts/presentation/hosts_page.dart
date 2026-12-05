import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:spindle/core/presentation/spindle_brand.dart';
import 'package:spindle/core/presentation/system_navigation_insets.dart';
import 'package:spindle/core/presentation/theme_sheet.dart';
import 'package:spindle/core/theme/app_palette.dart';
import 'package:spindle/core/theme/theme_controller.dart';
import 'package:spindle/features/adb/data/spindle_adb_client.dart';
import 'package:spindle/features/backup/data/app_backup_service.dart';
import 'package:spindle/features/hosts/domain/saved_host.dart';
import 'package:spindle/features/hosts/domain/saved_hosts_repository.dart';
import 'package:spindle/features/hosts/presentation/host_form_page.dart';
import 'package:spindle/features/hosts/presentation/hosts_controller.dart';
import 'package:spindle/features/hosts/presentation/widgets/connection_fab.dart';
import 'package:spindle/features/hosts/presentation/widgets/host_card.dart';
import 'package:spindle/features/hosts/presentation/widgets/host_search_field.dart';
import 'package:spindle/features/hosts/presentation/widgets/hosts_hero.dart';
import 'package:spindle/features/hosts/presentation/widgets/message_state.dart';
import 'package:spindle/features/hosts/presentation/widgets/tag_filter_bar.dart';
import 'package:spindle/features/local_shell/domain/local_shell_instance.dart';
import 'package:spindle/features/local_shell/presentation/local_shell_controller.dart';
import 'package:spindle/features/local_shell/presentation/local_shell_instance_page.dart';
import 'package:spindle/features/local_shell/presentation/local_shell_setup_page.dart';
import 'package:spindle/features/local_shell/presentation/widgets/local_shell_section.dart';
import 'package:spindle/features/sftp/domain/file_export.dart';
import 'package:spindle/features/sftp/domain/sftp_repository.dart';
import 'package:spindle/features/sftp/presentation/sftp_browser_page.dart';
import 'package:spindle/features/terminal/domain/host_key_prompt.dart';
import 'package:spindle/features/terminal/domain/host_key_verifier.dart';
import 'package:spindle/features/terminal/domain/ssh_terminal_repository.dart';
import 'package:spindle/features/terminal/presentation/host_key_prompt_coordinator.dart';
import 'package:spindle/features/terminal/presentation/host_key_prompt_dialog.dart';
import 'package:spindle/features/terminal/presentation/terminal_keyboard_controller.dart';
import 'package:spindle/features/terminal/presentation/terminal_page.dart';
import 'package:spindle/features/terminal/presentation/terminal_workspace_controller.dart';
import 'package:spindle/features/terminal/presentation/trusted_keys_page.dart';
import 'package:spindle_vt/spindle_vt.dart';
import 'package:uuid/uuid.dart';

class HostsPage extends StatefulWidget {
  const HostsPage({
    required this.hostsController,
    required this.terminalRepository,
    required this.workspaceController,
    required this.localShellController,
    required this.themeController,
    required this.hostKeyVerifier,
    required this.promptCoordinator,
    required this.sftpRepository,
    required this.backupService,
    required this.fileExport,
    this.adbClient = const SpindleAdbClient(),
    super.key,
  });

  final HostsController hostsController;
  final SshTerminalRepository terminalRepository;
  final TerminalWorkspaceController workspaceController;
  final LocalShellController localShellController;
  final ThemeController themeController;
  final HostKeyVerifier hostKeyVerifier;
  final HostKeyPromptCoordinator promptCoordinator;
  final SftpRepository sftpRepository;
  final AppBackupService backupService;
  final FileExport fileExport;
  final SpindleAdbClient adbClient;

  @override
  State<HostsPage> createState() => _HostsPageState();
}

class _HostsPageState extends State<HostsPage> {
  final _searchController = TextEditingController();
  bool _terminalPageOpen = false;
  bool _showingHostKeyPrompt = false;
  String _query = '';
  String? _selectedTag;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(widget.hostsController.load());
      unawaited(widget.localShellController.refresh());
      _handlePromptChanged();
    });
    widget.promptCoordinator.addListener(_handlePromptChanged);
  }

  @override
  void dispose() {
    widget.promptCoordinator.removeListener(_handlePromptChanged);
    widget.promptCoordinator.rejectAll();
    _searchController.dispose();
    super.dispose();
  }

  void _handlePromptChanged() {
    if (_showingHostKeyPrompt || !mounted) return;
    if (widget.promptCoordinator.current == null) return;
    _showingHostKeyPrompt = true;
    Future<void>.microtask(() async {
      try {
        while (true) {
          final next = widget.promptCoordinator.current;
          if (next == null) break;
          final decision = await _requestHostKeyDecision(next);
          widget.promptCoordinator.resolve(next, decision);
        }
      } finally {
        _showingHostKeyPrompt = false;
      }
    });
  }

  Future<HostKeyDecision> _requestHostKeyDecision(
    HostKeyPromptRequest request,
  ) async {
    if (!mounted) return HostKeyDecision.reject;
    return await showHostKeyPromptDialog(context: context, request: request) ??
        HostKeyDecision.reject;
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.themeController.palette;
    return Scaffold(
      floatingActionButtonLocation: FloatingActionButtonLocation.endFloat,
      floatingActionButton: Padding(
        padding: const EdgeInsets.only(bottom: 24),
        child: ListenableBuilder(
          listenable: widget.hostsController,
          builder: (context, _) {
            final hideFab =
                !widget.hostsController.isLoading &&
                widget.hostsController.errorMessage == null &&
                widget.hostsController.hosts.isEmpty;
            return hideFab
                ? const SizedBox.shrink()
                : ConnectionFab(onTap: _openForm);
          },
        ),
      ),
      body: SpindleBackdrop(
        palette: palette,
        child: SafeArea(
          bottom: shouldApplyBottomSafeArea(context),
          child: Stack(
            children: [
              RefreshIndicator(
                color: Theme.of(context).colorScheme.primary,
                onRefresh: widget.hostsController.load,
                child: CustomScrollView(
                  slivers: [
                    SliverToBoxAdapter(
                      child: ListenableBuilder(
                        listenable: Listenable.merge([
                          widget.hostsController,
                          widget.workspaceController,
                        ]),
                        builder: (context, _) {
                          return HostsHero(
                            hostCount: widget.hostsController.hosts.length,
                            activeSessionCount:
                                widget.workspaceController.sessions.length,
                            onSettings: () => showThemeSheet(
                              context: context,
                              controller: widget.themeController,
                              backupService: widget.backupService,
                            ),
                            onTrustedKeys: _openTrustedKeys,
                            onOpenSessions:
                                widget.workspaceController.hasSessions
                                ? _openTerminalWorkspace
                                : null,
                          );
                        },
                      ),
                    ),
                    SliverToBoxAdapter(
                      child: ListenableBuilder(
                        listenable: Listenable.merge([
                          widget.workspaceController,
                          widget.themeController,
                        ]),
                        builder: (context, _) {
                          if (!widget.themeController.showLocalShell) {
                            return const SizedBox.shrink();
                          }
                          final activeInstanceIds = widget
                              .workspaceController
                              .sessions
                              .map(
                                (session) => localShellInstanceIdFromHostId(
                                  session.host.id,
                                ),
                              )
                              .whereType<String>()
                              .toSet();
                          return LocalShellSection(
                            controller: widget.localShellController,
                            activeInstanceIds: activeInstanceIds,
                            onAdd: _openLocalShellSetup,
                            onOpenInstance: _openLocalSession,
                            onManageInstance: _openLocalShellInstance,
                          );
                        },
                      ),
                    ),
                    ListenableBuilder(
                      listenable: Listenable.merge([
                        widget.hostsController,
                        widget.workspaceController,
                      ]),
                      builder: (context, _) => _buildBody(context),
                    ),
                  ],
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 24,
                child: IgnorePointer(
                  child: Text(
                    'Spindle by PhyLuke',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final controller = widget.hostsController;
    if (controller.isLoading) {
      return const SliverFillRemaining(
        hasScrollBody: false,
        child: Center(child: CircularProgressIndicator()),
      );
    }

    if (controller.errorMessage != null) {
      return SliverFillRemaining(
        hasScrollBody: false,
        child: MessageState(
          icon: Icons.error_outline,
          title: 'Something went wrong',
          message: controller.errorMessage!,
          actionLabel: 'Retry',
          onAction: controller.load,
        ),
      );
    }

    if (controller.hosts.isEmpty) {
      return SliverPadding(
        padding: const EdgeInsets.fromLTRB(18, 0, 18, 120),
        sliver: SliverList(
          delegate: SliverChildListDelegate.fixed([
            const _MachineSectionHeader(),
            const SizedBox(height: 24),
            MessageState(
              icon: Icons.dns_outlined,
              title: 'No saved machines yet',
              message:
                  'Add an SSH, ADB, or scrcpy machine and Spindle will store '
                  "its configuration in your device's secure storage.",
              actionLabel: 'Add machine',
              onAction: _openForm,
            ),
          ]),
        ),
      );
    }

    final filteredHosts = _filteredHosts(controller.sortedHosts);
    final tags = _tagsFor(controller.hosts);
    final isFiltered = _query.trim().isNotEmpty || _selectedTag != null;
    final canReorder =
        controller.sortMode == HostListSortMode.manual && !isFiltered;

    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 120),
      sliver: SliverMainAxisGroup(
        slivers: [
          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const _MachineSectionHeader(),
                const SizedBox(height: 12),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: HostSearchField(
                        controller: _searchController,
                        onChanged: (value) => setState(() => _query = value),
                        hasContent: _query.isNotEmpty || _selectedTag != null,
                        onClear: _clearFilters,
                      ),
                    ),
                    const SizedBox(width: 8),
                    _HostSortMenu(
                      value: controller.sortMode,
                      onChanged: widget.hostsController.setSortMode,
                    ),
                  ],
                ),
                if (tags.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  TagFilterBar(
                    tags: tags,
                    selectedTag: _selectedTag,
                    onSelected: (tag) {
                      setState(() {
                        _selectedTag = _selectedTag == tag ? null : tag;
                      });
                    },
                  ),
                ],
                const SizedBox(height: 16),
              ],
            ),
          ),
          if (filteredHosts.isEmpty)
            SliverToBoxAdapter(
              child: MessageState(
                icon: Icons.search_off,
                title: 'No matches',
                message: 'Try a different search or clear filters.',
                actionLabel: 'Clear',
                onAction: _clearFilters,
              ),
            )
          else if (canReorder)
            SliverReorderableList(
              itemCount: filteredHosts.length,
              onReorderItem: widget.hostsController.reorderManual,
              proxyDecorator: _reorderProxyDecorator,
              itemBuilder: (context, index) {
                final host = filteredHosts[index];
                return Padding(
                  key: ValueKey(host.id),
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _buildHostCard(
                    host,
                    dragHandle: ReorderableDragStartListener(
                      index: index,
                      child: const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 4),
                        child: Icon(Icons.drag_handle_rounded),
                      ),
                    ),
                  ),
                );
              },
            )
          else
            SliverList.list(
              children: [
                for (final host in filteredHosts) ...[
                  _buildHostCard(host),
                  const SizedBox(height: 8),
                ],
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildHostCard(SavedHost host, {Widget? dragHandle}) {
    return HostCard(
      host: host,
      active: widget.workspaceController.sessions.any(
        (session) => session.host.id == host.id,
      ),
      selectedTag: _selectedTag,
      onConnect: () => _connect(host),
      onAction: (action) => unawaited(_handleHostAction(action, host)),
      onTagTap: (tag) {
        setState(() {
          _selectedTag = _selectedTag == tag ? null : tag;
        });
      },
      dragHandle: dragHandle,
    );
  }

  Widget _reorderProxyDecorator(
    Widget child,
    int index,
    Animation<double> animation,
  ) {
    return AnimatedBuilder(
      animation: animation,
      builder: (context, child) {
        final lift = Curves.easeOut.transform(animation.value);
        return Transform.scale(
          scale: 1 + (0.015 * lift),
          child: Material(
            color: Colors.transparent,
            elevation: 8 * lift,
            shadowColor: Colors.black.withValues(alpha: 0.22),
            borderRadius: BorderRadius.circular(14),
            child: child,
          ),
        );
      },
      child: child,
    );
  }

  List<SavedHost> _filteredHosts(List<SavedHost> hosts) {
    final normalizedQuery = _query.trim().toLowerCase();
    return hosts.where((host) {
      final matchesTag =
          _selectedTag == null || host.tags.contains(_selectedTag);
      final matchesQuery =
          normalizedQuery.isEmpty ||
          host.name.toLowerCase().contains(normalizedQuery) ||
          host.host.toLowerCase().contains(normalizedQuery) ||
          host.username.toLowerCase().contains(normalizedQuery) ||
          host.protocol.name.toLowerCase().contains(normalizedQuery) ||
          host.tags.any((tag) => tag.toLowerCase().contains(normalizedQuery));
      return matchesTag && matchesQuery;
    }).toList();
  }

  List<String> _tagsFor(List<SavedHost> hosts) {
    final tags = <String>{};
    for (final host in hosts) {
      for (final tag in host.tags) {
        final trimmed = tag.trim();
        if (trimmed.isNotEmpty) tags.add(trimmed);
      }
    }
    final list = tags.toList();
    list.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return list;
  }

  void _clearFilters() {
    _searchController.clear();
    setState(() {
      _query = '';
      _selectedTag = null;
    });
  }

  Future<void> _openTerminalWorkspace() async {
    if (_terminalPageOpen) return;
    _terminalPageOpen = true;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => TerminalPage(
          workspace: widget.workspaceController,
          themeController: widget.themeController,
        ),
      ),
    );
    _terminalPageOpen = false;
  }

  Future<void> _openLocalShellSetup() async {
    final request = await Navigator.of(context).push<LocalShellSetupRequest>(
      MaterialPageRoute(
        builder: (_) =>
            LocalShellSetupPage(controller: widget.localShellController),
      ),
    );
    if (request == null) return;
    unawaited(
      widget.localShellController.installNew(
        request.distroId,
        name: request.name,
      ),
    );
  }

  void _openLocalShellInstance(LocalShellInstance instance) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => LocalShellInstancePage(
          controller: widget.localShellController,
          instanceId: instance.id,
          onOpenSession: (instance) =>
              _openLocalSession(instance, forceNew: true),
          onCloseSessions: _closeLocalSession,
        ),
      ),
    );
  }

  Future<void> _openLocalSession(
    LocalShellInstance instance, {
    bool forceNew = false,
  }) async {
    if (widget.localShellController.sharedStorageFeatureEnabled &&
        !widget.localShellController.sharedStorageAccessGranted) {
      await widget.localShellController.requestSharedStorageAccess();
      if (!widget.localShellController.sharedStorageAccessGranted) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Grant file access, then open the shell again.'),
          ),
        );
        return;
      }
    }
    final existing = widget.workspaceController.sessions
        .where(
          (session) =>
              localShellInstanceIdFromHostId(session.host.id) == instance.id,
        )
        .toList();
    if (!forceNew && existing.isNotEmpty) {
      widget.workspaceController.activate(existing.first);
    } else {
      widget.workspaceController.open(
        widget.localShellController.localHost(
          instance,
          sessionNumber: existing.length + 1,
        ),
      );
    }
    unawaited(widget.localShellController.markOpened(instance.id));
    if (!mounted) return;
    await _openTerminalWorkspace();
  }

  Future<void> _closeLocalSession(String instanceId) async {
    final sessions = widget.workspaceController.sessions.where(
      (session) =>
          localShellInstanceIdFromHostId(session.host.id) == instanceId,
    );
    for (final session in List.of(sessions)) {
      await widget.workspaceController.close(session);
    }
  }

  Future<void> _openTrustedKeys() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => TrustedKeysPage(
          verifier: widget.hostKeyVerifier,
          adbClient: widget.adbClient,
          themeController: widget.themeController,
        ),
      ),
    );
  }

  Future<void> _openFiles(SavedHost host) async {
    await widget.hostsController.markConnected(host);
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SftpBrowserPage(
          host: host,
          repository: widget.sftpRepository,
          fileExport: widget.fileExport,
          themeController: widget.themeController,
        ),
      ),
    );
  }

  Future<void> _connect(SavedHost host) async {
    await widget.hostsController.markConnected(host);
    if (!mounted) return;
    switch (host.protocol) {
      case MachineProtocol.ssh:
        widget.workspaceController.open(host);
        await _openTerminalWorkspace();
      case MachineProtocol.adb:
        await _openAdbOrScrcpySession(host);
      case MachineProtocol.scrcpy:
        await _launchScrcpySession(host);
    }
  }

  Future<void> _launchScrcpySession(SavedHost host) async {
    try {
      await widget.adbClient.startScrcpy(
        host: host.host.trim(),
        port: host.port,
        keyRef: host.thisMachineActiveKey,
        screenOff: true,
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Failed to start scrcpy: $e')));
    }
  }

  Future<void> _openAdbOrScrcpySession(SavedHost host) async {
    if (host.protocol == MachineProtocol.adb) {
      widget.workspaceController.open(host);
      await _openTerminalWorkspace();
      return;
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) =>
            _AdbScrcpyTerminalPage(
              host: host,
              adbClient: widget.adbClient,
              themeController: widget.themeController,
            ),
      ),
    );
  }

  Future<void> _openForm([SavedHost? host]) async {
    final savedHost = await Navigator.of(context).push<SavedHost>(
      MaterialPageRoute(
        builder: (_) =>
            HostFormPage(host: host, themeController: widget.themeController),
      ),
    );
    if (savedHost != null) {
      await widget.hostsController.upsert(savedHost);
    }
  }

  Future<void> _handleHostAction(HostAction action, SavedHost host) async {
    switch (action) {
      case HostAction.files:
        await _openFiles(host);
      case HostAction.edit:
        await _openForm(host);
      case HostAction.duplicate:
        await _duplicate(host);
      case HostAction.copyAddress:
        await Clipboard.setData(ClipboardData(text: host.endpoint));
        if (!mounted) return;
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Copied ${host.endpoint}')));
      case HostAction.delete:
        await _confirmDelete(host);
    }
  }

  Future<void> _duplicate(SavedHost host) async {
    final keepSecrets = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Duplicate machine'),
        content: const Text(
          'Copy the saved password and key material into the new machine?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Without secrets'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Copy secrets'),
          ),
        ],
      ),
    );
    if (keepSecrets == null) return;
    final base = keepSecrets
        ? host
        : host.copyWith(password: '', privateKey: '', passphrase: '');
    await widget.hostsController.upsert(
      base.copyWith(
        id: const Uuid().v4(),
        name: '"${host.name}" Copy',
        clearLastConnectedAt: true,
      ),
    );
  }

  Future<void> _confirmDelete(SavedHost host) async {
    final shouldDelete = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete machine?'),
        content: Text('Spindle will forget "${host.name}".'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (shouldDelete ?? false) {
      await widget.hostsController.remove(host);
    }
  }
}

class _MachineSectionHeader extends StatelessWidget {
  const _MachineSectionHeader();

  @override
  Widget build(BuildContext context) {
    return const Text('Saved machines');
  }
}

class _HostSortMenu extends StatelessWidget {
  const _HostSortMenu({required this.value, required this.onChanged});

  final HostListSortMode value;
  final ValueChanged<HostListSortMode> onChanged;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<HostListSortMode>(
      tooltip: 'Sort machines',
      initialValue: value,
      onSelected: onChanged,
      icon: const Icon(Icons.sort_rounded),
      itemBuilder: (context) => const [
        PopupMenuItem(
          value: HostListSortMode.lastConnected,
          child: Text('Recently connected'),
        ),
        PopupMenuItem(value: HostListSortMode.name, child: Text('Name (A-Z)')),
        PopupMenuItem(value: HostListSortMode.added, child: Text('Date added')),
        PopupMenuItem(
          value: HostListSortMode.manual,
          child: Text('Manual order'),
        ),
      ],
    );
  }
}

class _AdbQuickKey {
const _AdbQuickKey({
required this.label,
required this.command,
required this.icon,
this.isClear = false,
this.displayCommand,
});

final String label;
final String command;
final IconData icon;
final bool isClear;
final String? displayCommand;
}

class _TerminalPaintNotifier extends ChangeNotifier {
  void repaint() => notifyListeners();
}

class _AdbScrcpyTerminalPage extends StatefulWidget {
const _AdbScrcpyTerminalPage({
  required this.host,
  required this.adbClient,
  required this.themeController,
});

final SavedHost host;
final SpindleAdbClient adbClient;
final ThemeController themeController;

@override
State<_AdbScrcpyTerminalPage> createState() => _AdbScrcpyTerminalPageState();
}

class _AdbScrcpyTerminalPageState extends State<_AdbScrcpyTerminalPage> {
static const String _ipWifiCommand =
    "wifiInfo=\$(dumpsys wifi 2>/dev/null | grep -m 1 'mWifiInfo'); "
    "supplicant=\$(printf '%s\\n' \"\$wifiInfo\" | sed -n 's/.*Supplicant state: \\([^,]*\\).*/\\1/p'); "
    'linkInfo=\$(ip -o link show dev wlan0 2>/dev/null); '
    'linkState=\$(cat /sys/class/net/wlan0/operstate 2>/dev/null); '
    "if [ \"\$supplicant\" = COMPLETED ]; then printf 'Wi-Fi status: Connected\\n'; "
    "elif [ -n \"\$supplicant\" ]; then printf 'Wi-Fi status: %s\\n' \"\$supplicant\"; "
    "else printf 'Wi-Fi status: %s\\n' \"\${linkState:-Unknown}\"; fi; "
    "printf 'Interface: wlan0\\n'; printf '%s\\n' \"\$linkInfo\" | "
    "awk '{for (i=1;i<=NF;i++) {if (\$i==\"mtu\") mtu=\$(i+1); if (\$i==\"link/ether\") mac=\$(i+1)}} "
    "END {if (mac) print \"MAC address: \" mac; if (mtu) print \"MTU: \" mtu}'; "
    "ip -4 -o addr show dev wlan0 2>/dev/null | awk '{print \"IPv4 address: \" \$4; if (\$5 == \"brd\") print \"Broadcast: \" \$6}'; "
    "ip -6 -o addr show dev wlan0 scope global 2>/dev/null | awk '{print \"IPv6 address: \" \$4}'; "
    "ip -4 route show table all 2>/dev/null | awk '/^default/ && /dev wlan0/ "
    "{for (i=1;i<=NF;i++) if (\$i==\"via\") {print \"Gateway: \" \$(i+1); exit}}'; "
    "dnsLine=\$(dumpsys connectivity 2>/dev/null | grep -m 1 -o 'DnsAddresses: \\[[^]]*\\]'); "
    "if [ -n \"\$dnsLine\" ]; then printf '%s\\n' \"\$dnsLine\" | "
    "sed 's/DnsAddresses: //; s/\\///g' | awk '{print \"DNS servers: \" \$0}'; fi; "
    'for dnsProp in net.dns1 net.dns2 net.dns3 net.dns4; do '
    'dnsValue=\$(getprop "\$dnsProp" 2>/dev/null); '
    'if [ -n "\$dnsValue" ] && [ "\$dnsValue" != 0.0.0.0 ]; '
    "then printf 'DNS server: %s\\n' \"\$dnsValue\"; fi; done; "
    "ip -4 -o addr show scope global 2>/dev/null | awk '\$2 != \"wlan0\" {print \"Other interface: \" \$2 \" \" \$4}'; "
    'proxy=\$(settings get global http_proxy 2>/dev/null); '
    'if [ -z "\$proxy" ] || [ "\$proxy" = null ] || [ "\$proxy" = :0 ]; '
    "then printf 'Proxy: None\\n'; else printf 'Proxy: %s\\n' \"\$proxy\"; fi; "
    "wifiDetails=\$(printf '%s\\n' \"\$wifiInfo\" | "
    "awk -F', ' '{sub(/^.*mWifiInfo /,\"\"); for (i=1;i<=NF;i++) print \"  \" \$i}'); "
    "if [ -n \"\$wifiDetails\" ]; then printf 'Wi-Fi details:\\n%s\\n' \"\$wifiDetails\"; "
    "else printf 'Wi-Fi radio details: Unavailable\\n'; fi";

static const List<_AdbQuickKey> _quickKeys = [
_AdbQuickKey(
  label: 'Battery',
  command: 'dumpsys battery',
  icon: Icons.battery_std_rounded,
),
_AdbQuickKey(
  label: 'Device info',
  command:
      'echo "Model: \$(getprop ro.product.model)"; echo "Android: \$(getprop ro.build.version.release)"; echo "Display: \$(wm size) @ \$(wm density)dpi"; echo "Kernel: \$(uname -r)"',
  icon: Icons.info_outline_rounded,
  displayCommand: 'Device info',
),
_AdbQuickKey(
  label: 'IP / Wi-Fi',
  command: _ipWifiCommand,
  icon: Icons.wifi_rounded,
  displayCommand: 'IP / Wi-Fi summary',
),
_AdbQuickKey(
  label: 'Processes',
  command: 'ps -A | head -n 25',
  icon: Icons.memory_rounded,
),
_AdbQuickKey(
  label: 'Storage',
  command: 'df -h /data /sdcard 2>/dev/null || df -h',
  icon: Icons.storage_rounded,
),
_AdbQuickKey(
  label: 'Clear',
  command: '',
  icon: Icons.clear_all_rounded,
  isClear: true,
),
];

final FocusNode _terminalFocus = FocusNode();
final TextEditingController _inputController = TextEditingController();
final ScrollController _scrollController = ScrollController();
final StringBuffer _terminalOutput = StringBuffer();
late final Terminal _terminal = Terminal(maxLines: 10000);
late final TerminalKeyboardController _terminalKeyboard =
    TerminalKeyboardController(defaultInputHandler);
late final TerminalController _terminalController = TerminalController(
  pointerInputs: const PointerInputs.none(),
);
final _TerminalPaintNotifier _terminalPaintNotifier =
    _TerminalPaintNotifier();
StreamSubscription<String?>? _shellOutputSubscription;
Timer? _terminalResizeTimer;
int _pendingTerminalColumns = 80;
int _pendingTerminalRows = 24;
int _pendingTerminalPixelWidth = 0;
int _pendingTerminalPixelHeight = 0;
bool _busy = false;
  bool _commandRunning = false;
bool _quickCommandRunning = false;
bool _interactiveShellOpen = false;
String _promptPrefix = 'adb';

@override
void initState() {
super.initState();
_promptPrefix = '${widget.host.host.trim()}:${widget.host.port}';
_terminal.inputHandler = _terminalKeyboard;
_terminal.onOutput = _sendTerminalInput;
_terminal.onResize = _handleTerminalResize;
if (widget.host.protocol == MachineProtocol.adb) {
  _shellOutputSubscription = widget.adbClient.interactiveShellOutput().listen(
    _handleShellOutput,
    onError: (Object error) {
      if (!mounted) return;
      setState(() => _interactiveShellOpen = false);
      _appendLine('ADB shell error: $error');
    },
  );
}
unawaited(_connectAndProbe());
}

void _focusSoftKeyboard() {
if (!mounted) return;
_terminalFocus.requestFocus();
}

@override
void dispose() {
_terminalResizeTimer?.cancel();
unawaited(_shellOutputSubscription?.cancel());
if (widget.host.protocol == MachineProtocol.adb) {
  unawaited(widget.adbClient.closeInteractiveShell());
}
_inputController.dispose();
_terminalFocus.dispose();
_scrollController.dispose();
_terminalController.dispose();
_terminalKeyboard.dispose();
_terminalPaintNotifier.dispose();
super.dispose();
}

void _appendLine(String text) {
if (!mounted) return;
final normalized = text.replaceAll('\r\n', '\n').replaceAll('\r', '');
if (widget.host.protocol == MachineProtocol.adb) {
  _terminalOutput.write('$normalized\n');
  final terminalText = normalized.replaceAll('\n', '\r\n');
  _terminal.write('$terminalText\r\n');
  _terminalPaintNotifier.repaint();
  return;
}
final shouldFollow = !_scrollController.hasClients ||
    _scrollController.position.extentAfter < 64;
setState(() {
  if (_terminalOutput.isNotEmpty && !_terminalOutput.toString().endsWith('\n')) {
    _terminalOutput.write('\n');
  }
  _terminalOutput.write(normalized);
  if (!normalized.endsWith('\n')) _terminalOutput.write('\n');
});
_scheduleFollowOutput(shouldFollow);
}

void _appendAdbQuickCommand(String commandLabel) {
  if (!mounted) return;
  _terminalOutput.write('$commandLabel\n\n');
  _terminal.write('$commandLabel\r\n\r\n');
  _terminalPaintNotifier.repaint();
}

void _appendShellOutput(String text) {
if (!mounted || text.isEmpty) return;
if (widget.host.protocol == MachineProtocol.adb) {
  _terminalOutput.write(text);
  _terminal.write(text);
  _terminalPaintNotifier.repaint();
  return;
}
final normalized = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
final shouldFollow = !_scrollController.hasClients ||
    _scrollController.position.extentAfter < 64;
setState(() => _terminalOutput.write(normalized));
_scheduleFollowOutput(shouldFollow);
}

void _sendTerminalInput(String text) {
  if (text.isEmpty || !_interactiveShellOpen) return;
  unawaited(
    widget.adbClient.writeInteractiveShell(text).catchError((Object error) {
      if (mounted) _appendLine('ADB input error: $error');
    }),
  );
}

void _handleTerminalResize(
  int columns,
  int rows,
  int pixelWidth,
  int pixelHeight,
) {
  _pendingTerminalColumns = columns;
  _pendingTerminalRows = rows;
  _pendingTerminalPixelWidth = pixelWidth;
  _pendingTerminalPixelHeight = pixelHeight;
  _terminalResizeTimer?.cancel();
  _terminalResizeTimer = Timer(const Duration(milliseconds: 200), () {
    if (!mounted || !_interactiveShellOpen) return;
    unawaited(
      widget.adbClient.resizeInteractiveShell(
        columns: _pendingTerminalColumns,
        rows: _pendingTerminalRows,
        pixelWidth: _pendingTerminalPixelWidth,
        pixelHeight: _pendingTerminalPixelHeight,
      ),
    );
  });
}

void _sendTerminalKey(TerminalKey key, {bool control = false}) {
  _terminal.keyInput(
    key,
    ctrl: control || _terminalKeyboard.ctrl,
    alt: _terminalKeyboard.alt,
  );
  _terminalKeyboard.clearModifiers();
  _focusSoftKeyboard();
}

void _scheduleFollowOutput(bool shouldFollow) {
if (!shouldFollow) return;
WidgetsBinding.instance.addPostFrameCallback((_) {
  if (!_scrollController.hasClients) return;
  _scrollController.animateTo(
    _scrollController.position.maxScrollExtent,
    duration: const Duration(milliseconds: 120),
    curve: Curves.easeOut,
  );
});
}

void _handleShellOutput(String? text) {
if (text == null) {
  if (mounted && _interactiveShellOpen) {
    setState(() => _interactiveShellOpen = false);
    _appendLine('ADB shell session closed.');
  }
  return;
}
_appendShellOutput(text);
}

Future<void> _copyTerminalOutput() async {
final text = _plainTerminalText(_terminalOutput.toString());
if (text.isEmpty) return;
await Clipboard.setData(ClipboardData(text: text));
if (!mounted) return;
ScaffoldMessenger.of(context).showSnackBar(
  const SnackBar(content: Text('Terminal output copied.')),
);
}

String _plainTerminalText(String raw) {
  final rows = <List<int>>[<int>[]];
  var row = 0;
  var column = 0;
  var escape = false;
  var csi = false;
  var osc = false;
  for (final rune in raw.runes) {
    if (osc) {
      if (rune == 0x07) {
        osc = false;
        escape = false;
      } else if (escape && rune == 0x5c) {
        osc = false;
        escape = false;
      } else {
        escape = rune == 0x1b;
      }
      continue;
    }
    if (escape) {
      if (!csi && rune == 0x5d) {
        osc = true;
        escape = false;
      } else if (csi && rune >= 0x40 && rune <= 0x7e) {
        csi = false;
        escape = false;
      } else if (!csi && rune == 0x5b) {
        csi = true;
      } else if (!csi) {
        escape = false;
      }
      continue;
    }
    if (rune == 0x1b) {
      escape = true;
      continue;
    }
    if (rune == 0x0d) {
      column = 0;
      continue;
    }
    if (rune == 0x0a) {
      rows.add(<int>[]);
      row++;
      column = 0;
      continue;
    }
    if (rune == 0x08) {
      if (column > 0) column--;
      continue;
    }
    if (rune == 0x09) {
      column = ((column ~/ 8) + 1) * 8;
      continue;
    }
    if (rune < 0x20 || rune == 0x7f) continue;
    final cells = rows[row];
    while (cells.length <= column) {
      cells.add(0x20);
    }
    cells[column++] = rune;
  }
  return rows.map((cells) => String.fromCharCodes(cells).trimRight()).join('\n');
}

void _runQuickKey(_AdbQuickKey item) {
if (item.isClear) {
  _clearTerminal();
  return;
}
unawaited(
  _executeCommand(
    item.command,
    quickButton: true,
    displayCommand: item.displayCommand,
  ),
);
}

void _clearTerminal() {
if (!mounted) return;
setState(() {
  _terminalOutput.clear();
  _terminal.buffer.clear();
  _terminal.buffer.setCursor(0, 0);
});
_terminalPaintNotifier.repaint();
}

Future<void> _connectAndProbe() async {
if (_busy) return;
final cleanHost = widget.host.host.trim();
final port = widget.host.port;
if (cleanHost.isEmpty || port < 1 || port > 65535) {
  _appendLine('ADB error: Invalid host or port ($cleanHost:$port).');
  return;
}
setState(() {
  _busy = true;
  if (widget.host.protocol == MachineProtocol.adb) {
    _interactiveShellOpen = false;
  }
});
_appendLine(
  'Connecting (${widget.host.protocol.name}) to $cleanHost:$port...',
);
try {
  final res = await widget.adbClient
      .testConnection(
        host: cleanHost,
        port: port,
        keyRef: widget.host.thisMachineActiveKey,
      )
      .timeout(const Duration(seconds: 15));
  if (!mounted) return;
  final model = res.model.isEmpty ? 'device' : res.model;
  setState(() {
    _promptPrefix = '$model@${res.host}:$port';
  });
  _appendLine('Connected to ${res.host}:$port ($model)');
  if (widget.host.protocol == MachineProtocol.adb) {
    _appendLine('Starting persistent ADB shell...');
    await widget.adbClient.openInteractiveShell();
    if (!mounted) return;
    setState(() => _interactiveShellOpen = true);
    await widget.adbClient.resizeInteractiveShell(
      columns: _terminal.viewWidth,
      rows: _terminal.viewHeight,
      pixelWidth: _pendingTerminalPixelWidth,
      pixelHeight: _pendingTerminalPixelHeight,
    );
  }
  if (widget.host.protocol == MachineProtocol.scrcpy) {
    _appendLine(
      'ADB transport ready for scrcpy session on ${res.host}:$port.',
    );
  }
} catch (e) {
  if (!mounted) return;
  _appendLine('ADB error: $e');
} finally {
  if (mounted) {
    setState(() => _busy = false);
  }
}
}

Future<void> _stopCommand() async {
  if (_quickCommandRunning) {
    try {
      await widget.adbClient.cancelShell();
      if (mounted) {
        _appendLine('Stop requested. Waiting for the quick command to finish...');
      }
    } catch (e) {
      if (mounted) _appendLine('Could not stop command: $e');
    }
    return;
  }
  if (widget.host.protocol == MachineProtocol.adb && _interactiveShellOpen) {
    try {
      await widget.adbClient.writeInteractiveShell('\u0003');
    } catch (e) {
      if (mounted) _appendLine('Could not send Ctrl+C: $e');
    }
    return;
  }
  if (!_commandRunning) return;

  try {
    await widget.adbClient.cancelShell();
    if (mounted) {
      _appendLine('Stop requested. Waiting for the ADB stream to close...');
    }
  } catch (e) {
    if (mounted) {
      _appendLine('Could not stop command: $e');
    }
  }
}
Future<void> _executeCommand(
  String rawCommand, {
  bool quickButton = false,
  String? displayCommand,
}) async {
  final cmd = rawCommand.trim();
  if (cmd.isEmpty || _busy) return;

  setState(() {
    _busy = true;
    _commandRunning = true;
    _quickCommandRunning = quickButton;
    _inputController.clear();
  });

  try {
    if (widget.host.protocol == MachineProtocol.adb && !quickButton) {
      await widget.adbClient.writeInteractiveShell('$cmd\r');
      return;
    }
    if (widget.host.protocol == MachineProtocol.adb && quickButton) {
      _appendAdbQuickCommand(displayCommand ?? cmd);
    } else {
      _appendLine('$_promptPrefix\$ ${displayCommand ?? cmd}');
      if (quickButton) _appendLine('');
    }
    final out = await widget.adbClient
        .shell(cmd)
        .timeout(const Duration(seconds: 30));

    if (!mounted) return;
    _appendLine(out.trim().isEmpty ? '(no output)' : out.trimRight());
  } catch (e) {
    if (!mounted) return;

    final message = e.toString().toLowerCase();
    if (message.contains('adb_cancelled') ||
        message.contains('cancelled')) {
      _appendLine('Command stopped.');
    } else {
      _appendLine('Shell error: $e');
    }
  } finally {
    if (mounted) {
      setState(() {
        _busy = false;
        _commandRunning = false;
        _quickCommandRunning = false;
      });
    }
  }
}
@override
Widget build(BuildContext context) {
final theme = Theme.of(context);
final colorScheme = theme.colorScheme;
final isScrcpy = widget.host.protocol == MachineProtocol.scrcpy;

return Scaffold(
  backgroundColor: colorScheme.surfaceContainerLowest,
  appBar: AppBar(
    backgroundColor: colorScheme.surface,
    title: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${widget.host.name} (${widget.host.protocol.name.toUpperCase()})',
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w800,
          ),
        ),
        Text(
          '${widget.host.host.trim()}:${widget.host.port}',
          style: TextStyle(
            fontFamily: 'monospace',
            fontSize: 12,
            color: colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    ),
    actions: [
      if (_commandRunning ||
          (widget.host.protocol == MachineProtocol.adb && _interactiveShellOpen))
        IconButton(
          tooltip: widget.host.protocol == MachineProtocol.adb
              ? 'Send Ctrl+C'
              : 'Stop command',
          onPressed: _stopCommand,
          icon: const Icon(Icons.stop_circle_outlined, size: 22),
        ),
      IconButton(
        tooltip: 'Copy terminal output',
        onPressed: _terminalOutput.isEmpty && !_interactiveShellOpen
            ? null
            : _copyTerminalOutput,
        icon: const Icon(Icons.copy_all_rounded, size: 20),
      ),
      IconButton(
        tooltip: 'Reconnect',
        onPressed: _busy ? null : _connectAndProbe,
        icon: const Icon(Icons.refresh_rounded, size: 20),
      ),
      IconButton(
        tooltip: 'Clear terminal',
        onPressed: _clearTerminal,
        icon: const Icon(Icons.delete_sweep_outlined, size: 20),
      ),
    ],
  ),
  body: SafeArea(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          color: colorScheme.surface,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: SizedBox(
            height: 36,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _quickKeys.length,
              separatorBuilder: (_, _) => const SizedBox(width: 6),
              itemBuilder: (context, index) {
                final keyItem = _quickKeys[index];
                return ActionChip(
                  avatar: Icon(keyItem.icon, size: 15),
                  label: Text(keyItem.label),
                  onPressed: (!keyItem.isClear && _busy)
                      ? null
                      : () => _runQuickKey(keyItem),
                );
              },
            ),
          ),
        ),
        Expanded(
          child: isScrcpy
              ? LayoutBuilder(
                  builder: (context, constraints) => ListView(
                    controller: _scrollController,
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
                    children: [
                      SelectableText(
                        _terminalOutput.toString(),
                        style: TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 12.5,
                          color: colorScheme.onSurface,
                        ),
                      ),
                      SizedBox(height: constraints.maxHeight * 0.42),
                    ],
                  ),
                )
              : ListenableBuilder(
                  listenable: _terminalPaintNotifier,
                  builder: (context, _) => TerminalView(
                    _terminal,
                    controller: _terminalController,
                    focusNode: _terminalFocus,
                    deleteDetection: true,
                    keyboardType: TextInputType.visiblePassword,
                    theme: widget.themeController.palette.terminalThemeFor(
                      theme.brightness,
                    ),
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                    alwaysShowCursor: true,
                  ),
                ),
        ),
        if (!isScrcpy)
          Container(
            color: colorScheme.surface,
            height: 44,
            child: ListenableBuilder(
              listenable: _terminalKeyboard,
              builder: (context, _) => ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                children: [
                  ActionChip(
                    label: const Text('Tab'),
                    onPressed: () => _sendTerminalKey(TerminalKey.tab),
                  ),
                  ActionChip(
                    label: const Text('Esc'),
                    onPressed: () => _sendTerminalKey(TerminalKey.escape),
                  ),
                  ActionChip(
                    label: const Text('Ctrl'),
                    avatar: _terminalKeyboard.ctrl
                        ? const Icon(Icons.check, size: 16)
                        : null,
                    onPressed: () {
                      _terminalKeyboard.ctrl = !_terminalKeyboard.ctrl;
                      _focusSoftKeyboard();
                    },
                  ),
                  ActionChip(
                    label: const Text('Alt'),
                    avatar: _terminalKeyboard.alt
                        ? const Icon(Icons.check, size: 16)
                        : null,
                    onPressed: () {
                      _terminalKeyboard.alt = !_terminalKeyboard.alt;
                      _focusSoftKeyboard();
                    },
                  ),
                  ActionChip(
                    label: const Text('↑'),
                    onPressed: () => _sendTerminalKey(TerminalKey.arrowUp),
                  ),
                  ActionChip(
                    label: const Text('↓'),
                    onPressed: () => _sendTerminalKey(TerminalKey.arrowDown),
                  ),
                  ActionChip(
                    label: const Text('←'),
                    onPressed: () => _sendTerminalKey(TerminalKey.arrowLeft),
                  ),
                  ActionChip(
                    label: const Text('→'),
                    onPressed: () => _sendTerminalKey(TerminalKey.arrowRight),
                  ),
                  ActionChip(
                    label: const Text('Home'),
                    onPressed: () => _sendTerminalKey(TerminalKey.home),
                  ),
                  ActionChip(
                    label: const Text('End'),
                    onPressed: () => _sendTerminalKey(TerminalKey.end),
                  ),
                  ActionChip(
                    label: const Text('PgUp'),
                    onPressed: () => _sendTerminalKey(TerminalKey.pageUp),
                  ),
                  ActionChip(
                    label: const Text('PgDn'),
                    onPressed: () => _sendTerminalKey(TerminalKey.pageDown),
                  ),
                  ActionChip(
                    label: const Text('Ctrl+C'),
                    onPressed: () => _sendTerminalKey(
                      TerminalKey.keyC,
                      control: true,
                    ),
                  ),
                  ActionChip(
                    label: const Text('Ctrl+D'),
                    onPressed: () => _sendTerminalKey(
                      TerminalKey.keyD,
                      control: true,
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (isScrcpy)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Text(
              'scrcpy ADB transport session active.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        if (isScrcpy)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
            child: TextField(
              controller: _inputController,
              focusNode: _terminalFocus,
              textInputAction: TextInputAction.send,
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 14,
                color: colorScheme.onSurface,
              ),
              decoration: InputDecoration(
                hintText: 'Tap to type a shell command',
                filled: true,
                fillColor: colorScheme.surfaceContainerHighest,
                border: const OutlineInputBorder(),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
              ),
              onTap: _focusSoftKeyboard,
              onSubmitted: (value) => unawaited(_executeCommand(value)),
            ),
          ),
      ],
    ),
  ),
);
}
}
