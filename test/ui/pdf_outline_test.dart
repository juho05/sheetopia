/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:sheetopia/data/repositories/scores/score_bookmark.dart';
import 'package:sheetopia/ui/score/pdf_outline.dart';

PdfOutlineNode node(
  String title,
  int? pageNumber, [
  List<PdfOutlineNode> children = const [],
]) => PdfOutlineNode(
  title: title,
  dest: pageNumber == null
      ? null
      : PdfDest(pageNumber, PdfDestCommand.xyz, null),
  children: children,
);

void main() {
  test("the outline is flattened in reading order with depths", () {
    final entries = flattenOutline([
      node("Book I", 1, [
        node("Prelude", 1),
        node("Fugue", 3, [node("Stretto", 4)]),
      ]),
      node("Book II", 5),
    ], 5);

    expect(entries, const [
      OutlineEntry(title: "Book I", page: 0, depth: 0),
      OutlineEntry(title: "Prelude", page: 0, depth: 1),
      OutlineEntry(title: "Fugue", page: 2, depth: 1),
      OutlineEntry(title: "Stretto", page: 3, depth: 2),
      OutlineEntry(title: "Book II", page: 4, depth: 0),
    ]);
  });

  test("entries without a valid page are dropped but keep children", () {
    final entries = flattenOutline([
      node("Part", null, [node("Song", 2)]),
      node("Missing", 0),
      node("Beyond", 9),
    ], 3);

    expect(entries, const [OutlineEntry(title: "Song", page: 1, depth: 0)]);
  });

  test("titles have their whitespace collapsed", () {
    final entries = flattenOutline([node("  Ave\n\tMaria ", 1)], 1);

    expect(entries.single.title, "Ave Maria");
  });

  test("entries on one page are joined into one bookmark", () {
    final bookmarks = outlineBookmarks(const [
      OutlineEntry(title: "Coda", page: 4, depth: 0),
      OutlineEntry(title: "Book I", page: 0, depth: 0),
      OutlineEntry(title: "Prelude", page: 0, depth: 1),
      OutlineEntry(title: "Prelude", page: 0, depth: 1),
      OutlineEntry(title: "", page: 2, depth: 0),
      OutlineEntry(title: "", page: 4, depth: 0),
    ]);

    expect(bookmarks, const [
      ScoreBookmark(page: 0, label: "Book I / Prelude"),
      ScoreBookmark(page: 2),
      ScoreBookmark(page: 4, label: "Coda"),
    ]);
  });
}
