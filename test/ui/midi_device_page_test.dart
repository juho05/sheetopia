/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:rxdart/rxdart.dart';
import 'package:sheetopia/data/repositories/midi/midi_mapping.dart';
import 'package:sheetopia/data/repositories/midi/midi_repository.dart';
import 'package:sheetopia/ui/settings/midi/midi_device_page.dart';

class _FakeMidiRepository implements MidiRepository {
  final subject = BehaviorSubject<List<MidiDevice>>.seeded([]);

  @override
  ValueStream<List<MidiDevice>> get devices => subject.stream;

  Completer<bool>? disconnect;

  @override
  MidiMappings getMidiMappings(MidiDevice device) => MidiMappings();

  @override
  Future<bool> disconnectDevice(MidiDevice device) =>
      (disconnect = Completer()).future;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _FakeMidiRepository repo;

  setUp(() {
    repo = _FakeMidiRepository();
    repo.subject.add([MidiDevice("dev1", "Pedal", "native", true)]);
  });

  tearDown(() => repo.subject.close());

  Future<void> pumpPage(WidgetTester tester) async {
    final router = GoRouter(
      initialLocation: "/",
      routes: [
        GoRoute(
          path: "/",
          builder: (context, state) => const Text("back"),
          routes: [
            GoRoute(
              path: "device",
              builder: (context, state) =>
                  const MidiDevicePage(deviceId: "dev1"),
            ),
          ],
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      Provider<MidiRepository>.value(
        value: repo,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    router.push("/device");
    await tester.pumpAndSettle();
  }

  testWidgets("closes when the device leaves the list", (tester) async {
    await pumpPage(tester);
    expect(find.text("Pedal"), findsOneWidget);

    repo.subject.add([]);
    await tester.pumpAndSettle();

    expect(find.byType(MidiDevicePage), findsNothing);
    expect(find.text("back"), findsOneWidget);
  });

  testWidgets("closes when the device disconnects", (tester) async {
    await pumpPage(tester);

    repo.subject.add([MidiDevice("dev1", "Pedal", "native", false)]);
    await tester.pumpAndSettle();

    expect(find.byType(MidiDevicePage), findsNothing);
  });

  testWidgets("closes after the dialog when the device left meanwhile", (
    tester,
  ) async {
    await pumpPage(tester);
    await tester.tap(find.text("Disconnect"));
    await tester.pumpAndSettle();

    repo.subject.add([]);
    await tester.pumpAndSettle();
    expect(find.byType(MidiDevicePage), findsOneWidget);

    await tester.tap(find.text("Cancel"));
    await tester.pumpAndSettle();
    expect(find.byType(MidiDevicePage), findsNothing);
    expect(find.text("back"), findsOneWidget);
  });

  Future<void> confirmDisconnect(WidgetTester tester) async {
    await tester.tap(find.text("Disconnect"));
    await tester.pumpAndSettle();
    await tester.tap(find.text("Yes"));
    await tester.pump();
    expect(find.text("Disconnecting\u2026"), findsOneWidget);
  }

  testWidgets("closes after a disconnect that finishes", (tester) async {
    await pumpPage(tester);
    await confirmDisconnect(tester);

    repo.subject.add([MidiDevice("dev1", "Pedal", "native", false)]);
    await tester.pumpAndSettle();
    expect(find.byType(MidiDevicePage), findsOneWidget);

    repo.disconnect!.complete(true);
    await tester.pumpAndSettle();
    expect(find.byType(MidiDevicePage), findsNothing);
    expect(find.text("back"), findsOneWidget);
  });

  testWidgets("closes after a successful disconnect while still listed", (
    tester,
  ) async {
    await pumpPage(tester);
    await confirmDisconnect(tester);

    repo.disconnect!.complete(true);
    await tester.pumpAndSettle();

    expect(find.byType(MidiDevicePage), findsNothing);
    expect(find.text("back"), findsOneWidget);
  });

  testWidgets("stays open after a timed out disconnect", (tester) async {
    await pumpPage(tester);
    await confirmDisconnect(tester);

    repo.disconnect!.complete(false);
    await tester.pumpAndSettle();

    expect(find.byType(MidiDevicePage), findsOneWidget);
    expect(find.text("Disconnect"), findsOneWidget);
  });

  testWidgets("closes when the device left during a timed out disconnect", (
    tester,
  ) async {
    await pumpPage(tester);
    await confirmDisconnect(tester);

    repo.subject.add([]);
    await tester.pumpAndSettle();
    repo.disconnect!.complete(false);
    await tester.pumpAndSettle();

    expect(find.byType(MidiDevicePage), findsNothing);
  });

  testWidgets("does not pop another page when left while disconnecting", (
    tester,
  ) async {
    await pumpPage(tester);
    await confirmDisconnect(tester);

    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.pop();
    await tester.pump();
    repo.subject.add([]);
    repo.disconnect!.complete(true);
    await tester.pumpAndSettle();

    expect(find.byType(MidiDevicePage), findsNothing);
    expect(find.text("back"), findsOneWidget);
  });
}
