import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'common.dart';
import 'scan_data.dart';

bool get ocrAvailable =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

Future<List<OcrLine>> recognizeScan(Uint8List bytes) async {
  final data =
      await const MethodChannel(
        'vn.scanpdf/ocr',
      ).invokeListMethod<List>('recognize', bytes) ??
      [];
  return [
    for (final line in data)
      if (line.length == 5)
        (
          text: line[0] as String,
          bounds: Rect.fromLTRB(
            (line[1] as num).toDouble(),
            (line[2] as num).toDouble(),
            (line[3] as num).toDouble(),
            (line[4] as num).toDouble(),
          ),
        ),
  ];
}

class OcrReview extends StatefulWidget {
  const OcrReview({super.key, required this.initial});
  final List<OcrLine> initial;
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
          onPressed: lines.isEmpty ? null : copy,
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
              decoration: InputDecoration(
                labelText: 'Dòng ${index + 1}',
                counterText: '',
              ),
            ),
          ),
    bottomNavigationBar: CommandBar(
      child: FilledButton(
        onPressed: () => Navigator.pop(context, edited),
        child: const Text('Dùng văn bản này'),
      ),
    ),
  );
}
