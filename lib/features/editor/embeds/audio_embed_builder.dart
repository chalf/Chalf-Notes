// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';

import '../../../app/l10n.dart';
import '../../../data/attachment_storage.dart';
import '../../../domain/embeds.dart';
import '../media/audio_player_adapter.dart';
import 'media_actions.dart';

/// Renders inline `audio` `BlockEmbed`s inside `QuillEditor`.
///
/// Supports play/pause, scrubbing via `Slider`, duration/position readout, and
/// removal in editable mode. Designed to never overflow even at 2.0x–2.5x font
/// scale on narrow screens.
class NoteAudioEmbedBuilder extends EmbedBuilder {
  NoteAudioEmbedBuilder({
    required this.storage,
    required this.playerFactory,
    required this.onDeleteEmbed,
    required this.onCopy,
  });

  final AttachmentStorage storage;
  final AudioPlayerFactory playerFactory;
  final void Function(int documentOffset) onDeleteEmbed;
  final void Function(int, BlockEmbed, bool) onCopy;

  @override
  String get key => NoteEmbedTypes.audio;

  @override
  bool get expanded => false;

  @override
  Widget build(BuildContext context, EmbedContext embedContext) {
    final data = AudioEmbedData.tryFromPayload(embedContext.node.value.data);
    if (data == null) {
      return _AudioErrorCard(
        label: AppStrings.of(context).attachmentMissing,
        onDelete: embedContext.readOnly
            ? null
            : () => onDeleteEmbed(embedContext.node.documentOffset),
      );
    }

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 304),
      child: MediaActions(
        readOnly: embedContext.readOnly,
        onCopy: (cut) =>
            onCopy(embedContext.node.documentOffset, data.toBlockEmbed(), cut),
        onDelete: () => onDeleteEmbed(embedContext.node.documentOffset),
        child: _AudioEmbedCard(
          key: ValueKey('audio-embed-${data.path}'),
          data: data,
          storage: storage,
          playerFactory: playerFactory,
          readOnly: embedContext.readOnly,
          onDelete: () => onDeleteEmbed(embedContext.node.documentOffset),
        ),
      ),
    );
  }
}

class _AudioEmbedCard extends StatefulWidget {
  const _AudioEmbedCard({
    super.key,
    required this.data,
    required this.storage,
    required this.playerFactory,
    required this.readOnly,
    required this.onDelete,
  });

  final AudioEmbedData data;
  final AttachmentStorage storage;
  final AudioPlayerFactory playerFactory;
  final bool readOnly;
  final VoidCallback onDelete;

  @override
  State<_AudioEmbedCard> createState() => _AudioEmbedCardState();
}

class _AudioEmbedCardState extends State<_AudioEmbedCard> {
  AudioPlayerAdapter? _player;
  StreamSubscription<Duration>? _posSub;
  StreamSubscription<Duration?>? _durSub;
  StreamSubscription<bool>? _playSub;

  File? _resolvedFile;
  bool _missingFile = false;
  bool _loadError = false;
  bool _isLoaded = false;
  bool _isPlaying = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;

  @override
  void initState() {
    super.initState();
    if (widget.data.durationMs > 0) {
      _duration = Duration(milliseconds: widget.data.durationMs);
    }
    final syncFile = widget.storage.resolveFileSync(widget.data.path);
    if (syncFile != null) {
      final exists = syncFile.existsSync();
      _resolvedFile = exists ? syncFile : null;
      _missingFile = !exists;
    } else {
      _resolveFile();
    }
  }

  @override
  void didUpdateWidget(covariant _AudioEmbedCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.data.path != widget.data.path) {
      _disposePlayer();
      _isLoaded = false;
      _isPlaying = false;
      _position = Duration.zero;
      _duration = widget.data.durationMs > 0
          ? Duration(milliseconds: widget.data.durationMs)
          : Duration.zero;
      _resolveFile();
    }
  }

  Future<void> _resolveFile() async {
    final file = await widget.storage.resolveFile(widget.data.path);
    final exists = file != null && await file.exists();
    if (!mounted) return;
    setState(() {
      _resolvedFile = exists ? file : null;
      _missingFile = !exists;
    });
  }

  Future<bool> _ensureLoaded() async {
    if (_isLoaded && _player != null) return true;
    final file = _resolvedFile;
    if (file == null) return false;

    try {
      final player = widget.playerFactory();
      _player = player;
      _posSub = player.positionStream.listen((pos) {
        if (!mounted) return;
        setState(() => _position = pos);
      });
      _durSub = player.durationStream.listen((dur) {
        if (!mounted || dur == null) return;
        setState(() => _duration = dur);
      });
      _playSub = player.playingStream.listen((playing) {
        if (!mounted) return;
        setState(() => _isPlaying = playing);
      });

      final loadedDur = await player.setFilePath(file.path);
      if (!mounted) return false;
      setState(() {
        if (loadedDur != null) _duration = loadedDur;
        _isLoaded = true;
        _loadError = false;
      });
      return true;
    } catch (_) {
      if (!mounted) return false;
      setState(() => _loadError = true);
      return false;
    }
  }

  Future<void> _togglePlayPause() async {
    if (_isPlaying) {
      await _player?.pause();
      return;
    }
    final ok = await _ensureLoaded();
    if (!ok) return;
    if (_duration > Duration.zero && _position >= _duration) {
      await _player?.seek(Duration.zero);
    }
    await _player?.play();
  }

  Future<void> _seekToMs(double ms) async {
    final ok = await _ensureLoaded();
    if (!ok) return;
    await _player?.seek(Duration(milliseconds: ms.round()));
  }

  void _disposePlayer() {
    _posSub?.cancel();
    _durSub?.cancel();
    _playSub?.cancel();
    _posSub = null;
    _durSub = null;
    _playSub = null;
    _player?.dispose();
    _player = null;
  }

  @override
  void dispose() {
    _disposePlayer();
    super.dispose();
  }

  String _formatDuration(Duration d) {
    final totalSeconds = d.inSeconds.clamp(0, 359999);
    final minutes = totalSeconds ~/ 60;
    final seconds = totalSeconds % 60;
    return '${minutes.toString().padLeft(2, '0')}:'
        '${seconds.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final strings = AppStrings.of(context);

    if (_missingFile) {
      return _AudioErrorCard(
        label: '${widget.data.name} — ${strings.attachmentMissing}',
        onDelete: widget.readOnly ? null : widget.onDelete,
      );
    }

    final maxMs = _duration.inMilliseconds > 0
        ? _duration.inMilliseconds.toDouble()
        : 1.0;
    final currentMs = _position.inMilliseconds
        .clamp(0, _duration.inMilliseconds > 0 ? _duration.inMilliseconds : 0)
        .toDouble();

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: theme.colorScheme.outlineVariant),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                IconButton.filledTonal(
                  key: const Key('audio_play_pause_button'),
                  tooltip: _isPlaying
                      ? strings.audioPauseTooltip
                      : strings.audioPlayTooltip,
                  icon: Icon(
                    _isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  ),
                  onPressed: _togglePlayPause,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        widget.data.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _loadError
                            ? strings.audioLoadError
                            : '${_formatDuration(_position)} / ${_formatDuration(_duration)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: _loadError
                              ? theme.colorScheme.error
                              : theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 3,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
              ),
              child: Slider(
                value: currentMs.clamp(0.0, maxMs),
                min: 0.0,
                max: maxMs,
                onChanged: _duration.inMilliseconds > 0 ? _seekToMs : null,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AudioErrorCard extends StatelessWidget {
  const _AudioErrorCard({required this.label, this.onDelete});

  final String label;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final strings = AppStrings.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: theme.colorScheme.errorContainer.withValues(alpha: 0.35),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: theme.colorScheme.outlineVariant),
        ),
        child: Row(
          children: [
            Icon(
              Icons.audiotrack_outlined,
              size: 20,
              color: theme.colorScheme.onErrorContainer,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onErrorContainer,
                ),
              ),
            ),
            if (onDelete != null)
              IconButton(
                tooltip: strings.deleteEmbedTooltip,
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                icon: const Icon(Icons.close_rounded),
                onPressed: onDelete,
              ),
          ],
        ),
      ),
    );
  }
}
