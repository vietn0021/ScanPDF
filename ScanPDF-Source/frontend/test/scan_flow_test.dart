import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel, rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:scanpdf/common.dart';
import 'package:scanpdf/account.dart';
import 'package:scanpdf/editor.dart';
import 'package:scanpdf/library.dart';
import 'package:scanpdf/main.dart';
import 'package:scanpdf/pdf_page_picker.dart';
import 'package:scanpdf/scan_data.dart';
import 'package:scanpdf/stitch_gallery.dart';
import 'package:shared_preferences/shared_preferences.dart';

Uint8List paper(int red, int green, int blue) {
  final canvas = img.Image(width: 48, height: 70);
  img.fill(canvas, color: img.ColorRgb8(red, green, blue));
  return img.encodeJpg(canvas);
}

Future<ScanStore> store() async {
  SharedPreferences.setMockInitialValues({});
  return ScanStore(await SharedPreferences.getInstance(), inMemory: true);
}

class _ThumbnailStore extends ScanStore {
  _ThumbnailStore(super.prefs) : super(inMemory: true);

  final reads = <String>[];
  final cover = paper(255, 255, 255);

  @override
  Future<Uint8List> page(String owner, SavedScan doc, int index) async {
    reads.add('$owner/${doc.id}/$index');
    return cover;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('shared filenames keep the title and fit Android filesystem limits', () {
    expect(sharedDocumentFilename('Biên bản lớp'), 'Biên bản lớp.pdf');
    expect(sharedDocumentFilename('../Tài liệu'), 'Tài liệu.pdf');
    final longFilename = sharedDocumentFilename('ệ' * 100);
    expect(longFilename, "${'ệ' * 83}.pdf");
    expect(utf8.encode(longFilename).length, lessThanOrEqualTo(255));
    expect(
      sharedDocumentFilename('Biên bản lớp', extension: 'docx'),
      'Biên bản lớp.docx',
    );
    expect(bareName('Biên bản lớp.DOCX', extension: 'docx'), 'Biên bản lớp');
  });

  test('keeps exported Word and text PDF in the correct library', () async {
    final data = await store();
    const owner = 'auth:test';
    final wordBytes = Uint8List.fromList([1, 2, 3]);
    final pdfBytes = Uint8List.fromList([4, 5, 6]);
    final word = await data.save(
      owner,
      'Văn bản',
      [],
      wordBytes,
      format: ScanFileFormat.word,
    );
    final pdf = await data.save(
      owner,
      'Văn bản',
      [paper(255, 255, 255)],
      pdfBytes,
      format: ScanFileFormat.textPdf,
      imported: true,
      searchable: true,
      pageCount: 3,
    );
    final legacy = await data.save(owner, 'Bản quét', [], pdfBytes);
    expect(data.list('other-account'), isEmpty);
    expect(await data.document(owner, word), wordBytes);
    expect(await data.pdf(owner, pdf), pdfBytes);
    expect(SavedScan.fromJson(pdf.toJson()).count, 3);
    expect(SavedScan.fromJson(pdf.toJson()).format, ScanFileFormat.textPdf);
    expect(SavedScan.fromJson(legacy.toJson()).format, ScanFileFormat.pdf);
    final renamed = await data.rename(owner, word, 'Ghi chú');
    expect(SavedScan.fromJson(renamed.toJson()).filename, 'Ghi chú.docx');
    await data.delete(owner, renamed);
    await expectLater(data.document(owner, renamed), throwsA(isA<Exception>()));
    expect(data.list(owner).map((doc) => doc.filename), [
      'Bản quét.pdf',
      'Văn bản.pdf',
    ]);
  });

  for (final grid in [false, true]) {
    testWidgets('${grid ? 'grid' : 'list'} reuses its thumbnail on rebuild', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final store = _ThumbnailStore(await SharedPreferences.getInstance());
      final doc = SavedScan(
        id: '1',
        name: 'Tài liệu',
        created: DateTime(2026),
        count: 1,
        size: 42,
      );

      Future<void> show(String owner, SavedScan doc) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                height: 218,
                width: 300,
                child: grid
                    ? GridDocCard(
                        store: store,
                        owner: owner,
                        doc: doc,
                        onAction: (_) {},
                      )
                    : DocCard(
                        store: store,
                        owner: owner,
                        doc: doc,
                        onAction: (_) {},
                      ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await show('a', doc);
      expect(find.byType(Image), findsOneWidget);
      await show('a', doc.rename('Tên mới'));
      expect(find.text('Tên mới.pdf'), findsOneWidget);
      expect(store.reads, ['a/1/0']);

      await show('b', doc);
      expect(store.reads, ['a/1/0', 'b/1/0']);
    });
  }

  testWidgets('startup shows the branded loader while ScanPDF opens', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(theme: scanTheme(), home: const StartupScreen()),
    );
    expect(find.byType(BrandMark), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('Đang mở ScanPDF…'), findsOneWidget);
    expect(find.text('Có phiên mẫu'), findsNothing);
  });

  test('all 19 original Stitch frames are bundled', () async {
    expect(StitchFrame.values, hasLength(19));
    for (final frame in StitchFrame.values) {
      expect(
        (await rootBundle.load(frame.asset)).lengthInBytes,
        greaterThan(100),
      );
    }
  });

  test(
    'Letter export and preview storage are isolated from the real library',
    () async {
      final data = await store();
      final normal = ScanStore(data.prefs);
      final images = [paper(240, 240, 240)];
      final bytes = await makePdf(images, paper: PdfPaper.letter);
      expect(
        latin1.decode(bytes),
        matches(RegExp(r'/MediaBox\s*\[\s*0\s+0\s+612\s+792\s*\]')),
      );
      await data.save(
        'sample',
        'Preview',
        images,
        bytes,
        paper: PdfPaper.letter,
      );
      await data.updateProfile('sample', 'Mẫu', null);
      expect(data.list('sample').single.paper, PdfPaper.letter);
      expect(normal.list('sample'), isEmpty);
      expect(normal.name('sample'), 'sample');
    },
  );

  testWidgets('profile and scan defaults are stored for the current account', (
    tester,
  ) async {
    const appChannel = MethodChannel('vn.scanpdf/app');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(appChannel, (call) async {
      expect(call.method, 'version');
      return '9.8.7';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(appChannel, null));

    await tester.view.resetForPhone();
    final data = await store();
    await data.signIn(demoOwner);
    await tester.pumpWidget(ScanPdfApp(store: data));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tài khoản'));
    await tester.pumpAndSettle();
    final edit = find.text('Chỉnh sửa hồ sơ');
    await tester.scrollUntilVisible(edit, 160);
    await Scrollable.ensureVisible(tester.element(edit), alignment: .4);
    await tester.pumpAndSettle();
    await tester.tap(edit);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Họ và tên'),
      'Người dùng mẫu',
    );
    final company = find.widgetWithText(
      TextFormField,
      'Công ty (không bắt buộc)',
    );
    await tester.ensureVisible(company);
    await tester.enterText(company, 'ScanPDF Lab');
    await tester.tap(find.text('Lưu thay đổi'));
    await tester.pumpAndSettle();
    expect(data.name(demoOwner), 'Người dùng mẫu');
    expect(data.company(demoOwner), 'ScanPDF Lab');
    expect(data.company('other@example.com'), isEmpty);

    final quality = find.text('Chất lượng quét mặc định');
    await tester.scrollUntilVisible(quality, 160);
    await Scrollable.ensureVisible(tester.element(quality), alignment: .4);
    await tester.pumpAndSettle();
    await tester.tap(quality);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Chất lượng cao'));
    await tester.pump();
    await tester.tap(find.text('Lưu cài đặt'));
    await tester.pumpAndSettle();
    expect(data.highQuality(demoOwner), isTrue);
    expect(data.highQuality('other@example.com'), isFalse);
    final version = find.text('ScanPDF 9.8.7');
    await tester.scrollUntilVisible(version, 160);
    expect(version, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test(
    'PDF A4 is generated and library data is separated by account',
    () async {
      final data = await store();
      final pages = [
        paper(243, 80, 32),
        paper(32, 80, 243),
        paper(70, 243, 32),
      ];
      final bytes = await makePdf(pages);
      final structure = latin1.decode(bytes);
      expect(structure, startsWith('%PDF-'));
      expect(RegExp(r'/Type\s*/Page\b').allMatches(structure), hasLength(3));
      expect(structure, contains('/MediaBox'));
      final doc = await data.save('a@example.com', 'Ghi chú', pages, bytes);
      expect(data.list('a@example.com').single.filename, 'Ghi chú.pdf');
      expect(data.list('b@example.com'), isEmpty);
      await expectLater(data.pdf('b@example.com', doc), throwsException);
      expect(await data.page('a@example.com', doc, 1), pages[1]);
      final renamed = await data.rename('a@example.com', doc, 'Bài học');
      expect(data.list('a@example.com').single.filename, 'Bài học.pdf');
      expect(await data.pdf('a@example.com', renamed), bytes);
      await data.delete('a@example.com', renamed);
      expect(data.list('a@example.com'), isEmpty);
      await expectLater(data.pdf('a@example.com', renamed), throwsException);
    },
  );

  test(
    'perspective crop, rotation and grayscale change the exported image',
    () async {
      final page = ScanPage(
        paper(210, 70, 40),
        tone: Tone.gray,
        turns: 1,
        corners: const [
          Offset(.1, .12),
          Offset(.9, .08),
          Offset(.88, .9),
          Offset(.13, .86),
        ],
      );
      final result = img.decodeJpg(await renderPage(page))!;
      expect(result.width, greaterThan(result.height));
      expect(result.width, lessThan(70));
      final pixel = result.getPixel(result.width ~/ 2, result.height ~/ 2);
      expect(pixel.r, pixel.g);
      expect(pixel.g, pixel.b);
    },
  );

  test('scan theme keeps readable text and control outlines in both modes', () {
    double ratio(Color a, Color b) {
      final l1 = a.computeLuminance();
      final l2 = b.computeLuminance();
      return l1 > l2 ? (l1 + .05) / (l2 + .05) : (l2 + .05) / (l1 + .05);
    }

    for (final dark in [false, true]) {
      final theme = scanTheme(dark: dark);
      final colors = theme.colorScheme;
      expect(
        ratio(colors.onSurface, colors.surface),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        ratio(colors.onSurfaceVariant, colors.surface),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        ratio(colors.onPrimary, colors.primary),
        greaterThanOrEqualTo(4.5),
      );
      expect(ratio(colors.outline, colors.surface), greaterThanOrEqualTo(3));
      final button = theme.filledButtonTheme.style!;
      final fill = button.backgroundColor!.resolve({})!;
      final label = button.foregroundColor!.resolve({})!;
      final outline = button.side!.resolve({})!.color;
      expect(ratio(label, fill), greaterThanOrEqualTo(4.5));
      expect(ratio(outline, fill), greaterThanOrEqualTo(3));
    }
  });

  testWidgets(
    'dashboard navigation and storage sheet fit large text in both orientations',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(375, 720);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      final data = await store();
      await data.signIn(demoOwner);
      await tester.pumpWidget(ScanPdfApp(store: data));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Mở máy quét'), findsOneWidget);
      expect(tester.getCenter(find.byTooltip('Mở máy quét')).dx, 187.5);
      expect(tester.getSize(find.byTooltip('Mở máy quét')).width, 64);
      expect(tester.takeException(), isNull);

      tester.view.physicalSize = const Size(720, 375);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Tệp'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Vị trí lưu tệp'));
      await tester.tap(find.text('Vị trí lưu tệp'));
      await tester.pumpAndSettle();
      expect(find.text('Vị trí lưu tệp'), findsWidgets);
      expect(tester.takeException(), isNull);

      for (final size in [const Size(800, 1050), const Size(1050, 800)]) {
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        expect(find.text('Vị trí lưu tệp'), findsWidgets);
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets('scan button scales on press and respects reduced motion', (
    tester,
  ) async {
    await tester.view.resetForPhone();
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final data = await store();
    await data.signIn(demoOwner);
    await tester.pumpWidget(ScanPdfApp(store: data));
    await tester.pumpAndSettle();

    final button = find.byTooltip('Mở máy quét');
    final animation = find.descendant(
      of: button,
      matching: find.byType(TweenAnimationBuilder<double>),
    );
    final transform = find
        .descendant(of: animation, matching: find.byType(Transform))
        .first;
    double scale() => tester.widget<Transform>(transform).transform.entry(0, 0);
    expect(scale(), 1);

    final press = await tester.startGesture(tester.getCenter(button));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    expect(scale(), lessThan(1));
    await tester.pump(const Duration(milliseconds: 90));
    expect(scale(), closeTo(.95, .001));
    expect(tester.getSize(button), const Size.square(64));
    await press.cancel();
    await tester.pumpAndSettle();
    expect(scale(), 1);
    expect(tester.binding.transientCallbackCount, 0);

    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    await tester.pumpAndSettle();
    final reducedPress = await tester.startGesture(tester.getCenter(button));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    expect(scale(), 1);
    await reducedPress.cancel();
    await tester.pumpAndSettle();
  });

  testWidgets('dashboard navigates to exported files and the scanner', (
    tester,
  ) async {
    await tester.view.resetForPhone();
    final data = await store();
    await tester.pumpWidget(ScanPdfApp(store: data));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Dùng tài khoản mẫu'));
    await tester.tap(find.text('Dùng tài khoản mẫu'));
    await tester.pumpAndSettle();
    expect(find.text('Tệp gần đây'), findsOneWidget);
    expect(find.text('Ảnh sang PDF'), findsOneWidget);
    expect(find.text('Tài liệu mẫu'), findsOneWidget);
    expect(find.text('Quét CCCD'), findsOneWidget);
    final toolsTitle = find.text('Công cụ').first;
    final recentTitle = find.text('Tệp gần đây');
    expect(
      tester.getTopLeft(recentTitle).dy,
      greaterThan(tester.getTopLeft(toolsTitle).dy),
    );
    tester.view.physicalSize = const Size(1050, 800);
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(recentTitle).dx,
      greaterThan(tester.getTopLeft(toolsTitle).dx),
    );
    expect(tester.getTopLeft(recentTitle).dy, tester.getTopLeft(toolsTitle).dy);
    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tệp'));
    await tester.pumpAndSettle();
    expect(find.text('Tệp đã xuất'), findsOneWidget);
    expect(find.text('Vị trí lưu tệp'), findsOneWidget);
    await tester.tap(find.text('Vị trí lưu tệp'));
    await tester.pumpAndSettle();
    expect(
      find.text('Tài liệu của màn hình xem thử được lưu tạm trong RAM.'),
      findsOneWidget,
    );
    await tester.tapAt(const Offset(20, 100));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Mở máy quét'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Máy quét'), findsOneWidget);
    expect(find.byTooltip('Chọn từ thư viện'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'tools lists direct actions and selects several saved PDFs at once',
    (tester) async {
      await tester.view.resetForPhone();
      final data = await store();
      await data.signIn(demoOwner);
      for (final name in ['Tài liệu A', 'Tài liệu B']) {
        await data.save(demoOwner, name, [paper(255, 255, 255)], Uint8List(5));
      }
      await data.save(
        demoOwner,
        'Tệp Word',
        [],
        Uint8List(5),
        format: ScanFileFormat.word,
      );
      await data.save('other-account', 'Tệp riêng', [
        paper(255, 255, 255),
      ], Uint8List(5));
      await tester.pumpWidget(ScanPdfApp(store: data));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Tệp'));
      await tester.pumpAndSettle();
      expect(find.text('Tệp Word.docx'), findsOneWidget);
      await tester.tap(find.text('Công cụ').last);
      await tester.pumpAndSettle();

      expect(find.text('Ảnh sang PDF'), findsOneWidget);
      expect(find.text('Quét CCCD'), findsOneWidget);
      expect(find.text('CCCD từ ảnh'), findsOneWidget);
      expect(find.text('Nhập PDF'), findsOneWidget);
      expect(find.text('Ghép PDF'), findsOneWidget);
      expect(find.text('Trích trang PDF'), findsOneWidget);

      final extract = find.text('Trích trang PDF');
      await tester.ensureVisible(extract);
      await tester.pumpAndSettle();
      await tester.tap(extract);
      await tester.pumpAndSettle();
      expect(find.text('Tệp trên máy'), findsOneWidget);
      expect(find.text('PDF đã lưu'), findsOneWidget);
      expect(find.text('Thư viện ScanPDF'), findsNothing);
      expect(find.text('Tệp riêng.pdf'), findsNothing);
      expect(find.text('Tệp Word.docx'), findsNothing);
      await tester.tap(find.text('Tài liệu A.pdf'));
      await tester.pumpAndSettle();
      expect(find.text('Xem và chọn trang'), findsOneWidget);
      expect(find.text('Trang cần lấy'), findsOneWidget);
      await tester.tap(find.text('Trích và lưu PDF'));
      await tester.pumpAndSettle();
      expect(find.text('Nhập các trang bạn muốn trích.'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      final merge = find.text('Ghép PDF');
      await tester.ensureVisible(merge);
      await tester.pumpAndSettle();
      await tester.tap(merge);
      await tester.pumpAndSettle();
      expect(find.text('PDF đã lưu'), findsOneWidget);
      expect(find.text('Tài liệu A.pdf'), findsOneWidget);
      expect(find.text('Tài liệu B.pdf'), findsOneWidget);
      await tester.tap(find.text('Tài liệu A.pdf'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Tài liệu B.pdf'));
      await tester.pumpAndSettle();
      expect(find.text('Xem và chọn trang'), findsNWidgets(2));
      expect(find.text('Trang cần lấy'), findsNothing);
      final a = find.text('Tài liệu A.pdf');
      final b = find.text('Tài liệu B.pdf');
      expect(tester.getTopLeft(a).dy, lessThan(tester.getTopLeft(b).dy));
      final save = find.ancestor(
        of: find.text('Ghép và lưu PDF'),
        matching: find.byWidgetPredicate((widget) => widget is FilledButton),
      );
      expect(tester.widget<FilledButton>(save).onPressed, isNotNull);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('PDF preview labels each page and returns the checked pages', (
    tester,
  ) async {
    await tester.view.resetForPhone();
    final requested = <int>[];
    final image = paper(255, 255, 255);
    List<int>? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                selected = await screen<List<int>>(
                  context,
                  PdfPagePicker(
                    pageCount: 3,
                    initialPage: 1,
                    initialSelection: const [0],
                    loadPage: (page) async {
                      requested.add(page);
                      return image;
                    },
                  ),
                );
              },
              child: const Text('Mở PDF'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Mở PDF'));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Nội dung trang 2'), findsOneWidget);
    expect(find.textContaining('Trang 2 / 3'), findsOneWidget);
    await tester.tap(find.text('Lấy trang 2'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Trang sau'));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Nội dung trang 3'), findsOneWidget);
    expect(find.textContaining('Trang 3 / 3'), findsOneWidget);
    await tester.tap(find.text('Áp dụng 2 trang'));
    await tester.pumpAndSettle();
    expect(selected, [0, 1]);
    expect(requested, [1, 2]);
  });

  testWidgets(
    'page order is preserved through PDF export and return to library',
    (tester) async {
      await tester.view.resetForPhone();
      final data = await store();
      final pages = [
        ScanPage(paper(250, 50, 20)),
        ScanPage(paper(30, 50, 250)),
      ];
      await tester.pumpWidget(
        MaterialApp(
          theme: scanTheme(),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => screen<void>(
                  context,
                  PagesScreen(store: data, owner: 'demo', initial: pages),
                ),
                child: const Text('Mở bản quét'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Mở bản quét'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Tùy chọn trang 2'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Di chuyển về trước'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Xuất PDF (2 trang)'));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.text('Tạo PDF'));
        final until = DateTime.now().add(const Duration(seconds: 12));
        while (data.list('demo').isEmpty && DateTime.now().isBefore(until)) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      });

      await tester.pumpAndSettle();
      expect(find.text('Tài liệu đã sẵn sàng'), findsOneWidget);
      final saved = data.list('demo').single;
      final first = img
          .decodeJpg(await data.page('demo', saved, 0))!
          .getPixel(10, 10);
      expect(first.b, greaterThan(first.r));
      await tester.tap(find.text('Về thư viện'));
      // Export resumes outside the widget fake clock after its image isolates finish.
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 350));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
      }
      await tester.pumpAndSettle();
      expect(find.text('Mở bản quét'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}

extension on TestFlutterView {
  Future<void> resetForPhone() async {
    physicalSize = const Size(390, 844);
    devicePixelRatio = 1;
    addTearDown(resetPhysicalSize);
    addTearDown(resetDevicePixelRatio);
  }
}
