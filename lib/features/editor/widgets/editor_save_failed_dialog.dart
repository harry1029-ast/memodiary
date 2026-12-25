import 'package:flutter/material.dart';

/// Shown when the draft could not be written while leaving the editor, so the
/// diarist never loses text without being told.
class EditorSaveFailedDialog extends StatelessWidget {
  const EditorSaveFailedDialog({super.key});

  /// Returns true only if the diarist chose to leave without saving; dismissing
  /// the dialog by tapping outside keeps the editor open.
  static Future<bool> confirmDiscard(BuildContext context) async {
    final shouldDiscard = await showDialog<bool>(
      context: context,
      builder: (_) => const EditorSaveFailedDialog(),
    );
    return shouldDiscard ?? false;
  }

  @override
  Widget build(BuildContext context) {
    const minTapSize = Size(44, 44);
    return AlertDialog(
      key: const Key('editor_save_failed_dialog'),
      title: const Text('保存失败'),
      content: Text(
        '刚才写的内容还没有保存。可以继续编辑，稍后再试；如果直接离开，未保存的内容会丢失。',
        style: Theme.of(context).textTheme.bodyMedium,
      ),
      actionsOverflowDirection: VerticalDirection.down,
      actions: [
        FilledButton(
          key: const Key('editor_save_failed_continue_button'),
          style: FilledButton.styleFrom(minimumSize: minTapSize),
          onPressed: () => Navigator.pop(context, false),
          child: const Text('继续编辑'),
        ),
        TextButton(
          key: const Key('editor_save_failed_discard_button'),
          style: TextButton.styleFrom(minimumSize: minTapSize),
          onPressed: () => Navigator.pop(context, true),
          child: const Text('不保存，直接离开'),
        ),
      ],
    );
  }
}
