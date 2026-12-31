// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdfrx/pdfrx.dart';

/// Metadata and optional static first-page thumbnail extracted when importing
/// a PDF document into Chalf Notes (P5c).
class PdfInspectionResult {
  const PdfInspectionResult({
    required this.pageCount,
    required this.isPasswordProtected,
    this.thumbnailPngBytes,
  });

  final int pageCount;
  final bool isPasswordProtected;
  final Uint8List? thumbnailPngBytes;
}

/// Platform-injectable PDF validator and thumbnail generator so tests can
/// exercise PDF import and rendering without native PDFium binaries.
abstract class PdfMetadataService {
  /// Validates [filePath] with PDFium and renders a static thumbnail
  /// (`<= 320×512 px`, aspect-ratio preserved) of page 1 when the PDF is not
  /// password-protected.
  ///
  /// Returns `null` when the file is corrupted or cannot be opened as a PDF.
  Future<PdfInspectionResult?> inspectAndRenderThumbnail(String filePath);
}

class PdfrxPdfMetadataService implements PdfMetadataService {
  static const int maxThumbnailWidthPx = 320;
  static const int maxThumbnailHeightPx = 512;

  /// Computes thumbnail pixel dimensions using a single uniform scale factor so
  /// tall or wide PDF pages (e.g. 600×1800) preserve their exact aspect ratio.
  static ({int width, int height}) computeThumbnailSize(
    double pageWidth,
    double pageHeight, {
    int maxWidth = maxThumbnailWidthPx,
    int maxHeight = maxThumbnailHeightPx,
  }) {
    if (pageWidth <= 0 || pageHeight <= 0) {
      return (width: maxWidth, height: maxHeight);
    }
    final scale = math.min(maxWidth / pageWidth, maxHeight / pageHeight);
    final clampedScale = math.min(scale, 2.0);
    final width = (pageWidth * clampedScale).round().clamp(1, maxWidth);
    final height = (pageHeight * clampedScale).round().clamp(1, maxHeight);
    return (width: width, height: height);
  }

  @override
  Future<PdfInspectionResult?> inspectAndRenderThumbnail(
    String filePath,
  ) async {
    PdfDocument? doc;
    try {
      doc = await PdfDocument.openFile(
        filePath,
        firstAttemptByEmptyPassword: true,
        passwordProvider: () => null,
      );
      final pageCount = doc.pages.length;
      if (pageCount <= 0) return null;

      Uint8List? thumbBytes;
      final firstPage = doc.pages.first;
      final size = computeThumbnailSize(firstPage.width, firstPage.height);
      final targetW = size.width;
      final targetH = size.height;

      PdfImage? rendered;
      ui.Image? uiImage;
      try {
        rendered = await firstPage.render(
          fullWidth: targetW.toDouble(),
          fullHeight: targetH.toDouble(),
          width: targetW,
          height: targetH,
        );
        if (rendered != null) {
          uiImage = await rendered.createImage();
          final byteData = await uiImage.toByteData(
            format: ui.ImageByteFormat.png,
          );
          if (byteData != null && byteData.lengthInBytes > 0) {
            thumbBytes = byteData.buffer.asUint8List();
          }
        }
      } catch (_) {
        // Thumbnail is an optimization; PDF import still succeeds without it.
      } finally {
        uiImage?.dispose();
        rendered?.dispose();
      }

      return PdfInspectionResult(
        pageCount: pageCount,
        isPasswordProtected: false,
        thumbnailPngBytes: thumbBytes,
      );
    } on PdfPasswordException {
      return const PdfInspectionResult(
        pageCount: 0,
        isPasswordProtected: true,
      );
    } catch (_) {
      return null;
    } finally {
      await doc?.dispose();
    }
  }
}

final pdfMetadataServiceProvider = Provider<PdfMetadataService>(
  (ref) => PdfrxPdfMetadataService(),
);
