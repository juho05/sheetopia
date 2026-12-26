/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:sheetopia/data/repositories/keyvalue/key_value_repository.dart';
import 'package:sheetopia/data/repositories/practice/practice_progress.dart';
import 'package:sheetopia/data/repositories/practice/practice_repository.dart';
import 'package:sheetopia/data/repositories/scores/scores_repository.dart';
import 'package:sheetopia/data/repositories/settings/settings_repository.dart';
import 'package:sheetopia/data/services/database/database.dart';
import 'package:sheetopia/data/services/pdf_validation_service.dart';
import 'package:sheetopia/data/services/thumbnail_service.dart';
import 'package:sheetopia/ui/common/filter_button.dart';
import 'package:sheetopia/ui/common/name_dialog.dart';
import 'package:sheetopia/ui/practice/edit_routine_page.dart';
import 'package:sheetopia/ui/practice/practice_page.dart';
import 'package:sheetopia/ui/practice/practice_routines_viewmodel.dart';

import '../test_files.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  TestWidgetsFlutterBinding.ensureInitialized();

  late Database db;
  late PracticeRepository repo;
  late ScoresRepository scoresRepo;

  Future<String> createExercise(String name, {String instrument = ""}) =>
      repo.createExercise(
        name: name,
        description: "",
        instrument: instrument,
        source: "",
        sourceLink: "",
        tagIds: const [],
      );

  Future<String> createRoutine(
    String name, {
    List<String> exercises = const [],
    Duration? targetDuration,
  }) async {
    final id = db.newId();
    await db.managers.practiceRoutinesTable.create(
      (o) => o(id: id, name: name),
    );
    for (final (position, exercise) in exercises.indexed) {
      await db.managers.practiceRoutineEntriesTable.create(
        (o) => o(
          id: db.newId(),
          routine: id,
          exercise: exercise,
          position: testPosition(position),
          targetDuration: Value(targetDuration),
        ),
      );
    }
    return id;
  }

  // directly in the database, the repository rejects records that span
  // midnight or end in the future, which depends on the time of day
  Future<void> createRecordToday(String exercise, Duration duration) =>
      db.managers.practiceRecordsTable.create(
        (o) => o(
          id: db.newId(),
          exercise: exercise,
          startedAt: PracticeProgress.startOfDay(DateTime.now()).toUtc(),
          duration: Value(duration),
        ),
      );

  setUp(() async {
    db = Database(NativeDatabase.memory());
    await db.customStatement("PRAGMA foreign_keys = ON");
    scoresRepo = ScoresRepository(
      db: db,
      thumbnailService: ThumbnailService(),
      pdfValidationService: const PdfValidationService(),
      localFiles: testLocalFiles(db),
    );
    repo = PracticeRepository(db: db, scoresRepo: scoresRepo);
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> pumpPractice(WidgetTester tester) async {
    final viewModel = PracticeRoutinesViewModel(
      repo: repo,
      scoresRepo: scoresRepo,
    );
    final router = GoRouter(
      routes: [
        GoRoute(
          path: "/",
          builder: (context, state) => Scaffold(
            body: SafeArea(child: PracticePage(viewModel: viewModel)),
          ),
        ),
        GoRoute(
          path: "/practice/exercises",
          builder: (context, state) => const Text("exercises page"),
        ),
        GoRoute(
          path: "/practice/statistics",
          builder: (context, state) => const Text("statistics page"),
        ),
        GoRoute(
          path: "/practice/routines/create",
          builder: (context, state) => const EditRoutinePage(routineId: null),
        ),
        GoRoute(
          path: "/practice/routines/:routineId/details",
          builder: (context, state) =>
              Text("detail ${state.pathParameters["routineId"]}"),
        ),
        GoRoute(
          path: "/practice/routines/:routineId/edit",
          builder: (context, state) =>
              Text("edit ${state.pathParameters["routineId"]}"),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<PracticeRepository>.value(value: repo),
          Provider<SettingsRepository>.value(
            value: SettingsRepository(
              keyValueRepository: KeyValueRepository(database: db),
            ),
          ),
          Provider<ScoresRepository>.value(value: scoresRepo),
          // disposes the view model on unmount, before the pending timer check
          ChangeNotifierProvider(create: (_) => viewModel, lazy: false),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pump();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets("an empty library offers to create a routine", (tester) async {
    await pumpPractice(tester);

    expect(find.text("No routines yet."), findsOneWidget);
    expect(find.text("Create routine"), findsOneWidget);
    expect(find.text("0 routines"), findsNothing);
  });

  testWidgets("the placeholder button opens the create page", (tester) async {
    await pumpPractice(tester);

    await tester.tap(find.text("Create routine"));
    await tester.pumpAndSettle();

    expect(find.byType(EditRoutinePage), findsOneWidget);
  });

  testWidgets("the exercises card opens the exercises page", (tester) async {
    await pumpPractice(tester);

    await tester.tap(find.text("Exercises"));
    await tester.pumpAndSettle();

    expect(find.text("exercises page"), findsOneWidget);
  });

  testWidgets("the today card opens the statistics page", (tester) async {
    await pumpPractice(tester);

    await tester.tap(find.text("Practiced today"));
    await tester.pumpAndSettle();

    expect(find.text("statistics page"), findsOneWidget);
  });

  testWidgets("routines are listed with their count", (tester) async {
    final exercise = await createExercise("Chromatic");
    await createRoutine(
      "Morning",
      exercises: [exercise],
      targetDuration: const Duration(minutes: 20),
    );
    await createRoutine("Evening");

    await pumpPractice(tester);

    expect(find.text("2 routines"), findsOneWidget);
    expect(find.text("Morning"), findsOneWidget);
    expect(find.text("1 exercise • 20min"), findsOneWidget);
    expect(find.text("0 exercises"), findsOneWidget);
  });

  testWidgets("a search without matches shows a placeholder", (tester) async {
    await createRoutine("Morning");

    await pumpPractice(tester);
    await tester.enterText(find.byType(TextField).first, "evening");
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.text("No matching routines."), findsOneWidget);
    expect(find.text("Create routine"), findsNothing);
    expect(find.text("0 of 1"), findsOneWidget);
  });

  testWidgets("the instrument filter narrows the list down", (tester) async {
    final guitar = await createExercise("Chromatic", instrument: "Guitar");
    await createRoutine("Morning", exercises: [guitar]);
    await createRoutine("Evening");

    await pumpPractice(tester);
    await tester.tap(find.byType(FilterButton));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, "All"), "Guitar");
    await tester.pumpAndSettle();
    await tester.tap(find.text("Done"));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.text("Morning"), findsOneWidget);
    expect(find.text("Evening"), findsNothing);
    expect(find.text("1 of 2"), findsOneWidget);
  });

  testWidgets("a routine opens its detail page", (tester) async {
    final routineId = await createRoutine("Morning");

    await pumpPractice(tester);
    await tester.tap(find.text("Morning"));
    await tester.pumpAndSettle();

    expect(find.text("detail $routineId"), findsOneWidget);
  });

  testWidgets("the menu opens the edit page", (tester) async {
    final routineId = await createRoutine("Morning");

    await pumpPractice(tester);
    await tester.tap(find.byIcon(Symbols.more_vert));
    await tester.pumpAndSettle();
    await tester.tap(find.text("Edit"));
    await tester.pumpAndSettle();

    expect(find.text("edit $routineId"), findsOneWidget);
  });

  testWidgets("the menu duplicates a routine", (tester) async {
    final exerciseId = await createExercise("Chromatic");
    await createRoutine("Morning", exercises: [exerciseId]);

    await pumpPractice(tester);
    await tester.tap(find.byIcon(Symbols.more_vert));
    await tester.pumpAndSettle();
    await tester.tap(find.text("Duplicate"));
    await tester.pumpAndSettle();
    expect(find.text("Duplicate routine"), findsOneWidget);

    await tester.enterText(
      find.descendant(
        of: find.byType(NameDialog),
        matching: find.byType(TextField),
      ),
      "Evening",
    );
    await tester.tap(find.widgetWithText(FilledButton, "Duplicate"));
    await tester.pumpAndSettle();

    expect(find.text("Morning"), findsOneWidget);
    expect(find.text("Evening"), findsOneWidget);
    expect(find.text("2 routines"), findsOneWidget);
  });

  testWidgets("the menu deletes a routine after asking", (tester) async {
    final routineId = await createRoutine("Morning");

    await pumpPractice(tester);
    await tester.tap(find.byIcon(Symbols.more_vert));
    await tester.pumpAndSettle();
    await tester.tap(find.text("Delete"));
    await tester.pumpAndSettle();
    expect(find.text("Delete routine?"), findsOneWidget);

    await tester.tap(find.text("Cancel"));
    await tester.pumpAndSettle();
    expect(await repo.getRoutine(routineId), isNotNull);

    await tester.tap(find.byIcon(Symbols.more_vert));
    await tester.pumpAndSettle();
    await tester.tap(find.text("Delete"));
    await tester.pumpAndSettle();
    await tester.tap(find.text("Yes"));
    await tester.pumpAndSettle();

    expect(await repo.getRoutine(routineId), isNull);
    expect(find.text("No routines yet."), findsOneWidget);
  });

  testWidgets("the practiced time of today is summed up", (tester) async {
    final exercise = await createExercise("Chromatic");
    await createRecordToday(exercise, const Duration(minutes: 95));

    await pumpPractice(tester);

    expect(find.text("Practiced today"), findsOneWidget);
    expect(find.text("1h 35min"), findsOneWidget);
  });

  testWidgets("less than an hour practiced is shown to the second", (
    tester,
  ) async {
    final exercise = await createExercise("Chromatic");
    await createRecordToday(exercise, const Duration(minutes: 3, seconds: 20));

    await pumpPractice(tester);

    expect(find.text("3min 20s"), findsOneWidget);
  });
}
