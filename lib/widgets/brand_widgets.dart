import 'package:flutter/material.dart';
import '../theme/app_theme.dart';
import '../theme/brand_config.dart';

/// Строгая плоская 2D-монограмма M | S (для AppBar и компактных шапок).
class BrandMonogram extends StatelessWidget {
  final double height;
  final bool showWordmark;
  final Color? letterColor;
  final Color? dividerColor;

  const BrandMonogram({
    super.key,
    this.height = 24,
    this.showWordmark = false,
    this.letterColor,
    this.dividerColor,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final fg = letterColor ?? c.textPrimary;
    final bar = dividerColor ?? c.accent;

    final monogram = Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Text(
          'M',
          style: AppTheme.displayStyle(
            fontSize: height,
            fontWeight: FontWeight.w700,
            color: fg,
            height: 1.0,
          ),
        ),
        Container(
          width: (height * 0.13).clamp(2.4, 5.5),
          height: height * 1.12,
          margin:
              EdgeInsets.symmetric(horizontal: (height * 0.20).clamp(4.0, 9.0)),
          decoration: BoxDecoration(
            color: bar,
            borderRadius: BorderRadius.circular(1.5),
          ),
        ),
        Text(
          'S',
          style: AppTheme.displayStyle(
            fontSize: height,
            fontWeight: FontWeight.w700,
            color: fg,
            height: 1.0,
          ),
        ),
      ],
    );

    if (!showWordmark) return monogram;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        monogram,
        SizedBox(width: (height * 0.38).clamp(8.0, 14.0)),
        Text(
          '${BrandConfig.name} CRM',
          style: AppTheme.displayStyle(
            fontSize: height * 0.85,
            fontWeight: FontWeight.w700,
            color: fg,
            letterSpacing: 0.3,
          ),
        ),
      ],
    );
  }
}

/// Полный логотип MService: показывает реальный logo_mservice.jpg без искажений.
/// На тёмном фоне — внутри аккуратной белой скруглённой плашки #FFFFFF.
class BrandLogo extends StatelessWidget {
  final double height;
  final bool showTaglineFallback;

  const BrandLogo({
    super.key,
    this.height = 104,
    this.showTaglineFallback = true,
  });

  @override
  Widget build(BuildContext context) {
    final bool isDark = context.isDarkMode;
    final c = context.appColors;

    final image = ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: Image.asset(
        BrandConfig.logoColorAsset,
        height: height,
        fit: BoxFit.contain,
        errorBuilder: (_, __, ___) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            BrandMonogram(height: height * 0.38),
            const SizedBox(height: 8),
            Text(
              BrandConfig.name,
              style: AppTheme.displayStyle(
                fontSize: height * 0.22,
                color: isDark ? AppColors.light.textPrimary : c.textPrimary,
              ),
            ),
            if (showTaglineFallback) ...[
              const SizedBox(height: 2),
              Text(
                BrandConfig.taglineUpper,
                style: TextStyle(
                  fontFamily: BrandConfig.fontBody,
                  fontSize: (height * 0.095).clamp(9.0, 12.0),
                  letterSpacing: 1.6,
                  color:
                      isDark ? AppColors.light.textSecondary : c.textSecondary,
                ),
              ),
            ],
          ],
        ),
      ),
    );

    if (!isDark) {
      return image;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.border, width: 1),
      ),
      child: image,
    );
  }
}

enum AppButtonVariant { primary, outlined, danger, success }

/// Единая кнопка MService с лёгким scale ~0.97 при нажатии и состоянием загрузки.
class AppButton extends StatefulWidget {
  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool isLoading;
  final bool isSuccess;
  final AppButtonVariant variant;
  final double? minHeight;
  final bool expand;

  const AppButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.isLoading = false,
    this.isSuccess = false,
    this.variant = AppButtonVariant.primary,
    this.minHeight = 48,
    this.expand = true,
  });

  @override
  State<AppButton> createState() => _AppButtonState();
}

class _AppButtonState extends State<AppButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final bool enabled =
        widget.onPressed != null && !widget.isLoading && !widget.isSuccess;

    Color bg;
    Color fg;
    BorderSide side = BorderSide.none;

    if (widget.isSuccess) {
      bg = c.success;
      fg = Colors.white;
    } else {
      switch (widget.variant) {
        case AppButtonVariant.primary:
          bg = c.accent;
          fg = Colors.white;
          break;
        case AppButtonVariant.outlined:
          bg = c.surface;
          fg = c.accentText;
          side = BorderSide(color: c.border, width: 1);
          break;
        case AppButtonVariant.danger:
          bg = c.danger;
          fg = Colors.white;
          break;
        case AppButtonVariant.success:
          bg = c.success;
          fg = Colors.white;
          break;
      }
    }

    Widget content;
    if (widget.isSuccess) {
      content = const Icon(Icons.check_rounded, color: Colors.white, size: 22);
    } else if (widget.isLoading) {
      content = SizedBox(
        width: 20,
        height: 20,
        child: CircularProgressIndicator(
          strokeWidth: 2.2,
          color: widget.variant == AppButtonVariant.outlined
              ? c.accent
              : Colors.white,
        ),
      );
    } else {
      content = Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (widget.icon != null) ...[
            Icon(widget.icon, size: 19, color: fg),
            const SizedBox(width: 8),
          ],
          Flexible(
            child: Text(
              widget.label,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: BrandConfig.fontBody,
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: fg,
              ),
            ),
          ),
        ],
      );
    }

    return Listener(
      onPointerDown: enabled ? (_) => setState(() => _pressed = true) : null,
      onPointerUp: (_) {
        if (_pressed) setState(() => _pressed = false);
      },
      onPointerCancel: (_) {
        if (_pressed) setState(() => _pressed = false);
      },
      child: AnimatedScale(
        scale: _pressed ? 0.97 : 1.0,
        duration: const Duration(milliseconds: 110),
        curve: Curves.easeOut,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          constraints: BoxConstraints(
            minHeight: widget.minHeight ?? 48,
            minWidth: widget.expand ? double.infinity : 0,
          ),
          decoration: BoxDecoration(
            color: enabled || widget.isLoading || widget.isSuccess
                ? bg
                : c.border,
            borderRadius: BorderRadius.circular(AppTheme.radiusControl),
            border:
                side == BorderSide.none ? null : Border.fromBorderSide(side),
          ),
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(AppTheme.radiusControl),
            child: InkWell(
              borderRadius: BorderRadius.circular(AppTheme.radiusControl),
              onTap: enabled ? widget.onPressed : null,
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                child: Center(
                  heightFactor: 1.0,
                  widthFactor: widget.expand ? null : 1.0,
                  child: content,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

enum StatusBadgeTone { success, inProgress, warning, danger, neutral }

/// Единый статус-бейдж (строго по токенам AppColors).
class StatusBadge extends StatelessWidget {
  final String label;
  final StatusBadgeTone tone;
  final IconData? icon;
  final bool compact;

  const StatusBadge({
    super.key,
    required this.label,
    required this.tone,
    this.icon,
    this.compact = false,
  });

  factory StatusBadge.fromOrderStatus(
    String status, {
    bool isFromStore = false,
    bool compact = false,
  }) {
    switch (status) {
      case 'new':
        return StatusBadge(
          label: isFromStore ? 'Магазин (новый)' : 'Новый',
          tone: StatusBadgeTone.inProgress,
          icon: isFromStore
              ? Icons.shopping_bag_outlined
              : Icons.fiber_new_outlined,
          compact: compact,
        );
      case 'awaiting_approval':
        return StatusBadge(
          label: 'Торг / ожидание',
          tone: StatusBadgeTone.warning,
          icon: Icons.hourglass_top_rounded,
          compact: compact,
        );
      case 'in_progress':
      case 'В доставке':
      case 'Выполняется':
        return StatusBadge(
          label: isFromStore ? 'Выполняется' : 'В работе',
          tone: StatusBadgeTone.inProgress,
          icon: isFromStore
              ? Icons.inventory_2_outlined
              : Icons.build_outlined,
          compact: compact,
        );
      case 'completed':
        return StatusBadge(
          label: isFromStore ? 'Доставлен' : 'Выполнен',
          tone: StatusBadgeTone.success,
          icon: Icons.check_circle_outline_rounded,
          compact: compact,
        );
      case 'canceled':
      case 'cancelled':
        return StatusBadge(
          label: 'Отменён',
          tone: StatusBadgeTone.danger,
          icon: Icons.cancel_outlined,
          compact: compact,
        );
      default:
        return StatusBadge(
          label: status,
          tone: StatusBadgeTone.neutral,
          compact: compact,
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final bool isDark = context.isDarkMode;

    Color fg;
    switch (tone) {
      case StatusBadgeTone.success:
        fg = c.success;
        break;
      case StatusBadgeTone.inProgress:
        fg = c.inProgress;
        break;
      case StatusBadgeTone.warning:
        fg = c.warning;
        break;
      case StatusBadgeTone.danger:
        fg = c.danger;
        break;
      case StatusBadgeTone.neutral:
        fg = c.textSecondary;
        break;
    }

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 8 : 10,
        vertical: compact ? 3 : 5,
      ),
      decoration: BoxDecoration(
        color: fg.withOpacity(isDark ? 0.18 : 0.11),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: fg.withOpacity(isDark ? 0.35 : 0.25),
          width: 1,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: compact ? 13 : 14, color: fg),
            const SizedBox(width: 5),
          ],
          Text(
            label,
            style: TextStyle(
              fontFamily: BrandConfig.fontBody,
              fontSize: compact ? 11 : 12,
              fontWeight: FontWeight.w600,
              color: fg,
            ),
          ),
        ],
      ),
    );
  }
}
