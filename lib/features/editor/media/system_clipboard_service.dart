// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

enum SystemClipboardImageStatus {
  /// No image is present on the system clipboard (e.g. empty or plain text / URL).
  none,

  /// A readable image payload was retrieved from the system clipboard.
  image,

  /// An image was detected, but it exceeds the allowed size limit.
  tooLarge,

  /// An image was detected, but its format is unsupported.
  unsupported,

  /// An image was detected, but its bytes or URI could not be read.
  readFailed,
}

class SystemClipboardImageResult {
  const SystemClipboardImageResult._({
    required this.status,
    this.bytes,
    this.mimeType,
    this.fileName,
  });

  const SystemClipboardImageResult.none()
    : this._(status: SystemClipboardImageStatus.none);

  const SystemClipboardImageResult.image({
    required Uint8List bytes,
    String? mimeType,
    String? fileName,
  }) : this._(
         status: SystemClipboardImageStatus.image,
         bytes: bytes,
         mimeType: mimeType,
         fileName: fileName,
       );

  const SystemClipboardImageResult.error(SystemClipboardImageStatus status)
    : this._(status: status);

  final SystemClipboardImageStatus status;
  final Uint8List? bytes;
  final String? mimeType;
  final String? fileName;
}

/// Platform bridge for inspecting and reading image payloads from the OS
/// clipboard off the main thread.
abstract class SystemClipboardService {
  /// Fast metadata-only check used to decide whether to show the Paste option
  /// in the selection context menu when the clipboard holds only an image.
  Future<bool> hasClipboardImage();

  /// Reads image bytes from the OS clipboard off the main thread, or returns
  /// [SystemClipboardImageStatus.none] when the clipboard does not hold an
  /// image so normal text paste can proceed.
  Future<SystemClipboardImageResult> readClipboardImage();
}

class MethodChannelSystemClipboardService implements SystemClipboardService {
  MethodChannelSystemClipboardService({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(_channelName);

  static const String _channelName = 'com.chalf.notes/system_clipboard';

  final MethodChannel _channel;

  @override
  Future<bool> hasClipboardImage() async {
    try {
      final result = await _channel.invokeMethod<bool>('hasClipboardImage');
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<SystemClipboardImageResult> readClipboardImage() async {
    try {
      final raw = await _channel.invokeMethod<Map<Object?, Object?>>(
        'readClipboardImage',
      );
      if (raw == null) {
        return const SystemClipboardImageResult.none();
      }
      final status = raw['status'] as String?;
      if (status == 'image') {
        final bytes = raw['bytes'];
        if (bytes is Uint8List && bytes.isNotEmpty) {
          return SystemClipboardImageResult.image(
            bytes: bytes,
            mimeType: raw['mimeType'] as String?,
            fileName: raw['fileName'] as String?,
          );
        }
        return const SystemClipboardImageResult.error(
          SystemClipboardImageStatus.readFailed,
        );
      }
      if (status == 'error') {
        final code = raw['code'] as String?;
        return switch (code) {
          'too_large' => const SystemClipboardImageResult.error(
            SystemClipboardImageStatus.tooLarge,
          ),
          'unsupported' => const SystemClipboardImageResult.error(
            SystemClipboardImageStatus.unsupported,
          ),
          _ => const SystemClipboardImageResult.error(
            SystemClipboardImageStatus.readFailed,
          ),
        };
      }
      return const SystemClipboardImageResult.none();
    } on MissingPluginException {
      return const SystemClipboardImageResult.none();
    } on PlatformException {
      return const SystemClipboardImageResult.error(
        SystemClipboardImageStatus.readFailed,
      );
    }
  }
}

final systemClipboardServiceProvider = Provider<SystemClipboardService>(
  (ref) => MethodChannelSystemClipboardService(),
);
