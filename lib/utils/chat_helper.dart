import 'package:cloud_firestore/cloud_firestore.dart';
import 'phone_helper.dart';

/// Идентификатор общего командного чата сотрудников.
const String kTeamGeneralChatRoomId = 'team_general';

/// Детерминированный канонический roomId для переписки клиента с поддержкой:
/// participants = ['admin', normalizedPhone]..sort() -> 'private_+993XXXXXXXX_admin'.
String buildCanonicalClientChatRoomId(String rawClientPhone) {
  final normalized = normalizeTmPhone(rawClientPhone) ?? rawClientPhone.trim();
  final parts = ['admin', normalized]..sort();
  return 'private_${parts[0]}_${parts[1]}';
}

/// Детерминированный roomId для личного 1-на-1 чата сотрудников.
String buildTeamDirectChatRoomId(String rawPhone1, String rawPhone2) {
  final p1 = normalizeTmPhone(rawPhone1) ?? rawPhone1.trim();
  final p2 = normalizeTmPhone(rawPhone2) ?? rawPhone2.trim();
  final parts = [p1, p2]..sort();
  return 'team_${parts[0]}_${parts[1]}';
}

/// Возвращает существующую приватную комнату клиента или создаёт единую каноническую комнату,
/// полностью совместимую с mservice-app (support_chat_screen.dart) и Render-воркером.
/// Не использует составных индексов Firestore (только get по docId + при необходимости
/// однопольный запрос `participants arrayContains` с локальной фильтрацией в Dart).
Future<String> getOrCreateClientChatRoom(String rawClientPhone) async {
  final normalized = normalizeTmPhone(rawClientPhone) ?? rawClientPhone.trim();
  final rooms = FirebaseFirestore.instance.collection('chat_rooms');

  final parts = ['admin', normalized]..sort();
  final canonicalRoomId = 'private_${parts[0]}_${parts[1]}';
  final canonicalRef = rooms.doc(canonicalRoomId);

  // 1. Сначала проверяем канонический roomId напрямую (без составного индекса и без дублей)
  final canonicalDoc = await canonicalRef.get();
  if (canonicalDoc.exists) {
    return canonicalRoomId;
  }

  // 2. Fallback для старых комнат: однопольный запрос + фильтрация type == 'private' в Dart
  final existing = await rooms
      .where('participants', arrayContains: normalized)
      .get();
  for (final doc in existing.docs) {
    final d = doc.data();
    if (d['type'] == 'private') {
      return doc.id;
    }
  }

  // 3. Создаём каноническую комнату с merge: true для защиты от гонки создания дублей
  await canonicalRef.set(
    {
      'type': 'private',
      'client_phone': normalized,
      'participants': parts,
      'created_at': FieldValue.serverTimestamp(),
      'last_message': 'Чат создан',
      'last_message_time': FieldValue.serverTimestamp(),
      'unread_count': 0,
      'last_sender': 'admin',
    },
    SetOptions(merge: true),
  );

  return canonicalRoomId;
}

/// Гарантирует существование общего чата сотрудников (`team_general`)
/// и добавляет текущего сотрудника в список участников.
Future<String> getOrCreateTeamGeneralChatRoom(String rawEmployeePhone) async {
  final normalized =
      normalizeTmPhone(rawEmployeePhone) ?? rawEmployeePhone.trim();
  final roomRef = FirebaseFirestore.instance
      .collection('chat_rooms')
      .doc(kTeamGeneralChatRoomId);

  final doc = await roomRef.get();
  if (!doc.exists) {
    await roomRef.set(
      {
        'type': 'team',
        'is_group': true,
        'is_general': true,
        'group_name': 'Общий чат команды',
        'participants': normalized.isNotEmpty ? [normalized] : <String>[],
        'created_at': FieldValue.serverTimestamp(),
        'last_message': 'Общий чат сотрудников открыт',
        'last_message_time': FieldValue.serverTimestamp(),
        'unread_count': 0,
        'last_sender': normalized,
      },
      SetOptions(merge: true),
    );
  } else if (normalized.isNotEmpty) {
    final participants =
        (doc.data()?['participants'] as List<dynamic>? ?? [])
            .map((e) => e.toString())
            .toList();
    if (!participants.contains(normalized)) {
      await roomRef.update({
        'participants': FieldValue.arrayUnion([normalized]),
      });
    }
  }

  return kTeamGeneralChatRoomId;
}
