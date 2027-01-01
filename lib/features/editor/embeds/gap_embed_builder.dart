// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/widgets.dart';
import 'package:flutter_quill/flutter_quill.dart';

import '../../../domain/embeds.dart';

/// Renders a `gap` embed as invisible blank space of its stored height
/// (BUG-108). It is created by tapping far below the last line.
class NoteGapEmbedBuilder extends EmbedBuilder {
  const NoteGapEmbedBuilder();

  @override
  String get key => NoteEmbedTypes.gap;

  @override
  bool get expanded => true;

  @override
  Widget build(BuildContext context, EmbedContext embedContext) {
    final data = GapEmbedData.tryFromPayload(embedContext.node.value.data);
    return SizedBox(
      key: const Key('note_gap_embed'),
      width: double.infinity,
      height: data?.height ?? 0,
    );
  }
}
