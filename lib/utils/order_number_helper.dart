import 'dart:math' as math;
import 'package:cloud_firestore/cloud_firestore.dart';

/// Форматирует сквозной номер документа заказа в формат `MS-{номер}-{ММ}-{ГГ}`
/// (например, `MS-0001-12-26`).
String formatOrderDocNumber(int orderNumber, DateTime date) {
  final int safeNum = orderNumber > 0 ? orderNumber : 1;
  final String seqStr = safeNum.toString().padLeft(4, '0');
  final String monthStr = date.month.toString().padLeft(2, '0');
  final String yearShort = (date.year % 100).toString().padLeft(2, '0');
  return 'MS-$seqStr-$monthStr-$yearShort';
}

/// Возвращает общее число заказов в коллекции `orders` (0 составных индексов),
/// чтобы `settings/counters.order_seq` всегда был >= числу существующих заказов.
Future<int> countExistingOrders(FirebaseFirestore db) async {
  try {
    final agg = await db.collection('orders').count().get();
    return agg.count ?? 0;
  } catch (_) {
    try {
      final snap = await db.collection('orders').get();
      return snap.docs.length;
    } catch (_) {
      return 0;
    }
  }
}

/// Вычисляет следующий сквозной `order_number` внутри транзакции `settings/counters`.
int computeNextOrderNumber(
  Map<String, dynamic>? counterData,
  int existingOrdersCount,
) {
  final int storedOrderSeq = (counterData?['order_seq'] as num?)?.toInt() ?? 0;
  final int baseSeq = math.max(storedOrderSeq, existingOrdersCount);
  return baseSeq + 1;
}
