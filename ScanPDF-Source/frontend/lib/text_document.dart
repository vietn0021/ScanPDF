import 'dart:convert';
import 'dart:math' as math;

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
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
    'Arial-ItalicMT',
    'Arial-BoldItalicMT',
  ),
  timesNewRoman(
    'Times New Roman',
    'Liberation Serif',
    'LiberationSerif',
    'TimesNewRomanPSMT',
    'TimesNewRomanPS-BoldMT',
    'TimesNewRomanPS-ItalicMT',
    'TimesNewRomanPS-BoldItalicMT',
  );

  const TextDocumentFont(
    this.name,
    this.compatible,
    this.asset,
    this.regularName,
    this.boldName,
    this.italicName,
    this.boldItalicName,
  );

  final String name,
      compatible,
      asset,
      regularName,
      boldName,
      italicName,
      boldItalicName;
}

typedef PdfFontFaces = ({
  ByteData regular,
  ByteData bold,
  ByteData? italic,
  ByteData? boldItalic,
});

enum TextMark {
  bold(1),
  italic(2);

  const TextMark(this.bit);
  final int bit;
}

const _bold = 1,
    _italic = 2,
    _ink = 3,
    _heading = 4,
    _center = 8,
    _rightAlign = 16;
const _alignment = _center | _rightAlign;

class TextDraft {
  const TextDraft({
    required this.text,
    required this.layout,
    this.formats = const [],
  });

  final String text;
  final TextPageLayout layout;
  // Indexed by UTF-16 offset to match Flutter selections and edits.
  final List<int> formats;
}

typedef TextRun = ({String text, int marks});
typedef TextRow = ({
  List<TextRun> runs,
  bool title,
  TextAlign alignment,
  String? pageNumber,
  String text,
});

class TextDocumentController extends TextEditingController {
  TextDocumentController(TextDraft draft)
    : _formats = draft.formats.isEmpty
          ? Uint8List(draft.text.length)
          : Uint8List.fromList(draft.formats),
      super(text: draft.text);

  Uint8List _formats;

  TextDraft draft(TextPageLayout layout) => TextDraft(
    text: text,
    layout: layout,
    formats: Uint8List.fromList(_formats),
  );

  @override
  set value(TextEditingValue next) {
    final previous = value;
    if (previous.text != next.text) {
      final before = previous.text;
      final after = next.text;
      final shorter = math.min(before.length, after.length);
      final selectionHint = previous.selection.isValid && next.selection.isValid
          ? math.min(previous.selection.start, next.selection.start)
          : shorter;
      var start = 0;
      while (start < math.min(shorter, selectionHint) &&
          before.codeUnitAt(start) == after.codeUnitAt(start)) {
        start++;
      }
      var suffix = 0;
      while (suffix < shorter - start &&
          before.codeUnitAt(before.length - suffix - 1) ==
              after.codeUnitAt(after.length - suffix - 1)) {
        suffix++;
      }
      while (start < shorter - suffix &&
          before.codeUnitAt(start) == after.codeUnitAt(start)) {
        start++;
      }
      final nextFormats = Uint8List(after.length);
      nextFormats.setRange(0, start, _formats);
      final styleIndex = start > 0 && before.codeUnitAt(start - 1) != 10
          ? start - 1
          : start;
      final style = styleIndex < _formats.length ? _formats[styleIndex] : 0;
      nextFormats.fillRange(start, after.length - suffix, style);
      nextFormats.setRange(
        after.length - suffix,
        after.length,
        _formats,
        before.length - suffix,
      );
      _formats = nextFormats;
    }
    super.value = next;
  }

  int _lineStart(int offset) =>
      offset == 0 ? 0 : text.lastIndexOf('\n', offset - 1) + 1;

  int _lineEnd(int offset) {
    final end = text.indexOf('\n', offset);
    return end < 0 ? text.length : end;
  }

  TextRange get _selectedText {
    final start = selection.isValid ? selection.start : 0;
    return selection.isCollapsed
        ? TextRange(start: _lineStart(start), end: _lineEnd(start))
        : TextRange(start: start, end: selection.end);
  }

  bool hasMark(TextMark mark) {
    final range = _selectedText;
    return !range.isCollapsed &&
        _formats
            .getRange(range.start, range.end)
            .every((style) => style & mark.bit != 0);
  }

  void toggleMark(TextMark mark) {
    final range = _selectedText;
    final remove = hasMark(mark);
    for (var i = range.start; i < range.end; i++) {
      _formats[i] = remove ? _formats[i] & ~mark.bit : _formats[i] | mark.bit;
    }
    notifyListeners();
  }

  TextAlign get currentAlignment {
    final start = _lineStart(selection.isValid ? selection.start : 0);
    return _textAlignment(start < _formats.length ? _formats[start] : 0);
  }

  void align(TextAlign align) {
    final range = _selectedText;
    final start = _lineStart(range.start);
    final end = _lineEnd(range.isCollapsed ? range.end : range.end - 1);
    final flag = switch (align) {
      TextAlign.center => _center,
      TextAlign.right => _rightAlign,
      _ => 0,
    };
    for (var i = start; i < end; i++) {
      _formats[i] = (_formats[i] & ~_alignment) | flag;
    }
    notifyListeners();
  }

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final composing = value.composing;
    final underline = withComposing && value.isComposingRangeValid;
    return TextSpan(
      style: style,
      children: [
        for (final run in _runs(
          text,
          0,
          text.length,
          (i) =>
              _formats[i] & _ink |
              (underline && i >= composing.start && i < composing.end ? 4 : 0),
        ))
          TextSpan(
            text: run.text,
            style: TextStyle(
              fontWeight: run.marks & _bold != 0 ? FontWeight.bold : null,
              fontStyle: run.marks & _italic != 0 ? FontStyle.italic : null,
              decoration: run.marks & 4 != 0 ? TextDecoration.underline : null,
            ),
          ),
      ],
    );
  }
}

TextAlign _textAlignment(int style) => switch (style & _alignment) {
  _center => TextAlign.center,
  _rightAlign => TextAlign.right,
  _ => TextAlign.left,
};

List<TextRun> _runs(String text, int start, int end, int Function(int) markAt) {
  final result = <TextRun>[];
  while (start < end) {
    final marks = markAt(start);
    var next = start + 1;
    while (next < end && markAt(next) == marks) {
      next++;
    }
    result.add((text: text.substring(start, next), marks: marks));
    start = next;
  }
  return result;
}

final _contentsTitle = RegExp(r'^m[ụu]c\s+l[ụu]c$', caseSensitive: false);
final _entry = RegExp(
  r'^(?:câu|cau|chương|chưong|phần|mục)\s+\d',
  caseSensitive: false,
);
final _leader = RegExp(r'^(.*?)\s*(?:\t+|[.…·]{2,}|…+)\s*([0-9]+)\s*$');
final _digits = RegExp(r'^\d{1,4}$');
final _section = RegExp(
  r'^(?:chương|phần|mục)\s+(?:[ivxlcdm]{1,8}|\d{1,3})\s*[.:]?$',
  caseSensitive: false,
);
final _article = RegExp(r'^điều\s+\d+[a-z]?\.(?:\s|$)', caseSensitive: false);

TextDraft draftFromOcr(List<OcrLine> lines) {
  if (lines.isEmpty) {
    return const TextDraft(text: '', layout: TextPageLayout.body);
  }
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
    return _bodyDraft(lines);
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
  return _formattedDraft([
    for (final result in results)
      (
        text: result.text,
        style: _contentsTitle.hasMatch(result.text.trim())
            ? _heading | _bold | _center
            : 0,
      ),
  ], TextPageLayout.contents);
}

TextDraft _bodyDraft(List<OcrLine> lines) {
  final wide = lines.where((line) => line.bounds.width >= .32).toList();
  final leftEdges = wide.map((line) => line.bounds.left).toList()..sort();
  final rightEdges = wide.map((line) => line.bounds.right).toList()..sort();
  final left = wide.isEmpty ? .10 : leftEdges[(wide.length - 1) ~/ 4];
  final right = wide.isEmpty ? .90 : rightEdges[(wide.length - 1) * 3 ~/ 4];
  final center = (left + right) / 2;
  final width = right - left;
  return _formattedDraft(
    lines.map((line) {
      final box = line.bounds;
      final text = line.text.trim();
      final centered =
          box.width < width * .87 &&
          (box.center.dx - center).abs() <= .035 &&
          box.left > left + .035;
      final rightAligned =
          !centered &&
          box.width < width * .67 &&
          box.center.dx > center + .10 &&
          (box.right - right).abs() <= .085;
      final alignment = centered
          ? _center
          : rightAligned
          ? _rightAlign
          : 0;
      final upper =
          text.length <= 82 &&
          text == text.toUpperCase() &&
          text != text.toLowerCase();
      final heading = _section.hasMatch(text) || (centered && upper);
      final bold = heading || (text.length <= 100 && _article.hasMatch(text));
      return (
        text: text,
        style: alignment | (heading ? _heading : 0) | (bold ? _bold : 0),
      );
    }),
    TextPageLayout.body,
  );
}

TextDraft _formattedDraft(
  Iterable<({String text, int style})> lines,
  TextPageLayout layout,
) {
  final rows = lines.toList();
  return TextDraft(
    text: rows.map((row) => row.text).join('\n'),
    layout: layout,
    formats: [
      for (final (i, row) in rows.indexed) ...[
        if (i > 0) 0,
        ...List.filled(row.text.length, row.style),
      ],
    ],
  );
}

List<TextRow> textRows(TextDraft draft) {
  var offset = 0;
  final rows = <TextRow>[];
  for (final input in draft.text.split('\n')) {
    var text = input.trim();
    final start = offset + input.length - input.trimLeft().length;
    offset += input.length + 1;
    final style = text.isEmpty
        ? 0
        : draft.formats.isEmpty
        ? (_contentsTitle.hasMatch(text) ? _heading | _bold | _center : 0)
        : draft.formats[start];
    final title = style & _heading != 0;
    String? number;
    if (draft.layout == TextPageLayout.contents && !title) {
      final match = _leader.firstMatch(text);
      if (match != null &&
          match[1]!.trim().isNotEmpty &&
          _digits.hasMatch(match[2]!)) {
        text = match[1]!.trimRight();
        number = match[2];
      }
    }
    rows.add((
      text: text,
      title: title,
      pageNumber: number,
      alignment: number == null ? _textAlignment(style) : TextAlign.left,
      runs: _runs(
        draft.text,
        start,
        start + text.length,
        (i) => (draft.formats.isEmpty ? style : draft.formats[i]) & _ink,
      ),
    ));
  }
  final first = rows.indexWhere((row) => row.text.isNotEmpty);
  return first < 0
      ? []
      : rows.sublist(
          first,
          rows.lastIndexWhere((row) => row.text.isNotEmpty) + 1,
        );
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
  PdfFontFaces? imported,
}) async {
  final path = 'assets/fonts/liberation/${family.asset}';
  final document = pw.Document(creator: 'ScanPDF');
  final faces = [
    imported?.regular ?? await rootBundle.load('$path-Regular.ttf'),
    imported?.bold ?? await rootBundle.load('$path-Bold.ttf'),
    imported?.italic ?? await rootBundle.load('$path-Italic.ttf'),
    imported?.boldItalic ?? await rootBundle.load('$path-BoldItalic.ttf'),
  ].map((bytes) => PdfTtfFont(document.document, bytes)).toList();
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
        build: (_) =>
            textRows(draft).expand((row) => _pdfRows(row, faces)).toList(),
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

Iterable<pw.Widget> _pdfRows(TextRow row, List<PdfFont> faces) sync* {
  if (row.text.isEmpty) {
    yield pw.SizedBox(height: 8);
    return;
  }
  final size = row.title ? _titleSize : _textSize;
  final number = row.pageNumber == null ? '' : ' ${row.pageNumber}';
  final numberFace = faces[row.runs.last.marks];
  final numberWidth = numberFace.stringMetrics(number).advanceWidth * size;
  final wraps = _wrapPdfLine(
    row.runs,
    faces,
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
        final widths = [
          for (final run in line)
            faces[run.marks].stringMetrics(run.text).advanceWidth * size,
        ];
        final advance = widths.fold(0.0, (total, width) => total + width);
        var x = switch (row.alignment) {
          TextAlign.center => (bounds.x - advance) / 2,
          TextAlign.right => bounds.x - advance,
          _ => 0.0,
        };
        final baseline = height - size;
        canvas.setFillColor(PdfColors.black);
        // Keep literal whitespace across font runs so selection and search retain it.
        for (final (i, run) in line.indexed) {
          canvas.drawString(faces[run.marks], size, run.text, x, baseline);
          x += widths[i];
        }
        if (last && number.isNotEmpty) {
          final numberX = bounds.x - numberWidth;
          canvas.drawString(numberFace, size, number, numberX, baseline);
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

Iterable<List<TextRun>> _wrapPdfLine(
  List<TextRun> runs,
  List<PdfFont> faces,
  double size,
  double maxWidth,
) sync* {
  final letters = <({int code, int marks})>[];
  for (final run in runs) {
    for (final code in run.text.replaceAll(RegExp(r'\s+'), ' ').runes) {
      if (code != 32 || letters.isEmpty || letters.last.code != 32) {
        letters.add((code: code, marks: run.marks));
      }
    }
  }
  var start = 0;
  while (start < letters.length) {
    var end = start;
    var space = start;
    var width = 0.0;
    while (end < letters.length) {
      final letter = letters[end];
      width +=
          faces[letter.marks].glyphMetrics(letter.code).advanceWidth * size;
      if (width > maxWidth && end > start) break;
      if (letter.code == 32) space = end;
      end++;
    }
    if (end < letters.length && space > start) end = space;
    final line = <TextRun>[];
    var runStart = start;
    while (runStart < end) {
      final marks = letters[runStart].marks;
      var next = runStart + 1;
      while (next < end && letters[next].marks == marks) {
        next++;
      }
      line.add((
        text: String.fromCharCodes(
          letters.getRange(runStart, next).map((letter) => letter.code),
        ),
        marks: marks,
      ));
      runStart = next;
    }
    yield line;
    start = end;
    while (start < letters.length && letters[start].code == 32) {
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
    for (final (rowIndex, row) in textRows(draft).indexed) {
      body.write('<w:p><w:pPr>');
      if (index > 0 && rowIndex == 0) body.write('<w:pageBreakBefore/>');
      if (row.pageNumber != null) {
        body.write(
          '<w:tabs><w:tab w:val="right" w:leader="dot" w:pos="$rightTab"/></w:tabs>',
        );
      }
      body.write(
        '<w:spacing w:after="${row.title ? 160 : 80}" w:line="276" w:lineRule="auto"/>',
      );
      body.write('<w:jc w:val="${row.alignment.name}"/></w:pPr>');
      for (final (i, run) in row.runs.indexed) {
        body.write(
          '<w:r><w:rPr><w:rFonts w:ascii="${family.name}" w:hAnsi="${family.name}" '
          'w:eastAsia="${family.name}" w:cs="${family.name}"/>',
        );
        if (run.marks & _bold != 0) body.write('<w:b/>');
        if (run.marks & _italic != 0) body.write('<w:i/>');
        body.write(
          '<w:sz w:val="${((row.title ? _titleSize : _textSize) * 2).round()}"/>'
          '<w:lang w:val="vi-VN"/></w:rPr><w:t xml:space="preserve">${_xmlText(run.text)}</w:t>',
        );
        if (i == row.runs.length - 1 && row.pageNumber != null) {
          body.write('<w:tab/><w:t>${row.pageNumber}</w:t>');
        }
        body.write('</w:r>');
      }
      body.write('</w:p>');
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
