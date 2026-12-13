// Ask the on-device engine for the signed-in DeepSeek account's chat-history
// export, then download the ZIP to a file the app can read.
//
// The account grant stays inside the engine: the bridge route returns only the
// signed download URL. The DeepSeek export API is the same one the official
// DSH 0.3 importer uses (`/api/v0/chat_history/*`).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import 'connection_state.dart';

/// Why an account export could not be started or downloaded.
class DeepSeekExportException implements Exception {
  const DeepSeekExportException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => message;
}

/// The largest account export the app will write to its cache.
const deepSeekExportMaxBytes = 2 * 1024 * 1024 * 1024;

/// Starts (or reuses) the account's export, waits for it, and downloads the ZIP.
///
/// [onProgress] receives the bridge phase (`exporting`) and then the download's
/// received bytes; it is advisory. The returned path is in the app's temporary
/// directory and is safe to hand to the Tavern importer.
Future<String> exportDeepSeekAccountArchive(
  ProviderContainer container, {
  void Function(String stage, int received, int? total)? onProgress,
}) async {
  final connection = container.read(localConnectionProvider).value;
  if (connection == null) {
    throw const DeepSeekExportException('engine-not-ready', 'The local engine is not connected');
  }
  onProgress?.call('exporting', 0, null);
  final response = await connection.client.connection.postJson(
    '/dsh-go/v1/deepseek-export',
    const <String, Object?>{},
    timeout: const Duration(minutes: 31),
  );
  if (response.statusCode != 200) {
    final message = _errorMessage(response.body);
    throw DeepSeekExportException('export-${response.statusCode}', message);
  }
  final payload = jsonDecode(utf8.decode(response.body));
  final url = payload is Map ? payload['url'] : null;
  if (url is! String || url.isEmpty) {
    throw const DeepSeekExportException('export/url', 'DeepSeek returned no download URL');
  }

  final directory = await getTemporaryDirectory();
  final file = File('${directory.path}/deepseek_data-${DateTime.now().millisecondsSinceEpoch}.zip');
  final client = HttpClient();
  try {
    final request = await client.getUrl(Uri.parse(url));
    final reply = await request.close();
    if (reply.statusCode != 200) {
      await reply.drain<void>();
      throw DeepSeekExportException('download-${reply.statusCode}', 'DeepSeek download failed');
    }
    final total = reply.contentLength >= 0 ? reply.contentLength : null;
    var received = 0;
    final sink = file.openWrite();
    try {
      await for (final chunk in reply) {
        if (received + chunk.length > deepSeekExportMaxBytes) {
          throw const DeepSeekExportException('download/too-large', 'The export is too large to download');
        }
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call('download', received, total);
      }
    } finally {
      await sink.close();
    }
    return file.path;
  } on Object {
    try {
      await file.delete();
    } on Object {
      // The download already failed; leaving no file is best effort.
    }
    rethrow;
  } finally {
    client.close(force: true);
  }
}

String _errorMessage(List<int> body) {
  try {
    final value = jsonDecode(utf8.decode(body));
    if (value is Map) {
      if (value['error'] case final Map error) {
        if (error['message'] case final String message) return message;
      }
      if (value['message'] case final String message) return message;
    }
  } on Object {
    // Not JSON; use the generic text below.
  }
  return 'DeepSeek account export failed';
}