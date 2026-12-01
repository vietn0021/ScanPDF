import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'common.dart';

class PdfPagePicker extends StatefulWidget {
  const PdfPagePicker({
    super.key,
    required this.pageCount,
    required this.loadPage,
    this.title = 'Chọn trang cần trích',
    this.initialPage = 0,
    this.initialSelection = const [],
  });

  final int pageCount, initialPage;
  final String title;
  final Future<Uint8List> Function(int page) loadPage;
  final List<int> initialSelection;

  @override
  State<PdfPagePicker> createState() => _PdfPagePickerState();
}

class _PdfPagePickerState extends State<PdfPagePicker> {
  late int page = widget.initialPage;
  late final selected = widget.initialSelection.toSet();
  late Future<Uint8List> preview = widget.loadPage(page);

  void showPage(int index) => setState(() {
    page = index;
    preview = widget.loadPage(index);
  });

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List>(
    future: preview,
    builder: (context, result) {
      final loading = result.connectionState != ConnectionState.done;
      final checked = selected.contains(page);
      final colors = Theme.of(context).colorScheme;
      return Scaffold(
        appBar: AppBar(title: Text(widget.title)),
        body: Column(
          children: [
            Expanded(
              child: ColoredBox(
                color: colors.surfaceContainerHigh,
                child: SizedBox.expand(
                  child: loading
                      ? const Center(child: CircularProgressIndicator())
                      : result.hasData
                      ? InteractiveViewer(
                          key: ValueKey(page),
                          child: Image.memory(
                            result.data!,
                            fit: BoxFit.contain,
                            semanticLabel: 'Nội dung trang ${page + 1}',
                          ),
                        )
                      : StatePanel(
                          icon: Icons.broken_image_outlined,
                          title: 'Không thể xem trang ${page + 1}',
                          message: 'Thử tải lại nội dung hoặc chuyển trang.',
                          action: OutlinedButton(
                            onPressed: () => showPage(page),
                            child: const Text('Thử lại'),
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
                  onPressed: !loading && page > 0
                      ? () => showPage(page - 1)
                      : null,
                  icon: const Icon(Icons.chevron_left),
                ),
                PopupMenuButton<int>(
                  tooltip: 'Đi tới trang',
                  enabled: !loading,
                  initialValue: page,
                  onSelected: showPage,
                  itemBuilder: (_) => [
                    for (var i = 0; i < widget.pageCount; i++)
                      PopupMenuItem(value: i, child: Text('Trang ${i + 1}')),
                  ],
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text('Trang ${page + 1} / ${widget.pageCount} ▾'),
                  ),
                ),
                IconButton(
                  tooltip: 'Trang sau',
                  onPressed: !loading && page + 1 < widget.pageCount
                      ? () => showPage(page + 1)
                      : null,
                  icon: const Icon(Icons.chevron_right),
                ),
              ],
            ),
            Row(
              children: [
                Expanded(
                  child: CheckboxListTile(
                    title: Text('Lấy trang ${page + 1}'),
                    value: checked,
                    onChanged: loading || (!checked && !result.hasData)
                        ? null
                        : (value) => setState(() {
                            if (value == true) {
                              selected.add(page);
                            } else {
                              selected.remove(page);
                            }
                          }),
                  ),
                ),
                if (widget.pageCount > 1)
                  IconButton(
                    tooltip: selected.length == widget.pageCount
                        ? 'Bỏ chọn tất cả'
                        : 'Chọn tất cả',
                    onPressed: () => setState(() {
                      if (selected.length == widget.pageCount) {
                        selected.clear();
                      } else {
                        selected
                          ..clear()
                          ..addAll(List.generate(widget.pageCount, (i) => i));
                      }
                    }),
                    icon: Icon(
                      selected.length == widget.pageCount
                          ? Icons.deselect
                          : Icons.select_all,
                    ),
                  ),
              ],
            ),
          ],
        ),
        bottomNavigationBar: CommandBar(
          child: FilledButton.icon(
            onPressed: selected.isEmpty
                ? null
                : () => Navigator.pop(context, selected.toList()),
            icon: const Icon(Icons.check),
            label: Text('Áp dụng ${selected.length} trang'),
          ),
        ),
      );
    },
  );
}
