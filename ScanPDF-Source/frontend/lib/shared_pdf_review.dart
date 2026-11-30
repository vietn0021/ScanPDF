import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'package:flutter/material.dart';
import 'package:pdfrx_engine/pdfrx_engine.dart' as engine;

import 'common.dart';
import 'editor.dart';
import 'library.dart' show validName, bareName;
import 'pdf_tools.dart';
import 'scan_data.dart';

const _maxBytes = 40 * 1024 * 1024;

Future<ScanPage> readSharedPhoto(File file) async {
  final length = await file.length();
  if (length < 1 || length > 12 * 1024 * 1024) {
    throw const FormatException('Tệp ảnh không hợp lệ hoặc vượt 12 MiB.');
  }
  return ScanPage(await normalizeSharedPhoto(await file.readAsBytes()));
}

typedef _ReviewPage = ({engine.PdfPage? original, ScanPage? scan});

class SharedPdfReview extends StatefulWidget {
  const SharedPdfReview({
    super.key,
    required this.store,
    required this.owner,
    required this.files,
    required this.suggestedName,
  });

  final ScanStore store;
  final String owner, suggestedName;
  final List<({File file, bool pdf})> files;

  @override
  State<SharedPdfReview> createState() => _SharedPdfReviewState();
}

class _SharedPdfReviewState extends State<SharedPdfReview> {
  final documents = <engine.PdfDocument>[];
  List<_ReviewPage> pages = [];
  int index = 0;
  bool opening = true, busy = false;
  String? error;
  Future<Uint8List>? preview;

  @override
  void initState() {
    super.initState();
    unawaited(load());
  }

  @override
  void dispose() {
    for (final document in documents) {
      unawaited(document.dispose());
    }
    super.dispose();
  }

  Future<void> load() async {
    final inputs = <engine.PdfDocument>[];
    try {
      var size = 0;
      final ordered = <_ReviewPage>[];
      for (final item in widget.files) {
        final file = item.file;
        final length = await file.length();
        size += length;
        if (length < 5 || size > _maxBytes) {
          throw const FormatException('Tệp không hợp lệ hoặc vượt 40 MiB.');
        }
        if (!item.pdf) {
          if (ordered.length >= pdfToolPageLimit) {
            throw const FormatException('Mỗi tài liệu tối đa 100 trang.');
          }
          ordered.add((original: null, scan: await readSharedPhoto(file)));
          if (!mounted) return;
          continue;
        }
        final bytes = await file.readAsBytes();
        if (!mounted) return;
        if (bytes.length != length ||
            String.fromCharCodes(bytes.take(5)) != '%PDF-') {
          throw const FormatException('Tệp chia sẻ không phải PDF hợp lệ.');
        }
        final document = await openPdf(bytes);
        inputs.add(document);
        if (!mounted) return;
        if (document.isEncrypted) {
          throw const FormatException('Hãy gửi PDF đã mở khóa.');
        }
        if (ordered.length + document.pages.length > pdfToolPageLimit) {
          throw const FormatException('Mỗi tài liệu tối đa 100 trang.');
        }
        ordered.addAll(
          document.pages.map<_ReviewPage>(
            (page) => (original: page, scan: null),
          ),
        );
      }
      if (ordered.isEmpty) throw const FormatException('PDF không có trang.');
      setState(() {
        documents.addAll(inputs);
        inputs.clear();
        pages = ordered;
        showPage(0);
      });
    } on FormatException catch (failure) {
      if (mounted) setState(() => error = failure.message);
    } catch (_) {
      if (mounted) setState(() => error = 'Không thể mở PDF được chia sẻ.');
    } finally {
      for (final input in inputs) {
        await input.dispose();
      }
      if (mounted) setState(() => opening = false);
    }
  }

  void showPage(int target) {
    index = target;
    final page = pages[target];
    preview = page.original == null
        ? renderPage(page.scan!, maxSide: 1300)
        : pdfPageJpeg(page.original!, maxSide: 1300);
  }

  void move(int offset) => setState(() {
    final target = index + offset;
    pages.insert(target, pages.removeAt(index));
    showPage(target);
  });

  void remove() => setState(() {
    pages.removeAt(index);
    showPage(index.clamp(0, pages.length - 1));
  });

  Future<void> crop() async {
    final item = pages[index];
    if (item.original != null &&
        !await confirm(
          context,
          title: 'Cắt mép trang PDF',
          detail:
              'Cắt phối cảnh sẽ chuyển riêng trang này thành ảnh. Các trang PDF khác vẫn giữ lớp chữ.',
          accept: 'Cắt trang',
        )) {
      return;
    }
    if (!mounted) return;
    final selected = index;
    setState(() => busy = true);
    try {
      final page =
          item.scan ??
          ScanPage(await pdfPageJpeg(item.original!, maxSide: 2400));
      if (!mounted) return;
      final cropped = await screen<ScanPage>(
        context,
        CropScreen(page: page, index: selected, count: pages.length),
      );
      if (mounted &&
          cropped != null &&
          (item.scan != null ||
              !listEquals(cropped.corners, page.corners) ||
              cropped.turns != page.turns)) {
        setState(() {
          pages[selected] = (original: null, scan: cropped);
          showPage(selected);
        });
      }
    } catch (_) {
      if (mounted) notice(context, 'Không thể dựng trang để cắt.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> extract() async {
    final selected = await showDialog<String>(
      context: context,
      builder: (_) => _ReviewInput(
        title: 'Trích trang',
        label: 'Trang cần giữ',
        hint: '1-3, 5',
        initial: '',
        validate: (value) {
          if (value.trim().isEmpty) return 'Nhập các trang cần trích.';
          try {
            readPageRange(value, pages.length);
            return null;
          } on FormatException catch (failure) {
            return failure.message;
          }
        },
      ),
    );
    if (mounted && selected != null) {
      setState(() {
        pages = [
          for (final i in readPageRange(selected, pages.length)) pages[i],
        ];
        showPage(0);
      });
    }
  }

  Future<void> addScan() async {
    final room = pdfToolPageLimit - pages.length;
    setState(() => busy = true);
    try {
      final added = await choosePages(
        context,
        room: room.clamp(1, maxPages),
        preferredSource: ScanSource.camera,
      );
      if (!mounted || added.isEmpty) return;
      final edited = await screen<List<ScanPage>>(
        context,
        PagesScreen(
          store: widget.store,
          owner: widget.owner,
          initial: added,
          trackDraft: false,
          returnPages: true,
          pageLimit: room.clamp(1, maxPages),
        ),
      );
      if (mounted && edited != null && edited.isNotEmpty) {
        setState(() {
          final target = index + 1;
          pages.insertAll(
            target,
            edited.map<_ReviewPage>((page) => (original: null, scan: page)),
          );
          showPage(target);
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> save() async {
    final proposed = bareName(widget.suggestedName);
    final filename = await showDialog<String>(
      context: context,
      builder: (_) => _ReviewInput(
        title: 'Lưu PDF',
        action: 'Lưu trên máy',
        label: 'Tên tài liệu',
        hint: '.pdf',
        initial: validName(proposed) ? proposed : 'Tài liệu chia sẻ',
        validate: (value) =>
            validName(bareName(value)) ? null : 'Nhập tên tệp hợp lệ.',
      ),
    );
    if (!mounted || filename == null) return;
    setState(() => busy = true);
    engine.PdfDocument? scans;
    try {
      final rendered = <Uint8List>[];
      var rasterBytes = 0;
      for (final page in pages) {
        if (page.scan case final scan?) {
          final image = await renderPage(scan, maxSide: 2400, quality: 88);
          rasterBytes += image.length;
          if (rasterBytes > _maxBytes) {
            throw const FormatException('PDF kết quả vượt 40 MiB.');
          }
          rendered.add(image);
        }
      }
      if (rendered.isNotEmpty) {
        scans = await openPdf(
          await makePdf(rendered, paper: PdfPaper.original),
        );
      }
      var scanIndex = 0;
      final ordered = [
        for (final page in pages) page.original ?? scans!.pages[scanIndex++],
      ];
      final output = await assemblePdfPages(ordered);
      if (output.length > _maxBytes) {
        throw const FormatException('PDF kết quả vượt 40 MiB.');
      }
      final cover = await pdfPageJpeg(ordered.first, maxSide: 420);
      final doc = await widget.store.save(
        widget.owner,
        bareName(filename),
        [cover],
        output,
        paper: PdfPaper.original,
        imported: true,
        pageCount: ordered.length,
      );
      if (mounted) Navigator.pop(context, doc);
    } on FormatException catch (failure) {
      if (mounted) notice(context, failure.message);
    } catch (_) {
      if (mounted) notice(context, 'Không thể lưu bản PDF.');
    } finally {
      await scans?.dispose();
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final canEdit = !busy && pages.isNotEmpty;
    return PopScope(
      canPop: !busy,
      child: Scaffold(
        appBar: AppBar(title: const Text('Xem trước PDF chia sẻ')),
        body: opening
            ? const Center(child: CircularProgressIndicator())
            : error != null
            ? StatePanel(
                icon: Icons.picture_as_pdf_outlined,
                title: 'Không thể mở PDF',
                message: error!,
              )
            : Column(
                children: [
                  if (busy) const LinearProgressIndicator(),
                  Expanded(
                    child: ColoredBox(
                      color: mist,
                      child: Center(
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: FutureBuilder<Uint8List>(
                            future: preview,
                            builder: (context, result) {
                              if (result.connectionState !=
                                  ConnectionState.done) {
                                return const CircularProgressIndicator();
                              }
                              if (!result.hasData) {
                                return const Text('Không thể xem trang này.');
                              }
                              return InteractiveViewer(
                                key: ValueKey(preview),
                                child: Image.memory(
                                  result.data!,
                                  fit: BoxFit.contain,
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    ),
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      IconButton(
                        tooltip: 'Trang trước',
                        icon: const Icon(Icons.chevron_left),
                        onPressed: canEdit && index > 0
                            ? () => setState(() => showPage(index - 1))
                            : null,
                      ),
                      Flexible(
                        child: Text('Trang ${index + 1} / ${pages.length}'),
                      ),
                      IconButton(
                        tooltip: 'Trang sau',
                        icon: const Icon(Icons.chevron_right),
                        onPressed: canEdit && index + 1 < pages.length
                            ? () => setState(() => showPage(index + 1))
                            : null,
                      ),
                    ],
                  ),
                  Wrap(
                    spacing: 8,
                    alignment: WrapAlignment.center,
                    children: [
                      IconButton(
                        tooltip: 'Di chuyển về trước',
                        icon: const Icon(Icons.arrow_back),
                        onPressed: canEdit && index > 0 ? () => move(-1) : null,
                      ),
                      IconButton(
                        tooltip: 'Di chuyển về sau',
                        icon: const Icon(Icons.arrow_forward),
                        onPressed: canEdit && index + 1 < pages.length
                            ? () => move(1)
                            : null,
                      ),
                      IconButton(
                        tooltip: 'Xóa trang',
                        icon: const Icon(Icons.delete_outline),
                        onPressed: canEdit && pages.length > 1 ? remove : null,
                      ),
                      TextButton.icon(
                        onPressed: canEdit ? crop : null,
                        icon: const Icon(Icons.crop),
                        label: const Text('Cắt mép'),
                      ),
                      TextButton.icon(
                        onPressed: canEdit && pages.length > 1 ? extract : null,
                        icon: const Icon(Icons.content_cut),
                        label: const Text('Trích trang'),
                      ),
                      TextButton.icon(
                        onPressed: canEdit && pages.length < pdfToolPageLimit
                            ? addScan
                            : null,
                        icon: const Icon(Icons.document_scanner_outlined),
                        label: const Text('Quét thêm'),
                      ),
                    ],
                  ),
                ],
              ),
        bottomNavigationBar: CommandBar(
          child: FutureBuilder<Uint8List>(
            future: preview,
            builder: (_, state) => FilledButton.icon(
              onPressed:
                  canEdit &&
                      state.connectionState == ConnectionState.done &&
                      state.hasData
                  ? save
                  : null,
              icon: const Icon(Icons.save_alt),
              label: const Text('Lưu PDF'),
            ),
          ),
        ),
      ),
    );
  }
}

class _ReviewInput extends StatefulWidget {
  const _ReviewInput({
    required this.title,
    required this.label,
    required this.hint,
    required this.initial,
    required this.validate,
    this.action = 'Áp dụng',
  });
  final String title, label, hint, initial, action;
  final String? Function(String) validate;

  @override
  State<_ReviewInput> createState() => _ReviewInputState();
}

class _ReviewInputState extends State<_ReviewInput> {
  final form = GlobalKey<FormState>();
  late final controller = TextEditingController(text: widget.initial);

  void submit() {
    if (form.currentState!.validate()) Navigator.pop(context, controller.text);
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(widget.title),
    content: Form(
      key: form,
      child: TextFormField(
        controller: controller,
        autofocus: true,
        maxLength: 500,
        decoration: InputDecoration(
          labelText: widget.label,
          hintText: widget.hint,
          counterText: '',
        ),
        validator: (value) => widget.validate(value ?? ''),
        onFieldSubmitted: (_) => submit(),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Hủy'),
      ),
      FilledButton(onPressed: submit, child: Text(widget.action)),
    ],
  );
}
