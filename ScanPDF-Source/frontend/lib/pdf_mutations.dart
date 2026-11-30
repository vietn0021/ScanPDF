import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ffi/ffi.dart';
import 'package:image/image.dart' as img;
import 'package:pdfium_dart/pdfium_dart.dart';
import 'package:pdfrx_engine/pdfrx_engine.dart';

import 'pdf_canvas.dart';

PDFium? _bindings;
PDFium _pdfium(String? modulePath) => _bindings ??= PDFium(
  DynamicLibrary.open(
    modulePath ?? (Platform.isWindows ? 'pdfium.dll' : 'libpdfium.so'),
  ),
);

void _check(int result) {
  if (result == 0) throw const FormatException('Không thể ghi nội dung PDF.');
}

void _checkDigitalSignature(PDFium pdfium, FPDF_DOCUMENT document) {
  if (pdfium.FPDF_GetSignatureCount(document) > 0) {
    throw const FormatException('Tệp có chữ ký số và cần được giữ nguyên.');
  }
}

Future<Uint8List> applyPdfMarks(PdfDocument document, PageMarks marks) async {
  // PDFium can call Dart font and file callbacks registered in its worker.
  final address = await document.useNativeDocumentHandle((value) => value);
  final worker = PdfrxEntryFunctions.instance;
  final modulePath = Pdfrx.pdfiumModulePath;
  await worker.compute(_validateDocument, (address, modulePath));
  for (final (index, page) in document.pages.indexed) {
    final watermark = marks.watermarkFor(index);
    final signature = marks.signatures[index];
    if (watermark == null && signature == null) continue;

    final scale = 1440 / math.max(page.width, page.height);
    if (!scale.isFinite || scale <= 0 || page.width <= 0 || page.height <= 0) {
      throw const FormatException('Kích thước trang PDF không hợp lệ.');
    }
    final width = math.max(1, (page.width * scale).round());
    final height = math.max(1, (page.height * scale).round());
    final recorder = ui.PictureRecorder();
    drawPageMarks(
      ui.Canvas(recorder),
      ui.Size(width.toDouble(), height.toDouble()),
      watermark,
      signature,
    );
    final picture = recorder.endRecording();
    try {
      final bitmap = await picture.toImage(width, height);
      try {
        final data = await bitmap.toByteData(
          format: ui.ImageByteFormat.rawStraightRgba,
        );
        if (data == null) {
          throw const FormatException('Không thể tạo lớp ký và watermark.');
        }
        await worker.compute(_insertMarks, (
          address,
          modulePath,
          index,
          width,
          height,
          data,
        ));
      } finally {
        bitmap.dispose();
      }
    } finally {
      picture.dispose();
    }
  }
  return document.encodePdf();
}

void _validateDocument((int, String?) request) {
  final (address, modulePath) = request;
  _checkDigitalSignature(
    _pdfium(modulePath),
    FPDF_DOCUMENT.fromAddress(address),
  );
}

void _insertMarks((int, String?, int, int, int, ByteData) request) {
  final (address, modulePath, index, width, height, data) = request;
  final pdfium = _pdfium(modulePath);
  final document = FPDF_DOCUMENT.fromAddress(address);
  final page = pdfium.FPDF_LoadPage(document, index);
  _check(page.address);
  try {
    using((arena) {
      final px = arena<Double>();
      final py = arena<Double>();
      ui.Offset point(int x, int y) {
        _check(
          pdfium.FPDF_DeviceToPage(page, 0, 0, width, height, 0, x, y, px, py),
        );
        return ui.Offset(px.value, py.value);
      }

      // Map the visible crop box into PDF coordinates, including page rotation.
      final origin = point(0, height);
      final right = point(width, height) - origin;
      final up = point(0, 0) - origin;
      final size = width * height * 4;
      final buffer = arena<Uint8>(size);
      final nativePixels = buffer.asTypedList(size);
      for (var i = 0; i < size; i += 4) {
        nativePixels[i] = data.getUint8(i + 2);
        nativePixels[i + 1] = data.getUint8(i + 1);
        nativePixels[i + 2] = data.getUint8(i);
        nativePixels[i + 3] = data.getUint8(i + 3);
      }
      final bitmap = pdfium.FPDFBitmap_CreateEx(
        width,
        height,
        FPDFBitmap_BGRA,
        buffer.cast(),
        width * 4,
      );
      _check(bitmap.address);
      try {
        final object = pdfium.FPDFPageObj_NewImageObj(document);
        _check(object.address);
        var inserted = false;
        try {
          _check(pdfium.FPDFImageObj_SetBitmap(nullptr, 0, object, bitmap));
          _check(
            pdfium.FPDFImageObj_SetMatrix(
              object,
              right.dx,
              right.dy,
              up.dx,
              up.dy,
              origin.dx,
              origin.dy,
            ),
          );
          pdfium.FPDFPage_InsertObject(page, object);
          inserted = true;
          _check(pdfium.FPDFPage_GenerateContent(page));
        } finally {
          if (!inserted) pdfium.FPDFPageObj_Destroy(object);
        }
      } finally {
        pdfium.FPDFBitmap_Destroy(bitmap);
      }
    });
  } finally {
    pdfium.FPDF_ClosePage(page);
  }
}

Future<Uint8List> compressPdf(PdfDocument document) async {
  final address = await document.useNativeDocumentHandle((value) => value);
  await PdfrxEntryFunctions.instance.compute(_compressImages, (
    address,
    document.pages.length,
    Pdfrx.pdfiumModulePath,
  ));
  return document.encodePdf();
}

void _compressImages((int, int, String?) request) {
  final (address, pageCount, modulePath) = request;
  final pdfium = _pdfium(modulePath);
  final document = FPDF_DOCUMENT.fromAddress(address);
  _checkDigitalSignature(pdfium, document);
  for (var index = 0; index < pageCount; index++) {
    final page = pdfium.FPDF_LoadPage(document, index);
    _check(page.address);
    try {
      var changed = false;
      final count = pdfium.FPDFPage_CountObjects(page);
      for (var i = 0; i < count; i++) {
        final object = pdfium.FPDFPage_GetObject(page, i);
        if (pdfium.FPDFPageObj_GetType(object) == FPDF_PAGEOBJ_IMAGE) {
          changed = _compressJpeg(pdfium, page, object) || changed;
        }
      }
      if (changed) _check(pdfium.FPDFPage_GenerateContent(page));
    } finally {
      pdfium.FPDF_ClosePage(page);
    }
  }
}

bool _compressJpeg(
  PDFium pdfium,
  FPDF_PAGE page,
  FPDF_PAGEOBJECT image,
) => using((arena) {
  final filter = arena<Uint8>(12);
  // Restrict lossy compression to plain JPEG images. Leave other streams intact.
  if (pdfium.FPDFPageObj_HasTransparency(image) != 0 ||
      pdfium.FPDFImageObj_GetImageFilterCount(image) != 1 ||
      pdfium.FPDFImageObj_GetImageFilter(image, 0, filter.cast(), 12) != 10 ||
      filter.cast<Utf8>().toDartString() != 'DCTDecode') {
    return false;
  }
  final metadata = arena<FPDF_IMAGEOBJ_METADATA>();
  if (pdfium.FPDFImageObj_GetImageMetadata(image, page, metadata) == 0 ||
      metadata.ref.colorspace != FPDF_COLORSPACE_DEVICERGB ||
      metadata.ref.bits_per_pixel != 24 ||
      metadata.ref.width * metadata.ref.height > 12000000) {
    return false;
  }
  final length = pdfium.FPDFImageObj_GetImageDataRaw(image, nullptr, 0);
  if (length < 100 * 1024 || length > 10 * 1024 * 1024) return false;
  final buffer = arena<Uint8>(length);
  if (pdfium.FPDFImageObj_GetImageDataRaw(image, buffer.cast(), length) !=
      length) {
    return false;
  }
  final img.Image? decoded;
  try {
    decoded = img.decodeJpg(buffer.asTypedList(length));
  } on img.ImageException {
    return false;
  }
  if (decoded == null) return false;
  // Keep the PDF image's pixel orientation when scaling an EXIF-tagged JPEG.
  decoded.exif.imageIfd.orientation = null;
  const maxSide = 1800;
  final resized = math.max(decoded.width, decoded.height) <= maxSide
      ? decoded
      : img.copyResize(
          decoded,
          width: decoded.width >= decoded.height ? maxSide : null,
          height: decoded.height > decoded.width ? maxSide : null,
          interpolation: img.Interpolation.average,
        );
  final jpeg = img.encodeJpg(resized, quality: 75);
  if (jpeg.length >= length) return false;
  final read =
      NativeCallable<
        Int Function(
          Pointer<Void>,
          UnsignedLong,
          Pointer<UnsignedChar>,
          UnsignedLong,
        )
      >.isolateLocal((
        Pointer<Void> _,
        int position,
        Pointer<UnsignedChar> output,
        int size,
      ) {
        output
            .cast<Uint8>()
            .asTypedList(size)
            .setRange(0, size, jpeg, position);
        return 1;
      }, exceptionalReturn: 0);
  try {
    final file = arena<FPDF_FILEACCESS>();
    file.ref
      ..m_FileLen = jpeg.length
      ..m_GetBlock = read.nativeFunction
      ..m_Param = nullptr;
    final pages = arena<FPDF_PAGE>()..value = page;
    _check(pdfium.FPDFImageObj_LoadJpegFileInline(pages, 1, image, file));
    return true;
  } finally {
    read.close();
  }
});
