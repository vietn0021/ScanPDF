import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'common.dart';
import 'ocr.dart';
import 'online/api_client.dart';
import 'online/session_store.dart';
import 'pdf_tools.dart' show openPdf, pdfPageJpeg;
import 'scan_data.dart';
import 'text_document.dart';

class TextExportScreen extends StatefulWidget {
  const TextExportScreen({
    super.key,
    required this.pageCount,
    required this.loadPage,
    required this.session,
    required this.store,
    required this.owner,
  }) : assert(pageCount > 0);

  final int pageCount;
  final Future<Uint8List> Function(
    int index, {
    required int maxSide,
    required int quality,
  })
  loadPage;
  final OnlineSession session;
  final ScanStore store;
  final String owner;

  @override
  State<TextExportScreen> createState() => _TextExportScreenState();
}

class _TextExportScreenState extends State<TextExportScreen> {
  late final edits = List<TextDocumentController?>.filled(
    widget.pageCount,
    null,
  );
  late final layouts = List<TextPageLayout>.filled(
    widget.pageCount,
    TextPageLayout.body,
  );
  int selected = 0;
  int? reading;
  int retryIn = 0;
  bool saving = false,
      addingFont = false,
      stopRequested = false,
      changed = false;
  String? failure;
  TextDocumentFont family = TextDocumentFont.arial;
  final pdfFonts = <TextDocumentFont, PdfFontFaces>{};

  bool get busy => reading != null || saving || addingFont;
  int get recognized => edits.whereType<TextDocumentController>().length;

  @override
  void dispose() {
    for (final edit in edits) {
      edit?.dispose();
    }
    super.dispose();
  }

  Future<void> recognize() async {
    if (busy || recognized == edits.length) return;
    setState(() {
      reading = edits.indexOf(null);
      stopRequested = false;
      failure = null;
    });
    try {
      if (!await confirmOcrUpload(
            context,
            multiple: edits.length - recognized > 1,
          ) ||
          !mounted) {
        return;
      }
      for (var i = 0; i < edits.length; i++) {
        if (edits[i] != null) continue;
        setState(() => reading = i);
        final bytes = await widget.loadPage(
          i,
          maxSide: ocrImageMaxSide,
          quality: ocrJpegQuality,
        );
        if (!mounted || stopRequested) return;
        List<OcrLine> lines;
        try {
          lines = await recognizeScan(widget.session, bytes);
        } on ApiFailure catch (error) {
          if (error.status != 429) rethrow;
          if (!mounted || stopRequested) return;
          for (
            var seconds = (error.retryAfterSeconds ?? 60).clamp(1, 60);
            seconds > 0;
            seconds--
          ) {
            setState(() => retryIn = seconds);
            await Future<void>.delayed(const Duration(seconds: 1));
            if (!mounted || stopRequested) return;
          }
          setState(() => retryIn = 0);
          lines = await recognizeScan(widget.session, bytes);
        }
        if (!mounted || stopRequested) return;
        final draft = draftFromOcr(lines);
        setState(() {
          edits[i] = TextDocumentController(draft);
          layouts[i] = draft.layout;
        });
      }
    } catch (error) {
      if (mounted && !stopRequested) {
        setState(() => failure = 'Trang ${reading! + 1}. ${ocrError(error)}');
      }
    } finally {
      if (mounted) {
        setState(() {
          reading = null;
          retryIn = 0;
        });
      }
    }
  }

  Future<void> viewSource() async {
    final source = widget.loadPage(selected, maxSide: 1600, quality: 88);
    await showDialog<void>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('Ảnh trang ${selected + 1}'),
        content: SizedBox(
          width: 420,
          height: 420,
          child: FutureBuilder<Uint8List>(
            future: source,
            builder: (_, snapshot) {
              if (snapshot.hasError) {
                return const Center(child: Text('Không thể mở ảnh.'));
              }
              if (!snapshot.hasData) {
                return const Center(child: CircularProgressIndicator());
              }
              return InteractiveViewer(
                child: Center(
                  child: Image.memory(snapshot.data!, fit: BoxFit.contain),
                ),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('Đóng'),
          ),
        ],
      ),
    );
  }

  Future<void> choosePdfFont() async {
    if (busy) return;
    final selectedFamily = family;
    setState(() => addingFont = true);
    try {
      final files = await openFiles(
        acceptedTypeGroups: const [
          XTypeGroup(
            label: 'TrueType',
            extensions: ['ttf'],
            mimeTypes: [
              'font/ttf',
              'application/x-font-ttf',
              'application/octet-stream',
            ],
          ),
        ],
      );
      if (!mounted || files.isEmpty) return;
      if (files.length != 2 && files.length != 4) {
        throw const FormatException(
          'Chọn hai tệp .ttf thường và đậm. Có thể thêm cả bản nghiêng và đậm nghiêng.',
        );
      }
      final faces = <String, ByteData>{};
      for (final file in files) {
        const maxBytes = 5 * 1024 * 1024;
        if (!file.name.toLowerCase().endsWith('.ttf') ||
            await file.length() > maxBytes) {
          throw const FormatException('Mỗi tệp .ttf tối đa 5 MiB.');
        }
        final bytes = ByteData.sublistView(await file.readAsBytes());
        if (bytes.lengthInBytes > maxBytes) {
          throw const FormatException('Mỗi tệp .ttf tối đa 5 MiB.');
        }
        faces[embeddableFontName(bytes)] = bytes;
      }
      final regular = faces[selectedFamily.regularName];
      final bold = faces[selectedFamily.boldName];
      final italic = faces[selectedFamily.italicName];
      final boldItalic = faces[selectedFamily.boldItalicName];
      if (regular == null || bold == null) {
        throw FormatException(
          'Chọn đúng hai tệp ${selectedFamily.name} thường và đậm.',
        );
      }
      if (files.length == 4 && (italic == null || boldItalic == null)) {
        throw FormatException(
          'Chọn cả bản nghiêng và đậm nghiêng của ${selectedFamily.name}.',
        );
      }
      if (mounted) {
        setState(
          () => pdfFonts[selectedFamily] = (
            regular: regular,
            bold: bold,
            italic: italic,
            boldItalic: boldItalic,
          ),
        );
      }
    } on FormatException catch (error) {
      if (mounted) notice(context, error.message);
    } catch (_) {
      if (mounted) notice(context, 'Không đọc được tệp font.');
    } finally {
      if (mounted) setState(() => addingFont = false);
    }
  }

  Future<void> save({required bool word}) async {
    if (busy || recognized != edits.length) return;
    final drafts = [
      for (final (i, controller) in edits.indexed)
        controller!.draft(layouts[i]),
    ];
    if (!drafts.any((draft) => draft.text.trim().isNotEmpty)) return;
    FocusScope.of(context).unfocus();
    final day = DateTime.now().toIso8601String().substring(0, 10);
    setState(() => saving = true);
    try {
      final bytes = word
          ? createTextWord(drafts, family: family)
          : await createTextPdf(
              drafts,
              family: family,
              imported: pdfFonts[family],
            );
      final thumbnails = <Uint8List>[];
      var pageCount = 0;
      if (!word) {
        final pdf = await openPdf(bytes);
        try {
          pageCount = pdf.pages.length;
          thumbnails.add(await pdfPageJpeg(pdf.pages.first, maxSide: 360));
        } finally {
          await pdf.dispose();
        }
      }
      await widget.store.save(
        widget.owner,
        'Văn bản $day',
        thumbnails,
        bytes,
        format: word ? ScanFileFormat.word : ScanFileFormat.textPdf,
        imported: !word,
        searchable: !word,
        pageCount: pageCount,
      );
      if (mounted) {
        setState(() => changed = false);
        notice(
          context,
          'Đã lưu ${word ? 'tệp Word' : 'PDF văn bản'} trong mục Tệp.',
        );
      }
    } catch (_) {
      if (mounted) notice(context, 'Không thể xuất văn bản. Vui lòng thử lại.');
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final editor = edits[selected];
    final chosenFaces = pdfFonts[family];
    final canSave =
        !busy &&
        recognized == edits.length &&
        edits.whereType<TextDocumentController>().any(
          (edit) => edit.text.trim().isNotEmpty,
        );
    return PopScope(
      canPop: !busy && !changed,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || busy || !changed) return;
        final leave = await confirm(
          context,
          title: 'Thoát trình sửa văn bản?',
          detail: 'Các chỉnh sửa kể từ lần lưu gần nhất sẽ mất.',
          accept: 'Thoát',
        );
        if (context.mounted && leave) Navigator.pop(context);
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('Xuất văn bản')),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (busy) const LinearProgressIndicator(),
            if (reading != null) ...[
              const SizedBox(height: 8),
              Text('Đang đọc trang ${reading! + 1}/${edits.length}'),
              if (retryIn > 0)
                Text(
                  'Máy chủ giới hạn lượt OCR. Tự đọc tiếp sau $retryIn giây.',
                ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: stopRequested
                      ? null
                      : () => setState(() => stopRequested = true),
                  child: Text(stopRequested ? 'Đang dừng…' : 'Dừng nhận dạng'),
                ),
              ),
            ],
            if (failure != null)
              InfoStrip(icon: Icons.warning_amber, error: true, text: failure!),
            if (!busy && recognized != edits.length)
              FilledButton.icon(
                onPressed: recognize,
                icon: const Icon(Icons.text_fields),
                label: Text(
                  recognized == 0 ? 'Nhận dạng chữ' : 'Đọc các trang còn lại',
                ),
              ),
            const SizedBox(height: 12),
            if (edits.length > 1)
              DropdownButtonFormField<int>(
                initialValue: selected,
                decoration: const InputDecoration(labelText: 'Trang nguồn'),
                items: [
                  for (final (i, edit) in edits.indexed)
                    DropdownMenuItem(
                      value: i,
                      child: Text(
                        'Trang ${i + 1}${edit == null ? ' · Chưa đọc' : ''}',
                      ),
                    ),
                ],
                onChanged: busy
                    ? null
                    : (page) {
                        if (page != null) setState(() => selected = page);
                      },
              ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: busy ? null : viewSource,
                icon: const Icon(Icons.image_outlined),
                label: const Text('Đối chiếu ảnh'),
              ),
            ),
            if (editor != null) ...[
              DropdownButtonFormField<TextPageLayout>(
                key: ValueKey('layout-$selected'),
                initialValue: layouts[selected],
                decoration: const InputDecoration(labelText: 'Mẫu A4'),
                items: const [
                  DropdownMenuItem(
                    value: TextPageLayout.body,
                    child: Text('Văn bản'),
                  ),
                  DropdownMenuItem(
                    value: TextPageLayout.contents,
                    child: Text('Mục lục'),
                  ),
                ],
                onChanged: busy
                    ? null
                    : (value) {
                        if (value != null) {
                          setState(() {
                            layouts[selected] = value;
                            changed = true;
                          });
                        }
                      },
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<TextDocumentFont>(
                initialValue: family,
                decoration: const InputDecoration(labelText: 'Kiểu chữ xuất'),
                items: [
                  for (final option in TextDocumentFont.values)
                    DropdownMenuItem(value: option, child: Text(option.name)),
                ],
                onChanged: busy
                    ? null
                    : (option) {
                        if (option != null) setState(() => family = option);
                      },
              ),
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  chosenFaces == null
                      ? 'PDF dùng ${family.compatible} tương thích với ${family.name}.'
                      : chosenFaces.italic == null
                      ? 'PDF dùng ${family.name} đã chọn. Kiểu nghiêng dùng ${family.compatible}.'
                      : 'PDF dùng đủ bốn kiểu chữ ${family.name} đã chọn.',
                ),
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: busy ? null : choosePdfFont,
                  child: Text('Chọn tệp ${family.name} cho PDF'),
                ),
              ),
              if (layouts[selected] == TextPageLayout.contents) ...[
                const Text(
                  'Đặt số trang sau dấu … hoặc ba dấu chấm. Soát lại các số với ảnh gốc.',
                ),
                const SizedBox(height: 10),
              ],
              TextFieldTapRegion(
                child: ListenableBuilder(
                  listenable: editor,
                  builder: (_, _) => Wrap(
                    children: [
                      for (final (mark, label, icon) in const [
                        (TextMark.bold, 'In đậm', Icons.format_bold),
                        (TextMark.italic, 'In nghiêng', Icons.format_italic),
                      ])
                        IconButton(
                          tooltip: label,
                          icon: Icon(icon),
                          isSelected: editor.hasMark(mark),
                          onPressed: busy
                              ? null
                              : () {
                                  editor.toggleMark(mark);
                                  setState(() => changed = true);
                                },
                        ),
                      for (final (align, label, icon) in const [
                        (TextAlign.left, 'Căn trái', Icons.format_align_left),
                        (
                          TextAlign.center,
                          'Căn giữa',
                          Icons.format_align_center,
                        ),
                        (TextAlign.right, 'Căn phải', Icons.format_align_right),
                      ])
                        IconButton(
                          tooltip: label,
                          icon: Icon(icon),
                          isSelected: editor.currentAlignment == align,
                          onPressed: busy
                              ? null
                              : () {
                                  editor.align(align);
                                  setState(() => changed = true);
                                },
                        ),
                    ],
                  ),
                ),
              ),
              TextField(
                key: ValueKey('text-$selected'),
                controller: editor,
                readOnly: busy,
                minLines: 6,
                maxLines: 14,
                keyboardType: TextInputType.multiline,
                onChanged: (_) => setState(() => changed = true),
                decoration: const InputDecoration(
                  labelText: 'Sửa văn bản',
                  alignLabelWithHint: true,
                  helperText:
                      'Bôi chọn chữ hoặc đặt con trỏ vào dòng cần định dạng.',
                  helperMaxLines: 2,
                ),
              ),
            ] else if (!busy)
              const Text(
                'Nhận dạng trực tuyến, soát chữ rồi lưu Word hoặc PDF văn bản khổ A4.',
              ),
          ],
        ),
        bottomNavigationBar: recognized == 0
            ? null
            : CommandBar(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    OutlinedButton(
                      onPressed: canSave ? () => save(word: true) : null,
                      child: const Text('Xuất Word'),
                    ),
                    FilledButton(
                      onPressed: canSave ? () => save(word: false) : null,
                      child: const Text('Xuất PDF văn bản'),
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}
