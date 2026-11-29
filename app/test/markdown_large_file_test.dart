import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/ui/core/kit.dart';
import 'package:herdr_mobile/ui/features/files/markdown_view.dart';
import 'package:herdr_mobile/ui/features/files/text_document.dart';

void main() {
  // A file this long is parsed in another isolate. The first version sent a
  // closure that held the State, the send failed, nothing handled the error and
  // `Rendered` stayed on its spinner forever (a 99 KB CHANGELOG.md on a phone).
  testWidgets('a long Markdown file leaves the spinner and shows its text', (tester) async {
    final text = StringBuffer('# Long file\n\n');
    for (var i = 0; text.length < 120000; i++) {
      text.write('## Section $i\n\nSome words for section $i, and a list:\n\n- one\n- two\n\n');
    }
    final doc = TextDocument()..append(Uint8List.fromList(text.toString().codeUnits), last: true);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SizedBox(height: 800, child: MarkdownView(document: doc)),
        ),
      ),
    );
    expect(find.byType(BusySpinner), findsOneWidget, reason: 'it starts parsing off the UI isolate');
    // Poll for the condition (a real isolate needs real time, which the test's fake clock hides).
    for (var i = 0; i < 100 && find.byType(BusySpinner).evaluate().isNotEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    expect(find.byType(BusySpinner), findsNothing, reason: 'the parse finished');
    expect(find.text('Long file', findRichText: true), findsOneWidget);
  });
}
