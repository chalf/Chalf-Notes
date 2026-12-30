// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio/just_audio.dart';

/// Minimal audio player interface used by inline audio embeds so playback can
/// be backed by `just_audio` in production and faked cleanly in widget tests.
abstract class AudioPlayerAdapter {
  Stream<Duration> get positionStream;
  Stream<Duration?> get durationStream;
  Stream<bool> get playingStream;

  Future<Duration?> setFilePath(String filePath);
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration position);
  Future<void> dispose();
}

class JustAudioPlayerAdapter implements AudioPlayerAdapter {
  JustAudioPlayerAdapter() : _player = AudioPlayer();

  final AudioPlayer _player;

  @override
  Stream<Duration> get positionStream => _player.positionStream;

  @override
  Stream<Duration?> get durationStream => _player.durationStream;

  @override
  Stream<bool> get playingStream => _player.playingStream;

  @override
  Future<Duration?> setFilePath(String filePath) =>
      _player.setFilePath(filePath);

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> dispose() => _player.dispose();
}

typedef AudioPlayerFactory = AudioPlayerAdapter Function();

final audioPlayerFactoryProvider = Provider<AudioPlayerFactory>((ref) {
  return JustAudioPlayerAdapter.new;
});
