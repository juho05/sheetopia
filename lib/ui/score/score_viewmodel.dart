/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:sheetopia/data/repositories/midi/midi_repository.dart';
import 'package:sheetopia/data/repositories/scores/score.dart';
import 'package:sheetopia/data/repositories/scores/scores_repository.dart';
import 'package:sheetopia/data/services/database/scores_table.dart';
import 'package:sheetopia/ui/score/score_file_view.dart';
import 'package:sheetopia/ui/score/score_sequence.dart';

class ScoreViewModel extends ChangeNotifier {
  final ScoresRepository _repo;
  final MidiRepository _midiRepository;

  final ScoreFileViewController fileView = ScoreFileViewController();

  final ScoreSequence? sequence;

  String _scoreId;

  String get scoreId => _scoreId;

  Color? get scoreBackground => _score?.backgroundColor;

  String? get title => _score?.title;

  // incremented on every successful switch, so a reprise (same id, same file)
  // still restarts the document
  int _switchToken = 0;

  int get switchToken => _switchToken;

  // moves on every settled switch attempt, success or failure, so a failed
  // switch cannot leave PdfViewModel._switchInFlight stuck
  int _switchSettleCount = 0;

  int get switchSettleCount => _switchSettleCount;

  late int _lastHandledIndex;
  late int _shownIndex;
  int _switchGeneration = 0;

  // false while the sequence already points at a score that is not shown yet
  bool get sequenceSettled {
    final sequence = this.sequence;
    if (sequence == null) return true;
    return sequence.position == _shownIndex &&
        sequence.currentScoreId == _scoreId;
  }

  Score? _score;

  Score? get score => _score;

  File? get file => _score?.file;

  FileType? get fileType => _score?.fileType;

  // null while the shown document and the loaded score differ, e.g. during a switch
  ({String scoreId, String title, bool excluded})? get cropOption {
    final crop = fileView.crop;
    final score = _score;
    if (crop == null || score == null || score.id != crop.scoreId) return null;
    return (scoreId: score.id, title: score.title, excluded: crop.excluded);
  }

  Future<void> setCropExcluded(String scoreId, bool excluded) =>
      _repo.setCropExcluded(scoreId, excluded);

  final StreamController<bool> _pageChangedStreamController =
      StreamController.broadcast();

  Stream<bool> get pageChangedStream => _pageChangedStreamController.stream;

  StreamSubscription? _updatedScoresSub;

  ScoreViewModel({
    required this._repo,
    required this._midiRepository,
    required String scoreId,
    this.sequence,
  }) : _scoreId = scoreId {
    _lastHandledIndex = sequence?.position ?? -1;
    _shownIndex = _lastHandledIndex;
    sequence?.addListener(_onSequenceChanged);
    _load().then((_) {
      _updatedScoresSub = _repo.updatedScoreIds
          .where((s) => s.any((id) => id == _scoreId))
          .listen((_) {
            _load();
          });
    });
    _midiRepository.addActionListener(_midiActionListener);
    _repo.updateLastOpened(scoreId);
    if (sequence != null) _pulseChrome();
  }

  bool _transientChromeVisible = false;

  bool get transientChromeVisible => _transientChromeVisible;

  Timer? _transientChromeTimer;

  void _pulseChrome() {
    _transientChromeVisible = true;
    _transientChromeTimer?.cancel();
    _transientChromeTimer = Timer(const Duration(seconds: 2), () {
      _transientChromeVisible = false;
      _transientChromeTimer = null;
      notifyListeners();
    });
    notifyListeners();
  }

  void onPageTurned(bool forward) {
    _pageChangedStreamController.add(forward);
  }

  void nextPage() => fileView.nextPage();

  void prevPage() => fileView.prevPage();

  void _midiActionListener(MidiAction action) {
    switch (action) {
      case MidiAction.nextPage:
        nextPage();
      case MidiAction.prevPage:
        prevPage();
    }
  }

  Future<void> _load() async {
    final scoreId = _scoreId;
    final score = await _repo.getScore(scoreId);
    if (scoreId != _scoreId) return;
    _score = score;
    // TODO properly handle score == null
    notifyListeners();
  }

  void _onSequenceChanged() {
    _pulseChrome();
    final sequence = this.sequence!;
    final targetIndex = sequence.position;
    final target = sequence.currentScoreId;
    if (target == null) return;
    if (targetIndex == _lastHandledIndex && target == _scoreId) return;
    _lastHandledIndex = targetIndex;
    _switchGeneration++;
    final generation = _switchGeneration;
    switchScore(target, sequenceIndex: targetIndex).then((_) {
      if (generation != _switchGeneration) return;
      _switchSettleCount++;
      notifyListeners();
    });
  }

  Future<void> switchScore(String scoreId, {int? sequenceIndex}) async {
    final score = await _repo.getScore(scoreId);
    if (score == null) return;
    if (sequenceIndex != null) _shownIndex = sequenceIndex;
    _scoreId = scoreId;
    _score = score;
    _switchToken++;
    notifyListeners();
    _repo.updateLastOpened(scoreId);
  }

  @override
  void dispose() {
    _pageChangedStreamController.close();
    _transientChromeTimer?.cancel();
    _midiRepository.removeActionListener(_midiActionListener);
    _updatedScoresSub?.cancel();
    sequence?.removeListener(_onSequenceChanged);
    fileView.dispose();
    super.dispose();
  }
}
