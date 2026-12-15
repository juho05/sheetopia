/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:collection/collection.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:sheetopia/data/repositories/scores/score_bookmark.dart';

class OutlineEntry {
  final String title;
  final int page;
  final int depth;

  const OutlineEntry({
    required this.title,
    required this.page,
    required this.depth,
  });

  @override
  bool operator ==(Object other) =>
      other is OutlineEntry &&
      other.title == title &&
      other.page == page &&
      other.depth == depth;

  @override
  int get hashCode => Object.hash(title, page, depth);

  @override
  String toString() => "OutlineEntry($page, $title, $depth)";
}

final _whitespace = RegExp(r"\s+");

List<OutlineEntry> flattenOutline(List<PdfOutlineNode> nodes, int pageCount) {
  final entries = <OutlineEntry>[];
  void visit(List<PdfOutlineNode> nodes, int depth) {
    for (final node in nodes) {
      final page = node.dest?.pageNumber;
      final valid = page != null && page >= 1 && page <= pageCount;
      if (valid) {
        entries.add(
          OutlineEntry(
            title: node.title.replaceAll(_whitespace, " ").trim(),
            page: page - 1,
            depth: depth,
          ),
        );
      }
      visit(node.children, valid ? depth + 1 : depth);
    }
  }

  visit(nodes, 0);
  return entries;
}

List<ScoreBookmark> outlineBookmarks(Iterable<OutlineEntry> entries) {
  final titles = <int, List<String>>{};
  for (final entry in entries) {
    final pageTitles = titles.putIfAbsent(entry.page, () => []);
    if (entry.title.isNotEmpty && !pageTitles.contains(entry.title)) {
      pageTitles.add(entry.title);
    }
  }
  return titles.keys
      .sorted((a, b) => a.compareTo(b))
      .map(
        (page) => ScoreBookmark(
          page: page,
          label: titles[page]!.isEmpty ? null : titles[page]!.join(" / "),
        ),
      )
      .toList();
}
