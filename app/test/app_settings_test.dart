import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/data/app_info.dart';
import 'package:herdr_mobile/data/repositories/app_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/memory_app_settings_store.dart';

class _BrokenStore implements AppSettingsStore {
  @override
  Future<OpenAgentsAs?> readOpenAgentsAs() async => throw StateError('disk gone');

  @override
  Future<void> writeOpenAgentsAs(OpenAgentsAs value) async {}

  @override
  Future<bool?> readSmoothText() async => throw StateError('disk gone');

  @override
  Future<void> writeSmoothText(bool value) async {}

  @override
  Future<BackgroundHold?> readBackgroundHold() async => throw StateError('disk gone');

  @override
  Future<void> writeBackgroundHold(BackgroundHold value) async {}
}

void main() {
  group('AppSettings', () {
    // The board density setting went (the board is rows with one decision
    // card); a phone that saved one must still start, with what else it saved.
    test('a board density saved by an older version is ignored', () async {
      SharedPreferences.resetStatic();
      SharedPreferences.setMockInitialValues({'app.density.v1': 'cards'});
      final settings = AppSettings(PrefsAppSettingsStore());
      await settings.load();
      expect(settings.backgroundHold, BackgroundHold.defaultHold);
    });

    test('smooth text is on until turned off, applies at once and is remembered', () async {
      final store = MemoryAppSettingsStore();
      final settings = AppSettings(store);
      expect(settings.smoothText, isTrue, reason: 'before load');
      await settings.load();
      expect(settings.smoothText, isTrue);
      var notified = 0;
      settings.addListener(() => notified++);
      await settings.setSmoothText(false);
      expect(settings.smoothText, isFalse);
      expect(notified, 1);
      expect(store.writes, ['smoothText false']);

      final reopened = AppSettings(store);
      await reopened.load();
      expect(reopened.smoothText, isFalse);
    });

    test('a store that cannot be read gives smooth text on', () async {
      final settings = AppSettings(_BrokenStore());
      await settings.load();
      expect(settings.smoothText, isTrue);
    });

    test('background hold is 5 minutes until chosen, then saved and applied at once', () async {
      final store = MemoryAppSettingsStore();
      final settings = AppSettings(store);
      await settings.load();
      expect(settings.backgroundHold, BackgroundHold.minutes5);
      var notified = 0;
      settings.addListener(() => notified++);
      await settings.setBackgroundHold(BackgroundHold.off);
      expect(settings.backgroundHold.duration, Duration.zero);
      expect(notified, 1);
      expect(store.writes, ['backgroundHold off']);

      final reopened = AppSettings(store);
      await reopened.load();
      expect(reopened.backgroundHold, BackgroundHold.off);
    });

    test('a store that cannot be read gives the default hold', () async {
      final settings = AppSettings(_BrokenStore());
      await settings.load();
      expect(settings.backgroundHold, BackgroundHold.defaultHold);
    });
  });

  group('PrefsAppSettingsStore', () {
    test('smooth text round-trips and a value of the wrong type is ignored', () async {
      SharedPreferences.setMockInitialValues({});
      final store = PrefsAppSettingsStore();
      expect(await store.readSmoothText(), isNull);
      await store.writeSmoothText(false);
      expect(await store.readSmoothText(), isFalse);
      SharedPreferences.setMockInitialValues({'app.smoothText.v1': 'yes'});
      expect(await PrefsAppSettingsStore().readSmoothText(), isNull);
    });

    test('background hold round-trips; an unknown or mistyped value is ignored', () async {
      SharedPreferences.setMockInitialValues({});
      final store = PrefsAppSettingsStore();
      expect(await store.readBackgroundHold(), isNull);
      for (final choice in BackgroundHold.values) {
        await store.writeBackgroundHold(choice);
        expect(await store.readBackgroundHold(), choice);
      }
      SharedPreferences.setMockInitialValues({'app.backgroundHold.v1': 'forever'});
      expect(await PrefsAppSettingsStore().readBackgroundHold(), isNull);
      SharedPreferences.setMockInitialValues({'app.backgroundHold.v1': 5});
      expect(await PrefsAppSettingsStore().readBackgroundHold(), isNull);
    });
  });

  test('the version shown in About is the one in pubspec.yaml', () {
    final line = File('pubspec.yaml').readAsLinesSync().firstWhere((l) => l.startsWith('version:'));
    final name = line.substring('version:'.length).trim().split('+').first;
    expect(appVersion, name, reason: 'bump lib/data/app_info.dart with pubspec.yaml');
  });
}
