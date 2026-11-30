part of 'scan_data.dart';

class ScanDraft {
  const ScanDraft(this.pages, {this.card = false});
  final List<ScanPage> pages;
  final bool card;
}

class ScanDraftStore {
  ScanDraftStore(this._store);
  final ScanStore _store;
  final _ids = Expando<String>();
  final _pending = <String, Future<void>>{};
  static final _id = RegExp(r'^[a-f0-9-]{36}$');

  String _prefix(String owner) =>
      'scanpdf-draft-${sha256.convert(utf8.encode(owner))}-';
  String _manifest(String owner) => '${_prefix(owner)}manifest';

  Future<bool> exists(String owner) async {
    await _pending[owner];
    final key = _manifest(owner);
    if (_store.inMemory) return _store._memory.containsKey(key);
    if (kIsWeb) return _store.prefs.containsKey(key);
    return (await _store._file(key)).exists();
  }

  Future<ScanDraft> read(String owner) async {
    if (!await exists(owner)) return const ScanDraft([]);
    final data =
        jsonDecode(utf8.decode(await _store._read(_manifest(owner)))) as Map;
    final entries = data['pages'] as List;
    if (entries.length > 50) throw const FormatException('Bản nháp quá dài');
    final pages = <ScanPage>[];
    for (final entry in entries.cast<Map>()) {
      final id = entry['id'] as String;
      if (!_id.hasMatch(id)) {
        throw const FormatException('Bản nháp không hợp lệ');
      }
      final bytes = await _store._read('${_prefix(owner)}$id.jpg');
      _ids[bytes] = id;
      final corners = (entry['crop'] as List)
          .cast<List>()
          .map(
            (p) =>
                ui.Offset((p[0] as num).toDouble(), (p[1] as num).toDouble()),
          )
          .toList();
      pages.add(
        ScanPage(
          bytes,
          corners: corners,
          tone: Tone.values.byName(entry['tone'] as String),
          turns: entry['turns'] as int,
          brightness: (entry['brightness'] as num).toDouble(),
          contrast: (entry['contrast'] as num).toDouble(),
        ),
      );
    }
    return ScanDraft(pages, card: data['card'] == true);
  }

  Future<void> write(String owner, List<ScanPage> source, {bool card = false}) {
    final pages = List<ScanPage>.of(source);
    final previous = _pending[owner] ?? Future<void>.value();
    final operation = previous.then(
      (_) => _write(owner, pages, card),
      onError: (Object _, StackTrace _) => _write(owner, pages, card),
    );
    _pending[owner] = operation;
    void finished() {
      if (_pending[owner] == operation) _pending.remove(owner);
    }

    // The caller receives write errors. This continuation only releases the queue.
    unawaited(
      operation.then(
        (_) => finished(),
        onError: (Object _, StackTrace _) => finished(),
      ),
    );
    return operation;
  }

  Future<void> _write(String owner, List<ScanPage> pages, bool card) async {
    final prefix = _prefix(owner);
    final key = _manifest(owner);
    if (pages.isEmpty) {
      await _store._remove(key);
      await _clean(prefix, const {});
      return;
    }
    final entries = <Map<String, Object>>[];
    final keep = <String>{};
    for (final page in pages) {
      final id = _ids[page.bytes] ??= const Uuid().v4();
      final name = '$prefix$id.jpg';
      keep.add(name);
      final stored = _store.inMemory
          ? _store._memory.containsKey(name)
          : kIsWeb
          ? _store.prefs.containsKey(name)
          : await (await _store._file(name)).exists();
      if (!stored) await _atomicWrite(name, page.bytes);
      entries.add({
        'id': id,
        'crop': [
          for (final p in page.corners) [p.dx, p.dy],
        ],
        'tone': page.tone.name,
        'turns': page.turns,
        'brightness': page.brightness,
        'contrast': page.contrast,
      });
    }
    final data = utf8.encode(jsonEncode({'card': card, 'pages': entries}));
    await _atomicWrite(key, data);
    await _clean(prefix, keep);
  }

  Future<void> _atomicWrite(String key, Uint8List bytes) async {
    if (_store.inMemory || kIsWeb) return _store._write(key, bytes);
    final file = await _store._file(key);
    final temp = await _store._file('$key.tmp');
    await temp.writeAsBytes(bytes, flush: true);
    await temp.rename(file.path);
  }

  Future<void> _clean(String prefix, Set<String> keep) async {
    try {
      final List<String> keys;
      if (_store.inMemory) {
        keys = _store._memory.keys.toList();
      } else if (kIsWeb) {
        keys = _store.prefs.getKeys().toList();
      } else {
        final root = await getApplicationDocumentsDirectory();
        keys = await root
            .list(followLinks: false)
            .where((entry) => entry is File)
            .map((entry) => entry.uri.pathSegments.last)
            .toList();
      }
      for (final key in keys) {
        if (key.startsWith(prefix) &&
            (key.endsWith('.jpg') || key.endsWith('.tmp')) &&
            !keep.contains(key)) {
          await _store._remove(key);
        }
      }
    } on FileSystemException {
      // A later draft save retries cleanup.
    }
  }
}
