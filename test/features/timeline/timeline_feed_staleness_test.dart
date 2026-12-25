import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memodiary/core/database/app_database.dart';
import 'package:memodiary/core/services/media_sandbox_service.dart';
import 'package:memodiary/features/timeline/widgets/chronicle_desk_feed.dart';

import '../../helpers/sql_capture_interceptor.dart';
import '../../helpers/timeline_test_harness.dart';

void main() {
  late AppDatabase db;
  late QueryGate gate;

  setUp(() async {
    gate = QueryGate();
    db = AppDatabase.forTesting(
      NativeDatabase.memory().interceptWith(
        SqlCaptureInterceptor(onBeforeSelect: gate.onBeforeQuery),
      ),
    );
    // 60 daily entries: entry_0 is the newest, entry_59 the oldest.
    for (var index = 0; index < 60; index++) {
      await db.entriesDao.createEntry(
        EntriesCompanion.insert(
          id: 'entry_$index',
          notebookId: 'notebook_default',
          templateId: 'template_minimalist_white',
          title: Value('Entry $index'),
          contentDelta: jsonEncode([
            {'insert': 'Body $index\n'},
          ]),
          plainText: 'Body $index',
          entryDate: DateTime(2026, 11, 20, 12).subtract(Duration(days: index)),
        ),
      );
    }
  });

  tearDown(() => db.close());

  /// A page of the feed is the only summary query with an `OFFSET`.
  bool isFeedPage(String statement) =>
      statement.contains('from "entries"') && statement.contains('offset');

  List<String> feedIds(WidgetTester tester) => tester
      .widget<ChronicleDeskScrollBody>(find.byType(ChronicleDeskScrollBody))
      .feedData
      .entries
      .map((summary) => summary.id)
      .toList();

  void toggleSort(WidgetTester tester) => tester
      .widget<ChronicleDeskScrollBody>(find.byType(ChronicleDeskScrollBody))
      .callbacks
      .onToggleSort();

  Future<void> pumpScreen(WidgetTester tester) => pumpTimelineScreen(
        tester,
        database: db,
        mediaService: MediaSandboxService(),
        surfaceSize: const Size(360, 780),
      );

  final oldestTwenty = [for (var index = 59; index >= 40; index--) 'entry_$index'];
  final newestTwenty = [for (var index = 0; index < 20; index++) 'entry_$index'];

  testWidgets('a page still loading when the sort changes is not appended to the new feed', (tester) async {
    await pumpScreen(tester);
    expect(feedIds(tester), newestTwenty);

    gate.holdNext(isFeedPage);
    final position = tester.state<ScrollableState>(find.byType(Scrollable).first).position;
    position.jumpTo(position.maxScrollExtent);
    await tester.pump();
    expect(gate.isHolding, isTrue);
    // The first extent was an estimate; now that the end is laid out, reach it.
    position.jumpTo(position.maxScrollExtent);
    await tester.pump();

    // The held page keeps its spinner turning, so this cannot settle yet.
    toggleSort(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(feedIds(tester), oldestTwenty);
    gate.release();
    await tester.pumpAndSettle();

    // Still at the end of the feed, so the next page of the new order follows.
    expect(feedIds(tester), [for (var index = 59; index >= 20; index--) 'entry_$index']);
  });

  testWidgets('of two quick filter changes the last one tapped wins', (tester) async {
    await pumpScreen(tester);

    gate.holdNext(isFeedPage);
    toggleSort(tester);
    await tester.pump();
    expect(gate.isHolding, isTrue);
    toggleSort(tester);
    await tester.pumpAndSettle();
    gate.release();
    await tester.pumpAndSettle();

    expect(feedIds(tester), newestTwenty);
  });

  testWidgets('a scrubber jump still loading when the sort changes does not restore the old feed', (tester) async {
    await pumpScreen(tester);

    gate.holdNext(isFeedPage);
    final body = tester.widget<ChronicleDeskScrollBody>(find.byType(ChronicleDeskScrollBody));
    unawaited(Future<void>.value(body.callbacks.onScrubberJump!(35)));
    await tester.pump();
    expect(gate.isHolding, isTrue);

    toggleSort(tester);
    await tester.pumpAndSettle();
    gate.release();
    await tester.pumpAndSettle();

    expect(feedIds(tester).take(20), oldestTwenty);
    expect(feedIds(tester), isNot(contains('entry_0')));
  });
}
