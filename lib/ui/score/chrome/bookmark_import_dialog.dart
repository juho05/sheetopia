/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'dart:math';

import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sheetopia/ui/common/sheetopia_dialog.dart';
import 'package:sheetopia/ui/score/pdf_outline.dart';

class BookmarkImportDialog extends StatefulWidget {
  static const double _itemExtent = 42;
  static const int _maxVisibleEntries = 8;
  static const int _maxIndentDepth = 4;
  static const double _indent = 16;

  final List<OutlineEntry> entries;

  const BookmarkImportDialog._({required this.entries});

  static Future<List<OutlineEntry>?> show(
    BuildContext context, {
    required List<OutlineEntry> entries,
  }) {
    return showSheetopiaDialog<List<OutlineEntry>>(
      context: context,
      builder: (context) => BookmarkImportDialog._(entries: entries),
    );
  }

  @override
  State<BookmarkImportDialog> createState() => _BookmarkImportDialogState();
}

class _BookmarkImportDialogState extends State<BookmarkImportDialog> {
  late final Set<int> _selected = {
    for (var i = 0; i < widget.entries.length; i++) i,
  };

  void _toggle(int index) => setState(() {
    if (!_selected.remove(index)) _selected.add(index);
  });

  void _import() => Navigator.pop(context, [
    for (var i = 0; i < widget.entries.length; i++)
      if (_selected.contains(i)) widget.entries[i],
  ]);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final entries = widget.entries;
    final count = _selected.length;
    return SheetopiaDialog(
      maxWidth: 480,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: 8,
        children: [
          Text(
            "Import bookmarks",
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.headlineSmall,
          ),
          Flexible(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight:
                    min(
                      entries.length,
                      BookmarkImportDialog._maxVisibleEntries + 0.5,
                    ) *
                    BookmarkImportDialog._itemExtent,
              ),
              child: ListView.builder(
                itemExtent: BookmarkImportDialog._itemExtent,
                padding: EdgeInsets.zero,
                itemCount: entries.length,
                itemBuilder: (context, index) => _EntryItem(
                  entry: entries[index],
                  selected: _selected.contains(index),
                  onTap: () => _toggle(index),
                ),
              ),
            ),
          ),
          const Divider(height: 1),
          Row(
            spacing: 8,
            children: [
              Expanded(
                child: Text("$count selected", overflow: TextOverflow.ellipsis),
              ),
              OutlinedButton(
                onPressed: () => Navigator.pop(context),
                child: const Text("Cancel"),
              ),
              FilledButton(
                onPressed: count == 0 ? null : _import,
                child: const Text("Import"),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _EntryItem extends StatelessWidget {
  final OutlineEntry entry;
  final bool selected;
  final void Function() onTap;

  const _EntryItem({
    required this.entry,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final depth = min(entry.depth, BookmarkImportDialog._maxIndentDepth);
    return Semantics(
      checked: selected,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.only(
            left: 4 + depth * BookmarkImportDialog._indent,
            right: 4,
          ),
          child: Row(
            spacing: 12,
            children: [
              Icon(
                selected ? Symbols.check_box : Symbols.check_box_outline_blank,
                fill: selected ? 1 : 0,
              ),
              Expanded(
                child: entry.title.isEmpty
                    ? Text(
                        "Untitled",
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: muted,
                          fontStyle: FontStyle.italic,
                        ),
                      )
                    : Text(entry.title, overflow: TextOverflow.ellipsis),
              ),
              Text(
                "${entry.page + 1}",
                style: theme.textTheme.bodyMedium?.copyWith(color: muted),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
