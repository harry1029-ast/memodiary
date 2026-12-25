import 'dart:async';
import 'package:flutter/widgets.dart';
import '../../../core/database/app_database.dart';
import '../services/editor_pagination_coordinator.dart';

enum AutosaveStatus { saved, saving, unsaved }

/// Manages background autosave of entry title, unified Quill Delta, and plain text to SQLite
/// with debounced (2s) and periodic (≤10s) timers.
class EditorAutosaveManager {
  final AppDatabase database;
  final String entryId;
  final EditorPaginationCoordinator coordinator;
  final TextEditingController? titleController;
  final Duration debounceDuration;
  final Duration periodicDuration;

  Timer? _debounceTimer;
  Timer? _periodicTimer;
  bool _isDirty = false;
  bool _isDisposed = false;
  Future<bool>? _saveInFlight;

  final ValueNotifier<AutosaveStatus> statusNotifier =
      ValueNotifier<AutosaveStatus>(AutosaveStatus.saved);

  EditorAutosaveManager({
    required this.database,
    required this.entryId,
    required this.coordinator,
    this.titleController,
    this.debounceDuration = const Duration(seconds: 2),
    this.periodicDuration = const Duration(seconds: 8),
  }) {
    _init();
  }

  void _init() {
    titleController?.addListener(_handleTitleChange);
    coordinator.contentRevision.addListener(_handleContentRevisionChange);

    _periodicTimer = Timer.periodic(periodicDuration, (timer) {
      if (_isDirty) {
        saveDraft();
      }
    });
  }

  void _handleTitleChange() {
    _scheduleDebounce();
  }

  void _handleContentRevisionChange() {
    _scheduleDebounce();
  }

  /// Explicitly marks the autosave manager dirty, scheduling a debounced save.
  void markDirty() {
    _scheduleDebounce();
  }

  void _scheduleDebounce() {
    _isDirty = true;
    statusNotifier.value = AutosaveStatus.unsaved;

    _debounceTimer?.cancel();
    _debounceTimer = Timer(debounceDuration, () {
      if (_isDirty) {
        saveDraft();
      }
    });
  }

  /// Immediately serializes title, unified Delta JSON, and plain text, then saves to database.
  ///
  /// Returns whether everything typed before the call is stored. A save already
  /// in flight is awaited first, so its failure is retried rather than missed.
  Future<bool> saveDraft({bool force = false}) async {
    while (_saveInFlight != null) {
      await _saveInFlight;
    }
    if (_isDisposed) return !_isDirty;
    if (!_isDirty && !force) return true;

    final save = _writeDraft();
    _saveInFlight = save;
    try {
      return await save;
    } finally {
      _saveInFlight = null;
    }
  }

  /// Saves until nothing is left unsaved, including anything typed while a save
  /// was running. Returns false as soon as one save fails.
  Future<bool> saveBeforeLeaving() async {
    var isSaved = await saveDraft(force: true);
    while (isSaved && _isDirty && !_isDisposed) {
      isSaved = await saveDraft();
    }
    return isSaved;
  }

  Future<bool> _writeDraft() async {
    _debounceTimer?.cancel();
    // Cleared before the write, so an edit made while it runs is noticed.
    _isDirty = false;
    statusNotifier.value = AutosaveStatus.saving;

    try {
      final draft = _currentDraft();
      final (deltaJson, plainText, titleText) = draft;

      await database.transaction(() async {
        if (titleText != null) {
          await database.entriesDao.updateEntryMetadata(
            entryId,
            title: titleText,
          );
        }
        await database.entriesDao.updateEntryContent(
          entryId,
          deltaJson,
          plainText,
        );
      });
      // Documents report an edit a microtask late, so one already in this draft
      // can mark it dirty again: only a real difference keeps it unsaved.
      if (_isDirty && !_isDisposed) _isDirty = _currentDraft() != draft;
      return true;
    } catch (error, stackTrace) {
      debugPrint('Error saving entry draft: $error\n$stackTrace');
      _isDirty = true;
      return false;
    } finally {
      if (!_isDisposed) {
        statusNotifier.value = _isDirty ? AutosaveStatus.unsaved : AutosaveStatus.saved;
      }
    }
  }

  (String, String, String?) _currentDraft() {
    final (deltaJson, plainText) = coordinator.reSynthesize();
    return (deltaJson, plainText, titleController?.text.trim());
  }

  void dispose() {
    _isDisposed = true;
    _debounceTimer?.cancel();
    _periodicTimer?.cancel();
    titleController?.removeListener(_handleTitleChange);
    coordinator.contentRevision.removeListener(_handleContentRevisionChange);
    statusNotifier.dispose();
  }
}
