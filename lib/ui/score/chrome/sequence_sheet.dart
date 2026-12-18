/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sheetopia/data/repositories/scores/score.dart';
import 'package:sheetopia/ui/common/optional_tooltip.dart';
import 'package:sheetopia/ui/home/thumbnail.dart';

const double _spacing = 12;
const double _horizontalPadding = 16;

class SequenceSheetItem {
  final Score? score;
  final String title;

  final bool playable;

  SequenceSheetItem({required this.score, required this.title, bool? playable})
    : playable = playable ?? score?.playable ?? false;
}

class SequenceSheet extends StatefulWidget {
  final String title;
  final int itemCount;

  final int currentIndex;

  final int labelLines;

  final List<Widget> actions;

  final Object? itemsKey;

  final Widget Function(BuildContext context, int index) itemBuilder;

  const SequenceSheet({
    super.key,
    required this.title,
    required this.itemCount,
    required this.currentIndex,
    this.labelLines = SequenceSheetTile.maxLabelLines,
    this.actions = const [],
    this.itemsKey,
    required this.itemBuilder,
  });

  static const int minimumWidthEntries = 4;
  static const double maximumWidth =
      _horizontalPadding +
      7 * (SequenceSheetTile.thumbnailWidth + _spacing) +
      0.4 * SequenceSheetTile.thumbnailWidth;

  static double widthFor(int itemCount) {
    final entries = math.max(itemCount, minimumWidthEntries);
    return math.min(
      maximumWidth,
      2 * _horizontalPadding +
          entries * (SequenceSheetTile.thumbnailWidth + _spacing) -
          _spacing,
    );
  }

  static Future<void> showModal(
    BuildContext context, {
    required int itemCount,
    required WidgetBuilder builder,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      clipBehavior: Clip.antiAlias,
      constraints: BoxConstraints(maxWidth: widthFor(itemCount)),
      builder: builder,
    );
  }

  static Future<void> show(
    BuildContext context, {
    required Listenable changes,
    required ValueGetter<String> title,
    required ValueGetter<List<SequenceSheetItem>> items,
    required ValueGetter<int> currentIndex,
    required void Function(int index) onSelect,
  }) {
    return showModal(
      context,
      itemCount: items().length,
      builder: (context) {
        final theme = Theme.of(context);
        final devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
        return ListenableBuilder(
          listenable: changes,
          builder: (context, _) {
            final shownItems = items();
            final current = currentIndex();
            return SequenceSheet(
              title: title(),
              itemCount: shownItems.length,
              currentIndex: current,
              itemBuilder: (context, index) {
                final item = shownItems[index];
                final score = item.score;
                return SequenceSheetTile(
                  label: item.title,
                  current: index == current,
                  onTap: item.playable
                      ? () {
                          onSelect(index);
                          Navigator.pop(context);
                        }
                      : null,
                  thumbnail: score == null
                      ? Container(
                          width: SequenceSheetTile.thumbnailWidth,
                          height: SequenceSheetTile.thumbnailHeight,
                          decoration: BoxDecoration(
                            color: theme.colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Icon(
                            item.playable
                                ? Symbols.description
                                : Symbols.music_off,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        )
                      : Thumbnail(
                          score: score,
                          width: SequenceSheetTile.thumbnailWidth.toInt(),
                          height: SequenceSheetTile.thumbnailHeight.toInt(),
                          devicePixelRatio: devicePixelRatio,
                          borderRadius: BorderRadius.circular(4),
                        ),
                );
              },
            );
          },
        );
      },
    );
  }

  @override
  State<SequenceSheet> createState() => _SequenceSheetState();
}

class _SequenceSheetState extends State<SequenceSheet> {
  static const double _headerHeight = 56;
  static const double _tileHeight = SequenceSheetTile.thumbnailHeight + 56;
  static const double _expandedSize = 0.96;
  static const double _sizeTolerance = 0.001;
  static const double _flingVelocity = 700;
  static const Duration _animationDuration = Duration(milliseconds: 250);

  final _sheetController = DraggableScrollableController();
  final _rowKey = GlobalKey();
  ScrollController? _rowController;
  ScrollController? _scrollController;

  double _collapsedSize = 0;
  List<double>? _snapSizes;
  bool _canExpand = false;
  int _columnCount = 1;
  double _gridTileHeight = _tileHeight;
  double _gridEndPadding = _horizontalPadding;

  double get _rowHeight => math.max(_tileHeight, _gridTileHeight);
  bool _expanded = false;
  bool _revealed = false;
  int _pointers = 0;

  @override
  void initState() {
    super.initState();
    _sheetController.addListener(_onSheetChanged);
  }

  @override
  void didUpdateWidget(SequenceSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.itemsKey == oldWidget.itemsKey) {
      if (widget.currentIndex != oldWidget.currentIndex) _followCurrent();
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final row = _rowController;
      if (row != null && row.hasClients) {
        row.jumpTo(_initialRowOffset(row.position.viewportDimension));
      }
      final grid = _scrollController;
      if (grid != null && grid.hasClients && grid.position.pixels > 0) {
        grid.jumpTo(0);
      }
      _revealed = false;
      _maybeRevealCurrent();
    });
  }

  @override
  void dispose() {
    _sheetController.dispose();
    _rowController?.dispose();
    super.dispose();
  }

  bool get _atExpandedSize =>
      _sheetController.isAttached &&
      _sheetController.size >= _expandedSize - _sizeTolerance;

  void _onSheetChanged() {
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _onSheetChanged();
      });
      return;
    }
    final expanded = _sheetController.size > _collapsedSize + _sizeTolerance;
    if (expanded != _expanded) {
      setState(() {
        _expanded = expanded;
        _revealed = false;
      });
    }
    _maybeRevealCurrent();
  }

  void _onPointerUp() {
    _pointers = math.max(0, _pointers - 1);
    _maybeRevealCurrent();
  }

  void _maybeRevealCurrent() {
    if (_revealed || !_expanded || _pointers > 0 || !_atExpandedSize) return;
    final controller = _scrollController;
    if (controller == null || !controller.hasClients) return;
    _revealed = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !controller.hasClients) return;
      final position = controller.position;
      if (position.pixels > 0) return;
      final tileHeight = _gridTileHeight;
      final stride = tileHeight + _spacing;
      final rowTop = (widget.currentIndex ~/ _columnCount) * stride;
      final visibleHeight = position.viewportDimension - _headerHeight;
      if (rowTop + tileHeight <= visibleHeight) return;
      final target = (rowTop - (visibleHeight - tileHeight) / 2).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      controller.animateTo(
        target,
        duration: _animationDuration,
        curve: Curves.easeOutCubic,
      );
    });
  }

  void _followCurrent() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final row = _rowController;
      if (row != null && row.hasClients) {
        const width = SequenceSheetTile.thumbnailWidth;
        _scrollIntoView(
          row.position,
          _horizontalPadding + widget.currentIndex * (width + _spacing),
          width,
          obscured: 0,
        );
      }
      final grid = _scrollController;
      if (_expanded && _atExpandedSize && grid != null && grid.hasClients) {
        final stride = _gridTileHeight + _spacing;
        _scrollIntoView(
          grid.position,
          (widget.currentIndex ~/ _columnCount) * stride,
          _gridTileHeight,
          obscured: _headerHeight,
        );
      }
    });
  }

  void _scrollIntoView(
    ScrollPosition position,
    double start,
    double extent, {
    required double obscured,
  }) {
    final visible = position.viewportDimension - obscured;
    if (start >= position.pixels &&
        start + extent <= position.pixels + visible) {
      return;
    }
    position.animateTo(
      (start - (visible - extent) / 2).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      ),
      duration: _animationDuration,
      curve: Curves.easeOutCubic,
    );
  }

  void _animateSheetTo(double size) {
    _sheetController.animateTo(
      size,
      duration: _animationDuration,
      curve: Curves.easeOutCubic,
    );
  }

  void _toggle() {
    if (!_sheetController.isAttached) return;
    _animateSheetTo(_expanded ? _collapsedSize : _expandedSize);
  }

  void _onHeaderDragUpdate(DragUpdateDetails details) {
    if (!_sheetController.isAttached) return;
    final delta = _sheetController.pixelsToSize(details.delta.dy);
    _sheetController.jumpTo(
      (_sheetController.size - delta).clamp(0.0, _expandedSize),
    );
  }

  void _onHeaderDragEnd(DragEndDetails details) {
    if (!_sheetController.isAttached) return;
    final size = _sheetController.size;
    final snaps = [0.0, _collapsedSize, if (_canExpand) _expandedSize];
    final velocity = details.primaryVelocity ?? 0;
    final double target;
    if (velocity > _flingVelocity) {
      target = snaps.lastWhere(
        (snap) => snap < size - _sizeTolerance,
        orElse: () => 0,
      );
    } else if (velocity < -_flingVelocity) {
      target = snaps.firstWhere(
        (snap) => snap > size + _sizeTolerance,
        orElse: () => snaps.last,
      );
    } else {
      target = snaps.reduce(
        (a, b) => (a - size).abs() <= (b - size).abs() ? a : b,
      );
    }
    _animateSheetTo(target);
  }

  double _initialRowOffset(double viewportWidth) {
    const width = SequenceSheetTile.thumbnailWidth;
    const stride = width + _spacing;
    final start = _horizontalPadding + widget.currentIndex * stride;
    if (start + width <= viewportWidth) return 0;
    final contentWidth =
        _horizontalPadding * 2 + widget.itemCount * stride - _spacing;
    final offset = start + width / 2 - viewportWidth / 2;
    return offset.clamp(0.0, math.max(0.0, contentWidth - viewportWidth));
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    return LayoutBuilder(
      builder: (context, constraints) {
        _gridTileHeight = SequenceSheetTile.contentHeight(
          context,
          widget.labelLines,
        );
        final collapsedHeight =
            _headerHeight + _rowHeight + _spacing + bottomInset;
        final collapsedSize = math.min(
          collapsedHeight / constraints.maxHeight,
          _expandedSize,
        );
        if (collapsedSize != _collapsedSize || _snapSizes == null) {
          _collapsedSize = collapsedSize;
          _canExpand = collapsedSize < _expandedSize - _sizeTolerance;
          _snapSizes = _canExpand ? [collapsedSize] : const [];
          if (_sheetController.isAttached && (!_expanded || !_canExpand)) {
            _sheetController.jumpTo(collapsedSize);
            _onSheetChanged();
          }
        }
        _columnCount = math.max(
          1,
          ((constraints.maxWidth - 2 * _horizontalPadding + _spacing) /
                  (SequenceSheetTile.thumbnailWidth + _spacing))
              .floor(),
        );
        final gridWidth =
            _columnCount * (SequenceSheetTile.thumbnailWidth + _spacing) -
            _spacing;
        _gridEndPadding = math.max(
          _horizontalPadding,
          constraints.maxWidth - gridWidth - _horizontalPadding,
        );
        return DraggableScrollableSheet(
          controller: _sheetController,
          expand: false,
          initialChildSize: _collapsedSize,
          minChildSize: 0,
          maxChildSize: _expandedSize,
          snap: true,
          snapSizes: _snapSizes,
          builder: (context, scrollController) {
            _scrollController = scrollController;
            return Listener(
              onPointerDown: (_) => _pointers++,
              onPointerUp: (_) => _onPointerUp(),
              onPointerCancel: (_) => _onPointerUp(),
              child: Stack(
                children: [
                  CustomScrollView(
                    controller: scrollController,
                    slivers: [
                      PinnedHeaderSliver(child: _buildHeader(context)),
                      if (_expanded)
                        SliverPadding(
                          padding: _gridPadding(bottomInset),
                          sliver: SliverGrid.builder(
                            gridDelegate: _gridDelegate,
                            itemCount: widget.itemCount,
                            itemBuilder: _buildTile,
                          ),
                        )
                      else
                        SliverPadding(
                          padding: EdgeInsets.only(
                            bottom: _spacing + bottomInset,
                          ),
                          sliver: SliverToBoxAdapter(child: _buildRow()),
                        ),
                    ],
                  ),
                  if (_expanded) Offstage(child: _buildRow()),
                ],
              ),
            );
          },
        );
      },
    );
  }

  SliverGridDelegate get _gridDelegate =>
      SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: _columnCount,
        mainAxisExtent: _gridTileHeight,
        mainAxisSpacing: _spacing,
        crossAxisSpacing: _spacing,
      );

  EdgeInsets _gridPadding(double bottomInset) => EdgeInsets.fromLTRB(
    _horizontalPadding,
    0,
    _gridEndPadding,
    _spacing + bottomInset,
  );

  Widget _buildTile(BuildContext context, int index) => SizedBox(
    width: SequenceSheetTile.thumbnailWidth,
    child: DefaultTextStyle.merge(
      maxLines: widget.labelLines,
      child: widget.itemBuilder(context, index),
    ),
  );

  Widget _buildHeader(BuildContext context) {
    final theme = Theme.of(context);
    final sheetTheme = theme.bottomSheetTheme;
    final handleSize = sheetTheme.dragHandleSize ?? const Size(32, 4);
    final header = ColoredBox(
      color:
          sheetTheme.modalBackgroundColor ??
          sheetTheme.backgroundColor ??
          theme.colorScheme.surfaceContainerLow,
      child: SizedBox(
        height: _headerHeight,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(left: _horizontalPadding - 4),
                  child: OptionalTooltip(
                    message: widget.title,
                    triggerOnLongPress: false,
                    child: Text(
                      widget.title,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                ),
              ),
              SizedBox(
                width: handleSize.width + 2 * _horizontalPadding,
                child: Align(
                  alignment: Alignment.topCenter,
                  child: Container(
                    margin: const EdgeInsets.only(top: 8),
                    width: handleSize.width,
                    height: handleSize.height,
                    decoration: BoxDecoration(
                      color:
                          sheetTheme.dragHandleColor ??
                          theme.colorScheme.onSurfaceVariant.withValues(
                            alpha: 0.4,
                          ),
                      borderRadius: BorderRadius.circular(
                        handleSize.height / 2,
                      ),
                    ),
                  ),
                ),
              ),
              Expanded(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    ...widget.actions,
                    if (_canExpand)
                      IconButton(
                        onPressed: _toggle,
                        tooltip: _expanded ? "Collapse" : "Expand",
                        icon: Icon(
                          _expanded
                              ? Symbols.keyboard_arrow_down
                              : Symbols.keyboard_arrow_up,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onVerticalDragUpdate: _onHeaderDragUpdate,
      onVerticalDragEnd: _onHeaderDragEnd,
      child: header,
    );
  }

  Widget _buildRow() {
    return LayoutBuilder(
      key: _rowKey,
      builder: (context, constraints) {
        final controller = _rowController ??= ScrollController(
          initialScrollOffset: _initialRowOffset(constraints.maxWidth),
        );
        return SizedBox(
          height: _rowHeight,
          child: ListView.separated(
            controller: controller,
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: _horizontalPadding),
            itemCount: widget.itemCount,
            separatorBuilder: (context, index) =>
                const SizedBox(width: _spacing),
            itemBuilder: _buildTile,
          ),
        );
      },
    );
  }
}

class SequenceSheetTile extends StatelessWidget {
  static const double thumbnailWidth = 120;
  static const double thumbnailHeight = 160;
  static const double _border = 4;
  static const double _labelSpacing = 6;
  static const double _bottomPadding = 4;
  static const int maxLabelLines = 2;

  static TextStyle? _labelStyle(ThemeData theme, bool current) => theme
      .textTheme
      .bodySmall
      ?.copyWith(fontWeight: current ? FontWeight.bold : null);

  static double contentHeight(BuildContext context, int labelLines) {
    final label = TextPainter(
      text: TextSpan(
        text: List.filled(labelLines, "X").join("\n"),
        style: _labelStyle(Theme.of(context), true),
      ),
      textScaler: MediaQuery.textScalerOf(context),
      textDirection: TextDirection.ltr,
    )..layout();
    final height = label.height;
    label.dispose();
    return thumbnailHeight +
        2 * _border +
        _labelSpacing +
        height +
        _bottomPadding;
  }

  final Widget thumbnail;
  final String label;
  final bool tooltip;
  final bool current;
  final void Function()? onTap;

  const SequenceSheetTile({
    super.key,
    required this.thumbnail,
    required this.label,
    this.tooltip = true,
    required this.current,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Opacity(
      opacity: onTap != null ? 1 : 0.4,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        child: Padding(
          padding: const EdgeInsets.only(bottom: _bottomPadding),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            spacing: _labelSpacing,
            children: [
              SizedBox(
                height: thumbnailHeight + 2 * _border,
                child: Center(
                  child: Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: current
                            ? theme.colorScheme.primary
                            : Colors.transparent,
                        width: _border,
                      ),
                    ),
                    child: thumbnail,
                  ),
                ),
              ),
              OptionalTooltip(
                message: tooltip ? label : null,
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: _labelStyle(theme, current),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
