import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/ui/features/agent_session/transcript_view.dart';

/// Where every row of the transcript is, frame after frame: what a person sees
/// move. Rows are told apart by their words (each row of a test thread says
/// something of its own); the offset is the row's top-left on screen.
class RowFrames {
  final frames = <Map<String, Offset>>[];

  /// Frames in which a row was sliding or fading in (`_Reveal`'s transitions:
  /// the entrance a fold's rows get, never wanted for a row that was simply
  /// there or arrived with a replay).
  var entering = 0;

  /// The rows on screen now, by their text, with their global position. A row
  /// cut by the top or bottom of the transcript counts: it is in sight.
  Map<String, Offset> now(WidgetTester tester) {
    final area = tester.getRect(find.byType(TranscriptView).first);
    final rows = <String, Offset>{};
    final texts = find.descendant(of: find.byType(TranscriptView), matching: find.byType(RichText));
    for (final element in texts.evaluate()) {
      final box = element.renderObject;
      if (box is! RenderBox || !box.hasSize || !box.attached) continue;
      final text = (element.widget as RichText).text.toPlainText().trim();
      if (text.isEmpty) continue;
      final at = box.localToGlobal(Offset.zero);
      if (at.dy + box.size.height <= area.top || at.dy >= area.bottom) continue;
      rows[text] = at;
    }
    return rows;
  }

  /// Takes the frame that is up and keeps it.
  Map<String, Offset> record(WidgetTester tester) {
    final rows = now(tester);
    frames.add(rows);
    final sliding = find.descendant(of: find.byType(TranscriptView), matching: find.byType(SlideTransition));
    if (sliding.evaluate().isNotEmpty) entering++;
    return rows;
  }

  /// Pumps [count] frames of [step] and records each.
  Future<void> pumpFrames(
    WidgetTester tester, {
    int count = 30,
    Duration step = const Duration(milliseconds: 16),
  }) async {
    for (var i = 0; i < count; i++) {
      await tester.pump(step);
      record(tester);
    }
  }

  /// Why the frames show something moving, or null when nothing did: a row in
  /// two frames in a row at two places, one that left and came back, or one
  /// that came in with an entrance. [except] are rows that really are new or
  /// gone (a message that arrived).
  String? problem({Set<String> except = const {}}) {
    if (entering > 0) return 'a row came in with an entrance animation in $entering frames';
    final seenGone = <String>{};
    for (var i = 1; i < frames.length; i++) {
      final before = frames[i - 1];
      final after = frames[i];
      for (final MapEntry(:key, :value) in before.entries) {
        if (except.contains(key)) continue;
        final next = after[key];
        if (next == null) {
          seenGone.add(key);
        } else if ((next - value).distance > 0.01) {
          return 'row "$key" moved from $value to $next between frames ${i - 1} and $i';
        }
      }
      for (final key in after.keys) {
        if (!except.contains(key) && seenGone.contains(key)) {
          return 'row "$key" went away and came back by frame $i';
        }
      }
    }
    return null;
  }
}
