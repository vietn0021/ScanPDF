import 'package:flutter/material.dart';

const accent = Color(0xff17483e);
const mint = Color(0xffbde9d8);
const accentWash = Color(0xffdff3e9);
const mintOutline = Color(0xff43796b);
const ink = Color(0xff192d29);
const muted = Color(0xff51645f);
const canvas = Color(0xfff8faf9);
const mist = Color(0xffe6efec);
const line = Color(0xffd5e5dd);
const green = Color(0xff1c674d);
const danger = Color(0xffa82335);
const _night = Color(0xff18211f);

const fieldRadius = BorderRadius.all(Radius.circular(12));
const panelRadius = BorderRadius.all(Radius.circular(18));
const modalRadius = BorderRadius.all(Radius.circular(24));
const actionIconSize = 24.0;

ThemeData scanTheme({bool dark = false}) {
  final palette =
      ColorScheme.fromSeed(
        seedColor: accent,
        brightness: dark ? Brightness.dark : Brightness.light,
      ).copyWith(
        primary: dark ? mint : accent,
        onPrimary: dark ? accent : Colors.white,
        primaryContainer: dark ? const Color(0xff2a3c36) : accentWash,
        onPrimaryContainer: dark ? mint : accent,
        secondaryContainer: dark ? const Color(0xff2a3c36) : accentWash,
        onSecondaryContainer: dark ? mint : accent,
        surface: dark ? const Color(0xff232d2a) : Colors.white,
        surfaceContainerLowest: dark ? _night : Colors.white,
        surfaceContainerLow: dark ? const Color(0xff25312d) : canvas,
        surfaceContainer: dark ? const Color(0xff283530) : canvas,
        surfaceContainerHigh: dark ? const Color(0xff2f3b37) : mist,
        surfaceContainerHighest: dark ? const Color(0xff394642) : mist,
        onSurface: dark ? const Color(0xffedf5f1) : ink,
        onSurfaceVariant: dark ? const Color(0xffc2d6d0) : muted,
        outline: dark ? const Color(0xff92aaa1) : mintOutline,
        outlineVariant: dark ? const Color(0xff44544e) : line,
        error: dark ? const Color(0xffffb3b7) : danger,
      );
  const shape = RoundedRectangleBorder(borderRadius: fieldRadius);
  final panelShape = RoundedRectangleBorder(
    borderRadius: panelRadius,
    side: BorderSide(color: palette.outlineVariant),
  );
  return ThemeData(
    useMaterial3: true,
    fontFamily: 'Roboto',
    colorScheme: palette,
    textTheme: const TextTheme(
      bodyMedium: TextStyle(fontSize: 14, height: 1.45),
    ),
    iconTheme: const IconThemeData(size: actionIconSize),
    scaffoldBackgroundColor: dark ? _night : canvas,
    appBarTheme: AppBarTheme(
      backgroundColor: dark ? palette.surface : canvas,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        fontFamily: 'Roboto',
        color: palette.onSurface,
        fontSize: 20,
        letterSpacing: -.45,
        fontWeight: FontWeight.w800,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: dark ? palette.surfaceContainerHigh : Colors.white,
      border: OutlineInputBorder(
        borderRadius: fieldRadius,
        borderSide: BorderSide(color: palette.outlineVariant),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: fieldRadius,
        borderSide: BorderSide(color: palette.outline),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: fieldRadius,
        borderSide: BorderSide(color: palette.primary, width: 1.5),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style:
          FilledButton.styleFrom(
            minimumSize: const Size(48, 52),
            shape: shape,
            backgroundColor: mint,
            foregroundColor: accent,
            textStyle: const TextStyle(
              fontFamily: 'Roboto',
              fontWeight: FontWeight.w700,
            ),
          ).copyWith(
            side: WidgetStateProperty.resolveWith(
              (states) => BorderSide(
                color: states.contains(WidgetState.disabled)
                    ? palette.outlineVariant
                    : mintOutline,
              ),
            ),
          ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(48, 48),
        shape: shape,
        side: BorderSide(color: palette.outline),
        textStyle: const TextStyle(
          fontFamily: 'Roboto',
          fontWeight: FontWeight.w700,
        ),
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      showDragHandle: true,
      dragHandleSize: const Size(36, 4),
      dragHandleColor: palette.outline,
      backgroundColor: palette.surface,
      surfaceTintColor: Colors.transparent,
      modalBarrierColor: _night.withValues(alpha: .50),
      clipBehavior: Clip.antiAlias,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: palette.surface,
      surfaceTintColor: Colors.transparent,
      barrierColor: _night.withValues(alpha: .50),
      shape: const RoundedRectangleBorder(borderRadius: modalRadius),
      titleTextStyle: TextStyle(
        color: palette.onSurface,
        fontSize: 21,
        height: 1.2,
        fontWeight: FontWeight.w800,
      ),
      contentTextStyle: TextStyle(
        color: palette.onSurfaceVariant,
        fontSize: 14,
        height: 1.5,
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: palette.surface,
      surfaceTintColor: Colors.transparent,
      shape: panelShape,
      elevation: 6,
    ),
    chipTheme: ChipThemeData(
      shape: shape,
      side: BorderSide(color: palette.outlineVariant),
      labelStyle: TextStyle(
        color: palette.onSurface,
        fontWeight: FontWeight.w600,
      ),
      selectedColor: palette.primaryContainer,
      backgroundColor: palette.surface,
    ),
    dividerTheme: DividerThemeData(color: palette.outlineVariant),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: _night,
      contentTextStyle: const TextStyle(color: Colors.white),
      shape: shape,
    ),
  );
}

class WorkspaceBanner extends StatelessWidget {
  const WorkspaceBanner({
    super.key,
    required this.title,
    required this.detail,
    required this.icon,
    this.action,
  });
  final String title, detail;
  final IconData icon;
  final Widget? action;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: modalRadius,
    child: Stack(
      children: [
        const Positioned.fill(child: CustomPaint(painter: _BannerBackdrop())),
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            borderRadius: modalRadius,
            border: Border.all(color: line),
          ),
          child: LayoutBuilder(
            builder: (context, constraints) => Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        style: const TextStyle(
                          color: ink,
                          fontSize: 27,
                          height: 1.08,
                          fontWeight: FontWeight.w900,
                          letterSpacing: -.7,
                        ),
                      ),
                      const SizedBox(height: 7),
                      Text(
                        detail,
                        style: const TextStyle(color: muted, height: 1.32),
                      ),
                      if (action != null) ...[
                        const SizedBox(height: 13),
                        action!,
                      ],
                    ],
                  ),
                ),
                if (constraints.maxWidth >= 275 &&
                    MediaQuery.textScalerOf(context).scale(16) <= 23) ...[
                  const SizedBox(width: 16),
                  ExcludeSemantics(
                    child: SizedBox(
                      width: 84,
                      height: 78,
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          Transform.translate(
                            offset: const Offset(7, -4),
                            child: Transform.rotate(
                              angle: .19,
                              child: Container(
                                width: 54,
                                height: 59,
                                decoration: BoxDecoration(
                                  color: mint,
                                  border: Border.all(
                                    color: Colors.white,
                                    width: 2,
                                  ),
                                  borderRadius: fieldRadius,
                                ),
                              ),
                            ),
                          ),
                          Transform.translate(
                            offset: const Offset(-4, 4),
                            child: Container(
                              width: 55,
                              height: 59,
                              decoration: BoxDecoration(
                                color: const Color(0xfff9fffc),
                                border: Border.all(color: line),
                                borderRadius: fieldRadius,
                                boxShadow: const [
                                  BoxShadow(
                                    color: Color(0x18356f5b),
                                    blurRadius: 12,
                                    offset: Offset(0, 5),
                                  ),
                                ],
                              ),
                              child: Icon(icon, color: accent, size: 29),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    ),
  );
}

class _BannerBackdrop extends CustomPainter {
  const _BannerBackdrop();

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    canvas.drawRect(
      bounds,
      Paint()
        ..shader = const LinearGradient(
          colors: [Color(0xfff8fcfa), accentWash],
        ).createShader(bounds),
    );
    final ribbon = Path()
      ..moveTo(size.width * .44, size.height)
      ..cubicTo(
        size.width * .73,
        size.height * .45,
        size.width * .65,
        size.height * -.28,
        size.width,
        size.height * .12,
      )
      ..lineTo(size.width, size.height)
      ..close();
    canvas.drawPath(ribbon, Paint()..color = const Color(0x66bde9d8));
    canvas.drawPath(
      ribbon.shift(const Offset(29, 20)),
      Paint()..color = const Color(0x52ffffff),
    );
  }

  @override
  bool shouldRepaint(_BannerBackdrop oldDelegate) => false;
}

Future<void> previewFeature(
  BuildContext context,
  String title,
  String detail,
) => showDialog<void>(
  context: context,
  builder: (dialog) => AlertDialog(
    title: DialogHeading(title, icon: Icons.info_outline),
    content: Text(detail),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(dialog),
        child: const Text('Đóng'),
      ),
    ],
  ),
);

List<bool> passwordChecks(String value) => [
  value.length >= 8,
  RegExp(r'[A-Z]').hasMatch(value) && RegExp(r'[a-z]').hasMatch(value),
  RegExp(r'[0-9]').hasMatch(value),
  RegExp(r'[^a-zA-Z0-9\s]').hasMatch(value),
];

class PasswordRules extends StatelessWidget {
  const PasswordRules(this.value, {super.key});
  final String value;
  @override
  Widget build(BuildContext context) {
    final checks = passwordChecks(value);
    final score = checks.where((check) => check).length;
    const labels = [
      'Ít nhất 8 ký tự',
      'Có chữ hoa và chữ thường',
      'Có chữ số',
      'Có ký tự đặc biệt',
    ];
    return Panel(
      color: mist,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Độ mạnh mật khẩu · ${['Chưa an toàn', 'Yếu', 'Trung bình', 'Khá mạnh', 'Mạnh'][score]}',
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          LinearProgressIndicator(
            value: score / 4,
            color: score == 4 ? green : accent,
          ),
          const SizedBox(height: 10),
          for (var i = 0; i < labels.length; i++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                children: [
                  Icon(
                    checks[i]
                        ? Icons.check_circle_outline
                        : Icons.radio_button_unchecked,
                    size: 16,
                    color: checks[i] ? green : muted,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      labels[i],
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

Future<T?> screen<T>(BuildContext context, Widget page) =>
    Navigator.of(context).push<T>(MaterialPageRoute(builder: (_) => page));

void notice(BuildContext context, String text) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));
}

Future<bool> confirm(
  BuildContext context, {
  required String title,
  required String detail,
  required String accept,
  String cancel = 'Hủy',
  bool destructive = false,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: DialogHeading(
          title,
          icon: destructive ? Icons.delete_outline : Icons.info_outline,
          destructive: destructive,
        ),
        content: Text(detail),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(cancel),
          ),
          FilledButton(
            style: destructive
                ? FilledButton.styleFrom(
                    backgroundColor: Theme.of(ctx).colorScheme.error,
                    foregroundColor: Theme.of(ctx).colorScheme.onError,
                    side: BorderSide(color: Theme.of(ctx).colorScheme.error),
                  )
                : null,
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(accept),
          ),
        ],
      ),
    ) ??
    false;

class IconBadge extends StatelessWidget {
  const IconBadge(this.icon, {super.key, this.destructive = false});
  final IconData icon;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ExcludeSemantics(
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: destructive ? colors.errorContainer : colors.primaryContainer,
          borderRadius: fieldRadius,
        ),
        child: SizedBox.square(
          dimension: 40,
          child: Icon(
            icon,
            size: actionIconSize,
            color: destructive
                ? colors.onErrorContainer
                : colors.onPrimaryContainer,
          ),
        ),
      ),
    );
  }
}

class DialogHeading extends StatelessWidget {
  const DialogHeading(
    this.title, {
    super.key,
    required this.icon,
    this.destructive = false,
  });
  final String title;
  final IconData icon;
  final bool destructive;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      IconBadge(icon, destructive: destructive),
      const SizedBox(width: 12),
      Expanded(child: Text(title)),
    ],
  );
}

class BrandMark extends StatelessWidget {
  const BrandMark({super.key, this.size = 44});
  final double size;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: mint,
        borderRadius: BorderRadius.circular(size * .25),
        border: Border.all(color: mintOutline),
      ),
      child: ScanGlyph(size: size),
    ),
  );
}

class ScanGlyph extends StatelessWidget {
  const ScanGlyph({super.key, this.size = 35});
  final double size;

  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: Size.square(size), painter: const _ScanGlyphPainter());
}

class _ScanGlyphPainter extends CustomPainter {
  const _ScanGlyphPainter();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 48, size.height / 48);
    final stroke = Paint()
      ..color = accent
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = 2.6;
    final page = Path()
      ..moveTo(15.5, 20)
      ..lineTo(15.5, 14)
      ..quadraticBezierTo(15.5, 11, 18.5, 11)
      ..lineTo(26, 11)
      ..lineTo(33, 18)
      ..lineTo(33, 20)
      ..moveTo(33, 28)
      ..lineTo(33, 34)
      ..quadraticBezierTo(33, 37, 30, 37)
      ..lineTo(18.5, 37)
      ..quadraticBezierTo(15.5, 37, 15.5, 34)
      ..lineTo(15.5, 28)
      ..moveTo(26, 11)
      ..lineTo(26, 18)
      ..lineTo(33, 18)
      ..moveTo(21, 31)
      ..lineTo(27.5, 31);
    canvas.drawPath(page, stroke);
    canvas.drawLine(
      const Offset(9.5, 24),
      const Offset(38.5, 24),
      stroke..color = mintOutline,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ScanGlyphPainter oldDelegate) => false;
}

class SectionTitle extends StatelessWidget {
  const SectionTitle(this.title, {super.key, this.subtitle});
  final String title;
  final String? subtitle;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        title,
        style: TextStyle(
          fontSize: 24,
          height: 1.18,
          fontWeight: FontWeight.w800,
          letterSpacing: -.7,
          color: Theme.of(context).colorScheme.onSurface,
        ),
      ),
      if (subtitle != null) ...[
        const SizedBox(height: 5),
        Text(
          subtitle!,
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            height: 1.4,
          ),
        ),
      ],
    ],
  );
}

class Panel extends StatelessWidget {
  const Panel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.color,
    this.borderColor,
  });
  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? color, borderColor;
  @override
  Widget build(BuildContext context) => Container(
    padding: padding,
    decoration: BoxDecoration(
      color: color ?? Theme.of(context).colorScheme.surface,
      border: Border.all(
        color: borderColor ?? Theme.of(context).colorScheme.outlineVariant,
      ),
      borderRadius: panelRadius,
    ),
    child: child,
  );
}

class StatePanel extends StatelessWidget {
  const StatePanel({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.action,
  });
  final IconData icon;
  final String title, message;
  final Widget? action;
  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircleAvatar(
            radius: 30,
            backgroundColor: accentWash,
            child: Icon(icon, color: accent, size: 27),
          ),
          const SizedBox(height: 15),
          Text(
            title,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 7),
          Text(
            message,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              height: 1.4,
            ),
          ),
          if (action != null) ...[const SizedBox(height: 16), action!],
        ],
      ),
    ),
  );
}

class InfoStrip extends StatelessWidget {
  const InfoStrip({
    super.key,
    required this.icon,
    required this.text,
    this.error = false,
  });
  final IconData icon;
  final String text;
  final bool error;
  @override
  Widget build(BuildContext context) => Panel(
    color: error ? const Color(0xffffeff0) : mist,
    borderColor: error ? const Color(0xfff1cbd0) : line,
    padding: const EdgeInsets.all(12),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 19, color: error ? danger : muted),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            text,
            style: TextStyle(color: error ? danger : muted, height: 1.4),
          ),
        ),
      ],
    ),
  );
}

class CommandBar extends StatelessWidget {
  const CommandBar({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).colorScheme.surface,
    child: DecoratedBox(
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
          child: child,
        ),
      ),
    ),
  );
}
