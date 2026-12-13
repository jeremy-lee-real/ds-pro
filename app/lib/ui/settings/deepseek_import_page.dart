// 导入 DeepSeek 对话: the signed-in account's export, or a ZIP from
// chat.deepseek.com. Two destinations: the Host's own conversations in the
// default workspace, and the Tavern's role-play chats.
//
// The Host does the account import itself (export, download, write), so a
// download that finished is reused on the next try and every imported
// conversation is stored as a complete Session right away.

import 'dart:async';
import 'dart:io';

import 'package:dsh_client/dsh_client.dart'
    show
        DeepSeekImportDone,
        DeepSeekImportDownload,
        DeepSeekImportEvent,
        DeepSeekImportExport,
        DeepSeekImportFailed,
        DeepSeekImportInterrupted,
        DeepSeekImportProgress;
import 'package:dsh_client/dsh_client.dart' show Workspace;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../runtime/local_paths.dart';
import '../../state/account_state.dart';
import '../../state/deepseek_chat_import.dart';
import '../../state/sessions_state.dart';
import '../../state/workspaces_state.dart';
import '../account/account_page.dart';
import '../common/brief_notice.dart';
import '../shell/page_frame.dart';
import '../tavern/tavern_backup.dart' show tavernBackupPickerProvider;
import '../tavern/tavern_deepseek_import.dart' show takeInDeepSeekExport;
import '../settings/settings_widgets.dart';
import '../theme/app_icons.dart';

/// 导入 DeepSeek 对话: one page, one export, two destinations.
class DeepSeekImportPage extends ConsumerStatefulWidget {
  const DeepSeekImportPage({super.key});

  @override
  ConsumerState<DeepSeekImportPage> createState() => _DeepSeekImportPageState();
}

class _DeepSeekImportPageState extends ConsumerState<DeepSeekImportPage> {
  bool _busy = false;

  /// Account route phases: `exporting`, `download`, `writing`.
  String _stage = 'exporting';
  int _received = 0;
  int? _total;

  /// Imported conversations written so far, of how many the Host found.
  int _written = 0;
  int? _writing;

  String? _message;
  bool _failed = false;

  StreamSubscription<DeepSeekImportEvent>? _import;

  /// A workspace picked before; null follows the current/default one.
  String? _workspaceId;

  @override
  void dispose() {
    unawaited(_import?.cancel());
    super.dispose();
  }

  Workspace? _target(WorkspacesState state) =>
      state.byId(_workspaceId) ?? state.byId(ref.read(selectedWorkspaceIdProvider)) ?? state.workspaces.firstOrNull;

  /// The default workspace, created on first use: no picker in the way.
  Future<Workspace?> _ensureWorkspace() async {
    final existing = _target(ref.read(workspacesProvider));
    if (existing != null) return existing;
    try {
      final created = await ref.read(workspacesProvider.notifier).add(LocalPaths.workspace);
      if (mounted) setState(() => _workspaceId = created.workspaceId);
      return created;
    } on Object {
      if (mounted) {
        setState(() {
          _failed = true;
          _message = context.l10n.importDeepSeekLocalCreateWorkspaceFailed;
        });
      }
      return null;
    }
  }

  void _reset(String stage) {
    setState(() {
      _busy = true;
      _stage = stage;
      _received = 0;
      _total = null;
      _written = 0;
      _writing = null;
      _message = null;
      _failed = false;
    });
  }

  Future<void> _fromAccount() async {
    if (_busy) return;
    final workspace = await _ensureWorkspace();
    if (workspace == null || !mounted) return;
    _reset('exporting');
    _start(ref.read(deepSeekChatImportProvider).fromAccount(workspaceId: workspace.workspaceId));
  }

  Future<void> _pickZip() async {
    if (_busy) return;
    final path = await ref.read(tavernBackupPickerProvider)();
    if (path == null || !mounted) return;
    final workspace = await _ensureWorkspace();
    if (workspace == null || !mounted) return;
    final file = File(path);
    final limits = await ref.read(deepSeekChatImportProvider).limits();
    if (!mounted) return;
    if (limits == null) {
      setState(() {
        _failed = true;
        _message = context.l10n.importDeepSeekLocalEngineOffline;
      });
      return;
    }
    final length = await file.length();
    if (!mounted) return;
    if (length > limits.maxUploadBytes) {
      setState(() {
        _failed = true;
        _message = context.l10n.importDeepSeekLocalTooLarge;
      });
      return;
    }
    _reset('writing');
    _start(ref.read(deepSeekChatImportProvider).fromArchive(workspaceId: workspace.workspaceId, file: file));
  }

  void _start(Stream<DeepSeekImportEvent> events) {
    var settled = false;
    Future<void> settle() async {
      if (settled) return;
      settled = true;
      await _import?.cancel();
      _import = null;
      if (mounted) setState(() => _busy = false);
    }

    _import = events.listen(
      (event) {
        if (!mounted) return;
        switch (event) {
          case DeepSeekImportExport():
            setState(() => _stage = 'exporting');
          case DeepSeekImportDownload(:final received, :final total):
            setState(() {
              _stage = 'download';
              _received = received;
              _total = total;
            });
          case DeepSeekImportProgress(:final done, :final total):
            setState(() {
              _stage = 'writing';
              _written = done;
              _writing = total;
            });
          case DeepSeekImportDone():
            unawaited(_finished(event));
          case DeepSeekImportFailed(:final message):
            setState(() {
              _busy = false;
              _failed = true;
              _message = message.isEmpty ? context.l10n.importDeepSeekFailed : message;
            });
            unawaited(settle());
        }
      },
      onError: (Object error) {
        if (!mounted) return;
        setState(() {
          _failed = true;
          _message = error is DeepSeekImportInterrupted
              ? context.l10n.importDeepSeekLocalInterrupted
              : context.l10n.importDeepSeekFailed;
        });
        unawaited(settle());
      },
      onDone: () => unawaited(settle()),
      cancelOnError: true,
    );
  }

  Future<void> _finished(DeepSeekImportDone done) async {
    await ref.read(workspacePrefsProvider.notifier).select(done.workspaceId);
    unawaited(ref.read(sessionsProvider.notifier).refresh());
    if (!mounted) return;
    setState(() => _busy = false);
    final failed = done.skipped.length + done.omittedByLimit;
    ScaffoldMessenger.maybeOf(context)?.showBriefNotice(
      context.l10n.importDeepSeekLocalDone(done.conversationCount, failed),
    );
    final first = done.sessionIds.firstOrNull;
    if (first != null) {
      ref.read(currentSessionProvider.notifier).select(first);
      Navigator.of(context, rootNavigator: true).popUntil((route) => route.isFirst);
    }
  }

  Future<void> _signIn() async {
    await Navigator.of(context).push<void>(MaterialPageRoute<void>(builder: (_) => const AccountPage()));
    if (mounted) setState(() {});
  }

  /// Tavern chats still come from a picked ZIP: they are imported by the app's
  /// own Tavern importer, not by the Host.
  Future<void> _tavernFromZip() async {
    final path = await ref.read(tavernBackupPickerProvider)();
    if (path == null || !mounted) return;
    await takeInDeepSeekExport(context, ref, path: path);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final account = ref.watch(accountProvider);
    final signedIn = account.signedIn;
    final workspaces = ref.watch(workspacesProvider);
    final target = _target(workspaces);
    return AppPage.list(
      title: l10n.importDeepSeekTitle,
      subtitle: Text(l10n.importDeepSeekPageSubtitle),
      children: [
        SettingsSection(
          title: l10n.importDeepSeekLocalSection,
          footer: Text(l10n.importDeepSeekLocalSectionFooter),
          children: [
            if (workspaces.status == WorkspacesStatus.loading)
              SettingsTile(
                icon: AppIcons.workspace,
                tinted: false,
                title: l10n.importDeepSeekLocalWorkspace,
                subtitle: l10n.importDeepSeekLocalWorkspaceLoading,
              )
            else
              SettingsTile(
                icon: AppIcons.workspace,
                tinted: false,
                title: l10n.importDeepSeekLocalWorkspace,
                subtitle: l10n.importDeepSeekLocalWorkspaceHint,
                value: Text(
                  target == null
                      ? l10n.importDeepSeekLocalNoWorkspace
                      : (target.title.isEmpty ? target.path : target.title),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            // 官方账号导入: signed in, the Host exports and imports; signed out,
            // it is the way to sign in first.
            SettingsTile(
              icon: AppIcons.account,
              tinted: false,
              title: signedIn ? l10n.importDeepSeekAccountSection : l10n.importDeepSeekSignIn,
              subtitle: signedIn ? l10n.importDeepSeekLocalAccountHint : l10n.importDeepSeekSignInHint,
              onTap: _busy ? null : (signedIn ? () => unawaited(_fromAccount()) : _signIn),
            ),
            SettingsTile(
              icon: AppIcons.files,
              tinted: false,
              title: l10n.importDeepSeekFileSection,
              subtitle: l10n.importDeepSeekLocalFileHint,
              onTap: _busy ? null : () => unawaited(_pickZip()),
            ),
          ],
        ),
        SettingsSection(
          title: l10n.importDeepSeekLocalTavernSection,
          footer: Text(l10n.importDeepSeekLocalTavernFooter),
          children: [
            SettingsTile(
              icon: AppIcons.files,
              tinted: false,
              title: l10n.importDeepSeekFileSection,
              subtitle: l10n.importDeepSeekFileHint,
              onTap: _busy ? null : () => unawaited(_tavernFromZip()),
            ),
          ],
        ),
        if (_busy) _Progress(stage: _stage, received: _received, total: _total, written: _written, writing: _writing),
        if (_message case final message?)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 4, 24, 0),
            child: Text(
              message,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: _failed ? Theme.of(context).colorScheme.error : null,
              ),
            ),
          ),
      ],
    );
  }
}

class _Progress extends StatelessWidget {
  const _Progress({
    required this.stage,
    required this.received,
    required this.total,
    required this.written,
    required this.writing,
  });

  final String stage;
  final int received;
  final int? total;
  final int written;
  final int? writing;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (label, value) = switch (stage) {
      'download' => (
        l10n.importDeepSeekDownloading(_bytes(received), total == null ? '' : ' / ${_bytes(total!)}'),
        total == null ? null : (received / total!).clamp(0, 1).toDouble(),
      ),
      'writing' => (
        l10n.importDeepSeekLocalTaking(written, writing ?? 0),
        (writing ?? 0) <= 0 ? null : (written / writing!).clamp(0, 1).toDouble(),
      ),
      _ => (l10n.importDeepSeekExporting, null),
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 4, 24, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (value case final value?) LinearProgressIndicator(value: value) else const LinearProgressIndicator(),
          const SizedBox(height: 8),
          Text(label, style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
    );
  }

  static String _bytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}