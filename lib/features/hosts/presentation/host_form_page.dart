import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:spindle/core/presentation/spindle_brand.dart';
import 'package:spindle/core/presentation/system_navigation_insets.dart';
import 'package:spindle/core/theme/theme_controller.dart';
import 'package:spindle/features/adb/data/spindle_adb_client.dart';
import 'package:spindle/features/hosts/data/dartssh2_ssh_key_service.dart';
import 'package:spindle/features/hosts/domain/saved_host.dart';
import 'package:spindle/features/hosts/domain/ssh_key.dart';
import 'package:spindle/features/hosts/presentation/add_hardware_key_sheet.dart';
import 'package:spindle/features/hosts/presentation/public_key_sheet.dart';
import 'package:spindle/features/hosts/presentation/widgets/hardware_key_list.dart';
import 'package:spindle/features/hosts/presentation/widgets/host_form_chrome.dart';
import 'package:spindle/features/hosts/presentation/widgets/host_form_sections.dart';
import 'package:spindle/features/snippets/domain/terminal_snippet.dart';
import 'package:uuid/uuid.dart';

class HostFormPage extends StatefulWidget {
  const HostFormPage({
    this.host,
    this.themeController,
    this.keyService = const Dartssh2SshKeyService(),
    this.adbClient = const SpindleAdbClient(),
    super.key,
  });
  final SavedHost? host;
  final ThemeController? themeController;
  final SshKeyService keyService;
  final SpindleAdbClient adbClient;
  @override
  State<HostFormPage> createState() => _HostFormPageState();
}

class _HostFormPageState extends State<HostFormPage> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _hostController = TextEditingController();
  final _portController = TextEditingController(text: '$defaultSshPort');
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  final _privateKeyController = TextEditingController();
  final _passphraseController = TextEditingController();
  final _tagController = TextEditingController();
  final _timeoutController = TextEditingController(text: '12');
  final _moshLocaleController = TextEditingController(text: 'C.UTF-8');
  final _moshPortsController = TextEditingController();
  final _tmuxSessionNameController = TextEditingController(
    text: defaultTmuxSessionName,
  );
  final _tmuxStartDirectoryController = TextEditingController();
  final FocusNode _tagFocusNode = FocusNode();
  MachineProtocol _protocol = MachineProtocol.ssh;
  SshAuthMethod _authMethod = SshAuthMethod.password;
  bool _showPassword = false;
  bool _askPasswordEachTime = false;
  bool _showPassphrase = false;
  bool _useMosh = false;
  bool _predictiveEchoEnabled = false;
  bool _externalAuthOfferKey = true;
  bool _forwardAgent = false;
  bool _startTmuxOnConnect = false;
  TmuxPrefixKey _tmuxPrefixKey = defaultTmuxPrefixKey;
  List<String> _tags = const [];
  List<HardwareKeyEntry> _hardwareKeys = const [];
  List<TerminalSnippet> _snippets = const [];
  String _connectSnippetId = '';
  final _hardwareKeyInspections = <String, SshKeyInspection>{};
  String? _hardwareKeysError;
  SshKeyInspection? _keyInspection;
  Timer? _verifyTimer;
  int _verifyToken = 0;
  // ADB / scrcpy key & connection test state.
  String _adbFingerprint = '';
  String _adbKeySource = 'device';
  String _thisMachineActiveKey = 'device';
  String? _selectedImportedKeyId;
  List<ImportedAdbKey> _importedAdbKeys = const [];
  String _adbPublicKey = '';
  bool _adbKeyLoading = false;
  bool _testingConnection = false;
  final List<String> _adbLogs = [];
  static const _verifyDebounce = Duration(milliseconds: 350);
  bool get _isEditing => widget.host != null;
  bool get _usesAdb =>
      _protocol == MachineProtocol.adb || _protocol == MachineProtocol.scrcpy;
  bool get _usesKeyAuth =>
      _authMethod == SshAuthMethod.privateKey ||
      _authMethod == SshAuthMethod.hardwareKey;
  @override
  void initState() {
    super.initState();
    _privateKeyController.addListener(_recomputeKeyInspection);
    _passphraseController.addListener(_recomputeKeyInspection);
    final host = widget.host;
    _thisMachineActiveKey = host?.thisMachineActiveKey ?? 'device';
    if (host != null) {
      _protocol = host.protocol;
      _nameController.text = host.name;
      _hostController.text = host.host;
      _portController.text = host.port.toString();
      _usernameController.text = host.username;
      _passwordController.text = host.password;
      _askPasswordEachTime = host.askPasswordEachTime;
      _privateKeyController.text = host.privateKey;
      _passphraseController.text = host.passphrase;
      _tags = List<String>.from(host.tags);
      _hardwareKeys = List<HardwareKeyEntry>.from(
        host.authMethod == SshAuthMethod.hardwareKey
            ? host.effectiveHardwareKeys
            : host.hardwareKeys,
      );
      for (final entry in _hardwareKeys) {
        _inspectHardwareKey(entry);
      }
      _timeoutController.text = host.connectionTimeoutSeconds.toString();
      _authMethod = host.authMethod;
      _useMosh = host.useMosh;
      _moshLocaleController.text = host.moshLocale;
      _moshPortsController.text = host.moshPorts;
      _predictiveEchoEnabled = host.predictiveEchoEnabled;
      _externalAuthOfferKey = host.externalAuthOfferKey;
      _forwardAgent = host.forwardAgent;
      _startTmuxOnConnect = host.startTmuxOnConnect;
      _tmuxPrefixKey = host.tmuxPrefixKey;
      _tmuxSessionNameController.text = host.tmuxSessionName;
      _tmuxStartDirectoryController.text = host.tmuxStartDirectory;
      _snippets = List<TerminalSnippet>.from(host.snippets);
      _connectSnippetId = host.connectSnippetId;
    } else if (_usesAdb) {
      _portController.text = '$defaultAdbPort';
    }
    if (_usesAdb) {
      unawaited(_loadThisMachineActiveKey(silent: true));
    }
    _keyInspection = _cheapPreview();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _recomputeKeyInspection();
    });
  }

  void _changeProtocol(MachineProtocol next) {
    if (_protocol == next) return;
    final previousPort = _portController.text.trim();
    setState(() {
      _protocol = next;
      if (previousPort.isEmpty ||
          previousPort == '$defaultSshPort' ||
          previousPort == '$defaultAdbPort') {
        _portController.text = next == MachineProtocol.ssh
            ? '$defaultSshPort'
            : '$defaultAdbPort';
      }
      if (_usesAdb) {
        _useMosh = false;
        _predictiveEchoEnabled = false;
        _startTmuxOnConnect = false;
      }
    });
    if (_usesAdb && _adbFingerprint.isEmpty) {
      unawaited(_loadThisMachineActiveKey(silent: true));
    }
  }

  void _clearAdbLogs() {
    _adbLogs.clear();
    setState(() {});
  }

  void _appendAdbLog(String line) {
    final now = DateTime.now();
    final hh = now.hour.toString().padLeft(2, '0');
    final mm = now.minute.toString().padLeft(2, '0');
    final ss = now.second.toString().padLeft(2, '0');
    setState(() {
      _adbLogs.add('[$hh:$mm:$ss] $line');
    });
  }

  void _handleUseDeviceAdbKeys() => unawaited(
    _loadThisMachineActiveKey(keyRef: 'device'),
  );

  Future<void> _loadThisMachineActiveKey({
    String? keyRef,
    bool silent = false,
  }) async {
    final selectedRef = keyRef ?? _thisMachineActiveKey;
    if (keyRef != null) _thisMachineActiveKey = keyRef;
    setState(() => _adbKeyLoading = true);
    try {
      final info = await widget.adbClient
          .keyInfoFor(selectedRef)
          .timeout(const Duration(seconds: 10));
      final pub = await widget.adbClient
          .publicKeyFor(selectedRef)
          .timeout(const Duration(seconds: 10));
      if (!mounted) return;
      setState(() {
        _adbFingerprint = info.fingerprint;
        _adbKeySource = info.source;
        _thisMachineActiveKey = selectedRef;
        _selectedImportedKeyId = selectedRef == 'device' ? null : selectedRef;
        _importedAdbKeys = info.importedKeys;
        _adbPublicKey = pub;
        _adbKeyLoading = false;
      });
      if (!silent) {
        _appendAdbLog('Selected this machine\'s ${info.source} ADB key (${info.fingerprint})');
        _showSnack('Selected key for this machine');
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _adbKeyLoading = false);
      if (!silent) {
        _appendAdbLog('Device key error: $e');
        _showSnack('Failed to load device ADB key: $e');
      }
    }
  }

  Future<void> _generateAdbKey() async {
    setState(() => _adbKeyLoading = true);
    try {
      final info = await widget.adbClient
          .generateStoredKey()
          .timeout(const Duration(seconds: 10));
      final keyRef = info.selectedKeyRef!;
      final pub = await widget.adbClient
          .publicKeyFor(keyRef)
          .timeout(const Duration(seconds: 10));
      if (!mounted) return;
      setState(() {
        _adbFingerprint = info.fingerprint;
        _adbKeySource = info.source;
        _thisMachineActiveKey = keyRef;
        _selectedImportedKeyId = keyRef;
        _importedAdbKeys = info.importedKeys;
        _adbPublicKey = pub;
        _adbKeyLoading = false;
      });
      _appendAdbLog('Generated per-machine 2048-bit RSA key (${info.fingerprint})');
      _showSnack('Generated and selected key for this machine');
    } catch (e) {
      if (!mounted) return;
      setState(() => _adbKeyLoading = false);
      _appendAdbLog('Generate ADB key failed: $e');
      _showSnack('Could not generate ADB key: $e');
    }
  }

  Future<void> _importAdbKeyFromFile() async {
    try {
      final picked = await pickAdbKeyFileWithName();
      if (picked == null || picked.content.isEmpty) return;
      final name = await _promptImportedAdbKeyName(
        initialName: picked.name,
      );
      if (name == null) return;
      await _applyImportedAdbPem(picked.content, name: name);
    } catch (e) {
      _appendAdbLog('Import key file error: $e');
      if (mounted) _showSnack('Could not import key file: $e');
    }
  }

  Future<void> _importAdbKeyFromPaste() async {
    final pem = await showDialog<String>(
      context: context,
      builder: (context) => const _AdbTextInputDialog(
        title: 'Import ADB private key (PKCS#8 PEM)',
        label: 'Private key PEM',
        actionLabel: 'Import',
        maxLines: 6,
        autofocus: false,
        initialValue: '',
        requireNonEmpty: false,
      ),
    );
    if (pem == null || pem.isEmpty) return;
    final name = await _promptImportedAdbKeyName(initialName: '');
    if (name == null) return;
    await _applyImportedAdbPem(pem, name: name);
  }

  Future<String?> _promptImportedAdbKeyName({
    required String initialName,
    String title = 'Name imported ADB key',
  }) async {
    final name = await showDialog<String>(
      context: context,
      builder: (context) => _AdbTextInputDialog(
        title: title,
        label: 'Key name',
        actionLabel: 'Save',
        maxLines: 1,
        autofocus: true,
        initialValue: initialName,
        requireNonEmpty: true,
      ),
    );
    if (name == null) return null;
    final cleanName = name.trim();
    return cleanName.isEmpty ? null : cleanName;
  }

  Future<void> _applyImportedAdbPem(
    String pem, {
    required String name,
  }) async {
    setState(() => _adbKeyLoading = true);
    try {
      final info = await widget.adbClient
          .importKeyPem(pem, name: name)
          .timeout(const Duration(seconds: 10));
      final keyRef = info.selectedKeyRef!;
      final pub = await widget.adbClient
          .publicKeyFor(keyRef)
          .timeout(const Duration(seconds: 10));
      if (!mounted) return;
      setState(() {
        _adbFingerprint = info.fingerprint;
        _adbKeySource = info.source;
        _thisMachineActiveKey = keyRef;
        _selectedImportedKeyId = keyRef;
        _importedAdbKeys = info.importedKeys;
        _adbPublicKey = pub;
        _adbKeyLoading = false;
      });
      _appendAdbLog(
        'Imported ADB key (${info.fingerprint}) - not added to trusted hosts',
      );
      _showSnack('Imported ADB key without auto-trusting host');
    } catch (e) {
      if (!mounted) return;
      setState(() => _adbKeyLoading = false);
      final message = e is PlatformException && e.message == 'Key already exists'
          ? 'Key already exists'
          : 'Import failed: $e';
      _appendAdbLog(message);
      _showSnack(message);
    }
  }
  Future<void> _selectImportedAdbKey(String keyRef) async {
    setState(() => _adbKeyLoading = true);
    try {
      final info = await widget.adbClient
          .keyInfoFor(keyRef)
          .timeout(const Duration(seconds: 10));
      final pub = await widget.adbClient
          .publicKeyFor(keyRef)
          .timeout(const Duration(seconds: 10));
      if (!mounted) return;
      setState(() {
        _adbFingerprint = info.fingerprint;
        _adbPublicKey = pub;
        _adbKeySource = info.source;
        _thisMachineActiveKey = keyRef;
        _selectedImportedKeyId = keyRef;
        _importedAdbKeys = info.importedKeys;
        _adbKeyLoading = false;
      });
      _appendAdbLog('Selected this machine\'s ${info.source} key (${info.fingerprint})');
    } catch (e) {
      if (!mounted) return;
      setState(() => _adbKeyLoading = false);
      _appendAdbLog('Select imported key failed: $e');
      _showSnack('Could not select imported key: $e');
    }
  }

  Future<void> _deleteImportedAdbKey(String keyRef) async {
    setState(() => _adbKeyLoading = true);
    try {
      final info = await widget.adbClient
          .deleteImportedKey(keyRef)
          .timeout(const Duration(seconds: 10));
      final nextRef = _thisMachineActiveKey == keyRef
          ? 'device'
          : _thisMachineActiveKey;
      final activeInfo = await widget.adbClient
          .keyInfoFor(nextRef)
          .timeout(const Duration(seconds: 10));
      final pub = await widget.adbClient
          .publicKeyFor(nextRef)
          .timeout(const Duration(seconds: 10));
      if (!mounted) return;
      setState(() {
        _adbFingerprint = activeInfo.fingerprint;
        _adbPublicKey = pub;
        _adbKeySource = activeInfo.source;
        _thisMachineActiveKey = nextRef;
        _selectedImportedKeyId = nextRef == 'device' ? null : nextRef;
        _importedAdbKeys = info.importedKeys;
        _adbKeyLoading = false;
      });
      _appendAdbLog('Deleted imported ADB key');
      _showSnack('Deleted imported key');
    } catch (e) {
      if (!mounted) return;
      setState(() => _adbKeyLoading = false);
      _appendAdbLog('Delete imported key failed: $e');
      _showSnack('Could not delete imported key: $e');
    }
  }

  Future<void> _renameImportedAdbKey(String keyRef) async {
    final index = _importedAdbKeys.indexWhere((key) => key.keyRef == keyRef);
    if (index < 0) return;
    final current = _importedAdbKeys[index];
    final name = await _promptImportedAdbKeyName(
      initialName: current.name,
      title: 'Rename imported ADB key',
    );
    if (name == null || name == current.name) return;
    setState(() => _adbKeyLoading = true);
    try {
      final info = await widget.adbClient
          .renameImportedKey(keyRef, name)
          .timeout(const Duration(seconds: 10));
      if (!mounted) return;
      setState(() {
        _adbFingerprint = info.fingerprint;
        _adbKeySource = info.source;
        _selectedImportedKeyId = keyRef;
        _thisMachineActiveKey = keyRef;
        _importedAdbKeys = info.importedKeys;
        _adbKeyLoading = false;
      });
      _showSnack('Renamed imported key');
    } catch (e) {
      if (!mounted) return;
      setState(() => _adbKeyLoading = false);
      _showSnack('Could not rename imported key: $e');
    }
  }

  Future<void> _copyAdbPublicKey() async {
    if (_adbPublicKey.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: _adbPublicKey));
    if (mounted) _showSnack('Copied ADB public key');
  }

  Future<void> _exportAdbPublicKey() async {
    if (_adbPublicKey.isEmpty) return;
    try {
      final saved = await exportAdbPublicKeyFile(_adbPublicKey);
      if (mounted && saved != null) {
        _appendAdbLog('Exported adbkey.pub');
        _showSnack('Exported adbkey.pub');
      }
    } catch (e) {
      if (mounted) _showSnack('Export failed: $e');
    }
  }

  Future<void> _exportAdbPrivateKey() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Export ADB private key?'),
        content: const Text(
          'Anyone with this file can authenticate as this key on devices that '
          'trust it. Store it securely and share it only with people you trust.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Continue'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _adbKeyLoading = true);
    try {
      final pem = await widget.adbClient.privateKeyPem(
        keyRef: _thisMachineActiveKey,
      );
      if (pem.trim().isEmpty) throw StateError('No active ADB private key.');
      final saved = await exportAdbPrivateKeyFile(pem);
      if (mounted && saved != null) {
        _appendAdbLog('Exported active ADB private key');
        _showSnack('Exported ADB private key. Store it securely.');
      }
    } catch (e) {
      if (mounted) _showSnack('Private key export failed: $e');
    } finally {
      if (mounted) setState(() => _adbKeyLoading = false);
    }
  }

  Future<void> _runTestConnection() async {
    final host = _hostController.text.trim();
    final port = int.tryParse(_portController.text.trim());
    if (host.isEmpty) {
      _appendAdbLog('Error: Host or IP is required before testing.');
      _showSnack('Enter a Host or IP first');
      return;
    }
    if (port == null || port < 1 || port > 65535) {
      _appendAdbLog('Error: Port must be between 1 and 65535.');
      _showSnack('Enter a valid port (1-65535)');
      return;
    }
    setState(() => _testingConnection = true);
    _appendAdbLog('Testing ${_protocol.name} connection to $host:$port...');
    try {
      final res = await widget.adbClient
          .testConnection(
            host: host,
            port: port,
            keyRef: _thisMachineActiveKey,
          )
          .timeout(const Duration(seconds: 10));
      if (!mounted) return;
      setState(() {
        _adbFingerprint = res.fingerprint;
        _testingConnection = false;
      });
      final modelLabel = res.model.isEmpty ? 'unknown model' : res.model;
      _appendAdbLog(
        'Connected to ${res.host}:${res.port} ($modelLabel) [key: ${res.fingerprint}]',
      );
    } on TimeoutException {
      if (!mounted) return;
      setState(() => _testingConnection = false);
      _appendAdbLog('Connection timed out after 10s');
    } catch (e) {
      if (!mounted) return;
      setState(() => _testingConnection = false);
      _appendAdbLog('Connection failed: $e');
    }
  }

  SshKeyInspection? _cheapPreview() {
    if (_authMethod != SshAuthMethod.privateKey ||
        _privateKeyController.text.trim().isEmpty) {
      return null;
    }
    return widget.keyService.inspect(_privateKeyController.text);
  }

  void _inspectHardwareKey(HardwareKeyEntry entry) {
    if (entry.passphrase.isEmpty) {
      _hardwareKeyInspections[entry.id] = widget.keyService.inspect(
        entry.privateKey,
      );
      return;
    }
    unawaited(
      widget.keyService
          .verify(entry.privateKey, passphrase: entry.passphrase)
          .then((inspection) {
            if (!mounted) return;
            setState(() => _hardwareKeyInspections[entry.id] = inspection);
          }),
    );
  }

  void _recomputeKeyInspection() {
    _verifyTimer?.cancel();
    final token = ++_verifyToken;
    final preview = _cheapPreview();
    if (preview?.status == SshKeyStatus.needsPassphrase &&
        _passphraseController.text.isNotEmpty) {
      _setInspection(const SshKeyInspection.verifying());
      final key = _privateKeyController.text;
      final passphrase = _passphraseController.text;
      _verifyTimer = Timer(_verifyDebounce, () async {
        final result = await widget.keyService.verify(
          key,
          passphrase: passphrase,
        );
        if (!mounted || token != _verifyToken) return;
        _setInspection(result);
      });
    } else {
      _setInspection(preview);
    }
  }

  void _setInspection(SshKeyInspection? next) {
    if (next?.status == _keyInspection?.status &&
        next?.details?.fingerprintSha256 ==
            _keyInspection?.details?.fingerprintSha256) {
      return;
    }
    setState(() => _keyInspection = next);
  }

  @override
  void dispose() {
    _verifyTimer?.cancel();
    _nameController.dispose();
    _hostController.dispose();
    _portController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    _privateKeyController.dispose();
    _passphraseController.dispose();
    _tagController.dispose();
    _tagFocusNode.dispose();
    _timeoutController.dispose();
    _moshLocaleController.dispose();
    _moshPortsController.dispose();
    _tmuxSessionNameController.dispose();
    _tmuxStartDirectoryController.dispose();
    super.dispose();
  }

  void _addTag(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return;
    if (_tags.any((t) => t.toLowerCase() == trimmed.toLowerCase())) {
      _tagController.clear();
      return;
    }
    setState(() {
      _tags = [..._tags, trimmed];
      _tagController.clear();
    });
  }

  void _removeTag(String tag) {
    setState(() {
      _tags = _tags.where((t) => t != tag).toList();
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final palette = widget.themeController?.palette;
    final body = SafeArea(
      bottom: shouldApplyBottomSafeArea(context),
      child: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(18, 6, 18, 24),
          children: [
            HostFormHeader(
              title: _isEditing ? 'Edit machine' : 'New machine',
              subtitle: _isEditing
                  ? 'Update protocol, connection details, and credentials.'
                  : 'Choose protocol and connection profile.',
              onBack: () => Navigator.of(context).pop(),
            ),
            const SizedBox(height: 10),
            _ProtocolSection(protocol: _protocol, onChanged: _changeProtocol),
            const SizedBox(height: 8),
            _ConnectionCard(
              protocol: _protocol,
              nameController: _nameController,
              hostController: _hostController,
              portController: _portController,
              usernameController: _usernameController,
              requiredValidator: _required,
              portValidator: _validatePort,
              testingConnection: _testingConnection,
              logs: _adbLogs,
              onTestConnection: _usesAdb ? _runTestConnection : null,
              onClearLogs: _clearAdbLogs,
            ),
            if (!_usesAdb) ...[
              const SizedBox(height: 8),
              HostAuthenticationSection(
                authMethod: _authMethod,
                passwordController: _passwordController,
                privateKeyController: _privateKeyController,
                passphraseController: _passphraseController,
                showPassword: _showPassword,
                askPasswordEachTime: _askPasswordEachTime,
                showPassphrase: _showPassphrase,
                forwardAgent: _forwardAgent,
                externalAuthOfferKey: _externalAuthOfferKey,
                keyInspection: _keyInspection,
                hardwareKeys: _hardwareKeys,
                hardwareKeyInspections: _hardwareKeyInspections,
                hardwareKeysError: _hardwareKeysError,
                requiredValidator: _required,
                keyMaterialValidator: _validateKeyMaterial,
                onAuthMethodChanged: _changeAuthMethod,
                onTogglePasswordVisibility: () =>
                    setState(() => _showPassword = !_showPassword),
                onAskPasswordEachTimeChanged: (value) =>
                    setState(() => _askPasswordEachTime = value),
                onTogglePassphraseVisibility: () =>
                    setState(() => _showPassphrase = !_showPassphrase),
                onPasteKey: _pasteKey,
                onImportKeyFile: _importKeyFile,
                onGenerateKey: _generateKey,
                onViewPublicKey: _viewPublicKey,
                onAddHardwareKey: _addHardwareKey,
                onRenameHardwareKey: _renameHardwareKey,
                onRemoveHardwareKey: _removeHardwareKey,
                onViewHardwareKeyPublicKey: _viewHardwareKeyPublicKey,
                onForwardAgentChanged: (value) =>
                    setState(() => _forwardAgent = value),
                onExternalAuthOfferKeyChanged: (value) =>
                    setState(() => _externalAuthOfferKey = value),
              ),
              const SizedBox(height: 8),
              HostAdvancedSection(
                tags: _tags,
                tagController: _tagController,
                tagFocusNode: _tagFocusNode,
                timeoutController: _timeoutController,
                moshLocaleController: _moshLocaleController,
                moshPortsController: _moshPortsController,
                tmuxSessionNameController: _tmuxSessionNameController,
                tmuxStartDirectoryController: _tmuxStartDirectoryController,
                useMosh: _useMosh,
                predictiveEchoEnabled: _predictiveEchoEnabled,
                startTmuxOnConnect: _startTmuxOnConnect,
                tmuxPrefixKey: _tmuxPrefixKey,
                snippets: _snippets,
                connectSnippetId: _connectSnippetId,
                timeoutValidator: _validateTimeout,
                moshPortsValidator: _validateMoshPorts,
                onAddTag: _addTag,
                onRemoveTag: _removeTag,
                onUseMoshChanged: (value) => setState(() {
                  _useMosh = value;
                  if (value) {
                    _predictiveEchoEnabled = false;
                  }
                }),
                onPredictiveEchoChanged: (value) =>
                    setState(() => _predictiveEchoEnabled = value),
                onStartTmuxOnConnectChanged: (value) =>
                    setState(() => _startTmuxOnConnect = value),
                onTmuxPrefixKeyChanged: (value) =>
                    setState(() => _tmuxPrefixKey = value),
                onSnippetsChanged: (snippets) => setState(() {
                  _snippets = snippets;
                  if (!_snippets.any(
                    (snippet) => snippet.id == _connectSnippetId,
                  )) {
                    _connectSnippetId = '';
                  }
                }),
                onConnectSnippetChanged: (snippetId) =>
                    setState(() => _connectSnippetId = snippetId),
              ),
            ] else ...[
              const SizedBox(height: 8),
              _AdbKeySection(
                loading: _adbKeyLoading,
                fingerprint: _adbFingerprint,
                keySource: _adbKeySource,
                  selectedImportedKeyId: _selectedImportedKeyId,
                  importedKeys: _importedAdbKeys,
                  onSelectImportedKey: _selectImportedAdbKey,
                  onDeleteImportedKey: _deleteImportedAdbKey,
                  onRenameImportedKey: _renameImportedAdbKey,
                  publicKey: _adbPublicKey,
                onUseDeviceKeys: _handleUseDeviceAdbKeys,
                onGenerateKeys: _generateAdbKey,
                onImportKeyFile: _importAdbKeyFromFile,
                onImportKeyPaste: _importAdbKeyFromPaste,
                onCopyPublicKey: _copyAdbPublicKey,
                onExportPublicKey: _exportAdbPublicKey,
                onExportPrivateKey: _exportAdbPrivateKey,
              ),
            ],
            const SizedBox(height: 22),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _save,
                icon: const Icon(Icons.check_rounded),
                label: Text(_isEditing ? 'Save changes' : 'Add machine'),
              ),
            ),
            const SizedBox(height: 12),
            Center(
              child: Text(
                'Stored on-device only - never synced to the cloud',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    return Scaffold(
      body: palette == null
          ? body
          : SpindleBackdrop(palette: palette, child: body),
    );
  }

  void _changeAuthMethod(SshAuthMethod method) {
    setState(() {
      _authMethod = method;
      _hardwareKeysError = null;
    });
    if (method == SshAuthMethod.hardwareKey) {
      _adoptStubFromPrivateKeyField();
    }
    _recomputeKeyInspection();
  }

  void _adoptStubFromPrivateKeyField() {
    final text = _privateKeyController.text.trim();
    if (text.isEmpty || _hardwareKeys.isNotEmpty) return;
    final inspection = widget.keyService.inspect(
      text,
      passphrase: _passphraseController.text,
    );
    final details = inspection.details;
    if (inspection.status != SshKeyStatus.securityKeyStub || details == null) {
      return;
    }
    final entry = HardwareKeyEntry(
      id: const Uuid().v4(),
      privateKey: text,
      label: details.comment.trim(),
      passphrase: _passphraseController.text,
    );
    setState(() {
      _hardwareKeys = [entry];
      _hardwareKeyInspections[entry.id] = inspection;
      _privateKeyController.clear();
      _passphraseController.clear();
    });
  }

  Future<void> _addHardwareKey() async {
    final fingerprints = <String>{
      for (final inspection in _hardwareKeyInspections.values)
        if (inspection.details != null) inspection.details!.fingerprintSha256,
    };
    final added = await showAddHardwareKeySheet(
      context: context,
      keyService: widget.keyService,
      existingFingerprints: fingerprints,
      existingStubs: {
        for (final entry in _hardwareKeys) entry.privateKey.trim(),
      },
    );
    if (added == null || !mounted) return;
    setState(() {
      _hardwareKeys = [..._hardwareKeys, added.entry];
      _hardwareKeyInspections[added.entry.id] = added.inspection;
      _hardwareKeysError = null;
    });
  }

  Future<void> _renameHardwareKey(HardwareKeyEntry entry) async {
    final index = _hardwareKeys.indexWhere((key) => key.id == entry.id);
    if (index < 0) return;
    final controller = TextEditingController(
      text: displayLabelForHardwareKey(
        entry,
        index,
        _hardwareKeyInspections[entry.id],
      ),
    );
    final label = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Rename hardware key'),
        content: TextField(
          controller: controller,
          autofocus: true,
textInputAction: TextInputAction.done,
          onSubmitted: (value) => Navigator.of(context).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: const Text('Rename'),
          ),
        ],
      ),
    ).whenComplete(controller.dispose);
    if (label == null || !mounted) return;
    setState(() {
      _hardwareKeys = [
        for (final key in _hardwareKeys)
          key.id == entry.id ? key.copyWith(label: label.trim()) : key,
      ];
    });
  }

  Future<void> _removeHardwareKey(HardwareKeyEntry entry) async {
    final index = _hardwareKeys.indexWhere((key) => key.id == entry.id);
    if (index < 0) return;
    final label = displayLabelForHardwareKey(
      entry,
      index,
      _hardwareKeyInspections[entry.id],
    );
    final remove = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Remove "$label"?'),
        content: const Text(
          'The stub is removed from this host. Your security key and the '
          'server are not affected.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (remove != true || !mounted) return;
    setState(() {
      _hardwareKeys = _hardwareKeys
          .where((key) => key.id != entry.id)
          .toList(growable: false);
      _hardwareKeyInspections.remove(entry.id);
    });
  }

  void _viewHardwareKeyPublicKey(HardwareKeyEntry entry) {
    final details = _hardwareKeyInspections[entry.id]?.details;
    if (details == null) return;
    showPublicKeySheet(context: context, details: details);
  }

  Future<void> _pasteKey() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text == null || text.isEmpty) return;
    if (!mounted) return;
    if (_privateKeyController.text.isNotEmpty && !await _confirmReplaceKey()) {
      return;
    }
    _privateKeyController.text = text;
  }

  Future<void> _importKeyFile() async {
    final FilePickerResult? result;
    try {
      result = await FilePicker.pickFiles(withData: true);
    } catch (_) {
      if (mounted) _showSnack('Could not open the file picker.');
      return;
    }
    if (result == null || result.files.isEmpty) return;
    final file = result.files.first;
    final bytes = file.bytes;
    if (bytes == null) {
      if (mounted) _showSnack('That file could not be read.');
      return;
    }
    final String text;
    try {
      text = utf8.decode(bytes);
    } catch (_) {
      if (mounted) _showSnack("That file isn't a text private key.");
      return;
    }
    if (!mounted) return;
    if (_privateKeyController.text.isNotEmpty && !await _confirmReplaceKey()) {
      return;
    }
    _privateKeyController.text = text.trim();
    if (!mounted) return;
    _showSnack(
      _cheapPreview()?.status == SshKeyStatus.invalid
          ? "That file isn't a recognized private key."
          : 'Imported ${file.name}',
    );
  }

  Future<void> _generateKey() async {
    if (_privateKeyController.text.isNotEmpty && !await _confirmReplaceKey()) {
      return;
    }
    if (!mounted) return;
    final options = await _promptGenerateOptions();
    if (options == null) return;
    final GeneratedSshKey generated;
    try {
      generated = widget.keyService.generateEd25519(
        comment: options.comment.trim(),
        passphrase: options.passphrase,
      );
    } catch (_) {
      if (mounted) _showSnack('Could not generate a key.');
      return;
    }
    setState(() => _authMethod = SshAuthMethod.privateKey);
    _passphraseController.text = options.passphrase;
    _privateKeyController.text = generated.privateKeyPem;
    if (!mounted) return;
    await showPublicKeySheet(
      context: context,
      details: generated.details,
      freshlyGenerated: true,
    );
  }

  void _viewPublicKey() {
    final details = _keyInspection?.details;
    if (details == null) return;
    showPublicKeySheet(context: context, details: details);
  }

  Future<bool> _confirmReplaceKey() async {
    final replace = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Replace key?'),
        content: const Text(
          'The private key field already has content. Replace it?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Replace'),
          ),
        ],
      ),
    );
    return replace ?? false;
  }

  Future<({String comment, String passphrase})?> _promptGenerateOptions() {
    final username = _usernameController.text.trim();
    final commentController = TextEditingController(
      text: username.isEmpty ? 'spindle' : '$username@spindle',
    );
    final passphraseController = TextEditingController();
    return showDialog<({String comment, String passphrase})>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Generate Ed25519 key'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'A new key pair is created on this device. The public key is '
              'shown next so you can add it to the server.',
            ),
            const SizedBox(height: 16),
            TextField(
              controller: commentController,
              autofocus: true,
textInputAction: TextInputAction.next,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: passphraseController,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Passphrase (optional)',
                helperText: 'Encrypts the private key. Leave empty for none.',
                helperMaxLines: 2,
              ),
              textInputAction: TextInputAction.done,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.of(context).pop((
              comment: commentController.text,
              passphrase: passphraseController.text,
            )),
            icon: const Icon(Icons.auto_awesome_rounded, size: 18),
            label: const Text('Generate'),
          ),
        ],
      ),
    ).whenComplete(() {
      commentController.dispose();
      passphraseController.dispose();
    });
  }

  void _showSnack(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  void _save() {
    if (!_formKey.currentState!.validate()) return;
    if (!_usesAdb &&
        _authMethod == SshAuthMethod.hardwareKey &&
        _hardwareKeys.isEmpty) {
      setState(() {
        _hardwareKeysError = 'Add at least one hardware key.';
      });
      return;
    }
    if (_tagController.text.trim().isNotEmpty) {
      _addTag(_tagController.text);
    }
    final currentHost = widget.host;
    final savedHost = SavedHost(
      id: currentHost?.id ?? const Uuid().v4(),
      name: _nameController.text.trim(),
      host: _hostController.text.trim(),
      port: int.parse(_portController.text),
      username: _usesAdb ? '' : _usernameController.text.trim(),
      authMethod: _usesAdb ? SshAuthMethod.external : _authMethod,
      protocol: _protocol,
      thisMachineActiveKey:
          _usesAdb ? _thisMachineActiveKey : 'device',
      password:
          !_usesAdb &&
              _authMethod == SshAuthMethod.password &&
              !_askPasswordEachTime
          ? _passwordController.text
          : '',
      askPasswordEachTime:
          !_usesAdb &&
          _authMethod == SshAuthMethod.password &&
          _askPasswordEachTime,
      privateKey: !_usesAdb && _authMethod == SshAuthMethod.privateKey
          ? _privateKeyController.text
          : '',
      passphrase: !_usesAdb && _authMethod == SshAuthMethod.privateKey
          ? _passphraseController.text
          : '',
      hardwareKeys: !_usesAdb && _authMethod == SshAuthMethod.hardwareKey
          ? List<HardwareKeyEntry>.unmodifiable(_hardwareKeys)
          : const [],
      externalAuthOfferKey: _externalAuthOfferKey,
      forwardAgent: !_usesAdb && _usesKeyAuth && _forwardAgent,
      tags: _tags,
      connectionTimeoutSeconds: int.parse(_timeoutController.text),
      useMosh: !_usesAdb && _useMosh,
      moshLocale: _moshLocaleController.text.trim().isEmpty
          ? 'C.UTF-8'
          : _moshLocaleController.text.trim(),
      moshPorts: !_usesAdb && _useMosh ? _moshPortsController.text.trim() : '',
      predictiveEchoEnabled: !_usesAdb && _predictiveEchoEnabled,
      startTmuxOnConnect: !_usesAdb && _startTmuxOnConnect,
      tmuxPrefixKey: _tmuxPrefixKey,
      tmuxSessionName: _tmuxSessionNameController.text.trim().isEmpty
          ? defaultTmuxSessionName
          : _tmuxSessionNameController.text.trim(),
      tmuxStartDirectory: _tmuxStartDirectoryController.text.trim(),
      snippets: List<TerminalSnippet>.unmodifiable(_snippets),
      connectSnippetId:
          _snippets.any((snippet) => snippet.id == _connectSnippetId)
          ? _connectSnippetId
          : '',
    );
    Navigator.of(context).pop(savedHost);
  }

  String? _required(String? value) {
    if (value == null || value.trim().isEmpty) return 'Required';
    return null;
  }

  String? _validateKeyMaterial(String? value) {
    final required = _required(value);
    if (required != null) {
      return required;
    }
    final inspection = widget.keyService.inspect(
      value!,
      passphrase: _passphraseController.text,
    );
    return switch (inspection.status) {
      SshKeyStatus.needsPassphrase => 'Enter the key passphrase to unlock it.',
      SshKeyStatus.verifying => null,
      SshKeyStatus.wrongPassphrase => 'That passphrase did not match this key.',
      SshKeyStatus.invalid => 'Use a valid PEM or OpenSSH private key.',
      SshKeyStatus.securityKeyStub =>
        'This is a hardware-key stub. Choose Hardware key instead.',
      SshKeyStatus.valid => null,
    };
  }

  String? _validatePort(String? value) {
    final port = int.tryParse(value ?? '');
    if (port == null || port < 1 || port > 65535) return '1-65535';
    return null;
  }

  String? _validateTimeout(String? value) {
    final timeout = int.tryParse(value ?? '');
    if (timeout == null || timeout < 3 || timeout > 120) return '3-120';
    return null;
  }

  String? _validateMoshPorts(String? value) {
    final trimmed = value?.trim() ?? '';
    if (trimmed.isEmpty) return null;
    if (MoshPortRange.tryParse(trimmed) == null) {
      return 'Use a port or low:high range within 1-65535.';
    }
    return null;
  }
}

class _ProtocolSection extends StatelessWidget {
  const _ProtocolSection({required this.protocol, required this.onChanged});
  final MachineProtocol protocol;
  final ValueChanged<MachineProtocol> onChanged;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colorScheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Protocol', style: theme.textTheme.titleSmall),
          const SizedBox(height: 10),
          SegmentedButton<MachineProtocol>(
            segments: const [
              ButtonSegment(
                value: MachineProtocol.ssh,
                label: Text('SSH'),
                icon: Icon(Icons.terminal_rounded),
              ),
              ButtonSegment(
                value: MachineProtocol.adb,
                label: Text('ADB'),
                icon: Icon(Icons.adb_rounded),
              ),
              ButtonSegment(
                value: MachineProtocol.scrcpy,
                label: Text('scrcpy'),
                icon: Icon(Icons.cast_connected_rounded),
              ),
            ],
            selected: {protocol},
            onSelectionChanged: (selection) {
              if (selection.isNotEmpty) onChanged(selection.first);
            },
          ),
        ],
      ),
    );
  }
}

class _ConnectionCard extends StatelessWidget {
  const _ConnectionCard({
    required this.protocol,
    required this.nameController,
    required this.hostController,
    required this.portController,
    required this.usernameController,
    required this.requiredValidator,
    required this.portValidator,
    required this.testingConnection,
    required this.logs,
    required this.onTestConnection,
    required this.onClearLogs,
  });
  final MachineProtocol protocol;
  final TextEditingController nameController;
  final TextEditingController hostController;
  final TextEditingController portController;
  final TextEditingController usernameController;
  final String? Function(String?) requiredValidator;
  final String? Function(String?) portValidator;
  final bool testingConnection;
  final List<String> logs;
  final VoidCallback? onTestConnection;
  final VoidCallback onClearLogs;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isAdbOrScrcpy =
        protocol == MachineProtocol.adb || protocol == MachineProtocol.scrcpy;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colorScheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Connection', style: theme.textTheme.titleSmall),
          const SizedBox(height: 12),
          TextFormField(
            controller: nameController,
            decoration: const InputDecoration(labelText: 'Display name'),
            validator: requiredValidator,
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                flex: 3,
                child: TextFormField(
                  controller: hostController,
                  decoration: const InputDecoration(labelText: 'Host or IP'),
                  validator: requiredValidator,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextFormField(
                  controller: portController,
                  validator: portValidator,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: 'Port',
                    hintText: isAdbOrScrcpy
                        ? '$defaultAdbPort'
                        : '$defaultSshPort',
                  ),
                ),
              ),
            ],
          ),
          if (!isAdbOrScrcpy) ...[
            const SizedBox(height: 12),
            TextFormField(
              controller: usernameController,
              decoration: const InputDecoration(labelText: 'Username'),
              validator: requiredValidator,
            ),
          ] else ...[
            const SizedBox(height: 12),
            Row(
              children: [
                FilledButton.tonalIcon(
                  onPressed: testingConnection ? null : onTestConnection,
                  icon: testingConnection
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.network_check_rounded, size: 18),
                  label: Text(
                    testingConnection ? 'Testing...' : 'Test connection',
                  ),
                ),
                const Spacer(),
                if (logs.isNotEmpty)
                  TextButton(
                    onPressed: onClearLogs,
                    child: const Text('Clear logs'),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              constraints: const BoxConstraints(minHeight: 84, maxHeight: 170),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: colorScheme.outlineVariant),
              ),
              child: logs.isEmpty
                  ? Text(
                      'Logs will appear here when you test connection.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    )
                  : SingleChildScrollView(
                      child: SelectableText(
                        logs.join('\n'),
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 12,
                        ),
                      ),
                    ),
            ),
          ],
        ],
      ),
    );
  }
}

class _AdbTextInputDialog extends StatefulWidget {
  const _AdbTextInputDialog({
    required this.title,
    required this.label,
    required this.actionLabel,
    required this.maxLines,
    required this.autofocus,
    required this.initialValue,
    required this.requireNonEmpty,
  });

  final String title;
  final String label;
  final String actionLabel;
  final int maxLines;
  final bool autofocus;
  final String initialValue;
  final bool requireNonEmpty;

  @override
  State<_AdbTextInputDialog> createState() => _AdbTextInputDialogState();
}

class _AdbTextInputDialogState extends State<_AdbTextInputDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialValue);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: widget.autofocus,
        maxLines: widget.maxLines,
        decoration: InputDecoration(labelText: widget.label),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            final value = _controller.text.trim();
            if (!widget.requireNonEmpty || value.isNotEmpty) {
              Navigator.of(context).pop(value);
            }
          },
          child: Text(widget.actionLabel),
        ),
      ],
    );
  }
}

class _AdbKeySection extends StatelessWidget {
  const _AdbKeySection({
    required this.loading,
    required this.fingerprint,
    required this.publicKey,
    this.keySource = 'device',
    this.selectedImportedKeyId,
    this.importedKeys = const [],
    this.onSelectImportedKey,
    this.onDeleteImportedKey,
    this.onRenameImportedKey,
    required this.onUseDeviceKeys,
    required this.onGenerateKeys,
    required this.onImportKeyFile,
    required this.onImportKeyPaste,
    required this.onCopyPublicKey,
    required this.onExportPublicKey,
    required this.onExportPrivateKey,
  });
  final bool loading;
  final String fingerprint;
  final String publicKey;
  final String keySource;
  final String? selectedImportedKeyId;
  final List<ImportedAdbKey> importedKeys;
  final ValueChanged<String>? onSelectImportedKey;
  final ValueChanged<String>? onDeleteImportedKey;
  final ValueChanged<String>? onRenameImportedKey;
  final VoidCallback onUseDeviceKeys;
  final VoidCallback onGenerateKeys;
  final VoidCallback onImportKeyFile;
  final VoidCallback onImportKeyPaste;
  final VoidCallback onCopyPublicKey;
  final VoidCallback onExportPublicKey;
  final VoidCallback onExportPrivateKey;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    ImportedAdbKey? selectedKey;
    for (final key in importedKeys) {
      if (key.keyRef == selectedImportedKeyId) {
        selectedKey = key;
        break;
      }
    }
    final keyLabel = selectedKey == null
        ? keySource
        : '${selectedKey.source == 'generated' ? 'Generated' : 'Imported'}-${selectedKey.name}';
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colorScheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('ADB Key', style: theme.textTheme.titleSmall),
          const SizedBox(height: 4),
          Text(
            'Imported keys are stored for ADB/scrcpy auth only and never '
            'auto-trust any host.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: loading ? null : onImportKeyFile,
                icon: const Icon(Icons.file_open_outlined, size: 18),
                label: const Text('Import keys'),
              ),
              OutlinedButton.icon(
                onPressed: loading ? null : onGenerateKeys,
                icon: const Icon(Icons.vpn_key_rounded, size: 18),
                label: const Text('Generate keys'),
              ),
              OutlinedButton.icon(
                onPressed: loading ? null : onUseDeviceKeys,
                icon: const Icon(Icons.phonelink_lock_rounded, size: 18),
                label: const Text('Use device keys'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (importedKeys.isNotEmpty) ...[
        const SizedBox(height: 14),
        Text('Saved keys', style: theme.textTheme.labelMedium),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: InputDecorator(
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                  contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    value: importedKeys.any((k) => k.keyRef == selectedImportedKeyId) ? selectedImportedKeyId : null,
                    hint: const Text('Select a saved key'),
                    isExpanded: true,
                    selectedItemBuilder: (context) => importedKeys.map((k) => Align(alignment: Alignment.centerLeft, child: Text(k.name, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600)))).toList(),
                    items: importedKeys.map((k) => DropdownMenuItem<String>(value: k.keyRef, child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [Text(k.name, style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600), overflow: TextOverflow.ellipsis), Text(k.fingerprint, style: theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace', color: colorScheme.onSurfaceVariant), overflow: TextOverflow.ellipsis)]))).toList(),
                    onChanged: loading || onSelectImportedKey == null ? null : (String? val) { if (val != null) onSelectImportedKey!(val); },
                  ),
                ),
              ),
            ),
            if (selectedImportedKeyId != null && selectedImportedKeyId!.isNotEmpty && onDeleteImportedKey != null) ...[
              const SizedBox(width: 8),
              IconButton.outlined(
                tooltip: 'Rename selected saved key',
                onPressed: loading || onRenameImportedKey == null
                    ? null
                    : () => onRenameImportedKey!(selectedImportedKeyId!),
                icon: const Icon(Icons.edit_outlined),
              ),
              const SizedBox(width: 2),
              IconButton.outlined(
                tooltip: 'Delete selected saved key',
                onPressed: loading ? null : () => onDeleteImportedKey!(selectedImportedKeyId!),
                icon: const Icon(Icons.delete_outline_rounded),
              ),
            ],
          ],
        ),
      ],
      const SizedBox(height: 12),
      Text('This machine active key fingerprint ($keyLabel)', style: theme.textTheme.labelMedium),
          const SizedBox(height: 4),
          SelectableText(
            fingerprint.isEmpty ? 'Not loaded yet' : fingerprint,
            style: const TextStyle(fontFamily: 'monospace'),
          ),
          if (publicKey.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                TextButton.icon(
                  onPressed: onImportKeyPaste,
                  icon: const Icon(Icons.paste_rounded, size: 16),
                  label: const Text('Paste PEM'),
                ),
                TextButton.icon(
                  onPressed: onCopyPublicKey,
                  icon: const Icon(Icons.copy_rounded, size: 16),
                  label: const Text('Copy pubkey'),
                ),
                TextButton.icon(
                  onPressed: onExportPublicKey,
                  icon: const Icon(Icons.download_rounded, size: 16),
                  label: const Text('Export adbkey.pub'),
                ),
                TextButton.icon(
                  onPressed: loading ? null : onExportPrivateKey,
                  icon: const Icon(Icons.key_rounded, size: 16),
                  label: const Text('Export private key'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
