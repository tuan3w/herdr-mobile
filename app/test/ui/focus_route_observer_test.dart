import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/ui/core/kit.dart';

// Seen on a phone: back from the subagents, the mode sheet and the like, the
// keyboard came up over the screen the person returned to read.
void main() {
  Future<FocusNode> pumpHome(WidgetTester tester, {required Widget Function(BuildContext) covering}) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [FocusRouteObserver()],
        home: Builder(
          builder: (context) => Scaffold(
            body: Column(
              children: [
                TextField(focusNode: focus),
                TextButton(
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (ctx) => covering(ctx))),
                  child: const Text('Open'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byType(TextField));
    await tester.pump();
    expect(focus.hasFocus, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);
    return focus;
  }

  testWidgets('Back from a page does not give the field its keyboard again', (tester) async {
    final focus = await pumpHome(
      tester,
      covering: (ctx) => Scaffold(
        body: TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Back')),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Back'));
    await tester.pumpAndSettle();

    expect(find.text('Open'), findsOneWidget);
    expect(focus.hasFocus, isFalse);
    expect(tester.testTextInput.isVisible, isFalse);
  });

  testWidgets('a page with its own field still gets the keyboard it asks for', (tester) async {
    await pumpHome(tester, covering: (_) => const Scaffold(body: TextField(autofocus: true)));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(tester.testTextInput.isVisible, isTrue);
  });
}
