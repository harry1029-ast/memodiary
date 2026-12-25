import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/database/app_database.dart';
import '../../../core/services/dictation_service.dart';
import '../../../core/services/media_sandbox_service.dart';
import '../../../core/theme/ink_diary_theme.dart';
import '../../templates/models/template_style.dart';
import '../controllers/editor_autosave_manager.dart';
import '../controllers/editor_chrome_controller.dart';
import '../controllers/editor_scholar_chest_binding.dart';
import '../services/editor_settings_service.dart';
import '../controllers/editor_media_binding.dart';
import '../controllers/editor_pagination_handler.dart';
import '../controllers/writing_focus_guard.dart';
import '../models/letterhead_data.dart';
import '../models/stationery_sheet_configs.dart';
import '../models/typography_settings.dart';
import '../services/audio_sanctum_service.dart';
import '../services/editor_pagination_coordinator.dart';
import '../widgets/desk_workstation/desk_palette.dart';
import '../widgets/editor_app_bar_slide.dart';
import '../widgets/editor_paper_canvas.dart';
import '../widgets/editor_media_actions.dart';
import '../widgets/editor_media_feedback.dart';
import '../widgets/editor_overlay_actions.dart';
import '../widgets/editor_save_failed_dialog.dart';
import '../widgets/editor_top_app_bar.dart';
import '../widgets/editor_writing_panels.dart';
import '../widgets/scholar_chest/scholar_chest_drawer.dart';
import '../widgets/staged_exit_reminder_dialog.dart';

/// Full-Bleed rich-text multimodal diary editor in classical Ink & Paper stationery aesthetic.
/// Decouples content (Quill Delta JSON) from presentation (Procedural Templates & Discrete Sheets).
class EntryEditorScreen extends StatefulWidget {
  final AppDatabase database;
  final MediaSandboxService mediaSandboxService;
  final String entryId;
  final DictationService? dictationService;
  final AudioSanctumService? audioSanctumService;
  final ImagePicker? imagePicker;
  final EditorSettingsService? editorSettings;

  const EntryEditorScreen({
    super.key,
    required this.database,
    required this.mediaSandboxService,
    required this.entryId,
    this.dictationService,
    this.audioSanctumService,
    this.imagePicker,
    this.editorSettings,
  });

  @override
  State<EntryEditorScreen> createState() => _EntryEditorScreenState();
}

class _EntryEditorScreenState extends State<EntryEditorScreen> {
  late final DictationService _dictationService;
  late final AudioSanctumService _audioSanctumService;
  late final ImagePicker _imagePicker;

  late final EditorPaginationCoordinator _coordinator;
  final PageController _pageController = PageController();
  final TextEditingController _titleController = TextEditingController();
  EditorAutosaveManager? _autosaveManager;
  EditorPaginationHandler? _paginationHandler;
  EditorMediaBinding? _mediaBinding;

  Template? _currentTemplate;
  TypographySettings _typography = const TypographySettings();

  bool _isLoading = true;
  bool _isLeaving = false;
  late final EditorChromeController _chrome;
  late final EditorScholarChestBinding _scholarChest;

  DateTime _entryDate = DateTime.now();
  int? _mood;
  String? _weather;
  DateTime? _unlockAt;
  Entry? _entry;
  bool _isCenterAligned = false;
  late final WritingFocusGuard _focusGuard = WritingFocusGuard(
      sheets: () => _coordinator.sheets, isKeyboardVisible: () => _chrome.isKeyboardVisible);

  QuillController get _activeController => _paginationHandler?.activeTextController ?? QuillController.basic();

  @override
  void initState() {
    super.initState();
    _dictationService = widget.dictationService ?? DictationService();
    _audioSanctumService = widget.audioSanctumService ?? AudioSanctumService();
    _imagePicker = widget.imagePicker ?? ImagePicker();
    final settings = widget.editorSettings ?? EditorSettingsService();
    _chrome = EditorChromeController(settings: settings);
    _scholarChest = EditorScholarChestBinding(
        database: widget.database, entryId: widget.entryId, audioSanctumService: _audioSanctumService, settings: settings);
    _chrome.addListener(_rebuild);
    _chrome.restorePreferences();
    _loadEntryData();
  }

  @override
  void dispose() {
    _chrome.dispose();
    _scholarChest.dispose();
    _paginationHandler?.dispose();
    _mediaBinding?.dispose();
    _pageController.dispose();
    // Assigned together once loading finishes; the editor can be left before that.
    if (_autosaveManager != null) _coordinator.dispose();
    _autosaveManager?.dispose();
    _titleController.dispose();
    if (widget.dictationService == null) _dictationService.dispose();
    if (widget.audioSanctumService == null) _audioSanctumService.dispose();
    super.dispose();
  }

  void _rebuild() => mounted ? setState(() {}) : null;

  /// Collecting always opens the workstation so the new keepsake is seen landing.
  void _collectMedia({required bool isVideo}) {
    _focusGuard.release();
    _chrome.expandWorkstation();
    final binding = _mediaBinding;
    if (binding == null) return;
    if (isVideo) {
      EditorMediaActions.handleVideoPick(
        context: context,
        imagePicker: _imagePicker,
        binding: binding,
      );
    } else {
      EditorMediaActions.handleImagePick(
        context: context,
        imagePicker: _imagePicker,
        binding: binding,
      );
    }
  }

  Future<void> _loadEntryData() async {
    try {
      final entry = await widget.database.entriesDao.getEntryById(widget.entryId);
      if (entry == null) {
        if (mounted) Navigator.pop(context);
        return;
      }
      _entry = entry;

      final templates = await widget.database.templatesDao.getAllTemplates();
      final template = templates.firstWhere(
        (item) => item.id == entry.templateId,
        orElse: () => templates.first,
      );

      final derivedTypography = TypographySettings.fromTemplate(template);
      final templateStyle = TemplateStyle.fromTemplate(template);
      final attachments =
          await widget.database.mediaOcrDao.getMediaForEntry(widget.entryId);
      if (!mounted) return;
      _coordinator = EditorPaginationCoordinator(
        typography: derivedTypography,
        templateStyle: templateStyle,
      )..initializeFromDelta(
          entry.contentDelta,
          fallbackPlainText: entry.plainText,
          attachments: attachments,
        );
      _coordinator.onOverflowUnmount =
          (unmountedItems) => EditorMediaFeedback.showOverflowUnmountNotice(context, unmountedItems);
      if (entry.legacyMountsPending) {
        _coordinator.runLegacyMountPassOnFirstLayout(
          (didMount) => _persistLegacyMountPass(entry, didMount: didMount),
        );
      }

      _titleController.text = entry.title ?? '';

      final autosave = EditorAutosaveManager(
        database: widget.database,
        entryId: widget.entryId,
        coordinator: _coordinator,
        titleController: _titleController,
      );

      final handler = EditorPaginationHandler(
        coordinator: _coordinator,
        pageController: _pageController,
        autosaveManager: autosave,
        onStateChanged: _rebuild,
      );

      if (mounted) {
        setState(() {
          _currentTemplate = template;
          _autosaveManager = autosave;
          _paginationHandler = handler;
          _mediaBinding = EditorMediaBinding(
            mediaOcrDao: widget.database.mediaOcrDao,
            mediaSandboxService: widget.mediaSandboxService,
            entryId: widget.entryId,
            coordinator: _coordinator,
            autosaveManager: autosave,
            onStateChanged: _rebuild,
          );
          _entryDate = entry.entryDate;
          _mood = entry.mood;
          _weather = entry.weather;
          _unlockAt = entry.unlockAt;
          _typography = derivedTypography;
          _isLoading = false;
        });
      }
    } catch (error, stackTrace) {
      debugPrint('Error loading entry editor data: $error\n$stackTrace');
      if (mounted) {
        setState(() => _isLoading = false);
        Navigator.pop(context);
      }
    }
  }

  /// Mounts a pre-SPEC-010 entry's unanchored attachments first-come and
  /// persists the markers once, so upgrading never empties sheets into the
  /// Staging Handscroll (ADR-0009).
  Future<void> _persistLegacyMountPass(Entry entry, {required bool didMount}) async {
    final contentDelta = didMount ? _coordinator.reSynthesize().$1 : entry.contentDelta;
    await widget.database.entriesDao.completeLegacyMountPass(
      entry.id,
      contentDelta: contentDelta,
    );
  }

  void _toggleCenterAlignment() {
    final active = _paginationHandler?.ensureActiveTextSheet() ?? _activeController;
    setState(() => _isCenterAligned = !_isCenterAligned);
    active.formatSelection(
      _isCenterAligned ? Attribute.centerAlignment : Attribute.leftAlignment,
    );
    _autosaveManager?.markDirty();
  }

  Future<void> _openScholarChest([ScholarArtifactType initialArtifact = ScholarArtifactType.stationeryFan]) async {
    final activeTemplate = _currentTemplate;
    if (activeTemplate == null) return;
    await _scholarChest.open(
      context,
      template: activeTemplate,
      coordinator: _coordinator,
      unlockAt: _unlockAt,
      isCenterAligned: _isCenterAligned,
      initialArtifact: initialArtifact,
      onTemplateChanged: (newTemplate) => setState(() {
        _currentTemplate = newTemplate;
        _typography = TypographySettings.fromTemplate(newTemplate);
      }),
      onTypographyChanged: (newTypography) => setState(() => _typography = newTypography),
      onUnlockAtChanged: (newUnlockAt) => mounted ? setState(() => _unlockAt = newUnlockAt) : null,
      onToggleAlignment: _toggleCenterAlignment,
    );
  }

  void _openKeepsakeScroll() {
    EditorOverlayActions.openKeepsakeScroll(
      context: context,
      entry: _entry,
      currentTemplate: _currentTemplate,
      coordinator: _coordinator,
      titleController: _titleController,
      mediaSandboxService: widget.mediaSandboxService,
      database: widget.database,
    );
  }

  Future<void> _handleDeleteEphemera(int sheetIndex) async {
    final deletion = _mediaBinding?.deleteLegacyEphemera(sheetIndex);
    _paginationHandler?.syncViewportToActiveSheet();
    await deletion;
  }

  Future<void> _handleSaveAndExit() async {
    HapticFeedback.lightImpact();
    await _leaveEditor(remindStaged: true);
  }

  /// Saves and closes the editor, staying open if the diarist chooses to or the
  /// save fails. Repeated exits while one is under way are ignored, so a double
  /// tap never closes the page underneath.
  Future<void> _leaveEditor({required bool remindStaged}) async {
    if (_isLeaving) return;
    _isLeaving = true;
    final canLeave = await _prepareToLeave(remindStaged: remindStaged);
    if (!mounted) return;
    if (canLeave) {
      Navigator.pop(context, true);
    } else {
      _isLeaving = false;
    }
  }

  Future<bool> _prepareToLeave({required bool remindStaged}) async {
    if (remindStaged) {
      try {
        final shouldLeave = await StagedExitReminderDialog.confirmLeave(context,
            stagedCount: _coordinator.stagedItems.length,
            discardStaged: () async => _mediaBinding?.discardAllStaged());
        if (!mounted || !shouldLeave) return false;
      } catch (error, stackTrace) {
        debugPrint('Error discarding staged media: $error\n$stackTrace');
        if (mounted) EditorMediaFeedback.showDiscardFailedNotice(context);
        return false;
      }
    }
    final isSaved = await _autosaveManager?.saveBeforeLeaving() ?? true;
    if (isSaved || !mounted) return isSaved;
    return EditorSaveFailedDialog.confirmDiscard(context);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = InkDiaryTheme.tokensOf(context);

    if (_isLoading || _currentTemplate == null || _paginationHandler == null) {
      return Scaffold(
        backgroundColor: tokens.xuanGround,
        body: Center(
          child: CircularProgressIndicator(color: tokens.cinnabar),
        ),
      );
    }

    final themeConfig = StationerySheetThemeConfig.fromTemplateStyle(
      templateStyle: TemplateStyle.fromTemplate(_currentTemplate!),
      typography: _typography,
    );
    final desk = DeskPalette.of(context);
    final currentSheetIndex = _paginationHandler!.currentSheetIndex;

    final letterheadConfig = StationeryLetterheadConfig(
      data: LetterheadData.resolve(entryDate: _entryDate, weather: _weather, mood: _mood),
      titleController: _titleController,
      onDateChanged: (selectedDate) {
        setState(() => _entryDate = selectedDate);
        widget.database.entriesDao.updateEntryMetadata(
          widget.entryId,
          entryDate: selectedDate,
        );
      },
      onMoodChanged: (selectedMood) {
        setState(() => _mood = selectedMood);
        widget.database.entriesDao.updateEntryMetadata(
          widget.entryId,
          mood: selectedMood,
        );
      },
      onWeatherChanged: (selectedWeather) {
        setState(() => _weather = selectedWeather);
        widget.database.entriesDao.updateEntryMetadata(
          widget.entryId,
          weather: selectedWeather,
        );
      },
    );

    if (_chrome.syncKeyboardInset(MediaQuery.viewInsetsOf(context).bottom)) {
      _focusGuard.onKeyboardClosed(context);
    }

    // System Back passes straight through once everything is saved, so the iOS
    // edge swipe keeps working; otherwise it saves first, then leaves.
    return ValueListenableBuilder<AutosaveStatus>(
      valueListenable: _autosaveManager!.statusNotifier,
      builder: (context, status, child) => PopScope<bool>(
        canPop: status == AutosaveStatus.saved,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) {
            _isLeaving = true;
          } else {
            _leaveEditor(remindStaged: false);
          }
        },
        child: child!,
      ),
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: desk.isChromeDark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
        child: Scaffold(
          backgroundColor: desk.chromeSurface,
          appBar: EditorAppBarSlide(
            isAway: _chrome.isKeyboardVisible,
            stripColor: desk.chromeSurface,
            onHiddenExtent: _chrome.syncAppBarHiddenExtent,
            appBar: EditorTopAppBar(
              surfaceColor: desk.chromeSurface,
              iconColor: DeskPalette.chromeInk,
              ruleColor: desk.chromeRule,
              doneColor: DeskPalette.chromeAccent,
              autosaveStatusNotifier: _autosaveManager!.statusNotifier,
              audioSanctumService: _audioSanctumService,
              unlockAt: _unlockAt,
              onSaveAndExit: _handleSaveAndExit,
              onOpenKeepsakeScroll: _openKeepsakeScroll,
              onOpenScholarChest: _openScholarChest,
            ),
          ),
          body: Column(
            children: [
              Expanded(
                child: EditorPaperCanvas(
                  themeConfig: themeConfig,
                  letterheadConfig: letterheadConfig,
                  mediaSandboxService: widget.mediaSandboxService,
                  onSaveDraft: () => _autosaveManager?.saveDraft(),
                  chrome: _chrome,
                  coordinator: _coordinator,
                  pageController: _pageController,
                  inkChoreography: _scholarChest.inkChoreography,
                  audioSanctumService: _audioSanctumService,
                  currentSheetIndex: currentSheetIndex,
                  totalSheets: _coordinator.totalSheets,
                  onPreviousSheet: () => _paginationHandler!.goToSheet(currentSheetIndex - 1),
                  onNextSheet: () => _paginationHandler!.goToSheet(currentSheetIndex + 1),
                  onPageChanged: _paginationHandler!.handlePageChanged,
                  onDeleteEphemera: _handleDeleteEphemera,
                  deskMedia: EditorMediaFeedback.handlersFor(
                    context,
                    _mediaBinding!,
                    onCollect: () => _collectMedia(isVideo: false),
                    onDeskInteraction: _focusGuard.release,
                  ),
                  saveStatus: _autosaveManager!.statusNotifier,
                  onTapDeskOffSheet: _focusGuard.endWriting,
                ),
              ),
              EditorWritingPanels(
                chrome: _chrome,
                controller: _activeController,
                onEnsureTextController: () => _paginationHandler!.ensureActiveTextSheet(),
                dictationService: _dictationService,
                onPickImage: () => _collectMedia(isVideo: false),
                onPickVideo: () => _collectMedia(isVideo: true),
                surfaceColor: desk.chromeSurface,
                inkColor: DeskPalette.chromeInk,
                ruleColor: desk.chromeRule,
                isSurfaceDark: desk.isChromeDark,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
