import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/gestures.dart' show kPrimaryButton;
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx_engine/pdfrx_engine.dart' as engine;
import 'package:share_plus/share_plus.dart';

import 'account.dart';
import 'common.dart';
import 'editor.dart';
import 'export_storage.dart';
import 'incoming_share.dart';
import 'online/documents.dart';
import 'scan_data.dart';
import 'pdf_tools.dart';
import 'ocr.dart';
import 'text_export.dart';

enum SortScans {
  newest('Mới nhất'),
  oldest('Cũ nhất'),
  name('Tên A–Z');

  const SortScans(this.label);
  final String label;
}

enum DocAction { open, rename, share, saveCopy, delete }

List<PopupMenuEntry<DocAction>> documentMenu({
  bool includeOpen = true,
  bool includeSave = false,
  bool word = false,
}) => [
  if (includeOpen)
    _fileMenuItem(
      DocAction.open,
      word ? Icons.description_outlined : Icons.picture_as_pdf_outlined,
      word ? 'Mở Word' : 'Mở PDF',
    ),
  _fileMenuItem(DocAction.rename, Icons.edit_outlined, 'Đổi tên'),
  _fileMenuItem(DocAction.share, Icons.share_outlined, 'Chia sẻ'),
  if (includeSave && canSaveCopy)
    _fileMenuItem(DocAction.saveCopy, Icons.download_outlined, 'Lưu bản sao'),
  const PopupMenuDivider(height: 8),
  _fileMenuItem(
    DocAction.delete,
    Icons.delete_outline,
    'Xóa tài liệu',
    destructive: true,
  ),
];

PopupMenuItem<DocAction> _fileMenuItem(
  DocAction action,
  IconData icon,
  String title, {
  bool destructive = false,
}) => PopupMenuItem(
  value: action,
  child: Row(
    children: [
      ExcludeSemantics(
        child: Icon(
          icon,
          size: actionIconSize,
          color: destructive ? danger : muted,
        ),
      ),
      const SizedBox(width: 12),
      Text(title, style: destructive ? const TextStyle(color: danger) : null),
    ],
  ),
);

bool validName(String name) =>
    name.trim().isNotEmpty &&
    name.trim().length <= 100 &&
    !RegExp(r'[<>:"/\\|?*\x00-\x1f]').hasMatch(name) &&
    name.trim() != '.' &&
    name.trim() != '..';
String bareName(String name, {String extension = 'pdf'}) {
  final value = name.trim();
  return value.toLowerCase().endsWith('.$extension')
      ? value.substring(0, value.length - extension.length - 1).trimRight()
      : value;
}

Future<String?> requestName(BuildContext context, SavedScan doc) =>
    showDialog<String>(
      context: context,
      builder: (_) => _NameDialog(doc.name, doc.format.extension),
    );

class _NameDialog extends StatefulWidget {
  const _NameDialog(this.current, this.extension);
  final String current, extension;
  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final input = TextEditingController(text: widget.current);
  final form = GlobalKey<FormState>();
  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  void submit() {
    if (form.currentState!.validate()) {
      Navigator.pop(context, bareName(input.text, extension: widget.extension));
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const DialogHeading('Đổi tên tài liệu', icon: Icons.edit_outlined),
    content: Form(
      key: form,
      child: TextFormField(
        controller: input,
        autofocus: true,
        decoration: InputDecoration(
          labelText: 'Tên tài liệu',
          suffixText: '.${widget.extension}',
        ),
        validator: (v) =>
            validName(bareName(v ?? '', extension: widget.extension))
            ? null
            : 'Tên tài liệu không hợp lệ',
        onFieldSubmitted: (_) => submit(),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Hủy'),
      ),
      FilledButton(onPressed: submit, child: const Text('Lưu')),
    ],
  );
}

Future<void> shareScan(
  BuildContext context,
  ScanStore store,
  String owner,
  SavedScan doc,
) async {
  final proceed = await showShareSheet(context, doc);
  if (!proceed || !context.mounted) return;
  final messenger = ScaffoldMessenger.of(context);
  messenger.hideCurrentSnackBar();
  final progress = messenger.showSnackBar(
    const SnackBar(content: Text('Đang chuẩn bị tệp…')),
  );
  Directory? staging;
  try {
    final XFile file;
    if (canSaveCopy && !store.inMemory) {
      // share_plus uses the actual basename for an Android filesystem path.
      final root = await getTemporaryDirectory();
      staging = await root.createTemp('scanpdf-share-');
      final source = await store.documentFile(owner, doc);
      final name = sharedDocumentFilename(
        doc.name,
        extension: doc.format.extension,
      );
      final copy = await source.copy('${staging.path}/$name');
      file = XFile(copy.path, mimeType: doc.format.mimeType);
    } else {
      file = XFile.fromData(
        await store.document(owner, doc),
        mimeType: doc.format.mimeType,
        name: doc.filename,
      );
    }
    progress.close();
    if (!context.mounted) return;
    final box = context.findRenderObject() as RenderBox?;
    await Share.shareXFiles(
      [file],
      fileNameOverrides: [doc.filename],
      subject: doc.name,
      sharePositionOrigin: box == null || !box.hasSize
          ? null
          : box.localToGlobal(Offset.zero) & box.size,
    );
  } catch (_) {
    progress.close();
    if (context.mounted) {
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(
          content: const Text('Không thể chia sẻ tệp'),
          action: SnackBarAction(
            label: 'Thử lại',
            onPressed: () => shareScan(context, store, owner, doc),
          ),
        ),
      );
    }
  } finally {
    try {
      await staging?.delete(recursive: true);
    } on FileSystemException {
      // Android can reclaim the share staging directory from the app cache.
    }
  }
}

String sharedDocumentFilename(String title, {String extension = 'pdf'}) {
  final suffix = '.$extension';
  if (!validName(title)) return 'Tài liệu$suffix';
  final name = StringBuffer();
  var length = 0;
  for (final character in title.characters) {
    length += utf8.encode(character).length;
    if (length > 255 - suffix.length) break;
    name.write(character);
  }
  return name.isEmpty ? 'Tài liệu$suffix' : '$name$suffix';
}

String _documentSummary(SavedScan doc) => [
  if (doc.isWord) 'Word',
  if (doc.format == ScanFileFormat.textPdf) 'PDF văn bản',
  if (!doc.isWord) '${doc.count} trang',
  fileSize(doc.size),
].join(' • ');

Future<bool> showShareSheet(
  BuildContext context,
  SavedScan doc, {
  bool preview = false,
}) async =>
    await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              const SectionTitle('Chia sẻ tệp'),
              const SizedBox(height: 12),
              Panel(
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: IconBadge(
                    doc.isWord
                        ? Icons.description_outlined
                        : Icons.picture_as_pdf_outlined,
                  ),
                  title: Text(doc.filename),
                  subtitle: Text(_documentSummary(doc)),
                ),
              ),
              const SizedBox(height: 12),
              if (preview)
                const InfoStrip(
                  icon: Icons.science_outlined,
                  text: 'Mẫu bảng chia sẻ.',
                ),
              const SizedBox(height: 12),
              if (!preview)
                FilledButton.icon(
                  onPressed: () => Navigator.pop(sheet, true),
                  icon: const Icon(Icons.share_outlined),
                  label: const Text('Mở bảng chia sẻ của thiết bị'),
                ),
              TextButton(
                onPressed: () => Navigator.pop(sheet, false),
                child: const Text('Đóng'),
              ),
            ],
          ),
        ),
      ),
    ) ??
    false;

Future<bool> confirmDelete(BuildContext context, SavedScan doc) => confirm(
  context,
  title: 'Xóa tài liệu?',
  detail:
      '“${doc.filename}” sẽ bị xóa khỏi ScanPDF trên thiết bị. Bản đã chia sẻ qua ứng dụng khác không bị ảnh hưởng.',
  accept: 'Xóa tài liệu',
  destructive: true,
);

enum HomeTab { dashboard, tools, files, account }

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.store,
    required this.owner,
    required this.onSignOut,
    this.initialTab = HomeTab.dashboard,
    this.listenForShares = false,
  });
  final ScanStore store;
  final String owner;
  final Future<void> Function() onSignOut;
  final HomeTab initialTab;
  final bool listenForShares;
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final search = TextEditingController();
  late HomeTab tab = widget.initialTab;
  bool launching = false, busy = false, grid = false;
  bool handlingShare = false;
  SortScans sort = SortScans.newest;
  @override
  void dispose() {
    if (widget.listenForShares && pdfToolsAvailable) {
      shareInbox.setMethodCallHandler(null);
    }
    search.dispose();
    super.dispose();
  }

  bool hasDraft = false;

  @override
  void initState() {
    super.initState();
    unawaited(refreshDraft());
    if (widget.listenForShares && pdfToolsAvailable) {
      shareInbox.setMethodCallHandler((call) async {
        if (call.method == 'available') unawaited(receiveShares());
      });
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => unawaited(receiveShares()),
      );
    }
  }

  Future<void> receiveShares() async {
    if (!mounted || handlingShare) return;
    handlingShare = true;
    final rootContext = context;
    final store = widget.store;
    final owner = widget.owner;
    try {
      while (mounted) {
        final batch = await shareInbox.invokeMapMethod<Object?, Object?>(
          'take',
        );
        if (batch == null) return;
        if (!rootContext.mounted) {
          await reviewIncoming(null, store, owner, batch);
          return;
        }
        final previous = store.list(owner).firstOrNull?.id;
        await reviewIncoming(rootContext, store, owner, batch);
        if (!mounted) return;
        if (widget.store.list(widget.owner).firstOrNull?.id != previous) {
          setState(() => tab = HomeTab.files);
        }
      }
    } catch (_) {
      if (mounted) notice(context, 'Không thể nhận tệp được chia sẻ.');
    } finally {
      handlingShare = false;
    }
  }

  Future<void> refreshDraft() async {
    try {
      final exists = await widget.store.drafts.exists(widget.owner);
      if (mounted && exists != hasDraft) setState(() => hasDraft = exists);
    } catch (_) {
      if (mounted) notice(context, 'Không thể đọc trạng thái bản nháp.');
    }
  }

  Future<void> scan({
    bool card = false,
    bool resume = false,
    ScanSource? source,
  }) async {
    if (launching) return;
    final previous = widget.store.list(widget.owner).firstOrNull?.id;
    setState(() => launching = true);
    try {
      if (resume) {
        final draft = await widget.store.drafts.read(widget.owner);
        if (!mounted || draft.pages.isEmpty) return;
        await screen<void>(
          context,
          PagesScreen(
            store: widget.store,
            owner: widget.owner,
            initial: draft.pages,
            card: draft.card,
          ),
        );
        return;
      }
      if (await widget.store.drafts.exists(widget.owner) &&
          mounted &&
          !await confirm(
            context,
            title: 'Bắt đầu bản quét mới?',
            detail: 'Bản nháp hiện tại sẽ được thay thế khi bạn thêm ảnh mới.',
            accept: 'Quét mới',
          )) {
        return;
      }
      if (!mounted) return;
      var capturedNew = false;
      final pages = await choosePages(
        context,
        allowSample: !widget.owner.startsWith('auth:'),
        room: card ? 2 : maxPages,
        preferredSource: source,
        onCaptured: (pages) {
          if (pages.isEmpty && !capturedNew) return;
          capturedNew = pages.isNotEmpty;
          unawaited(
            widget.store.drafts
                .write(widget.owner, pages, card: card)
                .catchError((Object _) {
                  if (mounted) {
                    notice(context, 'Không thể lưu bản nháp trên máy.');
                  }
                }),
          );
        },
      );
      if (!mounted || pages.isEmpty) return;
      await screen<void>(
        context,
        PagesScreen(
          store: widget.store,
          owner: widget.owner,
          initial: pages,
          card: card,
        ),
      );
    } catch (_) {
      if (mounted) notice(context, 'Không thể mở bản nháp.');
    } finally {
      if (mounted) {
        await refreshDraft();
        if (mounted) {
          final latest = widget.store.list(widget.owner).firstOrNull?.id;
          setState(() {
            launching = false;
            if (latest != null && latest != previous) tab = HomeTab.files;
          });
        }
      }
    }
  }

  Future<void> pdfTools(PdfTool tool) async {
    if (launching) return;
    setState(() => launching = true);
    try {
      final doc = await screen<SavedScan>(
        context,
        PdfToolsScreen(store: widget.store, owner: widget.owner, tool: tool),
      );
      if (doc != null && mounted) {
        setState(() => tab = HomeTab.files);
        await screen<void>(
          context,
          SavedResult(store: widget.store, owner: widget.owner, doc: doc),
        );
      }
    } finally {
      if (mounted) setState(() => launching = false);
    }
  }

  Future<void> selectSort() async {
    final value = await showModalBottomSheet<SortScans>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: SectionTitle('Sắp xếp tài liệu'),
            ),
            for (final option in SortScans.values)
              ListTile(
                title: Text(option.label),
                trailing: sort == option
                    ? const Icon(Icons.check, color: accent)
                    : null,
                selected: sort == option,
                onTap: () => Navigator.pop(ctx, option),
              ),
          ],
        ),
      ),
    );
    if (value != null && mounted) setState(() => sort = value);
  }

  Future<void> action(SavedScan doc, DocAction action) async {
    if (busy) return;
    switch (action) {
      case DocAction.open:
        if (doc.isWord) {
          await openSavedWord(context, widget.store, widget.owner, doc);
          return;
        }
        await screen<void>(
          context,
          PdfViewer(store: widget.store, owner: widget.owner, initial: doc),
        );
        if (mounted) setState(() {});
      case DocAction.share:
        await shareScan(context, widget.store, widget.owner, doc);
      case DocAction.saveCopy:
        await saveScanCopy(context, widget.store, widget.owner, doc);
      case DocAction.rename:
        final name = await requestName(context, doc);
        if (!mounted || name == null || name == doc.name) return;
        await change(
          () => widget.store.rename(widget.owner, doc, name),
          'Đã đổi tên tài liệu',
          'Không thể đổi tên tài liệu',
        );
      case DocAction.delete:
        if (!await confirmDelete(context, doc) || !mounted) return;
        await change(
          () => widget.store.delete(widget.owner, doc),
          'Đã xóa tài liệu',
          'Không thể xóa tài liệu',
        );
    }
  }

  Future<void> change(
    Future<Object?> Function() task,
    String done,
    String error,
  ) async {
    setState(() => busy = true);
    try {
      await task();
      if (mounted) notice(context, done);
    } catch (_) {
      if (mounted) notice(context, error);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget toolsGrid(BuildContext context) {
    final session = accountSession(context, widget.owner);
    final tools = <(IconData, String, String, VoidCallback?)>[
      (
        Icons.photo_library_outlined,
        'Ảnh sang PDF',
        'Chọn ảnh trên máy',
        launching ? null : () => scan(source: ScanSource.gallery),
      ),
      if (pdfToolsAvailable)
        (
          Icons.picture_as_pdf_outlined,
          'Công cụ PDF',
          'Nhập, ghép, tách PDF',
          () => setState(() => tab = HomeTab.tools),
        ),
      if (session != null)
        (
          Icons.cloud_outlined,
          'PDF trực tuyến',
          'Mở thư viện tài khoản',
          () => screen<void>(
            context,
            CloudLibrary(session: session, owner: widget.owner),
          ),
        )
      else if (!widget.owner.startsWith('auth:'))
        (
          Icons.description_outlined,
          'Tài liệu mẫu',
          'Thử với 3 trang',
          launching ? null : () => scan(source: ScanSource.sample),
        ),
    ];
    return LayoutBuilder(
      builder: (context, box) {
        final largeText = MediaQuery.textScalerOf(context).scale(14) >= 22;
        final columns = largeText && box.maxWidth < 420
            ? 1
            : box.maxWidth >= 620
            ? 3
            : box.maxWidth >= 270
            ? 2
            : 1;
        final width = (box.maxWidth - 12 * (columns - 1)) / columns;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Material(
              shape: const RoundedRectangleBorder(
                borderRadius: panelRadius,
                side: BorderSide(color: line),
              ),
              clipBehavior: Clip.antiAlias,
              child: Ink(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(colors: [accentWash, Colors.white]),
                ),
                child: ListTile(
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 6,
                  ),
                  leading: const IconBadge(Icons.badge_outlined),
                  title: const Text(
                    'Quét CCCD',
                    style: TextStyle(fontWeight: FontWeight.w800),
                  ),
                  subtitle: const Text('Ghép hai mặt trên một trang A4'),
                  trailing: const Icon(
                    Icons.arrow_forward_rounded,
                    color: accent,
                  ),
                  onTap: launching
                      ? null
                      : () => scan(card: true, source: ScanSource.camera),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: List.generate(tools.length, (index) {
                final spansRow =
                    columns == 2 &&
                    tools.length.isOdd &&
                    index == tools.length - 1;
                return SizedBox(
                  width: spansRow ? box.maxWidth : width,
                  child: toolTile(
                    context,
                    tools[index],
                    compact: columns == 1 || spansRow,
                  ),
                );
              }),
            ),
          ],
        );
      },
    );
  }

  Widget toolTile(
    BuildContext context,
    (IconData, String, String, VoidCallback?) tool, {
    required bool compact,
  }) {
    final (icon, title, subtitle, onTap) = tool;
    final badge = IconBadge(icon);
    const arrow = Icon(Icons.arrow_forward_rounded, size: 18, color: muted);
    final labels = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: const TextStyle(fontWeight: FontWeight.w800)),
        Text(
          subtitle,
          style: const TextStyle(fontSize: 13, color: muted, height: 1.3),
        ),
      ],
    );
    return Material(
      color: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: panelRadius,
        side: BorderSide(color: line),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: compact
              ? Row(
                  children: [
                    badge,
                    const SizedBox(width: 12),
                    Expanded(child: labels),
                    const SizedBox(width: 8),
                    arrow,
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [badge, arrow],
                    ),
                    const SizedBox(height: 8),
                    labels,
                  ],
                ),
        ),
      ),
    );
  }

  Widget toolsList(BuildContext context) {
    final session = accountSession(context, widget.owner);
    return ListView(
      key: const PageStorageKey(HomeTab.tools),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        const SectionTitle('Công cụ tài liệu'),
        const SizedBox(height: 14),
        toolGroup('Tạo tài liệu', [
          toolRow(
            Icons.photo_library_outlined,
            'Ảnh sang PDF',
            'Chọn ảnh trên máy và sắp xếp trang',
            launching ? null : () => scan(source: ScanSource.gallery),
          ),
          toolRow(
            Icons.badge_outlined,
            'Quét CCCD',
            'Chụp hai mặt và ghép trên một trang A4',
            launching
                ? null
                : () => scan(card: true, source: ScanSource.camera),
          ),
          toolRow(
            Icons.collections_outlined,
            'CCCD từ ảnh',
            'Chọn ảnh hai mặt đã chụp',
            launching
                ? null
                : () => scan(card: true, source: ScanSource.gallery),
          ),
        ]),
        if (pdfToolsAvailable) ...[
          const SizedBox(height: 18),
          toolGroup('Xử lý PDF', [
            for (final tool in PdfTool.values)
              toolRow(
                tool.icon,
                tool.title,
                tool.detail,
                launching ? null : () => pdfTools(tool),
              ),
          ]),
        ],
        if (session != null || !widget.owner.startsWith('auth:')) ...[
          const SizedBox(height: 18),
          toolGroup('Thư viện', [
            if (session != null)
              toolRow(
                Icons.cloud_outlined,
                'PDF trực tuyến',
                'Mở thư viện tài khoản',
                () => screen<void>(
                  context,
                  CloudLibrary(session: session, owner: widget.owner),
                ),
              )
            else
              toolRow(
                Icons.description_outlined,
                'Tài liệu mẫu',
                'Thử với 3 trang có sẵn',
                launching ? null : () => scan(source: ScanSource.sample),
              ),
          ]),
        ],
      ],
    );
  }

  Widget toolGroup(String title, List<Widget> rows, {String? detail}) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        title,
        style: const TextStyle(
          color: accent,
          fontSize: 16,
          fontWeight: FontWeight.w800,
        ),
      ),
      if (detail != null) ...[
        const SizedBox(height: 4),
        Text(detail, style: const TextStyle(color: muted, fontSize: 13)),
      ],
      const SizedBox(height: 8),
      Material(
        color: Colors.white,
        shape: const RoundedRectangleBorder(
          borderRadius: panelRadius,
          side: BorderSide(color: line),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            for (final (index, row) in rows.indexed) ...[
              if (index > 0)
                const Divider(height: 1, indent: 66, endIndent: 12),
              row,
            ],
          ],
        ),
      ),
    ],
  );

  Widget toolRow(
    IconData icon,
    String title,
    String detail,
    VoidCallback? onTap, {
    Widget? trailing,
  }) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
    leading: IconBadge(icon),
    title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
    subtitle: Text(
      detail,
      style: const TextStyle(color: muted, fontSize: 13, height: 1.3),
    ),
    trailing:
        trailing ??
        const Icon(Icons.chevron_right_rounded, color: muted, size: 22),
    onTap: onTap,
  );

  Widget dashboard(BuildContext context, List<SavedScan> docs) => ListView(
    key: const PageStorageKey(HomeTab.dashboard),
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
    children: [
      const WorkspaceBanner(
        title: 'Quét và xử lý PDF',
        detail: 'Tạo và lưu hồ sơ ngay trên thiết bị.',
        icon: Icons.document_scanner_outlined,
      ),
      if (hasDraft) ...[
        const SizedBox(height: 12),
        Panel(
          color: accentWash,
          padding: EdgeInsets.zero,
          child: ListTile(
            leading: const Icon(Icons.history, color: accent),
            title: const Text('Tiếp tục bản nháp'),
            trailing: const Icon(Icons.arrow_forward),
            onTap: launching ? null : () => scan(resume: true),
          ),
        ),
      ],
      const SizedBox(height: 20),
      LayoutBuilder(
        builder: (context, box) {
          final tools = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SectionTitle('Công cụ'),
              const SizedBox(height: 10),
              toolsGrid(context),
            ],
          );
          final recent = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Expanded(child: SectionTitle('Tệp gần đây')),
                  if (docs.isNotEmpty)
                    TextButton(
                      onPressed: () => setState(() => tab = HomeTab.files),
                      child: const Text('Xem tất cả'),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              if (docs.isEmpty)
                const Panel(
                  child: Row(
                    children: [
                      IconBadge(Icons.folder_open_outlined),
                      SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          'Chưa có tài liệu',
                          style: TextStyle(color: muted),
                        ),
                      ),
                    ],
                  ),
                )
              else
                for (final doc in docs.take(3))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: docCard(doc),
                  ),
            ],
          );
          if (box.maxWidth >= 740) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 3, child: tools),
                const SizedBox(width: 20),
                Expanded(flex: 2, child: recent),
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [tools, const SizedBox(height: 20), recent],
          );
        },
      ),
    ],
  );

  Widget files(List<SavedScan> docs) {
    final query = search.text.trim().toLowerCase();
    final shown =
        docs.where((d) => d.filename.toLowerCase().contains(query)).toList()
          ..sort(
            (a, b) => switch (sort) {
              SortScans.newest => b.created.compareTo(a.created),
              SortScans.oldest => a.created.compareTo(b.created),
              SortScans.name => a.name.toLowerCase().compareTo(
                b.name.toLowerCase(),
              ),
            },
          );
    return CustomScrollView(
      key: const PageStorageKey(HomeTab.files),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        if (busy) const SliverToBoxAdapter(child: LinearProgressIndicator()),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: SectionTitle(
                        'Tệp đã xuất',
                        subtitle:
                            '${docs.length} tệp · ${fileSize(docs.fold<int>(0, (sum, doc) => sum + doc.size))}',
                      ),
                    ),
                    IconButton(
                      tooltip: 'Sắp xếp · ${sort.label}',
                      icon: const Icon(Icons.sort),
                      onPressed: selectSort,
                    ),
                    IconButton(
                      tooltip: grid ? 'Xem dạng danh sách' : 'Xem dạng lưới',
                      icon: Icon(
                        grid
                            ? Icons.view_list_outlined
                            : Icons.grid_view_outlined,
                      ),
                      onPressed: () => setState(() => grid = !grid),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Panel(
                  padding: EdgeInsets.zero,
                  color: accentWash,
                  child: StorageLocation(store: widget.store),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: search,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    hintText: 'Tìm tài liệu theo tên',
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: query.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Xóa tìm kiếm',
                            icon: const Icon(Icons.close),
                            onPressed: () => setState(search.clear),
                          ),
                  ),
                ),
              ],
            ),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 40),
          sliver: shown.isEmpty
              ? SliverToBoxAdapter(
                  child: Panel(
                    padding: EdgeInsets.zero,
                    child: StatePanel(
                      icon: docs.isEmpty
                          ? Icons.folder_open_outlined
                          : Icons.search_off,
                      title: docs.isEmpty
                          ? 'Chưa có tài liệu'
                          : 'Không tìm thấy tài liệu',
                      message: docs.isEmpty
                          ? 'Word và PDF đã lưu sẽ xuất hiện ở đây.'
                          : 'Thử tìm bằng tên khác.',
                    ),
                  ),
                )
              : grid
              ? SliverGrid.builder(
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 230,
                    mainAxisExtent: 214,
                    crossAxisSpacing: 10,
                    mainAxisSpacing: 10,
                  ),
                  itemCount: shown.length,
                  itemBuilder: (_, i) {
                    final doc = shown[i];
                    return GridDocCard(
                      key: ValueKey(doc.id),
                      store: widget.store,
                      owner: widget.owner,
                      doc: doc,
                      onAction: (value) => action(doc, value),
                    );
                  },
                )
              : SliverList.builder(
                  itemCount: shown.length,
                  itemBuilder: (_, i) => Padding(
                    key: ValueKey(shown[i].id),
                    padding: const EdgeInsets.only(bottom: 9),
                    child: docCard(shown[i]),
                  ),
                ),
        ),
      ],
    );
  }

  Widget docCard(SavedScan doc) => DocCard(
    store: widget.store,
    owner: widget.owner,
    doc: doc,
    onAction: (value) => action(doc, value),
  );

  Widget navItem(HomeTab target, IconData icon, String label) => Expanded(
    child: _HomeNavItem(
      icon: icon,
      label: label,
      selected: tab == target,
      onTap: () {
        FocusScope.of(context).unfocus();
        setState(() => tab = target);
      },
    ),
  );

  @override
  Widget build(BuildContext context) {
    final docs = widget.store.list(widget.owner);
    final largeText = MediaQuery.textScalerOf(context).scale(12) > 17;
    return Scaffold(
      appBar: AppBar(
        title: const Row(
          children: [BrandMark(size: 34), SizedBox(width: 10), Text('ScanPDF')],
        ),
      ),
      body: SafeArea(
        top: false,
        minimum: const EdgeInsets.only(bottom: 32),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 920),
            child: switch (tab) {
              HomeTab.dashboard => dashboard(context, docs),
              HomeTab.tools => toolsList(context),
              HomeTab.files => files(docs),
              HomeTab.account => AccountView(
                store: widget.store,
                owner: widget.owner,
                onRefresh: () => setState(() {}),
                onSignOut: widget.onSignOut,
              ),
            },
          ),
        ),
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerDocked,
      floatingActionButton: _ScanButton(
        onPressed: launching ? null : () => scan(source: ScanSource.camera),
      ),
      bottomNavigationBar: BottomAppBar(
        color: Theme.of(context).colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        shadowColor: accent.withValues(alpha: .19),
        elevation: 5,
        height: largeText ? 88 : 72,
        padding: EdgeInsets.zero,
        shape: const CircularNotchedRectangle(),
        notchMargin: 6,
        child: Row(
          children: [
            navItem(HomeTab.dashboard, Icons.dashboard_outlined, 'Tổng quan'),
            navItem(HomeTab.tools, Icons.widgets_outlined, 'Công cụ'),
            SizedBox(
              width: largeText ? 96 : 74,
              child: Align(
                alignment: Alignment.bottomCenter,
                child: InkWell(
                  excludeFromSemantics: true,
                  onTap: launching
                      ? null
                      : () => scan(source: ScanSource.camera),
                  child: const ExcludeSemantics(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(4, 4, 4, 8),
                      child: Text(
                        'Quét mới',
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        style: TextStyle(
                          fontSize: 12,
                          color: accent,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            navItem(HomeTab.files, Icons.folder_outlined, 'Tệp'),
            navItem(HomeTab.account, Icons.person_outline, 'Tài khoản'),
          ],
        ),
      ),
    );
  }
}

class _ScanButton extends StatefulWidget {
  const _ScanButton({required this.onPressed});

  final VoidCallback? onPressed;

  @override
  State<_ScanButton> createState() => _ScanButtonState();
}

class _ScanButtonState extends State<_ScanButton> {
  static const _shape = CircleBorder(
    side: BorderSide(color: mintOutline, width: 1.5),
  );
  static const _gloss = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xffeefbf5), mint, Color(0xff91d4bb)],
    stops: [0, .48, 1],
  );
  int? _pressedPointer;

  @override
  void didUpdateWidget(covariant _ScanButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onPressed == null) _pressedPointer = null;
  }

  void _release(PointerEvent event) {
    if (_pressedPointer == event.pointer) {
      setState(() => _pressedPointer = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onPressed != null;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final pressed = _pressedPointer != null;
    return Tooltip(
      message: 'Mở máy quét',
      child: Semantics(
        button: true,
        enabled: enabled,
        child: SizedBox.square(
          dimension: 64,
          child: Listener(
            onPointerDown: enabled && !reduceMotion
                ? (event) {
                    if (event.buttons == kPrimaryButton &&
                        _pressedPointer == null) {
                      setState(() => _pressedPointer = event.pointer);
                    }
                  }
                : null,
            onPointerUp: _release,
            onPointerCancel: _release,
            child: TweenAnimationBuilder<double>(
              duration: reduceMotion
                  ? Duration.zero
                  : Duration(milliseconds: pressed ? 90 : 140),
              curve: Curves.easeOutCubic,
              tween: Tween<double>(
                begin: 1,
                end: pressed && !reduceMotion ? .95 : 1,
              ),
              builder: (context, scale, child) => Transform.scale(
                scale: scale,
                transformHitTests: false,
                child: child,
              ),
              child: Material(
                color: mist,
                shape: _shape,
                elevation: enabled ? 6 : 0,
                shadowColor: const Color(0x99315e50),
                clipBehavior: Clip.antiAlias,
                child: Ink(
                  decoration: ShapeDecoration(
                    shape: const CircleBorder(),
                    gradient: enabled ? _gloss : null,
                  ),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    splashFactory: reduceMotion ? NoSplash.splashFactory : null,
                    onTap: widget.onPressed,
                    child: const Icon(
                      Icons.document_scanner_outlined,
                      color: accent,
                      size: 30,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _HomeNavItem extends StatelessWidget {
  const _HomeNavItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    selected: selected,
    button: true,
    child: InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color: selected ? accentWash : Colors.transparent,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                child: Icon(icon, size: 21, color: selected ? accent : muted),
              ),
            ),
            Text(
              label,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                height: 1.2,
                fontWeight: FontWeight.w700,
                color: selected ? accent : muted,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _DocumentThumbnail extends StatefulWidget {
  _DocumentThumbnail({
    required this.store,
    required this.owner,
    required this.doc,
    required this.fit,
    required this.cacheWidth,
    this.iconSize,
  }) : super(key: ValueKey((store, owner, doc.id)));

  final ScanStore store;
  final String owner;
  final SavedScan doc;
  final BoxFit fit;
  final int cacheWidth;
  final double? iconSize;

  @override
  State<_DocumentThumbnail> createState() => _DocumentThumbnailState();
}

class _DocumentThumbnailState extends State<_DocumentThumbnail> {
  late final thumbnail = widget.store.page(widget.owner, widget.doc, 0);

  @override
  Widget build(BuildContext context) {
    if (widget.doc.isWord) {
      return Icon(
        Icons.description_outlined,
        color: accent,
        size: widget.iconSize,
      );
    }
    return FutureBuilder<Uint8List>(
      future: thumbnail,
      builder: (_, snapshot) => snapshot.hasData
          ? Image.memory(
              snapshot.data!,
              fit: widget.fit,
              cacheWidth: widget.cacheWidth,
            )
          : Icon(
              Icons.picture_as_pdf_outlined,
              color: accent,
              size: widget.iconSize,
            ),
    );
  }
}

class GridDocCard extends StatelessWidget {
  const GridDocCard({
    super.key,
    required this.store,
    required this.owner,
    required this.doc,
    required this.onAction,
  });
  final ScanStore store;
  final String owner;
  final SavedScan doc;
  final ValueChanged<DocAction> onAction;
  @override
  Widget build(BuildContext context) => Panel(
    padding: const EdgeInsets.all(8),
    child: Column(
      children: [
        Expanded(
          child: InkWell(
            onTap: () => onAction(DocAction.open),
            child: SizedBox.expand(
              child: _DocumentThumbnail(
                store: store,
                owner: owner,
                doc: doc,
                fit: BoxFit.contain,
                cacheWidth: 240,
              ),
            ),
          ),
        ),
        const Divider(height: 10),
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    doc.filename,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  Text(
                    _documentSummary(doc),
                    style: const TextStyle(fontSize: 12, color: muted),
                  ),
                  const Text(
                    'Đã lưu trên máy',
                    style: TextStyle(fontSize: 11, color: green),
                  ),
                ],
              ),
            ),
            PopupMenuButton<DocAction>(
              tooltip: 'Tùy chọn tài liệu',
              itemBuilder: (_) =>
                  documentMenu(includeSave: !store.inMemory, word: doc.isWord),
              onSelected: onAction,
            ),
          ],
        ),
      ],
    ),
  );
}

class DocCard extends StatelessWidget {
  const DocCard({
    super.key,
    required this.store,
    required this.owner,
    required this.doc,
    required this.onAction,
  });
  final ScanStore store;
  final String owner;
  final SavedScan doc;
  final ValueChanged<DocAction> onAction;
  @override
  Widget build(BuildContext context) {
    final date = MaterialLocalizations.of(
      context,
    ).formatCompactDate(doc.created);
    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        side: const BorderSide(color: line),
        borderRadius: BorderRadius.circular(14),
      ),
      child: InkWell(
        onTap: () => onAction(DocAction.open),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 10, 1, 10),
          child: Row(
            children: [
              Container(
                width: 54,
                height: 70,
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  color: mist,
                  border: Border.all(color: line),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: _DocumentThumbnail(
                  store: store,
                  owner: owner,
                  doc: doc,
                  fit: BoxFit.cover,
                  cacheWidth: 140,
                  iconSize: 23,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      doc.filename,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${_documentSummary(doc)} • $date',
                      style: const TextStyle(fontSize: 12, color: muted),
                    ),
                    const SizedBox(height: 5),
                    const Text(
                      '✓  Đã lưu trên máy',
                      style: TextStyle(
                        fontSize: 11,
                        color: green,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              PopupMenuButton<DocAction>(
                tooltip: 'Tùy chọn tài liệu',
                itemBuilder: (_) => documentMenu(
                  includeSave: !store.inMemory,
                  word: doc.isWord,
                ),
                onSelected: onAction,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class PdfViewer extends StatefulWidget {
  const PdfViewer({
    super.key,
    required this.store,
    required this.owner,
    required this.initial,
  });
  final ScanStore store;
  final String owner;
  final SavedScan initial;
  @override
  State<PdfViewer> createState() => _PdfViewerState();
}

class _PdfViewerState extends State<PdfViewer> {
  late SavedScan doc = widget.initial;
  final pageController = PageController();
  final transform = TransformationController();
  double zoom = 1;
  final pages = <int, Future<Uint8List>>{};
  Future<engine.PdfDocument>? _document;

  Future<engine.PdfDocument> pdfDocument() {
    return _document ??= (() async {
      try {
        return await openPdf(await widget.store.pdf(widget.owner, doc));
      } catch (_) {
        _document = null;
        rethrow;
      }
    })();
  }

  Future<Uint8List> pageImage(int index) {
    final load = pages.remove(index) ?? _loadPage(index);
    pages[index] = load;
    if (pages.length > 10) pages.remove(pages.keys.first);
    return load;
  }

  Future<Uint8List> _loadPage(int index) async {
    if (!doc.imported) return widget.store.page(widget.owner, doc, index);
    final pdf = await pdfDocument();
    if (!mounted) throw StateError('PDF viewer was closed');
    return pdfPageJpeg(pdf.pages[index]);
  }

  Future<void> findText() async {
    final selected = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _PdfFindSheet(document: pdfDocument),
    );
    if (mounted && selected != null && pageController.hasClients) {
      pageController.jumpToPage(selected);
    }
  }

  Future<void> readCurrentPage() async {
    if (busy) return;
    final session = accountSession(context, widget.owner);
    if (session == null) {
      notice(context, 'Đăng nhập để dùng OCR trực tuyến.');
      return;
    }
    final pageIndex = index;
    setState(() => busy = true);
    try {
      if (!await confirmOcrUpload(context) || !mounted) return;
      final bytes = doc.imported
          ? await pdfPageJpeg(
              (await pdfDocument()).pages[pageIndex],
              maxSide: ocrImageMaxSide,
              quality: ocrJpegQuality,
            )
          : await pageImage(pageIndex);
      final lines = await recognizeScan(session, bytes);
      if (mounted) {
        await screen<void>(
          context,
          OcrReview(initial: lines, forExport: false),
        );
      }
    } catch (failure) {
      if (mounted) notice(context, ocrError(failure));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> openTools(PdfTool tool) async {
    final result = await screen<SavedScan>(
      context,
      PdfToolsScreen(
        store: widget.store,
        owner: widget.owner,
        tool: tool,
        initial: doc,
        initialPage: index,
      ),
    );
    if (mounted && result != null) {
      await screen<void>(
        context,
        SavedResult(store: widget.store, owner: widget.owner, doc: result),
      );
    }
  }

  Future<void> exportPdfText() async {
    if (busy) return;
    final session = accountSession(context, widget.owner);
    if (session == null) {
      notice(context, 'Đăng nhập để dùng OCR trực tuyến.');
      return;
    }
    setState(() => busy = true);
    try {
      final pdf = await pdfDocument();
      if (!mounted) return;
      if (pdf.pages.isEmpty) {
        notice(context, 'PDF này không có trang để nhận dạng.');
        return;
      }
      await screen<void>(
        context,
        TextExportScreen(
          pageCount: pdf.pages.length,
          loadPage: (index, {required maxSide, required quality}) =>
              pdfPageJpeg(pdf.pages[index], maxSide: maxSide, quality: quality),
          session: session,
          store: widget.store,
          owner: widget.owner,
        ),
      );
    } catch (_) {
      if (mounted) notice(context, 'Không thể mở PDF để nhận dạng chữ.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  int index = 0;
  bool busy = false;

  @override
  void dispose() {
    final current = _document;
    if (current != null) {
      unawaited(current.then((pdf) => pdf.dispose()).catchError((Object _) {}));
    }
    pageController.dispose();
    transform.dispose();
    super.dispose();
  }

  void setZoom(double value) {
    final scale = value.clamp(1.0, 4.0);
    transform.value = Matrix4.diagonal3Values(scale, scale, 1);
    setState(() => zoom = scale);
  }

  Future<void> details() => showModalBottomSheet<void>(
    context: context,
    builder: (_) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SectionTitle('Chi tiết tệp', subtitle: doc.filename),
            ListTile(
              leading: const Icon(Icons.description_outlined),
              title: const Text('Định dạng'),
              subtitle: Text(
                doc.format == ScanFileFormat.textPdf
                    ? 'PDF văn bản • ${doc.paper.label}'
                    : doc.imported
                    ? 'PDF nhập từ tệp'
                    : doc.searchable
                    ? 'PDF có lớp chữ • ${doc.paper.label}'
                    : 'PDF dạng ảnh • ${doc.paper.label}',
              ),
            ),
            ListTile(
              leading: const Icon(Icons.layers_outlined),
              title: const Text('Số trang và dung lượng'),
              subtitle: Text('${doc.count} trang • ${fileSize(doc.size)}'),
            ),
            const ListTile(
              leading: Icon(Icons.offline_pin_outlined, color: green),
              title: Text('Đã lưu trên máy'),
            ),
          ],
        ),
      ),
    ),
  );

  void viewerTools() => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (sheet) => SafeArea(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (accountSession(sheet, widget.owner) case final session?)
              UploadControls(
                session: session,
                owner: widget.owner,
                store: widget.store,
                doc: doc,
              ),
            if (ocrAvailable)
              ListTile(
                leading: const Icon(Icons.document_scanner_outlined),
                title: const Text('OCR trang hiện tại'),
                onTap: () {
                  Navigator.pop(sheet);
                  unawaited(readCurrentPage());
                },
              ),
            if (ocrAvailable)
              ListTile(
                leading: const Icon(Icons.text_fields),
                title: const Text('OCR toàn bộ PDF'),
                subtitle: const Text(
                  'Sửa chữ từng trang và xuất Word hoặc PDF',
                ),
                onTap: () {
                  Navigator.pop(sheet);
                  unawaited(exportPdfText());
                },
              ),
            if (canSaveCopy && !widget.store.inMemory)
              ListTile(
                leading: const Icon(Icons.save_alt),
                title: const Text('Lưu bản sao'),
                onTap: () {
                  Navigator.pop(sheet);
                  unawaited(action(DocAction.saveCopy));
                },
              ),
            if (pdfToolsAvailable)
              for (final tool in [
                PdfTool.mark,
                PdfTool.compress,
                PdfTool.merge,
                PdfTool.extract,
              ])
                ListTile(
                  leading: Icon(tool.icon),
                  title: Text(tool.title),
                  onTap: () {
                    Navigator.pop(sheet);
                    unawaited(openTools(tool));
                  },
                ),
            ListTile(
              leading: const Icon(Icons.print_outlined),
              title: const Text('In tài liệu · Mẫu'),
              onTap: () {
                Navigator.pop(sheet);
                previewFeature(
                  context,
                  'In tài liệu',
                  'Màn hình minh họa. Bạn có thể chia sẻ PDF tới ứng dụng có hỗ trợ in.',
                );
              },
            ),
            ListTile(
              leading: const Icon(Icons.info_outline),
              title: const Text('Chi tiết tệp'),
              onTap: () {
                Navigator.pop(sheet);
                details();
              },
            ),
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('Đổi tên tệp'),
              onTap: () {
                Navigator.pop(sheet);
                action(DocAction.rename);
              },
            ),
            ListTile(
              leading: const Icon(Icons.file_download_outlined),
              title: const Text('Xuất ảnh trang hiện tại'),
              onTap: () {
                Navigator.pop(sheet);
                unawaited(sharePage());
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline, color: accent),
              title: const Text('Xóa tài liệu'),
              onTap: () {
                Navigator.pop(sheet);
                action(DocAction.delete);
              },
            ),
          ],
        ),
      ),
    ),
  );

  Future<void> sharePage() async {
    try {
      final pageIndex = index;
      final bytes = await pageImage(pageIndex);
      final name = '${doc.name}-trang-${pageIndex + 1}.jpg';
      await Share.shareXFiles(
        [XFile.fromData(bytes, mimeType: 'image/jpeg', name: name)],
        fileNameOverrides: [name],
      );
    } catch (_) {
      if (mounted) notice(context, 'Không thể xuất ảnh trang hiện tại.');
    }
  }

  Future<void> pickPage() async {
    final target = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: FractionallySizedBox(
          heightFactor: .72,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: SectionTitle(
                  'Chuyển đến trang',
                  subtitle: '${doc.count} trang • ${doc.filename}',
                ),
              ),
              Expanded(
                child: GridView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 135,
                    mainAxisExtent: 152,
                    crossAxisSpacing: 8,
                    mainAxisSpacing: 8,
                  ),
                  itemCount: doc.count,
                  itemBuilder: (context, i) => OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      backgroundColor: index == i ? accentWash : Colors.white,
                      side: BorderSide(color: index == i ? accent : line),
                      padding: const EdgeInsets.all(6),
                    ),
                    onPressed: () => Navigator.pop(sheetContext, i),
                    child: Column(
                      children: [
                        Expanded(
                          child: FutureBuilder<Uint8List>(
                            future: pageImage(i),
                            builder: (_, result) {
                              return result.hasData
                                  ? Image.memory(
                                      result.data!,
                                      fit: BoxFit.contain,
                                      cacheWidth: 145,
                                    )
                                  : const Icon(Icons.description_outlined);
                            },
                          ),
                        ),
                        const SizedBox(height: 5),
                        Text('Trang ${i + 1}', maxLines: 1),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (mounted && target != null && pageController.hasClients) {
      pageController.jumpToPage(target);
    }
  }

  Future<void> action(DocAction action) async {
    if (busy) return;
    if (action == DocAction.share) {
      return shareScan(context, widget.store, widget.owner, doc);
    }
    if (action == DocAction.saveCopy) {
      return saveScanCopy(context, widget.store, widget.owner, doc);
    }
    try {
      if (action == DocAction.rename) {
        final name = await requestName(context, doc);
        if (!mounted || name == null || name == doc.name) return;
        setState(() => busy = true);
        final updated = await widget.store.rename(widget.owner, doc, name);
        if (mounted) {
          setState(() => doc = updated);
          notice(context, 'Đã đổi tên tài liệu');
        }
        return;
      }
      if (action == DocAction.delete) {
        if (!await confirmDelete(context, doc) || !mounted) return;
        setState(() => busy = true);
        await widget.store.delete(widget.owner, doc);
        if (mounted) {
          notice(context, 'Đã xóa tài liệu');
          Navigator.pop(context);
        }
      }
    } catch (_) {
      if (mounted) notice(context, 'Không thể cập nhật tài liệu');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(doc.filename, maxLines: 1, overflow: TextOverflow.ellipsis),
      actions: [
        if (pdfToolsAvailable && (doc.searchable || doc.imported))
          IconButton(
            tooltip: 'Tìm trong PDF',
            onPressed: findText,
            icon: const Icon(Icons.search),
          ),
        IconButton(
          tooltip: 'Chia sẻ PDF',
          onPressed: busy ? null : () => action(DocAction.share),
          icon: const Icon(Icons.share_outlined),
        ),
        IconButton(
          tooltip: 'Tùy chọn tài liệu',
          icon: const Icon(Icons.more_vert),
          onPressed: busy ? null : viewerTools,
        ),
      ],
    ),
    body: Column(
      children: [
        if (busy) const LinearProgressIndicator(),
        Container(
          color: mist,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            children: [
              const Icon(Icons.check_circle_outline, size: 16, color: green),
              const SizedBox(width: 7),
              const Expanded(
                child: Text(
                  'Đã lưu trên máy',
                  style: TextStyle(color: muted, fontSize: 12),
                ),
              ),
              Text(
                'PDF  •  ${fileSize(doc.size)}',
                style: const TextStyle(color: muted, fontSize: 12),
              ),
            ],
          ),
        ),
        Expanded(
          child: ColoredBox(
            color: mist,
            child: PageView.builder(
              controller: pageController,
              scrollDirection: Axis.vertical,
              itemCount: doc.count,
              onPageChanged: (i) {
                setState(() => index = i);
                setZoom(1);
              },
              itemBuilder: (context, i) => FutureBuilder<Uint8List>(
                future: pageImage(i),
                builder: (context, s) {
                  if (s.hasError) {
                    return StatePanel(
                      icon: Icons.broken_image_outlined,
                      title: 'Không thể mở trang PDF',
                      message: 'Tệp xem trước có thể chưa được lưu đầy đủ.',
                      action: OutlinedButton(
                        onPressed: () => setState(() => pages.remove(i)),
                        child: const Text('Thử lại'),
                      ),
                    );
                  }
                  if (!s.hasData) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  return InteractiveViewer(
                    transformationController: i == index ? transform : null,
                    onInteractionEnd: (_) {
                      if (i == index) {
                        setState(
                          () => zoom = transform.value.getMaxScaleOnAxis(),
                        );
                      }
                    },
                    minScale: 1,
                    maxScale: 4,
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: doc.paper == PdfPaper.original
                            ? Image.memory(s.data!, fit: BoxFit.contain)
                            : AspectRatio(
                                aspectRatio: doc.paper == PdfPaper.letter
                                    ? 8.5 / 11
                                    : 210 / 297,
                                child: ColoredBox(
                                  color: Colors.white,
                                  child: Padding(
                                    padding: const EdgeInsets.all(12),
                                    child: Image.memory(
                                      s.data!,
                                      fit: BoxFit.contain,
                                    ),
                                  ),
                                ),
                              ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
        Material(
          color: mist,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                tooltip: 'Thu nhỏ',
                onPressed: zoom <= 1 ? null : () => setZoom(zoom - .25),
                icon: const Icon(Icons.remove),
              ),
              Text('${(zoom * 100).round()}%'),
              IconButton(
                tooltip: 'Phóng to',
                onPressed: zoom >= 4 ? null : () => setZoom(zoom + .25),
                icon: const Icon(Icons.add),
              ),
              IconButton(
                tooltip: 'Vừa trang',
                onPressed: () => setZoom(1),
                icon: const Icon(Icons.fit_screen),
              ),
            ],
          ),
        ),
      ],
    ),
    bottomNavigationBar: CommandBar(
      child: Row(
        children: [
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              heightFactor: 1,
              child: TextButton.icon(
                onPressed: busy ? null : pickPage,
                icon: const Icon(Icons.grid_view_outlined, size: 18),
                label: Text('Trang ${index + 1} / ${doc.count}'),
              ),
            ),
          ),
          FilledButton.icon(
            onPressed: busy ? null : () => action(DocAction.share),
            icon: const Icon(Icons.share_outlined),
            label: const Text('Chia sẻ PDF'),
          ),
        ],
      ),
    ),
  );
}

class _PdfFindSheet extends StatefulWidget {
  const _PdfFindSheet({required this.document});
  final Future<engine.PdfDocument> Function() document;
  @override
  State<_PdfFindSheet> createState() => _PdfFindSheetState();
}

class _PdfFindSheetState extends State<_PdfFindSheet> {
  final query = TextEditingController();
  List<int>? matches;
  String? error;
  bool searching = false;

  @override
  void dispose() {
    query.dispose();
    super.dispose();
  }

  Future<void> find() async {
    final value = query.text.trim().toLowerCase();
    if (value.isEmpty || searching) return;
    setState(() {
      searching = true;
      matches = null;
      error = null;
    });
    try {
      final document = await widget.document();
      final found = <int>[];
      for (final (i, page) in document.pages.indexed) {
        if (!mounted) return;
        final text = await page.loadText();
        if (text?.fullText.toLowerCase().contains(value) ?? false) found.add(i);
      }
      if (mounted) setState(() => matches = found);
    } catch (_) {
      if (mounted) setState(() => error = 'Không thể đọc lớp chữ của PDF.');
    } finally {
      if (mounted) setState(() => searching = false);
    }
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    child: Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        0,
        16,
        MediaQuery.viewInsetsOf(context).bottom + 12,
      ),
      child: SizedBox(
        height: 300,
        child: Column(
          children: [
            TextField(
              controller: query,
              enabled: !searching,
              maxLength: 120,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => find(),
              decoration: InputDecoration(
                labelText: 'Tìm trong PDF',
                counterText: '',
                suffixIcon: IconButton(
                  tooltip: 'Tìm chữ',
                  onPressed: searching ? null : find,
                  icon: const Icon(Icons.search),
                ),
              ),
            ),
            if (searching) const LinearProgressIndicator(),
            if (error != null) ListTile(title: Text(error!)),
            if (matches case final pages?)
              Expanded(
                child: pages.isEmpty
                    ? const Center(child: Text('Không tìm thấy chữ phù hợp.'))
                    : ListView.builder(
                        itemCount: pages.length,
                        itemBuilder: (_, i) => ListTile(
                          leading: const Icon(Icons.description_outlined),
                          title: Text('Trang ${pages[i] + 1}'),
                          onTap: () => Navigator.pop(context, pages[i]),
                        ),
                      ),
              ),
          ],
        ),
      ),
    ),
  );
}
