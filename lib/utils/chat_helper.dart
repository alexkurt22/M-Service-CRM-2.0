import 'package:cloud_firestore/cloud_firestore.dart';
import 'phone_helper.dart';

/// Идентификатор общего командного чата сотрудников.
const String kTeamGeneralChatRoomId = 'team_general';

/// Активные статусы заказа, при которых назначенный мастер отвечает за клиентский чат.
const Set<String> kActiveChatOrderStatuses = {
  'new',
  'awaiting_approval',
  'in_progress',
  'В доставке',
  'Выполняется',
};

/// Строит карту `нормализованный телефон клиента -> множество нормализованных телефонов
/// назначенных мастеров` по всем активным заказам (`new` / `awaiting_approval` / `in_progress`).
/// Фильтрация выполняется локально в Dart (0 новых составных индексов Firestore).
Map<String, Set<String>> buildActiveClientMastersMap(
  Iterable<QueryDocumentSnapshot> orderDocs,
) {
  final Map<String, Set<String>> result = {};
  for (final doc in orderDocs) {
    final data = doc.data() as Map<String, dynamic>?;
    if (data == null) continue;
    final status = (data['status'] ?? '').toString().trim();
    if (!kActiveChatOrderStatuses.contains(status)) continue;

    final rawAssigned = (data['assigned_to'] ?? '').toString().trim();
    if (rawAssigned.isEmpty) continue;
    final rawClientPhone =
        (data['phone'] ?? data['client_phone'] ?? '').toString().trim();
    if (rawClientPhone.isEmpty) continue;

    final clientNorm = normalizeTmPhone(rawClientPhone) ?? rawClientPhone;
    final masterNorm = normalizeTmPhone(rawAssigned) ?? rawAssigned;
    result.putIfAbsent(clientNorm, () => <String>{}).add(masterNorm);
  }
  return result;
}

/// Извлекает нормализованный телефон клиента из приватной комнаты чата.
String extractClientPhoneFromRoom(
  Map<String, dynamic> roomData, {
  String roomId = '',
}) {
  final rawDirect = (roomData['client_phone'] ?? '').toString().trim();
  if (rawDirect.isNotEmpty) {
    return normalizeTmPhone(rawDirect) ?? rawDirect;
  }
  final participants = roomData['participants'] as List<dynamic>? ?? [];
  for (final p in participants) {
    final s = p.toString().trim();
    if (s.isEmpty || s == 'admin') continue;
    return normalizeTmPhone(s) ?? s;
  }
  if (roomId.startsWith('private_')) {
    final body = roomId.substring('private_'.length);
    for (final part in body.split('_')) {
      if (part.isNotEmpty && part != 'admin') {
        return normalizeTmPhone(part) ?? part;
      }
    }
  }
  return '';
}

/// Проверяет видимость клиентского чата по правилам RBAC:
/// - «Владелец» видит все клиентские чаты;
/// - если у клиента есть активный заказ (`new` / `awaiting_approval` / `in_progress`)
///   с назначенным мастером (`assigned_to`), чат видят ТОЛЬКО назначенный мастер и «Владелец»;
/// - если активного заказа с назначенным мастером нет — чат видят сотрудники
///   с правом `manage_clients` (и «Владелец»).
bool canEmployeeSeeClientChat({
  required String role,
  required List<dynamic> permissions,
  required String employeePhone,
  required String clientPhone,
  required Map<String, Set<String>> activeMastersByClient,
}) {
  if (role == 'Владелец') return true;

  final clientNorm = normalizeTmPhone(clientPhone) ?? clientPhone.trim();
  final empNorm = normalizeTmPhone(employeePhone) ?? employeePhone.trim();
  final assignedMasters = activeMastersByClient[clientNorm];

  if (assignedMasters != null && assignedMasters.isNotEmpty) {
    return empNorm.isNotEmpty && assignedMasters.contains(empNorm);
  }

  return permissions.contains('manage_clients');
}

/// Возвращает true, если сотрудник назначен мастером хотя бы на один активный заказ.
bool hasAssignedActiveOrderForEmployee({
  required String employeePhone,
  required Map<String, Set<String>> activeMastersByClient,
}) {
  final empNorm = normalizeTmPhone(employeePhone) ?? employeePhone.trim();
  if (empNorm.isEmpty) return false;
  for (final masters in activeMastersByClient.values) {
    if (masters.contains(empNorm)) return true;
  }
  return false;
}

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
