/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:math' as math;

import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sheetopia/data/repositories/scores/score.dart';
import 'package:sheetopia/ui/home/thumbnail.dart';

class SequenceSheetItem {
  final Score? score;
  final String title;

  final bool playable;

  SequenceSheetItem({required this.score, required this.title, bool? playable})
    : playable = playable ?? score?.playable ?? false;
}

class SequenceSheet extends StatefulWidget {
  final String title;
  final String counter;
  final int itemCount;

  final int currentIndex;

  final Widget Function(BuildContext context, int index) itemBuilder;

  const SequenceSheet({
    super.key,
    required this.title,
    required this.counter,
    required this.itemCount,
    required this.currentIndex,
    required this.itemBuilder,
  });

  static Future<void> show(
    BuildContext context, {
    required String title,
    required List<SequenceSheetItem> items,
    required int currentIndex,
    required void Function(int index) onSelect,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      builder: (context) {
        final theme = Theme.of(context);
        final devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
        return SequenceSheet(
          title: title,
          counter: "${currentIndex + 1} of ${items.length}",
          itemCount: items.length,
          currentIndex: currentIndex,
          itemBuilder: (context, index) {
            final item = items[index];
            final score = item.score;
            return SequenceSheetTile(
              label: item.title,
              current: index == currentIndex,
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
                        item.playable ? Symbols.description : Symbols.music_off,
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
  }

  @override
  State<SequenceSheet> createState() => _SequenceSheetState();
}

class _SequenceSheetState extends State<SequenceSheet> {
  static const double _spacing = 12;
  static const double _horizontalPadding = 16;

  ScrollController? _controller;

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  double _centeredOffset(double viewportWidth) {
    const width = SequenceSheetTile.thumbnailWidth;
    const stride = width + _spacing;
    final contentWidth =
        _horizontalPadding * 2 + widget.itemCount * stride - _spacing;
    final start = _horizontalPadding + widget.currentIndex * stride;
    final offset = start + width / 2 - viewportWidth / 2;
    return offset.clamp(0.0, math.max(0.0, contentWidth - viewportWidth));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.title,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                  Text(
                    widget.counter,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: SequenceSheetTile.thumbnailHeight + 56,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  _controller ??= ScrollController(
                    initialScrollOffset: _centeredOffset(constraints.maxWidth),
                  );
                  return ListView.separated(
                    controller: _controller,
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(
                      horizontal: _horizontalPadding,
                    ),
                    itemCount: widget.itemCount,
                    separatorBuilder: (context, index) =>
                        const SizedBox(width: _spacing),
                    itemBuilder: (context, index) => SizedBox(
                      key: ValueKey(index),
                      width: SequenceSheetTile.thumbnailWidth,
                      child: widget.itemBuilder(context, index),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class SequenceSheetTile extends StatelessWidget {
  static const double thumbnailWidth = 120;
  static const double thumbnailHeight = 160;
  static const double _border = 4;

  final Widget thumbnail;
  final String label;
  final bool current;
  final void Function()? onTap;

  const SequenceSheetTile({
    super.key,
    required this.thumbnail,
    required this.label,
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
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.center,
          spacing: 6,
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
            Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                fontWeight: current ? FontWeight.bold : null,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
