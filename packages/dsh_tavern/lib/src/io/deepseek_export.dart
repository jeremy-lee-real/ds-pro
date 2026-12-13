// DeepSeek's「导出所有历史对话」ZIP (chat.deepseek.com): one
// `chat_sessions/<id>.json` per conversation, each a tree of messages
// (`id` / `parent_id`) whose `current_message_id` names the branch last on
// screen, and a `chat_session_index.json` of when each was last used. A
// message is a list of fragments: what was asked (REQUEST), the reasoning
// (THINK), the reply (RESPONSE), DeepSeek's own canned refusals
// (TEMPLATE_RESPONSE), attached files (FILE).
//
// The field names are those DeepSeek's own importer reads
// (deepseek-ai/deepseek-harness, packages/experimental/deepseek-chat-import,
// MIT). Everything here is synchronous and reads the archive from its path,
// one entry at a time: callers run it off the main isolate.

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';

final _sessionEntry = RegExp(r'^chat_sessions/([^/]+)\.json$');

/// The largest conversation file read. One above it is left out of the list.
const deepSeekSessionMaxBytes = 128 * 1024 * 1024;

/// The largest image taken out of an export for a local import.
const deepSeekImageMaxBytes = 8 * 1024 * 1024;

/// The Host's whole import request limit, and the room its JSON envelope needs.
/// A conversation plus its images above the rest is refused before sending.
const deepSeekImportMaxBodyBytes = 64 * 1024 * 1024;
const deepSeekImportBodyReserveBytes = 4 * 1024 * 1024;

/// The image bytes one imported conversation carries, by export path.
class DeepSeekBundleImage {
  const DeepSeekBundleImage({required this.path, required this.name, required this.mediaType, required this.data});

  /// The archive entry name the export's `FILE.export_path` names.
  final String path;

  /// The leaf name without the export's leading file id.
  final String name;
  final String mediaType;
  final Uint8List data;
}

/// One conversation exactly as the export carries it, plus its images: what
/// the Host-side importer converts (branch, reasoning, cards and titles are
/// its rules, not this package's).
class DeepSeekSessionBundle {
  const DeepSeekSessionBundle({required this.id, required this.conversation, required this.images});

  final String id;

  /// The parsed `chat_sessions/<id>.json` document.
  final Map<String, Object?> conversation;
  final List<DeepSeekBundleImage> images;
}

/// The images in one conversation's export directory, by extension. The Host
/// decides which ones the selected branch actually references.
const _imageMediaTypes = {
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.webp': 'image/webp',
  '.gif': 'image/gif',
};

final _imageFileId = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}[_-]',
  caseSensitive: false,
);

/// The file at a path is not a DeepSeek export.
class DeepSeekExportException implements Exception {
  const DeepSeekExportException();

  @override
  String toString() => 'Not a DeepSeek chat export.';
}

/// One conversation, as a list of them shows it.
class DeepSeekSessionSummary {
  const DeepSeekSessionSummary({required this.id, required this.title, required this.messageCount, this.updatedAt});

  final String id;
  final String title;

  /// Messages that would be taken in, over every branch.
  final int messageCount;
  final DateTime? updatedAt;
}

/// One message taken from a conversation.
class DeepSeekMessage {
  const DeepSeekMessage({
    required this.id,
    required this.parentId,
    required this.isUser,
    required this.text,
    required this.reasoning,
    required this.at,
    required this.hidden,
    required this.status,
  });

  final int id;

  /// The nearest message above it that was also taken; null at a root.
  final int? parentId;
  final bool isUser;
  final String text;
  final String? reasoning;
  final DateTime? at;

  /// A reply DeepSeek did not finish, withdrew, or answered with a canned
  /// refusal: kept to be read, never sent to a model again.
  final bool hidden;
  final String status;
}

/// One conversation: every branch, parents before their children.
class DeepSeekSession {
  DeepSeekSession({required this.id, required this.title, required this.messages, required this.currentId});

  final String id;
  final String title;
  final List<DeepSeekMessage> messages;

  /// Where the branch last on screen ends; null in an empty conversation.
  final int? currentId;

  /// The branch last on screen, oldest first.
  late final List<DeepSeekMessage> currentPath = () {
    final byId = {for (final message in messages) message.id: message};
    final path = <DeepSeekMessage>[];
    for (var at = byId[currentId]; at != null; at = byId[at.parentId]) {
      path.add(at);
    }
    return path.reversed.toList();
  }();
}

/// Whether the file at [path] is a DeepSeek export. Reads only the archive's
/// directory.
bool isDeepSeekExport(String path) {
  try {
    return _open(path, (entries) => true);
  } on Object {
    return false;
  }
}

/// The conversations in the export at [path], the most recently used first.
List<DeepSeekSessionSummary> listDeepSeekExport(String path) => _open(path, (entries) {
  final updated = _updatedAt(entries['chat_session_index.json']);
  final result = <DeepSeekSessionSummary>[];
  for (final MapEntry(key: id, value: entry) in _sessions(entries).entries) {
    final session = _read(id, entry);
    if (session == null || session.messages.isEmpty) continue;
    result.add(
      DeepSeekSessionSummary(
        id: id,
        title: session.title,
        messageCount: session.messages.length,
        updatedAt: updated[id] ?? session.messages.last.at,
      ),
    );
  }
  return result..sort(_newestFirst);
});

/// Last used, newest first; a conversation with no usable time (or two with
/// the same time) falls back to the longer one.
int _newestFirst(DeepSeekSessionSummary a, DeepSeekSessionSummary b) {
  final at = a.updatedAt;
  final bt = b.updatedAt;
  if (at != null && bt != null) {
    final byTime = bt.compareTo(at);
    if (byTime != 0) return byTime;
  } else if (at != null) {
    return -1;
  } else if (bt != null) {
    return 1;
  }
  return b.messageCount.compareTo(a.messageCount);
}

/// The conversations named by [ids], in that order. One that is missing or
/// unreadable is left out.
List<DeepSeekSession> readDeepSeekSessions(String path, List<String> ids) => _open(path, (entries) {
  final sessions = _sessions(entries);
  return [
    for (final id in ids)
      if (sessions[id] case final entry?)
        if (_read(id, entry) case final session? when session.messages.isNotEmpty) session,
  ];
});

/// The raw conversations named by [ids] with their images, for the Host-side
/// importer. A conversation missing from the archive is left out.
///
/// Only images the selected branch references are carried: the Host converts
/// that branch, and images from abandoned branches would otherwise use up the
/// per-conversation budget and be dropped there.
List<DeepSeekSessionBundle> readDeepSeekSessionBundles(String path, List<String> ids) => _open(path, (entries) {
  final sessions = _sessions(entries);
  final result = <DeepSeekSessionBundle>[];
  for (final id in ids) {
    final entry = sessions[id];
    if (entry == null) continue;
    final json = _json(entry);
    if (json is! Map<String, Object?>) continue;
    final images = <DeepSeekBundleImage>[];
    var bytes = 0;
    for (final exportPath in _branchImagePaths(json)) {
      final file = entries[exportPath];
      if (file == null || file.size > deepSeekImageMaxBytes) continue;
      final mediaType = _imageMediaType(exportPath);
      if (mediaType == null) continue;
      if (bytes + file.size > 32 * 1024 * 1024) continue;
      images.add(
        DeepSeekBundleImage(
          path: exportPath,
          name: _imageName(exportPath),
          mediaType: mediaType,
          data: Uint8List.fromList(file.content),
        ),
      );
      bytes += file.size;
      file.clear();
    }
    result.add(DeepSeekSessionBundle(id: id, conversation: json, images: images));
  }
  return result;
});

/// The `FILE.export_path` values of the branch ending at `current_message_id`.
/// Mirrors the Host's branch rule: current, else the greatest message id, then
/// follow `parent_id` to a root; a broken or looping chain stops at the break.
List<String> _branchImagePaths(Map<String, Object?> json) {
  final messages = json['messages'];
  if (messages is! List<Object?>) return const [];
  final byId = <int, Map<String, Object?>>{};
  int? newest;
  for (final message in messages.whereType<Map<String, Object?>>()) {
    final id = message['id'];
    if (id is! int) continue;
    byId[id] = message;
    if (newest == null || id > newest) newest = id;
  }
  final current = json['current_message_id'];
  var message = current is int ? byId[current] : null;
  message ??= newest == null ? null : byId[newest];
  final paths = <String>[];
  final seen = <int>{};
  while (message != null) {
    final id = message['id'];
    if (id is! int || !seen.add(id)) break;
    for (final fragment in _list(message['fragments'])) {
      if (fragment['type'] != 'FILE') continue;
      for (final file in _list(fragment['files'])) {
        if (file['is_image'] != true) continue;
        final exportPath = file['export_path'];
        if (exportPath is String && exportPath.isNotEmpty) paths.add(exportPath);
      }
    }
    final parent = message['parent_id'];
    message = parent is int ? byId[parent] : null;
  }
  return paths.reversed.toList();
}

String? _imageMediaType(String name) {
  final at = name.lastIndexOf('.');
  return at < 0 ? null : _imageMediaTypes[name.substring(at).toLowerCase()];
}

String _imageName(String name) {
  final leaf = name.substring(name.lastIndexOf('/') + 1);
  return leaf.replaceFirst(_imageFileId, '');
}

T _open<T>(String path, T Function(Map<String, ArchiveFile> entries) read) {
  final input = InputFileStream(path);
  try {
    final Archive archive;
    try {
      archive = ZipDecoder().decodeStream(input);
    } on Object {
      throw const DeepSeekExportException();
    }
    final entries = {
      for (final entry in archive)
        if (entry.isFile) entry.name: entry,
    };
    if (_sessions(entries).isEmpty) throw const DeepSeekExportException();
    return read(entries);
  } finally {
    input.closeSync();
  }
}

Map<String, ArchiveFile> _sessions(Map<String, ArchiveFile> entries) => {
  for (final MapEntry(key: name, value: entry) in entries.entries)
    if (_sessionEntry.firstMatch(name) case final match?) match[1]!: entry,
};

Object? _json(ArchiveFile? entry) {
  if (entry == null || entry.size > deepSeekSessionMaxBytes) return null;
  try {
    return jsonDecode(utf8.decode(entry.content));
  } on FormatException {
    return null;
  } finally {
    entry.clear();
  }
}

Map<String, DateTime> _updatedAt(ArchiveFile? index) => {
  if (_json(index) case final List<Object?> rows)
    for (final row in rows.whereType<Map<String, Object?>>())
      if ((row['id'], _time(row['updated_at'])) case (final String id, final DateTime at)) id: at,
};

DateTime? _time(Object? value) => value is String ? DateTime.tryParse(value) : null;

DeepSeekSession? _read(String id, ArchiveFile entry) {
  final json = _json(entry);
  if (json is! Map<String, Object?> || json['messages'] is! List<Object?>) return null;
  final raw = <int, Map<String, Object?>>{
    for (final message in (json['messages']! as List<Object?>).whereType<Map<String, Object?>>())
      if (message['id'] case final int id) id: message,
  };
  final kept = <int, _Kept>{};
  for (final MapEntry(key: id, value: message) in raw.entries) {
    final isUser = message['role'] == 'USER';
    final text = <String>[];
    final reasoning = <String>[];
    var canned = false;
    for (final fragment in _list(message['fragments'])) {
      final content = fragment['content'];
      switch (fragment['type']) {
        case 'REQUEST' || 'RESPONSE' when content is String:
          text.add(content);
        case 'TEMPLATE_RESPONSE' when content is String:
          canned = true;
          text.add(content);
        case 'THINK' when content is String:
          reasoning.add(content);
        case 'FILE' when isUser:
          for (final file in _list(fragment['files'])) {
            if (file['file_name'] case final String name) text.add('〔$name〕');
          }
      }
    }
    final body = text.join('\n\n').trim();
    // A reply with nothing to read (it failed before a word) is not a message.
    if (body.isEmpty) continue;
    final status = message['status'] is String ? message['status']! as String : 'FINISHED';
    final thought = reasoning.join('\n\n').trim();
    kept[id] = (
      isUser: isUser,
      text: body,
      reasoning: thought.isEmpty ? null : thought,
      at: _time(message['inserted_at']),
      hidden: !isUser && (canned || status != 'FINISHED'),
      status: status,
    );
  }

  // The nearest kept message above [id]; a broken or looping chain is a root.
  int? keptAbove(int id) {
    var parent = raw[id]?['parent_id'];
    for (var steps = 0; parent is int && steps < raw.length; steps++) {
      if (kept.containsKey(parent)) return parent;
      parent = raw[parent]?['parent_id'];
    }
    return null;
  }

  final parents = {for (final id in kept.keys) id: keptAbove(id)};
  final depths = <int, int>{};
  for (final start in kept.keys) {
    final chain = <int>{};
    int? at = start;
    while (at != null && !depths.containsKey(at)) {
      // A chain that comes back to itself is cut there: its last link is a root.
      if (!chain.add(at)) {
        parents[chain.last] = null;
        at = null;
        break;
      }
      at = parents[at];
    }
    var depth = at == null ? 0 : depths[at]!;
    for (final link in chain.toList().reversed) {
      depths[link] = ++depth;
    }
  }

  final order = kept.keys.toList()
    ..sort((a, b) {
      final byDepth = depths[a]!.compareTo(depths[b]!);
      return byDepth != 0 ? byDepth : a.compareTo(b);
    });
  var current = json['current_message_id'];
  if (current is! int || !raw.containsKey(current)) {
    current = raw.keys.fold<int?>(null, (latest, id) => latest == null || id > latest ? id : latest);
  }
  if (current is int && !kept.containsKey(current)) current = keptAbove(current);
  final title = json['title'];
  return DeepSeekSession(
    id: id,
    title: title is String ? title.replaceAll(RegExp(r'\s+'), ' ').trim() : '',
    messages: [
      for (final id in order)
        DeepSeekMessage(
          id: id,
          parentId: parents[id],
          isUser: kept[id]!.isUser,
          text: kept[id]!.text,
          reasoning: kept[id]!.reasoning,
          at: kept[id]!.at,
          hidden: kept[id]!.hidden,
          status: kept[id]!.status,
        ),
    ],
    currentId: current is int ? current : (order.isEmpty ? null : order.last),
  );
}

List<Map<String, Object?>> _list(Object? value) =>
    value is List<Object?> ? value.whereType<Map<String, Object?>>().toList() : const [];

typedef _Kept = ({bool isUser, String text, String? reasoning, DateTime? at, bool hidden, String status});
