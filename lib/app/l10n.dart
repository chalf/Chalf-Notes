import 'package:flutter/widgets.dart';

class AppStrings {
  const AppStrings._(this.isVietnamese);

  final bool isVietnamese;

  static AppStrings of(BuildContext context) {
    final locale = Localizations.maybeLocaleOf(context);
    return AppStrings._(locale?.languageCode == 'vi');
  }

  String get appTitle => 'Chalf Notes';
  String get searchTooltip => isVietnamese ? 'Tìm kiếm' : 'Search';
  String get searchNotesHint =>
      isVietnamese ? 'Tìm trong ghi chú...' : 'Search notes...';
  String get searchInNoteHint =>
      isVietnamese ? 'Tìm trong ghi chú này...' : 'Find in note...';
  String get searchClearTooltip => isVietnamese ? 'Xóa từ khóa' : 'Clear';
  String get searchCloseTooltip =>
      isVietnamese ? 'Đóng tìm kiếm' : 'Close search';
  String get searchPreviousTooltip =>
      isVietnamese ? 'Kết quả trước' : 'Previous match';
  String get searchNextTooltip =>
      isVietnamese ? 'Kết quả tiếp theo' : 'Next match';
  String get searchNoResultsTitle =>
      isVietnamese ? 'Không tìm thấy ghi chú nào' : 'No matching notes';
  String searchNoResultsSubtitle(String query) => isVietnamese
      ? 'Không có ghi chú nào khớp cụm từ "$query".'
      : 'No notes match the phrase "$query".';
  String get clearSearchAction =>
      isVietnamese ? 'Xóa tìm kiếm' : 'Clear search';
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
  String get saveFailed => isVietnamese
      ? 'Không thể lưu ghi chú. Nội dung chưa lưu vẫn được giữ lại.'
      : 'Could not save note. Unsaved changes remain in the editor.';
  String get unreadableNoteBanner => isVietnamese
      ? 'Ghi chú chứa định dạng không hỗ trợ. Đang mở ở chế độ chỉ đọc để bảo vệ dữ liệu gốc.'
      : 'This note contains unsupported formatting. Opened in read-only mode to protect original data.';
  String get unreadableNoteWithDraftBanner => isVietnamese
      ? 'Ghi chú gốc chứa định dạng không hỗ trợ và có thêm một bản nháp. Đang mở chỉ đọc để tránh ghi đè dữ liệu gốc.'
      : 'The original note contains unsupported formatting and also has a saved draft. Opened in read-only mode to avoid overwriting original data.';
  String get unreadableNoteNoTextBanner => isVietnamese
      ? 'Không thể trích xuất văn bản từ ghi chú này. Dữ liệu gốc được giữ nguyên ở chế độ chỉ đọc.'
      : 'No text could be extracted from this note. Original data is preserved in read-only mode.';
  String get recoverPlainTextAction =>
      isVietnamese ? 'Tạo bản sao văn bản thuần' : 'Create plain-text copy';
  String get openDraftAsCopyAction =>
      isVietnamese ? 'Mở nháp thành bản sao' : 'Open draft as copy';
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

  // Insert / Attachments & Table (P5)
  String get insertTooltip => isVietnamese ? 'Chèn nội dung' : 'Insert';
  String get insertImage => isVietnamese ? 'Ảnh từ thư viện' : 'Photo gallery';
  String get insertCamera => isVietnamese ? 'Chụp ảnh' : 'Camera';
  String get insertAudio => isVietnamese ? 'File âm thanh' : 'Audio file';
  String get insertPdf => isVietnamese ? 'Chèn các trang PDF' : 'Insert PDF pages';
  String get pdfPaperHint => isVietnamese ? 'Chạm để viết trên trang' : 'Tap to write on the page';
  String get removePdfPaper => isVietnamese ? 'Xóa tất cả trang của PDF này?' : 'Remove all pages of this PDF?';
  String get insertTable => isVietnamese ? 'Bảng' : 'Table';
  String get pdfOpenTooltip => isVietnamese ? 'Mở PDF' : 'Open PDF';
  String pdfPagesLabel(int count) => isVietnamese
      ? '$count trang'
      : (count == 1 ? '1 page' : '$count pages');
  String get pdfLockedBadge => isVietnamese ? 'Có mật khẩu' : 'Protected';
  String get pdfPasswordTitle =>
      isVietnamese ? 'PDF được bảo vệ' : 'Password-protected PDF';
  String get pdfPasswordHint =>
      isVietnamese ? 'Nhập mật khẩu để mở' : 'Enter password to open';
  String get pdfWrongPassword => isVietnamese
      ? 'Mật khẩu không đúng. Vui lòng thử lại.'
      : 'Incorrect password. Please try again.';
  String get pdfRetryAction => isVietnamese ? 'Thử lại' : 'Retry';
  String get pdfUnlockAction => isVietnamese ? 'Mở khóa' : 'Unlock';
  String get pdfSearchHint =>
      isVietnamese ? 'Tìm trong PDF...' : 'Search in PDF...';
  String get pdfGoToPageTitle =>
      isVietnamese ? 'Đi tới trang' : 'Go to page';
  String get pdfGoAction => isVietnamese ? 'Đi tới' : 'Go';
  String get pdfNightFilterTooltip =>
      isVietnamese ? 'Chế độ đọc ban đêm' : 'Night reading filter';
  String get pdfSaveToNewNote =>
      isVietnamese ? 'Lưu thành ghi chú' : 'Save as note';
  String get pdfInsertIntoExistingNote => isVietnamese
      ? 'Chèn vào ghi chú có sẵn'
      : 'Insert into existing note';
  String get pdfSelectNoteTitle =>
      isVietnamese ? 'Chọn ghi chú để chèn PDF' : 'Choose a note';
  String get pdfNoNotesAvailable => isVietnamese
      ? 'Chưa có ghi chú nào khả dụng.'
      : 'No notes available.';
  String get pdfInsertedIntoNote => isVietnamese
      ? 'Đã chèn PDF vào ghi chú'
      : 'Inserted PDF into note';
  String get pdfTargetNoteUnreadable => isVietnamese
      ? 'Ghi chú ở chế độ chỉ đọc (không thể chèn)'
      : 'Note is read-only (cannot insert)';
  String get pdfTargetDraftUnreadable => isVietnamese
      ? 'Có bản nháp chưa đọc được (không thể chèn)'
      : 'Contains an unreadable draft (cannot insert)';
  String get pdfSavedToNote => isVietnamese
      ? 'Đã lưu PDF vào ghi chú mới'
      : 'Saved PDF to a new note';
  String get pdfLoadError => isVietnamese
      ? 'Không thể mở tệp PDF này.'
      : 'Unable to open this PDF file.';
  String get pdfAlreadyOpen => isVietnamese
      ? 'Tệp PDF này đang được mở.'
      : 'This PDF file is already open.';
  String get attachmentMissing =>
      isVietnamese ? 'Không tìm thấy tệp đính kèm' : 'Attachment file not found';
  String get attachmentUnsupported => isVietnamese
      ? 'Định dạng tệp không được hỗ trợ.'
      : 'Unsupported file format.';
  String get attachmentTooLarge => isVietnamese
      ? 'Tệp vượt quá dung lượng cho phép.'
      : 'File exceeds the maximum allowed size.';
  String get attachmentImportFailed => isVietnamese
      ? 'Không thể chèn tệp đính kèm. Vui lòng thử lại.'
      : 'Could not import attachment. Please try again.';
  String attachmentPartialFailed(int added, int failed) => isVietnamese
      ? 'Đã chèn $added ảnh ($failed tệp không hợp lệ bị bỏ qua).'
      : 'Inserted $added images ($failed invalid files skipped).';
  String get mediaCrop => isVietnamese ? 'Xén ảnh' : 'Crop';
  String get mediaPaste => isVietnamese ? 'Dán từ Chalf Notes' : 'Paste from Chalf Notes';
  String get mediaCopied => isVietnamese ? 'Chọn + để dán trong Chalf Notes' : 'Tap + to paste in Chalf Notes';
  String get mediaResetSize => isVietnamese ? 'Kích thước mặc định' : 'Reset size';
  String get mediaResize => isVietnamese ? 'Đổi kích thước' : 'Resize';
  String get mediaApply => isVietnamese ? 'Áp dụng' : 'Apply';
  String get deleteEmbedTooltip => isVietnamese ? 'Xóa mục này' : 'Remove item';
  String get audioPlayTooltip => isVietnamese ? 'Phát' : 'Play';
  String get audioPauseTooltip => isVietnamese ? 'Tạm dừng' : 'Pause';
  String get audioLoadError => isVietnamese
      ? 'Không thể phát tệp âm thanh.'
      : 'Unable to play audio file.';
  String get tableCreateTitle => isVietnamese ? 'Chèn bảng' : 'Insert table';
  String get tableRowsLabel => isVietnamese ? 'Số hàng' : 'Rows';
  String get tableColsLabel => isVietnamese ? 'Số cột' : 'Columns';
  String get tableHeaderRowLabel =>
      isVietnamese ? 'Hàng tiêu đề' : 'Header row';
  String get tableInsertAction => isVietnamese ? 'Chèn' : 'Insert';
  String get cancelAction => isVietnamese ? 'Hủy' : 'Cancel';
  String get tableAddRowAbove =>
      isVietnamese ? 'Thêm hàng trên' : 'Add row above';
  String get tableAddRowBelow =>
      isVietnamese ? 'Thêm hàng dưới' : 'Add row below';
  String get tableDeleteRow => isVietnamese ? 'Xóa hàng' : 'Delete row';
  String get tableAddColLeft =>
      isVietnamese ? 'Thêm cột trái' : 'Add column left';
  String get tableAddColRight =>
      isVietnamese ? 'Thêm cột phải' : 'Add column right';
  String get tableDeleteCol => isVietnamese ? 'Xóa cột' : 'Delete column';
  String get tableToggleHeader =>
      isVietnamese ? 'Bật/tắt hàng tiêu đề' : 'Toggle header row';
  String get tableCellBg => isVietnamese ? 'Màu nền ô' : 'Cell color';
  String get tableDelete => isVietnamese ? 'Xóa bảng' : 'Delete table';
  String get tableCellHint => isVietnamese ? 'Nhập...' : 'Type...';
  String get lostMediaDialogTitle =>
      isVietnamese ? 'Khôi phục ảnh chưa chèn' : 'Recover pending photos';
  String lostMediaDialogBody(int count) => isVietnamese
      ? 'Có $count ảnh từ lần chụp/chọn trước chưa được chèn vào ghi chú gốc. Bạn muốn xử lý thế nào?'
      : 'There ${count == 1 ? 'is 1 photo' : 'are $count photos'} from a previous picker session. What would you like to do?';
  String get lostMediaInsertHere =>
      isVietnamese ? 'Chèn vào ghi chú này' : 'Insert into this note';
  String get lostMediaInsertOriginal =>
      isVietnamese ? 'Chèn vào ghi chú gốc' : 'Insert into original note';
  String get lostMediaInsertNewNote =>
      isVietnamese ? 'Tạo ghi chú mới' : 'Create new note';
  String get lostMediaLater => isVietnamese ? 'Để sau' : 'Later';
  String get lostMediaDiscard => isVietnamese ? 'Bỏ qua' : 'Discard';

  // Handwriting
  String get inkTextMode => isVietnamese ? 'Gõ chữ' : 'Text';
  String get inkPen => isVietnamese ? 'Bút' : 'Pen';
  String get inkHighlighter => isVietnamese ? 'Bút dạ quang' : 'Highlighter';
  String get inkHighlighterShort =>
      isVietnamese ? 'Dạ quang' : 'Highlight';
  String get inkEraser => isVietnamese ? 'Tẩy' : 'Eraser';
  String get inkSize => isVietnamese ? 'Cỡ nét' : 'Size';
  String get inkColor => isVietnamese ? 'Màu' : 'Color';
  String inkQuickColor(int index) =>
      isVietnamese ? 'Màu nhanh $index' : 'Quick color $index';
  String get inkPenSettings => isVietnamese ? 'Cài đặt bút' : 'Pen settings';
  String get inkPenFountain => isVietnamese ? 'Bút máy' : 'Fountain pen';
  String get inkPenCalligraphy =>
      isVietnamese ? 'Bút thư pháp' : 'Calligraphy pen';
  String get inkPenBallpoint => isVietnamese ? 'Bút bi' : 'Pen';
  String get inkPenPencil => isVietnamese ? 'Bút chì' : 'Pencil';
  String get inkPenBrush => isVietnamese ? 'Cọ' : 'Brush';
  String get inkStylusOnly =>
      isVietnamese ? 'Chỉ vẽ bằng bút cảm ứng' : 'Draw with stylus only';
  String get inkStylusOnlyHint => isVietnamese
      ? 'Ngón tay dùng để cuộn và chọn chữ.'
      : 'Use your finger to scroll and select text.';
  String get inkStylusDetected => isVietnamese
      ? 'Đã nhận bút cảm ứng: ngón tay giờ chỉ cuộn trang. Đổi trong cài đặt bút.'
      : 'Stylus detected: your finger now scrolls. Change this in pen settings.';
  String get inkEraseStroke =>
      isVietnamese ? 'Xóa cả nét chạm vào' : 'Erase whole strokes';
  String get inkEraseHighlighterOnly =>
      isVietnamese ? 'Chỉ xóa nét bút dạ quang' : 'Erase highlighter only';
  String get inkEraseAll =>
      isVietnamese ? 'Xóa tất cả nét vẽ tay' : 'Erase all handwriting';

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
