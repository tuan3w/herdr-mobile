// Records the walkthrough clip of the release being prepared: the real widgets
// going through the release's change list, as frames plus touches.json for
// make_clip.sh (skill herdr-changelog). Rewrite the script below each release;
// git keeps the old ones. Off by default; it writes files:
//
//   RELEASE_CLIP=1 flutter test test/ui/release_clip_test.dart
//
// Output: $RELEASE_CLIP_DIR (default /tmp/release_clip)/frames/*.png and
// touches.json.
//
// 0.1.85, on the invented demo fleet (screenshot_test/demo_fleet.dart), dark
// theme, 412x892:
//   1. Add machine › Scan QR code: the code is read, the machine is shown for
//      confirmation, and Pair adds it.
// What a test cannot draw: the camera's picture (a platform view) and the SSH
// pairing itself. The scanner is a dark square that "reads" the code after a
// moment, and the pairing answers at once; both are the screen's own seams
// (`pairScannerOverride`, `pairRunnerOverride`).
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/data/services/pairing.dart';
import 'package:herdr_mobile/ui/features/machines/pair_screen.dart';
import 'package:herdr_mobile/ui/shell/home_shell.dart';

import '../../screenshot_test/demo_fleet.dart';
import '../support/clip_recorder.dart';
import '../support/shot.dart';

final _seed = base64Url.encode(List.filled(32, 9)).replaceAll('=', '');
final _fingerprint = base64.encode(List.generate(32, (i) => (i * 37 + 11) & 0xff)).replaceAll('=', '');
final _code =
    'herdr-pair:1:build box|maya|22|192.168.1.20|$_fingerprint|0011223344556677|$_seed|'
    '${DateTime.utc(2099).millisecondsSinceEpoch ~/ 1000}';

void main() {
  if (Platform.environment['RELEASE_CLIP'] == null) {
    test('release clip is off (set RELEASE_CLIP=1)', () {}, skip: 'set RELEASE_CLIP=1 to record frames');
    return;
  }
  final dir = Platform.environment['RELEASE_CLIP_DIR'] ?? '/tmp/release_clip';
  late final ClipRecorder rec;
  setUpAll(() async {
    await loadAppFonts();
    Directory(dir).createSync(recursive: true);
    rec = ClipRecorder(dir);
  });
  tearDownAll(() => rec.finish());

  testWidgets('0.1.85 walkthrough: add a machine by scanning', (tester) async {
    final h = await DemoFleet.create(timed: true);
    // The camera: a dark square that reads the code after a moment, as a phone
    // does once the QR is in view.
    pairScannerOverride = (context, onCode) {
      Timer(const Duration(milliseconds: 1600), () => onCode(_code));
      return const ColoredBox(color: Color(0xFF1B1B1B));
    };
    pairRunnerOverride = (code) async {
      await Future<void>.delayed(const Duration(milliseconds: 900));
      return const PairedMachine(
        name: 'build box',
        host: '192.168.1.20',
        port: 22,
        username: 'maya',
        fingerprint: 'SHA256:pinned',
        privateKeyPem: 'PEM',
      );
    };
    addTearDown(() {
      pairScannerOverride = null;
      pairRunnerOverride = null;
    });
    await shoot(
      tester,
      const HomeShell(),
      '$dir/last-1.png',
      brightness: Brightness.dark,
      wrap: (app) => demoProviders(h)(rec.wrap(app)),
      pump: (t) async {
        await h.ageStatuses(t);
        for (var i = 0; i < 40; i++) {
          await t.pump(const Duration(milliseconds: 100));
        }
        await rec.hold(t, const Duration(milliseconds: 800));

        rec.chapter(1, 1, 'Add a machine by scanning a QR', top: true);
        await rec.tap(t, find.textContaining(' machines').first, 'Open Machines');
        await rec.hold(t, const Duration(milliseconds: 600));
        await rec.tap(t, find.byTooltip('Add machine'), 'Add machine');
        await rec.hold(t, const Duration(milliseconds: 600));
        await rec.tap(t, find.text('Scan QR code'), 'Scan QR code');
        await rec.hold(t, const Duration(milliseconds: 2400));
        await rec.hold(t, const Duration(milliseconds: 1200));
        await rec.tap(t, find.text('Pair'), 'Pair');
        await rec.hold(t, const Duration(milliseconds: 2200));
      },
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
    h.dispose();
  });
}
