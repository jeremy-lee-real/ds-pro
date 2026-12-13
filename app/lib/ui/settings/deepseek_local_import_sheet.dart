// 「导入到本机对话」: the conversations in a DeepSeek export, the newest
// first; ticked ones are converted by the Host's bridge into ordinary Sessions
// in the chosen workspace. An already imported row opens instead.

import 'dart:async';

import 'package:dsh_tavern/dsh_tavern.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/deepseek_local_import.dart';
import '../common/app_dialog.dart';
import '../common/app_sheet.dart';
import '../common/sheet_title_bar.dart';
import '../features/feature_kit.dart';
import '../settings/settings_widgets.dart';
import '../theme/app_icons.dart';

/// What the sheet leaves behind: a conversation to open, and how the import went.
class DeepSeekLocalImportOutcome {
  const DeepSeekLocalImportOutcome({this.openSessionId, this.imported = 0, this.failed = 0, this.droppedImages = 0});

  final String? openSessionId;
  final int imported;
  final int failed;

  /// Images referenced by the imported conversations that could not be taken
  /// in (missing bytes in the export, or above the size limits).
  final int droppedImages;
}

/// Lists the conversations in the export at [path] and takes the ticked ones
/// into [workspaceId]. Returns the first imported (or opened) conversation.
Future<DeepSeekLocalImportOutcome?> takeInDeepSeekLocal(
  BuildContext context, {
  required String path,
  required String workspaceId,
}) => showAppSheet<DeepSeekLocalImportOutcome>(
  context,
  heightFactor: 0.85,
  builder: (_) => _LocalImportSheet(path: path, workspaceId: workspaceId),
);

class _LocalImportSheet extends ConsumerStatefulWidget {
  const _LocalImportSheet({required this.path, required this.workspaceId});

  final String path;
  final String workspaceId;

  @override
  ConsumerState<_LocalImportSheet> createState() => _LocalImportSheetState();
}

class _LocalImportSheetState extends ConsumerState<_LocalImportSheet> {
  static const _page = 30;

  List<DeepSeekSessionSummary>? _sessions;
  Map<String, DeepSeekLocalImportEntry> _imported = const {};
  final _picked = <String>{};
  var _shown = _page;
  var _unreadable = false;
  var _busy = false;
  var _done = 0;
  var _total = 0;
  var _failed = 0;
  String? _message;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final sessions = await listDeepSeekExportAsync(widget.path);
      if (!mounted) return;
      if (sessions.isEmpty) {
        setState(() => _unreadable = true);
        return;
      }
      // The list is readable even when the Host cannot answer yet; the import
      // itself will report that per conversation.
      Map<String, DeepSeekLocalImportEntry> imported = const {};
      try {
        imported = await ref.read(deepSeekLocalImportProvider).imported(sessions.map((s) => s.id));
      } on Object {
        // Leave every row unmarked.
      }
      if (!mounted) return;
      setState(() {
        _sessions = sessions;
        _imported = imported;
        // The newest one is almost always the one they came for.
        _picked.add(sessions.first.id);
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _unreadable = true;
        _message = error is DeepSeekLocalImportException ? error.message : context.l10n.importDeepSeekLocalNoConversations;
      });
    }
  }

  void _toggle(DeepSeekSessionSummary session) {
    if (_busy) return;
    setState(() => _picked.contains(session.id) ? _picked.remove(session.id) : _picked.add(session.id));
  }

  Future<void> _take() async {
    final sessions = _sessions;
    if (sessions == null || _picked.isEmpty || _busy) return;
    final chosen = [
      for (final session in sessions)
        if (_picked.contains(session.id)) session,
    ];
    if (chosen.any((session) => _imported.containsKey(session.id))) {
      final again = await showAppDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text(context.l10n.importDeepSeekLocalDuplicate),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialog, false), child: Text(context.l10n.commonCancel)),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(context.l10n.importDeepSeekLocalDuplicateAction),
            ),
          ],
        ),
      );
      if (again != true || !mounted) return;
    }
    setState(() {
      _busy = true;
      _done = 0;
      _total = chosen.length;
      _failed = 0;
      _message = null;
    });
    var imported = 0;
    var dropped = 0;
    String? first;
    String? lastError;
    for (final session in chosen) {
      try {
        final bundle = await readDeepSeekSessionBundleAsync(widget.path, session.id);
        if (bundle == null) throw const DeepSeekLocalImportException('unreadable', 'The conversation could not be read');
        final entry = await ref.read(deepSeekLocalImportProvider).importBundle(
          workspaceId: widget.workspaceId,
          bundle: bundle,
        );
        imported++;
        dropped += entry.imagesDropped;
        first ??= entry.sessionId;
      } on DeepSeekLocalImportException catch (error) {
        lastError = error.message;
        // One bad conversation does not stop the rest; what was written stays.
      } on Object {
        // One bad conversation does not stop the rest; what was written stays.
      }
      if (!mounted) return;
      setState(() {
        _done++;
        _failed = _done - imported;
      });
    }
    if (!mounted) return;
    if (imported == 0 || first == null) {
      setState(() {
        _busy = false;
        _message = lastError ?? context.l10n.importDeepSeekLocalAllFailed;
      });
      return;
    }
    Navigator.of(context).pop(DeepSeekLocalImportOutcome(
      openSessionId: first,
      imported: imported,
      failed: _failed,
      droppedImages: dropped,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final sessions = _sessions;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SheetTitleBar(l10n.importDeepSeekLocalSheetTitle),
        if (_unreadable)
          Expanded(
            child: EmptyView(
              key: const ValueKey('deepseek-local-unreadable'),
              icon: AppIcons.error,
              title: l10n.importDeepSeekLocalNoConversations,
              message: _message,
            ),
          )
        else if (sessions == null)
          const Expanded(child: Center(child: QuietSpinner()))
        else ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(SheetTitleBar.inset, 0, SheetTitleBar.inset, 8),
            child: Text(
              l10n.importDeepSeekLocalFound(sessions.length),
              style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
          Expanded(
            child: ListView(
              padding: EdgeInsets.zero,
              children: [
                SheetGroup(
                  children: [
                    for (final session in sessions.take(_shown)) _row(session),
                    if (sessions.length > _shown)
                      SettingsTile(
                        key: const ValueKey('deepseek-local-more'),
                        tinted: false,
                        chevron: false,
                        title: l10n.tavernDeepSeekMore(sessions.length - _shown),
                        onTap: () => setState(() => _shown += _page),
                      ),
                  ],
                ),
              ],
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(SheetTitleBar.inset, 8, SheetTitleBar.inset, 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_busy) ...[
                    LinearProgressIndicator(value: _total == 0 ? null : _done / _total),
                    const SizedBox(height: 8),
                    Text(
                      l10n.importDeepSeekLocalTaking(_done, _total),
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 8),
                  ],
                  if (_message case final message?) ...[
                    Text(
                      message,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
                    ),
                    const SizedBox(height: 8),
                  ],
                  FilledButton(
                    key: const ValueKey('deepseek-local-take'),
                    onPressed: _busy || _picked.isEmpty ? null : () => unawaited(_take()),
                    child: Text(
                      _busy
                          ? l10n.importDeepSeekLocalTaking(_done, _total)
                          : l10n.importDeepSeekLocalTake(_picked.length),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _row(DeepSeekSessionSummary session) {
    final l10n = context.l10n;
    final imported = _imported[session.id];
    final picked = _picked.contains(session.id);
    final subtitle = imported != null
        ? l10n.importDeepSeekLocalImported
        : [
            l10n.tavernDeepSeekMessages(session.messageCount),
            if (session.updatedAt case final at?) MaterialLocalizations.of(context).formatShortDate(at.toLocal()),
          ].join(' · ');
    return SettingsTile(
      key: ValueKey('deepseek-local-${session.id}'),
      tinted: false,
      chevron: false,
      title: session.title.isEmpty ? l10n.tavernDeepSeekUntitled : session.title,
      subtitle: subtitle,
      trailing: Checkbox(
        value: picked,
        visualDensity: VisualDensity.compact,
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        onChanged: _busy ? null : (_) => _toggle(session),
      ),
      onTap: _busy
          ? null
          // One that is here already just opens; tick it to import another copy.
          : imported != null
          ? () => Navigator.of(context).pop(DeepSeekLocalImportOutcome(openSessionId: imported.sessionId))
          : () => _toggle(session),
    );
  }
}