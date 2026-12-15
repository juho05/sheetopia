/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:sheetopia/data/repositories/scores/score_bookmark.dart';
import 'package:sheetopia/data/repositories/settings/page_sheet.dart';
import 'package:sheetopia/data/repositories/settings/settings_repository.dart';
import 'package:sheetopia/ui/common/optional_tooltip.dart';
import 'package:sheetopia/ui/score/chrome/bookmark_dialog.dart';
import 'package:sheetopia/ui/score/chrome/bookmark_import_dialog.dart';
import 'package:sheetopia/ui/score/chrome/sequence_sheet.dart';
import 'package:sheetopia/ui/score/pdf_outline.dart';
import 'package:sheetopia/ui/score/pdf_page_image.dart';
import 'package:sheetopia/ui/score/pdf_viewmodel.dart';
import 'package:sheetopia/ui/score/score_file_view.dart';

String pageCounter(ShownPages pages) => pages.last > pages.first
    ? "Pages ${pages.first + 1}-${pages.last + 1} of ${pages.totalCount}"
    : "Page ${pages.first + 1} of ${pages.totalCount}";

String pageLabel(int index, ScoreBookmark? bookmark) {
  final label = bookmark?.label;
  return label == null ? "${index + 1}" : "${index + 1} • $label";
}

class PageSheet extends StatelessWidget {
  static const double _compactWidth = 480;

  final String title;
  final PdfViewModel pages;
  final PageSheetSettings settings;

  const PageSheet._({
    required this.title,
    required this.pages,
    required this.settings,
  });

  static Future<void> show(
    BuildContext context, {
    required String title,
    required PdfViewModel pages,
  }) {
    final settings = context.read<SettingsRepository>().pageSheet;
    return SequenceSheet.showModal(
      context,
      itemCount: pages.shownPages.totalCount,
      builder: (context) =>
          PageSheet._(title: title, pages: pages, settings: settings),
    );
  }

  Future<void> _editBookmark(
    BuildContext context,
    int page,
    ScoreBookmark? bookmark,
  ) async {
    final scoreId = pages.documentScoreId;
    final result = await BookmarkDialog.show(
      context,
      page: page,
      bookmark: bookmark,
    );
    switch (result) {
      case null:
        return;
      case BookmarkSaved(:final label):
        await pages.setBookmark(scoreId, page, label);
      case BookmarkRemoved():
        await pages.removeBookmark(scoreId, page);
    }
  }

  Future<void> _importBookmarks(
    BuildContext context,
    List<OutlineEntry> outline,
  ) async {
    final scoreId = pages.documentScoreId;
    final entries = await BookmarkImportDialog.show(context, entries: outline);
    if (entries == null || entries.isEmpty) return;
    await pages.addBookmarks(scoreId, outlineBookmarks(entries));
  }

  static int _currentBookmarkIndex(List<int> bookmarked, ShownPages shown) {
    final index = bookmarked.lastIndexWhere((page) => page <= shown.last);
    return index < 0 ? 0 : index;
  }

  @override
  Widget build(BuildContext context) {
    final mediaQuery = MediaQuery.of(context);
    final supersampled = mediaQuery.copyWith(
      devicePixelRatio: mediaQuery.devicePixelRatio * 2,
    );
    return ListenableBuilder(
      listenable: Listenable.merge([pages, settings]),
      builder: (context, _) {
        final document = pages.document;
        final shown = pages.shownPages;
        final bookmarks = {for (final b in pages.documentBookmarks) b.page: b};
        final filtered = settings.bookmarksOnly && bookmarks.isNotEmpty;
        final bookmarked = filtered ? (bookmarks.keys.toList()..sort()) : null;
        return SequenceSheet(
          title: title,
          itemCount: bookmarked?.length ?? shown.totalCount,
          currentIndex: bookmarked == null
              ? shown.first
              : _currentBookmarkIndex(bookmarked, shown),
          labelLines: bookmarks.values.any((b) => b.label != null)
              ? SequenceSheetTile.maxLabelLines
              : 1,
          itemsKey: filtered,
          actions: [
            if (document != null && pages.documentBookmarksEmpty)
              FutureBuilder(
                future: pages.outlineOf(document),
                builder: (context, snapshot) {
                  final outline = snapshot.data;
                  if (outline == null || outline.isEmpty) {
                    return const SizedBox.shrink();
                  }
                  const tooltip = "Import bookmarks from the table of contents";
                  void onPressed() => _importBookmarks(context, outline);
                  if (MediaQuery.sizeOf(context).width < _compactWidth) {
                    return IconButton(
                      onPressed: onPressed,
                      tooltip: tooltip,
                      icon: const Icon(Symbols.bookmark_add),
                    );
                  }
                  return OptionalTooltip(
                    message: tooltip,
                    child: TextButton.icon(
                      onPressed: onPressed,
                      icon: const Icon(Symbols.bookmark_add),
                      label: const Text("Import"),
                    ),
                  );
                },
              ),
            if (bookmarks.isNotEmpty)
              IconButton(
                isSelected: filtered,
                onPressed: () => settings.bookmarksOnly = !filtered,
                tooltip: filtered
                    ? "Show all pages"
                    : "Show bookmarked pages only",
                icon: const Icon(Symbols.bookmarks),
                selectedIcon: const Icon(Symbols.bookmarks, fill: 1),
              ),
          ],
          itemBuilder: (context, index) {
            final pageIndex = bookmarked?[index] ?? index;
            final page = document!.pages[pageIndex];
            final bookmark = bookmarks[pageIndex];
            return SequenceSheetTile(
              label: pageLabel(pageIndex, bookmark),
              tooltip: bookmark?.label != null,
              current: pageIndex >= shown.first && pageIndex <= shown.last,
              onTap: () {
                pages.goToPage(pageIndex);
                Navigator.pop(context);
              },
              thumbnail: Stack(
                children: [
                  AspectRatio(
                    aspectRatio: page.width / page.height,
                    child: MediaQuery(
                      data: supersampled,
                      child: PdfPageImage(
                        document: document,
                        pageNumber: page.pageNumber,
                      ),
                    ),
                  ),
                  Positioned(
                    top: 0,
                    right: 0,
                    child: BookmarkRibbon(
                      bookmarked: bookmark != null,
                      onTap: () => _editBookmark(context, pageIndex, bookmark),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }
}

class BookmarkRibbon extends StatelessWidget {
  static const double _tapWidth = 40;
  static const double _tapHeight = 44;
  static const double _width = 22;
  static const double _height = 28;
  static const double _inset = 10;

  final bool bookmarked;
  final void Function() onTap;

  const BookmarkRibbon({
    super.key,
    required this.bookmarked,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final color = colors.brightness == Brightness.dark
        ? colors.inversePrimary
        : colors.primary;
    return Tooltip(
      message: bookmarked ? "Edit bookmark" : "Bookmark page",
      child: Semantics(
        button: true,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: SizedBox(
            width: _tapWidth,
            height: _tapHeight,
            child: Align(
              alignment: Alignment.topRight,
              child: Padding(
                padding: const EdgeInsets.only(right: _inset),
                child: CustomPaint(
                  size: const Size(_width, _height),
                  painter: _RibbonPainter(
                    color: bookmarked ? color : Colors.black.withAlpha(140),
                    filled: bookmarked,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RibbonPainter extends CustomPainter {
  static const double _stroke = 2;

  final Color color;
  final bool filled;

  const _RibbonPainter({required this.color, required this.filled});

  static Path _shape(Rect rect) {
    final notch = rect.height / 6;
    return Path()
      ..moveTo(rect.left, rect.top)
      ..lineTo(rect.right, rect.top)
      ..lineTo(rect.right, rect.bottom)
      ..lineTo(rect.center.dx, rect.bottom - notch)
      ..lineTo(rect.left, rect.bottom)
      ..close();
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (filled) {
      final path = _shape(Offset.zero & size);
      canvas.drawShadow(path, Colors.black, 2, false);
      canvas.drawPath(path, Paint()..color = color);
      return;
    }
    canvas.clipRect(Offset.zero & size);
    final outline = _shape(
      Rect.fromLTRB(
        _stroke / 2,
        -_stroke,
        size.width - _stroke / 2,
        size.height - _stroke,
      ),
    );
    canvas.drawPath(outline, Paint()..color = Colors.white.withAlpha(200));
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = _stroke;
    canvas.drawPath(outline, stroke);
    final center = Offset(size.width / 2, size.height * 0.4);
    final arm = size.width * 0.23;
    canvas.drawLine(center - Offset(arm, 0), center + Offset(arm, 0), stroke);
    canvas.drawLine(center - Offset(0, arm), center + Offset(0, arm), stroke);
  }

  @override
  bool shouldRepaint(_RibbonPainter oldDelegate) =>
      color != oldDelegate.color || filled != oldDelegate.filled;
}
