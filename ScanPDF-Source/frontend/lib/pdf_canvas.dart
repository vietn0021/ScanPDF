import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;

import 'common.dart' show accent;
import 'scan_data.dart';

class Watermark {
  const Watermark(this.text, this.opacity, this.page);
  final String text;
  final double opacity;
  final int? page;
}

class HandSignature {
  const HandSignature(this.strokes, this.aspect, this.center, this.width);
  final List<List<Offset>> strokes;
  final double aspect;
  final Offset center;
  final double width;

  HandSignature place(Size paper, {Offset? at, double? scale}) {
    final fit = paper.aspectRatio / aspect;
    final limit = math.min(.55, .86 / fit);
    final w = (scale ?? width).clamp(math.min(.10, limit), limit);
    final x = (at ?? center).dx.clamp(w / 2, 1 - w / 2);
    final h = w * fit;
    final y = (at ?? center).dy.clamp(h / 2, 1 - h / 2);
    return HandSignature(strokes, aspect, Offset(x, y), w.toDouble());
  }

  Rect rect(Size paper) {
    final fitted = place(paper);
    final w = fitted.width * paper.width;
    return Rect.fromCenter(
      center: Offset(
        fitted.center.dx * paper.width,
        fitted.center.dy * paper.height,
      ),
      width: w,
      height: w / aspect,
    );
  }
}

class PageMarks {
  const PageMarks({this.watermark, this.signatures = const {}});
  final Watermark? watermark;
  final Map<int, HandSignature> signatures;
  Watermark? watermarkFor(int i) {
    final mark = watermark;
    return mark != null && (mark.page == null || mark.page == i) ? mark : null;
  }
}

Size paperSize(PdfPaper paper, ui.Image image) {
  final format = pdfPageFormat(paper, image.width, image.height);
  return Size(format.width, format.height);
}

Rect scanImageRect(Size paper, double imageAspect, PdfPaper format) {
  final margin =
      pdfPageMargin(format) * paper.width / pdfPageFormat(format, 1, 1).width;
  final area = Rect.fromLTWH(
    margin,
    margin,
    paper.width - 2 * margin,
    paper.height - 2 * margin,
  );
  final fit = applyBoxFit(BoxFit.contain, Size(imageAspect, 1), area.size);
  return Alignment.center.inscribe(fit.destination, area);
}

void drawSignature(
  Canvas canvas,
  List<List<Offset>> strokes,
  Rect area,
  double strokeWidth,
) {
  final paint = Paint()
    ..color = const Color(0xff19273b)
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round
    ..strokeWidth = strokeWidth;
  Offset point(Offset p) =>
      area.topLeft + Offset(p.dx * area.width, p.dy * area.height);
  for (final stroke in strokes) {
    if (stroke.length < 2) {
      if (stroke.isNotEmpty) {
        canvas.drawPoints(ui.PointMode.points, [point(stroke.first)], paint);
      }
      continue;
    }
    final first = point(stroke.first);
    final path = Path()..moveTo(first.dx, first.dy);
    for (final p in stroke.skip(1)) {
      final v = point(p);
      path.lineTo(v.dx, v.dy);
    }
    canvas.drawPath(path, paint);
  }
}

void _drawImage(Canvas canvas, ui.Image image, Rect area) {
  canvas.drawImageRect(
    image,
    Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
    area,
    Paint()..filterQuality = FilterQuality.medium,
  );
}

class PdfPagePainter extends CustomPainter {
  const PdfPagePainter(
    this.image,
    this.paper,
    this.watermark,
    this.signature, {
    this.fullBleed = false,
    this.selected = false,
  });
  final ui.Image image;
  final PdfPaper paper;
  final Watermark? watermark;
  final HandSignature? signature;
  final bool fullBleed, selected;

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    canvas.save();
    canvas.clipRect(bounds);
    canvas.drawRect(bounds, Paint()..color = Colors.white);
    _drawImage(
      canvas,
      image,
      fullBleed
          ? bounds
          : scanImageRect(size, image.width / image.height, paper),
    );
    drawPageMarks(canvas, size, watermark, signature);
    if (selected && signature != null) {
      canvas.drawRect(
        signature!.rect(size),
        Paint()
          ..color = accent
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(PdfPagePainter old) =>
      image != old.image ||
      paper != old.paper ||
      watermark != old.watermark ||
      signature != old.signature ||
      selected != old.selected ||
      fullBleed != old.fullBleed;
}

void drawPageMarks(
  Canvas canvas,
  Size size,
  Watermark? watermark,
  HandSignature? signature,
) {
  if (watermark case final mark?) {
    final text = TextPainter(
      text: TextSpan(
        text: mark.text,
        style: TextStyle(
          fontFamily: 'Roboto',
          fontWeight: FontWeight.w900,
          fontSize: size.shortestSide * .14,
          color: const Color(0xff364152).withValues(alpha: mark.opacity),
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    final scale = math.min(
      1.0,
      size.shortestSide * .82 / math.max(1, text.width),
    );
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.rotate(-math.pi / 6);
    canvas.scale(scale);
    text.paint(canvas, Offset(-text.width / 2, -text.height / 2));
    text.dispose();
    canvas.restore();
  }
  if (signature case final mark?) {
    final area = mark.rect(size);
    drawSignature(
      canvas,
      mark.strokes,
      area.deflate(area.width * .025),
      area.width * .014,
    );
  }
}

Future<ui.Image> decodePageImage(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  try {
    return (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
}

Future<Uint8List> drawPageJpeg(
  Size format,
  int maxSide,
  int quality,
  void Function(Canvas, Size) draw,
) async {
  final factor = maxSide / format.longestSide;
  final size = Size(
    (format.width * factor).roundToDouble().clamp(1, maxSide.toDouble()),
    (format.height * factor).roundToDouble().clamp(1, maxSide.toDouble()),
  );
  final recorder = ui.PictureRecorder();
  draw(Canvas(recorder), size);
  final picture = recorder.endRecording();
  try {
    final bitmap = await picture.toImage(
      size.width.toInt(),
      size.height.toInt(),
    );
    try {
      final rgba = await bitmap.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (rgba == null) throw const FormatException('Không thể dựng trang PDF');
      return await compute(_jpeg, (
        data: rgba,
        width: bitmap.width,
        height: bitmap.height,
        quality: quality,
      ));
    } finally {
      bitmap.dispose();
    }
  } finally {
    picture.dispose();
  }
}

Uint8List _jpeg(({ByteData data, int width, int height, int quality}) input) =>
    img.encodeJpg(
      img.Image.fromBytes(
        width: input.width,
        height: input.height,
        bytes: input.data.buffer,
        bytesOffset: input.data.offsetInBytes,
        numChannels: 4,
      ),
      quality: input.quality,
    );

Future<Uint8List> renderMarkedPage(
  Uint8List jpeg,
  PdfPaper paper,
  Watermark? watermark,
  HandSignature? signature, {
  required int maxSide,
  required int quality,
  bool fullBleed = false,
}) async {
  final image = await decodePageImage(jpeg);
  try {
    final painter = PdfPagePainter(
      image,
      paper,
      watermark,
      signature,
      fullBleed: fullBleed,
    );
    return await drawPageJpeg(
      paperSize(paper, image),
      maxSide,
      quality,
      painter.paint,
    );
  } finally {
    image.dispose();
  }
}

Future<ScanPage> makeCardSheet(ScanPage front, ScanPage back) async {
  final first = await decodePageImage(
    await renderPage(front, maxSide: 1600, quality: 94),
  );
  try {
    final second = await decodePageImage(
      await renderPage(back, maxSide: 1600, quality: 94),
    );
    try {
      final bytes = await drawPageJpeg(const Size(210, 297), 2400, 95, (
        canvas,
        size,
      ) {
        canvas.drawColor(Colors.white, BlendMode.src);
        final scale = size.width / 210;
        for (final (i, image) in [first, second].indexed) {
          final box = Rect.fromCenter(
            center: Offset(
              size.width / 2,
              size.height / 2 + (i == 0 ? -36 : 36) * scale,
            ),
            width: 85.6 * scale,
            height: 53.98 * scale,
          );
          final imageSize = Size(
            image.width.toDouble(),
            image.height.toDouble(),
          );
          final fit = applyBoxFit(BoxFit.contain, imageSize, box.size);
          _drawImage(
            canvas,
            image,
            Alignment.center.inscribe(fit.destination, box),
          );
        }
      });
      return ScanPage(bytes);
    } finally {
      second.dispose();
    }
  } finally {
    first.dispose();
  }
}
