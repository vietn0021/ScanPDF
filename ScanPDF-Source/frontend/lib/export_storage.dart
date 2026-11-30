import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'common.dart';
import 'scan_data.dart';

bool get canSaveCopy =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

String storageLabel(ScanStore store) => store.inMemory
    ? 'Lưu tạm trong phiên mẫu'
    : kIsWeb
    ? 'Lưu trong trình duyệt'
    : 'Bộ nhớ trong của ứng dụng';

Future<void> openSavedWord(
  BuildContext context,
  ScanStore store,
  String owner,
  SavedScan doc,
) async {
  try {
    final file = await store.documentFile(owner, doc);
    if (!context.mounted) return;
    final opened = await const MethodChannel('vn.scanpdf/storage')
        .invokeMethod<bool>('openWord', {
          'path': file.path,
          'filename': doc.filename,
        });
    if (opened == false && context.mounted) {
      notice(context, 'Điện thoại cần ứng dụng hỗ trợ DOCX để mở tệp Word.');
    }
  } catch (_) {
    if (context.mounted) notice(context, 'Không thể mở tệp Word.');
  }
}

Future<void> saveScanCopy(
  BuildContext context,
  ScanStore store,
  String owner,
  SavedScan doc,
) async {
  try {
    final file = await store.documentFile(owner, doc);
    if (!context.mounted) return;
    final saved = await const MethodChannel('vn.scanpdf/storage')
        .invokeMethod<bool>('saveCopy', {
          'path': file.path,
          'filename': doc.filename,
        });
    if (saved == true && context.mounted) {
      notice(context, 'Đã lưu bản sao vào thư mục đã chọn.');
    }
  } catch (_) {
    if (context.mounted) {
      notice(context, 'Không thể lưu bản sao. Vui lòng thử lại.');
    }
  }
}

class StorageLocation extends StatelessWidget {
  const StorageLocation({super.key, required this.store});
  final ScanStore store;

  void showLocation(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      builder: (sheet) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                SectionTitle('Vị trí lưu tệp', subtitle: storageLabel(store)),
                const SizedBox(height: 12),
                if (store.inMemory)
                  const Text(
                    'Tài liệu của màn hình xem thử được lưu tạm trong RAM.',
                  )
                else if (kIsWeb)
                  const Text(
                    'Bản web giữ dữ liệu trong vùng lưu trữ của trình duyệt này.',
                  )
                else ...[
                  const Text(
                    'ScanPDF lưu PDF và Word trong vùng dữ liệu riêng của ứng dụng.',
                  ),
                  const SizedBox(height: 8),
                  FutureBuilder<String>(
                    future: store.documentDirectory(),
                    builder: (_, result) => result.hasData
                        ? Panel(
                            color: mist,
                            padding: const EdgeInsets.all(12),
                            child: SelectableText(
                              result.data!,
                              style: const TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 13,
                                color: ink,
                              ),
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                  if (canSaveCopy) ...[
                    const SizedBox(height: 12),
                    const Text(
                      'Để mở tệp bằng ứng dụng quản lý tệp, chọn Lưu bản sao trong menu tài liệu và chọn thư mục, ví dụ Tải xuống.',
                    ),
                  ],
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListTile(
    leading: const IconBadge(Icons.storage_outlined),
    title: const Text('Vị trí lưu tệp'),
    subtitle: Text(storageLabel(store)),
    trailing: const Icon(Icons.chevron_right),
    onTap: () => showLocation(context),
  );
}
