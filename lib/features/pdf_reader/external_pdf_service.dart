// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class ExternalPdfRequest {
  const ExternalPdfRequest({
    required this.path,
    required this.fileName,
    this.requestId = '',
    this.sourceKey = '',
  });

  final String path;
  final String fileName;
  final String requestId;
  final String sourceKey;
}

/// Bridges Android `ACTION_VIEW` (`application/pdf`) and iOS `openURLContexts`
/// (`com.adobe.pdf`) into the Flutter navigation layer (P5c, BUG-77, BUG-80).
abstract class ExternalPdfService {
  Stream<ExternalPdfRequest> get incomingStream;
  Stream<String> get alreadyOpenStream;
  Stream<String> get errorStream;

  /// Marks Dart ready to receive live external PDF events and returns all
  /// queued requests that finished staging before readiness (BUG-77).
  Future<List<ExternalPdfRequest>> markReadyAndConsumePending();

  /// Compatibility helper returning the first pending request (if any).
  Future<ExternalPdfRequest?> consumeInitialExternalPdf();

  /// Acknowledges a delivered [requestId] so native removes it from its queue.
  Future<void> acknowledgeRequest(String requestId);

  /// Notifies native that a staged external PDF is no longer in use so its
  /// source key is released and its temp copy can be deleted (BUG-80).
  Future<void> releaseExternalPdf({String? sourceKey, String? path});

  void dispose();
}

class MethodChannelExternalPdfService implements ExternalPdfService {
  MethodChannelExternalPdfService({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(_channelName) {
    _channel.setMethodCallHandler(_handleNativeCall);
  }

  static const String _channelName = 'com.chalf.notes/external_pdf';

  final MethodChannel _channel;
  final StreamController<ExternalPdfRequest> _controller =
      StreamController<ExternalPdfRequest>.broadcast();
  final StreamController<String> _alreadyOpenController =
      StreamController<String>.broadcast();
  final StreamController<String> _errorController =
      StreamController<String>.broadcast();

  @override
  Stream<ExternalPdfRequest> get incomingStream => _controller.stream;

  @override
  Stream<String> get alreadyOpenStream => _alreadyOpenController.stream;

  @override
  Stream<String> get errorStream => _errorController.stream;

  Future<void> _handleNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'onExternalPdfOpened':
        final parsed = _parsePayload(call.arguments);
        if (parsed != null && !_controller.isClosed) {
          _controller.add(parsed);
        }
      case 'onExternalPdfAlreadyOpen':
        if (call.arguments is Map && !_alreadyOpenController.isClosed) {
          final key = (call.arguments as Map)['sourceKey'];
          _alreadyOpenController.add(key is String ? key : '');
        }
      case 'onExternalPdfError':
        if (call.arguments is Map && !_errorController.isClosed) {
          final code = (call.arguments as Map)['code'];
          _errorController.add(code is String ? code : 'read_failed');
        }
    }
  }

  @override
  Future<List<ExternalPdfRequest>> markReadyAndConsumePending() async {
    try {
      final raw = await _channel.invokeMethod<List<Object?>>(
        'markExternalPdfReady',
      );
      if (raw == null || raw.isEmpty) return const <ExternalPdfRequest>[];
      final out = <ExternalPdfRequest>[];
      for (final item in raw) {
        final parsed = _parsePayload(item);
        if (parsed != null) out.add(parsed);
      }
      return out;
    } on MissingPluginException {
      return const <ExternalPdfRequest>[];
    } on PlatformException {
      return const <ExternalPdfRequest>[];
    }
  }

  @override
  Future<ExternalPdfRequest?> consumeInitialExternalPdf() async {
    try {
      final raw = await _channel.invokeMethod<Map<Object?, Object?>>(
        'consumeInitialExternalPdf',
      );
      return _parsePayload(raw);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<void> acknowledgeRequest(String requestId) async {
    if (requestId.isEmpty) return;
    try {
      await _channel.invokeMethod<void>('ackExternalPdf', <String, String>{
        'requestId': requestId,
      });
    } on MissingPluginException {
      // Ignore in VM tests without platform handler.
    } on PlatformException {
      // Ignore transient platform errors.
    }
  }

  @override
  Future<void> releaseExternalPdf({String? sourceKey, String? path}) async {
    if ((sourceKey == null || sourceKey.isEmpty) &&
        (path == null || path.isEmpty)) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('releaseExternalPdf', <String, String?>{
        'sourceKey': sourceKey,
        'path': path,
      });
    } on MissingPluginException {
      // Ignore in VM tests without platform handler.
    } on PlatformException {
      // Ignore transient platform errors.
    }
  }

  static ExternalPdfRequest? _parsePayload(Object? raw) {
    if (raw is! Map) return null;
    final path = raw['path'];
    final fileName = raw['fileName'];
    final requestId = raw['requestId'];
    final sourceKey = raw['sourceKey'];
    if (path is! String || path.isEmpty) return null;
    final resolvedName = (fileName is String && fileName.isNotEmpty)
        ? fileName
        : 'document.pdf';
    return ExternalPdfRequest(
      path: path,
      fileName: resolvedName,
      requestId: requestId is String ? requestId : '',
      sourceKey: sourceKey is String ? sourceKey : '',
    );
  }

  @override
  void dispose() {
    _channel.setMethodCallHandler(null);
    _controller.close();
    _alreadyOpenController.close();
    _errorController.close();
  }
}

final externalPdfServiceProvider = Provider<ExternalPdfService>((ref) {
  final service = MethodChannelExternalPdfService();
  ref.onDispose(service.dispose);
  return service;
});
