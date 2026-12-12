import 'package:flutter/material.dart';

/// Symbol für wiederkehrende Artikel: Kalender mit Pfeil im Uhrzeigersinn.
/// [off] streicht es durch (ausgeschaltet, von der Automatik ausgenommen).
///
/// Verhält sich wie [Icon]: Größe und Farbe kommen, wenn nicht angegeben,
/// aus dem [IconTheme] – so passt es in hellem und dunklem Design und in
/// Knöpfen, die die Farbe je nach Zustand setzen. Der Spalt neben dem
/// Schrägstrich ist durchsichtig, nicht in Hintergrundfarbe gemalt.
class RecurringIcon extends StatelessWidget {
  const RecurringIcon({super.key, this.off = false, this.size, this.color});

  final bool off;
  final double? size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final theme = IconTheme.of(context);
    final size = this.size ?? theme.size ?? 24;
    var color = this.color ?? theme.color ?? const Color(0xFF000000);
    if (this.color == null && theme.opacity != null && theme.opacity != 1) {
      color = color.withValues(alpha: color.a * theme.opacity!);
    }
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: size,
        child: CustomPaint(
          painter: _RecurringPainter(color: color, off: off),
        ),
      ),
    );
  }
}

class _RecurringPainter extends CustomPainter {
  _RecurringPainter({required this.color, required this.off});

  final Color color;
  final bool off;

  /// Material Icon „event_repeat“ (Apache-2.0, Google) mit gespiegeltem
  /// Pfeil, im 24er Raster. Erzeugt aus MaterialIcons-Regular.otf des
  /// Flutter-SDK.
  static final Path _glyph = Path()
    ..moveTo(21, 12)
    ..lineTo(21, 6)
    ..cubicTo(21, 4.922, 20.109, 3.984, 18.984, 3.984)
    ..lineTo(18, 3.984)
    ..lineTo(18, 2.016)
    ..lineTo(15.984, 2.016)
    ..lineTo(15.984, 3.984)
    ..lineTo(8.016, 3.984)
    ..lineTo(8.016, 2.016)
    ..lineTo(6, 2.016)
    ..lineTo(6, 3.984)
    ..lineTo(5.016, 3.984)
    ..cubicTo(3.891, 3.984, 3, 4.922, 3, 6)
    ..lineTo(3, 20.016)
    ..cubicTo(3, 21.094, 3.891, 21.984, 5.016, 21.984)
    ..lineTo(12, 21.984)
    ..lineTo(12, 20.016)
    ..lineTo(5.016, 20.016)
    ..lineTo(5.016, 9.984)
    ..lineTo(18.984, 9.984)
    ..lineTo(18.984, 12)
    ..lineTo(21, 12)
    ..close()
    ..moveTo(22.359, 20.016)
    ..lineTo(23.906, 20.016)
    ..cubicTo(23.438, 22.266, 21.422, 24, 19.031, 24)
    ..cubicTo(16.266, 24, 14.016, 21.75, 14.016, 18.984)
    ..cubicTo(14.016, 16.219, 16.266, 14.016, 19.031, 14.016)
    ..cubicTo(20.391, 14.016, 21.609, 14.531, 22.5, 15.422)
    ..lineTo(22.5, 14.016)
    ..lineTo(24, 14.016)
    ..lineTo(24, 18)
    ..lineTo(20.016, 18)
    ..lineTo(20.016, 16.5)
    ..lineTo(21.469, 16.5)
    ..cubicTo(20.812, 15.891, 19.969, 15.516, 19.031, 15.516)
    ..cubicTo(17.062, 15.516, 15.516, 17.062, 15.516, 18.984)
    ..cubicTo(15.516, 20.953, 17.062, 22.5, 19.031, 22.5)
    ..cubicTo(20.625, 22.5, 21.938, 21.469, 22.359, 20.016)
    ..close();

  static const _slashFrom = Offset(3.5, 3.5);
  static const _slashTo = Offset(20.5, 20.5);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 24, size.height / 24);
    if (!off) {
      canvas.drawPath(_glyph, Paint()..color = color);
      canvas.restore();
      return;
    }
    canvas.saveLayer(const Rect.fromLTWH(0, 0, 24, 24), Paint());
    canvas.drawPath(_glyph, Paint()..color = color);
    // Spalt beiderseits des Strichs, damit er sich vom Kalender abhebt.
    canvas.drawLine(
      _slashFrom,
      _slashTo,
      Paint()
        ..blendMode = BlendMode.clear
        ..strokeWidth = 4.5
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawLine(
      _slashFrom,
      _slashTo,
      Paint()
        ..color = color
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round,
    );
    canvas.restore();
    canvas.restore();
  }

  @override
  bool shouldRepaint(_RecurringPainter old) =>
      old.color != color || old.off != off;
}
