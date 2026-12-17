import 'dart:math' as math;
import 'dart:ui' show Color;

import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/ui/core/kit.dart';
import 'package:herdr_mobile/ui/render/terminal/ansi.dart';
import 'package:herdr_mobile/ui/render/terminal/terminal_cells.dart';
import 'package:herdr_mobile/ui/render/terminal/terminal_contrast.dart';

double contrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

void main() {
  final dark = TerminalPalette.dark;

  group('each palette', () {
    // The palette holds the TRUE ANSI colours (black is a nord-ish slate, so a
    // TUI's black block looks like one); what promises legibility is the
    // render: text in any of them is lifted against its own background by the
    // contrast guard (`terminal_contrast.dart`). The dark palette once held
    // black at 1.96:1 under a comment that promised 4.5 because only the light
    // palette was ever measured, and then at 3.26 to keep a status line right.
    for (final (name, palette) in [('dark', dark)]) {
      test('$name: every ANSI colour, as text, reads on its page once drawn', () {
        for (var i = 0; i < 16; i++) {
          final drawn = palette.recolor([AnsiRun('x', fg: TerminalColors.ansi[i])]).single;
          expect(
            contrast(runForeground(drawn, palette), palette.background),
            greaterThanOrEqualTo(4.5),
            reason: 'colour $i',
          );
        }
        expect(contrast(palette.foreground, palette.background), greaterThanOrEqualTo(7));
        expect(contrast(palette.dim, palette.background), greaterThanOrEqualTo(4.5));
        expect(contrast(palette.link, palette.background), greaterThanOrEqualTo(4.5));
      });

      test('$name: every ANSI colour on every ANSI background, as text, reads once drawn', () {
        for (var fg = 0; fg < 16; fg++) {
          for (var bg = 0; bg < 16; bg++) {
            final drawn = palette.recolor([
              AnsiRun('x', fg: TerminalColors.ansi[fg], bg: TerminalColors.ansi[bg]),
            ]).single;
            expect(
              contrast(runForeground(drawn, palette), drawn.bg!),
              greaterThanOrEqualTo(4.5),
              reason: 'fg $fg on bg $bg',
            );
          }
        }
      });
    }

    test('dark: the palette keeps the true colours, so a black block is black', () {
      expect(dark.ansi, TerminalColors.ansi);
      expect(dark.ansi[0], const Color(0xFF434C5E));
      // The block is a shape against the page: it must be seen, as a block.
      expect(contrast(dark.ansi[0], dark.background), greaterThanOrEqualTo(1.8));
      // And it stays apart from bright black (the dim text TUIs draw), below it.
      expect(contrast(dark.ansi[8], dark.ansi[0]), greaterThanOrEqualTo(1.3), reason: 'bright black vs black');
      expect(dark.ansi[7].computeLuminance(), greaterThan(dark.ansi[8].computeLuminance()));
    });

    test('dark: text on a black background reads by the guard, not by tuning the palette', () {
      // The common status line: default text, and the white colour, on black.
      for (final run in [
        const AnsiRun('x', bg: Color(0xFF3B4252)),
        AnsiRun('x', fg: TerminalColors.ansi[7], bg: dark.ansi[0]),
      ]) {
        final drawn = dark.recolor([run]).single;
        expect(contrast(runForeground(drawn, dark), dark.ansi[0]), greaterThanOrEqualTo(4.5));
      }
      // Black text on the page needed a lift, and got one.
      final black = dark.recolor([AnsiRun('x', fg: dark.ansi[0])]).single;
      expect(black.fg, isNot(dark.ansi[0]));
    });
  });

  group('recolor', () {
    test('a run with nothing to lift is returned as it is, whatever the palette', () {
      const run = AnsiRun('x', fg: Color(0xFFE06C75));
      final runs = [run];
      expect(identical(dark.recolor(runs), runs), isTrue);
    });

    test('a plain run stays plain (the palette draws the defaults)', () {
      final runs = [const AnsiRun('x')];
      expect(identical(dark.recolor(runs), runs), isTrue);
    });

    test('attributes and text survive', () {
      final out = dark.recolor([
        AnsiRun('héllo', fg: TerminalColors.ansi[2], bold: true, italic: true, underline: true, strike: true),
      ]).single;
      expect(out.text, 'héllo');
      expect([out.bold, out.italic, out.underline, out.strike], everyElement(isTrue));
      expect(out.fg, dark.ansi[2]);
    });

    test('dim text is judged as drawn (blended), and a lifted dim colour is final', () {
      // Dim green on the page: the blend towards the page is paler than the green.
      final out = dark.recolor([AnsiRun('x', fg: TerminalColors.ansi[2], dim: true)]).single;
      expect(contrast(runForeground(out, dark), dark.background), greaterThanOrEqualTo(4.5));
    });
  });
}
