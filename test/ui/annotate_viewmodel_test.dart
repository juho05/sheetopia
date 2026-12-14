/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';
import 'dart:math';
import 'dart:ui';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sheetopia/data/repositories/logger/log.dart';
import 'package:sheetopia/data/repositories/logger/log_repository.dart';
import 'package:sheetopia/data/repositories/scores/scores_repository.dart';
import 'package:sheetopia/data/repositories/scores/stroke.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/data/services/database/scores_table.dart';
import 'package:sheetopia/data/services/pdf_validation_service.dart';
import 'package:sheetopia/data/services/thumbnail_service.dart';
import 'package:sheetopia/ui/annotate/annotate_viewmodel.dart';
import 'package:sheetopia/ui/score/page_region.dart';

const _scoreId = 'score-1';

class _BlockingRepo extends Fake implements ScoresRepository {
  final write = Completer<void>();

  @override
  Future<Map<int, List<Stroke>>> getAnnotations(String scoreId) async => {};

  @override
  Future<void> saveAnnotations(String scoreId, Map<int, List<Stroke>> pages) =>
      write.future;
}

class _FailingOnceRepo extends Fake implements ScoresRepository {
  final saved = <Map<int, List<Stroke>>>[];
  var _failed = false;

  @override
  Future<Map<int, List<Stroke>>> getAnnotations(String scoreId) async => {};

  @override
  Future<void> saveAnnotations(
    String scoreId,
    Map<int, List<Stroke>> pages,
  ) async {
    if (!_failed) {
      _failed = true;
      throw StateError("disk full");
    }
    saved.add(pages);
  }
}

class _RecordingRepo extends Fake implements ScoresRepository {
  final load = Completer<Map<int, List<Stroke>>>();
  final saved = <Map<int, List<Stroke>>>[];

  @override
  Future<Map<int, List<Stroke>>> getAnnotations(String scoreId) => load.future;

  @override
  Future<void> saveAnnotations(
    String scoreId,
    Map<int, List<Stroke>> pages,
  ) async => saved.add(pages);
}

const _aspect = 1.4;

StrokePoint _p(double x, double y) => StrokePoint(x: x, y: y, pressure: 0.5);

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  Log.init(LogRepository());
  TestWidgetsFlutterBinding.ensureInitialized();

  late Database db;
  late ScoresRepository repo;
  late AnnotateViewModel viewModel;

  setUp(() async {
    db = Database(NativeDatabase.memory());
    await db.customStatement("PRAGMA foreign_keys = ON");
    repo = ScoresRepository(
      db: db,
      thumbnailService: ThumbnailService(),
      pdfValidationService: const PdfValidationService(),
    );
    await db.managers.scoresTable.create(
      (o) => o(
        id: _scoreId,
        title: "Title",
        searchText: " title ",
        fileDownloaded: false,
        fileType: FileType.pdf,
      ),
    );
    viewModel = AnnotateViewModel(repo: repo, scoreId: _scoreId);
    await pumpEventQueue();
  });

  tearDown(() async {
    viewModel.dispose();
    await db.close();
  });

  void draw(int page, List<Offset> points) {
    viewModel.startStroke(page, _p(points.first.dx, points.first.dy), _aspect);
    for (final point in points.skip(1)) {
      viewModel.appendPoint(_p(point.dx, point.dy), _aspect);
    }
    viewModel.endStroke();
  }

  // A square lasso, drawn edge by edge so the samples clear the decimation
  // threshold.
  void lassoRect(int page, Rect rect) {
    viewModel.setLasso();
    final corners = [
      rect.topLeft,
      rect.topRight,
      rect.bottomRight,
      rect.bottomLeft,
    ];
    viewModel.startStroke(
      page,
      _p(corners.first.dx, corners.first.dy),
      _aspect,
    );
    for (var i = 1; i <= corners.length; i++) {
      final from = corners[i - 1];
      final to = corners[i % corners.length];
      for (var s = 1; s <= 10; s++) {
        final t = s / 10;
        viewModel.appendPoint(
          _p(from.dx + (to.dx - from.dx) * t, from.dy + (to.dy - from.dy) * t),
          _aspect,
        );
      }
    }
    viewModel.endStroke();
  }

  void drag(int page, Offset from, Offset to) {
    viewModel.startStroke(page, _p(from.dx, from.dy), _aspect);
    viewModel.appendPoint(_p(to.dx, to.dy), _aspect);
    viewModel.endStroke();
  }

  group('visible part of a cropped page', () {
    const visible = Rect.fromLTRB(0.2, 0.2, 0.8, 0.8);

    setUp(() => viewModel.pageBounds = (_) => visible);

    test('a selection cannot be dragged out of it', () {
      draw(0, const [Offset(0.5, 0.5), Offset(0.55, 0.55)]);
      viewModel.setLasso();
      lassoRect(0, const Rect.fromLTRB(0.4, 0.4, 0.65, 0.65));
      expect(viewModel.hasSelection, isTrue);

      drag(0, const Offset(0.5, 0.5), const Offset(1, 1));

      final outline = viewModel.strokesFor(0).single.outline;
      for (var i = 0; i + 1 < outline.length; i += 2) {
        expect(outline[i], lessThanOrEqualTo(visible.right + 1e-6));
        expect(outline[i + 1], lessThanOrEqualTo(visible.bottom + 1e-6));
      }
    });

    test('the whole pen stays inside of it', () {
      viewModel.setWidthFraction(1);
      draw(0, const [
        Offset(0.1, 0.1),
        Offset(0.1, 0.5),
        Offset(0.5, 0.95),
        Offset(0.95, 0.95),
      ]);

      final box = strokesBounds(viewModel.strokesFor(0))!;
      expect(box.left, greaterThanOrEqualTo(visible.left - 1e-3));
      expect(box.top, greaterThanOrEqualTo(visible.top - 1e-3));
      expect(box.right, lessThanOrEqualTo(visible.right + 1e-3));
      expect(box.bottom, lessThanOrEqualTo(visible.bottom + 1e-3));
    });

    test('the pen is not limited by an uncropped page edge', () {
      viewModel.pageBounds = (_) => fullPageRegion;
      viewModel.setWidthFraction(1);
      draw(0, const [Offset(0, 0.5), Offset(0.3, 0.5)]);

      expect(strokesBounds(viewModel.strokesFor(0))!.left, lessThan(0));
    });

    test('a paste lands inside of it', () {
      viewModel.pageBounds = null;
      draw(0, const [Offset(0.02, 0.02), Offset(0.05, 0.05)]);
      viewModel.setLasso();
      lassoRect(0, const Rect.fromLTRB(0.0, 0.0, 0.1, 0.1));
      viewModel.copySelection();
      viewModel.clearSelection();

      viewModel.pageBounds = (_) => visible;
      viewModel.pasteInto(1);

      final outline = viewModel.strokesFor(1).single.outline;
      for (var i = 0; i + 1 < outline.length; i += 2) {
        expect(outline[i], greaterThanOrEqualTo(visible.left - 1e-6));
        expect(outline[i + 1], greaterThanOrEqualTo(visible.top - 1e-6));
      }
    });
  });

  group('lasso selection', () {
    test('selects only the strokes it encloses', () {
      draw(0, const [Offset(0.3, 0.3), Offset(0.4, 0.4)]);
      draw(0, const [Offset(0.8, 0.8), Offset(0.9, 0.9)]);

      lassoRect(0, const Rect.fromLTRB(0.2, 0.2, 0.5, 0.5));

      expect(viewModel.hasSelection, isTrue);
      expect(viewModel.selectionFor(0)!.strokes.length, 1);
      expect(
        viewModel.selectionFor(0)!.strokes.first.bounds.minX,
        closeTo(0.3, 0.02),
      );
    });

    test('a lasso around nothing leaves no selection', () {
      draw(0, const [Offset(0.3, 0.3), Offset(0.4, 0.4)]);
      lassoRect(0, const Rect.fromLTRB(0.6, 0.6, 0.9, 0.9));
      expect(viewModel.hasSelection, isFalse);
    });

    test('a tap is not a lasso', () {
      draw(0, const [Offset(0.3, 0.3), Offset(0.4, 0.4)]);
      viewModel.setLasso();
      viewModel.startStroke(0, _p(0.35, 0.35), _aspect);
      viewModel.endStroke();
      expect(viewModel.hasSelection, isFalse);
    });

    test('a lasso ended as a tap selects nothing', () {
      draw(0, const [Offset(0.3, 0.3), Offset(0.4, 0.4)]);
      viewModel.setLasso();
      viewModel.startStroke(0, _p(0.2, 0.2), _aspect);
      viewModel.appendPoint(_p(0.5, 0.2), _aspect);
      viewModel.appendPoint(_p(0.5, 0.5), _aspect);
      viewModel.appendPoint(_p(0.2, 0.5), _aspect);
      viewModel.endStroke(isTap: true);
      expect(viewModel.hasSelection, isFalse);
    });

    test('a lasso on another page replaces the selection', () {
      draw(0, const [Offset(0.3, 0.3), Offset(0.4, 0.4)]);
      draw(1, const [Offset(0.3, 0.3), Offset(0.4, 0.4)]);

      lassoRect(0, const Rect.fromLTRB(0.2, 0.2, 0.5, 0.5));
      expect(viewModel.selectionFor(0), isNotNull);

      lassoRect(1, const Rect.fromLTRB(0.2, 0.2, 0.5, 0.5));
      expect(viewModel.selectionFor(0), isNull);
      expect(viewModel.selectionFor(1), isNotNull);
    });

    test('switching tool clears the selection', () {
      draw(0, const [Offset(0.3, 0.3), Offset(0.4, 0.4)]);
      lassoRect(0, const Rect.fromLTRB(0.2, 0.2, 0.5, 0.5));
      viewModel.setColor(AnnotateViewModel.blue);
      expect(viewModel.hasSelection, isFalse);
      expect(viewModel.tool, AnnotateTool.pen);
    });
  });

  group('pen type', () {
    test('color and width are kept per pen type', () {
      expect(viewModel.penType, PenType.pen);
      viewModel.setColor(AnnotateViewModel.blue);
      viewModel.setWidthFraction(0);

      viewModel.togglePenType();
      expect(viewModel.penType, PenType.marker);
      expect(viewModel.colorValue, AnnotateViewModel.markerYellow);
      expect(viewModel.width, AnnotateViewModel.defaultMarkerWidth);
      viewModel.setColor(AnnotateViewModel.markerPink);
      viewModel.setWidthFraction(1);

      viewModel.togglePenType();
      expect(viewModel.colorValue, AnnotateViewModel.blue);
      expect(viewModel.width, closeTo(AnnotateViewModel.minWidth, 1e-9));

      viewModel.togglePenType();
      expect(viewModel.colorValue, AnnotateViewModel.markerPink);
      expect(viewModel.width, closeTo(AnnotateViewModel.maxWidth, 1e-9));
    });

    test('toggling leaves the eraser', () {
      viewModel.setEraser();
      viewModel.togglePenType();
      expect(viewModel.tool, AnnotateTool.pen);
    });
  });

  group('second pointer', () {
    final stylus = Object();
    final finger = Object();

    void appendLine(Offset from, Offset to) {
      for (var s = 1; s <= 10; s++) {
        final t = s / 10;
        viewModel.appendPoint(
          _p(from.dx + (to.dx - from.dx) * t, from.dy + (to.dy - from.dy) * t),
          _aspect,
        );
      }
    }

    test('a finger is ignored while a stylus draws', () {
      expect(
        viewModel.startStroke(
          0,
          _p(0.1, 0.1),
          _aspect,
          isStylus: true,
          owner: stylus,
        ),
        isTrue,
      );
      expect(
        viewModel.startStroke(
          1,
          _p(0.5, 0.5),
          _aspect,
          isTouch: true,
          owner: finger,
        ),
        isFalse,
      );
      expect(viewModel.ownsStroke(stylus), isTrue);
      expect(viewModel.ownsStroke(finger), isFalse);
      appendLine(const Offset(0.1, 0.1), const Offset(0.4, 0.1));
      viewModel.endStroke();

      expect(viewModel.pages[0], hasLength(1));
      expect(viewModel.pages[1] ?? const [], isEmpty);
    });

    test('a stylus takes over from a finger', () {
      viewModel.startStroke(
        1,
        _p(0.5, 0.5),
        _aspect,
        isTouch: true,
        owner: finger,
      );
      appendLine(const Offset(0.5, 0.5), const Offset(0.8, 0.5));
      expect(
        viewModel.startStroke(
          0,
          _p(0.1, 0.1),
          _aspect,
          isStylus: true,
          owner: stylus,
        ),
        isTrue,
      );
      expect(viewModel.ownsStroke(finger), isFalse);
      appendLine(const Offset(0.1, 0.1), const Offset(0.4, 0.1));
      viewModel.endStroke();

      expect(viewModel.pages[0], hasLength(1));
      expect(viewModel.pages[1] ?? const [], isEmpty);
    });

    test('the first finger keeps the stroke', () {
      final other = Object();
      viewModel.startStroke(
        0,
        _p(0.1, 0.1),
        _aspect,
        isTouch: true,
        owner: finger,
      );
      expect(
        viewModel.startStroke(
          1,
          _p(0.5, 0.5),
          _aspect,
          isTouch: true,
          owner: other,
        ),
        isFalse,
      );
      expect(viewModel.ownsStroke(finger), isTrue);
    });

    test('a new stroke starts once the previous one ended', () {
      draw(0, const [Offset(0.1, 0.1), Offset(0.4, 0.1)]);
      expect(
        viewModel.startStroke(
          1,
          _p(0.5, 0.5),
          _aspect,
          isTouch: true,
          owner: finger,
        ),
        isTrue,
      );
    });
  });

  group('move', () {
    test('shifts the strokes and keeps their z-order', () {
      draw(0, const [Offset(0.3, 0.3), Offset(0.4, 0.4)]);
      draw(0, const [Offset(0.31, 0.31), Offset(0.41, 0.41)]);
      final second = viewModel.strokesFor(0)[1];

      lassoRect(0, const Rect.fromLTRB(0.28, 0.28, 0.45, 0.45));
      expect(viewModel.selectionFor(0)!.strokes.length, 2);

      drag(0, const Offset(0.35, 0.35), const Offset(0.45, 0.35));

      final moved = viewModel.strokesFor(0);
      expect(moved.length, 2);
      expect(moved[1].bounds.minX, closeTo(second.bounds.minX + 0.1, 1e-4));
      expect(moved[1].bounds.minY, closeTo(second.bounds.minY, 1e-4));
      // The selection survives the commit, zeroed, ready for another drag.
      expect(viewModel.dragOffset.value, Offset.zero);
      expect(
        identical(viewModel.selectionFor(0)!.strokes[1], moved[1]),
        isTrue,
      );
    });

    test('undo restores the originals in place, redo re-applies', () {
      draw(0, const [Offset(0.3, 0.3), Offset(0.4, 0.4)]);
      final before = viewModel.strokesFor(0).first;

      lassoRect(0, const Rect.fromLTRB(0.2, 0.2, 0.5, 0.5));
      drag(0, const Offset(0.35, 0.35), const Offset(0.45, 0.35));
      final after = viewModel.strokesFor(0).first;
      expect(identical(after, before), isFalse);

      viewModel.undo();
      expect(identical(viewModel.strokesFor(0).first, before), isTrue);
      expect(viewModel.hasSelection, isFalse);

      viewModel.redo();
      expect(identical(viewModel.strokesFor(0).first, after), isTrue);
    });

    test('a tap inside the selection commits nothing', () {
      draw(0, const [Offset(0.3, 0.3), Offset(0.4, 0.4)]);
      lassoRect(0, const Rect.fromLTRB(0.2, 0.2, 0.5, 0.5));
      final undoDepth = viewModel.canUndo;
      final stroke = viewModel.strokesFor(0).first;

      drag(0, const Offset(0.35, 0.35), const Offset(0.35, 0.35));

      expect(viewModel.canUndo, undoDepth);
      expect(identical(viewModel.strokesFor(0).first, stroke), isTrue);
      expect(viewModel.hasSelection, isTrue);
    });

    test('a pointer down outside the selection deselects', () {
      draw(0, const [Offset(0.3, 0.3), Offset(0.4, 0.4)]);
      lassoRect(0, const Rect.fromLTRB(0.2, 0.2, 0.5, 0.5));

      viewModel.startStroke(0, _p(0.9, 0.9), _aspect);
      expect(viewModel.hasSelection, isFalse);
      viewModel.endStroke();
    });

    test('a drag cannot push the strokes off the page', () {
      draw(0, const [Offset(0.3, 0.3), Offset(0.4, 0.4)]);
      lassoRect(0, const Rect.fromLTRB(0.2, 0.2, 0.5, 0.5));

      viewModel.startStroke(0, _p(0.35, 0.35), _aspect);
      viewModel.appendPoint(_p(1.0, 1.0), _aspect);
      final offset = viewModel.dragOffset.value;
      viewModel.endStroke();

      expect(offset.dx, lessThan(0.65));
      expect(offset.dy, lessThan(0.65));

      final moved = viewModel.strokesFor(0).first;
      final outline = moved.outline;
      for (var i = 0; i + 1 < outline.length; i += 2) {
        expect(outline[i], lessThanOrEqualTo(1.0));
        expect(outline[i + 1], lessThanOrEqualTo(1.0));
      }
      // Still flush against the edge, not held back short of it.
      expect(moved.bounds.maxX, closeTo(1 - moved.width / 2, 0.01));
    });
  });

  group('delete', () {
    test('undo restores the strokes at their original indices', () {
      draw(0, const [Offset(0.1, 0.1), Offset(0.15, 0.15)]);
      draw(0, const [Offset(0.3, 0.3), Offset(0.35, 0.35)]);
      draw(0, const [Offset(0.6, 0.6), Offset(0.65, 0.65)]);
      final original = List.of(viewModel.strokesFor(0));

      lassoRect(0, const Rect.fromLTRB(0.25, 0.25, 0.45, 0.45));
      viewModel.deleteSelection();

      final remaining = viewModel.strokesFor(0);
      expect(remaining.length, 2);
      expect(identical(remaining[0], original[0]), isTrue);
      expect(identical(remaining[1], original[2]), isTrue);
      expect(viewModel.hasSelection, isFalse);

      viewModel.undo();
      final restored = viewModel.strokesFor(0);
      expect(restored.length, 3);
      for (var i = 0; i < 3; i++) {
        expect(identical(restored[i], original[i]), isTrue);
      }
    });
  });

  group('clipboard', () {
    setUp(() => viewModel.pageAspect = (_) => _aspect);

    test('cut removes from the source page and paste adds to the target', () {
      draw(0, const [Offset(0.3, 0.3), Offset(0.4, 0.4)]);
      lassoRect(0, const Rect.fromLTRB(0.2, 0.2, 0.5, 0.5));

      viewModel.cutSelection();
      expect(viewModel.strokesFor(0), isEmpty);
      expect(viewModel.canPaste, isTrue);

      viewModel.pasteInto(2);
      final pasted = viewModel.strokesFor(2);
      expect(pasted.length, 1);
      // Same page shape, so the paste is verbatim.
      expect(pasted.first.bounds.minX, closeTo(0.3, 0.02));
      expect(viewModel.selectionFor(2)!.strokes.length, 1);
    });

    test('copy leaves the page and the selection alone', () {
      draw(0, const [Offset(0.3, 0.3), Offset(0.4, 0.4)]);
      lassoRect(0, const Rect.fromLTRB(0.2, 0.2, 0.5, 0.5));
      final undoable = viewModel.canUndo;

      viewModel.copySelection();
      expect(viewModel.strokesFor(0).length, 1);
      expect(viewModel.hasSelection, isTrue);
      expect(viewModel.canUndo, undoable);
    });

    test('copy then paste on the same page duplicates, nudged', () {
      draw(0, const [Offset(0.3, 0.3), Offset(0.4, 0.4)]);
      lassoRect(0, const Rect.fromLTRB(0.2, 0.2, 0.5, 0.5));
      final source = viewModel.strokesFor(0).first;

      viewModel.copySelection();
      viewModel.pasteInto(0);

      final strokes = viewModel.strokesFor(0);
      expect(strokes.length, 2);
      expect(identical(strokes[1], source), isFalse);
      expect(strokes[1].bounds.minX, greaterThan(source.bounds.minX));
    });

    test('a copy pasted at the edge of the visible part still moves', () {
      draw(0, const [Offset(0.3, 0.3), Offset(0.4, 0.4)]);
      lassoRect(0, const Rect.fromLTRB(0.2, 0.2, 0.5, 0.5));
      final box = strokesBounds(viewModel.strokesFor(0))!;

      viewModel.copySelection();
      viewModel.pageBounds = (_) => Rect.fromLTRB(0, 0, box.right, box.bottom);
      viewModel.pasteInto(0);

      final pasted = strokesBounds([viewModel.strokesFor(0)[1]])!;
      expect(pasted.left, lessThan(box.left));
      expect(pasted.top, lessThan(box.top));
      expect(pasted.right, lessThanOrEqualTo(box.right));
      expect(pasted.bottom, lessThanOrEqualTo(box.bottom));
    });

    test('pasting twice stacks the copies apart', () {
      draw(0, const [Offset(0.3, 0.3), Offset(0.4, 0.4)]);
      lassoRect(0, const Rect.fromLTRB(0.2, 0.2, 0.5, 0.5));
      viewModel.cutSelection();

      viewModel.pasteInto(1);
      viewModel.pasteInto(1);

      final strokes = viewModel.strokesFor(1);
      expect(strokes.length, 2);
      expect(strokes[1].bounds.minX, greaterThan(strokes[0].bounds.minX));
    });

    test('one paste is one undo step', () {
      draw(0, const [Offset(0.3, 0.3), Offset(0.4, 0.4)]);
      draw(0, const [Offset(0.32, 0.32), Offset(0.42, 0.42)]);
      lassoRect(0, const Rect.fromLTRB(0.25, 0.25, 0.5, 0.5));
      viewModel.copySelection();

      viewModel.pasteInto(1);
      expect(viewModel.strokesFor(1).length, 2);

      viewModel.undo();
      expect(viewModel.strokesFor(1), isEmpty);

      viewModel.redo();
      expect(viewModel.strokesFor(1).length, 2);
    });

    test('clearAll wipes the pages but keeps the clipboard', () {
      draw(0, const [Offset(0.3, 0.3), Offset(0.4, 0.4)]);
      lassoRect(0, const Rect.fromLTRB(0.2, 0.2, 0.5, 0.5));
      viewModel.cutSelection();

      viewModel.clearAll();
      expect(viewModel.hasAnnotations, isFalse);
      expect(viewModel.canPaste, isTrue);

      viewModel.pasteInto(0);
      expect(viewModel.strokesFor(0).length, 1);
    });

    test('a taller target page compresses the paste', () {
      draw(0, const [Offset(0.2, 0.2), Offset(0.2, 0.6)]);
      lassoRect(0, const Rect.fromLTRB(0.1, 0.1, 0.5, 0.7));
      viewModel.copySelection();

      viewModel.pageAspect = (page) => page == 1 ? _aspect * 2 : _aspect;
      viewModel.pasteInto(1);

      final source = viewModel.strokesFor(0).first.bounds;
      final pasted = viewModel.strokesFor(1).first.bounds;
      expect(
        pasted.maxY - pasted.minY,
        closeTo((source.maxY - source.minY) / 2, 1e-3),
      );
      expect(viewModel.strokesFor(1).first.width, closeTo(0.004 / 2, 1e-6));
    });
  });

  group('snap to shape', () {
    void trace(List<Offset> corners) {
      viewModel.startStroke(0, _p(corners.first.dx, corners.first.dy), _aspect);
      for (var i = 1; i < corners.length; i++) {
        for (var s = 1; s <= 10; s++) {
          final at = Offset.lerp(corners[i - 1], corners[i], s / 10)!;
          viewModel.appendPoint(_p(at.dx, at.dy), _aspect);
        }
      }
    }

    void traceRect() => trace(const [
      Offset(0.3, 0.3),
      Offset(0.6, 0.3),
      Offset(0.6, 0.5),
      Offset(0.3, 0.5),
      Offset(0.3, 0.32),
    ]);

    test('a held line runs straight from its start to the pointer', () {
      trace(const [Offset(0.2, 0.2), Offset(0.4, 0.33), Offset(0.6, 0.5)]);
      expect(viewModel.snapToShape(pageWidth: 1000), isTrue);
      viewModel.endStroke();

      final points = viewModel.strokesFor(0).single.points;
      expect(points.first.x, 0.2);
      expect(points.first.y, 0.2);
      expect(points.last.x, 0.6);
      expect(points.last.y, 0.5);
      for (final p in points) {
        expect((p.y - 0.2) / 0.3, closeTo((p.x - 0.2) / 0.4, 1e-4));
      }
    });

    test('the pointer keeps moving the end of a snapped line', () {
      trace(const [Offset(0.2, 0.2), Offset(0.6, 0.5)]);
      viewModel.snapToShape(pageWidth: 1000);
      viewModel.appendPoint(_p(0.7, 0.8), _aspect);
      viewModel.endStroke();

      final points = viewModel.strokesFor(0).single.points;
      expect(points.first.x, 0.2);
      expect(points.last.x, 0.7);
      expect(points.last.y, 0.8);
    });

    test('a nearly horizontal line becomes horizontal', () {
      trace(const [Offset(0.2, 0.2), Offset(0.6, 0.5)]);
      viewModel.snapToShape(pageWidth: 1000);
      viewModel.appendPoint(_p(0.7, 0.203), _aspect);
      viewModel.endStroke();

      final points = viewModel.strokesFor(0).single.points;
      expect(points.last.x, 0.7);
      expect(points.every((p) => p.y == 0.2), isTrue);
    });

    test('a held rectangle takes the bounds of the stroke', () {
      traceRect();
      expect(viewModel.snapToShape(pageWidth: 1000), isTrue);
      viewModel.endStroke();

      final bounds = viewModel.strokesFor(0).single.bounds;
      expect(bounds.minX, closeTo(0.3, 0.005));
      expect(bounds.minY, closeTo(0.3, 0.005));
      expect(bounds.maxX, closeTo(0.6, 0.005));
      expect(bounds.maxY, closeTo(0.5, 0.005));
    });

    test('the pointer drags the nearest corner without a jump', () {
      traceRect();
      viewModel.snapToShape(pageWidth: 1000);
      viewModel.appendPoint(_p(0.2, 0.22), _aspect);
      viewModel.endStroke();

      final bounds = viewModel.strokesFor(0).single.bounds;
      expect(bounds.minX, closeTo(0.2, 0.005));
      expect(bounds.minY, closeTo(0.2, 0.005));
      expect(bounds.maxX, closeTo(0.6, 0.005));
      expect(bounds.maxY, closeTo(0.5, 0.005));
    });

    test('a corner dragged past the fixed one flips the shape', () {
      traceRect();
      viewModel.snapToShape(pageWidth: 1000);
      viewModel.appendPoint(_p(0.8, 0.72), _aspect);
      viewModel.endStroke();

      final bounds = viewModel.strokesFor(0).single.bounds;
      expect(bounds.minX, closeTo(0.6, 0.005));
      expect(bounds.minY, closeTo(0.5, 0.005));
      expect(bounds.maxX, closeTo(0.8, 0.005));
      expect(bounds.maxY, closeTo(0.7, 0.005));
    });

    test('an ellipse is resized by its bounding box', () {
      viewModel.startStroke(0, _p(0.6, 0.4), _aspect);
      for (var i = 1; i <= 58; i++) {
        final a = 2 * pi * i / 60;
        viewModel.appendPoint(
          _p(0.4 + 0.2 * cos(a), 0.4 + 0.1 * sin(a)),
          _aspect,
        );
      }
      expect(viewModel.snapToShape(pageWidth: 1000), isTrue);
      viewModel.endStroke();

      final stroke = viewModel.strokesFor(0).single;
      expect(stroke.bounds.minX, closeTo(0.2, 0.01));
      expect(stroke.bounds.maxX, closeTo(0.6, 0.01));
      expect(stroke.bounds.minY, closeTo(0.3, 0.01));
      expect(stroke.bounds.maxY, closeTo(0.5, 0.01));
      final center = Offset(
        (stroke.bounds.minX + stroke.bounds.maxX) / 2,
        (stroke.bounds.minY + stroke.bounds.maxY) / 2,
      );
      final rx = (stroke.bounds.maxX - stroke.bounds.minX) / 2;
      final ry = (stroke.bounds.maxY - stroke.bounds.minY) / 2;
      for (final p in stroke.points) {
        final x = (p.x - center.dx) / rx;
        final y = (p.y - center.dy) / ry;
        expect(x * x + y * y, closeTo(1, 0.01));
      }
    });

    test('an unrecognized stroke stays as drawn', () {
      trace(const [Offset(0.2, 0.2), Offset(0.5, 0.2), Offset(0.5, 0.5)]);
      expect(viewModel.snapToShape(pageWidth: 1000), isFalse);
      viewModel.appendPoint(_p(0.2, 0.5), _aspect);
      viewModel.endStroke();

      final bounds = viewModel.strokesFor(0).single.bounds;
      expect(bounds.minX, closeTo(0.2, 0.005));
      expect(bounds.maxY, closeTo(0.5, 0.005));
    });

    test('only a pen stroke in progress can snap', () {
      expect(viewModel.snapToShape(pageWidth: 1000), isFalse);

      draw(0, const [Offset(0.2, 0.2), Offset(0.6, 0.5)]);
      viewModel.setEraser();
      viewModel.startStroke(0, _p(0.8, 0.8), _aspect);
      viewModel.appendPoint(_p(0.9, 0.9), _aspect);
      expect(viewModel.snapToShape(pageWidth: 1000), isFalse);
      viewModel.endStroke();

      viewModel.setLasso();
      viewModel.startStroke(0, _p(0.8, 0.8), _aspect);
      viewModel.appendPoint(_p(0.9, 0.9), _aspect);
      expect(viewModel.snapToShape(pageWidth: 1000), isFalse);
      viewModel.endStroke();
      expect(viewModel.strokesFor(0), hasLength(1));
    });

    test('a snapped shape is one undo step and the next stroke is free', () {
      traceRect();
      viewModel.snapToShape(pageWidth: 1000);
      viewModel.endStroke();
      trace(const [Offset(0.1, 0.8), Offset(0.3, 0.9), Offset(0.1, 0.9)]);
      viewModel.endStroke();
      expect(viewModel.strokesFor(0), hasLength(2));
      expect(viewModel.strokesFor(0).last.bounds.maxX, closeTo(0.3, 0.005));

      viewModel.undo();
      viewModel.undo();
      expect(viewModel.strokesFor(0), isEmpty);
    });
  });

  test('a move survives a save/reload round trip', () async {
    draw(0, const [Offset(0.3, 0.3), Offset(0.4, 0.4)]);
    lassoRect(0, const Rect.fromLTRB(0.2, 0.2, 0.5, 0.5));
    drag(0, const Offset(0.35, 0.35), const Offset(0.45, 0.35));
    final moved = viewModel.strokesFor(0).first.bounds;

    await viewModel.saveAll();

    final reloaded = AnnotateViewModel(repo: repo, scoreId: _scoreId);
    await pumpEventQueue();
    expect(reloaded.strokesFor(0).first.bounds.minX, closeTo(moved.minX, 1e-5));
    reloaded.dispose();
  });

  test(
    "strokes on spill pages are saved to the following score only",
    () async {
      await db.managers.scoresTable.create(
        (o) => o(
          id: "next",
          title: "Next",
          searchText: " next ",
          fileDownloaded: false,
          fileType: FileType.pdf,
        ),
      );
      viewModel.dispose();
      viewModel = AnnotateViewModel(
        repo: repo,
        scoreId: _scoreId,
        spillScoreId: "next",
      );
      await pumpEventQueue();
      final updated = <String>{};
      final sub = repo.updatedScoreIds.listen(updated.addAll);

      draw(AnnotateViewModel.spillBase + 2, const [
        Offset(0.3, 0.3),
        Offset(0.4, 0.4),
      ]);
      await viewModel.saveAll();
      await pumpEventQueue();

      expect(updated, {"next"});
      expect((await repo.getAnnotations("next"))[2], hasLength(1));
      expect(await repo.getAnnotations(_scoreId), isEmpty);

      viewModel.clearAll();
      expect(viewModel.spillPages[2], hasLength(1));
      await sub.cancel();
    },
  );

  testWidgets("a stroke is saved after the save delay without leaving", (
    tester,
  ) async {
    final recording = _RecordingRepo();
    viewModel.dispose();
    viewModel = AnnotateViewModel(repo: recording, scoreId: _scoreId);
    draw(0, const [Offset(0.3, 0.3), Offset(0.4, 0.4)]);

    await tester.pump(AnnotateViewModel.saveDelay ~/ 2);
    expect(recording.saved, isEmpty);
    await tester.pump(AnnotateViewModel.saveDelay);

    expect(recording.saved.single[0], hasLength(1));
  });

  testWidgets("clearAll saves without waiting for the save delay", (
    tester,
  ) async {
    final recording = _RecordingRepo();
    viewModel.dispose();
    viewModel = AnnotateViewModel(repo: recording, scoreId: _scoreId);
    draw(0, const [Offset(0.3, 0.3), Offset(0.4, 0.4)]);
    await tester.pump(AnnotateViewModel.saveDelay);
    recording.saved.clear();

    viewModel.clearAll();
    await tester.pump();

    expect(recording.saved.single, isEmpty);
  });

  testWidgets("erasing waits for the gesture to end before saving", (
    tester,
  ) async {
    final recording = _RecordingRepo();
    viewModel.dispose();
    viewModel = AnnotateViewModel(repo: recording, scoreId: _scoreId);
    draw(0, const [Offset(0.3, 0.3), Offset(0.4, 0.4)]);
    await tester.pump(AnnotateViewModel.saveDelay);
    recording.saved.clear();

    viewModel.setEraser();
    viewModel.startStroke(0, _p(0.3, 0.4), _aspect);
    viewModel.appendPoint(_p(0.4, 0.3), _aspect);
    expect(viewModel.strokesFor(0), isEmpty);
    await tester.pump(AnnotateViewModel.saveDelay * 2);
    expect(recording.saved, isEmpty);

    viewModel.endStroke();
    await tester.pump(AnnotateViewModel.saveDelay);
    expect(recording.saved.single[0], isEmpty);
  });

  test("strokes drawn while loading are saved with the loaded ones", () async {
    draw(0, const [Offset(0.3, 0.3), Offset(0.4, 0.4)]);
    final loadedStroke = viewModel.strokesFor(0).single;
    final recording = _RecordingRepo();
    viewModel.dispose();
    viewModel = AnnotateViewModel(repo: recording, scoreId: _scoreId);

    draw(0, const [Offset(0.5, 0.5), Offset(0.6, 0.6)]);
    await viewModel.saveAll();
    expect(recording.saved.single[0], hasLength(1));

    recording.load.complete({
      0: [loadedStroke],
    });
    await pumpEventQueue();
    await viewModel.saveAll();

    expect(recording.saved.last[0], hasLength(2));
    expect(recording.saved.last[0]!.first, same(loadedStroke));
  });

  test("a stroke is saved before the app exits", () async {
    draw(0, const [Offset(0.3, 0.3), Offset(0.4, 0.4)]);

    final response = await WidgetsBinding.instance.handleRequestAppExit();

    expect(response, AppExitResponse.exit);
    expect((await repo.getAnnotations(_scoreId))[0], hasLength(1));
  });

  test("a failed save is retried by the next one", () async {
    final failing = _FailingOnceRepo();
    viewModel.dispose();
    viewModel = AnnotateViewModel(repo: failing, scoreId: _scoreId);
    draw(0, const [Offset(0.3, 0.3), Offset(0.4, 0.4)]);

    await viewModel.saveAll();
    expect(failing.saved, isEmpty);

    await viewModel.saveAll();
    expect(failing.saved.single[0], hasLength(1));
  });

  test("the app exits even if the save fails", () async {
    viewModel.dispose();
    viewModel = AnnotateViewModel(repo: _FailingOnceRepo(), scoreId: _scoreId);
    draw(0, const [Offset(0.3, 0.3), Offset(0.4, 0.4)]);

    final response = await WidgetsBinding.instance.handleRequestAppExit();

    expect(response, AppExitResponse.exit);
  });

  test("a save without changes waits for the running one", () async {
    final blocking = _BlockingRepo();
    viewModel.dispose();
    viewModel = AnnotateViewModel(repo: blocking, scoreId: _scoreId);
    draw(0, const [Offset(0.3, 0.3), Offset(0.4, 0.4)]);
    unawaited(viewModel.saveAll());

    var done = false;
    unawaited(viewModel.saveAll().then((_) => done = true));
    await pumpEventQueue();
    expect(done, isFalse);

    blocking.write.complete();
    await pumpEventQueue();
    expect(done, isTrue);
  });
}
