import 'package:cloud_firestore/cloud_firestore.dart';

/// Статус электронной гарантии MService.
enum WarrantyStatus {
  /// 0 дней — «Стартовая» (проверка при выдаче / получении, без обратного отсчёта)
  starter,

  /// > 0 дней и срок ещё не истёк
  active,

  /// > 0 дней и срок истёк
  expired,
}

/// Максимально допустимый срок гарантии (5 лет = 1825 дней).
const int kMaxWarrantyDays = 1825;

/// Безопасно парсит количество дней гарантии (по умолчанию 0 — «Стартовая»).
int parseWarrantyDays(dynamic raw) {
  if (raw == null) return 0;
  int parsed = 0;
  if (raw is num) {
    parsed = raw.toInt();
  } else {
    parsed = int.tryParse(raw.toString().trim()) ?? 0;
  }
  return parsed.clamp(0, kMaxWarrantyDays);
}

/// Нормализует дату до начала календарного дня (00:00:00),
/// чтобы выданная вечером гарантия не «теряла» день сразу.
DateTime normalizeCalendarDay(DateTime dt) =>
    DateTime(dt.year, dt.month, dt.day);

/// Форматирует дату как DD.MM.YYYY.
String formatWarrantyDate(DateTime dt) {
  final d = dt.day.toString().padLeft(2, '0');
  final m = dt.month.toString().padLeft(2, '0');
  final y = dt.year.toString();
  return '$d.$m.$y';
}

/// Парсит Timestamp / DateTime / ISO-строку.
DateTime? _parseAnyDate(dynamic raw) {
  if (raw == null) return null;
  if (raw is Timestamp) return raw.toDate();
  if (raw is DateTime) return raw;
  if (raw is String && raw.trim().isNotEmpty) {
    return DateTime.tryParse(raw.trim());
  }
  return null;
}

/// Определяет дату начала гарантии строго от `completed_at`
/// (для старых завершённых заказов — мягкий fallback на `finished_at` / `updated_at`,
/// но НИКОГДА не на `created_at`).
DateTime? resolveWarrantyStartDate(Map<String, dynamic> orderData) {
  return _parseAnyDate(orderData['completed_at']) ??
      _parseAnyDate(orderData['finished_at']) ??
      _parseAnyDate(orderData['updated_at']);
}

/// Рассчитанные данные гарантии для UI и PDF.
class WarrantyInfo {
  final int days;
  final WarrantyStatus status;
  final DateTime? startDate;
  final DateTime? expiryDate;
  final int daysRemaining;

  /// Доля оставшегося срока (0.0..1.0): 1.0 в день выдачи, плавно уменьшается до 0.0.
  final double progress;

  const WarrantyInfo({
    required this.days,
    required this.status,
    required this.startDate,
    required this.expiryDate,
    required this.daysRemaining,
    required this.progress,
  });

  bool get isStarter => status == WarrantyStatus.starter;
  bool get isActive => status == WarrantyStatus.active;
  bool get isExpired => status == WarrantyStatus.expired;

  /// Подпись для CRM.
  String get crmLabel {
    if (isStarter) return 'Стартовая (проверка при выдаче)';
    if (expiryDate == null) return '$days дн.';
    final dateStr = formatWarrantyDate(expiryDate!);
    if (isExpired) return 'Истекла ($dateStr)';
    return 'Активна • осталось $daysRemaining дн. (до $dateStr)';
  }

  /// Подпись для клиентского приложения.
  String get clientLabel {
    if (isStarter) return 'Стартовая (проверка при получении)';
    if (expiryDate == null) return 'Гарантия: $days дн.';
    final dateStr = formatWarrantyDate(expiryDate!);
    if (isExpired) return 'Истекла ($dateStr)';
    return 'Активна • осталось $daysRemaining дн. (до $dateStr)';
  }

  /// Компактная подпись для карточек списков.
  String get shortLabel {
    if (isStarter) return 'Стартовая';
    if (expiryDate == null) return 'Гарантия $days дн.';
    final dateStr = formatWarrantyDate(expiryDate!);
    if (isExpired) return 'Гарантия истекла';
    return 'Гарантия до $dateStr';
  }

  /// Подпись для таблиц и текста в PDF.
  String get pdfShortLabel {
    if (isStarter) return 'Стартовая';
    if (expiryDate == null) return '$days дн.';
    return '$days дн. (до ${formatWarrantyDate(expiryDate!)})';
  }
}

/// Вычисляет состояние электронной гарантии по количеству дней и дате выдачи/завершения.
WarrantyInfo computeWarrantyInfo({
  required int days,
  DateTime? startDate,
  DateTime? now,
}) {
  final int safeDays = days.clamp(0, kMaxWarrantyDays);
  if (safeDays <= 0) {
    return WarrantyInfo(
      days: 0,
      status: WarrantyStatus.starter,
      startDate: startDate,
      expiryDate: null,
      daysRemaining: 0,
      progress: 0.0,
    );
  }

  final DateTime baseDay = normalizeCalendarDay(startDate ?? (now ?? DateTime.now()));
  final DateTime expiryDay = baseDay.add(Duration(days: safeDays));
  final DateTime today = normalizeCalendarDay(now ?? DateTime.now());
  final int remaining = expiryDay.difference(today).inDays;

  if (remaining < 0) {
    return WarrantyInfo(
      days: safeDays,
      status: WarrantyStatus.expired,
      startDate: baseDay,
      expiryDate: expiryDay,
      daysRemaining: 0,
      progress: 0.0,
    );
  }

  final double progress = (remaining / safeDays).clamp(0.0, 1.0);
  return WarrantyInfo(
    days: safeDays,
    status: WarrantyStatus.active,
    startDate: baseDay,
    expiryDate: expiryDay,
    daysRemaining: remaining,
    progress: progress,
  );
}

/// Вычисляет гарантию для обычного заказа (услуга/ремонт).
WarrantyInfo computeOrderWarranty(
  Map<String, dynamic> orderData, {
  DateTime? now,
}) {
  final int days = parseWarrantyDays(orderData['warranty_days']);
  final DateTime? start = resolveWarrantyStartDate(orderData);
  return computeWarrantyInfo(days: days, startDate: start, now: now);
}

/// Возвращает подпись срока гарантии для карточки товара в витрине (до покупки).
String formatProductWarrantyLabel(int days) {
  final safe = days.clamp(0, kMaxWarrantyDays);
  if (safe <= 0) return 'Стартовая (проверка при получении)';
  return 'Гарантия: $safe дн.';
}

/// Краткая сводка по гарантии для заказа магазина (может содержать позиции с разными сроками).
WarrantyInfo computeStoreOrderSummaryWarranty(
  Map<String, dynamic> orderData, {
  DateTime? now,
}) {
  final DateTime? start = resolveWarrantyStartDate(orderData);
  final rawItems = orderData['store_items'];
  int maxDays = parseWarrantyDays(orderData['warranty_days']);
  if (rawItems is List) {
    for (final raw in rawItems) {
      if (raw is Map) {
        final d = parseWarrantyDays(raw['warranty_days']);
        if (d > maxDays) maxDays = d;
      }
    }
  }
  return computeWarrantyInfo(days: maxDays, startDate: start, now: now);
}
