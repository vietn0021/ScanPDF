import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'common.dart';
import 'online/api_client.dart';
import 'online/session_store.dart';
import 'scan_data.dart';

bool get ocrAvailable =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

const ocrImageMaxSide = 2400;
const ocrJpegQuality = 94;

String ocrError(Object failure) => failure is ApiFailure
    ? failure.message
    : 'Không thể nhận dạng chữ trên trang này.';

Future<Uint8List> renderOcrScan(ScanPage page) =>
    renderPage(page, maxSide: ocrImageMaxSide, quality: ocrJpegQuality);

Future<List<OcrLine>> recognizeScan(
  OnlineSession session,
  Uint8List bytes,
) async {
  final response = await session.authorized(
    (token) => session.api.recognize(token, bytes),
  );
  final data = response['lines'];
  if (data is! List) {
    throw const ApiFailure(502, 'Kết quả OCR không hợp lệ.');
  }
  return [
    for (final line in data)
      if (line
          case [
            final String text,
            final num left,
            final num top,
            final num right,
            final num bottom,
          ]
          when left >= 0 &&
              top >= 0 &&
              right <= 1 &&
              bottom <= 1 &&
              right > left &&
              bottom > top)
        (
          text: text,
          bounds: Rect.fromLTRB(
            left.toDouble(),
            top.toDouble(),
            right.toDouble(),
            bottom.toDouble(),
          ),
        ),
  ];
}

Future<bool> confirmOcrUpload(
  BuildContext context, {
  bool multiple = false,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const DialogHeading('OCR trực tuyến', icon: Icons.text_fields),
        content: Text(
          multiple
              ? 'Ảnh các trang đã chọn sẽ được gửi đến máy chủ ScanPDF để nhận dạng chữ.'
              : 'Ảnh trang này sẽ được gửi đến máy chủ ScanPDF để nhận dạng chữ.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Hủy'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Gửi để đọc chữ'),
          ),
        ],
      ),
    ) ??
    false;

class OcrReview extends StatefulWidget {
  const OcrReview({super.key, required this.initial, this.forExport = true});
  final List<OcrLine> initial;
  final bool forExport;
  @override
  State<OcrReview> createState() => _OcrReviewState();
}

class _OcrReviewState extends State<OcrReview> {
  late final lines = widget.initial
      .map((line) => TextEditingController(text: line.text))
      .toList();

  @override
  void dispose() {
    for (final line in lines) {
      line.dispose();
    }
    super.dispose();
  }

  List<OcrLine> get edited => [
    for (final (i, line) in lines.indexed)
      if (line.text.trim().isNotEmpty)
        (text: line.text.trim(), bounds: widget.initial[i].bounds),
  ];

  Future<void> copy() async {
    await Clipboard.setData(
      ClipboardData(text: edited.map((line) => line.text).join('\n')),
    );
    if (mounted) notice(context, 'Đã sao chép văn bản.');
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Văn bản nhận dạng'),
      actions: [
        IconButton(
          tooltip: 'Sao chép văn bản',
          onPressed: lines.any((line) => line.text.trim().isNotEmpty)
              ? copy
              : null,
          icon: const Icon(Icons.copy_outlined),
        ),
      ],
    ),
    body: lines.isEmpty
        ? const StatePanel(
            icon: Icons.text_fields,
            title: 'Chưa tìm thấy văn bản',
            message: 'Thử dùng ảnh rõ nét và đủ sáng.',
          )
        : ListView.separated(
            padding: const EdgeInsets.all(16),
            itemCount: lines.length,
            separatorBuilder: (_, _) => const SizedBox(height: 10),
            itemBuilder: (_, index) => TextField(
              controller: lines[index],
              maxLength: 300,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: 'Dòng ${index + 1}',
                counterText: '',
              ),
            ),
          ),
    bottomNavigationBar: CommandBar(
      child: FilledButton(
        onPressed: () =>
            Navigator.pop(context, widget.forExport ? edited : null),
        child: Text(widget.forExport ? 'Dùng văn bản này' : 'Đóng'),
      ),
    ),
  );
}
