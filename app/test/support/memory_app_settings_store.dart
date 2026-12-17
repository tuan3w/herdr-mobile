import 'package:herdr_mobile/data/repositories/app_settings.dart';

/// Keeps app settings in memory and records what was written.
class MemoryAppSettingsStore implements AppSettingsStore {
  MemoryAppSettingsStore();

  OpenAgentsAs? openAgentsAs;
  final writes = <String>[];

  @override
  Future<OpenAgentsAs?> readOpenAgentsAs() async => openAgentsAs;

  @override
  Future<void> writeOpenAgentsAs(OpenAgentsAs value) async {
    openAgentsAs = value;
    writes.add('openAgentsAs ${value.name}');
  }

  bool? smoothText;

  @override
  Future<bool?> readSmoothText() async => smoothText;

  @override
  Future<void> writeSmoothText(bool value) async {
    smoothText = value;
    writes.add('smoothText $value');
  }

  BackgroundHold? backgroundHold;

  @override
  Future<BackgroundHold?> readBackgroundHold() async => backgroundHold;

  @override
  Future<void> writeBackgroundHold(BackgroundHold value) async {
    backgroundHold = value;
    writes.add('backgroundHold ${value.name}');
  }
}
