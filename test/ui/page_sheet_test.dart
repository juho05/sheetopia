/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:provider/provider.dart';
import 'package:sheetopia/data/repositories/keyvalue/key_value_repository.dart';
import 'package:sheetopia/data/repositories/logger/log.dart';
import 'package:sheetopia/data/repositories/logger/log_repository.dart';
import 'package:sheetopia/data/repositories/scores/score_bookmark.dart';
import 'package:sheetopia/data/repositories/scores/scores_repository.dart';
import 'package:sheetopia/data/repositories/scores/stroke.dart';
import 'package:sheetopia/data/repositories/settings/settings_repository.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/ui/score/chrome/page_sheet.dart';
import 'package:sheetopia/ui/score/chrome/sequence_sheet.dart';
import 'package:sheetopia/ui/score/pdf_viewmodel.dart';
import 'package:sheetopia/ui/score/score_file_view.dart';

class _FakeToken extends Fake implements PdfPageRenderCancellationToken {
  @override
  void cancel() {}
}

class _FakePage extends Fake implements PdfPage {
  @override
  final int pageNumber;

  _FakePage(this.pageNumber);

  @override
  double get width => 600;

  @override
  double get height => 800;

  @override
  PdfPageRenderCancellationToken createCancellationToken() => _FakeToken();

  @override
  Future<PdfImage?> render({
    int x = 0,
    int y = 0,
    int? width,
    int? height,
    double? fullWidth,
    double? fullHeight,
    int? backgroundColor,
    PdfPageRotation? rotationOverride,
    PdfAnnotationRenderingMode annotationRenderingMode =
        PdfAnnotationRenderingMode.annotationAndForms,
    int flags = PdfPageRenderFlags.none,
    PdfPageRenderCancellationToken? cancellationToken,
    PdfPageRenderPriority? priority,
  }) async => null;
}

class _FakeDocument extends Fake implements PdfDocument {
  @override
  final List<PdfPage> pages;

  final List<PdfOutlineNode> outline;
  final Future<void>? outlineGate;

  _FakeDocument(int pageCount, this.outline, this.outlineGate)
    : pages = [for (var i = 1; i <= pageCount; i++) _FakePage(i)];

  @override
  Future<List<PdfOutlineNode>> loadOutline() async {
    await outlineGate;
    return outline;
  }

  @override
  Stream<PdfDocumentEvent> get events => const Stream.empty();

  @override
  Future<void> dispose() async {}
}

class _FakeEntryFunctions extends Fake implements PdfrxEntryFunctions {
  List<PdfOutlineNode> outline = const [];
  Future<void>? outlineGate;

  @override
  Future<PdfDocument> openFile(
    String filePath, {
    PdfPasswordProvider? passwordProvider,
    bool firstAttemptByEmptyPassword = true,
    bool useProgressiveLoading = false,
  }) async => _FakeDocument(4, outline, outlineGate);
}

class _OtherView implements ScoreFileView {
  @override
  void nextPage() {}

  @override
  void prevPage() {}
}

class _FakeScoresRepository extends Fake implements ScoresRepository {
  final Map<int, ScoreBookmark> bookmarks = {};
  final List<(String, int, String?)> writes = [];
  final StreamController<Set<String>> updates = StreamController.broadcast();

  @override
  Stream<Set<String>> get updatedScoreIds => updates.stream;

  @override
  Future<Map<int, List<Stroke>>> getAnnotations(String scoreId) async => {};

  @override
  Future<List<ScoreBookmark>> getBookmarks(String scoreId) async =>
      (bookmarks.values.toList()..sort((a, b) => a.page.compareTo(b.page)));

  @override
  Future<void> setBookmark(String scoreId, int page, String? label) async {
    writes.add((scoreId, page, label));
    bookmarks[page] = ScoreBookmark(
      page: page,
      label: label == null || label.isEmpty ? null : label,
    );
    updates.add({scoreId});
  }

  @override
  Future<void> addBookmarks(
    String scoreId,
    List<ScoreBookmark> bookmarks,
  ) async {
    for (final b in bookmarks) {
      writes.add((scoreId, b.page, b.label));
      this.bookmarks.putIfAbsent(b.page, () => b);
    }
    updates.add({scoreId});
  }

  @override
  Future<void> removeBookmark(String scoreId, int page) async {
    writes.add((scoreId, page, null));
    bookmarks.remove(page);
    updates.add({scoreId});
  }
}

void main() {
  Log.init(LogRepository());
  Log.level = Level.off;

  late PdfrxEntryFunctions originalEntryFunctions;
  late _FakeEntryFunctions entryFunctions;
  late Database db;
  late SettingsRepository settings;
  late _FakeScoresRepository repo;
  late PdfViewModel viewModel;
  late ScoreFileViewController controller;
  late ValueNotifier<String> title;
  late bool viewModelDisposed;

  setUp(() {
    originalEntryFunctions = PdfrxEntryFunctions.instance;
    PdfrxEntryFunctions.instance = entryFunctions = _FakeEntryFunctions();
    db = Database(NativeDatabase.memory());
    settings = SettingsRepository(
      keyValueRepository: KeyValueRepository(database: db),
    );
    repo = _FakeScoresRepository();
  });

  tearDown(() async {
    PdfrxEntryFunctions.instance = originalEntryFunctions;
    await db.close();
  });

  Future<void> openSheet(
    WidgetTester tester, {
    Size size = const Size(1200, 1000),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    viewModel = PdfViewModel(
      file: File("/a.pdf"),
      scoresRepository: repo,
      scoreId: "a",
    );
    viewModelDisposed = false;
    addTearDown(() {
      if (!viewModelDisposed) viewModel.dispose();
    });
    controller = ScoreFileViewController()..attach(viewModel);
    addTearDown(controller.dispose);
    title = ValueNotifier("Score");
    addTearDown(title.dispose);
    await tester.pumpWidget(
      Provider<SettingsRepository>.value(
        value: settings,
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => PageSheet.show(
                    context,
                    title: () => title.value,
                    titleChanges: title,
                    controller: controller,
                  ),
                  child: const Text("open"),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text("open"));
    await tester.pumpAndSettle();
  }

  Finder ribbonOfTile(int tile) => find.byType(BookmarkRibbon).at(tile);

  Finder filterButton() => find.widgetWithIcon(IconButton, Symbols.bookmarks);

  Finder importButton() => find.widgetWithText(TextButton, "Import");

  PdfOutlineNode node(
    String title,
    int pageNumber, [
    List<PdfOutlineNode> children = const [],
  ]) => PdfOutlineNode(
    title: title,
    dest: PdfDest(pageNumber, PdfDestCommand.xyz, null),
    children: children,
  );

  List<String> tileLabels(WidgetTester tester) => [
    for (final tile in tester.widgetList<SequenceSheetTile>(
      find.byType(SequenceSheetTile),
    ))
      tile.label,
  ];

  testWidgets("the ribbon opens the dialog without focusing the name field", (
    tester,
  ) async {
    await openSheet(tester);

    await tester.tap(ribbonOfTile(1));
    await tester.pumpAndSettle();

    expect(find.text("Bookmark page 2"), findsOneWidget);
    expect(find.text("Remove"), findsNothing);
    expect(tester.testTextInput.isVisible, isFalse);

    await tester.tap(find.text("Cancel"));
    await tester.pumpAndSettle();

    expect(repo.writes, isEmpty);
    expect(viewModel.currentPageIndex, 0);
    expect(find.byType(SequenceSheet), findsOneWidget);
  });

  testWidgets("saving bookmarks the page and labels its tile", (tester) async {
    await openSheet(tester);

    await tester.tap(ribbonOfTile(2));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), "Coda");
    await tester.tap(find.text("Save"));
    await tester.pumpAndSettle();

    expect(repo.writes, [("a", 2, "Coda")]);
    expect(tileLabels(tester), ["1", "2", "3 • Coda", "4"]);
    final bookmarked = tester.widget<BookmarkRibbon>(ribbonOfTile(2));
    expect(bookmarked.bookmarked, isTrue);
  });

  testWidgets("a bookmark can be removed from its dialog", (tester) async {
    repo.bookmarks[1] = const ScoreBookmark(page: 1, label: "Solo");
    await openSheet(tester);

    await tester.tap(ribbonOfTile(1));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      "Solo",
    );
    await tester.tap(find.text("Remove"));
    await tester.pumpAndSettle();

    expect(repo.writes, [("a", 1, null)]);
    expect(tileLabels(tester), ["1", "2", "3", "4"]);
  });

  testWidgets("a score switch during the dialog keeps the opened score", (
    tester,
  ) async {
    await openSheet(tester);

    await tester.tap(ribbonOfTile(2));
    await tester.pumpAndSettle();
    viewModel.updateScoreId("b");
    await tester.pumpAndSettle();
    await tester.tap(find.text("Save"));
    await tester.pumpAndSettle();

    expect(viewModel.documentScoreId, "b");
    expect(repo.writes, [("a", 2, "")]);
  });

  testWidgets("the filter button only shows with bookmarks", (tester) async {
    repo.bookmarks[7] = const ScoreBookmark(page: 7);
    await openSheet(tester);

    expect(filterButton(), findsNothing);
    expect(tileLabels(tester), hasLength(4));
  });

  testWidgets("the filter shows bookmarked pages and is remembered", (
    tester,
  ) async {
    repo.bookmarks[1] = const ScoreBookmark(page: 1);
    repo.bookmarks[3] = const ScoreBookmark(page: 3, label: "Coda");
    await openSheet(tester);

    await tester.tap(filterButton());
    await tester.pumpAndSettle();

    expect(tileLabels(tester), ["2", "4 • Coda"]);
    expect(settings.pageSheet.bookmarksOnly, isTrue);

    await tester.tap(find.text("4 • Coda"));
    await tester.pumpAndSettle();
    expect(viewModel.currentPageIndex, 3);
  });

  testWidgets("a score without bookmarks ignores the filter but keeps it", (
    tester,
  ) async {
    settings.pageSheet.bookmarksOnly = true;
    await openSheet(tester);

    expect(tileLabels(tester), hasLength(4));
    expect(filterButton(), findsNothing);
    expect(settings.pageSheet.bookmarksOnly, isTrue);
  });

  testWidgets("removing the last bookmark while filtered shows all pages", (
    tester,
  ) async {
    settings.pageSheet.bookmarksOnly = true;
    repo.bookmarks[2] = const ScoreBookmark(page: 2);
    await openSheet(tester);
    expect(tileLabels(tester), ["3"]);

    await tester.tap(ribbonOfTile(0));
    await tester.pumpAndSettle();
    await tester.tap(find.text("Remove"));
    await tester.pumpAndSettle();

    expect(tileLabels(tester), ["1", "2", "3", "4"]);
    expect(settings.pageSheet.bookmarksOnly, isTrue);
  });

  testWidgets("the import button only shows with an outline", (tester) async {
    await openSheet(tester);

    expect(importButton(), findsNothing);
  });

  testWidgets("the import button only shows without bookmarks", (tester) async {
    entryFunctions.outline = [node("Prelude", 1)];
    repo.bookmarks[2] = const ScoreBookmark(page: 2);
    await openSheet(tester);

    expect(importButton(), findsNothing);
  });

  testWidgets("bookmarks outside the document still allow the import", (
    tester,
  ) async {
    entryFunctions.outline = [node("Prelude", 1)];
    repo.bookmarks[9] = const ScoreBookmark(page: 9);
    await openSheet(tester);

    expect(filterButton(), findsNothing);
    expect(importButton(), findsOneWidget);
  });

  testWidgets("narrow sheets show the import button as an icon", (
    tester,
  ) async {
    entryFunctions.outline = [node("Prelude", 1)];
    await openSheet(tester, size: const Size(360, 800));

    expect(importButton(), findsNothing);
    expect(
      find.widgetWithIcon(IconButton, Symbols.bookmark_add),
      findsOneWidget,
    );
    expect(find.byTooltip("Expand"), findsOneWidget);
  });

  testWidgets("canceling the import writes nothing", (tester) async {
    entryFunctions.outline = [node("Prelude", 1)];
    await openSheet(tester);

    await tester.tap(importButton());
    await tester.pumpAndSettle();
    await tester.tap(find.text("Cancel"));
    await tester.pumpAndSettle();

    expect(repo.writes, isEmpty);
    expect(importButton(), findsOneWidget);
  });

  testWidgets("the checked outline entries are imported as bookmarks", (
    tester,
  ) async {
    entryFunctions.outline = [
      node("Suite", 1, [node("Prelude", 1), node("Gigue", 3)]),
      node("Coda", 4),
    ];
    await openSheet(tester);

    await tester.tap(importButton());
    await tester.pumpAndSettle();
    expect(find.text("4 selected"), findsOneWidget);

    await tester.tap(find.text("Gigue"));
    await tester.pumpAndSettle();
    expect(find.text("3 selected"), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, "Import"));
    await tester.pumpAndSettle();

    expect(repo.writes, [("a", 0, "Suite / Prelude"), ("a", 3, "Coda")]);
    expect(tileLabels(tester), ["1 • Suite / Prelude", "2", "3", "4 • Coda"]);
    expect(importButton(), findsNothing);
  });

  testWidgets("importing is disabled with no entry checked", (tester) async {
    entryFunctions.outline = [node("Prelude", 1)];
    await openSheet(tester);

    await tester.tap(importButton());
    await tester.pumpAndSettle();
    await tester.tap(find.text("Prelude"));
    await tester.pumpAndSettle();

    final button = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, "Import"),
    );
    expect(button.onPressed, isNull);
  });

  testWidgets("named bookmarks get two label lines and a tooltip", (
    tester,
  ) async {
    repo.bookmarks[1] = const ScoreBookmark(page: 1);
    await openSheet(tester);

    expect(DefaultTextStyle.of(tester.element(find.text("2"))).maxLines, 1);

    await tester.tap(ribbonOfTile(2));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), "Coda");
    await tester.tap(find.text("Save"));
    await tester.pumpAndSettle();

    expect(
      DefaultTextStyle.of(tester.element(find.text("3 • Coda"))).maxLines,
      SequenceSheetTile.maxLabelLines,
    );
    expect(
      find.ancestor(of: find.text("3 • Coda"), matching: find.byType(Tooltip)),
      findsOneWidget,
    );
    expect(
      find.ancestor(of: find.text("2"), matching: find.byType(Tooltip)),
      findsNothing,
    );
  });

  testWidgets("expanded tiles keep one size whatever their label", (
    tester,
  ) async {
    repo.bookmarks[2] = const ScoreBookmark(
      page: 2,
      label: "A bookmark name long enough to wrap",
    );
    await openSheet(tester);

    await tester.tap(find.byTooltip("Expand"));
    await tester.pumpAndSettle();

    Size sizeOf(int tile) => tester.getSize(
      find.descendant(
        of: find.byType(SequenceSheetTile).at(tile),
        matching: find.byType(InkWell),
      ),
    );
    expect(sizeOf(0), sizeOf(2));
  });

  testWidgets("the collapsed row fits wrapped labels with larger text", (
    tester,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    repo.bookmarks[2] = const ScoreBookmark(
      page: 2,
      label: "A bookmark name long enough to wrap",
    );
    await openSheet(tester);

    expect(tester.takeException(), isNull);
    expect(find.byType(SequenceSheetTile), findsWidgets);
  });

  testWidgets("the title follows the shown score", (tester) async {
    await openSheet(tester);
    expect(find.text("Score"), findsOneWidget);

    title.value = "Next score";
    await tester.pump();

    expect(find.text("Next score"), findsOneWidget);
  });

  testWidgets("the import does not offer the previous document's outline", (
    tester,
  ) async {
    entryFunctions.outline = [node("Prelude", 1)];
    await openSheet(tester);
    expect(importButton(), findsOneWidget);

    entryFunctions.outline = const [];
    final gate = Completer<void>();
    entryFunctions.outlineGate = gate.future;
    await viewModel.updateFile(File("/b.pdf"));
    await tester.pumpAndSettle();

    expect(importButton(), findsNothing);
    gate.complete();
  });

  testWidgets("the highlighted pages follow a layout change", (tester) async {
    await openSheet(tester);
    bool current(int tile) => tester
        .widget<SequenceSheetTile>(find.byType(SequenceSheetTile).at(tile))
        .current;
    expect(
      [for (var i = 0; i < 4; i++) current(i)],
      [true, false, false, false],
    );

    viewModel.updateForwardPageCount(2);
    controller.reportPages(viewModel, viewModel.shownPages);
    await tester.pump();

    expect(
      [for (var i = 0; i < 4; i++) current(i)],
      [true, true, false, false],
    );
  });

  testWidgets("the sheet and its dialog close when the view goes away", (
    tester,
  ) async {
    await openSheet(tester);
    await tester.tap(ribbonOfTile(2));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), "Coda");

    controller.detach(viewModel);
    viewModel.dispose();
    viewModelDisposed = true;
    await tester.pumpAndSettle();

    expect(find.byType(SequenceSheet), findsNothing);
    expect(find.byType(TextField), findsNothing);
    expect(repo.writes, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets("the sheet closes when another view replaces it", (tester) async {
    await openSheet(tester);

    controller.attach(_OtherView());
    controller.detach(viewModel);
    await tester.pumpAndSettle();

    expect(find.byType(SequenceSheet), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test("going to a page after disposal does nothing", () {
    final viewModel = PdfViewModel(
      file: File("/a.pdf"),
      scoresRepository: repo,
      scoreId: "a",
    )..dispose();

    viewModel.goToPage(1);

    expect(viewModel.currentPageIndex, 0);
  });
}
