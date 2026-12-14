/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:material_ui/material_ui.dart';
import 'package:sheetopia/data/repositories/keyvalue/key_value_repository.dart';
import 'package:sheetopia/data/repositories/logger/log.dart';

class PageSheetSettings extends ChangeNotifier {
  final KeyValueRepository _repo;

  static const String _bookmarksOnlyKey = "page_sheet.bookmarks_only";
  static const bool _bookmarksOnlyDefault = false;
  bool _bookmarksOnly = _bookmarksOnlyDefault;
  bool get bookmarksOnly => _bookmarksOnly;

  PageSheetSettings({required KeyValueRepository keyValueRepository})
    : _repo = keyValueRepository;

  Future<void> load() async {
    Log.trace("loading page sheet settings");
    _bookmarksOnly =
        (await _repo.loadBool(_bookmarksOnlyKey)) ?? _bookmarksOnlyDefault;
    notifyListeners();
  }

  set bookmarksOnly(bool value) {
    if (value == _bookmarksOnly) return;
    Log.debug("page sheet bookmarks only: $value");
    _bookmarksOnly = value;
    notifyListeners();
    _repo.store(_bookmarksOnlyKey, _bookmarksOnly);
  }
}
