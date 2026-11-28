/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:sheetopia/data/repositories/setlists/setlist.dart';
import 'package:sheetopia/data/repositories/setlists/setlists_repository.dart';

class SetlistsViewModel extends ChangeNotifier {
  final SetlistsRepository _repo;

  List<Setlist> _setlists = [];
  bool _loading = true;

  StreamSubscription? _updatedSub;

  List<Setlist> get setlists => _setlists;

  List<String> get loadedSetlistIds => [for (final s in _setlists) s.id];

  bool get loading => _loading;

  int? _totalCount;

  int? get totalCount => _totalCount;

  int? get resultCount => _loading ? null : _setlists.length;

  String _filterSearch = "";

  bool get isFiltered => _filterSearch.isNotEmpty;

  set filterSearch(String filter) {
    if (_filterSearch == filter) return;
    _filterSearch = filter;
    load();
  }

  SetlistsViewModel({required this._repo}) {
    _updatedSub = _repo.updatedSetlistIds.listen((_) => load());
    load();
  }

  Future<void> load() async {
    _setlists = await _repo.getSetlists(filter: _filterSearch);
    _totalCount = isFiltered ? await _repo.countSetlists() : _setlists.length;
    _loading = false;
    notifyListeners();
  }

  Future<void> rename(String id, String name) => _repo.renameSetlist(id, name);

  String suggestedCopyName(String id) {
    final current = _setlists.firstWhere(
      (s) => s.id == id,
      orElse: () => throw StateError("Setlist $id not loaded"),
    );
    final base = "${current.name} copy";
    if (!_setlists.any((s) => s.name == base)) return base;
    var i = 2;
    while (_setlists.any((s) => s.name == "$base ($i)")) {
      i++;
    }
    return "$base ($i)";
  }

  Future<void> copy(String id, String name) =>
      _repo.copySetlist(id, name: name);

  Future<void> delete(String id) => _repo.deleteSetlist(id);

  @override
  void dispose() {
    _updatedSub?.cancel();
    super.dispose();
  }
}
