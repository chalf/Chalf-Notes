// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/material.dart';

import '../../../app/l10n.dart';
import '../../../domain/embeds.dart';

/// Shows a responsive dialog allowing the user to pick row/column counts
/// (default 3×3) and header row toggle before inserting a table embed.
Future<TableEmbedData?> showInsertTableDialog(BuildContext context) {
  return showDialog<TableEmbedData>(
    context: context,
    builder: (_) => const _InsertTableDialog(),
  );
}

class _InsertTableDialog extends StatefulWidget {
  const _InsertTableDialog();

  @override
  State<_InsertTableDialog> createState() => _InsertTableDialogState();
}

class _InsertTableDialogState extends State<_InsertTableDialog> {
  static const int _maxPickerRows = 20;
  static const int _maxPickerCols = 12;

  int _rows = 3;
  int _cols = 3;
  bool _headingRow = true;

  @override
  Widget build(BuildContext context) {
    final strings = AppStrings.of(context);
    final theme = Theme.of(context);

    return AlertDialog(
      title: Text(strings.tableCreateTitle),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _StepperRow(
              label: strings.tableRowsLabel,
              value: _rows,
              min: kMinTableRows,
              max: _maxPickerRows,
              decrementKey: const Key('table_rows_dec'),
              incrementKey: const Key('table_rows_inc'),
              onChanged: (v) => setState(() => _rows = v),
            ),
            const SizedBox(height: 8),
            _StepperRow(
              label: strings.tableColsLabel,
              value: _cols,
              min: kMinTableCols,
              max: _maxPickerCols,
              decrementKey: const Key('table_cols_dec'),
              incrementKey: const Key('table_cols_inc'),
              onChanged: (v) => setState(() => _cols = v),
            ),
            const SizedBox(height: 8),
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: Text(
                strings.tableHeaderRowLabel,
                style: theme.textTheme.bodyMedium,
              ),
              value: _headingRow,
              onChanged: (v) => setState(() => _headingRow = v),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(strings.cancelAction),
        ),
        FilledButton(
          key: const Key('table_insert_confirm_button'),
          onPressed: () {
            Navigator.of(context).pop(
              TableEmbedData.empty(
                rows: _rows,
                cols: _cols,
                headingRow: _headingRow,
              ),
            );
          },
          child: Text(strings.tableInsertAction),
        ),
      ],
    );
  }
}

class _StepperRow extends StatelessWidget {
  const _StepperRow({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.decrementKey,
    required this.incrementKey,
    required this.onChanged,
  });

  final String label;
  final int value;
  final int min;
  final int max;
  final Key decrementKey;
  final Key incrementKey;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Expanded(
          child: Text(
            label,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium,
          ),
        ),
        IconButton(
          key: decrementKey,
          visualDensity: VisualDensity.compact,
          icon: const Icon(Icons.remove_circle_outline_rounded),
          onPressed: value > min ? () => onChanged(value - 1) : null,
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 28),
          child: Text(
            '$value',
            textAlign: TextAlign.center,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        IconButton(
          key: incrementKey,
          visualDensity: VisualDensity.compact,
          icon: const Icon(Icons.add_circle_outline_rounded),
          onPressed: value < max ? () => onChanged(value + 1) : null,
        ),
      ],
    );
  }
}
