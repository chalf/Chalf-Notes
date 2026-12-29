// SPDX-License-Identifier: GPL-3.0-or-later
part of 'bottom_format_bar.dart';

class _ColorPopup extends StatefulWidget {
  const _ColorPopup({
    required this.title,
    required this.clearLabel,
    required this.colors,
    required this.selected,
    required this.close,
    required this.select,
  });

  final String title;
  final String clearLabel;
  final List<String> colors;
  final String? selected;
  final VoidCallback close;
  final ValueChanged<String?> select;

  @override
  State<_ColorPopup> createState() => _ColorPopupState();
}

enum _ColorView { pages, palette, custom }

class _ColorPopupState extends State<_ColorPopup> {
  static const _perPage = 8;
  late int _page =
      math.max(0, widget.colors.indexOf(widget.selected ?? '')) ~/ _perPage;
  late PageController _pages = PageController(
    initialPage: _page,
    keepPage: false,
  );
  late HSVColor _custom = HSVColor.fromColor(
    _parseHexColor(widget.selected) ?? Colors.red,
  );
  final _hex = TextEditingController();
  final _rgb = List.generate(3, (_) => TextEditingController());
  bool _invalidHex = false;
  bool _invalidRgb = false;

  @override
  void initState() {
    super.initState();
    _syncFields();
  }

  String get _hexValue =>
      '#${_custom.toColor().toARGB32().toRadixString(16).substring(2).toUpperCase()}';

  // Leave the active input untouched so typing never moves its caret.
  void _syncFields({bool hex = true, bool rgb = true}) {
    if (hex) _hex.text = _hexValue;
    if (rgb) {
      final value = _custom.toColor().toARGB32();
      for (var i = 0; i < 3; i++) {
        _rgb[i].text = ((value >> (16 - i * 8)) & 255).toString();
      }
    }
    _invalidHex = _invalidRgb = false;
  }

  void _editHex(String input) {
    final text = input.trim();
    setState(() {
      _invalidHex = !RegExp(r'^#?[0-9a-fA-F]{6}$').hasMatch(text);
      if (_invalidHex) return;
      _custom = HSVColor.fromColor(_parseHexColor(text)!);
      _syncFields(hex: false);
    });
  }

  void _editRgb(String _) {
    final channels = _rgb.map((field) => field.text.trim()).toList();
    setState(() {
      _invalidRgb = channels.any(
        (v) => !RegExp(r'^[0-9]{1,3}$').hasMatch(v) || int.parse(v) > 255,
      );
      if (_invalidRgb) return;
      final [r, g, b] = channels.map(int.parse).toList();
      _custom = HSVColor.fromColor(Color.fromARGB(255, r, g, b));
      _syncFields(rgb: false);
    });
  }

  _ColorView _view = _ColorView.pages;
  int get _count => widget.colors.length ~/ _perPage;

  @override
  void dispose() {
    _pages.dispose();
    _hex.dispose();
    for (final field in _rgb) {
      field.dispose();
    }
    super.dispose();
  }

  void _choose(String? hex) {
    widget.close();
    widget.select(hex);
  }

  Widget _row(int page) {
    return Row(
      children: [
        for (final hex in widget.colors.skip(page * _perPage).take(_perPage))
          Expanded(child: _swatch(hex)),
      ],
    );
  }

  Widget _swatch(String hex) {
    final color = _parseHexColor(hex)!;
    final selected = widget.selected == hex;
    return Semantics(
      button: true,
      selected: selected,
      label: hex,
      child: InkWell(
        onTap: () => _choose(hex),
        customBorder: const CircleBorder(),
        child: SizedBox(
          height: 40,
          child: Center(
            child: Container(
              width: 29,
              height: 29,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: color,
                border: Border.all(
                  color: Theme.of(context).colorScheme.outlineVariant,
                  width: .7,
                ),
              ),
              child: selected
                  ? Icon(
                      Icons.check_rounded,
                      size: 19,
                      color: color.computeLuminance() > .45
                          ? Colors.black
                          : Colors.white,
                    )
                  : null,
            ),
          ),
        ),
      ),
    );
  }

  Widget _customColor(AppStrings strings) {
    final theme = Theme.of(context);
    final valid = !_invalidHex && !_invalidRgb;
    void apply() {
      if (valid) _choose(_hexValue);
    }

    Widget field(
      String label,
      TextEditingController controller, {
      bool hex = false,
    }) => TextField(
      key: ValueKey('color-$label'),
      controller: controller,
      keyboardType: hex ? TextInputType.text : TextInputType.number,
      textCapitalization: hex
          ? TextCapitalization.characters
          : TextCapitalization.none,
      autocorrect: false,
      enableSuggestions: false,
      selectAllOnFocus: true,
      textInputAction: TextInputAction.done,
      onChanged: hex ? _editHex : _editRgb,
      onSubmitted: (_) => apply(),
      decoration: InputDecoration(
        isDense: true,
        labelText: label,
        hintText: hex ? '#RRGGBB' : '0–255',
        border: const OutlineInputBorder(),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 10,
          vertical: 12,
        ),
      ),
    );

    Widget slider(String label, double value, ValueChanged<double> update) =>
        Semantics(
          label: label,
          child: Slider(
            value: value,
            onChanged: (v) => setState(() {
              update(v);
              _syncFields();
            }),
          ),
        );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(height: 8),
        Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: _custom.toColor(),
                border: Border.all(color: theme.colorScheme.outlineVariant),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(child: field('HEX', _hex, hex: true)),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: valid ? apply : null,
              child: Text(strings.fmtApply),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            for (var i = 0; i < 3; i++) ...[
              if (i > 0) const SizedBox(width: 8),
              Expanded(child: field('RGB'[i], _rgb[i])),
            ],
          ],
        ),
        if (!valid)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Semantics(
              liveRegion: true,
              child: Text(
                _invalidHex ? strings.fmtInvalidHex : strings.fmtInvalidRgb,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ),
          ),
        slider(
          strings.fmtHue,
          _custom.hue / 360,
          (v) => _custom = _custom.withHue(v * 360),
        ),
        slider(
          strings.fmtSaturation,
          _custom.saturation,
          (v) => _custom = _custom.withSaturation(v),
        ),
        slider(
          strings.fmtBrightness,
          _custom.value,
          (v) => _custom = _custom.withValue(v),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppStrings.of(context);
    final theme = Theme.of(context);
    final labels = MaterialLocalizations.of(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              if (_view != _ColorView.pages)
                IconButton(
                  tooltip: labels.backButtonTooltip,
                  icon: const Icon(Icons.arrow_back_rounded),
                  onPressed: () {
                    _pages.dispose();
                    _pages = PageController(
                      initialPage: _page,
                      keepPage: false,
                    );
                    setState(() => _view = _ColorView.pages);
                  },
                ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: Text(
                    widget.title,
                    style: theme.textTheme.titleSmall,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              if (_view == _ColorView.pages) ...[
                IconButton(
                  tooltip: strings.fmtPalette,
                  icon: const Icon(Icons.grid_view_rounded, size: 20),
                  onPressed: () => setState(() => _view = _ColorView.palette),
                ),
                IconButton(
                  tooltip: strings.fmtCustomColor,
                  onPressed: () => setState(() => _view = _ColorView.custom),
                  icon: const DecoratedBox(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: SweepGradient(
                        colors: [
                          Colors.red,
                          Colors.yellow,
                          Colors.green,
                          Colors.cyan,
                          Colors.blue,
                          Colors.purple,
                          Colors.red,
                        ],
                      ),
                    ),
                    child: SizedBox.square(dimension: 21),
                  ),
                ),
              ],
              IconButton(
                tooltip: labels.closeButtonTooltip,
                icon: const Icon(Icons.close_rounded, size: 19),
                onPressed: widget.close,
              ),
            ],
          ),
          if (_view == _ColorView.custom)
            _customColor(strings)
          else ...[
            if (_view == _ColorView.palette)
              for (var page = 0; page < _count; page++) _row(page)
            else
              SizedBox(
                height: 42,
                child: PageView.builder(
                  controller: _pages,
                  itemCount: _count,
                  onPageChanged: (index) => setState(() => _page = index),
                  itemBuilder: (_, page) => _row(page),
                ),
              ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                if (_view == _ColorView.pages)
                  for (var page = 0; page < _count; page++)
                    Semantics(
                      button: true,
                      selected: _page == page,
                      label: '${page + 1}/$_count',
                      child: InkWell(
                        onTap: () => _pages.animateToPage(
                          page,
                          duration: const Duration(milliseconds: 180),
                          curve: Curves.easeOut,
                        ),
                        child: SizedBox(
                          width: 24,
                          height: 36,
                          child: Center(
                            child: CircleAvatar(
                              radius: _page == page ? 4 : 3,
                              backgroundColor: _page == page
                                  ? theme.colorScheme.primary
                                  : theme.colorScheme.outlineVariant,
                            ),
                          ),
                        ),
                      ),
                    ),
                const Spacer(),
                Flexible(
                  flex: 5,
                  child: TextButton(
                    onPressed: () => _choose(null),
                    child: Text(
                      widget.clearLabel,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
