/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:material_ui/material_ui.dart';
import 'package:sheetopia/ui/common/rounded_list_tile.dart';
import 'package:sheetopia/ui/common/sheetopia_dialog.dart';

class ChoiceOption<T> {
  final T value;
  final String title;
  final String? subtitle;
  final Widget? leading;

  const ChoiceOption({
    required this.value,
    required this.title,
    this.subtitle,
    this.leading,
  });
}

class ChoiceTiles<T> extends StatelessWidget {
  final List<ChoiceOption<T>> options;
  final void Function(T value) onSelected;

  const ChoiceTiles({
    super.key,
    required this.options,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    final subtitleSize = Theme.of(context).textTheme.bodySmall?.fontSize ?? 12;
    final scale =
        MediaQuery.textScalerOf(context).scale(subtitleSize) / subtitleSize;
    return Column(
      spacing: 2,
      children: [
        for (final option in options)
          RoundedListTile(
            title: option.title,
            subtitle: option.subtitle == null ? null : Text(option.subtitle!),
            subtitleMaxLines: 2,
            tooltip: false,
            height: (option.subtitle == null ? 55 : 70) * scale,
            leading: option.leading,
            onTap: () => onSelected(option.value),
          ),
      ],
    );
  }
}

class ChoiceDialog<T> extends StatelessWidget {
  final String title;
  final List<ChoiceOption<T>> options;

  const ChoiceDialog._({required this.title, required this.options});

  static Future<T?> show<T>(
    BuildContext context, {
    required String title,
    required List<ChoiceOption<T>> options,
  }) {
    return showSheetopiaDialog<T>(
      context: context,
      builder: (context) => ChoiceDialog<T>._(title: title, options: options),
    );
  }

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
            title,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.headlineSmall,
          ),
          Flexible(
            child: SingleChildScrollView(
              child: ChoiceTiles(
                options: options,
                onSelected: (value) => Navigator.pop(context, value),
              ),
            ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              OutlinedButton(
                onPressed: () => Navigator.pop(context),
                child: const Text("Cancel"),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
