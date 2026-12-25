import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

/// One filled or stroked shape on a PDF page, as a viewer would paint it.
class PdfPaintedShape {
  /// Horizontal extent on the page, in points.
  final double left;
  final double right;

  /// Mean of red, green and blue: 0 is black, 1 is white.
  final double brightness;

  /// Opacity from the graphics state; colours in PDF carry none of their own.
  final double opacity;

  const PdfPaintedShape({
    required this.left,
    required this.right,
    required this.brightness,
    required this.opacity,
  });

  bool coversX(double x) => left <= x && x <= right;

  @override
  String toString() =>
      'shape x:${left.toStringAsFixed(1)}..${right.toStringAsFixed(1)} '
      'brightness:${brightness.toStringAsFixed(2)} opacity:$opacity';
}

class _PaintState {
  /// Horizontal part of the transformation: x' = a*x + c*y + e, and the
  /// vertical part needed to concatenate it.
  List<double> matrix = const [1, 0, 0, 1, 0, 0];
  double fillBrightness = 0;
  double strokeBrightness = 0;
  double fillOpacity = 1;
  double strokeOpacity = 1;

  _PaintState copy() => _PaintState()
    ..matrix = matrix
    ..fillBrightness = fillBrightness
    ..strokeBrightness = strokeBrightness
    ..fillOpacity = fillOpacity
    ..strokeOpacity = strokeOpacity;
}

/// Reads the solid-colour shapes painted by every page of a PDF written by
/// `package:pdf`. Text and images are not shapes and are left out.
List<PdfPaintedShape> readPdfPaintedShapes(Uint8List pdfBytes) {
  final raw = latin1.decode(pdfBytes);
  final graphicStates = <String, ({double fill, double stroke})>{
    for (final match in RegExp(r'(/a\d+)\s*<<(.*?)>>').allMatches(raw))
      match.group(1)!: (
        fill: _opacityEntry(match.group(2)!, 'ca'),
        stroke: _opacityEntry(match.group(2)!, 'CA'),
      ),
  };

  final shapes = <PdfPaintedShape>[];
  for (final content in _pageContents(raw, pdfBytes)) {
    var state = _PaintState();
    final saved = <_PaintState>[];
    final operands = <String>[];
    final pathX = <double>[];

    double number(int fromEnd) =>
        double.parse(operands[operands.length - fromEnd]);
    double brightness() => (number(3) + number(2) + number(1)) / 3;
    void addPoint(double x, double y) => pathX
        .add(state.matrix[0] * x + state.matrix[2] * y + state.matrix[4]);
    void paint({required bool fill, required bool stroke}) {
      if (pathX.isNotEmpty) {
        final left = pathX.reduce(math.min);
        final right = pathX.reduce(math.max);
        if (fill) {
          shapes.add(PdfPaintedShape(
            left: left,
            right: right,
            brightness: state.fillBrightness,
            opacity: state.fillOpacity,
          ));
        }
        if (stroke) {
          shapes.add(PdfPaintedShape(
            left: left,
            right: right,
            brightness: state.strokeBrightness,
            opacity: state.strokeOpacity,
          ));
        }
      }
      pathX.clear();
    }

    for (final token in content.split(RegExp(r'\s+'))) {
      switch (token) {
        case 'q':
          saved.add(state.copy());
        case 'Q':
          state = saved.removeLast();
        case 'cm':
          final next = [for (var i = 6; i >= 1; i--) number(i)];
          final current = state.matrix;
          state.matrix = [
            next[0] * current[0] + next[1] * current[2],
            next[0] * current[1] + next[1] * current[3],
            next[2] * current[0] + next[3] * current[2],
            next[2] * current[1] + next[3] * current[3],
            next[4] * current[0] + next[5] * current[2] + current[4],
            next[4] * current[1] + next[5] * current[3] + current[5],
          ];
        case 'gs':
          final graphicState = graphicStates[operands.last]!;
          state
            ..fillOpacity = graphicState.fill
            ..strokeOpacity = graphicState.stroke;
        case 'rg':
          state.fillBrightness = brightness();
        case 'RG':
          state.strokeBrightness = brightness();
        case 're':
          final x = number(4), y = number(3);
          final width = number(2), height = number(1);
          addPoint(x, y);
          addPoint(x + width, y);
          addPoint(x, y + height);
          addPoint(x + width, y + height);
        case 'm' || 'l':
          addPoint(number(2), number(1));
        case 'c':
          addPoint(number(6), number(5));
          addPoint(number(4), number(3));
          addPoint(number(2), number(1));
        case 'f' || 'f*':
          paint(fill: true, stroke: false);
        case 'S' || 's':
          paint(fill: false, stroke: true);
        case 'B' || 'B*' || 'b' || 'b*':
          paint(fill: true, stroke: true);
        case 'n':
          pathX.clear();
        default:
          operands.add(token);
          continue;
      }
      operands.clear();
    }
  }
  return shapes;
}

double _opacityEntry(String dictionary, String name) {
  final match = RegExp('/$name\\s+([\\d.]+)').firstMatch(dictionary);
  return match == null ? 1 : double.parse(match.group(1)!);
}

/// Inflated content streams: the compressed streams that hold drawing commands
/// rather than fonts or images.
Iterable<String> _pageContents(String raw, Uint8List bytes) sync* {
  final streams = RegExp(r'<<([^\n]*?)>>\s*stream\r?\n').allMatches(raw);
  for (final match in streams) {
    final dictionary = match.group(1)!;
    if (!dictionary.contains('/FlateDecode') ||
        dictionary.contains('/Subtype') ||
        dictionary.contains('/Length1')) {
      continue;
    }
    final end = raw.indexOf('endstream', match.end);
    final inflated = latin1.decode(
      zlib.decode(Uint8List.sublistView(bytes, match.end, end)),
    );
    if (RegExp(r'\bq\b').hasMatch(inflated) &&
        !inflated.contains('begincmap')) {
      yield inflated;
    }
  }
}
