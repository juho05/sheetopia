/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:material_ui/material_ui.dart';
import 'package:sheetopia/ui/score/chrome/sequence_sheet.dart';
import 'package:sheetopia/ui/score/pdf_page_image.dart';
import 'package:sheetopia/ui/score/pdf_viewmodel.dart';
import 'package:sheetopia/ui/score/score_file_view.dart';

String pageCounter(ShownPages pages) => pages.last > pages.first
    ? "Pages ${pages.first + 1}-${pages.last + 1} of ${pages.totalCount}"
    : "Page ${pages.first + 1} of ${pages.totalCount}";

class PageSheet extends StatelessWidget {
  final String title;
  final PdfViewModel pages;

  const PageSheet._({required this.title, required this.pages});

  static Future<void> show(
    BuildContext context, {
    required String title,
    required PdfViewModel pages,
  }) {
    return SequenceSheet.showModal(
      context,
      itemCount: pages.shownPages.totalCount,
      builder: (context) => PageSheet._(title: title, pages: pages),
    );
  }

  @override
  Widget build(BuildContext context) {
    final mediaQuery = MediaQuery.of(context);
    final supersampled = mediaQuery.copyWith(
      devicePixelRatio: mediaQuery.devicePixelRatio * 2,
    );
    return ListenableBuilder(
      listenable: pages,
      builder: (context, _) {
        final document = pages.document;
        final shown = pages.shownPages;
        return SequenceSheet(
          title: title,
          itemCount: shown.totalCount,
          currentIndex: shown.first,
          labelLines: 1,
          itemBuilder: (context, index) {
            final page = document!.pages[index];
            return SequenceSheetTile(
              label: "${index + 1}",
              current: index >= shown.first && index <= shown.last,
              onTap: () {
                pages.goToPage(index);
                Navigator.pop(context);
              },
              thumbnail: AspectRatio(
                aspectRatio: page.width / page.height,
                child: MediaQuery(
                  data: supersampled,
                  child: PdfPageImage(
                    document: document,
                    pageNumber: page.pageNumber,
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}
