/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:material_ui/material_ui.dart';
import 'package:sheetopia/data/repositories/scores/score_bookmark.dart';
import 'package:sheetopia/ui/common/sheetopia_dialog.dart';

sealed class BookmarkDialogResult {
  const BookmarkDialogResult();
}

class BookmarkSaved extends BookmarkDialogResult {
  final String label;

  const BookmarkSaved(this.label);
}

class BookmarkRemoved extends BookmarkDialogResult {
  const BookmarkRemoved();
}

class BookmarkDialog extends StatefulWidget {
  final int page;
  final ScoreBookmark? bookmark;

  const BookmarkDialog._({required this.page, required this.bookmark});

  static Future<BookmarkDialogResult?> show(
    BuildContext context, {
    required int page,
    ScoreBookmark? bookmark,
  }) {
    return showSheetopiaDialog<BookmarkDialogResult>(
      context: context,
      builder: (context) => BookmarkDialog._(page: page, bookmark: bookmark),
    );
  }

  @override
  State<BookmarkDialog> createState() => _BookmarkDialogState();
}

class _BookmarkDialogState extends State<BookmarkDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.bookmark?.label ?? "",
  );
  final FocusNode _focus = FocusNode();

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _save() =>
      Navigator.pop(context, BookmarkSaved(_controller.text.trim()));

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SheetopiaDialog(
      maxWidth: 480,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: 8,
        children: [
          Text(
            "Bookmark page ${widget.page + 1}",
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.headlineSmall,
          ),
          Flexible(
            child: SingleChildScrollView(
              child: TextField(
                controller: _controller,
                focusNode: _focus,
                textCapitalization: TextCapitalization.sentences,
                onTapOutside: (_) => _focus.unfocus(),
                onSubmitted: (_) => _save(),
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                  labelText: "Name (optional)",
                ),
              ),
            ),
          ),
          Row(
            spacing: 8,
            children: [
              if (widget.bookmark != null)
                TextButton(
                  onPressed: () =>
                      Navigator.pop(context, const BookmarkRemoved()),
                  style: TextButton.styleFrom(
                    foregroundColor: theme.colorScheme.error,
                  ),
                  child: const Text("Remove"),
                ),
              const Spacer(),
              OutlinedButton(
                onPressed: () => Navigator.pop(context),
                child: const Text("Cancel"),
              ),
              FilledButton(onPressed: _save, child: const Text("Save")),
            ],
          ),
        ],
      ),
    );
  }
}
