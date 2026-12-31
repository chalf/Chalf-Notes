// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:shared_preferences/shared_preferences.dart';

/// Persists per-PDF reading position outside the note's Delta/Undo history so
/// flipping pages while reading never pushes an Undo step or mutates
/// `updatedAt` (P5c review).
class PdfReadingProgressStore {
  PdfReadingProgressStore._();

  static const String _keyPrefix = 'pdf_last_page::';

  static Future<int?> getLastPage(String relativePath) async {
    if (relativePath.isEmpty) return null;
    try {
      final prefs = await SharedPreferences.getInstance();
      final page = prefs.getInt('$_keyPrefix$relativePath');
      return (page != null && page >= 1) ? page : null;
    } catch (_) {
      return null;
    }
  }

  static Future<void> setLastPage(String relativePath, int page) async {
    if (relativePath.isEmpty || page < 1) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt('$_keyPrefix$relativePath', page);
    } catch (_) {
      // Best-effort reading position persistence.
    }
  }
}
