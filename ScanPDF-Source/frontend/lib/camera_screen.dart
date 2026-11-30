import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart' show DeviceOrientation;

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import 'common.dart';
import 'scan_data.dart';

class CameraScreen extends StatefulWidget {
  const CameraScreen({super.key, this.sample, this.limit = 50, this.onChanged});
  final ScanPage? sample;
  final int limit;
  final void Function(List<ScanPage>)? onChanged;
  @override
  State<CameraScreen> createState() => _CameraScreenState();
}

class _CameraScreenState extends State<CameraScreen>
    with WidgetsBindingObserver {
  CameraController? camera;
  final pages = <ScanPage>[];
  bool ready = false, busy = false, torch = false;
  ScanPage? captured;
  String? error;
  bool opening = false;
  Future<void>? closing;
  bool automatic = true;
  int guide = 0;
  bool autoCapture = false, processingFrame = false, streamChanging = false;
  List<Offset>? liveCorners;
  final frameClock = Stopwatch()..start();
  int lastFrame = 0, stableFrames = 0;

  void pagesChanged() => widget.onChanged?.call(List.of(pages));
  @override
  void initState() {
    super.initState();
    if (widget.sample != null) {
      ready = true;
      return;
    }
    WidgetsBinding.instance.addObserver(this);
    unawaited(start());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(camera?.dispose());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (widget.sample != null) return;
    if (state != AppLifecycleState.resumed && camera != null) {
      final old = camera!;
      setState(() {
        ready = false;
        camera = null;
        torch = false;
        liveCorners = null;
        stableFrames = 0;
      });
      closing = old.dispose().catchError((Object _) {});
    } else if (state == AppLifecycleState.resumed &&
        camera == null &&
        !ready &&
        error == null) {
      unawaited(start());
    }
  }

  bool get backgrounded => switch (WidgetsBinding.instance.lifecycleState) {
    AppLifecycleState.hidden ||
    AppLifecycleState.paused ||
    AppLifecycleState.detached => true,
    _ => false,
  };

  Future<void> start() async {
    // The permission dialog can send a resume event before initialize returns.
    if (!mounted || opening || camera != null) return;
    opening = true;
    setState(() => error = null);
    CameraController? next;
    var releasedInBackground = false;
    try {
      if (closing case final pending?) {
        await pending;
        closing = null;
      }
      if (!mounted) return;
      final options = await availableCameras();
      if (!mounted || backgrounded) return;
      if (options.isEmpty) throw CameraException('no_camera', '');
      next = CameraController(
        options.firstWhere(
          (o) => o.lensDirection == CameraLensDirection.back,
          orElse: () => options.first,
        ),
        ResolutionPreset.high,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.yuv420,
      );
      await next.initialize();
      if (!mounted || backgrounded) {
        releasedInBackground = mounted;
        await next.dispose();
        return;
      }
      setState(() {
        camera = next;
        ready = true;
      });
      await syncStream();
    } on CameraException catch (e) {
      await next?.dispose();
      if (!mounted) return;
      setState(
        () => error = switch (e.code) {
          'CameraAccessDenied' ||
          'CameraAccessDeniedWithoutPrompt' ||
          'CameraAccessRestricted' =>
            'Chưa có quyền camera. Bạn có thể cấp quyền trong cài đặt hoặc quay lại để chọn ảnh.',
          'no_camera' => 'Không tìm thấy camera trên thiết bị này.',
          _ => 'Không thể mở camera. Kiểm tra quyền truy cập rồi thử lại.',
        },
      );
    } catch (_) {
      await next?.dispose();
      if (mounted) {
        setState(() => error = 'Không thể mở camera trên thiết bị này.');
      }
    } finally {
      opening = false;
      if (releasedInBackground && mounted && !backgrounded && error == null) {
        unawaited(start());
      }
    }
  }

  Future<void> syncStream() async {
    final current = camera;
    if (current == null || streamChanging || !current.value.isInitialized) {
      return;
    }
    streamChanging = true;
    try {
      final shouldStream =
          automatic && !busy && captured == null && pages.length < widget.limit;
      if (shouldStream && !current.value.isStreamingImages) {
        await current.startImageStream(
          (frame) => unawaited(guideFrame(current, frame)),
        );
      } else if (!shouldStream && current.value.isStreamingImages) {
        await current.stopImageStream();
      }
    } catch (_) {
      // Manual capture remains available on cameras without a supported stream.
    } finally {
      streamChanging = false;
    }
  }

  Future<void> guideFrame(CameraController current, CameraImage frame) async {
    if (!mounted ||
        camera != current ||
        busy ||
        !automatic ||
        captured != null ||
        processingFrame ||
        frameClock.elapsedMilliseconds - lastFrame < 180 ||
        frame.planes.isEmpty) {
      return;
    }
    processingFrame = true;
    lastFrame = frameClock.elapsedMilliseconds;
    try {
      final plane = frame.planes.first;
      final stride = plane.bytesPerPixel ?? 1;
      final factor = math.min(1.0, 160 / math.max(frame.width, frame.height));
      final w = (frame.width * factor).round();
      final h = (frame.height * factor).round();
      if (w < 16 || h < 16 || frame.format.group != ImageFormatGroup.yuv420) {
        return;
      }
      final pixels = Uint8List(w * h);
      for (var y = 0; y < h; y++) {
        final offset = (y * frame.height ~/ h) * plane.bytesPerRow;
        for (var x = 0; x < w; x++) {
          pixels[y * w + x] =
              plane.bytes[offset + (x * frame.width ~/ w) * stride];
        }
      }
      final detected = await detectPaperFrame(pixels, w, h);
      if (!mounted ||
          camera != current ||
          busy ||
          captured != null ||
          !automatic) {
        return;
      }
      final old = liveCorners;
      final next = detected?.map((p) => previewPoint(p, current)).toList();
      final steady =
          next != null &&
          old != null &&
          next.indexed.every(
            (part) => (part.$2 - old[part.$1]).distance < .035,
          );
      stableFrames = steady ? stableFrames + 1 : 0;
      if (next != null || old != null) setState(() => liveCorners = next);
      if (stableFrames >= 3 && autoCapture && !streamChanging) {
        unawaited(capture());
      }
    } catch (_) {
      if (mounted && liveCorners != null) setState(() => liveCorners = null);
      stableFrames = 0;
    } finally {
      processingFrame = false;
    }
  }

  Offset previewPoint(Offset point, CameraController current) {
    final device = switch (current.value.deviceOrientation) {
      DeviceOrientation.portraitUp => 0,
      DeviceOrientation.landscapeLeft => 90,
      DeviceOrientation.portraitDown => 180,
      DeviceOrientation.landscapeRight => 270,
    };
    final front =
        current.description.lensDirection == CameraLensDirection.front;
    final rotation =
        (current.description.sensorOrientation + (front ? device : -device)) %
        360;
    final rotated = switch (rotation) {
      90 => Offset(1 - point.dy, point.dx),
      180 => Offset(1 - point.dx, 1 - point.dy),
      270 => Offset(point.dy, 1 - point.dx),
      _ => point,
    };
    return front ? Offset(1 - rotated.dx, rotated.dy) : rotated;
  }

  void resetGuide() {
    liveCorners = null;
    stableFrames = 0;
  }

  Future<void> capture() async {
    final current = camera;
    final sample = widget.sample;
    if ((current == null && sample == null) ||
        !ready ||
        busy ||
        streamChanging ||
        pages.length >= widget.limit) {
      return;
    }
    setState(() {
      busy = true;
      resetGuide();
    });
    try {
      if (current?.value.isStreamingImages == true) {
        await current!.stopImageStream();
      }
      final data =
          sample?.bytes ??
          await normalizePhoto(
            await (await current!.takePicture()).readAsBytes(),
          );
      final corners = automatic ? await detectPaper(data) : null;
      if (mounted) {
        setState(
          () => captured = ScanPage(data, corners: corners ?? fullCorners),
        );
      }
    } catch (_) {
      if (mounted) notice(context, 'Không chụp được ảnh. Vui lòng thử lại.');
    } finally {
      if (mounted) {
        setState(() => busy = false);
        unawaited(syncStream());
      }
    }
  }

  Future<void> importPhotos() async {
    if (busy || pages.length >= widget.limit) return;
    if (widget.sample case final sample?) {
      setState(() => pages.add(sample));
      pagesChanged();
      return;
    }
    setState(() => busy = true);
    try {
      final images = await ImagePicker().pickMultiImage(
        maxWidth: 2400,
        maxHeight: 2400,
      );
      final imported = <ScanPage>[];
      var skipped = 0;
      for (final image in images.take(widget.limit - pages.length)) {
        try {
          imported.add(
            ScanPage(await normalizePhoto(await image.readAsBytes())),
          );
        } catch (_) {
          skipped++;
        }
      }
      if (!mounted) return;
      setState(() => pages.addAll(imported));
      if (imported.isNotEmpty) pagesChanged();
      if (skipped > 0) notice(context, 'Không thể mở $skipped ảnh đã chọn.');
    } catch (_) {
      if (mounted) notice(context, 'Không thể mở thư viện ảnh.');
    } finally {
      if (mounted) {
        setState(() => busy = false);
        unawaited(syncStream());
      }
    }
  }

  Future<void> flash() async {
    try {
      await camera!.setFlashMode(torch ? FlashMode.off : FlashMode.torch);
      if (mounted) setState(() => torch = !torch);
    } catch (_) {
      if (mounted) notice(context, 'Camera này không hỗ trợ bật đèn');
    }
  }

  @override
  Widget build(BuildContext context) => Theme(
    data: scanTheme(dark: true),
    child: Builder(
      builder: (context) => PopScope(
        canPop: pages.isEmpty && captured == null,
        onPopInvokedWithResult: (didPop, _) async {
          if (didPop) return;
          if (captured != null) {
            setState(() => captured = null);
            unawaited(syncStream());
            return;
          }
          if (await confirm(
                context,
                title: 'Bỏ các ảnh vừa chụp?',
                detail: 'Các ảnh chưa được thêm vào tài liệu.',
                accept: 'Bỏ ảnh',
                destructive: true,
                cancel: 'Chụp tiếp',
              ) &&
              context.mounted) {
            widget.onChanged?.call(const []);
            Navigator.pop(context);
          }
        },
        child: Scaffold(
          appBar: AppBar(
            title: Text(
              captured == null
                  ? (widget.sample == null ? 'Máy quét' : 'Máy quét · Mẫu')
                  : 'Xem lại ảnh',
            ),
            actions: [
              if (ready && captured == null && widget.sample == null)
                IconButton(
                  tooltip: torch ? 'Tắt đèn' : 'Bật đèn',
                  onPressed: flash,
                  icon: Icon(torch ? Icons.flash_on : Icons.flash_off),
                ),
            ],
          ),
          body: captured != null
              ? Center(
                  child: Image.memory(captured!.bytes, fit: BoxFit.contain),
                )
              : error != null
              ? StatePanel(
                  icon: Icons.no_photography_outlined,
                  title: 'Camera chưa sẵn sàng',
                  message: error!,
                  action: OutlinedButton(
                    onPressed: start,
                    child: const Text('Thử lại'),
                  ),
                )
              : !ready
              ? const Center(child: CircularProgressIndicator())
              : Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                  child: Column(
                    children: [
                      Text(
                        automatic
                            ? autoCapture
                                  ? 'Giữ yên máy để tự chụp'
                                  : 'Đưa đủ bốn góc vào khung'
                            : 'Đặt tài liệu trong khung · Căn mép thủ công',
                        style: TextStyle(color: Colors.white70),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 8),
                      SegmentedButton<bool>(
                        segments: const [
                          ButtonSegment(value: true, label: Text('Tự động')),
                          ButtonSegment(value: false, label: Text('Thủ công')),
                        ],
                        selected: {automatic},
                        onSelectionChanged: busy
                            ? null
                            : (value) {
                                setState(() {
                                  automatic = value.first;
                                  resetGuide();
                                });
                                unawaited(syncStream());
                              },
                      ),
                      const SizedBox(height: 12),
                      Expanded(
                        child: Center(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(20),
                            child: Stack(
                              alignment: Alignment.center,
                              children: [
                                if (widget.sample case final sample?)
                                  Image.memory(
                                    sample.bytes,
                                    fit: BoxFit.contain,
                                  )
                                else
                                  CameraPreview(camera!),
                                if (liveCorners case final corners?)
                                  Positioned.fill(
                                    child: IgnorePointer(
                                      child: CustomPaint(
                                        painter: _LiveGuide(
                                          corners,
                                          stableFrames > 1,
                                        ),
                                      ),
                                    ),
                                  )
                                else
                                  Positioned.fill(
                                    child: IgnorePointer(
                                      child: FractionallySizedBox(
                                        widthFactor: .8,
                                        heightFactor: [
                                          .82,
                                          .50,
                                          .87,
                                          .72,
                                        ][guide],
                                        child: DecoratedBox(
                                          decoration: BoxDecoration(
                                            border: Border.all(
                                              color: mint,
                                              width: 2,
                                            ),
                                            borderRadius: BorderRadius.circular(
                                              8,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      if (automatic && widget.sample == null)
                        SwitchListTile.adaptive(
                          dense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 4,
                          ),
                          title: const Text('Tự chụp khi khung ổn định'),
                          value: autoCapture,
                          onChanged: busy
                              ? null
                              : (value) => setState(() {
                                  autoCapture = value;
                                  stableFrames = 0;
                                }),
                        ),
                      const SizedBox(height: 8),
                      SizedBox(
                        height: 48,
                        child: ListView(
                          scrollDirection: Axis.horizontal,
                          shrinkWrap: true,
                          children: [
                            for (final (i, label) in [
                              'Tài liệu',
                              'Thẻ',
                              'Hóa đơn',
                              'Sách',
                            ].indexed)
                              Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: ChoiceChip(
                                  label: Text(label),
                                  selected: guide == i,
                                  onSelected: (_) => setState(() => guide = i),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
          bottomNavigationBar: CommandBar(
            child: captured != null
                ? Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () {
                            setState(() => captured = null);
                            unawaited(syncStream());
                          },
                          child: const Text('Chụp lại'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton(
                          onPressed: () {
                            setState(() {
                              pages.add(captured!);
                              captured = null;
                              resetGuide();
                            });
                            pagesChanged();
                            unawaited(syncStream());
                          },
                          child: const Text('Dùng ảnh này'),
                        ),
                      ),
                    ],
                  )
                : Row(
                    children: [
                      Expanded(
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: 'Chọn từ thư viện',
                              icon: const Icon(Icons.photo_library_outlined),
                              onPressed: busy || pages.length >= widget.limit
                                  ? null
                                  : importPhotos,
                            ),
                            Flexible(
                              child: Text(
                                '${pages.length} trang',
                                style: const TextStyle(color: Colors.white70),
                                maxLines: 1,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton.filled(
                        style: IconButton.styleFrom(
                          backgroundColor: mint,
                          foregroundColor: accent,
                          minimumSize: const Size(64, 64),
                        ),
                        tooltip: 'Chụp ảnh',
                        onPressed: ready && !busy && pages.length < widget.limit
                            ? capture
                            : null,
                        icon: busy
                            ? const SizedBox.square(
                                dimension: 22,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: accent,
                                ),
                              )
                            : const Icon(Icons.camera_alt_rounded, size: 28),
                      ),
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerRight,
                          // Keep the footer at the button's height instead
                          // of filling the entire Scaffold on desktop.
                          heightFactor: 1,
                          child: TextButton(
                            onPressed: pages.isEmpty
                                ? null
                                : () => Navigator.pop(context, pages),
                            child: const Text('Tiếp tục'),
                          ),
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    ),
  );
}

class _LiveGuide extends CustomPainter {
  const _LiveGuide(this.corners, this.stable);
  final List<Offset> corners;
  final bool stable;

  @override
  void paint(Canvas canvas, Size size) {
    final poly = corners
        .map((p) => Offset(p.dx * size.width, p.dy * size.height))
        .toList();
    final path = Path()..addPolygon(poly, true);
    final color = stable ? mint : Colors.white;
    canvas.drawPath(path, Paint()..color = color.withValues(alpha: .12));
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5,
    );
    for (final point in poly) {
      canvas.drawCircle(point, 4, Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(_LiveGuide old) =>
      corners != old.corners || stable != old.stable;
}
