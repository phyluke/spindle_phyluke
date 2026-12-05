import 'dart:async';
import 'dart:convert';

import 'package:spindle/features/adb/data/spindle_adb_client.dart';
import 'package:spindle/features/hosts/domain/saved_host.dart';
import 'package:spindle/features/terminal/domain/ssh_terminal_repository.dart';
import 'package:spindle/features/terminal/domain/ssh_terminal_session.dart';

class AdbTerminalRepository implements SshTerminalRepository {
  const AdbTerminalRepository(this._client);

  final SpindleAdbClient _client;

  @override
  Future<SshTerminalSession> connect(
    SavedHost host, {
    required int columns,
    required int rows,
  }) async {
    final session = _AdbTerminalSession(_client);
    session.listen();
    try {
      await _client
          .testConnection(
            host: host.host,
            port: host.port,
            keyRef: host.thisMachineActiveKey,
          )
          .timeout(const Duration(seconds: 15));
      await _client.openInteractiveShell();
      await _client.resizeInteractiveShell(columns: columns, rows: rows);
      return session;
    } catch (_) {
      await session.close();
      rethrow;
    }
  }
}

class _AdbTerminalSession implements SshTerminalSession {
  _AdbTerminalSession(this._client);

  final SpindleAdbClient _client;
  final StreamController<List<int>> _stdout = StreamController<List<int>>();
  final Completer<void> _done = Completer<void>();
  StreamSubscription<String?>? _subscription;
  bool _closed = false;

  void listen() {
    _subscription = _client.interactiveShellOutput().listen(
      (text) {
        if (text == null) {
          _finish();
        } else if (!_closed) {
          _stdout.add(utf8.encode(text));
        }
      },
      onError: (Object error, StackTrace stack) {
        if (!_closed) _stdout.addError(error, stack);
        _finish();
      },
      onDone: _finish,
      cancelOnError: false,
    );
  }

  @override
  Stream<List<int>> get stdout => _stdout.stream;

  @override
  Stream<List<int>> get stderr => const Stream.empty();

  @override
  Future<void> get done => _done.future;

  @override
  Future<void> send(List<int> data) =>
      _client.writeInteractiveShell(utf8.decode(data, allowMalformed: true));

  @override
  void resize(int columns, int rows, int pixelWidth, int pixelHeight) {
    unawaited(
      _client.resizeInteractiveShell(
        columns: columns,
        rows: rows,
        pixelWidth: pixelWidth,
        pixelHeight: pixelHeight,
      ),
    );
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _subscription?.cancel();
    await _client.closeInteractiveShell();
    await _stdout.close();
    _finish();
  }

  void _finish() {
    _closed = true;
    if (!_done.isCompleted) _done.complete();
    if (!_stdout.isClosed) unawaited(_stdout.close());
  }
}
