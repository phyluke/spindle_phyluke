import 'package:spindle/features/hosts/domain/saved_host.dart';
import 'package:spindle/features/sftp/domain/sftp_session.dart';

abstract class SftpRepository {
  Future<SftpSession> connect(SavedHost host);
}
