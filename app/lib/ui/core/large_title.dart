import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import 'press.dart';
import 'chips.dart';
import 'motion.dart';
import 'tokens.dart';
import 'top_bar.dart';

/// A page's one-line header, pinned: the title, one quiet [subtitle] after
/// it on the same line, then [actions] on the right. No back control: Android
/// has the back gesture (owner decision, redesign 2026-12: one-line headers,
/// no large title, no Back). [bottom] (filter chips) sits under the line.
/// A hairline appears once content scrolls under it.
class SliverLargeTitle extends StatelessWidget {
  const SliverLargeTitle({
    super.key,
    required this.title,
    this.subtitle,
    this.leading,
    this.actions = const [],
    this.bottom,
    this.bottomHeight = 0,
    this.subtitleBelow = false,
  });

  final String title;

  /// One quiet line after the title, cut at its end. A control in it (home's
  /// `3 to review`) is hit from the whole bar's height.
  final Widget? subtitle;

  /// Before the title, rarely needed.
  final Widget? leading;
  final List<Widget> actions;

  /// Under the line (filter chips, a segmented control).
  final Widget? bottom;

  /// Height reserved for [bottom]; [AppChip.height] (44) for a chip row.
  final double bottomHeight;

  /// [subtitle] on its own full-width line under the title. Home's status
  /// line: beside the title and four actions it had ~54 dp on a 360 dp phone,
  /// which cut its `3 to review` button off (owner decision, 2026-12-17).
  final bool subtitleBelow;

  static const _barHeight = 56.0;
  static const _gap = 8.0;
  static const _summaryLine = 22.0;
  static const _summaryGap = 12.0;

  static double _below(double bottomHeight, bool subtitleBelow) =>
      (subtitleBelow ? _summaryLine + _summaryGap : 0) + (bottomHeight == 0 ? 0 : bottomHeight + _gap);

  /// The pinned header's full height: where the list content starts. Use it
  /// as the `edgeOffset` of a pull-to-refresh indicator.
  static double extent(BuildContext context, {double bottomHeight = 0, bool subtitleBelow = false}) =>
      MediaQuery.paddingOf(context).top + _barHeight + _below(bottomHeight, subtitleBelow);

  /// The bar's height without [bottom]: what content scrolled under is hidden by.
  static double collapsedExtent(BuildContext context) => MediaQuery.paddingOf(context).top + _barHeight;

  @override
  Widget build(BuildContext context) => SliverPersistentHeader(
    pinned: true,
    delegate: _LargeTitleDelegate(
      topInset: MediaQuery.paddingOf(context).top,
      title: title,
      subtitle: subtitle,
      leading: leading,
      actions: actions,
      bottom: bottom,
      bottomHeight: bottomHeight,
      subtitleBelow: subtitleBelow,
      ds: context.ds,
      reduced: Motion.reduced(context),
    ),
  );
}

class _LargeTitleDelegate extends SliverPersistentHeaderDelegate {
  _LargeTitleDelegate({
    required this.topInset,
    required this.title,
    required this.subtitle,
    required this.leading,
    required this.actions,
    required this.bottom,
    required this.bottomHeight,
    required this.subtitleBelow,
    required this.ds,
    required this.reduced,
  });

  final double topInset;
  final String title;
  final Widget? subtitle;
  final Widget? leading;
  final List<Widget> actions;
  final Widget? bottom;
  final double bottomHeight;
  final bool subtitleBelow;
  final Ds ds;
  final bool reduced;

  static const _bar = SliverLargeTitle._barHeight;

  @override
  double get minExtent => maxExtent;

  @override
  double get maxExtent => topInset + _bar + SliverLargeTitle._below(bottomHeight, subtitleBelow);

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    final below = subtitleBelow ? this.subtitle : null;
    final subtitle = subtitleBelow ? null : this.subtitle;
    final leading = this.leading;
    final bottom = this.bottom;
    final line = LayoutBuilder(
      builder: (context, box) => Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          // A long title (a machine's name at 2x text) yields at 60%, so the
          // summary after it keeps a readable start.
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: subtitle == null ? box.maxWidth : box.maxWidth * 0.6),
            child: Semantics(
              header: true,
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Type.barTitle.copyWith(color: ds.text),
              ),
            ),
          ),
          if (subtitle != null) ...[
            const SizedBox(width: Gap.sm),
            Expanded(
              child: _HitBand(
                above: _bar / 2,
                below: _bar / 2,
                child: DefaultTextStyle(
                  style: Type.secondary.copyWith(color: ds.textSecondary),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  child: subtitle,
                ),
              ),
            ),
          ],
        ],
      ),
    );

    // Bars clamp text scale like iOS navigation bars: the bar is a fixed
    // height, so unbounded system scaling would clip the title.
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: kBarTextScale,
      child: Container(
        color: ds.bg,
        padding: EdgeInsets.only(top: topInset),
        child: Stack(
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  height: _bar,
                  child: Padding(
                    // Round buttons paint 40 inside a 44 touch box, so their
                    // painted edge sits 16 from the screen's; the title starts
                    // on the rows' gutter.
                    padding: const EdgeInsets.only(left: Gap.gutter, right: AppTopBar.edge),
                    child: Row(
                      children: [
                        if (leading != null) ...[leading, const SizedBox(width: Gap.sm)],
                        Expanded(
                          child: subtitle == null
                              ? Align(alignment: AlignmentDirectional.centerStart, child: line)
                              : line,
                        ),
                        for (final a in actions) ...[const SizedBox(width: Gap.xs), a],
                      ],
                    ),
                  ),
                ),
                if (below != null) ...[
                  // Hit from a 44 dp band, so the thumb need not find a 22 dp
                  // line; a direct child of the column, so the band above it is reached.
                  _HitBand(
                    above: (kMinTap - SliverLargeTitle._summaryLine) / 2,
                    below: (kMinTap - SliverLargeTitle._summaryLine) / 2,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: Gap.gutter),
                      child: SizedBox(
                        height: SliverLargeTitle._summaryLine,
                        child: DefaultTextStyle(
                          style: Type.secondary.copyWith(color: ds.textSecondary),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          child: Align(alignment: AlignmentDirectional.centerStart, child: below),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: SliverLargeTitle._summaryGap),
                ],
                if (bottom != null)
                  Padding(
                    padding: const EdgeInsets.only(left: Gap.gutter, right: Gap.gutter, bottom: SliverLargeTitle._gap),
                    child: SizedBox(height: bottomHeight, child: bottom),
                  ),
              ],
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: AnimatedOpacity(
                opacity: overlapsContent || shrinkOffset > 0 ? 1 : 0,
                duration: reduced ? Duration.zero : Motion.standard,
                child: ColoredBox(
                  color: ds.hairline,
                  child: SizedBox(height: 1 / MediaQuery.devicePixelRatioOf(context)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  bool shouldRebuild(_LargeTitleDelegate old) =>
      old.title != title ||
      old.ds != ds ||
      old.topInset != topInset ||
      old.bottomHeight != bottomHeight ||
      old.subtitleBelow != subtitleBelow ||
      old.leading != leading ||
      old.subtitle != subtitle ||
      old.bottom != bottom ||
      old.actions != actions ||
      old.reduced != reduced;
}

/// Takes a touch up to [above] dp over its child and [below] dp under it to
/// the nearest point well inside the child, so a control on a line shorter than
/// [kMinTap] is still a [kMinTap] target. Only where its parents reach: a
/// parent hit-tests within its own size first.
class _HitBand extends SingleChildRenderObjectWidget {
  const _HitBand({required this.above, required this.below, required super.child});

  final double above;
  final double below;

  @override
  _RenderHitBand createRenderObject(BuildContext context) => _RenderHitBand(above, below);

  @override
  void updateRenderObject(BuildContext context, _RenderHitBand renderObject) => renderObject
    ..above = above
    ..below = below;
}

class _RenderHitBand extends RenderProxyBox {
  _RenderHitBand(this.above, this.below);

  static const _edge = 8.0;

  double above;
  double below;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    final band = Rect.fromLTRB(0, -above, size.width, size.height + below);
    if (!band.contains(position)) return false;
    // Well inside the line, not on its edge: the words sit a little inside
    // their line box.
    final inset = size.height / 2 < _edge ? size.height / 2 : _edge;
    final inside = Offset(position.dx, position.dy.clamp(inset, size.height - inset));
    if (hitTestChildren(result, position: inside)) {
      result.add(BoxHitTestEntry(this, position));
      return true;
    }
    return false;
  }
}
