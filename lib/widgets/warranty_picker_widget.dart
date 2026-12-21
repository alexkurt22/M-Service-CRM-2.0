import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../theme/app_theme.dart';
import '../utils/warranty_helper.dart';

/// Единый виджет выбора срока гарантии в CRM:
/// - ползунок Slider (0..365, при значении > 365 аккуратно паркуется на 365);
/// - поле ручного ввода (0..1825 дней, например 730 для 2-летней гарантии);
/// - быстрые чипсы: Стартовая (0), 14, 30, 90, 180, 365 дн.;
/// - живая подпись «Стартовая (проверка при выдаче)» или «X дн. (до DD.MM.YYYY)».
class WarrantyPickerWidget extends StatefulWidget {
  final int value;
  final ValueChanged<int> onChanged;
  final String title;
  final DateTime? referenceDate;
  final bool compact;

  const WarrantyPickerWidget({
    super.key,
    required this.value,
    required this.onChanged,
    this.title = 'Гарантия (дней)',
    this.referenceDate,
    this.compact = false,
  });

  @override
  State<WarrantyPickerWidget> createState() => _WarrantyPickerWidgetState();
}

class _WarrantyPickerWidgetState extends State<WarrantyPickerWidget> {
  static const List<MapEntry<int, String>> _presets = [
    MapEntry(0, 'Стартовая (0)'),
    MapEntry(14, '14 дн.'),
    MapEntry(30, '30 дн.'),
    MapEntry(90, '90 дн.'),
    MapEntry(180, '180 дн.'),
    MapEntry(365, '365 дн.'),
  ];

  late final TextEditingController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(
      text: widget.value.clamp(0, kMaxWarrantyDays).toString(),
    );
  }

  @override
  void didUpdateWidget(covariant WarrantyPickerWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    final clamped = widget.value.clamp(0, kMaxWarrantyDays);
    if (oldWidget.value != widget.value && _ctrl.text != clamped.toString()) {
      _ctrl.text = clamped.toString();
      _ctrl.selection = TextSelection.fromPosition(
        TextPosition(offset: _ctrl.text.length),
      );
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _applyDays(int days) {
    final safe = days.clamp(0, kMaxWarrantyDays);
    final str = safe.toString();
    if (_ctrl.text != str) {
      _ctrl.text = str;
      _ctrl.selection = TextSelection.fromPosition(
        TextPosition(offset: _ctrl.text.length),
      );
    }
    widget.onChanged(safe);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final int days = widget.value.clamp(0, kMaxWarrantyDays);
    final double sliderValue = days.clamp(0, 365).toDouble();
    final DateTime baseDay =
        normalizeCalendarDay(widget.referenceDate ?? DateTime.now());
    final String liveHint = days == 0
        ? 'Стартовая (проверка при выдаче)'
        : '$days дн. (до ${formatWarrantyDate(baseDay.add(Duration(days: days)))})';

    return Container(
      padding: EdgeInsets.all(widget.compact ? 10 : 12),
      decoration: BoxDecoration(
        color: c.surfaceSubtle,
        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
        border: Border.all(color: c.border, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                days == 0
                    ? Icons.verified_outlined
                    : Icons.verified_user_outlined,
                size: 18,
                color: days == 0 ? c.textSecondary : c.success,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  widget.title,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: widget.compact ? 13 : 14,
                    color: c.textPrimary,
                  ),
                ),
              ),
              SizedBox(
                width: 96,
                child: TextField(
                  controller: _ctrl,
                  keyboardType: TextInputType.number,
                  textAlign: TextAlign.center,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  style: AppTheme.displayStyle(
                    fontSize: 14,
                    color: c.textPrimary,
                  ),
                  decoration: const InputDecoration(
                    isDense: true,
                    contentPadding:
                        EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                    suffixText: 'дн.',
                  ),
                  onChanged: (raw) {
                    if (raw.trim().isEmpty) {
                      widget.onChanged(0);
                      return;
                    }
                    final parsed = int.tryParse(raw.trim()) ?? 0;
                    if (parsed > kMaxWarrantyDays) {
                      _applyDays(kMaxWarrantyDays);
                    } else {
                      widget.onChanged(parsed);
                    }
                  },
                ),
              ),
            ],
          ),
          Slider(
            value: sliderValue,
            min: 0,
            max: 365,
            activeColor: c.accent,
            inactiveColor: c.border,
            onChanged: (val) => _applyDays(val.round()),
          ),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: _presets.map((entry) {
              final bool selected = days == entry.key;
              return ChoiceChip(
                visualDensity: VisualDensity.compact,
                showCheckmark: false,
                selected: selected,
                selectedColor: c.accent,
                backgroundColor: c.surface,
                side: BorderSide(color: selected ? c.accent : c.border),
                label: Text(
                  entry.value,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: selected ? Colors.white : c.textPrimary,
                  ),
                ),
                onSelected: (_) => _applyDays(entry.key),
              );
            }).toList(),
          ),
          const SizedBox(height: 8),
          Text(
            liveHint,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: days == 0 ? c.textSecondary : c.success,
            ),
          ),
        ],
      ),
    );
  }
}
