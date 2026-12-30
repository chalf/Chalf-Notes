// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

/// Represents a user-selected local media file returned by platform pickers.
class PickedMediaFile {
  const PickedMediaFile({required this.path, this.name});

  final String path;
  final String? name;
}

/// Platform-injectable wrapper around `image_picker` and `file_picker` so
/// media insertion and Android `retrieveLostData()` can be tested reliably.
class MediaPickerService {
  MediaPickerService({ImagePicker? imagePicker})
    : _imagePicker = imagePicker ?? ImagePicker();

  final ImagePicker _imagePicker;

  static const double maxImageDimension = 2048;
  static const int jpegQuality = 85;

  /// Picks one or more images from the device photo library.
  Future<List<PickedMediaFile>> pickMultipleImages() async {
    final files = await _imagePicker.pickMultiImage(
      maxWidth: maxImageDimension,
      maxHeight: maxImageDimension,
      imageQuality: jpegQuality,
    );
    return files
        .where((f) => f.path.isNotEmpty)
        .map((f) => PickedMediaFile(path: f.path, name: f.name))
        .toList();
  }

  /// Captures a single photo using the device camera.
  Future<PickedMediaFile?> captureCameraImage() async {
    final file = await _imagePicker.pickImage(
      source: ImageSource.camera,
      maxWidth: maxImageDimension,
      maxHeight: maxImageDimension,
      imageQuality: jpegQuality,
    );
    if (file == null || file.path.isEmpty) return null;
    return PickedMediaFile(path: file.path, name: file.name);
  }

  /// Recovers any pending camera/gallery capture lost when Android killed the
  /// host Activity while the external camera app was in the foreground.
  Future<List<PickedMediaFile>> retrieveLostCameraImages() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return const <PickedMediaFile>[];
    }
    try {
      final response = await _imagePicker.retrieveLostData();
      if (response.isEmpty || response.type != RetrieveType.image) {
        return const <PickedMediaFile>[];
      }
      final files = response.files;
      if (files != null && files.isNotEmpty) {
        return files
            .where((f) => f.path.isNotEmpty)
            .map((f) => PickedMediaFile(path: f.path, name: f.name))
            .toList();
      }
      final single = response.file;
      if (single != null && single.path.isNotEmpty) {
        return <PickedMediaFile>[
          PickedMediaFile(path: single.path, name: single.name),
        ];
      }
      return const <PickedMediaFile>[];
    } catch (_) {
      return const <PickedMediaFile>[];
    }
  }

  /// Picks a single audio file using the system document / audio picker.
  Future<PickedMediaFile?> pickAudioFile() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.audio,
      allowMultiple: false,
    );
    if (result == null || result.files.isEmpty) return null;
    final picked = result.files.first;
    final path = picked.path;
    if (path == null || path.isEmpty) return null;
    return PickedMediaFile(path: path, name: picked.name);
  }
}

final mediaPickerServiceProvider = Provider<MediaPickerService>((ref) {
  return MediaPickerService();
});
