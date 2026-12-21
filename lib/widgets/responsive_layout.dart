import 'package:flutter/material.dart';

/// Пресеты максимальной ширины контента для широких экранов (Windows Desktop и Web).
/// Основаны строго на ширине экрана (MediaQuery/LayoutBuilder), без привязки к платформе.
enum ResponsivePreset {
  /// Формы, настройки, профили, создание/редактирование (maxWidth: 820)
  form,

  /// Узкий контент / формы (maxWidth: 820)
  narrow,

  /// Детальные карточки, заказы (maxWidth: 960)
  details,

  /// Списки: заказы, клиенты, задачи, чаты, категории и др. (maxWidth: 1180)
  list,

  /// Дашборд, магазин/витрина, аналитика и статистика (maxWidth: 1360)
  wide,
}

class ResponsiveBreakpoints {
  ResponsiveBreakpoints._();

  static const double mobile = 640.0;
  static const double sidebar = 1080.0;
  static const double twoColumn = 1100.0;

  static bool isMobile(double width) => width < mobile;
  static bool showPermanentSidebar(double width) => width >= sidebar;
  static bool useTwoColumns(double width) => width >= twoColumn;

  static double maxWidthFor(ResponsivePreset preset) {
    switch (preset) {
      case ResponsivePreset.form:
      case ResponsivePreset.narrow:
        return 820.0;
      case ResponsivePreset.details:
        return 960.0;
      case ResponsivePreset.list:
        return 1180.0;
      case ResponsivePreset.wide:
        return 1360.0;
    }
  }
}

/// Универсальная обёртка контента для всех экранов M-Service CRM:
/// - на мобильных (< 640px) отдаёт 100% ширины без лишних отступов;
/// - на планшетах, Windows Desktop и Web центрирует контент в комфортной maxWidth.
class ResponsiveBody extends StatelessWidget {
  final Widget child;
  final ResponsivePreset preset;
  final double? maxWidth;
  final EdgeInsetsGeometry? desktopPadding;
  final AlignmentGeometry alignment;

  const ResponsiveBody({
    super.key,
    required this.child,
    this.preset = ResponsivePreset.list,
    this.maxWidth,
    this.desktopPadding,
    this.alignment = Alignment.topCenter,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final double width = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;

        if (ResponsiveBreakpoints.isMobile(width)) {
          return child;
        }

        final double limit = maxWidth ?? ResponsiveBreakpoints.maxWidthFor(preset);
        final Widget constrained = Align(
          alignment: alignment,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: limit),
            child: child,
          ),
        );

        if (desktopPadding != null) {
          return Padding(padding: desktopPadding!, child: constrained);
        }
        return constrained;
      },
    );
  }
}
