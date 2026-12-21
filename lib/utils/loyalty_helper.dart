/// Единое безопасное чтение счётчика заправок картриджей (поддержка refills_count и cartridge_refills).
int getClientRefills(Map<String, dynamic>? data) {
  if (data == null) return 0;
  final raw = data['refills_count'] ?? data['cartridge_refills'] ?? 0;
  if (raw is num) return raw.toInt();
  return int.tryParse(raw.toString()) ?? 0;
}

/// Единое безопасное чтение баланса бонусов клиента.
int getClientBonuses(Map<String, dynamic>? data) {
  if (data == null) return 0;
  final raw = data['bonus_points'] ?? data['points'] ?? 0;
  if (raw is num) return raw.toInt();
  return int.tryParse(raw.toString()) ?? 0;
}

/// Проверяет, является ли клиент оффлайн-профилем (без зарегистрированного аккаунта в приложении).
bool isClientWithoutApp(Map<String, dynamic>? data) {
  if (data == null) return true;
  if (data['is_offline'] == true) return true;
  final pass = (data['password'] ?? '').toString().trim();
  return pass.isEmpty;
}

/// Считает количество бесплатных заправок при добавлении [added] картриджей
/// по формуле `((currentRefills % cycle) + added) ~/ cycle`.
int calcFreeRefills({
  required int currentRefills,
  required int added,
  required int cycle,
}) {
  final safeCycle = cycle >= 2 ? cycle : 5;
  if (added <= 0) return 0;
  return ((currentRefills % safeCycle) + added) ~/ safeCycle;
}

/// Аккуратно добавляет/обновляет в тексте выполненных работ отдельную строку
/// `Заправка картриджа (X шт.)`, не затрагивая остальной текст, вписанный мастером вручную.
String updateJobDetailsWithRefills(String currentText, int count) {
  final refillPattern = RegExp(
    r'^Заправка картриджа \(\d+ шт\.\)$',
    multiLine: true,
  );
  final lines = currentText
      .split('\n')
      .map((l) => l.trimRight())
      .where((l) => !refillPattern.hasMatch(l.trim()))
      .toList();

  // Убираем лишние пустые строки в начале и конце
  while (lines.isNotEmpty && lines.first.trim().isEmpty) {
    lines.removeAt(0);
  }
  while (lines.isNotEmpty && lines.last.trim().isEmpty) {
    lines.removeLast();
  }

  if (count > 0) {
    lines.insert(0, 'Заправка картриджа ($count шт.)');
  }

  return lines.join('\n');
}
