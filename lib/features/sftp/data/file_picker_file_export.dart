import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:spindle/features/sftp/domain/file_export.dart';

class FilePickerFileExport implements FileExport {
  const FilePickerFileExport();

  @override
  Future<String?> save(String fileName, Uint8List bytes) {
    return FilePicker.saveFile(fileName: fileName, bytes: bytes);
  }
}
