/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

abstract class ScoreFileView {
  void nextPage();

  void prevPage();
}

typedef ShownCrop = ({String scoreId, bool excluded});

typedef ShownPages = ({int first, int last, int totalCount});

class ScoreFileViewController extends ChangeNotifier {
  ScoreFileView? _view;

  ShownCrop? _crop;

  /// The crop exclusion of the shown document, null while unknown.
  ShownCrop? get crop => _crop;

  ShownPages? _pages;

  /// The pages of the shown document on screen, null while unknown.
  ShownPages? get pages => _pages;

  ScoreFileView? get view => _view;

  void attach(ScoreFileView view) {
    if (identical(_view, view)) return;
    _view = view;
    _crop = null;
    _pages = null;
    _changed();
  }

  void detach(ScoreFileView view) {
    if (!identical(_view, view)) return;
    _view = null;
    _crop = null;
    _pages = null;
    _changed();
  }

  void reportCrop(ScoreFileView view, ShownCrop? crop) {
    if (!identical(_view, view) || crop == _crop) return;
    _crop = crop;
    _changed();
  }

  void reportPages(ScoreFileView view, ShownPages? pages) {
    if (!identical(_view, view) || pages == _pages) return;
    _pages = pages;
    _changed();
  }

  bool _disposed = false;
  bool _notifyScheduled = false;

  void _changed() {
    if (_disposed) return;
    if (SchedulerBinding.instance.schedulerPhase !=
        SchedulerPhase.persistentCallbacks) {
      notifyListeners();
      return;
    }
    if (_notifyScheduled) return;
    _notifyScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _notifyScheduled = false;
      notifyListeners();
      if (_disposed) super.dispose();
    });
  }

  // A detach during unmount is often followed by dispose in the same frame.
  @override
  void dispose() {
    _disposed = true;
    if (!_notifyScheduled) super.dispose();
  }

  void nextPage() => _view?.nextPage();

  void prevPage() => _view?.prevPage();
}
