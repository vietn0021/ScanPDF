import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'common.dart';
import 'ocr.dart';
import 'pdf_canvas.dart';
import 'scan_data.dart';

class PdfPreview extends StatefulWidget {
  const PdfPreview({
    super.key,
    required this.pageCount,
    required this.loadPage,
    required this.paper,
    required this.marks,
    required this.fullBleed,
    this.initialPage = 0,
    this.ocr = const {},
    this.onRecognize,
    this.saveLabel = 'Áp dụng',
  });
  final int pageCount, initialPage;
  final Future<Uint8List> Function(int index, int maxSide) loadPage;
  final PdfPaper paper;
  final PageMarks marks;
  final bool fullBleed;
  final Map<int, List<OcrLine>> ocr;
  final Future<List<OcrLine>> Function(int index)? onRecognize;
  final String saveLabel;

  @override
  State<PdfPreview> createState() => _PdfPreviewState();
}

class _PdfPreviewState extends State<PdfPreview> {
  late Watermark? watermark = widget.marks.watermark;
  late final signatures = Map<int, HandSignature>.of(widget.marks.signatures);
  late final ocr = Map<int, List<OcrLine>>.of(widget.ocr);
  ui.Image? image;
  int page = 0, generation = 0;
  bool loading = true, failed = false, recognizing = false, editing = false;

  @override
  void initState() {
    super.initState();
    load(widget.initialPage);
  }

  @override
  void dispose() {
    image?.dispose();
    super.dispose();
  }

  Future<void> load(int index) async {
    final request = ++generation;
    setState(() {
      page = index;
      loading = true;
      failed = false;
      editing = false;
    });
    try {
      final next = await decodePageImage(await widget.loadPage(index, 1050));
      if (!mounted || request != generation) {
        next.dispose();
        return;
      }
      final old = image;
      setState(() {
        image = next;
        loading = false;
      });
      old?.dispose();
    } catch (_) {
      if (mounted && request == generation) {
        setState(() {
          loading = false;
          failed = true;
        });
      }
    }
  }

  void save() => Navigator.pop(context, (
    marks: PageMarks(watermark: watermark, signatures: signatures),
    ocr: ocr,
  ));

  Future<void> sign() async {
    final mark = await showDialog<HandSignature>(
      context: context,
      builder: (_) => const _SignatureDialog(),
    );
    if (!mounted || mark == null) return;
    setState(() {
      signatures[page] = mark.place(paperSize(widget.paper, image!));
      editing = true;
    });
  }

  Future<void> editWatermark() async {
    final value = await showDialog<Watermark>(
      context: context,
      builder: (_) => _WatermarkDialog(initial: watermark, page: page),
    );
    if (mounted && value != null) {
      setState(() => watermark = value.text.isEmpty ? null : value);
    }
  }

  Future<void> recognize() async {
    if (recognizing) return;
    final index = page;
    setState(() => recognizing = true);
    try {
      if (!ocr.containsKey(index) && !await confirmOcrUpload(context)) return;
      if (!mounted) return;
      final lines = ocr[index] ?? await widget.onRecognize!(index);
      if (!mounted) return;
      final result = await screen<List<OcrLine>>(
        context,
        OcrReview(initial: lines),
      );
      if (mounted && result != null) setState(() => ocr[index] = result);
    } catch (failure) {
      if (mounted) notice(context, ocrError(failure));
    } finally {
      if (mounted) setState(() => recognizing = false);
    }
  }

  void placeSignature(Size size, Offset center) {
    final signature = signatures[page];
    if (signature != null) {
      setState(() => signatures[page] = signature.place(size, at: center));
    }
  }

  Widget preview() {
    if (loading) return const Center(child: CircularProgressIndicator());
    if (failed) {
      return StatePanel(
        icon: Icons.broken_image_outlined,
        title: 'Không thể xem trang',
        message: 'Thử dựng lại ảnh xem trước.',
        action: OutlinedButton(
          onPressed: () => load(page),
          child: const Text('Thử lại'),
        ),
      );
    }
    final source = image!;
    final format = paperSize(widget.paper, source);
    final mark = signatures[page];
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: AspectRatio(
          aspectRatio: format.aspectRatio,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final size = constraints.biggest;
              final area = mark?.rect(size);
              return DecoratedBox(
                decoration: const BoxDecoration(
                  boxShadow: [
                    BoxShadow(
                      color: Color(0x26192d29),
                      blurRadius: 16,
                      offset: Offset(0, 5),
                    ),
                  ],
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    GestureDetector(
                      excludeFromSemantics: true,
                      onTapUp: !editing || mark == null
                          ? null
                          : (event) {
                              placeSignature(
                                size,
                                Offset(
                                  event.localPosition.dx / size.width,
                                  event.localPosition.dy / size.height,
                                ),
                              );
                            },
                      child: RepaintBoundary(
                        child: CustomPaint(
                          painter: PdfPagePainter(
                            source,
                            widget.paper,
                            watermark?.page == null || watermark?.page == page
                                ? watermark
                                : null,
                            mark,
                            fullBleed: widget.fullBleed,
                            selected: editing,
                          ),
                        ),
                      ),
                    ),
                    if (mark != null && area != null)
                      Positioned.fromRect(
                        rect: area,
                        child: Semantics(
                          label: 'Chữ ký ở trang ${page + 1}',
                          hint:
                              'Có thể di chuyển bằng phím mũi tên khi được chọn',
                          button: true,
                          child: Focus(
                            onKeyEvent: (_, event) {
                              if (event is KeyUpEvent) {
                                return KeyEventResult.ignored;
                              }
                              final delta = switch (event.logicalKey) {
                                LogicalKeyboardKey.arrowLeft => const Offset(
                                  -.025,
                                  0,
                                ),
                                LogicalKeyboardKey.arrowRight => const Offset(
                                  .025,
                                  0,
                                ),
                                LogicalKeyboardKey.arrowUp => const Offset(
                                  0,
                                  -.025,
                                ),
                                LogicalKeyboardKey.arrowDown => const Offset(
                                  0,
                                  .025,
                                ),
                                _ => null,
                              };
                              if (delta == null) return KeyEventResult.ignored;
                              placeSignature(
                                size,
                                signatures[page]!.center + delta,
                              );
                              return KeyEventResult.handled;
                            },
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () => setState(() => editing = !editing),
                              onPanStart: (_) => setState(() => editing = true),
                              onPanUpdate: (event) {
                                final current = signatures[page]!;
                                final shift = Offset(
                                  event.delta.dx / size.width,
                                  event.delta.dy / size.height,
                                );
                                setState(
                                  () => signatures[page] = current.place(
                                    size,
                                    at: current.center + shift,
                                  ),
                                );
                              },
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ready = !loading && !failed && !recognizing;
    final mark = signatures[page];
    final colors = Theme.of(context).colorScheme;
    final actionStyle = OutlinedButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: 9),
    );
    return Scaffold(
      appBar: AppBar(title: const Text('Xem trước PDF')),
      body: Column(
        children: [
          if (recognizing) const LinearProgressIndicator(),
          Expanded(
            child: ColoredBox(
              color: colors.surfaceContainerHigh,
              child: preview(),
            ),
          ),
          if (editing && mark != null && ready)
            Row(
              children: [
                const SizedBox(width: 12),
                Expanded(
                  child: Slider(
                    label: 'Kích thước chữ ký',
                    min: .08,
                    max: .55,
                    value: mark.width.clamp(.08, .55),
                    onChanged: (size) => setState(
                      () => signatures[page] = mark.place(
                        paperSize(widget.paper, image!),
                        scale: size,
                      ),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Xóa chữ ký',
                  onPressed: () => setState(() {
                    signatures.remove(page);
                    editing = false;
                  }),
                  icon: const Icon(Icons.delete_outline),
                ),
                IconButton(
                  tooltip: 'Xong chỉnh vị trí',
                  onPressed: () => setState(() => editing = false),
                  icon: const Icon(Icons.check),
                ),
              ],
            ),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                tooltip: 'Trang trước',
                onPressed: page > 0 && !recognizing
                    ? () => load(page - 1)
                    : null,
                icon: const Icon(Icons.chevron_left),
              ),
              Text(
                'Trang ${page + 1} / ${widget.pageCount}',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              IconButton(
                tooltip: 'Trang sau',
                onPressed: page + 1 < widget.pageCount && !recognizing
                    ? () => load(page + 1)
                    : null,
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  style: actionStyle,
                  onPressed: !ready
                      ? null
                      : mark != null
                      ? () => setState(() => editing = !editing)
                      : sign,
                  icon: const Icon(Icons.draw_outlined),
                  label: Text(mark == null ? 'Ký tay' : 'Sửa chữ ký'),
                ),
                OutlinedButton.icon(
                  style: actionStyle,
                  onPressed: ready ? editWatermark : null,
                  icon: const Icon(Icons.layers_outlined),
                  label: const Text('Watermark'),
                ),
                if (ocrAvailable && widget.onRecognize != null)
                  OutlinedButton.icon(
                    style: actionStyle,
                    onPressed: ready ? recognize : null,
                    icon: const Icon(Icons.text_fields),
                    label: const Text('Đọc chữ'),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 8),
        ],
      ),
      bottomNavigationBar: CommandBar(
        child: FilledButton.icon(
          onPressed: recognizing ? null : save,
          icon: const Icon(Icons.check),
          label: Text(widget.saveLabel),
        ),
      ),
    );
  }
}

class _SignatureDialog extends StatefulWidget {
  const _SignatureDialog();
  @override
  State<_SignatureDialog> createState() => _SignatureDialogState();
}

class _SignatureDialogState extends State<_SignatureDialog> {
  final strokes = <List<Offset>>[];
  final revision = ValueNotifier<int>(0);
  Size area = Size.zero;
  int count = 0;
  bool drawing = false;

  @override
  void dispose() {
    revision.dispose();
    super.dispose();
  }

  Offset point(Offset p) =>
      Offset((p.dx / area.width).clamp(0, 1), (p.dy / area.height).clamp(0, 1));

  void start(Offset p) {
    drawing = strokes.length < 100 && count < 4096;
    if (!drawing) return;
    setState(() {
      strokes.add([point(p)]);
      count++;
      revision.value++;
    });
  }

  void update(Offset p) {
    if (!drawing || strokes.isEmpty || count >= 4096) return;
    final next = point(p);
    if ((next - strokes.last.last).distance < .002) return;
    strokes.last.add(next);
    count++;
    revision.value++;
  }

  void use() {
    double left = 1, top = 1, right = 0, bottom = 0;
    for (final p in strokes.expand((stroke) => stroke)) {
      left = math.min(left, p.dx);
      right = math.max(right, p.dx);
      top = math.min(top, p.dy);
      bottom = math.max(bottom, p.dy);
    }
    final w = right - left;
    final h = bottom - top;
    if (w * area.width < 10 || h * area.height < 3) {
      notice(context, 'Vẽ chữ ký rõ hơn để đặt lên trang.');
      return;
    }
    final trimmed = <List<Offset>>[
      for (final stroke in strokes)
        [for (final p in stroke) Offset((p.dx - left) / w, (p.dy - top) / h)],
    ];
    final aspect = (w * area.width / (h * area.height)).clamp(.65, 6.0);
    Navigator.pop(
      context,
      HandSignature(trimmed, aspect, const Offset(.73, .80), .28),
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const DialogHeading('Vẽ chữ ký', icon: Icons.draw_outlined),
    content: SizedBox(
      width: 420,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: 145,
            child: LayoutBuilder(
              builder: (_, constraints) {
                area = constraints.biggest;
                return ClipRRect(
                  borderRadius: fieldRadius,
                  child: ColoredBox(
                    color: mist,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onPanDown: (event) => start(event.localPosition),
                      onPanUpdate: (event) => update(event.localPosition),
                      onPanEnd: (_) => drawing = false,
                      onPanCancel: () => drawing = false,
                      child: CustomPaint(
                        painter: _SignaturePad(strokes, revision),
                        child: const SizedBox.expand(),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          Wrap(
            spacing: 8,
            children: [
              TextButton(
                onPressed: strokes.isEmpty
                    ? null
                    : () => setState(() {
                        count -= strokes.removeLast().length;
                        revision.value++;
                      }),
                child: const Text('Hoàn tác'),
              ),
              TextButton(
                onPressed: strokes.isEmpty
                    ? null
                    : () => setState(() {
                        strokes.clear();
                        count = 0;
                        revision.value++;
                      }),
                child: const Text('Xóa nét'),
              ),
            ],
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Hủy'),
      ),
      FilledButton(
        onPressed: strokes.isEmpty ? null : use,
        child: const Text('Dùng chữ ký'),
      ),
    ],
  );
}

class _SignaturePad extends CustomPainter {
  _SignaturePad(this.strokes, Listenable changes) : super(repaint: changes);
  final List<List<Offset>> strokes;
  @override
  void paint(Canvas canvas, Size size) {
    final baseline = size.height * .78;
    canvas.drawLine(
      Offset(16, baseline),
      Offset(size.width - 16, baseline),
      Paint()
        ..color = line
        ..strokeWidth = 1,
    );
    drawSignature(canvas, strokes, Offset.zero & size, 2.4);
  }

  @override
  bool shouldRepaint(_SignaturePad old) => false;
}

class _WatermarkDialog extends StatefulWidget {
  const _WatermarkDialog({required this.initial, required this.page});
  final Watermark? initial;
  final int page;
  @override
  State<_WatermarkDialog> createState() => _WatermarkDialogState();
}

class _WatermarkDialogState extends State<_WatermarkDialog> {
  late final text = TextEditingController(
    text: widget.initial?.text ?? 'BẢN NHÁP',
  );
  late int scope = widget.initial?.page ?? -1;
  late double opacity = widget.initial?.opacity ?? .20;
  final form = GlobalKey<FormState>();
  static final invalid = RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]');

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const DialogHeading('Watermark', icon: Icons.layers_outlined),
    content: Form(
      key: form,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextFormField(
            controller: text,
            maxLength: 48,
            decoration: const InputDecoration(labelText: 'Nội dung'),
            validator: (value) =>
                value == null || value.trim().isEmpty || invalid.hasMatch(value)
                ? 'Nhập chữ trên một dòng.'
                : null,
          ),
          Wrap(
            spacing: 6,
            children: [
              for (final label in ['BẢN NHÁP', 'BẢN SAO', 'MẬT'])
                ActionChip(
                  label: Text(label),
                  onPressed: () => text.text = label,
                ),
            ],
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<int>(
            initialValue: scope,
            decoration: const InputDecoration(labelText: 'Áp dụng cho'),
            items: [
              const DropdownMenuItem(value: -1, child: Text('Tất cả trang')),
              if (widget.initial?.page case final int original?
                  when original != widget.page)
                DropdownMenuItem(
                  value: original,
                  child: Text('Trang ${original + 1}'),
                ),
              DropdownMenuItem(
                value: widget.page,
                child: Text('Trang ${widget.page + 1}'),
              ),
            ],
            onChanged: (value) => setState(() => scope = value ?? -1),
          ),
          const SizedBox(height: 12),
          Text('Độ mờ · ${(opacity * 100).round()}%'),
          Slider(
            value: opacity,
            min: .08,
            max: .45,
            onChanged: (value) => setState(() => opacity = value),
          ),
          Panel(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: SizedBox(
              width: double.infinity,
              height: 68,
              child: Center(
                child: ClipRect(
                  child: ValueListenableBuilder(
                    valueListenable: text,
                    builder: (_, value, _) => Text(
                      value.text,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w900,
                        color: const Color(
                          0xff364152,
                        ).withValues(alpha: opacity),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    ),
    actions: [
      if (widget.initial != null)
        TextButton(
          onPressed: () => Navigator.pop(context, const Watermark('', 0, null)),
          child: const Text('Gỡ'),
        ),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Hủy'),
      ),
      FilledButton(
        onPressed: () {
          if (form.currentState!.validate()) {
            Navigator.pop(
              context,
              Watermark(text.text.trim(), opacity, scope < 0 ? null : scope),
            );
          }
        },
        child: const Text('Áp dụng'),
      ),
    ],
  );
}
