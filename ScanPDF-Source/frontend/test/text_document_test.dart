import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scanpdf/scan_data.dart';
import 'package:scanpdf/text_document.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('pairs separated page numbers without dropping uncertain OCR text', () {
    OcrLine line(String text, double x, double y, double width) =>
        (text: text, bounds: Rect.fromLTWH(x, y, width, .03));
    final draft = draftFromOcr([
      line('MỤC LỤC', .42, .1, .2),
      line('8', .92, .201, .02),
      line('Câu 1. Bản chất tâm lí người', .06, .212, .48),
      line('5T', .93, .3, .04),
      line('Câu 2. Các quy luật của trí nhớ', .06, .31, .5),
      line('Ghi chú', .1, .46, .14),
    ]);
    expect(draft.layout, TextPageLayout.contents);
    expect(textRows(draft).first.title, true);
    expect(textRows(draft)[1].pageNumber, '8');
    expect(textRows(draft)[2].text, contains('5T'));
    expect(textRows(draft).last.text, 'Ghi chú');
  });

  test('generates editable A4 Word and paginated text PDF', () async {
    final drafts = [
      TextDraft(
        text:
            'MỤC LỤC\nCâu 1. Bản chất & trí nhớ <mẫu> ... 8\n${List.filled(76, 'Nội dung tiếng Việt có dấu.').join('\n')}',
        layout: TextPageLayout.contents,
      ),
      TextDraft(
        text: 'Trang thứ hai\nCâu 2. Các quy luật của trí nhớ.',
        layout: TextPageLayout.body,
      ),
    ];
    for (final family in TextDocumentFont.values) {
      final word = ZipDecoder().decodeBytes(
        createTextWord(drafts, family: family),
      );
      final contents = utf8.decode(word.findFile('word/document.xml')!.content);
      expect(
        contents,
        contains('w:ascii="${family.name}" w:hAnsi="${family.name}"'),
      );
      expect(contents, contains('<w:pgSz w:w="11906" w:h="16838"/>'));
      expect(contents, contains('w:val="right" w:leader="dot"'));
      expect(contents, contains('Bản chất &amp; trí nhớ &lt;mẫu&gt;'));
      expect(contents, contains('<w:tab/><w:t>8</w:t>'));
      expect(contents, contains('<w:p><w:pPr><w:pageBreakBefore/><w:spacing'));
      final pdf = await createTextPdf(drafts, family: family);
      expect(ascii.decode(pdf.take(5).toList()), '%PDF-');
      expect(latin1.decode(pdf), contains(family.asset));
    }
  });

  test(
    'restores heading alignment and exports edited Vietnamese style runs',
    () async {
      OcrLine line(String text, double x, double y, double width) =>
          (text: text, bounds: Rect.fromLTWH(x, y, width, .02));
      final draft = draftFromOcr([
        line('Hà Nội, ngày 18 tháng 5', .59, .12, .32),
        line('THÔNG TƯ', .40, .16, .20),
        line('Nội dung tiếng Việt có dấu.', .10, .30, .81),
      ]);
      final original = textRows(draft);
      expect(original[0].alignment, TextAlign.right);
      expect(original[1].alignment, TextAlign.center);
      expect(original[1].title, isTrue);
      final controller = TextDocumentController(draft);
      addTearDown(controller.dispose);
      final offset = controller.text.indexOf('tiếng Việt');
      controller.selection = TextSelection(
        baseOffset: offset,
        extentOffset: offset + 10,
      );
      controller.toggleMark(TextMark.bold);
      controller.toggleMark(TextMark.italic);
      controller.selection = const TextSelection.collapsed(offset: 0);
      controller.value = TextEditingValue(
        text: 'Tại ${controller.text}',
        selection: const TextSelection.collapsed(offset: 4),
      );
      final edited = controller.draft(draft.layout);
      final rows = textRows(edited);
      expect(rows.first.alignment, TextAlign.right);
      expect(rows.last.runs.map((run) => run.text), [
        'Nội dung ',
        'tiếng Việt',
        ' có dấu.',
      ]);
      expect(rows.last.runs[1].marks, TextMark.bold.bit | TextMark.italic.bit);
      final document = ZipDecoder().decodeBytes(
        createTextWord([edited], family: TextDocumentFont.arial),
      );
      final contents = utf8.decode(
        document.findFile('word/document.xml')!.content,
      );
      expect(contents, contains('<w:jc w:val="right"/>'));
      expect(contents, contains('<w:jc w:val="center"/>'));
      expect(
        contents,
        matches(RegExp(r'<w:b/><w:i/>[^<]*(?:<[^>]+>)*?tiếng Việt')),
      );
      final pdf = await createTextPdf([edited], family: TextDocumentFont.arial);
      expect(latin1.decode(pdf), contains('LiberationSans-BoldItalic'));
    },
  );

  test('checks the TTF embedding flag before using the face', () async {
    final original = await rootBundle.load(
      'assets/fonts/liberation/LiberationSans-Regular.ttf',
    );
    expect(embeddableFontName(original), 'LiberationSans');
    final bytes = ByteData.sublistView(
      Uint8List.fromList(original.buffer.asUint8List()),
    );
    for (var i = 0; i < bytes.getUint16(4); i++) {
      final record = 12 + i * 16;
      if (bytes.getUint32(record) == 0x4f532f32) {
        bytes.setUint16(bytes.getUint32(record + 8) + 8, 0x100);
      }
    }
    expect(() => embeddableFontName(bytes), throwsFormatException);
  });
}
