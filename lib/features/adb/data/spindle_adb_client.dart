import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';

class ImportedAdbKey {
  const ImportedAdbKey({
    required this.id,
    required this.name,
    required this.fingerprint,
    this.source = 'imported',
  });

  final String id;
  final String name;
  final String fingerprint;
  final String source;
  String get keyRef => '$source:$id';

  factory ImportedAdbKey.fromMap(Map<dynamic, dynamic>? map) {
    return ImportedAdbKey(
      id: (map?['id'] as String?) ?? '',
      name: (map?['name'] as String?) ?? 'Imported key',
      fingerprint: (map?['fingerprint'] as String?) ?? '',
      source: (map?['source'] as String?) ?? 'imported',
    );
  }
}

class AdbKeyInfo {
  const AdbKeyInfo({
    required this.hasKey,
    required this.fingerprint,
    this.source = 'device',
    this.selectedImportedId,
    this.selectedKeyRef,
    this.importedKeys = const [],
  });

  final bool hasKey;
  final String fingerprint;
  final String source;
  final String? selectedImportedId;
  final String? selectedKeyRef;
  final List<ImportedAdbKey> importedKeys;

  factory AdbKeyInfo.fromMap(Map<dynamic, dynamic>? map) {
    final rawList = map?['importedKeys'];
    final imported = <ImportedAdbKey>[];
    if (rawList is List) {
      for (final item in rawList) {
        if (item is Map) {
          final entry = ImportedAdbKey.fromMap(item);
          if (entry.id.isNotEmpty) {
            imported.add(entry);
          }
        }
      }
    }
    final rawSelected = (map?['selectedImportedId'] as String?) ?? '';
    final rawSelectedRef = map?['selectedKeyRef'] as String?;
    return AdbKeyInfo(
      hasKey: map?['hasKey'] == true,
      fingerprint: (map?['fingerprint'] as String?) ?? '',
      source: (map?['source'] as String?) ?? 'device',
      selectedImportedId: rawSelected.isEmpty ? null : rawSelected,
      selectedKeyRef: rawSelectedRef?.isNotEmpty == true
          ? rawSelectedRef
          : (rawSelected.isEmpty ? null : 'imported:$rawSelected'),
      importedKeys: imported,
    );
  }
}

class AdbConnectionTestResult {
  const AdbConnectionTestResult({
    required this.connected,
    required this.host,
    required this.port,
    required this.fingerprint,
    required this.model,
  });

  final bool connected;
  final String host;
  final int port;
  final String fingerprint;
  final String model;

  factory AdbConnectionTestResult.fromMap(Map<dynamic, dynamic>? map) {
    return AdbConnectionTestResult(
      connected: map?['connected'] == true,
      host: (map?['host'] as String?) ?? '',
      port: (map?['port'] as int?) ?? 5555,
      fingerprint: (map?['fingerprint'] as String?) ?? '',
      model: ((map?['model'] as String?) ?? '').trim(),
    );
  }
}

class SpindleAdbClient {
  const SpindleAdbClient({
    this.channel = const MethodChannel('spindle/adb'),
    this.shellEventsChannel = const EventChannel('spindle/adb/shellEvents'),
  });

  final MethodChannel channel;
  final EventChannel shellEventsChannel;

  Future<AdbKeyInfo> ensureKey() async {
    final raw = await channel.invokeMethod('ensureKey');
    final map = raw is Map ? raw : null;
    return AdbKeyInfo.fromMap(map);
  }

  Future<AdbKeyInfo> useDeviceKey() async {
    final raw = await channel.invokeMethod('useDeviceKey');
    final map = raw is Map ? raw : null;
    return AdbKeyInfo.fromMap(map);
  }

  Future<AdbKeyInfo> generateKey() async {
    final raw = await channel.invokeMethod('generateKey');
    final map = raw is Map ? raw : null;
    return AdbKeyInfo.fromMap(map);
  }

  Future<AdbKeyInfo> importKeyPem(String pem, {String? name}) async {
    final raw = await channel.invokeMethod('importKey', {
      'pem': pem,
      if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
    });
    final map = raw is Map ? raw : null;
    return AdbKeyInfo.fromMap(map);
  }

  Future<AdbKeyInfo> selectImportedKey(String id) async {
    final raw = await channel.invokeMethod('selectImportedKey', {'id': id});
    final map = raw is Map ? raw : null;
    return AdbKeyInfo.fromMap(map);
  }

  Future<AdbKeyInfo> deleteImportedKey(String keyRef) async {
    final raw = await channel.invokeMethod('deleteImportedKey', {
      'id': keyRef.contains(':') ? keyRef.split(':').last : keyRef,
      'keyRef': keyRef,
    });
    final map = raw is Map ? raw : null;
    return AdbKeyInfo.fromMap(map);
  }

  Future<AdbKeyInfo> renameImportedKey(String keyRef, String name) async {
    final raw = await channel.invokeMethod('renameImportedKey', {
      'id': keyRef.contains(':') ? keyRef.split(':').last : keyRef,
      'keyRef': keyRef,
      'name': name.trim(),
    });
    final map = raw is Map ? raw : null;
    return AdbKeyInfo.fromMap(map);
  }

  Future<AdbKeyInfo> keyInfoFor(String keyRef) async {
    final raw = await channel.invokeMethod('keyInfoFor', {'keyRef': keyRef});
    final map = raw is Map ? raw : null;
    return AdbKeyInfo.fromMap(map);
  }

  Future<AdbKeyInfo> generateStoredKey({String? name}) async {
    final raw = await channel.invokeMethod('generateStoredKey', {
      if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
    });
    final map = raw is Map ? raw : null;
    return AdbKeyInfo.fromMap(map);
  }

  Future<String> privateKeyPem({String? keyRef}) async {
    final raw = await channel.invokeMethod('privateKeyPem', {
      'keyRef': ?keyRef,
    });
    return raw is String ? raw : '';
  }

  Future<String> publicKey() async {
    final raw = await channel.invokeMethod('publicKey');
    return (raw is String ? raw : '').trim();
  }

  Future<String> publicKeyFor(String keyRef) async {
    final raw = await channel.invokeMethod('publicKey', {'keyRef': keyRef});
    return (raw is String ? raw : '').trim();
  }

  Future<AdbConnectionTestResult> testConnection({
    required String host,
    required int port,
    String keyRef = 'device',
  }) async {
    final raw = await channel.invokeMethod('testConnection', {
      'host': host,
      'port': port,
      'keyRef': keyRef,
    });
    final map = raw is Map ? raw : null;
    return AdbConnectionTestResult.fromMap(map);
  }

  Future<String> shell(String command) async {
    final raw = await channel.invokeMethod('shell', {'command': command});
    return raw is String ? raw : '';
  }

  Stream<String?> interactiveShellOutput() =>
      shellEventsChannel.receiveBroadcastStream().map((event) => event as String?);

  Future<void> openInteractiveShell() async {
    await channel.invokeMethod<bool>('openInteractiveShell');
  }

  Future<void> writeInteractiveShell(String text) async {
    await channel.invokeMethod<bool>('writeInteractiveShell', {'text': text});
  }

  Future<void> resizeInteractiveShell({
    required int columns,
    required int rows,
    int pixelWidth = 0,
    int pixelHeight = 0,
  }) async {
    await channel.invokeMethod<bool>('resizeInteractiveShell', {
      'columns': columns,
      'rows': rows,
      'pixelWidth': pixelWidth,
      'pixelHeight': pixelHeight,
    });
  }

  Future<void> closeInteractiveShell() async {
    await channel.invokeMethod<bool>('closeInteractiveShell');
  }

  Future<void> cancelShell() async {
    await channel.invokeMethod<bool>('cancelShell');
  }

  Future<bool> startScrcpy({
    required String host,
    int port = 5555,
    String keyRef = 'device',
    int maxSize = 1024,
    int bitRate = 2500000,
    int maxFps = 60,
    bool screenOff = false,
  }) async {
    final raw = await channel.invokeMethod('startScrcpy', {
      'host': host,
      'port': port,
      'keyRef': keyRef,
      'maxSize': maxSize,
      'bitRate': bitRate,
      'maxFps': maxFps,
      'screenOff': screenOff,
    });
    return raw == true;
  }

  Future<void> disconnect() async {
    await channel.invokeMethod('disconnect');
  }
}

class PickedKeyFile {
  const PickedKeyFile({required this.name, required this.content});
  final String name;
  final String content;
}

Future<PickedKeyFile?> pickAdbKeyFileWithName() async {
  final result = await FilePicker.pickFiles(withData: true);
  if (result == null || result.files.isEmpty) return null;
  final file = result.files.first;
  final bytes = file.bytes;
  if (bytes == null) return null;
  final rawName = file.name.trim();
  final dotIdx = rawName.lastIndexOf('.');
  final cleanName = dotIdx > 0 ? rawName.substring(0, dotIdx) : rawName;
  return PickedKeyFile(
    name: cleanName.isEmpty ? 'Imported key' : cleanName,
    content: utf8.decode(bytes).trim(),
  );
}

Future<String?> pickAdbKeyFileContent() async {
  final picked = await pickAdbKeyFileWithName();
  return picked?.content;
}

Future<String?> exportAdbPublicKeyFile(String publicKeyLine) async {
  return FilePicker.saveFile(
    dialogTitle: 'Export ADB public key',
    fileName: 'adbkey.pub',
    bytes: Uint8List.fromList(utf8.encode('$publicKeyLine\n')),
  );
}

Future<String?> exportAdbPrivateKeyFile(String privateKeyPem) async {
  return FilePicker.saveFile(
    dialogTitle: 'Export ADB private key',
    fileName: 'adbkey-private.pem',
    bytes: Uint8List.fromList(utf8.encode(privateKeyPem)),
  );
}
