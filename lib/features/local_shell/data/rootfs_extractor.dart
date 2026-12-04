import 'dart:io';

import 'package:spindle/features/local_shell/data/proot_runner.dart';
import 'package:spindle/features/local_shell/domain/local_shell_distro.dart';
import 'package:spindle/features/local_shell/domain/local_shell_paths.dart';
import 'package:spindle/features/local_shell/domain/proot_command.dart';

class ExtractionException implements Exception {
const ExtractionException(this.message);

final String message;

@override
String toString() => 'ExtractionException($message)';
}

abstract interface class RootfsExtractor {
Future<void> extract();
}

class ProotRootfsExtractor implements RootfsExtractor {
ProotRootfsExtractor(this.paths, {this.distro});

final LocalShellPaths paths;
final LocalShellDistro? distro;

bool get _isGzipArchive {
final urlPath = distro?.manifest.archiveUrl.path.toLowerCase() ?? '';
if (urlPath.endsWith('.gz') || urlPath.endsWith('.tgz')) return true;
final dlPath = paths.downloadPath.toLowerCase();
return dlPath.endsWith('.gz') || dlPath.endsWith('.tgz');
}

@override
Future<void> extract() async {
final rootfsDirectory = Directory(paths.rootfsDir);
if (await rootfsDirectory.exists()) {
  await rootfsDirectory.delete(recursive: true);
}
await rootfsDirectory.create(recursive: true);

final isGzip = _isGzipArchive;
final command =
    ProotCommandBuilder(
      prootBinary: paths.prootBinary,
      loaderPath: paths.loaderPath,
      libraryPath: paths.nativeLibraryDir,
      tmpDir: paths.tmpDir,
    ).extractTar(
      archivePath: paths.downloadPath,
      rootfsDir: paths.rootfsDir,
      tarBinary: paths.tarBinary,
      xzBinary: paths.xzBinary,
      stripComponents: isGzip ? 0 : 1,
      excludes: const ['dev/*', './dev/*'],
    );

final ProotRunResult result;
try {
  result = await runProot(command);
} catch (error) {
  throw ExtractionException('Could not launch proot/tar: $error');
}

if (result.exitCode != 0) {
  throw ExtractionException(
    'tar exited with ${result.exitCode}: ${result.stderr}',
  );
}
}
}