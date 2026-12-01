import 'dart:async';
import 'dart:collection';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import 'camera_screen.dart';
import 'common.dart';
import 'design_preview.dart' show UploadPreview;
import 'library.dart';
import 'export_storage.dart';
import 'online/documents.dart';
import 'ocr.dart';
import 'pdf_canvas.dart';
import 'pdf_export.dart';
import 'pdf_preview.dart';
import 'scan_data.dart';
import 'text_export.dart';

enum ScanSource { camera, gallery, sample }

const maxPages = 50;

Future<List<ScanPage>> choosePages(
  BuildContext context, {
  bool allowSample = false,
  int room = maxPages,
  ScanSource? preferredSource,
  void Function(List<ScanPage>)? onCaptured,
}) async {
  if (room <= 0) {
    notice(context, 'Mỗi tài liệu tối đa 50 trang.');
    return [];
  }
  final source =
      preferredSource ??
      await showModalBottomSheet<ScanSource>(
        context: context,
        builder: (ctx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: SectionTitle(
                  'Thêm tài liệu mới',
                  subtitle: 'Chọn cách đưa giấy tờ vào ScanPDF.',
                ),
              ),
              ListTile(
                leading: const IconBadge(Icons.camera_alt_outlined),
                title: const Text('Chụp bằng camera'),
                subtitle: const Text('Quét một hoặc nhiều trang'),
                onTap: () => Navigator.pop(ctx, ScanSource.camera),
              ),
              ListTile(
                leading: const IconBadge(Icons.photo_library_outlined),
                title: const Text('Chọn từ thư viện'),
                subtitle: const Text('Chọn một hoặc nhiều ảnh'),
                onTap: () => Navigator.pop(ctx, ScanSource.gallery),
              ),
              if (allowSample)
                ListTile(
                  leading: const IconBadge(Icons.description_outlined),
                  title: const Text('Dùng tài liệu mẫu'),
                  subtitle: const Text('Thử với 3 trang có sẵn'),
                  onTap: () => Navigator.pop(ctx, ScanSource.sample),
                ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      );
  if (source == null || !context.mounted) return [];
  try {
    if (source == ScanSource.camera) {
      final pages = await screen<List<ScanPage>>(
        context,
        CameraScreen(limit: room, onChanged: onCaptured),
      );
      return pages?.take(room).toList() ?? [];
    }
    if (source == ScanSource.sample) {
      return (await samplePages()).take(room).toList();
    }
    final selected = await ImagePicker().pickMultiImage(
      maxWidth: 2400,
      maxHeight: 2400,
      imageQuality: 95,
    );
    final pages = <ScanPage>[];
    var skipped = 0;
    for (final file in selected.take(room)) {
      try {
        pages.add(ScanPage(await normalizePhoto(await file.readAsBytes())));
        onCaptured?.call(List.of(pages));
      } catch (_) {
        skipped++;
      }
    }
    if (skipped > 0 && context.mounted) {
      notice(context, 'Không thể mở $skipped ảnh đã chọn.');
    }
    return pages;
  } catch (_) {
    if (context.mounted) {
      notice(context, 'Không thể thêm ảnh. Vui lòng thử lại.');
    }
    return [];
  }
}

enum _PageAction { crop, edit, left, right, delete }

class PagesScreen extends StatefulWidget {
  const PagesScreen({
    super.key,
    required this.store,
    required this.owner,
    required this.initial,
    this.card = false,
    this.trackDraft = true,
    this.returnPages = false,
    this.pageLimit = maxPages,
  });
  final bool card, trackDraft, returnPages;
  final int pageLimit;
  final ScanStore store;
  final String owner;
  final List<ScanPage> initial;
  @override
  State<PagesScreen> createState() => _PagesScreenState();
}

class _PagesScreenState extends State<PagesScreen> {
  int get limit => widget.card ? 2 : widget.pageLimit;
  late final pages = widget.initial.take(limit).toList();
  bool loading = false, saved = false, draftError = false;

  @override
  void initState() {
    super.initState();
    if (pages.isNotEmpty) persist(pages);
  }

  void persist(List<ScanPage> snapshot) {
    if (!widget.trackDraft) return;
    unawaited(
      widget.store.drafts
          .write(widget.owner, snapshot, card: widget.card)
          .then(
            (_) {
              if (mounted && draftError) setState(() => draftError = false);
            },
            onError: (Object _, StackTrace _) {
              if (mounted && !draftError) setState(() => draftError = true);
            },
          ),
    );
  }

  void update(VoidCallback change) {
    setState(change);
    persist(pages);
  }

  Future<void> discard() async {
    if (!await confirm(
          context,
          title: 'Xóa bản nháp?',
          detail: 'Các trang chưa xuất sẽ được xóa khỏi bản nháp.',
          accept: 'Xóa bản nháp',
          destructive: true,
        ) ||
        !mounted) {
      return;
    }
    try {
      await widget.store.drafts.write(widget.owner, const []);
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) notice(context, 'Không thể xóa bản nháp.');
    }
  }

  Future<void> add() async {
    if (loading) return;
    setState(() => loading = true);
    final added = await choosePages(
      context,
      room: limit - pages.length,
      onCaptured: (captured) => persist([...pages, ...captured]),
    );
    if (mounted) {
      update(() {
        pages.addAll(added);
        loading = false;
      });
    }
  }

  Future<void> action(int i, _PageAction action) async {
    switch (action) {
      case _PageAction.crop:
        final result = await screen<ScanPage>(
          context,
          CropScreen(page: pages[i], index: i, count: pages.length),
        );
        if (result != null && mounted) update(() => pages[i] = result);
      case _PageAction.edit:
        final result = await screen<ScanPage>(
          context,
          FilterScreen(
            page: pages[i],
            index: i,
            count: pages.length,
            onBatch: (filter) => update(() {
              for (var j = 0; j < pages.length; j++) {
                if (j == i) continue;
                pages[j] = pages[j].copyWith(
                  tone: filter.tone,
                  brightness: filter.brightness,
                  contrast: filter.contrast,
                );
              }
            }),
          ),
        );
        if (result != null && mounted) update(() => pages[i] = result);
      case _PageAction.left:
        move(i, i - 1);
      case _PageAction.right:
        move(i, i + 1);
      case _PageAction.delete:
        if (await confirm(
              context,
              title: 'Xóa trang ${i + 1}?',
              detail: 'Trang này sẽ không có trong PDF.',
              accept: 'Xóa trang',
              destructive: true,
            ) &&
            mounted) {
          update(() => pages.removeAt(i));
        }
    }
  }

  void move(int from, int to) {
    if (from != to &&
        from >= 0 &&
        from < pages.length &&
        to >= 0 &&
        to < pages.length) {
      update(() => pages.insert(to, pages.removeAt(from)));
    }
  }

  Future<void> export() async {
    if (loading || pages.isEmpty || (widget.card && pages.length != 2)) return;
    if (widget.returnPages) {
      Navigator.pop(context, List<ScanPage>.of(pages));
      return;
    }
    setState(() => loading = true);
    try {
      final output = widget.card
          ? [await makeCardSheet(pages[0], pages[1])]
          : List<ScanPage>.of(pages);
      if (!mounted) return;
      final done = await screen<bool>(
        context,
        ExportScreen(
          store: widget.store,
          owner: widget.owner,
          pages: output,
          card: widget.card,
        ),
      );
      if (done == true && mounted) {
        try {
          if (widget.trackDraft) {
            await widget.store.drafts.write(widget.owner, const []);
          }
        } catch (_) {
          if (mounted) {
            notice(context, 'PDF đã lưu. Bản nháp vẫn còn trên máy.');
          }
        }
        if (mounted) {
          saved = true;
          Navigator.pop(context);
        }
      }
    } catch (_) {
      if (mounted) notice(context, 'Không thể chuẩn bị trang để xuất.');
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> exportText() async {
    final session = accountSession(context, widget.owner);
    if (session == null) {
      notice(context, 'Đăng nhập và kết nối mạng để nhận dạng chữ.');
      return;
    }
    final source = List.of(pages);
    await screen<void>(
      context,
      TextExportScreen(
        pageCount: source.length,
        loadPage: (index, {required maxSide, required quality}) =>
            renderPage(source[index], maxSide: maxSide, quality: quality),
        session: session,
        store: widget.store,
        owner: widget.owner,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: saved || !loading,
    child: Scaffold(
      appBar: AppBar(
        title: Text(widget.card ? 'Quét CCCD' : 'Sắp xếp trang'),
        actions: [
          if (widget.trackDraft && pages.isNotEmpty)
            IconButton(
              tooltip: 'Xóa bản nháp',
              onPressed: loading ? null : discard,
              icon: const Icon(Icons.delete_sweep_outlined),
            ),
        ],
      ),
      body: Column(
        children: [
          if (loading) const LinearProgressIndicator(),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
            child: Row(
              children: [
                Expanded(
                  child: SectionTitle(
                    widget.card ? 'Hai mặt trên một trang A4' : 'Tài liệu mới',
                    subtitle: widget.card
                        ? '${pages.length}/2 mặt • Mặt trước đặt đầu tiên'
                        : '${pages.length} trang • ${widget.trackDraft ? 'Lưu nháp trên máy' : 'Xem trước khi lưu'}',
                  ),
                ),
                IconButton.filledTonal(
                  tooltip: 'Thêm trang',
                  onPressed: loading || pages.length >= limit ? null : add,
                  icon: const Icon(Icons.add),
                ),
              ],
            ),
          ),
          if (draftError)
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: InfoStrip(
                icon: Icons.warning_amber,
                error: true,
                text: 'Chưa thể lưu bản nháp. Kiểm tra dung lượng thiết bị.',
              ),
            ),
          if (pages.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text(
                      widget.card
                          ? 'Cắt sát viền từng mặt trước khi xuất.'
                          : 'Chạm giữ và kéo ảnh để đổi thứ tự.',
                      style: const TextStyle(color: muted),
                    ),
                  ),
                  Wrap(
                    spacing: 8,
                    children: [
                      TextButton.icon(
                        icon: const Icon(Icons.rotate_right),
                        label: const Text('Xoay tất cả'),
                        onPressed: () => update(() {
                          for (var i = 0; i < pages.length; i++) {
                            pages[i] = pages[i].copyWith(
                              turns: pages[i].turns + 1,
                            );
                          }
                        }),
                      ),
                      TextButton.icon(
                        icon: const Icon(Icons.tune),
                        label: const Text('Bộ lọc màu'),
                        onPressed: () => action(0, _PageAction.edit),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          Expanded(
            child: pages.isEmpty
                ? StatePanel(
                    icon: Icons.note_add_outlined,
                    title: 'Chưa có trang nào',
                    message: 'Thêm ảnh để bắt đầu tạo PDF.',
                    action: OutlinedButton(
                      onPressed: loading ? null : add,
                      child: const Text('Thêm trang'),
                    ),
                  )
                : GridView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    gridDelegate:
                        const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 226,
                          mainAxisExtent: 238,
                          crossAxisSpacing: 12,
                          mainAxisSpacing: 12,
                        ),
                    itemCount: pages.length + 1,
                    itemBuilder: (context, i) {
                      if (i == pages.length) {
                        return OutlinedButton(
                          onPressed: loading ? null : add,
                          child: const Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.add),
                              SizedBox(height: 8),
                              Text('Thêm trang'),
                            ],
                          ),
                        );
                      }
                      final page = pages[i];
                      return DragTarget<int>(
                        onWillAcceptWithDetails: (d) => d.data != i,
                        onAcceptWithDetails: (d) => move(d.data, i),
                        builder: (context, candidates, _) =>
                            LongPressDraggable<int>(
                              data: i,
                              feedback: Material(
                                color: Colors.transparent,
                                child: SizedBox(
                                  width: 122,
                                  height: 150,
                                  child: Image.memory(
                                    page.bytes,
                                    fit: BoxFit.contain,
                                  ),
                                ),
                              ),
                              childWhenDragging: const DecoratedBox(
                                decoration: BoxDecoration(color: mist),
                              ),
                              child: Panel(
                                padding: EdgeInsets.zero,
                                borderColor: candidates.isNotEmpty
                                    ? accent
                                    : line,
                                child: Column(
                                  children: [
                                    Expanded(
                                      child: InkWell(
                                        onTap: () =>
                                            action(i, _PageAction.crop),
                                        child: SizedBox.expand(
                                          child: Padding(
                                            padding: const EdgeInsets.all(8),
                                            child: PageThumbnail(page: page),
                                          ),
                                        ),
                                      ),
                                    ),
                                    const Divider(height: 1),
                                    Padding(
                                      padding: const EdgeInsets.only(left: 10),
                                      child: Row(
                                        children: [
                                          Expanded(
                                            child: Text(
                                              'Trang ${i + 1}',
                                              style: const TextStyle(
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                          ),
                                          IconButton(
                                            tooltip: 'Chỉnh ảnh trang ${i + 1}',
                                            onPressed: () =>
                                                action(i, _PageAction.edit),
                                            icon: const Icon(
                                              Icons.tune,
                                              size: 19,
                                            ),
                                          ),
                                          PopupMenuButton<_PageAction>(
                                            tooltip: 'Tùy chọn trang ${i + 1}',
                                            onSelected: (a) => action(i, a),
                                            itemBuilder: (_) => [
                                              const PopupMenuItem(
                                                value: _PageAction.crop,
                                                child: Text('Cắt viền'),
                                              ),
                                              const PopupMenuItem(
                                                value: _PageAction.edit,
                                                child: Text('Chỉnh ảnh'),
                                              ),
                                              if (i > 0)
                                                const PopupMenuItem(
                                                  value: _PageAction.left,
                                                  child: Text(
                                                    'Di chuyển về trước',
                                                  ),
                                                ),
                                              if (i + 1 < pages.length)
                                                const PopupMenuItem(
                                                  value: _PageAction.right,
                                                  child: Text(
                                                    'Di chuyển về sau',
                                                  ),
                                                ),
                                              const PopupMenuItem(
                                                value: _PageAction.delete,
                                                child: Text('Xóa trang'),
                                              ),
                                            ],
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                      );
                    },
                  ),
          ),
        ],
      ),
      bottomNavigationBar: CommandBar(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (ocrAvailable &&
                !widget.card &&
                !widget.returnPages &&
                pages.isNotEmpty)
              TextButton.icon(
                onPressed: loading ? null : exportText,
                icon: const Icon(Icons.text_fields),
                label: const Text('Xuất văn bản từ ảnh'),
              ),
            FilledButton.icon(
              onPressed:
                  pages.isEmpty || loading || (widget.card && pages.length != 2)
                  ? null
                  : export,
              icon: const Icon(Icons.picture_as_pdf_outlined),
              label: Text(
                widget.returnPages
                    ? 'Chèn ${pages.length} trang'
                    : 'Xuất PDF (${pages.length} trang)',
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class PageThumbnail extends StatefulWidget {
  const PageThumbnail({super.key, required this.page});
  final ScanPage page;
  @override
  State<PageThumbnail> createState() => _PageThumbnailState();
}

class _Limiter {
  final _waiting = Queue<Completer<void>>();
  int _running = 0;

  Future<T> run<T>(Future<T> Function() task) async {
    if (_running < 2) {
      _running++;
    } else {
      final turn = Completer<void>();
      _waiting.addLast(turn);
      await turn.future;
    }
    try {
      return await task();
    } finally {
      if (_waiting.isEmpty) {
        _running--;
      } else {
        _waiting.removeFirst().complete();
      }
    }
  }
}

class _PageThumbnailState extends State<PageThumbnail> {
  static final _limiter = _Limiter();
  static final _sources = Expando<Future<Uint8List>>();
  late Future<Uint8List> preview = _render(widget.page);

  Future<Uint8List> _render(ScanPage page) => _limiter.run(() async {
    final source = await (_sources[page.bytes] ??= smallScanSource(page.bytes));
    return renderPage(page.withBytes(source), maxSide: 300);
  });

  @override
  void didUpdateWidget(PageThumbnail old) {
    super.didUpdateWidget(old);
    if (old.page != widget.page) {
      preview = _render(widget.page);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List>(
    future: preview,
    builder: (_, s) => Image.memory(
      s.data ?? widget.page.bytes,
      fit: BoxFit.contain,
      cacheWidth: 320,
      gaplessPlayback: true,
    ),
  );
}

class CropScreen extends StatefulWidget {
  const CropScreen({
    super.key,
    required this.page,
    required this.index,
    required this.count,
  });
  final ScanPage page;
  final int index, count;
  @override
  State<CropScreen> createState() => _CropScreenState();
}

class _CropScreenState extends State<CropScreen> {
  late List<Offset> corners = List.of(widget.page.corners);
  late final aspect = _aspect();
  bool busy = false, changed = false;
  int rotation = 0;

  List<Offset> rotateCorners(List<Offset> points, int steps) {
    var rotated = points;
    for (var i = 0; i < steps % 4; i++) {
      rotated = [
        for (final index in [3, 0, 1, 2])
          Offset(1 - rotated[index].dy, rotated[index].dx),
      ];
    }
    return rotated;
  }

  Future<double> _aspect() async {
    final codec = await ui.instantiateImageCodec(widget.page.bytes);
    final frame = await codec.getNextFrame();
    final ratio = frame.image.width / frame.image.height;
    frame.image.dispose();
    codec.dispose();
    return ratio;
  }

  Future<void> detect() async {
    setState(() => busy = true);
    try {
      final result = await detectPaper(widget.page.bytes);
      if (!mounted) return;
      if (result == null) {
        notice(
          context,
          'Không tìm thấy mép giấy. Kéo 4 góc để chọn vùng tài liệu.',
        );
      } else {
        setState(() {
          corners = rotateCorners(result, rotation);
          changed = true;
        });
      }
    } catch (_) {
      if (mounted) {
        notice(context, 'Không thể tự nhận diện. Bạn vẫn có thể chỉnh tay.');
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !changed,
    onPopInvokedWithResult: (didPop, _) async {
      if (didPop) return;
      if (await confirm(
            context,
            title: 'Bỏ vùng cắt vừa chỉnh?',
            detail: 'Trang sẽ giữ vùng cắt trước đó.',
            accept: 'Bỏ thay đổi',
            cancel: 'Chỉnh tiếp',
          ) &&
          context.mounted) {
        Navigator.pop(context);
      }
    },
    child: Scaffold(
      backgroundColor: mist,
      appBar: AppBar(
        title: const Text('Cắt viền & nắn góc'),
        actions: [
          IconButton(
            tooltip: 'Xoay 90 độ',
            icon: const Icon(Icons.rotate_right),
            onPressed: busy
                ? null
                : () => setState(() {
                    corners = rotateCorners(corners, 1);
                    rotation = (rotation + 1) % 4;
                    changed = true;
                  }),
          ),
          IconButton(
            tooltip: 'Đặt lại vùng cắt',
            onPressed: busy
                ? null
                : () => setState(() {
                    corners = List.of(fullCorners);
                    rotation = 0;
                    changed = true;
                  }),
            icon: const Icon(Icons.restart_alt),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              'Trang ${widget.index + 1} / ${widget.count} • Kéo 4 góc để chỉnh',
              style: const TextStyle(color: muted),
              textAlign: TextAlign.center,
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: FutureBuilder<double>(
                future: aspect,
                builder: (context, s) {
                  if (s.hasError) {
                    return const StatePanel(
                      icon: Icons.broken_image_outlined,
                      title: 'Không mở được ảnh',
                      message: 'Quay lại và chọn ảnh khác.',
                    );
                  }
                  if (!s.hasData) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  return Center(
                    child: AspectRatio(
                      aspectRatio: rotation.isOdd ? 1 / s.data! : s.data!,
                      child: LayoutBuilder(
                        builder: (context, box) {
                          final size = box.biggest;
                          return Stack(
                            clipBehavior: Clip.none,
                            children: [
                              Positioned.fill(
                                child: RotatedBox(
                                  quarterTurns: rotation,
                                  child: Image.memory(
                                    widget.page.bytes,
                                    fit: BoxFit.fill,
                                  ),
                                ),
                              ),
                              Positioned.fill(
                                child: IgnorePointer(
                                  child: CustomPaint(
                                    painter: _CropOverlay(corners),
                                  ),
                                ),
                              ),
                              for (var i = 0; i < 4; i++)
                                Positioned(
                                  left: corners[i].dx * size.width - 24,
                                  top: corners[i].dy * size.height - 24,
                                  width: 48,
                                  height: 48,
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onPanUpdate: (detail) {
                                      if (busy) return;
                                      final current = corners[i];
                                      final next = List<Offset>.of(corners)
                                        ..[i] = Offset(
                                          (current.dx +
                                                  detail.delta.dx / size.width)
                                              .clamp(0.0, 1.0),
                                          (current.dy +
                                                  detail.delta.dy / size.height)
                                              .clamp(0.0, 1.0),
                                        );
                                      if (validCorners(next)) {
                                        setState(() {
                                          corners = next;
                                          changed = true;
                                        });
                                      }
                                    },
                                    child: Center(
                                      child: Container(
                                        width: 16,
                                        height: 16,
                                        decoration: BoxDecoration(
                                          color: accent,
                                          shape: BoxShape.circle,
                                          border: Border.all(
                                            color: Colors.white,
                                            width: 2,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          );
                        },
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
      bottomNavigationBar: CommandBar(
        child: Row(
          children: [
            OutlinedButton.icon(
              onPressed: busy ? null : detect,
              icon: const Icon(Icons.auto_awesome),
              label: Text(busy ? 'Đang dò…' : 'Tự động'),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton(
                onPressed: busy
                    ? null
                    : () => Navigator.pop(
                        context,
                        widget.page.copyWith(
                          corners: rotateCorners(
                            List.of(corners),
                            4 - rotation,
                          ),
                          turns: widget.page.turns + rotation,
                        ),
                      ),
                child: const Text('Áp dụng'),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _CropOverlay extends CustomPainter {
  const _CropOverlay(this.points);
  final List<Offset> points;
  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..addPolygon(
        points
            .map((p) => Offset(p.dx * size.width, p.dy * size.height))
            .toList(),
        true,
      );
    final mask = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addPath(path, Offset.zero);
    canvas.drawPath(mask, Paint()..color = ink.withValues(alpha: .54));
    canvas.drawPath(
      path,
      Paint()
        ..color = Colors.white
        ..strokeWidth = 4
        ..style = PaintingStyle.stroke,
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = accent
        ..strokeWidth = 2
        ..style = PaintingStyle.stroke,
    );
  }

  @override
  bool shouldRepaint(_CropOverlay old) => !identical(points, old.points);
}

class FilterScreen extends StatefulWidget {
  const FilterScreen({
    super.key,
    required this.page,
    required this.index,
    required this.count,
    this.onBatch,
  });
  final ScanPage page;
  final int index, count;
  final ValueChanged<ScanPage>? onBatch;
  @override
  State<FilterScreen> createState() => _FilterScreenState();
}

class _FilterScreenState extends State<FilterScreen> {
  late ScanPage page = widget.page;
  late Future<Uint8List> preview = renderPage(page, maxSide: 900);
  Timer? debounce;
  bool applyAll = false;
  @override
  void dispose() {
    debounce?.cancel();
    super.dispose();
  }

  void update(ScanPage value) {
    setState(() => page = value);
    debounce?.cancel();
    debounce = Timer(const Duration(milliseconds: 150), () {
      if (mounted) setState(() => preview = renderPage(page, maxSide: 900));
    });
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: identical(page, widget.page),
    onPopInvokedWithResult: (didPop, _) async {
      if (didPop) return;
      if (await confirm(
            context,
            title: 'Bỏ thay đổi chưa áp dụng?',
            detail: 'Ảnh trước khi chỉnh sẽ được giữ nguyên.',
            accept: 'Bỏ thay đổi',
            cancel: 'Chỉnh tiếp',
          ) &&
          context.mounted) {
        Navigator.pop(context);
      }
    },
    child: Scaffold(
      appBar: AppBar(
        title: const Text('Chỉnh ảnh'),
        actions: [
          IconButton(
            tooltip: 'Xoay 90 độ',
            onPressed: () => update(page.copyWith(turns: page.turns + 1)),
            icon: const Icon(Icons.rotate_right),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(8),
            child: Text(
              'Trang ${widget.index + 1} / ${widget.count}',
              style: const TextStyle(color: muted),
            ),
          ),
          Expanded(
            child: ColoredBox(
              color: mist,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: FutureBuilder<Uint8List>(
                  future: preview,
                  builder: (_, s) {
                    if (s.hasError) {
                      return const StatePanel(
                        icon: Icons.broken_image_outlined,
                        title: 'Không thể xem trước',
                        message: 'Quay lại và chọn ảnh khác.',
                      );
                    }
                    return s.hasData
                        ? Center(
                            child: Image.memory(
                              s.data!,
                              fit: BoxFit.contain,
                              gaplessPlayback: true,
                            ),
                          )
                        : const Center(child: CircularProgressIndicator());
                  },
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Bộ lọc màu tối ưu',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                SizedBox(
                  height: 48,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    children: [
                      for (final value in Tone.values)
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: ChoiceChip(
                            label: Text(value.label),
                            selected: page.tone == value,
                            onSelected: (_) =>
                                update(page.copyWith(tone: value)),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  'Độ sáng   ${(page.brightness * 100).round()}%',
                  style: const TextStyle(color: muted),
                ),
                Slider(
                  value: page.brightness,
                  min: -1,
                  max: 1,
                  onChanged: (v) => update(page.copyWith(brightness: v)),
                ),
                Text(
                  'Độ tương phản   ${(page.contrast * 100).round()}%',
                  style: const TextStyle(color: muted),
                ),
                Slider(
                  value: page.contrast,
                  min: -1,
                  max: 1,
                  onChanged: (v) => update(page.copyWith(contrast: v)),
                ),
                if (widget.count > 1 && widget.onBatch != null)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: Text(
                      'Áp dụng bộ lọc cho tất cả ${widget.count} trang',
                    ),
                    value: applyAll,
                    onChanged: (value) => setState(() => applyAll = value),
                  ),
              ],
            ),
          ),
        ],
      ),
      bottomNavigationBar: CommandBar(
        child: Row(
          children: [
            OutlinedButton(
              onPressed: () => update(
                page.copyWith(
                  tone: Tone.color,
                  brightness: 0,
                  contrast: 0,
                  turns: 0,
                ),
              ),
              child: const Text('Đặt lại'),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton(
                onPressed: () {
                  if (applyAll) widget.onBatch?.call(page);
                  Navigator.pop(context, page);
                },
                child: const Text('Áp dụng'),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class ExportScreen extends StatefulWidget {
  const ExportScreen({
    super.key,
    required this.store,
    required this.owner,
    required this.pages,
    this.card = false,
  });
  final bool card;
  final ScanStore store;
  final String owner;
  final List<ScanPage> pages;
  @override
  State<ExportScreen> createState() => _ExportScreenState();
}

class _ExportScreenState extends State<ExportScreen> {
  late final name = TextEditingController(
    text: widget.card
        ? 'Căn cước công dân'
        : 'Tài liệu ${DateTime.now().toIso8601String().substring(0, 10)}',
  );
  PageMarks marks = const PageMarks();
  final recognized = <int, List<OcrLine>>{};
  bool runOcr = false;
  int? limitMiB;
  int start = 0;
  late int end = widget.pages.length;
  int get count => end - start;
  final form = GlobalKey<FormState>();
  late bool high = widget.store.highQuality(widget.owner);
  PdfPaper paper = PdfPaper.a4;
  bool busy = false, compress = true, cancelling = false, writing = false;
  String? error;
  int progress = 0;
  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  Future<void> preview() async {
    final session = accountSession(context, widget.owner);
    final result =
        await screen<({PageMarks marks, Map<int, List<OcrLine>> ocr})>(
          context,
          PdfPreview(
            pageCount: widget.pages.length,
            loadPage: (index, maxSide) =>
                renderPage(widget.pages[index], maxSide: maxSide),
            paper: paper,
            marks: marks,
            fullBleed: widget.card,
            ocr: recognized,
            onRecognize: session == null
                ? null
                : (index) async => recognizeScan(
                    session,
                    await renderOcrScan(widget.pages[index]),
                  ),
          ),
        );
    if (result != null && mounted) {
      setState(() {
        marks = result.marks;
        recognized.addAll(result.ocr);
        if (result.ocr.values.any((lines) => lines.isNotEmpty)) runOcr = true;
      });
    }
  }

  Future<void> chooseRange() async {
    final result = await showDialog<(int, int)>(
      context: context,
      builder: (_) => _ExportRangeDialog(start + 1, end, widget.pages.length),
    );
    if (mounted && result != null) {
      setState(() {
        start = result.$1 - 1;
        end = result.$2;
        error = null;
      });
    }
  }

  Future<void> create() async {
    if (busy || !form.currentState!.validate()) return;
    final filename = bareName(name.text);
    final session = accountSession(context, widget.owner);
    setState(() {
      busy = true;
      error = null;
      progress = 0;
      cancelling = false;
      writing = false;
    });
    SavedScan doc;
    try {
      if (runOcr &&
          Iterable<int>.generate(
            count,
            (i) => start + i,
          ).any((index) => !recognized.containsKey(index))) {
        if (!await confirmOcrUpload(context, multiple: count > 1) || !mounted) {
          if (mounted) setState(() => busy = false);
          return;
        }
      }
      final output = await preparePdf(
        pages: widget.pages,
        paper: paper,
        marks: marks,
        recognized: recognized,
        high: high,
        compress: compress,
        fullBleed: widget.card,
        runOcr: runOcr,
        recognize: session == null
            ? null
            : (bytes) => recognizeScan(session, bytes),
        start: start,
        end: end,
        limitMiB: limitMiB,
        cancelled: (i) {
          if (!mounted || cancelling) return true;
          if (i != progress) setState(() => progress = i);
          return false;
        },
      );
      if (!mounted) return;
      if (output == null) {
        setState(() => busy = false);
        return;
      }
      setState(() => writing = true);
      doc = await widget.store.save(
        widget.owner,
        filename,
        output.images,
        output.pdf,
        paper: paper,
        searchable: output.searchable,
      );
    } on ExportTooLarge catch (failure) {
      if (mounted) {
        setState(() {
          busy = false;
          error =
              'Bản nén còn ${pdfSize(failure.actual)}, vượt $limitMiB MiB. Chọn ít trang hơn hoặc tăng giới hạn.';
        });
      }
      return;
    } catch (failure) {
      if (mounted) {
        setState(() {
          busy = false;
          error = writing
              ? 'Không thể lưu PDF trên máy. Kiểm tra dung lượng rồi thử lại.'
              : runOcr
              ? '${ocrError(failure)} Tắt OCR để lưu PDF dạng ảnh.'
              : 'Không thể tạo PDF. Kiểm tra các trang ảnh hoặc thử lại.';
        });
      }
      return;
    }
    if (!mounted) return;
    await screen<void>(
      context,
      SavedResult(store: widget.store, owner: widget.owner, doc: doc),
    );
    if (!mounted) return;
    if (count == widget.pages.length) {
      Navigator.pop(context, true);
    } else {
      setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !busy,
    child: Scaffold(
      appBar: AppBar(
        title: Text(
          busy ? '${bareName(name.text)}.pdf' : 'Xuất & lưu PDF',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        automaticallyImplyLeading: !busy,
        actions: [
          if (!busy)
            IconButton(
              tooltip: 'Đặt lại mặc định',
              icon: const Icon(Icons.restart_alt),
              onPressed: () => setState(() {
                paper = PdfPaper.a4;
                high = widget.store.highQuality(widget.owner);
                compress = true;
                limitMiB = null;
                start = 0;
                end = widget.pages.length;
              }),
            ),
        ],
      ),
      body: busy
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Panel(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const SectionTitle(
                        'Đang tạo PDF…',
                        subtitle:
                            'Vui lòng chờ trong khi ScanPDF xử lý tài liệu.',
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          Chip(label: Text(paper.label)),
                          Chip(
                            label: Text(high ? 'Chất lượng cao' : 'Tiêu chuẩn'),
                          ),
                          const Chip(label: Text('PDF dạng ảnh')),
                        ],
                      ),
                      const SizedBox(height: 18),
                      LinearProgressIndicator(
                        value: progress == count ? null : progress / count,
                      ),
                      const SizedBox(height: 10),
                      Text(
                        writing
                            ? 'Đang ghi tệp PDF…'
                            : progress == count
                            ? 'Đang ghép các trang…'
                            : 'Đã xử lý $progress / $count trang',
                      ),
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        icon: const Icon(Icons.close),
                        label: Text(cancelling ? 'Đang hủy…' : 'Hủy tạo'),
                        onPressed: cancelling || writing
                            ? null
                            : () => setState(() => cancelling = true),
                      ),
                    ],
                  ),
                ),
              ),
            )
          : Form(
              key: form,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  SectionTitle(
                    widget.card ? 'Bố cục CCCD' : 'Thiết lập xuất',
                    subtitle: 'Chọn khổ giấy, chất lượng và phạm vi trang.',
                  ),
                  const SizedBox(height: 14),
                  Panel(
                    color: accentWash,
                    child: Row(
                      children: [
                        const Icon(
                          Icons.picture_as_pdf_outlined,
                          color: accent,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            '$count trang  •  ${paper.label}  •  ${widget.card
                                ? 'Hai mặt CCCD'
                                : runOcr
                                ? 'Có nhận dạng chữ'
                                : 'PDF dạng ảnh'}',
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  const Text(
                    'Khổ giấy',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      for (final option in PdfPaper.values)
                        Tooltip(
                          message: option.detail,
                          child: ChoiceChip(
                            label: Text(option.label),
                            selected: paper == option,
                            onSelected: widget.card
                                ? null
                                : (_) => setState(() => paper = option),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Panel(
                    padding: EdgeInsets.zero,
                    child: ListTile(
                      leading: const Icon(Icons.edit_document, color: accent),
                      title: const Text('Xem trước PDF'),
                      subtitle: Text(
                        marks.signatures.isEmpty && marks.watermark == null
                            ? 'Ký tay, thêm watermark hoặc kiểm tra trang'
                            : '${marks.signatures.length} chữ ký${marks.watermark == null ? '' : ' • Có watermark'}',
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: preview,
                    ),
                  ),
                  if (widget.pages.length > 1)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.filter_none),
                      title: const Text('Phạm vi xuất'),
                      subtitle: Text(
                        count == widget.pages.length
                            ? 'Tất cả trang'
                            : 'Trang ${start + 1}–$end',
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: chooseRange,
                    ),
                  const SizedBox(height: 12),
                  SizedBox(
                    height: 108,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: widget.pages.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 8),
                      itemBuilder: (_, i) => SizedBox(
                        width: 76,
                        child: Panel(
                          padding: const EdgeInsets.all(5),
                          child: Column(
                            children: [
                              Expanded(
                                child: PageThumbnail(page: widget.pages[i]),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                'Trang ${i + 1}',
                                style: const TextStyle(
                                  fontSize: 11,
                                  color: muted,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: name,
                    decoration: const InputDecoration(
                      labelText: 'Tên tài liệu',
                      suffixText: '.pdf',
                    ),
                    validator: (v) => validName(bareName(v ?? ''))
                        ? null
                        : 'Nhập tên tệp hợp lệ',
                  ),
                  const SizedBox(height: 20),
                  const Text(
                    'Chất lượng PDF',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 8),
                  for (final option in [false, true]) ...[
                    Panel(
                      padding: EdgeInsets.zero,
                      color: high == option ? accentWash : Colors.white,
                      borderColor: high == option ? accent : line,
                      child: ListTile(
                        selected: high == option,
                        leading: Icon(
                          high == option
                              ? Icons.radio_button_checked
                              : Icons.radio_button_unchecked,
                          color: high == option ? accent : muted,
                        ),
                        title: Text(option ? 'Chất lượng cao' : 'Tiêu chuẩn'),
                        subtitle: Text(
                          option
                              ? 'Giữ nhiều chi tiết hơn, dung lượng lớn hơn'
                              : 'Dung lượng gọn, thuận tiện khi chia sẻ',
                        ),
                        onTap: () => setState(() => high = option),
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  const SizedBox(height: 12),
                  DropdownButtonFormField<int>(
                    key: ValueKey(limitMiB),
                    initialValue: limitMiB ?? 0,
                    decoration: const InputDecoration(
                      labelText: 'Giới hạn dung lượng',
                    ),
                    items: [
                      const DropdownMenuItem(
                        value: 0,
                        child: Text('Không giới hạn'),
                      ),
                      for (final target in pdfSizeTargets)
                        DropdownMenuItem(
                          value: target,
                          child: Text(
                            target == 20
                                ? '20 MiB · Lưu trực tuyến'
                                : '$target MiB',
                          ),
                        ),
                    ],
                    onChanged: (value) => setState(() {
                      limitMiB = value == 0 ? null : value;
                      error = null;
                    }),
                  ),
                  const SizedBox(height: 20),
                  const Text(
                    'Tùy chọn nâng cao',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 8),
                  Panel(
                    padding: EdgeInsets.zero,
                    child: Column(
                      children: [
                        SwitchListTile(
                          secondary: const Icon(Icons.compress),
                          title: const Text('Nén ảnh'),
                          subtitle: const Text(
                            'Giảm dung lượng khi đưa ảnh vào PDF',
                          ),
                          value: compress,
                          onChanged: (value) =>
                              setState(() => compress = value),
                        ),
                        const Divider(height: 1),
                        if (ocrAvailable)
                          SwitchListTile(
                            secondary: const Icon(Icons.text_fields),
                            title: const Text('OCR tiếng Việt qua mạng'),
                            subtitle: const Text(
                              'Thêm lớp chữ tìm kiếm được trong PDF',
                            ),
                            value: runOcr,
                            onChanged: (value) {
                              if (value &&
                                  accountSession(context, widget.owner) ==
                                      null) {
                                notice(
                                  context,
                                  'Đăng nhập để dùng OCR trực tuyến.',
                                );
                                return;
                              }
                              setState(() => runOcr = value);
                            },
                          ),
                      ],
                    ),
                  ),
                  if (error != null) ...[
                    const SizedBox(height: 10),
                    InfoStrip(
                      icon: Icons.error_outline,
                      text: error!,
                      error: true,
                    ),
                  ],
                ],
              ),
            ),
      bottomNavigationBar: busy
          ? null
          : CommandBar(
              child: FilledButton.icon(
                onPressed: create,
                icon: const Icon(Icons.picture_as_pdf_outlined),
                label: Text(error == null ? 'Tạo PDF' : 'Thử lại'),
              ),
            ),
    ),
  );
}

class _ExportRangeDialog extends StatefulWidget {
  const _ExportRangeDialog(this.first, this.last, this.total);
  final int first, last, total;
  @override
  State<_ExportRangeDialog> createState() => _ExportRangeDialogState();
}

class _ExportRangeDialogState extends State<_ExportRangeDialog> {
  final form = GlobalKey<FormState>();
  late final first = TextEditingController(text: '${widget.first}');
  late final last = TextEditingController(text: '${widget.last}');

  @override
  void dispose() {
    first.dispose();
    last.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const DialogHeading('Chọn phạm vi trang', icon: Icons.filter_none),
    content: Form(
      key: form,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (label, field) in [
            ('Từ trang', first),
            ('Đến trang', last),
          ]) ...[
            TextFormField(
              controller: field,
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(2),
              ],
              decoration: InputDecoration(labelText: label),
              validator: (text) {
                final value = int.tryParse(text ?? '');
                if (value == null || value < 1 || value > widget.total) {
                  return 'Nhập từ 1 đến ${widget.total}.';
                }
                if (field == last && value < (int.tryParse(first.text) ?? 0)) {
                  return 'Trang cuối phải bằng hoặc sau trang đầu.';
                }
                return null;
              },
            ),
            const SizedBox(height: 8),
          ],
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Hủy'),
      ),
      FilledButton(
        onPressed: () {
          if (form.currentState!.validate()) {
            Navigator.pop(context, (
              int.parse(first.text),
              int.parse(last.text),
            ));
          }
        },
        child: const Text('Áp dụng'),
      ),
    ],
  );
}

class SavedResult extends StatelessWidget {
  const SavedResult({
    super.key,
    required this.store,
    required this.owner,
    required this.doc,
  });
  final ScanStore store;
  final String owner;
  final SavedScan doc;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Kết quả lưu PDF')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const WorkspaceBanner(
          title: 'Tài liệu đã sẵn sàng',
          detail: 'PDF đã được lưu trên thiết bị.',
          icon: Icons.task_alt,
        ),
        const SizedBox(height: 12),
        Panel(
          child: Row(
            children: [
              SizedBox(
                width: 54,
                height: 70,
                child: Panel(
                  padding: const EdgeInsets.all(4),
                  color: mist,
                  child: FutureBuilder<Uint8List>(
                    future: store.page(owner, doc, 0),
                    builder: (_, result) => result.hasData
                        ? Image.memory(
                            result.data!,
                            fit: BoxFit.contain,
                            cacheWidth: 150,
                          )
                        : const Icon(
                            Icons.picture_as_pdf_outlined,
                            color: accent,
                          ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      doc.filename,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      '${doc.count} trang · ${doc.size >= 1024 * 1024 ? pdfSize(doc.size) : fileSize(doc.size)}',
                      style: const TextStyle(color: muted),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      doc.imported
                          ? 'PDF từ tệp'
                          : '${doc.paper.label} · ${doc.searchable ? 'Có lớp chữ' : 'PDF dạng ảnh'}',
                      style: const TextStyle(color: muted, fontSize: 12),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        const Text(
          'TRẠNG THÁI LƯU',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w800,
            color: muted,
          ),
        ),
        const SizedBox(height: 8),
        Panel(
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              StorageLocation(store: store),
              if (canSaveCopy && !store.inMemory) ...[
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.save_alt, color: accent),
                  title: const Text('Lưu bản sao'),
                  subtitle: const Text('Chọn thư mục trên thiết bị'),
                  onTap: () => saveScanCopy(context, store, owner, doc),
                ),
              ],
              const Divider(height: 1),
              if (accountSession(context, owner) case final session?)
                UploadControls(
                  session: session,
                  owner: owner,
                  store: store,
                  doc: doc,
                )
              else
                ListTile(
                  leading: const Icon(Icons.cloud_off_outlined, color: muted),
                  title: const Text('Chưa kết nối lưu trực tuyến'),
                  subtitle: const Text('PDF đang được lưu trên thiết bị này.'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => screen<void>(context, const UploadPreview()),
                ),
            ],
          ),
        ),
      ],
    ),
    bottomNavigationBar: CommandBar(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FilledButton.icon(
            onPressed: () => screen<void>(
              context,
              PdfViewer(store: store, owner: owner, initial: doc),
            ),
            icon: const Icon(Icons.picture_as_pdf_outlined),
            label: const Text('Mở PDF'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () => shareScan(context, store, owner, doc),
            icon: const Icon(Icons.share_outlined),
            label: const Text('Chia sẻ PDF'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Về thư viện'),
          ),
        ],
      ),
    ),
  );
}
