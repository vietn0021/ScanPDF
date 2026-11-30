import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx_engine/pdfrx_engine.dart' as engine;

import 'common.dart';
import 'library.dart' show bareName, validName;
import 'pdf_canvas.dart';
import 'pdf_mutations_stub.dart' if (dart.library.io) 'pdf_mutations.dart';
import 'pdf_preview.dart';
import 'scan_data.dart';

bool get pdfToolsAvailable =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

Future<engine.PdfDocument> openPdf(Uint8List bytes) {
  engine.Pdfrx.getCacheDirectory ??= () async =>
      (await getTemporaryDirectory()).path;
  return engine.PdfDocument.openData(bytes);
}

const pdfToolPageLimit = 100;
const _fileLimit = 40 * 1024 * 1024;

List<int> readPageRange(String value, int count) {
  if (count < 1 || count > pdfToolPageLimit || value.length > 500) {
    throw const FormatException('Tài liệu phải có từ 1 đến 100 trang.');
  }
  if (value.trim().isEmpty) return List.generate(count, (i) => i);
  final pages = <int>{};
  for (final token in value.split(',')) {
    final parts = token.trim().split('-');
    final first = int.tryParse(parts.first.trim());
    final last = int.tryParse(parts.last.trim());
    if (parts.length > 2 ||
        first == null ||
        last == null ||
        first < 1 ||
        last < first ||
        last > count) {
      throw FormatException(
        'Chọn trang từ 1 đến $count, ví dụ 1–3 bằng cách nhập 1-3.',
      );
    }
    for (var i = first - 1; i < last; i++) {
      pages.add(i);
    }
  }
  return pages.toList();
}

Future<Uint8List> rebuildPdf(
  List<List<int>> selections,
  List<engine.PdfDocument> inputs,
) async {
  return assemblePdfPages([
    for (final (i, selection) in selections.indexed)
      for (final page in selection) inputs[i].pages[page],
  ]);
}

Future<Uint8List> assemblePdfPages(List<engine.PdfPage> pages) async {
  if (pages.isEmpty || pages.length > pdfToolPageLimit) {
    throw const FormatException('PDF kết quả phải có từ 1 đến 100 trang.');
  }
  final output = await engine.PdfDocument.createNew(
    sourceName: 'ScanPDF export',
  );
  try {
    output.pages = pages;
    if (!await output.assemble()) {
      throw const FormatException('Không thể sao chép các trang PDF.');
    }
    return await output.encodePdf();
  } finally {
    await output.dispose();
  }
}

Future<Uint8List> pdfPageJpeg(
  engine.PdfPage page, {
  int maxSide = 1440,
  int quality = 86,
}) async {
  if (!page.width.isFinite ||
      !page.height.isFinite ||
      page.width <= 0 ||
      page.height <= 0) {
    throw const FormatException('Kích thước trang PDF không hợp lệ.');
  }
  final dimensions = Size(page.width, page.height);
  final factor = maxSide / dimensions.longestSide;
  final rendered = await page.render(
    fullWidth: (page.width * factor).clamp(1, maxSide.toDouble()),
    fullHeight: (page.height * factor).clamp(1, maxSide.toDouble()),
    backgroundColor: 0xffffffff,
    flags: engine.PdfPageRenderFlags.limitedImageCache,
  );
  if (rendered == null) throw const FormatException('Không thể đọc trang PDF.');
  try {
    return await compute(_encodePdfPage, (
      pixels: Uint8List.fromList(rendered.pixels),
      width: rendered.width,
      height: rendered.height,
      quality: quality,
    ));
  } finally {
    rendered.dispose();
  }
}

Uint8List _encodePdfPage(
  ({Uint8List pixels, int width, int height, int quality}) page,
) => img.encodeJpg(
  img.Image.fromBytes(
    width: page.width,
    height: page.height,
    bytes: page.pixels.buffer,
    numChannels: 4,
    order: img.ChannelOrder.bgra,
  ),
  quality: page.quality,
);

Future<Uint8List> _readFile(XFile file, int expected) async {
  final content = Uint8List(expected);
  var position = 0;
  await for (final chunk in file.openRead()) {
    final next = position + chunk.length;
    if (next > expected) {
      throw const FormatException('Tệp đã thay đổi khi đang đọc.');
    }
    content.setRange(position, next, chunk);
    position = next;
  }
  if (position != expected) {
    throw const FormatException('Tệp đã thay đổi khi đang đọc.');
  }
  return content;
}

class _PdfSource {
  const _PdfSource(this.name, this.length, this.read, {this.saved});
  final String name;
  final Future<int> Function() length;
  final Future<Uint8List> Function(int expected) read;
  final SavedScan? saved;
}

enum PdfTool {
  importFile(
    'Nhập PDF',
    'Lưu PDF từ máy vào ScanPDF',
    Icons.file_open_outlined,
  ),
  merge('Ghép PDF', 'Gộp nhiều tệp thành một PDF', Icons.layers_outlined),
  extract(
    'Trích trang PDF',
    'Tạo PDF riêng từ các trang đã chọn',
    Icons.content_cut,
  ),
  mark(
    'Ký tay và watermark',
    'Thêm chữ ký viết tay hoặc watermark và lưu bản sao',
    Icons.draw_outlined,
  ),
  compress(
    'Nén PDF',
    'Giảm dung lượng ảnh trong PDF và lưu bản sao nhỏ hơn',
    Icons.compress,
  );

  const PdfTool(this.title, this.detail, this.icon);
  final String title, detail;
  final IconData icon;
}

class PdfToolsScreen extends StatefulWidget {
  const PdfToolsScreen({
    super.key,
    required this.store,
    required this.owner,
    required this.tool,
    this.initial,
    this.initialPage = 0,
  });
  final ScanStore store;
  final String owner;
  final SavedScan? initial;
  final PdfTool tool;
  final int initialPage;

  @override
  State<PdfToolsScreen> createState() => _PdfToolsScreenState();
}

class _PdfToolsScreenState extends State<PdfToolsScreen> {
  final sources = <_PdfSource>[];
  final name = TextEditingController();
  final range = TextEditingController();
  bool busy = false, choosing = false;
  String? error;

  bool get singleFile => widget.tool != PdfTool.merge;
  int get sourceLimit => singleFile ? 1 : 8;
  bool get canChoose =>
      !busy && !choosing && (singleFile || sources.length < sourceLimit);
  bool get canSave =>
      !busy &&
      !choosing &&
      sources.length >= (widget.tool == PdfTool.merge ? 2 : 1);

  @override
  void initState() {
    super.initState();
    if (widget.initial case final doc?) {
      sources.add(fromLibrary(doc));
      name.text = outputName(doc.name);
    }
  }

  String outputName(String source) {
    final suffix = switch (widget.tool) {
      PdfTool.importFile => '',
      PdfTool.mark => ' - đã đánh dấu',
      PdfTool.compress => ' - đã nén',
      _ => ' - bản sao',
    };
    final stem = source.characters.take(80).toString();
    final value = '$stem$suffix';
    return validName(value) ? value : 'Tài liệu$suffix';
  }

  _PdfSource fromLibrary(SavedScan doc) => _PdfSource(
    doc.filename,
    () async => doc.size,
    (_) => widget.store.pdf(widget.owner, doc),
    saved: doc,
  );

  @override
  void dispose() {
    name.dispose();
    range.dispose();
    super.dispose();
  }

  void add(Iterable<_PdfSource> items) {
    setState(() {
      if (singleFile) {
        sources.clear();
        name.clear();
        range.clear();
      }
      sources.addAll(items.take(sourceLimit - sources.length));
      if (sources.isNotEmpty && name.text.trim().isEmpty) {
        name.text = outputName(bareName(sources.first.name));
      }
      error = null;
    });
  }

  Future<void> pick({bool fromLibrary = false}) async {
    if (!canChoose) return;
    setState(() => choosing = true);
    try {
      final picked = fromLibrary ? await pickLibrary() : await pickFiles();
      if (!mounted) return;
      if (widget.tool == PdfTool.merge &&
          picked.length > sourceLimit - sources.length) {
        setState(
          () => error = 'Chỉ có thể thêm ${sourceLimit - sources.length} tệp.',
        );
        return;
      }
      if (picked.isNotEmpty) add(picked);
    } catch (_) {
      if (mounted) setState(() => error = 'Không thể mở trình chọn tệp.');
    } finally {
      if (mounted) setState(() => choosing = false);
    }
  }

  Future<List<_PdfSource>> pickFiles() async {
    const types = [
      XTypeGroup(
        label: 'PDF',
        extensions: ['pdf'],
        mimeTypes: ['application/pdf'],
      ),
    ];
    final List<XFile> files;
    if (singleFile) {
      final file = await openFile(acceptedTypeGroups: types);
      files = file == null ? [] : [file];
    } else {
      files = await openFiles(acceptedTypeGroups: types);
    }
    return [
      for (final file in files)
        _PdfSource(file.name, file.length, (length) => _readFile(file, length)),
    ];
  }

  Future<List<_PdfSource>> pickLibrary() async {
    final added = sources.map((source) => source.saved?.id).toSet();
    final docs = widget.store
        .list(widget.owner)
        .where((doc) => !doc.isWord && (singleFile || !added.contains(doc.id)))
        .toList();
    if (docs.isEmpty) {
      notice(context, 'Không có PDF nào trong thư viện để chọn.');
      return [];
    }
    final multiple = !singleFile;
    final room = sourceLimit - sources.length;
    final selected = <SavedScan>[];
    final items = await showModalBottomSheet<List<SavedScan>>(
      context: context,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        child: StatefulBuilder(
          builder: (context, updateSelection) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.all(16),
                child: SectionTitle('Chọn PDF từ thư viện'),
              ),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: docs.length,
                  itemBuilder: (_, i) {
                    final doc = docs[i];
                    final title = Text(
                      doc.filename,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    );
                    final subtitle = Text(
                      '${doc.count} trang · ${fileSize(doc.size)}',
                    );
                    if (!multiple) {
                      return ListTile(
                        leading: const Icon(Icons.picture_as_pdf_outlined),
                        title: title,
                        subtitle: subtitle,
                        onTap: () => Navigator.pop(sheet, [doc]),
                      );
                    }
                    final checked = selected.contains(doc);
                    return CheckboxListTile(
                      title: title,
                      subtitle: subtitle,
                      value: checked,
                      onChanged: !checked && selected.length >= room
                          ? null
                          : (_) => updateSelection(() {
                              if (checked) {
                                selected.remove(doc);
                              } else {
                                selected.add(doc);
                              }
                            }),
                    );
                  },
                ),
              ),
              if (multiple)
                CommandBar(
                  child: FilledButton(
                    onPressed: selected.isEmpty
                        ? null
                        : () => Navigator.pop(sheet, selected),
                    child: Text(
                      selected.isEmpty
                          ? 'Thêm tệp'
                          : 'Thêm ${selected.length} tệp',
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    return [for (final item in items ?? <SavedScan>[]) fromLibrary(item)];
  }

  Future<void> save() async {
    if (!canSave) return;
    if (widget.tool == PdfTool.extract && range.text.trim().isEmpty) {
      setState(() => error = 'Nhập các trang bạn muốn trích.');
      return;
    }
    final filename = bareName(name.text);
    if (!validName(filename)) {
      setState(() => error = 'Nhập tên tệp hợp lệ.');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      busy = true;
      error = null;
    });
    final inputs = <engine.PdfDocument>[];
    try {
      var bytesTotal = 0;
      Uint8List? importBytes;
      final selections = <List<int>>[];
      var pageCount = 0;
      for (final source in sources) {
        final length = await source.length();
        if (length < 5 ||
            length > _fileLimit ||
            bytesTotal + length > _fileLimit) {
          throw const FormatException(
            'Tổng dung lượng tệp mỗi lượt tối đa 40 MiB.',
          );
        }
        final bytes = await source.read(length);
        if (bytes.length != length ||
            !listEquals(bytes.sublist(0, 5), const [37, 80, 68, 70, 45])) {
          throw const FormatException('Tệp PDF không hợp lệ hoặc đã thay đổi.');
        }
        bytesTotal += length;
        final input = await openPdf(bytes);
        inputs.add(input);
        if (widget.tool == PdfTool.importFile) importBytes = bytes;
        if (input.isEncrypted) {
          throw const FormatException(
            'Hãy chọn PDF không được khóa bằng mật khẩu.',
          );
        }
        final selected = readPageRange(
          widget.tool == PdfTool.extract ? range.text : '',
          input.pages.length,
        );
        pageCount += selected.length;
        if (pageCount > pdfToolPageLimit) {
          throw const FormatException('PDF kết quả tối đa 100 trang.');
        }
        selections.add(selected);
      }
      final input = inputs.first;
      final Uint8List pdf;
      switch (widget.tool) {
        case PdfTool.mark:
          if (!mounted) return;
          final edits =
              await screen<({PageMarks marks, Map<int, List<OcrLine>> ocr})>(
                context,
                PdfPreview(
                  pageCount: pageCount,
                  initialPage:
                      widget.initial != null &&
                          sources.single.saved?.id == widget.initial!.id
                      ? widget.initialPage.clamp(0, pageCount - 1)
                      : 0,
                  loadPage: (index, maxSide) =>
                      pdfPageJpeg(input.pages[index], maxSide: maxSide),
                  paper: PdfPaper.original,
                  fullBleed: true,
                  marks: const PageMarks(),
                  saveLabel: 'Áp dụng và lưu bản sao',
                ),
              );
          if (!mounted || edits == null) return;
          if (edits.marks.watermark == null && edits.marks.signatures.isEmpty) {
            throw const FormatException('Hãy thêm chữ ký hoặc watermark.');
          }
          pdf = await applyPdfMarks(input, edits.marks);
        case PdfTool.compress:
          pdf = await compressPdf(input);
          if (pdf.length >= bytesTotal) {
            throw const FormatException(
              'Không thể giảm thêm dung lượng của tệp này.',
            );
          }
        case PdfTool.importFile:
          pdf = importBytes!;
        case PdfTool.merge:
        case PdfTool.extract:
          pdf = await rebuildPdf(selections, inputs);
      }
      if (pdf.isEmpty || pdf.length > _fileLimit) {
        throw const FormatException(
          'PDF kết quả không hợp lệ hoặc vượt 40 MiB.',
        );
      }
      final output = await openPdf(pdf);
      inputs.add(output);
      if (output.pages.length != pageCount) {
        throw const FormatException('PDF kết quả thiếu trang.');
      }
      final cover = await pdfPageJpeg(output.pages.first, maxSide: 420);
      final doc = await widget.store.save(
        widget.owner,
        filename,
        [cover],
        pdf,
        paper: PdfPaper.original,
        imported: true,
        pageCount: pageCount,
        searchable: sources.any((source) => source.saved?.searchable == true),
      );
      if (mounted) {
        if (widget.tool == PdfTool.compress) {
          notice(
            context,
            'Đã nén từ ${fileSize(bytesTotal)} xuống ${fileSize(pdf.length)}.',
          );
        }
        Navigator.pop(context, doc);
      }
    } on FormatException catch (failure) {
      if (mounted) setState(() => error = failure.message);
    } catch (_) {
      if (mounted) {
        setState(
          () => error =
              'Không thể xử lý tệp. Kiểm tra định dạng hoặc mật khẩu PDF.',
        );
      }
    } finally {
      for (final input in inputs.reversed) {
        await input.dispose();
      }
      if (mounted) setState(() => busy = false);
    }
  }

  void move(int from, int to) =>
      setState(() => sources.insert(to, sources.removeAt(from)));

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !busy,
    child: Scaffold(
      appBar: AppBar(title: Text(widget.tool.title)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(widget.tool.detail, style: const TextStyle(color: muted)),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: canChoose ? () => pick() : null,
                icon: const Icon(Icons.upload_file_outlined),
                label: const Text('Tệp trên máy'),
              ),
              if (widget.tool != PdfTool.importFile)
                OutlinedButton.icon(
                  onPressed: canChoose ? () => pick(fromLibrary: true) : null,
                  icon: const Icon(Icons.folder_outlined),
                  label: const Text('Thư viện ScanPDF'),
                ),
            ],
          ),
          const SizedBox(height: 12),
          for (final (i, source) in sources.indexed)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Panel(
                padding: const EdgeInsets.all(8),
                child: Row(
                  children: [
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        source.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (sources.length > 1) ...[
                      IconButton(
                        tooltip: 'Chuyển lên',
                        onPressed: !busy && !choosing && i > 0
                            ? () => move(i, i - 1)
                            : null,
                        icon: const Icon(Icons.arrow_upward),
                      ),
                      IconButton(
                        tooltip: 'Chuyển xuống',
                        onPressed: !busy && !choosing && i < sources.length - 1
                            ? () => move(i, i + 1)
                            : null,
                        icon: const Icon(Icons.arrow_downward),
                      ),
                    ],
                    IconButton(
                      tooltip: 'Bỏ tệp',
                      onPressed: busy || choosing
                          ? null
                          : () => setState(() => sources.removeAt(i)),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
            ),
          if (sources.length == 1 && widget.tool == PdfTool.extract)
            TextField(
              controller: range,
              maxLength: 500,
              enabled: !busy,
              decoration: const InputDecoration(
                labelText: 'Trang cần lấy',
                hintText: '1-3, 5',
                helperText: 'Ví dụ 1-3, 5 để lấy trang 1 đến 3 và trang 5.',
                helperMaxLines: 2,
                counterText: '',
              ),
            ),
          if (sources.isNotEmpty) ...[
            const SizedBox(height: 10),
            TextField(
              controller: name,
              maxLength: 116,
              enabled: !busy,
              decoration: const InputDecoration(
                labelText: 'Tên tệp kết quả',
                suffixText: '.pdf',
                counterText: '',
              ),
            ),
          ],
          if (error != null) ...[
            const SizedBox(height: 12),
            InfoStrip(icon: Icons.error_outline, text: error!, error: true),
          ],
          if (busy)
            const Padding(
              padding: EdgeInsets.only(top: 16),
              child: LinearProgressIndicator(),
            ),
        ],
      ),
      bottomNavigationBar: CommandBar(
        child: FilledButton.icon(
          onPressed: canSave ? save : null,
          icon: const Icon(Icons.save_alt),
          label: Text(switch (widget.tool) {
            PdfTool.merge => 'Ghép và lưu PDF',
            PdfTool.extract => 'Trích và lưu PDF',
            PdfTool.mark => 'Mở bản xem trước',
            PdfTool.compress => 'Nén và lưu bản sao',
            PdfTool.importFile => 'Lưu vào thư viện',
          }),
        ),
      ),
    ),
  );
}
