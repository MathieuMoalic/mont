import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

/// Saves a file via the platform save dialog. False when the user cancelled.
Future<bool> saveFile(
  Uint8List bytes,
  String filename, {
  required String mimeType,
}) async =>
    await FilePicker.platform.saveFile(fileName: filename, bytes: bytes) !=
    null;
