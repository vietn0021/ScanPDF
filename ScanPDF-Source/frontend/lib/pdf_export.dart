import 'dart:typed_data';
import 'dart:ui' show Offset, Rect, Size;

import 'package:flutter/services.dart' show rootBundle;
import 'package:image/image.dart' as image;

import 'ocr.dart';
import 'pdf_canvas.dart';
import 'scan_data.dart';

class ExportTooLarge implements Exception {
  const ExportTooLarge(this.actual);
  final int actual;
}

const pdfSizeTargets = [2, 5, 10, 20];
const _mib = 1024 * 1024;

String pdfSize(int bytes) => '${(bytes / _mib).toStringAsFixed(2)} MiB';

Future<({List<Uint8List> images, Uint8List pdf, bool searchable})?> preparePdf({
  required List<ScanPage> pages,
  required PdfPaper paper,
  required PageMarks marks,
  required Map<int, List<OcrLine>> recognized,
  required bool high,
  required bool compress,
  required bool fullBleed,
  required bool runOcr,
  Future<List<OcrLine>> Function(Uint8List)? recognize,
  required int start,
  required int end,
  required int? limitMiB,
  required bool Function(int progress) cancelled,
}) async {
  final target = limitMiB == null ? null : limitMiB * _mib;
  final sizes = [(high ? 2400 : 1650, compress ? (high ? 91 : 76) : 97)];
  if (target != null) {
    sizes.addAll([if (high) (1700, 80), (1320, 69), (1050, 59)]);
  }
  final font = runOcr
      ? await rootBundle.load('assets/fonts/roboto-regular.ttf')
      : null;
  final count = end - start;
  final canSample =
      count >= 5 &&
      !runOcr &&
      marks.watermark == null &&
      marks.signatures.isEmpty;
  for (final (pass, (side, quality)) in sizes.indexed) {
    if (cancelled(0)) return null;
    final sampled = <int, Uint8List>{};
    if (target != null && canSample && pass < sizes.length - 1) {
      for (final index in [start, start + count ~/ 2, end - 1]) {
        sampled[index] = await renderPage(
          pages[index],
          maxSide: side,
          quality: quality,
        );
        if (cancelled(0)) return null;
      }
      final lengths = sampled.values.map((jpeg) => jpeg.length).toList()
        ..sort();
      // Similar samples that all exceed the page budget justify trying the next preset.
      if (lengths.last <= lengths.first * 1.4 &&
          lengths.first * count > target * 1.10) {
        continue;
      }
    }
    final images = <Uint8List>[];
    final bleed = <int>{};
    final text = <int, List<OcrLine>>{};
    var jpegBytes = 0;
    for (var index = start; index < end; index++) {
      final i = index - start;
      var jpeg =
          sampled.remove(index) ??
          await renderPage(pages[index], maxSide: side, quality: quality);
      if (cancelled(i)) return null;
      List<OcrLine>? lines;
      if (runOcr) {
        lines = recognized[index];
        if (lines == null) {
          final ocrImage = side >= ocrImageMaxSide && quality >= ocrJpegQuality
              ? jpeg
              : await renderOcrScan(pages[index]);
          if (cancelled(i)) return null;
          if (recognize == null) {
            throw StateError('OCR requires an online session');
          }
          lines = await recognize(ocrImage);
          recognized[index] = lines;
        }
      }
      if (cancelled(i)) return null;
      final watermark = marks.watermarkFor(index);
      final signature = marks.signatures[index];
      final marked = watermark != null || signature != null;
      if (marked) {
        if (!fullBleed && lines != null && lines.isNotEmpty) {
          final info = image.JpegDecoder().startDecode(jpeg)!;
          final format = pdfPageFormat(paper, info.width, info.height);
          final page = Size(format.width, format.height);
          final scan = scanImageRect(page, info.width / info.height, paper);
          lines = [
            for (final line in lines)
              (
                text: line.text,
                bounds: Rect.fromPoints(
                  _paperPoint(line.bounds.topLeft, scan, page),
                  _paperPoint(line.bounds.bottomRight, scan, page),
                ),
              ),
          ];
        }
        jpeg = await renderMarkedPage(
          jpeg,
          paper,
          watermark,
          signature,
          maxSide: side,
          quality: quality,
          fullBleed: fullBleed,
        );
      }
      if (marked || fullBleed) bleed.add(i);
      if (lines != null && lines.isNotEmpty) text[i] = lines;
      images.add(jpeg);
      jpegBytes += jpeg.length;
      if (cancelled(i + 1)) return null;
      if (!runOcr &&
          target != null &&
          jpegBytes >= target &&
          pass < sizes.length - 1) {
        break;
      }
    }
    if (target != null && jpegBytes >= target && pass < sizes.length - 1) {
      continue;
    }
    final pdf = await makePdf(
      images,
      paper: paper,
      fullBleed: bleed,
      text: text,
      font: font,
    );
    if (cancelled(images.length)) return null;
    if (target == null || pdf.length <= target) {
      return (images: images, pdf: pdf, searchable: text.isNotEmpty);
    }
    if (pass == sizes.length - 1) throw ExportTooLarge(pdf.length);
  }
  throw StateError('Invalid PDF export presets');
}

Offset _paperPoint(Offset normal, Rect scan, Size page) => Offset(
  (scan.left + normal.dx * scan.width) / page.width,
  (scan.top + normal.dy * scan.height) / page.height,
);
