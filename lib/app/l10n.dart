import 'package:flutter/widgets.dart';

class AppStrings {
  const AppStrings._(this.isVietnamese);

  final bool isVietnamese;

  static AppStrings of(BuildContext context) {
    final locale = Localizations.maybeLocaleOf(context);
    return AppStrings._(locale?.languageCode == 'vi');
  }

  String get appTitle => 'Chalf Notes';
  String get sortTooltip => isVietnamese ? 'Sắp xếp' : 'Sort';
  String get settingsTooltip => isVietnamese ? 'Cài đặt' : 'Settings';
  String get sortUpdatedDesc =>
      isVietnamese ? 'Ngày sửa: mới nhất' : 'Modified: newest';
  String get sortUpdatedAsc =>
      isVietnamese ? 'Ngày sửa: cũ nhất' : 'Modified: oldest';
  String get sortCreatedDesc =>
      isVietnamese ? 'Ngày tạo: mới nhất' : 'Created: newest';
  String get sortTitleAsc =>
      isVietnamese ? 'Tiêu đề: A → Z' : 'Title: A → Z';

  String get emptyNotesTitle =>
      isVietnamese ? 'Chưa có ghi chú nào' : 'No notes yet';
  String get emptyNotesSubtitle => isVietnamese
      ? 'Nhấn nút bên dưới để bắt đầu viết ghi chú đầu tiên của bạn.'
      : 'Tap the button below to start writing your first note.';
  String noteCount(int count) {
    if (isVietnamese) return '$count ghi chú';
    return count == 1 ? '1 note' : '$count notes';
  }
  String get newNote => isVietnamese ? 'Ghi chú mới' : 'New note';
  String get untitledNote =>
      isVietnamese ? 'Ghi chú không có tiêu đề' : 'Untitled note';
  String get draftBadge => isVietnamese ? 'Nháp' : 'Draft';
  String get deleteNoteTooltip =>
      isVietnamese ? 'Xóa ghi chú' : 'Delete note';
  String deletedNoteMessage(String title) =>
      isVietnamese ? 'Đã xóa "$title"' : 'Deleted "$title"';
  String get undo => isVietnamese ? 'Hoàn tác' : 'Undo';
  String loadError(Object err) => isVietnamese
      ? 'Không thể tải danh sách ghi chú: $err'
      : 'Failed to load notes: $err';

  // Editor
  String get backTooltip => isVietnamese ? 'Quay lại' : 'Back';
  String get titleHint => isVietnamese ? 'Tiêu đề' : 'Title';
  String get bodyHint =>
      isVietnamese ? 'Bắt đầu viết ghi chú...' : 'Start writing...';
  String get statusDirty => isVietnamese ? 'Đang sửa...' : 'Editing...';
  String get statusDraftSaved =>
      isVietnamese ? 'Đã lưu nháp' : 'Draft saved';
  String get statusDraftRecovered =>
      isVietnamese ? 'Đã khôi phục nháp' : 'Draft recovered';
  String get statusSaved => isVietnamese ? 'Đã lưu' : 'Saved';

  // Settings
  String get settingsTitle => isVietnamese ? 'Cài đặt' : 'Settings';
  String get themeSection => isVietnamese ? 'Giao diện' : 'Theme';
  String get themeSystem => isVietnamese ? 'Theo hệ thống' : 'System';
  String get themeLight => isVietnamese ? 'Sáng' : 'Light';
  String get themeDark => isVietnamese ? 'Tối' : 'Dark';

  String get languageSection => isVietnamese ? 'Ngôn ngữ' : 'Language';
  String get languageSystem => isVietnamese ? 'Theo hệ thống' : 'System';
  String get languageVietnamese => 'Tiếng Việt';
  String get languageEnglish => 'English';
}
