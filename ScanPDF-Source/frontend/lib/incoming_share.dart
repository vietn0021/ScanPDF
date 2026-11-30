import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'common.dart';
import 'editor.dart';
import 'scan_data.dart';
import 'shared_pdf_review.dart';

const shareInbox = MethodChannel('vn.scanpdf/inbox');

Future<void> reviewIncoming(
  BuildContext? context,
  ScanStore store,
  String owner,
  Map<Object?, Object?> batch,
) async {
  if (batch['error'] case final String error) {
    if (context != null && context.mounted) notice(context, error);
    return;
  }
  final items = (batch['files'] as List).cast<Map>();
  final files = [
    for (final item in items)
      (file: File(item['path'] as String), pdf: item['pdf'] == true),
  ];
  try {
    if (context == null || !context.mounted || files.isEmpty) return;
    if (files.any((item) => item.pdf)) {
      final doc = await screen<SavedScan>(
        context,
        SharedPdfReview(
          store: store,
          owner: owner,
          files: files,
          suggestedName:
              items.firstWhere((item) => item['pdf'] == true)['name'] as String,
        ),
      );
      if (context.mounted && doc != null) {
        await screen<void>(
          context,
          SavedResult(store: store, owner: owner, doc: doc),
        );
      }
      return;
    }
    final pages = <ScanPage>[];
    for (final item in files) {
      if (!context.mounted) return;
      pages.add(await readSharedPhoto(item.file));
    }
    if (context.mounted) {
      await screen<void>(
        context,
        PagesScreen(
          store: store,
          owner: owner,
          initial: pages,
          trackDraft: false,
        ),
      );
    }
  } on FormatException catch (failure) {
    if (context != null && context.mounted) notice(context, failure.message);
  } catch (_) {
    if (context != null && context.mounted) {
      notice(context, 'Không thể mở tệp được chia sẻ.');
    }
  } finally {
    for (final item in files) {
      try {
        await item.file.delete();
      } on FileSystemException {
        // Android may have reclaimed the cache file already.
      }
    }
  }
}
