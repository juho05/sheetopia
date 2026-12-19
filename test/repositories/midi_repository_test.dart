/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:flutter_midi_command/src/midi_command_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sheetopia/data/repositories/keyvalue/key_value_repository.dart';
import 'package:sheetopia/data/repositories/logger/log.dart';
import 'package:sheetopia/data/repositories/logger/log_repository.dart';
import 'package:sheetopia/data/repositories/midi/midi_mapping.dart';
import 'package:sheetopia/data/repositories/midi/midi_repository.dart';
import 'package:sheetopia/data/repositories/midi/remembered_device.dart';
import 'package:sheetopia/ui/common/toast.dart';

class _FakeMidiPlatform extends MidiCommandPlatform {
  List<MidiDevice> deviceList = [];
  final setup = StreamController<String>.broadcast();
  final disconnects = StreamController<MidiDevice>.broadcast();
  final List<String> connects = [];
  final List<bool> retryPairings = [];
  bool failConnects = false;
  bool shareDevices = false;
  Completer<void>? connectGate;
  Completer<void>? devicesGate;

  void reset() {
    deviceList = [];
    connects.clear();
    retryPairings.clear();
    failConnects = false;
    shareDevices = false;
    connectGate = null;
    devicesGate = null;
  }

  @override
  Future<List<MidiDevice>?> get devices async {
    final snapshot = shareDevices
        ? [...deviceList]
        : deviceList
              .map((d) => MidiDevice(d.id, d.name, d.type, d.connected))
              .toList();
    await devicesGate?.future;
    return snapshot;
  }

  @override
  Future<void> connectToDevice(
    MidiDevice device, {
    List<MidiPort>? ports,
    bool retryPairing = false,
  }) async {
    connects.add(device.id);
    retryPairings.add(retryPairing);
    await connectGate?.future;
    if (failConnects) throw Exception("unreachable");
    for (final d in deviceList) {
      if (d.id == device.id) d.connected = true;
    }
  }

  @override
  void disconnectDevice(MidiDevice device) {}

  @override
  Stream<MidiPacket>? get onMidiDataReceived => const Stream.empty();

  @override
  Stream<String>? get onMidiSetupChanged => setup.stream;

  @override
  Stream<MidiDevice>? get onMidiDeviceDisconnected => disconnects.stream;

  @override
  Stream<MidiDevice>? get onBatteryLevelChanged => const Stream.empty();

  @override
  Stream<String>? get onBluetoothStateChanged => const Stream.empty();

  @override
  Future<String> bluetoothState() async => "poweredOff";
}

class _FakeKeyValue implements KeyValueRepository {
  List<RememberedDevice> remembered = [];

  @override
  Future<Iterable<T>?> loadObjectList<T>(
    String key,
    T Function(Map<String, dynamic>) fromJson,
  ) async => remembered.map((d) => fromJson(d.toJson()));

  @override
  Future<void> store<T>(String key, T value) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  Log.init(LogRepository());
  Log.level = Level.off;

  final platform = _FakeMidiPlatform();
  MidiCommandPlatform.instance = platform;
  late _FakeKeyValue keyValue;

  setUp(() {
    platform.reset();
    keyValue = _FakeKeyValue();
  });

  Future<MidiRepository> pumpRepository(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        scaffoldMessengerKey: Toast.messengerKey,
        home: const Scaffold(),
      ),
    );
    final repo = MidiRepository(keyValue: keyValue);
    addTearDown(repo.dispose);
    await tester.pump();
    expect(repo.devices.value, hasLength(platform.deviceList.length));
    return repo;
  }

  testWidgets("disconnect of a connected device shows its name", (
    tester,
  ) async {
    platform.deviceList = [MidiDevice("AA:BB", "Pedal", "BLE", true)];
    await pumpRepository(tester);

    platform.deviceList = [];
    platform.disconnects.add(MidiDevice("AA:BB", "AA:BB", "BLE", false));
    await tester.pump();
    await tester.pump();

    expect(find.text("Pedal disconnected"), findsOneWidget);
  });

  testWidgets("disconnect shows a toast when the platform marked it first", (
    tester,
  ) async {
    final pedal = MidiDevice("AA:BB", "Pedal", "BLE", true);
    platform.shareDevices = true;
    platform.deviceList = [pedal];
    await pumpRepository(tester);

    pedal.connected = false;
    platform.disconnects.add(MidiDevice("AA:BB", "AA:BB", "BLE", false));
    await tester.pump();
    await tester.pump();

    expect(find.text("Pedal disconnected"), findsOneWidget);
  });

  testWidgets("disconnect right after a reconnect before it was published", (
    tester,
  ) async {
    keyValue.remembered = [
      RememberedDevice(name: "Pedal", type: "native", mappings: MidiMappings()),
    ];
    platform.deviceList = [MidiDevice("1", "Pedal", "native", false)];
    platform.connectGate = Completer();
    final repo = await pumpRepository(tester);

    platform.devicesGate = Completer();
    platform.connectGate!.complete();
    await tester.pump();
    await tester.pump();
    expect(find.text("Reconnected to Pedal"), findsOneWidget);

    platform.deviceList = [MidiDevice("1", "Pedal", "native", true)];
    platform.failConnects = true;
    platform.disconnects.add(MidiDevice("1", "1", "native", false));
    await tester.pump();
    platform.devicesGate!.complete();
    await tester.pump();
    await tester.pump();

    expect(find.text("Pedal disconnected"), findsOneWidget);
    expect(repo.devices.value.where((d) => d.connected), isEmpty);
  });

  testWidgets("device list fetched before a reconnect does not undo it", (
    tester,
  ) async {
    keyValue.remembered = [
      RememberedDevice(name: "Pedal", type: "native", mappings: MidiMappings()),
    ];
    platform.deviceList = [MidiDevice("1", "Pedal", "native", false)];
    platform.connectGate = Completer();
    final repo = await pumpRepository(tester);

    platform.devicesGate = Completer();
    platform.setup.add("deviceAppeared");
    await tester.pump();
    platform.connectGate!.complete();
    await tester.pump();
    platform.devicesGate!.complete();
    await tester.pump();
    await tester.pump();

    expect(platform.connects, hasLength(1));
    expect(repo.devices.value.single.connected, isTrue);

    platform.failConnects = true;
    platform.deviceList = [MidiDevice("1", "Pedal", "native", false)];
    platform.disconnects.add(MidiDevice("1", "1", "native", false));
    await tester.pump();
    await tester.pump();

    expect(find.text("Pedal disconnected"), findsOneWidget);
  });

  testWidgets(
    "device list fetched across a disconnect does not undo a connect",
    (tester) async {
      keyValue.remembered = [
        RememberedDevice(
          name: "Pedal",
          type: "native",
          mappings: MidiMappings(),
        ),
      ];
      platform.deviceList = [
        MidiDevice("1", "Pedal", "native", false),
        MidiDevice("AA:BB", "Other", "BLE", false),
      ];
      platform.connectGate = Completer();
      final repo = await pumpRepository(tester);
      expect(platform.connects, ["1"]);

      platform.devicesGate = Completer();
      platform.disconnects.add(MidiDevice("AA:BB", "AA:BB", "BLE", false));
      await tester.pump();
      platform.connectGate!.complete();
      await tester.pump();
      platform.devicesGate!.complete();
      await tester.pump();
      await tester.pump();

      expect(platform.connects, ["1"]);
      expect(repo.devices.value.where((d) => d.connected).map((d) => d.id), [
        "1",
      ]);
    },
  );

  testWidgets("disconnect does not undo a reconnect that finished meanwhile", (
    tester,
  ) async {
    keyValue.remembered = [
      RememberedDevice(name: "Pedal", type: "native", mappings: MidiMappings()),
    ];
    platform.deviceList = [MidiDevice("1", "Pedal", "native", false)];
    platform.connectGate = Completer();
    final repo = await pumpRepository(tester);
    expect(platform.connects, ["1"]);

    platform.devicesGate = Completer();
    platform.disconnects.add(MidiDevice("1", "1", "native", false));
    await tester.pump();
    platform.connectGate!.complete();
    await tester.pump();
    platform.devicesGate!.complete();
    await tester.pump();
    await tester.pump();

    expect(platform.connects, ["1"]);
    expect(repo.devices.value.single.connected, isTrue);
  });

  testWidgets("only manual connects retry a failed pairing", (tester) async {
    keyValue.remembered = [
      RememberedDevice(name: "Pedal", type: "native", mappings: MidiMappings()),
    ];
    platform.deviceList = [
      MidiDevice("1", "Pedal", "native", false),
      MidiDevice("2", "Other", "native", false),
    ];
    final repo = await pumpRepository(tester);
    expect(platform.retryPairings, [false]);

    await repo.connectDevice(repo.devices.value.last);
    expect(platform.connects, ["1", "2"]);
    expect(platform.retryPairings, [false, true]);
  });

  testWidgets("failed connect attempt reported as disconnect shows no toast", (
    tester,
  ) async {
    platform.deviceList = [MidiDevice("AA:BB", "Pedal", "BLE", false)];
    await pumpRepository(tester);

    platform.disconnects.add(MidiDevice("AA:BB", "AA:BB", "BLE", false));
    await tester.pump();
    await tester.pump();

    expect(find.textContaining("disconnected"), findsNothing);
  });

  testWidgets("reconnect backoff doubles up to 40 s and resets on success", (
    tester,
  ) async {
    keyValue.remembered = [
      RememberedDevice(name: "Pedal", type: "native", mappings: MidiMappings()),
    ];
    platform.deviceList = [MidiDevice("1", "Pedal", "native", false)];
    platform.failConnects = true;
    await pumpRepository(tester);
    expect(platform.connects, hasLength(1));

    Future<void> expectAttemptAfter(Duration delay, int count) async {
      await tester.pump(delay - const Duration(milliseconds: 100));
      expect(platform.connects, hasLength(count - 1));
      await tester.pump(const Duration(milliseconds: 100));
      expect(platform.connects, hasLength(count));
    }

    await expectAttemptAfter(const Duration(seconds: 5), 2);
    await expectAttemptAfter(const Duration(seconds: 10), 3);
    await expectAttemptAfter(const Duration(seconds: 20), 4);
    await expectAttemptAfter(const Duration(seconds: 40), 5);
    await expectAttemptAfter(const Duration(seconds: 40), 6);

    platform.failConnects = false;
    await tester.pump(const Duration(seconds: 40));
    expect(platform.connects, hasLength(7));

    platform.failConnects = true;
    platform.deviceList = [MidiDevice("1", "Pedal", "native", false)];
    platform.setup.add("deviceDisconnected");
    await tester.pump();
    expect(platform.connects, hasLength(8));
    await expectAttemptAfter(const Duration(seconds: 5), 9);
  });

  testWidgets("reconnect backoff resets two minutes after the last failure", (
    tester,
  ) async {
    keyValue.remembered = [
      RememberedDevice(name: "Pedal", type: "native", mappings: MidiMappings()),
    ];
    platform.deviceList = [MidiDevice("1", "Pedal", "native", false)];
    platform.failConnects = true;
    await pumpRepository(tester);
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(seconds: 10));
    expect(platform.connects, hasLength(3));

    platform.deviceList = [];
    platform.setup.add("deviceDisappeared");
    await tester.pump();
    await tester.pump(const Duration(minutes: 2));
    expect(platform.connects, hasLength(3));

    platform.deviceList = [MidiDevice("1", "Pedal", "native", false)];
    platform.setup.add("deviceAppeared");
    await tester.pump();
    expect(platform.connects, hasLength(4));
    await tester.pump(const Duration(milliseconds: 4900));
    expect(platform.connects, hasLength(4));
    await tester.pump(const Duration(milliseconds: 100));
    expect(platform.connects, hasLength(5));
  });

  testWidgets("manual connect resets the reconnect backoff", (tester) async {
    keyValue.remembered = [
      RememberedDevice(name: "Pedal", type: "native", mappings: MidiMappings()),
    ];
    platform.deviceList = [MidiDevice("1", "Pedal", "native", false)];
    platform.failConnects = true;
    final repo = await pumpRepository(tester);
    await tester.pump(const Duration(seconds: 5));
    expect(platform.connects, hasLength(2));

    platform.failConnects = false;
    await repo.connectDevice(repo.devices.value.single);
    await tester.pump();
    expect(platform.connects, hasLength(3));

    platform.failConnects = true;
    platform.deviceList = [MidiDevice("1", "Pedal", "native", false)];
    platform.setup.add("deviceDisconnected");
    await tester.pump();
    expect(platform.connects, hasLength(4));
    await tester.pump(const Duration(seconds: 5));
    expect(platform.connects, hasLength(5));
  });
}
