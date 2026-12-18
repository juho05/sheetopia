/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:sheetopia/data/repositories/midi/midi_repository.dart';

class MidiDeviceViewModel extends ChangeNotifier {
  final MidiRepository _repo;
  final String _deviceId;

  MidiDevice? _device;
  MidiDevice? get device => _device;

  bool _recordingNextPage = false;
  bool get recordingNextPage => _recordingNextPage;
  bool _recordingPrevPage = false;
  bool get recordingPrevPage => _recordingPrevPage;

  String? get nextPageMapping => _device != null
      ? _repo.getMidiMappings(_device!).nextPage?.toString()
      : null;
  String? get prevPageMapping => _device != null
      ? _repo.getMidiMappings(_device!).prevPage?.toString()
      : null;

  bool _disconnecting = false;
  bool get disconnecting => _disconnecting;

  bool _gone = false;
  bool get gone => _gone;

  bool _disposed = false;

  StreamSubscription? _devicesSub;
  MidiDeviceViewModel({
    required this._deviceId,
    required MidiRepository midiRepository,
  }) : _repo = midiRepository {
    _load(_repo.devices.value);
    _devicesSub = _repo.devices.listen(_load);
  }

  Future<void> recordNextPage() async {
    _recordingNextPage = true;
    notifyListeners();
    try {
      await _repo.registerNextPage(_device!);
    } finally {
      _recordingNextPage = false;
      if (!_disposed) notifyListeners();
    }
  }

  void cancelNextPage() {
    _repo.cancelRegisterNextPage(_device!);
    _recordingNextPage = false;
    notifyListeners();
  }

  void resetNextPage() {
    _repo.removeNextPageMapping(_device!);
    notifyListeners();
  }

  Future<void> recordPrevPage() async {
    _recordingPrevPage = true;
    notifyListeners();
    try {
      await _repo.registerPrevPage(_device!);
    } finally {
      _recordingPrevPage = false;
      if (!_disposed) notifyListeners();
    }
  }

  void cancelPrevPage() {
    _repo.cancelRegisterPrevPage(_device!);
    _recordingPrevPage = false;
    notifyListeners();
  }

  void resetPrevPage() {
    _repo.removePrevPageMapping(_device!);
    notifyListeners();
  }

  void _load(List<MidiDevice> devices) {
    final device = devices
        .where((d) => d.id == _deviceId && d.connected)
        .firstOrNull;
    if (device == null) {
      if (_disconnecting || _gone) return;
      _gone = true;
    } else {
      _device = device;
    }
    notifyListeners();
  }

  Future<void> disconnect() async {
    if (_device == null || _disconnecting || _gone) return;
    _disconnecting = true;
    notifyListeners();
    try {
      _gone = await _repo.disconnectDevice(_device!);
    } finally {
      _disconnecting = false;
      if (!_disposed) {
        if (_gone) {
          notifyListeners();
        } else {
          _load(_repo.devices.value);
        }
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    if (_device != null) {
      if (_recordingNextPage) _repo.cancelRegisterNextPage(_device!);
      if (_recordingPrevPage) _repo.cancelRegisterPrevPage(_device!);
    }
    _devicesSub?.cancel();
    super.dispose();
  }
}
