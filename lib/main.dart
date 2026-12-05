import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:spindle/core/presentation/system_navigation_insets.dart';
import 'package:spindle/core/theme/app_theme.dart';
import 'package:spindle/core/theme/theme_controller.dart';
import 'package:spindle/core/theme/theme_preferences_repository.dart';
import 'package:spindle/features/adb/data/adb_terminal_repository.dart';
import 'package:spindle/features/adb/data/spindle_adb_client.dart';
import 'package:spindle/features/app_lock/data/local_app_authenticator.dart';
import 'package:spindle/features/app_lock/presentation/app_lock_controller.dart';
import 'package:spindle/features/app_lock/presentation/lock_page.dart';
import 'package:spindle/features/backup/data/app_backup_service.dart';
import 'package:spindle/features/hosts/data/secure_saved_hosts_repository.dart';
import 'package:spindle/features/hosts/presentation/hosts_controller.dart';
import 'package:spindle/features/hosts/presentation/hosts_page.dart';
import 'package:spindle/features/local_shell/data/local_terminal_repository.dart';
import 'package:spindle/features/local_shell/local_shell_licenses.dart';
import 'package:spindle/features/local_shell/presentation/local_shell_controller.dart';
import 'package:spindle/features/sftp/data/dart_ssh_sftp_repository.dart';
import 'package:spindle/features/sftp/data/file_picker_file_export.dart';
import 'package:spindle/features/sftp/domain/file_export.dart';
import 'package:spindle/features/sftp/domain/sftp_repository.dart';
import 'package:spindle/features/terminal/data/connectivity_plus_network.dart';
import 'package:spindle/features/terminal/data/dart_ssh_terminal_repository.dart';
import 'package:spindle/features/terminal/data/mosh_terminal_repository.dart';
import 'package:spindle/features/terminal/data/routing_terminal_repository.dart';
import 'package:spindle/features/terminal/data/secure_host_key_verifier.dart';
import 'package:spindle/features/terminal/domain/host_key_verifier.dart';
import 'package:spindle/features/terminal/domain/ssh_terminal_repository.dart';
import 'package:spindle/features/terminal/presentation/host_key_prompt_coordinator.dart';
import 'package:spindle/features/terminal/presentation/terminal_background_keepalive.dart';
import 'package:spindle/features/terminal/presentation/terminal_workspace_controller.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  registerLocalShellLicenses();
  unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));

  const secureStorage = FlutterSecureStorage();
  final themeController = ThemeController(
    const ThemePreferencesRepository(secureStorage),
  );
  final lockController = AppLockController(LocalAppAuthenticator());
  final hostsController = HostsController(
    const SecureSavedHostsRepository(secureStorage),
  );
  final promptCoordinator = HostKeyPromptCoordinator();
  final hostKeyVerifier = SecureHostKeyVerifier(
    secureStorage,
    promptCoordinator,
  );
  final localShellController = LocalShellController();
  const adbClient = SpindleAdbClient();
  final terminalRepository = RoutingTerminalRepository(
    ssh: DartSshTerminalRepository(hostKeyVerifier),
    mosh: MoshTerminalRepository(hostKeyVerifier),
    local: LocalTerminalRepository(
      resolveLaunch: localShellController.requireLaunch,
    ),
    adb: const AdbTerminalRepository(adbClient),
  );
  final workspaceController = TerminalWorkspaceController(
    terminalRepository,
    ConnectivityPlusNetwork(),
  );
  final sftpRepository = DartSshSftpRepository(hostKeyVerifier);
  final backupService = AppBackupService(
    hostsController: hostsController,
    themeController: themeController,
    hostKeyVerifier: hostKeyVerifier,
  );
  const fileExport = FilePickerFileExport();

  unawaited(themeController.load());

  runApp(
    SpindleApp(
      themeController: themeController,
      lockController: lockController,
      hostsController: hostsController,
      terminalRepository: terminalRepository,
      workspaceController: workspaceController,
      localShellController: localShellController,
      hostKeyVerifier: hostKeyVerifier,
      promptCoordinator: promptCoordinator,
      sftpRepository: sftpRepository,
      backupService: backupService,
      fileExport: fileExport,
    ),
  );
}

class SpindleApp extends StatefulWidget {
  const SpindleApp({
    required this.themeController,
    required this.lockController,
    required this.hostsController,
    required this.terminalRepository,
    required this.workspaceController,
    required this.localShellController,
    required this.hostKeyVerifier,
    required this.promptCoordinator,
    required this.sftpRepository,
    required this.backupService,
    required this.fileExport,
    super.key,
  });

  final ThemeController themeController;
  final AppLockController lockController;
  final HostsController hostsController;
  final SshTerminalRepository terminalRepository;
  final TerminalWorkspaceController workspaceController;
  final LocalShellController localShellController;
  final HostKeyVerifier hostKeyVerifier;
  final HostKeyPromptCoordinator promptCoordinator;
  final SftpRepository sftpRepository;
  final AppBackupService backupService;
  final FileExport fileExport;

  @override
  State<SpindleApp> createState() => _SpindleAppState();
}

class _SpindleAppState extends State<SpindleApp> with WidgetsBindingObserver {
  final _backgroundKeepalive = const TerminalBackgroundKeepalive();
  AppLifecycleState _lifecycleState = AppLifecycleState.resumed;
  bool _keepaliveRunning = false;
  int _keepaliveSessionCount = 0;
  bool _notificationPermissionRequested = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.workspaceController.addListener(_syncBackgroundKeepalive);
    widget.themeController.addListener(_syncTerminalPreferences);
    _syncTerminalPreferences();
  }

  void _syncTerminalPreferences() {
    widget.workspaceController.setEnterSequence(
      widget.themeController.terminalEnterSequence,
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycleState = state;
    _syncBackgroundKeepalive();

    if (state == AppLifecycleState.resumed) {
      for (final session in widget.workspaceController.sessions) {
        session.forceResize();
      }
    }
  }

  void _syncBackgroundKeepalive() {
    final sessionCount = widget.workspaceController.liveSessionCount;
    _maybeRequestNotificationPermission(sessionCount);
    final shouldRun =
        sessionCount > 0 &&
        (_lifecycleState == AppLifecycleState.hidden ||
            _lifecycleState == AppLifecycleState.paused);

    if (shouldRun == _keepaliveRunning &&
        (!shouldRun || sessionCount == _keepaliveSessionCount)) {
      return;
    }

    _keepaliveRunning = shouldRun;
    _keepaliveSessionCount = shouldRun ? sessionCount : 0;
    unawaited(
      (shouldRun
              ? _backgroundKeepalive.start(sessionCount: sessionCount)
              : _backgroundKeepalive.stop())
          .catchError((_) {
            _keepaliveRunning = !shouldRun;
            _keepaliveSessionCount = 0;
          }),
    );
  }

  void _maybeRequestNotificationPermission(int sessionCount) {
    if (_notificationPermissionRequested ||
        sessionCount == 0 ||
        _lifecycleState != AppLifecycleState.resumed ||
        defaultTargetPlatform != TargetPlatform.android) {
      return;
    }
    _notificationPermissionRequested = true;
    unawaited(
      _backgroundKeepalive.requestNotificationPermission().catchError((_) {}),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.workspaceController.removeListener(_syncBackgroundKeepalive);
    widget.themeController.removeListener(_syncTerminalPreferences);
    unawaited(_backgroundKeepalive.stop());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.themeController,
      builder: (context, _) {
        return MaterialApp(
          title: 'S P I И D L E',
          debugShowCheckedModeBanner: false,
          theme: AppTheme.build(
            brightness: Brightness.light,
            palette: widget.themeController.palette,
          ),
          darkTheme: AppTheme.build(
            brightness: Brightness.dark,
            palette: widget.themeController.palette,
          ),
          themeMode: widget.themeController.themeMode,
          builder: (context, child) {
            final overlayStyle = AppTheme.systemUiOverlayStyle(
              Theme.of(context).brightness,
            );
            SystemChrome.setSystemUIOverlayStyle(overlayStyle);
            return AnnotatedRegion<SystemUiOverlayStyle>(
              value: overlayStyle,
              child: _SpindleIntroOverlay(
                child: Stack(
                  children: [
                    child ?? const SizedBox.shrink(),
                    AndroidThreeButtonNavigationBackground(
                      color: Theme.of(context).scaffoldBackgroundColor,
                    ),
                  ],
                ),
              ),
            );
          },
          home: ListenableBuilder(
            listenable: widget.lockController,
            builder: (context, _) {
              if (!widget.lockController.isUnlocked) {
                return LockPage(
                  controller: widget.lockController,
                  themeController: widget.themeController,
                );
              }

              return HostsPage(
                hostsController: widget.hostsController,
                terminalRepository: widget.terminalRepository,
                workspaceController: widget.workspaceController,
                localShellController: widget.localShellController,
                themeController: widget.themeController,
                hostKeyVerifier: widget.hostKeyVerifier,
                promptCoordinator: widget.promptCoordinator,
                sftpRepository: widget.sftpRepository,
                backupService: widget.backupService,
                fileExport: widget.fileExport,
              );
            },
          ),
        );
      },
    );
  }
}

class _SpindleIntroOverlay extends StatefulWidget {
  const _SpindleIntroOverlay({required this.child});

  final Widget child;

  @override
  State<_SpindleIntroOverlay> createState() => _SpindleIntroOverlayState();
}

class _SpindleIntroOverlayState extends State<_SpindleIntroOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 2),
  );
  late final Animation<double> _opacity = TweenSequence<double>([
    TweenSequenceItem(
      tween: Tween<double>(begin: 0, end: 1).chain(
        CurveTween(curve: Curves.easeOut),
      ),
      weight: 35,
    ),
    TweenSequenceItem(tween: ConstantTween<double>(1), weight: 25),
    TweenSequenceItem(
      tween: Tween<double>(begin: 1, end: 0).chain(
        CurveTween(curve: Curves.easeIn),
      ),
      weight: 40,
    ),
  ]).animate(_controller);
  late final Animation<double> _scale = TweenSequence<double>([
    TweenSequenceItem(
      tween: Tween<double>(begin: 0.72, end: 1).chain(
        CurveTween(curve: Curves.easeOutBack),
      ),
      weight: 35,
    ),
    TweenSequenceItem(tween: ConstantTween<double>(1), weight: 65),
  ]).animate(_controller);
  bool _visible = true;

  @override
  void initState() {
    super.initState();
    _controller.addStatusListener(_handleAnimationStatus);
    _controller.forward();
  }

  void _handleAnimationStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && mounted) {
      setState(() => _visible = false);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        if (_visible)
          Positioned.fill(
            child: AnnotatedRegion<SystemUiOverlayStyle>(
              value: SystemUiOverlayStyle.light.copyWith(
                statusBarColor: Colors.black,
                systemNavigationBarColor: Colors.black,
                systemNavigationBarDividerColor: Colors.black,
                systemNavigationBarIconBrightness: Brightness.light,
              ),
              child: ColoredBox(
                color: Colors.black,
                child: Center(
                  child: FadeTransition(
                    opacity: _opacity,
                    child: ScaleTransition(
                      scale: _scale,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Image.asset(
                            'assets/icon/spindle_icon.png',
                            width: 176,
                            height: 176,
                            fit: BoxFit.contain,
                            filterQuality: FilterQuality.high,
                          ),
                          const SizedBox(height: 18),
                          const Text(
                            'S P I И D L E',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 26,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.4,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
