// 官方 0.3 主机的 DeepSeek 导入：Host 负责导出、下载和写入工作区，App 只
// 跟着 NDJSON 进度走。和 0.2.2 时代 bridge 直写 session 不同，会话由主机
// 的导入器生成，所以导入完就是完整的历史，不需要再发一条消息才看得到。

import 'dart:io';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'connection_state.dart';

/// Throws [StateError] when the local engine is not connected.
class DeepSeekChatImport {
  DeepSeekChatImport(this.ref);

  final Ref ref;

  DshClient? get _client => ref.read(localConnectionProvider).value?.client;

  /// Null when this Host (or carrier) has no DeepSeek import endpoint.
  Future<DeepSeekImportLimits?> limits() async {
    final client = _client;
    if (client == null) return null;
    return client.deepSeekImportLimits();
  }

  Stream<DeepSeekImportEvent> fromAccount({required String workspaceId}) {
    final client = _client;
    if (client == null) throw StateError('The local engine is not connected');
    return client.importDeepSeekFromAccount(workspaceId: workspaceId);
  }

  Stream<DeepSeekImportEvent> fromArchive({required String workspaceId, required File file}) async* {
    final client = _client;
    if (client == null) throw StateError('The local engine is not connected');
    final length = await file.length();
    yield* client.importDeepSeekArchive(workspaceId: workspaceId, bytes: file.openRead(), length: length);
  }
}

final deepSeekChatImportProvider = Provider<DeepSeekChatImport>(DeepSeekChatImport.new);