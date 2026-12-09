/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:sheetopia/data/repositories/midi/remembered_device.dart';
import 'package:sheetopia/ui/common/confirmation.dart';
import 'package:sheetopia/ui/common/heading.dart';
import 'package:sheetopia/ui/settings/midi/midi_viewmodel.dart';

class MidiPage extends StatelessWidget {
  const MidiPage({super.key});

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider<MidiViewModel>(
      create: (context) => MidiViewModel(midiRepository: context.read()),
      builder: (context, _) {
        return Scaffold(
          appBar: AppBar(title: const Text("MIDI Devices")),
          body: SafeArea(
            child: Consumer<MidiViewModel>(
              builder: (context, viewModel, _) {
                final connectedDevices = viewModel.devices.where(
                  (device) => device.connected,
                );
                final remembered = viewModel.rememberedDisconnected.toSet();
                final disconnectedDevices = viewModel.devices.where(
                  (device) =>
                      !device.connected &&
                      !remembered.contains(MidiDeviceKey.fromDevice(device)),
                );
                final bluetoothIssue = _BluetoothIssue.of(
                  viewModel.bluetoothState,
                );
                return CustomScrollView(
                  slivers: [
                    if (connectedDevices.isNotEmpty)
                      const SliverHeading(
                        text: "Connected",
                        padding: EdgeInsets.all(8),
                      ),
                    SliverList.list(
                      children: connectedDevices
                          .map(
                            (device) => ListTile(
                              leading: Icon(_deviceIcon(device.type)),
                              title: Text(device.name),
                              subtitle: device.batteryLevel != null
                                  ? _BatteryLevel(level: device.batteryLevel!)
                                  : null,
                              minTileHeight: 56,
                              trailing: const Icon(Symbols.chevron_right),
                              onTap: () {
                                context.go(
                                  "/settings/pageTurning/midi/devices/${Uri.encodeComponent(device.id)}",
                                );
                              },
                            ),
                          )
                          .toList(),
                    ),
                    const SliverPadding(
                      padding: EdgeInsets.all(8),
                      sliver: SliverToBoxAdapter(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          spacing: 8,
                          children: [
                            Heading(text: "Discovered"),
                            SizedBox.square(
                              dimension: 10,
                              child: CircularProgressIndicator.adaptive(
                                strokeWidth: 2,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (bluetoothIssue != null)
                      SliverToBoxAdapter(
                        child: _BluetoothIssueTile(issue: bluetoothIssue),
                      ),
                    SliverList.list(
                      children: disconnectedDevices
                          .map(
                            (device) => ListTile(
                              leading: Icon(_deviceIcon(device.type)),
                              title: Text(device.name),
                              trailing: FilledButton(
                                onPressed:
                                    !viewModel.connectingIds.contains(device.id)
                                    ? () {
                                        viewModel.connectDevice(device);
                                      }
                                    : null,
                                child: Text(
                                  viewModel.connectingIds.contains(device.id)
                                      ? "Connecting…"
                                      : "Connect",
                                ),
                              ),
                            ),
                          )
                          .toList(),
                    ),
                    if (viewModel.rememberedDisconnected.isNotEmpty)
                      const SliverHeading(
                        text: "Remembered",
                        padding: EdgeInsets.all(8),
                      ),
                    SliverList.list(
                      children: viewModel.rememberedDisconnected
                          .map(
                            (key) => ListTile(
                              leading: Icon(_deviceIcon(key.type)),
                              title: Text(key.name),
                              subtitle: const Text("Reconnects automatically"),
                              trailing: TextButton(
                                onPressed: () async {
                                  final confirmation =
                                      await ConfirmationDialog.showCancel(
                                        context,
                                        message:
                                            "This will remove the MIDI mapping and stop this device from reconnecting automatically.",
                                      );
                                  if (confirmation != true) return;
                                  viewModel.forget(key);
                                },
                                child: const Text("Forget"),
                              ),
                            ),
                          )
                          .toList(),
                    ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }
}

enum _BluetoothIssue {
  off(
    title: "Bluetooth is off",
    message: "Turn on Bluetooth to discover wireless devices",
  ),
  unauthorized(
    title: "Bluetooth permission denied",
    message:
        "Allow Bluetooth access in the system settings to discover wireless devices",
  ),
  unsupported(
    title: "Bluetooth not available",
    message: "Only wired MIDI devices can be used on this device",
  );

  final String title;
  final String message;

  const _BluetoothIssue({required this.title, required this.message});

  static _BluetoothIssue? of(BluetoothState state) => switch (state) {
    BluetoothState.poweredOff => off,
    BluetoothState.unauthorized => unauthorized,
    BluetoothState.unsupported => unsupported,
    _ => null,
  };
}

class _BluetoothIssueTile extends StatelessWidget {
  final _BluetoothIssue issue;

  const _BluetoothIssueTile({required this.issue});

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    return ListTile(
      leading: Icon(Symbols.bluetooth_disabled, color: color),
      title: Text(issue.title),
      subtitle: Text(issue.message),
      textColor: color,
    );
  }
}

class _BatteryLevel extends StatelessWidget {
  final int level;

  const _BatteryLevel({required this.level});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = switch (level) {
      < 10 => theme.colorScheme.error,
      < 30 =>
        theme.brightness == Brightness.dark
            ? Colors.amber
            : Colors.amber.shade800,
      _ => null,
    };
    return Row(
      spacing: 2,
      children: [
        Icon(_batteryIcon(level), size: 12, color: color),
        Text("$level%", style: TextStyle(fontSize: 11, color: color)),
      ],
    );
  }
}

IconData _batteryIcon(int level) => switch (level) {
  <= 5 => Symbols.battery_0_bar,
  <= 20 => Symbols.battery_1_bar,
  <= 35 => Symbols.battery_2_bar,
  <= 50 => Symbols.battery_3_bar,
  <= 65 => Symbols.battery_4_bar,
  <= 80 => Symbols.battery_5_bar,
  <= 95 => Symbols.battery_6_bar,
  _ => Symbols.battery_full,
};

IconData _deviceIcon(String type) => switch (type) {
  "native" => Symbols.devices,
  "network" => Symbols.wifi,
  "BLE" || "bonded" || "bluetooth" => Symbols.bluetooth,
  _ => Symbols.device_unknown,
};
