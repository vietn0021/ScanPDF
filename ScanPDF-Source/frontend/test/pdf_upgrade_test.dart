import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:scanpdf/incoming_share.dart';
import 'package:scanpdf/pdf_canvas.dart';
import 'package:scanpdf/pdf_export.dart';
import 'package:scanpdf/pdf_tools.dart';
import 'package:scanpdf/scan_data.dart';
import 'package:shared_preferences/shared_preferences.dart';

Uint8List image(int width, int height, int r, int g, int b) => img.encodeJpg(
  img.Image(width: width, height: height)..clear(img.ColorRgb8(r, g, b)),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('draft updates preserve edits and keep owners separate', () async {
    SharedPreferences.setMockInitialValues({});
    final store = ScanStore(
      await SharedPreferences.getInstance(),
      inMemory: true,
    );
    final first = ScanPage(image(100, 120, 240, 80, 80));
    final second = ScanPage(image(100, 120, 50, 130, 40));
    await Future.wait([
      store.drafts.write('account-a', [first, second], card: true),
      store.drafts.write('account-a', [
        second.copyWith(tone: Tone.gray, turns: 1),
        first,
      ], card: true),
      store.drafts.write('account-b', [first]),
    ]);

    final draft = await store.drafts.read('account-a');
    expect(draft.card, isTrue);
    expect(draft.pages.first.bytes, second.bytes);
    expect(draft.pages.first.turns, 1);
    expect(draft.pages.first.tone, Tone.gray);
    await store.drafts.write('account-a', []);
    expect(await store.drafts.exists('account-a'), isFalse);
    expect(
      (await store.drafts.read('account-b')).pages.single.bytes,
      first.bytes,
    );
  });

  test(
    'document detection works on a downsampled camera luminance frame',
    () async {
      const width = 120, height = 160;
      final samples = Uint8List(width * height)
        ..fillRange(0, width * height, 55);
      for (var y = 24; y < 136; y++) {
        samples.fillRange(y * width + 22, y * width + 98, 230);
      }
      final corners = await detectPaperFrame(samples, width, height);
      expect(corners, isNotNull);
      expect(corners!.first.dx, closeTo(.20, .02));
      expect(corners.first.dy, closeTo(.16, .02));
    },
  );

  testWidgets(
    'shared photo is previewed without saving or replacing the draft',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = ScanStore(
        await SharedPreferences.getInstance(),
        inMemory: true,
      );
      final draft = ScanPage(image(96, 110, 20, 90, 120));
      await store.drafts.write('owner', [draft]);
      final directory = Directory.systemTemp.createTempSync(
        'scanpdf-share-test-',
      );
      final file = File('${directory.path}/photo.jpg')
        ..writeAsBytesSync(image(100, 140, 200, 20, 90));
      addTearDown(() {
        if (file.existsSync()) file.deleteSync();
        directory.deleteSync();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => reviewIncoming(context, store, 'owner', {
                  'files': [
                    {'path': file.path, 'name': 'photo.jpg', 'pdf': false},
                  ],
                }),
                child: const Text('Nhận ảnh'),
              ),
            ),
          ),
        ),
      );

      final preview = find.text('1 trang • Xem trước khi lưu');
      await tester.runAsync(() async {
        await tester.tap(find.text('Nhận ảnh'));
        for (var i = 0; i < 40 && preview.evaluate().isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
          await tester.pump();
        }
      });
      expect(preview, findsOneWidget);
      expect(store.list('owner'), isEmpty);
      expect(
        (await store.drafts.read('owner')).pages.single.bytes,
        draft.bytes,
      );

      await tester.runAsync(() async {
        await tester.pageBack();
        for (var i = 0; i < 40 && file.existsSync(); i++) {
          await tester.pump(const Duration(milliseconds: 100));
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
      expect(file.existsSync(), isFalse);
      expect(
        (await store.drafts.read('owner')).pages.single.bytes,
        draft.bytes,
      );
    },
  );

  test('page range accepts ordered spans and rejects invalid input', () {
    expect(readPageRange('4, 1-3, 2', 5), [3, 0, 1, 2]);
    expect(readPageRange('', 3), [0, 1, 2]);
    expect(() => readPageRange('1-9999999', 10), throwsFormatException);
    expect(() => readPageRange('2-1', 10), throwsFormatException);
    expect(() => readPageRange('2,', 10), throwsFormatException);
  });

  test('OCR reads the full scan before PDF compression', () async {
    var calls = 0;
    final recognized = <int, List<OcrLine>>{};
    final result = await preparePdf(
      pages: [ScanPage(image(1050, 1900, 255, 255, 255))],
      paper: PdfPaper.a4,
      marks: const PageMarks(),
      recognized: recognized,
      high: false,
      compress: true,
      fullBleed: false,
      runOcr: true,
      recognize: (bytes) async {
        expect(img.JpegDecoder().startDecode(bytes)?.height, 1900);
        calls++;
        return [
          (text: 'Tiếng Việt', bounds: const Rect.fromLTRB(.1, .2, .8, .3)),
        ];
      },
      start: 0,
      end: 1,
      limitMiB: 2,
      cancelled: (_) => false,
    );

    expect(calls, 1);
    expect(recognized[0]?.single.text, 'Tiếng Việt');
    expect(result?.searchable, isTrue);
    expect(img.JpegDecoder().startDecode(result!.images.single)?.height, 1650);
  });

  test(
    'export embeds watermark and only includes signature on its page',
    () async {
      final src = ScanPage(image(240, 340, 255, 255, 255));
      const signature = HandSignature(
        [
          [Offset(0, .7), Offset(.4, .08), Offset(.7, .93), Offset(1, .22)],
        ],
        2.2,
        Offset(.75, .80),
        .33,
      );
      final result = await preparePdf(
        pages: [src, src],
        paper: PdfPaper.a4,
        marks: const PageMarks(
          watermark: Watermark('BẢN SAO', .34, null),
          signatures: {1: signature},
        ),
        recognized: {},
        high: false,
        compress: true,
        fullBleed: false,
        runOcr: false,
        start: 0,
        end: 2,
        limitMiB: 2,
        cancelled: (_) => false,
      );
      expect(result, isNotNull);
      expect(result!.pdf.length, lessThanOrEqualTo(2 * 1024 * 1024));
      final first = img.decodeJpg(result.images[0])!;
      final second = img.decodeJpg(result.images[1])!;
      Iterable<img.Pixel> pixels(img.Image image, double minY, double maxY) =>
          image.where(
            (p) => p.y > image.height * minY && p.y < image.height * maxY,
          );
      expect(pixels(first, .35, .65).any((p) => p.luminance < 245), isTrue);
      expect(pixels(first, .72, .87).any((p) => p.luminance < 130), isFalse);
      expect(pixels(second, .72, .87).any((p) => p.luminance < 130), isTrue);
    },
  );

  test('ID template orders the faces in two centered slots on A4', () async {
    final front = ScanPage(image(320, 202, 224, 70, 50));
    final back = ScanPage(image(320, 202, 45, 150, 64));
    final result = await makeCardSheet(front, back);
    final jpeg = img.decodeJpg(result.bytes)!;
    expect(jpeg.width / jpeg.height, closeTo(210 / 297, .001));
    final x = jpeg.width ~/ 2;
    final top = jpeg.getPixel(x, (jpeg.height * (0.5 - 36 / 297)).round());
    final bottom = jpeg.getPixel(x, (jpeg.height * (0.5 + 36 / 297)).round());
    expect(top.r, greaterThan(top.g));
    expect(bottom.g, greaterThan(bottom.r));
    expect(jpeg.getPixel(x, jpeg.height ~/ 2).r, greaterThan(245));
  });
}
