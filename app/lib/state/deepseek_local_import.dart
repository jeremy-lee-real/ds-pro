// 「导入到本机对话」: take one DeepSeek conversation and its images to the
// Host's bridge (`POST /dsh-go/v1/deepseek-import/local`), which converts it
// with the official importer's rules and stores it as an ordinary Session.

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:math' show min;

import 'package:dsh_tavern/dsh_tavern.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'connection_state.dart';

/// Why a local import could not read the archive or store one conversation.
class DeepSeekLocalImportException implements Exception {
  const DeepSeekLocalImportException(this.code, this.message, {this.sessionId});

  final String code;
  final String message;

  /// The Host stored this session before a later step failed; retrying the
  /// whole conversation would create a second copy.
  final String? sessionId;

  @override
  String toString() => message;
}

/// A conversation already imported to this Host.
class DeepSeekLocalImportEntry {
  const DeepSeekLocalImportEntry({
    required this.sessionId,
    required this.workspaceId,
    required this.title,
    this.imagesDropped = 0,
    this.imagesOversize = 0,
  });

  final String sessionId;
  final String workspaceId;
  final String title;

  /// Images the selected branch referenced but the Host did not receive or
  /// could not read; [imagesOversize] is the part above the size limits.
  final int imagesDropped;
  final int imagesOversize;
}

/// The conversations in [path], off the UI isolate.
Future<List<DeepSeekSessionSummary>> listDeepSeekExportAsync(String path) =>
    Isolate.run(() => listDeepSeekExport(path));

/// The raw conversation and images named by [id], off the UI isolate.
Future<DeepSeekSessionBundle?> readDeepSeekSessionBundleAsync(String path, String id) =>
    Isolate.run(() => readDeepSeekSessionBundles(path, [id]).firstOrNull);

class DeepSeekLocalImportApi {
  DeepSeekLocalImportApi(this.ref);

  final Ref ref;

  Uri _bridge() {
    final connection = ref.read(localConnectionProvider).value;
    if (connection == null) {
      throw const DeepSeekLocalImportException('engine-not-ready', 'The local engine is not connected');
    }
    return connection.client.connection.resolve('/dsh-go/v1/deepseek-import/local');
  }

  /// Which of [ids] are already here, by conversation id. Deleted sessions are
  /// dropped by the bridge. Asked in batches so the query string stays small.
  Future<Map<String, DeepSeekLocalImportEntry>> imported(Iterable<String> ids) async {
    final list = ids.toList(growable: false);
    if (list.isEmpty) return const {};
    final connection = ref.read(localConnectionProvider).value;
    if (connection == null) return const {};
    final result = <String, DeepSeekLocalImportEntry>{};
    for (var at = 0; at < list.length; at += 100) {
      final chunk = list.sublist(at, min(at + 100, list.length));
      final response = await connection.client.connection.get(
        '/dsh-go/v1/deepseek-import/local',
        query: {'ids': chunk.join(',')},
        timeout: const Duration(seconds: 30),
      );
      if (response.statusCode != 200) {
        throw DeepSeekLocalImportException('status-${response.statusCode}', _errorMessage(response.body));
      }
      final payload = jsonDecode(utf8.decode(response.body));
      final raw = payload is Map ? payload['imported'] : null;
      if (raw is! Map) continue;
      for (final MapEntry(:key, :value) in raw.entries) {
        if (key is String && value is Map && value['sessionId'] is String) {
          result[key] = DeepSeekLocalImportEntry(
            sessionId: value['sessionId'] as String,
            workspaceId: value['workspaceId'] is String ? value['workspaceId'] as String : '',
            title: value['title'] is String ? value['title'] as String : '',
          );
        }
      }
    }
    return result;
  }

  /// Converts and stores one conversation in [workspaceId].
  Future<DeepSeekLocalImportEntry> importBundle({
    required String workspaceId,
    required DeepSeekSessionBundle bundle,
  }) async {
    final connection = ref.read(localConnectionProvider).value;
    if (connection == null) {
      throw const DeepSeekLocalImportException('engine-not-ready', 'The local engine is not connected');
    }
    final body = <String, Object?>{
      'v': 1,
      'workspaceId': workspaceId,
      'conversation': bundle.conversation,
      'images': [
        for (final image in bundle.images)
          {'path': image.path, 'name': image.name, 'mediaType': image.mediaType, 'data': base64Encode(image.data)},
      ],
    };
    // The Host rejects the whole request at 64 MiB. Check it here so a large
    // conversation fails with a sentence instead of a bare 413.
    final bytes = utf8.encode(jsonEncode(body)).length;
    if (bytes > deepSeekImportMaxBodyBytes - deepSeekImportBodyReserveBytes) {
      throw const DeepSeekLocalImportException(
        'too-large',
        'This conversation and its images are too large to import',
      );
    }
    final response = await connection.client.connection.postJson(
      _bridge().path,
      body,
      timeout: const Duration(minutes: 3),
    );
    if (response.statusCode != 200) {
      final payload = _jsonObject(response.body);
      final error = payload?['error'];
      final code = error is Map && error['code'] is String ? error['code'] as String : 'status-${response.statusCode}';
      final message = error is Map && error['message'] is String && (error['message'] as String).isNotEmpty
          ? error['message'] as String
          : 'The conversation could not be imported';
      final sessionId = payload?['sessionId'];
      throw DeepSeekLocalImportException(code, message, sessionId: sessionId is String ? sessionId : null);
    }
    final payload = jsonDecode(utf8.decode(response.body));
    if (payload is! Map || payload['sessionId'] is! String) {
      throw const DeepSeekLocalImportException('invalid-response', 'The Host returned no session id');
    }
    return DeepSeekLocalImportEntry(
      sessionId: payload['sessionId'] as String,
      workspaceId: payload['workspaceId'] is String ? payload['workspaceId'] as String : workspaceId,
      title: payload['title'] is String ? payload['title'] as String : '',
      imagesDropped: payload['imagesDropped'] is int ? payload['imagesDropped'] as int : 0,
      imagesOversize: payload['imagesOversize'] is int ? payload['imagesOversize'] as int : 0,
    );
  }
}

Map<String, Object?>? _jsonObject(List<int> body) {
  try {
    final value = jsonDecode(utf8.decode(body));
    return value is Map ? Map<String, Object?>.from(value) : null;
  } on Object {
    return null;
  }
}

String _errorMessage(List<int> body) {
  try {
    final value = jsonDecode(utf8.decode(body));
    if (value is Map && value['error'] is Map) {
      final message = (value['error'] as Map)['message'];
      if (message is String && message.isNotEmpty) return message;
    }
    if (value is Map && value['message'] is String) return value['message'] as String;
  } on Object {
    // Not JSON.
  }
  return 'The conversation could not be imported';
}

final deepSeekLocalImportProvider = Provider<DeepSeekLocalImportApi>(DeepSeekLocalImportApi.new);