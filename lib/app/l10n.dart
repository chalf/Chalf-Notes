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
  String get deleteFailed => isVietnamese
      ? 'Không thể xóa ghi chú. Vui lòng thử lại.'
      : 'Failed to delete note. Please try again.';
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
  String get redo => isVietnamese ? 'Làm lại' : 'Redo';

  // Bottom format bar (P2)
  String get fmtChecklist =>
      isVietnamese ? 'Danh sách kiểm tra' : 'Checklist';
  String get fmtPalette => isVietnamese ? 'Bộ màu' : 'Color palette';
  String get fmtCustomColor => isVietnamese ? 'Màu tùy chỉnh' : 'Custom color';
  String get fmtApply => isVietnamese ? 'Áp dụng' : 'Apply';
  String get fmtInvalidHex => isVietnamese
      ? 'Nhập 6 ký tự HEX, ví dụ #1A2B3C.'
      : 'Enter 6 hex digits, e.g. #1A2B3C.';
  String get fmtInvalidRgb => isVietnamese
      ? 'Mỗi giá trị R, G, B phải là số nguyên từ 0 đến 255.'
      : 'Use whole numbers from 0 to 255 for R, G and B.';
  String get fmtHue => isVietnamese ? 'Sắc màu' : 'Hue';
  String get fmtSaturation => isVietnamese ? 'Độ bão hòa' : 'Saturation';
  String get fmtBrightness => isVietnamese ? 'Độ sáng' : 'Brightness';
  String get fmtTextColor => isVietnamese ? 'Màu chữ' : 'Text color';
  String get fmtBgColor => isVietnamese ? 'Màu nền chữ' : 'Highlight color';
  String get fmtTextPreset =>
      isVietnamese ? 'Mẫu định dạng (Aa)' : 'Text style (Aa)';
  String get fmtFontSize => isVietnamese ? 'Cỡ chữ' : 'Font size';
  String get fmtBold => isVietnamese ? 'In đậm' : 'Bold';
  String get fmtItalic => isVietnamese ? 'In nghiêng' : 'Italic';
  String get fmtUnderline => isVietnamese ? 'Gạch chân' : 'Underline';
  String get fmtStrike => isVietnamese ? 'Gạch ngang' : 'Strikethrough';
  String get fmtOrderedList =>
      isVietnamese ? 'Danh sách đánh số' : 'Numbered list';
  String get fmtBulletList => isVietnamese ? 'Dấu đầu dòng' : 'Bullet list';
  String get fmtAlign => isVietnamese ? 'Căn lề' : 'Alignment';
  String get fmtAlignLeft => isVietnamese ? 'Căn trái' : 'Align left';
  String get fmtAlignCenter => isVietnamese ? 'Căn giữa' : 'Align center';
  String get fmtAlignRight => isVietnamese ? 'Căn phải' : 'Align right';
  String get fmtAlignJustify => isVietnamese ? 'Căn đều' : 'Justify';
  String get fmtIndent => isVietnamese ? 'Thụt lề' : 'Increase indent';
  String get fmtOutdent => isVietnamese ? 'Nhô lề' : 'Decrease indent';
  String get fmtDefaultColor => isVietnamese ? 'Mặc định' : 'Default';
  String get fmtNoHighlight => isVietnamese ? 'Không có nền' : 'No highlight';

  String get presetH1 => isVietnamese ? 'Tiêu đề 1' : 'Heading 1';
  String get presetH2 => isVietnamese ? 'Tiêu đề 2' : 'Heading 2';
  String get presetH3 => isVietnamese ? 'Tiêu đề 3' : 'Heading 3';
  String get presetBody1 => isVietnamese ? 'Nội dung 1' : 'Body 1';
  String get presetBody2 => isVietnamese ? 'Nội dung 2' : 'Body 2';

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
