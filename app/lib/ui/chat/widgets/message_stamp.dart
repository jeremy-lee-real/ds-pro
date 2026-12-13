// A message's moment: its time, shown when the message is tapped.

import 'package:flutter/material.dart';

import '../../common/expand_reveal.dart';
import '../../theme/theme.dart';

/// One quiet line under a message, for when it was sent (or answered, and by
/// which model). Hidden while reading; the message's tap opens it, the next
/// tap or a tap on another message folds it. [open] holds the one message
/// whose line shows.
class MessageStampLine extends StatelessWidget {
  const MessageStampLine({super.key, required this.id, required this.open, required this.label, this.end = false});

  final String id;
  final ValueNotifier<String?> open;

  /// Read when the line opens: 「今天」 is still today then, however long the
  /// message has been on screen.
  final String Function() label;

  /// Under a sent bubble: the line ends 8 in from its straight edge, like the
  /// sending line it replaces.
  final bool end;

  @override
  Widget build(BuildContext context) {
    final style = AppType.tabular(
      Theme.of(context).textTheme.labelSmall!.copyWith(color: DshColors.of(context).textTertiary),
    );
    return ValueListenableBuilder<String?>(
      valueListenable: open,
      builder: (context, shown, _) => ExpandReveal(
        open: shown == id,
        duration: AppMotion.standard,
        curve: AppMotion.std,
        child: Padding(
          padding: EdgeInsetsDirectional.only(top: 4, end: end ? 8 : 0),
          child: Text(label(), style: style, textAlign: end ? TextAlign.end : TextAlign.start),
        ),
      ),
    );
  }
}