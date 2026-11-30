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
      (
        text:
            'MỤC LỤC\nCâu 1. Bản chất & trí nhớ <mẫu> ... 8\n${List.filled(76, 'Nội dung tiếng Việt có dấu.').join('\n')}',
        layout: TextPageLayout.contents,
      ),
      (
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
      expect(contents, contains('<w:br w:type="page"/>'));
      final pdf = await createTextPdf(drafts, family: family);
      expect(ascii.decode(pdf.take(5).toList()), '%PDF-');
      expect(latin1.decode(pdf), contains(family.asset));
    }
  });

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
