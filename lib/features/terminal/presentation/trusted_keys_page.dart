import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:spindle/core/presentation/spindle_brand.dart';
import 'package:spindle/core/presentation/system_navigation_insets.dart';
import 'package:spindle/core/theme/theme_controller.dart';
import 'package:spindle/features/adb/data/spindle_adb_client.dart';
import 'package:spindle/features/terminal/domain/host_key_verifier.dart';

class TrustedKeysPage extends StatefulWidget {
  const TrustedKeysPage({
    required this.verifier,
    required this.adbClient,
    this.themeController,
    super.key,
  });

  final HostKeyVerifier verifier;
  final SpindleAdbClient adbClient;
  final ThemeController? themeController;

  @override
  State<TrustedKeysPage> createState() => _TrustedKeysPageState();
}

class _TrustedKeysPageState extends State<TrustedKeysPage> {
  Future<_KeyPageData>? _future;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<_KeyPageData> _load() async {
    final results = await Future.wait([
      widget.verifier.loadTrustedKeys(),
      widget.adbClient.ensureKey(),
    ]);
    return _KeyPageData(
      trusted: results[0] as List<HostKeyRecord>,
      imported: (results[1] as AdbKeyInfo).importedKeys,
    );
  }

  void _refresh() => setState(() => _future = _load());

  void _showError(Object error) {
    if (!mounted) return;
    final message = error is PlatformException
        ? (error.message ?? error.code)
        : error.toString();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  Future<void> _confirmRemove(HostKeyRecord record) async {
    final removed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Forget trusted key?'),
        content: Text(
          'You will be asked to trust the key again next time you connect to '
          '${record.host}:${record.port}.',
        ),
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
            child: const Text('Forget'),
          ),
        ],
      ),
    );
    if (removed ?? false) {
      try {
        await widget.verifier.removeTrustedKey(record.host, record.port);
        if (mounted) _refresh();
      } catch (error) {
        _showError(error);
      }
    }
  }

  Future<String?> _askName({
    String initial = '',
    String title = 'Name imported key',
  }) async {
    final controller = TextEditingController(text: initial);
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(labelText: 'Key name'),
          onSubmitted: (value) => Navigator.of(context).pop(value.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    controller.dispose();
    final trimmed = name?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }

  Future<void> _importFile() async {
    try {
      final picked = await pickAdbKeyFileWithName();
      if (picked == null || !mounted) return;
      final name = await _askName(initial: picked.name);
      if (name == null || !mounted) return;
      await widget.adbClient.importKeyPem(picked.content, name: name);
      if (mounted) _refresh();
    } catch (error) {
      _showError(error);
    }
  }

  Future<void> _importPaste() async {
    final pemController = TextEditingController();
    final pem = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Paste private key'),
        content: TextField(
          controller: pemController,
          minLines: 5,
          maxLines: 9,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: '-----BEGIN PRIVATE KEY-----',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(pemController.text),
            child: const Text('Continue'),
          ),
        ],
      ),
    );
    pemController.dispose();
    if (pem == null || pem.trim().isEmpty || !mounted) return;
    final name = await _askName();
    if (name == null || !mounted) return;
    try {
      await widget.adbClient.importKeyPem(pem.trim(), name: name);
      if (mounted) _refresh();
    } catch (error) {
      _showError(error);
    }
  }

  Future<void> _rename(ImportedAdbKey key) async {
    final name = await _askName(initial: key.name, title: 'Rename key');
    if (name == null) return;
    try {
      await widget.adbClient.renameImportedKey(key.keyRef, name);
      if (mounted) _refresh();
    } catch (error) {
      _showError(error);
    }
  }

  Future<void> _delete(ImportedAdbKey key) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete imported key?'),
        content: Text(
          'Delete “${key.name}”? Machines using this key may need another key selected.',
        ),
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
    if (confirmed != true) return;
    try {
      await widget.adbClient.deleteImportedKey(key.keyRef);
      if (mounted) _refresh();
    } catch (error) {
      _showError(error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.themeController?.palette;
    final body = SafeArea(
      bottom: shouldApplyBottomSafeArea(context),
      child: Column(
        children: [
          _Header(onBack: () => Navigator.of(context).pop()),
          Expanded(
            child: FutureBuilder<_KeyPageData>(
              future: _future,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (snapshot.hasError) {
                  return Center(
                    child: TextButton.icon(
                      onPressed: _refresh,
                      icon: const Icon(Icons.refresh),
                      label: Text('Could not load keys: ${snapshot.error}'),
                    ),
                  );
                }
                final data = snapshot.data ?? const _KeyPageData();
                final trusted = [...data.trusted]
                  ..sort((a, b) => a.host.compareTo(b.host));
                return ListView(
                  padding: const EdgeInsets.fromLTRB(18, 0, 18, 28),
                  children: [
                    const _SectionTitle('Trusted fingerprints'),
                    if (trusted.isEmpty)
                      const _SectionEmpty('No trusted server fingerprints yet.')
                    else
                      for (final record in trusted) ...[
                        _TrustedKeyTile(
                          record: record,
                          onRemove: () => _confirmRemove(record),
                        ),
                        const SizedBox(height: 10),
                      ],
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        const Expanded(
                          child: _SectionTitle('Imported ADB keys'),
                        ),
                        IconButton(
                          tooltip: 'Import key file',
                          onPressed: _importFile,
                          icon: const Icon(Icons.file_open_outlined),
                        ),
                        IconButton(
                          tooltip: 'Paste key',
                          onPressed: _importPaste,
                          icon: const Icon(Icons.content_paste_go_rounded),
                        ),
                      ],
                    ),
                    if (data.imported.isEmpty)
                      const _SectionEmpty('No imported ADB keys yet.')
                    else
                      for (final key in data.imported) ...[
                        _ImportedKeyTile(
                          keyInfo: key,
                          onRename: () => _rename(key),
                          onDelete: () => _delete(key),
                        ),
                        const SizedBox(height: 10),
                      ],
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );

    return Scaffold(
      body: palette == null
          ? body
          : SpindleBackdrop(palette: palette, child: body),
    );
  }
}

class _KeyPageData {
  const _KeyPageData({this.trusted = const [], this.imported = const []});
  final List<HostKeyRecord> trusted;
  final List<ImportedAdbKey> imported;
}

class _Header extends StatelessWidget {
  const _Header({required this.onBack});
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 10, 18, 18),
      child: Row(
        children: [
          IconButton(
            onPressed: onBack,
            icon: const Icon(Icons.arrow_back_rounded),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Keys', style: theme.textTheme.headlineSmall),
                Text(
                  'Trusted fingerprints and imported ADB keys.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SpindleGlyph(size: 26),
        ],
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.title);
  final String title;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Text(
      title,
      style: Theme.of(context).textTheme.titleMedium?.copyWith(
        fontWeight: FontWeight.w800,
      ),
    ),
  );
}

class _SectionEmpty extends StatelessWidget {
  const _SectionEmpty(this.message);
  final String message;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 2, 4, 14),
    child: Text(
      message,
      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );
}

class _TrustedKeyTile extends StatelessWidget {
  const _TrustedKeyTile({required this.record, required this.onRemove});
  final HostKeyRecord record;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return _KeyTileFrame(
      icon: Icons.verified_user_outlined,
      trailing: IconButton(
        tooltip: 'Forget',
        icon: const Icon(Icons.delete_outline_rounded),
        color: colorScheme.error,
        onPressed: onRemove,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('${record.host}:${record.port}', style: theme.textTheme.titleSmall),
          const SizedBox(height: 2),
          Text(record.type, style: theme.textTheme.bodySmall?.copyWith(
            color: colorScheme.onSurfaceVariant,
          )),
          const SizedBox(height: 8),
          SelectableText(record.fingerprint, style: const TextStyle(
            fontFamily: 'monospace', fontSize: 11.5,
          )),
        ],
      ),
    );
  }
}

class _ImportedKeyTile extends StatelessWidget {
  const _ImportedKeyTile({
    required this.keyInfo,
    required this.onRename,
    required this.onDelete,
  });
  final ImportedAdbKey keyInfo;
  final VoidCallback onRename;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return _KeyTileFrame(
      icon: Icons.key_outlined,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: 'Rename',
            onPressed: onRename,
            icon: const Icon(Icons.edit_outlined),
          ),
          IconButton(
            tooltip: 'Delete',
            onPressed: onDelete,
            color: colors.error,
            icon: const Icon(Icons.delete_outline_rounded),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(keyInfo.name, style: theme.textTheme.titleSmall),
          const SizedBox(height: 8),
          SelectableText(keyInfo.fingerprint, style: const TextStyle(
            fontFamily: 'monospace', fontSize: 11.5,
          )),
        ],
      ),
    );
  }
}

class _KeyTileFrame extends StatelessWidget {
  const _KeyTileFrame({
    required this.icon,
    required this.child,
    required this.trailing,
  });
  final IconData icon;
  final Widget child;
  final Widget trailing;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: colors.primary, size: 22),
          const SizedBox(width: 10),
          Expanded(child: Padding(padding: const EdgeInsets.only(top: 4), child: child)),
          trailing,
        ],
      ),
    );
  }
}
