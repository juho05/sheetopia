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
import 'package:provider/provider.dart';
import 'package:sheetopia/data/repositories/scores/tag.dart';
import 'package:sheetopia/data/services/database/tags_table.dart';
import 'package:sheetopia/ui/common/confirmation.dart';
import 'package:sheetopia/ui/common/search_input.dart';
import 'package:sheetopia/ui/common/sheetopia_dialog.dart';
import 'package:sheetopia/ui/common/tag_badge.dart';
import 'package:sheetopia/ui/edit_score/add_tags_viewmodel.dart';
import 'package:sheetopia/ui/edit_score/edit_tag_dialog.dart';

class AddTagsDialog extends StatelessWidget {
  final AddTagsViewModel viewModel;
  final String title;
  final String addBtnText;
  final bool enableTagManagement;
  final bool enableCreateTagFromSearch;
  final TagType type;

  const AddTagsDialog._({
    required this.viewModel,
    required this.enableCreateTagFromSearch,
    required this.type,
    this.enableTagManagement = true,
    this.title = "Add tags",
    this.addBtnText = "Add",
  });

  static Future<List<Tag>?> show(
    BuildContext context, {
    required TagType type,
    required bool enableCreateTagFromSearch,
    bool enableTagManagement = true,
    Set<Tag> alreadySelected = const {},
    String title = "Add tags",
    String addBtnText = "Add",
  }) async {
    final viewModel = AddTagsViewModel(
      scoreTags: alreadySelected,
      repo: context.read(),
      type: type,
    );
    return showSheetopiaDialog<List<Tag>>(
      context: context,
      builder: (context) => AddTagsDialog._(
        viewModel: viewModel,
        enableTagManagement: enableTagManagement,
        enableCreateTagFromSearch: enableCreateTagFromSearch,
        type: type,
        title: title,
        addBtnText: addBtnText,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SheetopiaDialog(
      child: ListenableBuilder(
        listenable: viewModel,
        builder: (context, child) {
          final showCreate =
              (viewModel.manageTagsMode || enableCreateTagFromSearch) &&
              viewModel.currentFilter.isNotEmpty;
          return PopScope(
            canPop: !viewModel.manageTagsMode,
            onPopInvokedWithResult: (didPop, result) {
              if (!didPop && viewModel.manageTagsMode) {
                viewModel.exitManageTagsMode();
              }
            },
            child: Column(
              mainAxisSize: MainAxisSize.min,
              spacing: 8,
              children: [
                Stack(
                  alignment: AlignmentGeometry.center,
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 64),
                      child: Text(
                        viewModel.manageTagsMode ? "Manage tags" : title,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.headlineSmall,
                      ),
                    ),
                    if (viewModel.manageTagsMode)
                      Align(
                        alignment: AlignmentGeometry.topLeft,
                        child: IconButton(
                          onPressed: () => viewModel.exitManageTagsMode(),
                          icon: const Icon(Symbols.arrow_back),
                        ),
                      ),
                    if (!viewModel.manageTagsMode && enableTagManagement)
                      Align(
                        alignment: AlignmentGeometry.topRight,
                        child: IconButton(
                          onPressed: () => viewModel.enterManageTagsMode(),
                          icon: const Icon(Symbols.edit),
                        ),
                      ),
                  ],
                ),
                SearchInput(
                  label: viewModel.manageTagsMode || enableCreateTagFromSearch
                      ? "Search or create"
                      : "Search",
                  debounce: const Duration(milliseconds: 50),
                  onSearch: (query) {
                    viewModel.filter(query);
                  },
                ),
                Flexible(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight:
                          max(
                            1,
                            ((showCreate ? 1 : 0) + viewModel.results.length),
                          ) *
                          _TagListItem.verticalExtent,
                    ),
                    child: showCreate || viewModel.results.isNotEmpty
                        ? Material(
                            type: MaterialType.transparency,
                            child: ListView.builder(
                              itemExtent: _TagListItem.verticalExtent,
                              padding: EdgeInsets.zero,
                              itemCount:
                                  viewModel.results.length +
                                  (showCreate ? 1 : 0),
                              itemBuilder: (context, index) {
                                if (index == 0 && showCreate) {
                                  final filter = viewModel.currentFilter;
                                  return Padding(
                                    padding: const EdgeInsets.only(bottom: 8),
                                    child: SizedBox(
                                      height: _TagListItem.verticalExtent - 8,
                                      child: InkWell(
                                        borderRadius: BorderRadius.circular(5),
                                        onTap: () async {
                                          final tag =
                                              await EditTagDialog.showCreate(
                                                context,
                                                type: type,
                                                name: filter,
                                              );
                                          if (!context.mounted || tag == null) {
                                            return;
                                          }
                                          viewModel.createdTag(tag);
                                        },
                                        child: Container(
                                          decoration: BoxDecoration(
                                            borderRadius: BorderRadius.circular(
                                              5,
                                            ),
                                            border: BoxBorder.all(
                                              color: theme.colorScheme.primary,
                                              width: 1,
                                            ),
                                          ),
                                          child: Padding(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 4,
                                            ),
                                            child: Row(
                                              mainAxisSize: MainAxisSize.max,
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.center,
                                              children: [
                                                Text("Create tag '$filter'…"),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  );
                                }
                                if (showCreate) {
                                  index--;
                                }
                                final t = viewModel.results[index];
                                if (viewModel.manageTagsMode) {
                                  return _ManageTagListItem(
                                    tag: t,
                                    onEdit: () async {
                                      final edited =
                                          await EditTagDialog.showEdit(
                                            context,
                                            t,
                                            type: type,
                                          );
                                      if (!edited) return;
                                      await viewModel.editedTag();
                                    },
                                    onDelete: () async {
                                      final confirmation =
                                          await ConfirmationDialog.showYesNo(
                                            context,
                                            message: "Delete '${t.name}'?",
                                          );
                                      if (confirmation != true) return;
                                      await viewModel.deleteTag(t);
                                    },
                                  );
                                }
                                return _TagListItem(
                                  tag: t,
                                  selected: viewModel.selected.contains(t),
                                  onSelect: () => viewModel.select(t),
                                  onDeselect: () => viewModel.deselect(t),
                                );
                              },
                            ),
                          )
                        : Center(
                            child: Text(
                              viewModel.manageTagsMode ||
                                      enableCreateTagFromSearch
                                  ? "Use the search bar to create a new tag."
                                  : "No tags found.",
                              textAlign: TextAlign.center,
                            ),
                          ),
                  ),
                ),
                if (!viewModel.manageTagsMode) const Divider(height: 1),
                if (!viewModel.manageTagsMode)
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        "${viewModel.selected.length} ${viewModel.selected.length == 1 ? "tag" : "tags"} selected",
                      ),
                      if (viewModel.selected.isEmpty)
                        OutlinedButton(
                          onPressed: () {
                            Navigator.pop(context, null);
                          },
                          child: const Text("Cancel"),
                        ),
                      if (viewModel.selected.isNotEmpty)
                        FilledButton(
                          onPressed: () {
                            Navigator.pop(context, viewModel.selected.toList());
                          },
                          child: Text(addBtnText),
                        ),
                    ],
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _TagListItem extends StatelessWidget {
  static const double verticalExtent = 42;

  final Tag tag;
  final bool selected;

  final void Function() onSelect;
  final void Function() onDeselect;

  const _TagListItem({
    required this.tag,
    required this.selected,
    required this.onSelect,
    required this.onDeselect,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: verticalExtent,
      child: InkWell(
        onTap: selected ? onDeselect : onSelect,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            spacing: 12,
            mainAxisSize: MainAxisSize.max,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Icon(
                selected ? Symbols.check_box : Symbols.check_box_outline_blank,
                fill: selected ? 1 : 0,
              ),
              Flexible(child: TagBadge(tag: tag)),
            ],
          ),
        ),
      ),
    );
  }
}

class _ManageTagListItem extends StatelessWidget {
  static const double verticalExtent = 42;

  final Tag tag;

  final void Function() onEdit;
  final void Function() onDelete;

  const _ManageTagListItem({
    required this.tag,
    required this.onEdit,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SizedBox(
      height: verticalExtent,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Row(
          mainAxisSize: MainAxisSize.max,
          crossAxisAlignment: CrossAxisAlignment.center,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Flexible(child: TagBadge(tag: tag)),
            Row(
              children: [
                IconButton(
                  onPressed: onDelete,
                  color: theme.colorScheme.error,
                  icon: const Icon(Symbols.delete),
                ),
                IconButton(onPressed: onEdit, icon: const Icon(Symbols.edit)),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
