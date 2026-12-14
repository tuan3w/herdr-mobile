import 'package:flutter/widgets.dart';

/// Install on the app's `Navigator`. A route that covers a focused field makes
/// the field its scope's remembered focus, and Back hands it back: the keyboard
/// rises over the screen the person came back to read. Nothing a person opens
/// from a screen (a sheet, the subagents, a file, a photo) is a reason to type
/// there when they return, so the field lets go of the focus as the route goes
/// up. A route that wants the keyboard asks for it after it is built
/// (`autofocus`), which this does not touch.
///
/// Why one observer: each opener used to unfocus before its own push
/// (`openWebPreview`, `showContentImage`, `openPath`, the file browser), and
/// every opener without the call (the roster, the mode and model sheets, a
/// subagent's screen) brought the keyboard back.
class FocusRouteObserver extends NavigatorObserver {
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute == null) return;
    FocusManager.instance.primaryFocus?.unfocus();
  }
}
