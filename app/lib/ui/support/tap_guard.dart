import 'dart:async';

import 'package:flutter/widgets.dart';

import 'package:herdr_mobile/ui/core/kit.dart';

/// For a panel that is keyed by what it asks: [settled] turns true [Dwell.tapGuard]
/// after the panel is built and stays true. Answers must check it.
mixin TapGuardState<T extends StatefulWidget> on State<T> {
  bool _settled = false;
  Timer? _guardTimer;

  /// True once the panel may take answers.
  bool get settled => _settled;

  @override
  void initState() {
    super.initState();
    rearmGuard();
  }

  /// Starts the guard again: [settled] is false for [Dwell.tapGuard] more. For a
  /// control that moved under the thumb while it stayed mounted. Call it from
  /// `didUpdateWidget`, before the rebuild.
  @protected
  void rearmGuard() {
    _guardTimer?.cancel();
    _settled = false;
    _guardTimer = Timer(Dwell.tapGuard, () {
      if (mounted) setState(() => _settled = true);
    });
  }

  @override
  void dispose() {
    _guardTimer?.cancel();
    super.dispose();
  }
}
