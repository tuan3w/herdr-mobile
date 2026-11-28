// Renders the first frame of an open from the Agents board to PNGs for review:
// what the person sees the first moment the chat is up, with the board's chat
// preload ("after") and without it ("before": a cold link). Light and dark at
// 412x892, and 320x640 at text scale 1.6 for the observed chat. Off by default:
//
//   PRELOAD_SHOTS=1 flutter test test/ui/board_preload_shots_test.dart
//
// Output: $PRELOAD_SHOTS_DIR (default /dev/shm/preload/shots)/<case>-<before|after>-<light|dark>.png
@TestOn('vm')
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/shot.dart';
import 'board_preload_rig.dart';

void main() {
  final on = Platform.environment['PRELOAD_SHOTS'] == '1';
  final out = Platform.environment['PRELOAD_SHOTS_DIR'] ?? '/dev/shm/preload/shots';

  setUpAll(() async {
    await loadAppFonts();
    Directory(out).createSync(recursive: true);
  });

  Future<void> grab(WidgetTester tester, GlobalKey key, String name) async {
    final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final ui.Image image = await boundary.toImage(pixelRatio: 1.5);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('$out/$name.png').writeAsBytes(data!.buffer.asUint8List());
    });
  }

  for (final brightness in Brightness.values) {
    final mode = brightness.name;
    for (final preload in [false, true]) {
      final when = preload ? 'after' : 'before';

      for (final (kind, small) in [
        ('observed', false),
        ('session', false),
        if (brightness == Brightness.light) ('observed-small', true),
      ]) {
        testWidgets('$kind $when $mode', (tester) async {
          final key = GlobalKey();
          final rig = await pumpPreloadBoard(
            tester,
            preload: preload,
            holdTails: kind.startsWith('observed'),
            slowAttach: kind == 'session',
            paneStatus: 'idle',
            size: small ? const Size(320, 640) : phone,
            pixelRatio: small ? 1.6 : phoneDpr,
            textScale: small ? 1.6 : 1,
            brightness: brightness,
            boundary: key,
          );
          if (preload) {
            // The hosts answered while the board was in front.
            if (kind == 'session') {
              rig.openAttachGates();
            } else {
              await rig.deliverTails(tester);
            }
          }
          await tester.pump(const Duration(milliseconds: 100));
          await tester.tap(rig.row(kind == 'session' ? PreloadRig.sessionTitle('a', 1) : PreloadRig.paneTitle('a', 1)));
          await firstFrameOfRoute(tester);
          await grab(tester, key, '$kind-$when-$mode');
          if (!preload && kind == 'session') rig.openAttachGates();
          await rig.finish(tester);
        }, skip: !on);
      }
    }
  }
}
