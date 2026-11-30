import 'dart:convert';
import 'dart:math' as math;

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'scan_data.dart';

enum TextPageLayout { body, contents }

enum TextDocumentFont {
  arial(
    'Arial',
    'Liberation Sans',
    'LiberationSans',
    'ArialMT',
    'Arial-BoldMT',
  ),
  timesNewRoman(
    'Times New Roman',
    'Liberation Serif',
    'LiberationSerif',
    'TimesNewRomanPSMT',
    'TimesNewRomanPS-BoldMT',
  );

  const TextDocumentFont(
    this.name,
    this.compatible,
    this.asset,
    this.regularName,
    this.boldName,
  );

  final String name, compatible, asset, regularName, boldName;
}

typedef PdfFontPair = ({ByteData regular, ByteData bold});
typedef TextDraft = ({String text, TextPageLayout layout});
typedef TextRow = ({String text, bool title, String? pageNumber});

final _contentsTitle = RegExp(r'^m[ụu]c\s+l[ụu]c$', caseSensitive: false);
final _entry = RegExp(
  r'^(?:câu|cau|chương|chưong|phần|mục)\s+\d',
  caseSensitive: false,
);
final _leader = RegExp(r'^(.*?)\s*(?:\t+|[.…·]{2,}|…+)\s*([0-9]+)\s*$');
final _digits = RegExp(r'^\d{1,4}$');

TextDraft draftFromOcr(List<OcrLine> lines) {
  if (lines.isEmpty) return (text: '', layout: TextPageLayout.body);
  final ordered = [...lines]
    ..sort((a, b) => a.bounds.center.dy.compareTo(b.bounds.center.dy));
  final numberColumn = ordered
      .where(
        (line) =>
            line.bounds.left > .62 &&
            line.bounds.width < .13 &&
            RegExp(r'^[\p{L}\d]{1,4}$', unicode: true).hasMatch(line.text),
      )
      .toList();
  final content = ordered.where((line) => !numberColumn.contains(line));
  final likelyContents =
      ordered.any((line) => _contentsTitle.hasMatch(line.text.trim())) ||
      (numberColumn.length >= 3 &&
          content.where((line) => _entry.hasMatch(line.text)).length >= 3) ||
      content
              .where(
                (line) =>
                    _entry.hasMatch(line.text) && _leader.hasMatch(line.text),
              )
              .length >=
          3;
  if (!likelyContents) {
    return (
      text: lines.map((line) => line.text).join('\n'),
      layout: TextPageLayout.body,
    );
  }

  final paired = <OcrLine>{};
  final results = <({double y, String text})>[];
  for (final line in content) {
    final y = line.bounds.center.dy;
    final tolerance = math.max(.008, line.bounds.height * .85);
    OcrLine? number;
    var nearest = tolerance;
    for (final candidate in numberColumn) {
      final distance = (candidate.bounds.center.dy - y).abs();
      if (!paired.contains(candidate) &&
          distance < nearest &&
          candidate.bounds.left - line.bounds.right >= .02 &&
          !_contentsTitle.hasMatch(line.text.trim())) {
        number = candidate;
        nearest = distance;
      }
    }
    if (number != null) paired.add(number);
    results.add((
      y: y,
      text: number == null
          ? line.text
          : '${line.text.replaceFirst(RegExp(r'[.…·\s]+$'), '')} … ${number.text}',
    ));
  }
  for (final line in numberColumn.where((line) => !paired.contains(line))) {
    results.add((y: line.bounds.center.dy, text: line.text));
  }
  results.sort((a, b) => a.y.compareTo(b.y));
  return (
    text: results.map((line) => line.text).join('\n'),
    layout: TextPageLayout.contents,
  );
}

List<TextRow> textRows(TextDraft draft) => [
  for (final input in draft.text.trim().split('\n'))
    _textRow(input.trim(), draft.layout),
];

TextRow _textRow(String text, TextPageLayout layout) {
  final title = _contentsTitle.hasMatch(text);
  if (layout == TextPageLayout.contents && !title) {
    final match = _leader.firstMatch(text);
    if (match != null &&
        match[1]!.trim().isNotEmpty &&
        _digits.hasMatch(match[2]!)) {
      return (text: match[1]!.trimRight(), title: false, pageNumber: match[2]);
    }
  }
  return (text: text, title: title, pageNumber: null);
}

const _left = 25.0;
const _right = 20.0;
const _vertical = 25.0;
const _textSize = 11.0;
const _titleSize = 16.0;
const _a4TextWidth = (210 - _left - _right) * PdfPageFormat.mm;

Future<Uint8List> createTextPdf(
  List<TextDraft> drafts, {
  required TextDocumentFont family,
  PdfFontPair? imported,
}) async {
  final path = 'assets/fonts/liberation/${family.asset}';
  final regular =
      imported?.regular ?? await rootBundle.load('$path-Regular.ttf');
  final bold = imported?.bold ?? await rootBundle.load('$path-Bold.ttf');
  final document = pw.Document(creator: 'ScanPDF');
  final font = PdfTtfFont(document.document, regular);
  final header = PdfTtfFont(document.document, bold);
  for (final draft in drafts.where((draft) => draft.text.trim().isNotEmpty)) {
    document.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.fromLTRB(
          _left * PdfPageFormat.mm,
          _vertical * PdfPageFormat.mm,
          _right * PdfPageFormat.mm,
          _vertical * PdfPageFormat.mm,
        ),
        maxPages: 1000,
        build: (_) => textRows(
          draft,
        ).expand((row) => _pdfRows(row, font, header)).toList(),
      ),
    );
  }
  return document.save();
}

// Only outline fonts that permit document embedding and subsetting are used.
String embeddableFontName(ByteData bytes) {
  if (bytes.lengthInBytes < 12 || bytes.getUint32(0) != 0x00010000) {
    throw const FormatException('Tệp phải là font TrueType (.ttf).');
  }
  final tables = bytes.getUint16(4);
  if (12 + tables * 16 > bytes.lengthInBytes) {
    throw const FormatException('Tệp font không hợp lệ.');
  }
  int? embedding;
  for (var i = 0; i < tables; i++) {
    final record = 12 + 16 * i;
    final offset = bytes.getUint32(record + 8);
    final length = bytes.getUint32(record + 12);
    if (offset + length > bytes.lengthInBytes) {
      throw const FormatException('Tệp font không hợp lệ.');
    }
    if (bytes.getUint32(record) == 0x4f532f32 && length >= 10) {
      embedding = bytes.getUint16(offset + 8);
    }
  }
  if (embedding != 0 && embedding != 4 && embedding != 8) {
    throw const FormatException('Font này không cho phép nhúng vào PDF.');
  }
  final face = TtfParser(bytes);
  if (face.glyphOffsets.isEmpty ||
      !'Tiếng Việt ă â đ ê ô ơ ư ễ ộ ự Ỹ'.runes.every(
        face.charToGlyphIndexMap.containsKey,
      )) {
    throw const FormatException('Font cần có bộ ký tự tiếng Việt.');
  }
  return face.fontName;
}

Iterable<pw.Widget> _pdfRows(TextRow row, PdfFont font, PdfFont header) sync* {
  if (row.text.isEmpty) {
    yield pw.SizedBox(height: 8);
    return;
  }
  final active = row.title ? header : font;
  final size = row.title ? _titleSize : _textSize;
  final number = row.pageNumber == null ? '' : ' ${row.pageNumber}';
  final numberWidth = active.stringMetrics(number).advanceWidth * size;
  final wraps = _wrapPdfLine(
    row.text,
    active,
    size,
    _a4TextWidth - (number.isEmpty ? 0 : numberWidth + 20),
  ).toList();
  for (final (index, line) in wraps.indexed) {
    final last = index == wraps.length - 1;
    final height =
        size +
        (row.title
            ? 12
            : last
            ? 7
            : 4);
    yield pw.CustomPaint(
      size: PdfPoint(_a4TextWidth, height),
      painter: (canvas, bounds) {
        // Draw a whole line so PDF readers retain the literal spaces when copying text.
        final advance = active.stringMetrics(line).advanceWidth * size;
        final baseline = height - size;
        canvas.setFillColor(PdfColors.black);
        canvas.drawString(
          active,
          size,
          line,
          row.title ? (bounds.x - advance) / 2 : 0,
          baseline,
        );
        if (last && number.isNotEmpty) {
          final numberX = bounds.x - numberWidth;
          canvas.drawString(active, size, number, numberX, baseline);
          if (numberX - advance > 10) {
            canvas
              ..setStrokeColor(PdfColors.black)
              ..setLineWidth(.55)
              ..setLineDashPattern([1, 2]);
            canvas
              ..drawLine(advance + 4, baseline + 1, numberX - 4, baseline + 1)
              ..strokePath();
          }
        }
      },
    );
  }
}

Iterable<String> _wrapPdfLine(
  String text,
  PdfFont font,
  double size,
  double maxWidth,
) sync* {
  final letters = text.replaceAll(RegExp(r'\s+'), ' ').runes.toList();
  var start = 0;
  while (start < letters.length) {
    var end = start;
    var space = start;
    var width = 0.0;
    while (end < letters.length) {
      width += font.glyphMetrics(letters[end]).advanceWidth * size;
      if (width > maxWidth && end > start) break;
      if (letters[end] == 32) space = end;
      end++;
    }
    if (end < letters.length && space > start) end = space;
    yield String.fromCharCodes(letters.getRange(start, end));
    start = end;
    while (start < letters.length && letters[start] == 32) {
      start++;
    }
  }
}

const _xml = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>';
const _w = 'http://schemas.openxmlformats.org/wordprocessingml/2006/main';
const _relationships =
    'http://schemas.openxmlformats.org/package/2006/relationships';
const _office =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships';

String _xmlText(String text) =>
    const HtmlEscape(HtmlEscapeMode.element).convert(
      String.fromCharCodes(
        text.runes.where(
          (code) => code >= 0x20 && code != 0xfffe && code != 0xffff,
        ),
      ),
    );

int _twips(double mm) => (mm / 25.4 * 1440).round();

Uint8List createTextWord(
  List<TextDraft> drafts, {
  required TextDocumentFont family,
}) {
  final rightTab = _twips(210 - _left - _right);
  final body = StringBuffer();
  for (final (index, draft)
      in drafts.where((draft) => draft.text.trim().isNotEmpty).indexed) {
    if (index != 0) body.write('<w:p><w:r><w:br w:type="page"/></w:r></w:p>');
    for (final row in textRows(draft)) {
      body.write('<w:p><w:pPr>');
      if (row.pageNumber != null) {
        body.write(
          '<w:tabs><w:tab w:val="right" w:leader="dot" w:pos="$rightTab"/></w:tabs>',
        );
      }
      body.write(
        '<w:spacing w:after="${row.title ? 160 : 80}" w:line="276" w:lineRule="auto"/>',
      );
      if (row.title) body.write('<w:jc w:val="center"/>');
      body.write(
        '</w:pPr><w:r><w:rPr><w:rFonts w:ascii="${family.name}" w:hAnsi="${family.name}" '
        'w:eastAsia="${family.name}" w:cs="${family.name}"/>',
      );
      if (row.title) body.write('<w:b/>');
      body.write(
        '<w:sz w:val="${((row.title ? _titleSize : _textSize) * 2).round()}"/>'
        '<w:lang w:val="vi-VN"/></w:rPr><w:t xml:space="preserve">${_xmlText(row.text)}</w:t>',
      );
      if (row.pageNumber != null) {
        body.write('<w:tab/><w:t>${row.pageNumber}</w:t>');
      }
      body.write('</w:r></w:p>');
    }
  }
  final parts = {
    '[Content_Types].xml':
        '$_xml<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
        '</Types>',
    '_rels/.rels':
        '$_xml<Relationships xmlns="$_relationships">'
        '<Relationship Id="rId1" Type="$_office/officeDocument" Target="word/document.xml"/></Relationships>',
    'word/document.xml':
        '$_xml<w:document xmlns:w="$_w"><w:body>$body<w:sectPr>'
        '<w:pgSz w:w="${_twips(210)}" w:h="${_twips(297)}"/>'
        '<w:pgMar w:top="${_twips(_vertical)}" w:right="${_twips(_right)}" w:bottom="${_twips(_vertical)}" '
        'w:left="${_twips(_left)}" w:header="0" w:footer="0" w:gutter="0"/>'
        '</w:sectPr></w:body></w:document>',
  };
  final archive = Archive();
  for (final part in parts.entries) {
    final bytes = utf8.encode(part.value);
    archive.addFile(ArchiveFile(part.key, bytes.length, bytes));
  }
  return ZipEncoder().encodeBytes(archive);
}
