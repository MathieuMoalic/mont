// ignore: avoid_web_libraries_in_flutter
import 'dart:html' as html;

import 'dart:typed_data';

/// Downloads a file through the browser (blob + anchor click).
Future<bool> saveFile(
  Uint8List bytes,
  String filename, {
  required String mimeType,
}) async {
  final blob = html.Blob([bytes], mimeType);
  final url = html.Url.createObjectUrlFromBlob(blob);
  html.AnchorElement(href: url)
    ..download = filename
    ..click();
  html.Url.revokeObjectUrl(url);
  return true;
}
