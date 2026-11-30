import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'common.dart';
import 'ocr.dart';
import 'online/session_store.dart';
import 'scan_data.dart';
import 'text_document.dart';

class TextExportScreen extends StatefulWidget {
  const TextExportScreen({
    super.key,
    required this.pages,
    required this.session,
  });

  final List<ScanPage> pages;
  final OnlineSession session;

  @override
  State<TextExportScreen> createState() => _TextExportScreenState();
}

class _TextExportScreenState extends State<TextExportScreen> {
  late final edits = List<TextEditingController?>.filled(
    widget.pages.length,
    null,
  );
  late final layouts = List<TextPageLayout>.filled(
    widget.pages.length,
    TextPageLayout.body,
  );
  int selected = 0;
  int? reading;
  bool saving = false,
      addingFont = false,
      stopRequested = false,
      changed = false;
  String? failure;
  TextDocumentFont family = TextDocumentFont.arial;
  final pdfFonts = <TextDocumentFont, PdfFontPair>{};

  bool get busy => reading != null || saving || addingFont;
  int get recognized => edits.whereType<TextEditingController>().length;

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
        final bytes = await renderOcrScan(widget.pages[i]);
        if (!mounted || stopRequested) return;
        final lines = await recognizeScan(widget.session, bytes);
        if (!mounted || stopRequested) return;
        final draft = draftFromOcr(lines);
        setState(() {
          edits[i] = TextEditingController(text: draft.text);
          layouts[i] = draft.layout;
        });
      }
    } catch (error) {
      if (mounted && !stopRequested) {
        setState(() => failure = 'Trang ${reading! + 1}. ${ocrError(error)}');
      }
    } finally {
      if (mounted) setState(() => reading = null);
    }
  }

  Future<void> viewSource() async {
    final page = widget.pages[selected];
    final source = renderPage(page, maxSide: 1600);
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
      if (files.length != 2) {
        throw const FormatException(
          'Chọn hai tệp .ttf gồm bản thường và bản đậm.',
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
      if (regular == null || bold == null) {
        throw FormatException(
          'Chọn đúng hai tệp ${selectedFamily.name} thường và đậm.',
        );
      }
      if (mounted) {
        setState(
          () => pdfFonts[selectedFamily] = (regular: regular, bold: bold),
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
        (text: controller!.text, layout: layouts[i]),
    ];
    if (!drafts.any((draft) => draft.text.trim().isNotEmpty)) return;
    final extension = word ? 'docx' : 'pdf';
    final day = DateTime.now().toIso8601String().substring(0, 10);
    setState(() => saving = true);
    Directory? temporary;
    try {
      final bytes = word
          ? createTextWord(drafts, family: family)
          : await createTextPdf(
              drafts,
              family: family,
              imported: pdfFonts[family],
            );
      temporary = await (await getTemporaryDirectory()).createTemp(
        'scanpdf-text-',
      );
      final file = File('${temporary.path}/document.$extension');
      await file.writeAsBytes(bytes, flush: true);
      if (!mounted) return;
      final ok = await const MethodChannel('vn.scanpdf/storage')
          .invokeMethod<bool>('saveTextDocument', {
            'path': file.path,
            'filename': 'Văn bản $day.$extension',
          });
      if (mounted && ok == true) {
        setState(() => changed = false);
        notice(
          context,
          'Đã lưu ${word ? 'tệp Word' : 'PDF văn bản'} vào thư mục đã chọn.',
        );
      }
    } catch (_) {
      if (mounted) notice(context, 'Không thể xuất văn bản. Vui lòng thử lại.');
    } finally {
      try {
        await temporary?.delete(recursive: true);
      } on FileSystemException {
        // Android can reclaim the private cache if the directory is in use.
      }
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final editor = edits[selected];
    final canSave =
        !busy &&
        recognized == edits.length &&
        edits.whereType<TextEditingController>().any(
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
        appBar: AppBar(title: const Text('Văn bản từ ảnh')),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (busy) const LinearProgressIndicator(),
            if (reading != null) ...[
              const SizedBox(height: 8),
              Text('Đang đọc trang ${reading! + 1}/${edits.length}'),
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
              if (pdfFonts.containsKey(family))
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text('PDF dùng tệp ${family.name} đã chọn.'),
                )
              else ...[
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    'PDF dùng ${family.compatible} tương thích với ${family.name}.',
                  ),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: busy ? null : choosePdfFont,
                    child: Text('Chọn tệp ${family.name} cho PDF'),
                  ),
                ),
              ],
              if (layouts[selected] == TextPageLayout.contents) ...[
                const Text(
                  'Đặt số trang sau dấu … hoặc ba dấu chấm. Soát lại các số với ảnh gốc.',
                ),
                const SizedBox(height: 10),
              ],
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
