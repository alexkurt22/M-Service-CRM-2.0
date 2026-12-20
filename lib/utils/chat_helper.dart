import 'package:cloud_firestore/cloud_firestore.dart';
import 'phone_helper.dart';

/// Возвращает существующую приватную комнату клиента или создаёт единую комнату
/// в формате, полностью совместимом с mservice-app (support_chat_screen.dart)
/// и серверным Render-воркером / Cloud Functions:
/// participants = ['admin', normalizedPhone]..sort() -> 'private_+993XXXXXXXX_admin'.
Future<String> getOrCreateClientChatRoom(String rawClientPhone) async {
  final normalized = normalizeTmPhone(rawClientPhone) ?? rawClientPhone.trim();
  final rooms = FirebaseFirestore.instance.collection('chat_rooms');

  // 1. Сначала ищем уже существующую приватную комнату клиента (чтобы не терять историю)
  final existing = await rooms
      .where('type', isEqualTo: 'private')
      .where('participants', arrayContains: normalized)
      .limit(1)
      .get();

  if (existing.docs.isNotEmpty) {
    return existing.docs.first.id;
  }

  // 2. Создаём стандартную единую комнату клиент <-> админы
  final parts = ['admin', normalized]..sort();
  final roomId = 'private_${parts[0]}_${parts[1]}';
  final roomRef = rooms.doc(roomId);
  final doc = await roomRef.get();

  if (!doc.exists) {
    await roomRef.set({
      'type': 'private',
      'participants': parts,
      'created_at': FieldValue.serverTimestamp(),
      'last_message': 'Чат создан',
      'last_message_time': FieldValue.serverTimestamp(),
      'unread_count': 0,
      'last_sender': 'admin',
    });
  }

  return roomId;
}
