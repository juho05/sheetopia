/*
 * Copyright 2025-2026 Julian Hofmann (+ Sheetopia contributors).
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

import 'package:material_ui/material_ui.dart';
import 'package:sheetopia/ui/common/sheetopia_dialog.dart';

class NameDialog extends StatefulWidget {
  final String title;
  final String confirmLabel;
  final String initialName;
  final String? Function(String name)? validate;

  const NameDialog._({
    required this.title,
    required this.confirmLabel,
    required this.initialName,
    this.validate,
  });

  static Future<String?> show(
    BuildContext context, {
    required String title,
    required String confirmLabel,
    String initialName = "",
    String? Function(String name)? validate,
  }) {
    return showSheetopiaDialog<String>(
      context: context,
      builder: (context) => NameDialog._(
        title: title,
        confirmLabel: confirmLabel,
        initialName: initialName,
        validate: validate,
      ),
    );
  }

  @override
  State<NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<NameDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialName,
  );
  final FocusNode _focus = FocusNode();

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  String get _name => _controller.text.trim();

  String? get _error => widget.validate?.call(_name);

  bool get _valid => _name.isNotEmpty && _error == null;

  void _submit() {
    if (!_valid) return;
    Navigator.pop(context, _name);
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
            widget.title,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.headlineSmall,
          ),
          const SizedBox(height: 4),
          Flexible(
            child: SingleChildScrollView(
              child: TextField(
                controller: _controller,
                focusNode: _focus,
                autofocus: true,
                textInputAction: TextInputAction.done,
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => _submit(),
                onTapOutside: (event) => _focus.unfocus(),
                decoration: InputDecoration(
                  border: const OutlineInputBorder(),
                  labelText: "Name",
                  errorText: _error,
                ),
              ),
            ),
          ),
          Row(
            spacing: 8,
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              OutlinedButton(
                onPressed: () => Navigator.pop(context),
                child: const Text("Cancel"),
              ),
              FilledButton(
                onPressed: _valid ? _submit : null,
                child: Text(widget.confirmLabel),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
