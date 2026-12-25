import 'dart:async';

import 'package:drift/drift.dart';

/// Shared Drift [QueryInterceptor] capturing executed `SELECT` statements and
/// bind arguments for SQL projection and query-shape assertions.
class SqlCaptureInterceptor extends QueryInterceptor {
  /// Optional async hook invoked before each `SELECT` executes (e.g. to pause
  /// an in-flight query in concurrency/coalescing tests).
  final Future<void> Function(String statement, List<Object?> args)?
      onBeforeSelect;

  /// Same as [onBeforeSelect], for each `UPDATE`.
  final Future<void> Function(String statement, List<Object?> args)?
      onBeforeUpdate;

  final List<(String sql, List<Object?> args)> executedSelects = [];

  SqlCaptureInterceptor({this.onBeforeSelect, this.onBeforeUpdate});

  List<String> get executedSql =>
      executedSelects.map((entry) => entry.$1).toList(growable: false);

  void clear() => executedSelects.clear();

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    if (onBeforeSelect != null) {
      await onBeforeSelect!(statement, args);
    }
    executedSelects.add((statement, List<Object?>.unmodifiable(args)));
    return super.runSelect(executor, statement, args);
  }

  @override
  Future<int> runUpdate(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    await onBeforeUpdate?.call(statement, args);
    return super.runUpdate(executor, statement, args);
  }
}

/// Holds back the first query matched by [holdNext] until [release], so a test
/// can act while it is still in flight. Pass [onBeforeQuery] to a
/// [SqlCaptureInterceptor] for the kinds of query to hold.
class QueryGate {
  bool Function(String statement)? _matches;
  Completer<void>? _held;

  bool get isHolding => _held != null;

  /// [matches] receives the lower-cased statement.
  void holdNext(bool Function(String statement) matches) => _matches = matches;

  Future<void> onBeforeQuery(String statement, List<Object?> args) async {
    final matches = _matches;
    if (matches == null || !matches(statement.toLowerCase())) return;
    _matches = null;
    final held = _held = Completer<void>();
    await held.future;
  }

  void release() => _held!.complete();
}
