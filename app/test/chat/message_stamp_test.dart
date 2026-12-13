// 轻点消息看时间:the line under a message opens on a tap and folds on the next.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dsh_app/ui/chat/widgets/message_selection.dart';
import 'package:dsh_app/ui/chat/widgets/message_stamp.dart';

import 'support/harness.dart';

void main() {
  testWidgets('a tap on message text fires onTap once, a second tap fires again', (tester) async {
    usePhoneView(tester);
    var taps = 0;
    await tester.pumpWidget(
      testApp(
        Scaffold(
          body: MessageSelection(text: 'hello', onTap: () => taps++, child: const Text('hello')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('hello'));
    await tester.pumpAndSettle();
    expect(taps, 1);
    // Past the double-tap window: this is a second single tap, not a word select.
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('hello'));
    await tester.pumpAndSettle();
    expect(taps, 2);
  });

  testWidgets('the stamp line shows the label while open and hides it again', (tester) async {
    usePhoneView(tester);
    final open = ValueNotifier<String?>(null);
    addTearDown(open.dispose);
    await tester.pumpWidget(
      testApp(
        Scaffold(
          body: MessageStampLine(id: 'u1', open: open, label: () => '今天 09:00'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('今天 09:00'), findsNothing);
    open.value = 'u1';
    await tester.pumpAndSettle();
    expect(find.text('今天 09:00'), findsOneWidget);
    open.value = null;
    await tester.pumpAndSettle();
    expect(find.text('今天 09:00'), findsNothing);
  });
}