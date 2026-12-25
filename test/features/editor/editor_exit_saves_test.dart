import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:memodiary/core/database/app_database.dart';
import 'package:memodiary/features/editor/screens/entry_editor_screen.dart';

import '../../helpers/editor_test_harness.dart';
import '../../helpers/staged_editor_fixture.dart';
import '../../helpers/widget_test_helpers.dart';

const _entryId = 'exit_saves_entry';
const _originalTitle = '孤山访梅';
const _editedTitle = '断桥残雪';
const _retypedTitle = '断桥残雪，再访';

void main() {
  final fixture = StagedEditorFixture(entryId: _entryId);

  setUp(fixture.setUp);
  tearDown(fixture.tearDown);

  Finder editorScreen() => find.byType(EntryEditorScreen);
  Finder launcher() => find.byKey(const Key('launch_editor'));
  Finder doneButton() => find.byKey(const Key('editor_seal_done_btn'));
  Finder saveFailedDialog() => find.byKey(const Key('editor_save_failed_dialog'));

  Future<void> openEditor(WidgetTester tester, {bool settle = true}) => pumpEntryEditorScreen(
        tester,
        database: fixture.database,
        mediaSandboxService: fixture.sandboxService,
        entryId: _entryId,
        viewportSize: const Size(360, 780),
        launchFromRoute: true,
        settle: settle,
      );

  /// Edits the title without letting the 2s autosave debounce elapse.
  Future<void> editTitle(WidgetTester tester) async {
    await tester.enterText(find.widgetWithText(TextField, _originalTitle), _editedTitle);
    await tester.pump();
  }

  Future<void> systemBack(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }

  Future<Entry> savedEntry() async => (await fixture.database.entriesDao.getEntryById(_entryId))!;

  Future<void> breakSaving() => fixture.database.customStatement(
        "CREATE TRIGGER refuse_saves BEFORE UPDATE ON entries BEGIN SELECT RAISE(ABORT, 'disk full'); END",
      );
  Future<void> repairSaving() => fixture.database.customStatement('DROP TRIGGER refuse_saves');

  testWidgets('system Back right after typing saves the text before leaving', (tester) async {
    await openEditor(tester);
    await editTitle(tester);
    await systemBack(tester);

    expect(editorScreen(), findsNothing);
    expect((await savedEntry()).title, _editedTitle);
  });

  testWidgets('system Back with nothing unsaved leaves at once', (tester) async {
    await openEditor(tester);
    await systemBack(tester);

    expect(editorScreen(), findsNothing);
    expect(launcher(), findsOneWidget);
  });

  testWidgets('system Back keeps staged items without the exit reminder', (tester) async {
    await fixture.seedStagedPhotos(1);
    await openEditor(tester);
    await editTitle(tester);
    await systemBack(tester);

    expect(find.byKey(const Key('staged_exit_reminder')), findsNothing);
    expect(editorScreen(), findsNothing);
    expect(await fixture.database.mediaOcrDao.getMediaForEntry(_entryId), hasLength(1));
  });

  testWidgets('system Back while the entry is still loading leaves cleanly', (tester) async {
    fixture.queryGate.holdNext((statement) => statement.contains('media_attachments'));
    await openEditor(tester, settle: false);
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await systemBack(tester);
    fixture.queryGate.release();
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(editorScreen(), findsNothing);
  });

  testWidgets('tapping ✓ twice leaves only the editor', (tester) async {
    await openEditor(tester);
    await tester.tap(doneButton());
    await tester.tap(doneButton());
    await tester.pumpAndSettle();

    expect(editorScreen(), findsNothing);
    expect(launcher(), findsOneWidget);
  });

  testWidgets('text typed while ✓ is saving is stored too', (tester) async {
    await openEditor(tester);
    await editTitle(tester);
    fixture.queryGate.holdNext((statement) => statement.contains('update "entries"'));
    await tester.tap(doneButton());
    await tester.pump();
    expect(fixture.queryGate.isHolding, isTrue);
    await tester.enterText(find.widgetWithText(TextField, _editedTitle), _retypedTitle);
    fixture.queryGate.release();
    await tester.pumpAndSettle();

    expect(editorScreen(), findsNothing);
    expect((await savedEntry()).title, _retypedTitle);
  });

  testWidgets('✓ works again after removing staged items failed', (tester) async {
    await fixture.seedStagedPhotos(1);
    await openEditor(tester);
    await fixture.database.customStatement(
      "CREATE TRIGGER refuse_removal BEFORE DELETE ON media_attachments BEGIN SELECT RAISE(ABORT, 'disk full'); END",
    );
    await tester.tap(doneButton());
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('staged_exit_discard_button')));
    await tester.pumpAndSettle();
    expect(find.text('照片没能移除，下次打开时仍会在待选照片里'), findsOneWidget);
    expect(editorScreen(), findsOneWidget);

    await fixture.database.customStatement('DROP TRIGGER refuse_removal');
    await tester.tap(doneButton());
    await tester.pumpAndSettle();
    expect(editorScreen(), findsNothing);
  });

  final exitPaths = <String, Future<void> Function(WidgetTester)>{
    'system Back': systemBack,
    '✓ done': (tester) async {
      await tester.tap(doneButton());
      await tester.pumpAndSettle();
    },
  };

  for (final exitPath in exitPaths.entries) {
    testWidgets('a failed save via ${exitPath.key} says so and keeps the text for a retry', (tester) async {
      await openEditor(tester);
      await breakSaving();
      await editTitle(tester);
      await exitPath.value(tester);

      expect(saveFailedDialog(), findsOneWidget);
      expect(editorScreen(), findsOneWidget);
      await expectAccessibleTapTargets(tester, within: saveFailedDialog());

      await tester.tap(find.byKey(const Key('editor_save_failed_continue_button')));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextField, _editedTitle), findsOneWidget);

      await repairSaving();
      await exitPath.value(tester);
      expect(editorScreen(), findsNothing);
      expect((await savedEntry()).title, _editedTitle);
    });
  }

  testWidgets('after a failed save the diarist can still leave without saving', (tester) async {
    await openEditor(tester);
    await breakSaving();
    await editTitle(tester);
    await systemBack(tester);
    await tester.tap(find.byKey(const Key('editor_save_failed_discard_button')));
    await tester.pumpAndSettle();

    expect(editorScreen(), findsNothing);
    expect((await savedEntry()).title, _originalTitle);
  });
}
