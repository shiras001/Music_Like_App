// ignore_for_file: deprecated_member_use

part of 'app_ui.dart';

// ==============================================================================
// テキストマーキーウィジェット（自動流動表示）
// ==============================================================================

class _AnimatedMarquee extends StatefulWidget {
  final String text;
  final double fontSize;
  final Color? color;
  final FontWeight fontWeight;
  final int initialDelayMs;

  const _AnimatedMarquee({
    required this.text,
    this.fontSize = 14,
    this.color,
    this.fontWeight = FontWeight.w500,
    this.initialDelayMs = 500,
  });

  @override
  State<_AnimatedMarquee> createState() => _AnimatedMarqueeState();
}

class _AnimatedMarqueeState extends State<_AnimatedMarquee> {
  late final ScrollController _scrollController;
  final GlobalKey _textKey = GlobalKey();
  int _scrollGeneration = 0;

  double get _gapWidth => widget.fontSize * 3;

  @override
  void initState() {
    super.initState();
    _scrollController = ScrollController();
    _restartScroll();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _restartScroll();
  }

  @override
  void didUpdateWidget(covariant _AnimatedMarquee oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text ||
        oldWidget.fontSize != widget.fontSize ||
        oldWidget.fontWeight != widget.fontWeight ||
        oldWidget.color != widget.color ||
        oldWidget.initialDelayMs != widget.initialDelayMs) {
      _restartScroll();
    }
  }

  void _restartScroll() {
    final generation = ++_scrollGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || generation != _scrollGeneration) return;
      if (_scrollController.hasClients) {
        _scrollController.jumpTo(0);
      }
      unawaited(_scrollRepeatedly(generation));
    });
  }

  Future<void> _scrollRepeatedly(int generation) async {
    await Future<void>.delayed(Duration(milliseconds: widget.initialDelayMs));

    while (mounted && generation == _scrollGeneration) {
      if (!_scrollController.hasClients) return;

      final textObject = _textKey.currentContext?.findRenderObject();
      if (textObject is! RenderBox) return;

      final position = _scrollController.position;
      if (textObject.size.width <= position.viewportDimension) return;

      final distance = (textObject.size.width + _gapWidth)
          .clamp(0.0, position.maxScrollExtent)
          .toDouble();
      if (distance <= 0) return;

      final durationMs =
          (distance / 30 * 1000).round().clamp(3000, 30000).toInt();
      await _scrollController.animateTo(
        distance,
        duration: Duration(milliseconds: durationMs),
        curve: Curves.easeOutCubic,
      );

      if (!mounted || generation != _scrollGeneration) return;
      await Future<void>.delayed(const Duration(seconds: 5));
      if (!mounted || generation != _scrollGeneration) return;

      if (_scrollController.hasClients) {
        _scrollController.jumpTo(0);
      }
    }
  }

  @override
  void dispose() {
    _scrollGeneration++;
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      color: widget.color ?? Theme.of(context).textTheme.bodyMedium?.color,
      fontSize: widget.fontSize,
      fontWeight: widget.fontWeight,
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final textPainter = TextPainter(
          text: TextSpan(text: widget.text, style: style),
          textDirection: Directionality.of(context),
          textScaleFactor: MediaQuery.textScaleFactorOf(context),
          maxLines: 1,
        )..layout();
        final textWidth = textPainter.width;
        textPainter.dispose();

        if (textWidth <= constraints.maxWidth) {
          return Text(
            widget.text,
            maxLines: 1,
            overflow: TextOverflow.clip,
            style: style,
          );
        }

        Widget title() => Text(
              widget.text,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.clip,
              style: style,
            );

        return ClipRect(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            controller: _scrollController,
            physics: const NeverScrollableScrollPhysics(),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  widget.text,
                  key: _textKey,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.clip,
                  style: style,
                ),
                SizedBox(width: _gapWidth),
                title(),
              ],
            ),
          ),
        );
      },
    );
  }
}
