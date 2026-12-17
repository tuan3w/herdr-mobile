import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// What opening an agent that runs in a herdr pane (and can be followed
/// through its own log, see `ObservedSessions`) shows: the [chat] the app has
/// for agent sessions, or the pane's [terminal]. Agents without a readable
/// log always open as a terminal.
enum OpenAgentsAs { chat, terminal }

/// How long the app stays connected after the person leaves it: to copy
/// something, look at another app, and come back to a board that is already
/// current instead of one that is reconnecting. Past it the connections and
/// the chats are let go, which is what saves the battery (and the radio) of a
/// phone left in a pocket.
///
/// Why a choice: the right time is a trade the person makes. A held
/// connection keeps the radio and the app's timers running for nothing if the
/// person does not come back (not measured on a phone); the short stops spend
/// least, the long ones fit a longer errand. Alerts, when on, keep their own
/// connection for as long as agents work, whatever this says.
enum BackgroundHold {
  /// Let go at once; coming back reconnects.
  off(Duration.zero),
  seconds90(Duration(seconds: 90)),
  minutes5(Duration(minutes: 5)),
  minutes15(Duration(minutes: 15));

  const BackgroundHold(this.duration);

  final Duration duration;

  /// Until the person chooses: long enough for a copy, a look and a reply
  /// elsewhere, short enough to cost little.
  static const defaultHold = minutes5;
}

/// Where [AppSettings] are kept between launches. Null is "never saved" (or
/// saved as something this version does not know).
abstract interface class AppSettingsStore {
  Future<OpenAgentsAs?> readOpenAgentsAs();

  Future<void> writeOpenAgentsAs(OpenAgentsAs value);

  Future<bool?> readSmoothText();

  Future<void> writeSmoothText(bool value);

  Future<BackgroundHold?> readBackgroundHold();

  Future<void> writeBackgroundHold(BackgroundHold value);
}

class PrefsAppSettingsStore implements AppSettingsStore {
  static const _openAsKey = 'app.openAgentsAs.v1';
  static const _smoothTextKey = 'app.smoothText.v1';
  static const _holdKey = 'app.backgroundHold.v1';

  @override
  Future<OpenAgentsAs?> readOpenAgentsAs() async {
    final saved = (await SharedPreferences.getInstance()).get(_openAsKey);
    for (final choice in OpenAgentsAs.values) {
      if (choice.name == saved) return choice;
    }
    return null;
  }

  @override
  Future<void> writeOpenAgentsAs(OpenAgentsAs value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_openAsKey, value.name);
  }

  @override
  Future<bool?> readSmoothText() async {
    final saved = (await SharedPreferences.getInstance()).get(_smoothTextKey);
    return saved is bool ? saved : null;
  }

  @override
  Future<void> writeSmoothText(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_smoothTextKey, value);
  }

  @override
  Future<BackgroundHold?> readBackgroundHold() async {
    final saved = (await SharedPreferences.getInstance()).get(_holdKey);
    for (final choice in BackgroundHold.values) {
      if (choice.name == saved) return choice;
    }
    return null;
  }

  @override
  Future<void> writeBackgroundHold(BackgroundHold value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_holdKey, value.name);
  }
}

/// App-wide preferences that are not about one screen. Load it before
/// `runApp`, so the very first frame is already on the tab the person left.
///
/// There was a theme (`app.theme.v1`: light, dark or system) and a dark
/// terminal on the light theme (`app.darkTerminal.v1`); they went when the app
/// took desktop herdr's graphite and became dark only (owner decision: the
/// phone and the desktop should look like one product). Saved values stay in
/// the preferences, unused.
///
/// There was a board density (`app.density.v1`: `Cards` or `Compact`); it went
/// when the board became status sections of rows with one decision card
/// (owner decision: eleven idle agents drawn as cards hid what to look at). A
/// value saved by an older version is never read: it stays in the
/// preferences, unused, and changes nothing.
class AppSettings extends ChangeNotifier {
  AppSettings(this._store);

  final AppSettingsStore _store;

  OpenAgentsAs _openAs = OpenAgentsAs.chat;
  bool _smoothText = true;
  BackgroundHold _hold = BackgroundHold.defaultHold;

  /// How agents that can be followed through their log open; [OpenAgentsAs.chat]
  /// until the person chooses.
  OpenAgentsAs get openAgentsAs => _openAs;

  /// Streaming answers appear at an even pace (`RevealPacer`) instead of in
  /// the lumps they arrive in. On until the person turns it off; what is
  /// shown and when it ends do not change, only the pace.
  bool get smoothText => _smoothText;

  /// How long the app keeps its connections and chats after it leaves the
  /// front, before it lets them go to save the battery; read when the app
  /// goes away, so a change applies from the next time. See [BackgroundHold].
  BackgroundHold get backgroundHold => _hold;

  /// Reads the saved settings. Anything missing or unreadable is the default.
  Future<void> load() async {
    try {
      _openAs = await _store.readOpenAgentsAs() ?? OpenAgentsAs.chat;
      _smoothText = await _store.readSmoothText() ?? true;
      _hold = await _store.readBackgroundHold() ?? BackgroundHold.defaultHold;
    } on Object {
      _openAs = OpenAgentsAs.chat;
      _smoothText = true;
      _hold = BackgroundHold.defaultHold;
    }
    notifyListeners();
  }

  /// Applies [value] right away and saves it.
  Future<void> setOpenAgentsAs(OpenAgentsAs value) {
    if (value != _openAs) {
      _openAs = value;
      notifyListeners();
    }
    return _store.writeOpenAgentsAs(_openAs);
  }

  /// Applies [value] right away and saves it.
  Future<void> setSmoothText(bool value) {
    if (value != _smoothText) {
      _smoothText = value;
      notifyListeners();
    }
    return _store.writeSmoothText(_smoothText);
  }

  /// Applies [value] right away and saves it.
  Future<void> setBackgroundHold(BackgroundHold value) {
    if (value != _hold) {
      _hold = value;
      notifyListeners();
    }
    return _store.writeBackgroundHold(_hold);
  }
}
