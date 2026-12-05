import 'package:spindle/features/hosts/domain/saved_host.dart';
import 'package:spindle/features/terminal/domain/ssh_terminal_repository.dart';
import 'package:spindle/features/terminal/domain/ssh_terminal_session.dart';

class RoutingTerminalRepository implements SshTerminalRepository {
  const RoutingTerminalRepository({
    required this.ssh,
    required this.mosh,
    required this.local,
    required this.adb,
  });

  final SshTerminalRepository ssh;
  final SshTerminalRepository mosh;
  final SshTerminalRepository local;
  final SshTerminalRepository adb;

  @override
  Future<SshTerminalSession> connect(
    SavedHost host, {
    required int columns,
    required int rows,
  }) {
    final repository = host.protocol == MachineProtocol.adb
        ? adb
        : host.isLocal
        ? local
        : host.useMosh
        ? mosh
        : ssh;
    return repository.connect(host, columns: columns, rows: rows);
  }
}
