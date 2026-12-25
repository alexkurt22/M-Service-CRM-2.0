import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/media_service.dart';
import '../theme/app_theme.dart';
import '../utils/chat_helper.dart';
import '../utils/phone_helper.dart';
import '../widgets/responsive_layout.dart';

/// Пакетный удалитель Firestore (строго по 400 операций в одном WriteBatch,
/// ниже жёсткого лимита Firestore в 500 операций).
class _ChunkedBatchDeleter {
  static const int maxBatchOps = 400;

  final FirebaseFirestore _db;
  WriteBatch _batch;
  int _pendingOps = 0;
  int totalDeleted = 0;

  _ChunkedBatchDeleter(this._db) : _batch = _db.batch();

  Future<void> delete(DocumentReference ref) async {
    _batch.delete(ref);
    _pendingOps++;
    totalDeleted++;
    if (_pendingOps >= maxBatchOps) {
      await flush();
    }
  }

  Future<void> flush() async {
    if (_pendingOps == 0) return;
    await _batch.commit();
    _batch = _db.batch();
    _pendingOps = 0;
  }
}

class DatabaseCleanupScreen extends StatefulWidget {
  const DatabaseCleanupScreen({super.key});

  @override
  State<DatabaseCleanupScreen> createState() => _DatabaseCleanupScreenState();
}

class _DatabaseCleanupScreenState extends State<DatabaseCleanupScreen>
    with SingleTickerProviderStateMixin {
  /// Железная защита системных коллекций: settings/* и employees/* никогда не удаляются.
  static const Set<String> _protectedCollections = {'settings', 'employees'};
  static const Set<String> _allowedCollections = {
    'clients',
    'orders',
    'chat_rooms',
    'news_feed',
    'reviews',
    'push_campaigns',
    'tasks',
    'media_uploads',
    'media_deletes',
  };

  late final TabController _tabController;

  bool _isCheckingOwner = true;
  bool _isOwner = false;
  String _currentOwnerPhone = '';

  // Кэшированные стримы (инициализируются один раз после проверки роли «Владелец» —
  // 0 пересозданий стримов при кликах по чекбоксам и переключении вкладок)
  Stream<QuerySnapshot>? _clientsStream;
  Stream<QuerySnapshot>? _ordersStream;
  Stream<QuerySnapshot>? _chatsStream;
  Stream<QuerySnapshot>? _newsStream;

  // Выделенные ID по вкладкам
  final Set<String> _selectedClients = {};
  final Set<String> _selectedOrders = {};
  final Set<String> _selectedChats = {};
  final Set<String> _selectedNews = {};

  // Локальный фильтр для вкладки Заказы (0 новых составных индексов Firestore)
  String _ordersFilter = 'all'; // 'all' | 'archive' | 'older_6m'

  bool _isDeleting = false;
  String _deleteProgressText = 'Выполняется глубокая очистка...';

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 5, vsync: this);
    _tabController.addListener(() {
      if (mounted) setState(() {});
    });
    _verifyOwnerAccess();
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _verifyOwnerAccess() async {
    bool isOwner = false;
    String ownerPhone = '';
    try {
      final prefs = await SharedPreferences.getInstance();
      final rawPhone = (prefs.getString('employee_phone') ?? '').trim();
      final phone = normalizeTmPhone(rawPhone) ?? rawPhone;
      if (phone.isNotEmpty) {
        final doc = await FirebaseFirestore.instance
            .collection('employees')
            .doc(phone)
            .get();
        if (doc.exists && doc.data() != null) {
          final d = doc.data()!;
          final approved = d['is_approved'] == true;
          final role = (d['role'] ?? '').toString().trim();
          if (approved && role == 'Владелец') {
            isOwner = true;
            ownerPhone = phone;
          }
        }
      }
    } catch (_) {
      isOwner = false;
    }

    if (!mounted) return;
    setState(() {
      _isOwner = isOwner;
      _currentOwnerPhone = ownerPhone;
      _isCheckingOwner = false;
      if (isOwner) {
        final db = FirebaseFirestore.instance;
        _clientsStream = db.collection('clients').snapshots();
        _ordersStream = db.collection('orders').snapshots();
        _chatsStream = db.collection('chat_rooms').snapshots();
        _newsStream = db.collection('news_feed').snapshots();
      }
    });
  }

  void _assertSafeToDelete(String collection, [String? docId]) {
    if (!_isOwner) {
      throw StateError('Доступ запрещён: очистка доступна только роли «Владелец».');
    }
    if (_protectedCollections.contains(collection) ||
        !_allowedCollections.contains(collection)) {
      throw StateError(
        'Защита от удаления: коллекция «$collection» защищена от очистки.',
      );
    }
    if (collection == 'employees' &&
        docId != null &&
        docId.trim() == _currentOwnerPhone) {
      throw StateError('Запрещено удалять активного Владельца.');
    }
  }

  /// Двойное подтверждение перед необратимым удалением:
  /// Шаг 1 — сводка удаляемых данных (документы, подколлекции, Google Drive).
  /// Шаг 2 — ручной ввод слова «УДАЛИТЬ».
  Future<bool> _confirmIrreversibleDeletion({
    required String title,
    required String summary,
  }) async {
    if (!_isOwner) return false;
    final c = context.appColors;

    // Шаг 1: первичное предупреждение
    final step1 = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: c.danger),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  color: c.danger,
                  fontWeight: FontWeight.bold,
                  fontSize: 17,
                ),
              ),
            ),
          ],
        ),
        content: Text(
          '$summary\n\n'
          'Будут удалены выбранные документы, все их подколлекции (история, сообщения, комментарии, уведомления), '
          'а связанные файлы на Google Drive будут поставлены в очередь удаления.\n\n'
          'Защищённые коллекции (settings/* и сотрудники/Владелец) не затрагиваются.',
          style: TextStyle(color: c.textPrimary, height: 1.4),
        ),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Отмена', style: TextStyle(color: c.textSecondary)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: c.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              'Продолжить (1/2)',
              style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );

    if (step1 != true || !mounted) return false;

    // Шаг 2: ввод слова подтверждения «УДАЛИТЬ»
    final step2 = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _TypedDeleteConfirmDialog(summary: summary),
    );

    return step2 == true;
  }

  /// Пакетно удаляет все документы указанной подколлекции (чанками по 400),
  /// попутно собирая все найденные Google Drive file IDs.
  Future<int> _deleteSubcollection(
    CollectionReference<Map<String, dynamic>> subRef,
    _ChunkedBatchDeleter deleter,
    Set<String> driveFileIds,
  ) async {
    int removed = 0;
    DocumentSnapshot? lastDoc;

    while (true) {
      Query<Map<String, dynamic>> query = subRef.limit(400);
      if (lastDoc != null) {
        query = query.startAfterDocument(lastDoc);
      }
      final snap = await query.get();
      if (snap.docs.isEmpty) break;

      for (final doc in snap.docs) {
        driveFileIds.addAll(MediaService.extractDriveFileIds(doc.data()));
        await deleter.delete(doc.reference);
        removed++;
      }

      lastDoc = snap.docs.last;
      if (snap.docs.length < 400) break;
    }

    return removed;
  }

  /// Глубокое удаление одного клиента (корневой документ + bonus_history + notifications +
  /// comments + приватный чат с messages + bonus_transactions).
  Future<int> _deepDeleteClientDoc(
    FirebaseFirestore db,
    String clientId,
    _ChunkedBatchDeleter deleter,
    Set<String> driveIds,
  ) async {
    int subDeleted = 0;
    final clientRef = db.collection('clients').doc(clientId);
    final clientSnap = await clientRef.get();
    if (clientSnap.exists) {
      driveIds.addAll(MediaService.extractDriveFileIds(clientSnap.data()));
    }

    // 1. Все подколлекции клиента
    subDeleted += await _deleteSubcollection(
      clientRef.collection('bonus_history'),
      deleter,
      driveIds,
    );
    subDeleted += await _deleteSubcollection(
      clientRef.collection('notifications'),
      deleter,
      driveIds,
    );
    subDeleted += await _deleteSubcollection(
      clientRef.collection('comments'),
      deleter,
      driveIds,
    );

    // 2. Связанный приватный чат клиента (канонический roomId + fallback по client_phone)
    final roomIdsToDelete = <String>{};
    final canonicalRoomId = buildCanonicalClientChatRoomId(clientId);
    final canonicalRoomSnap =
        await db.collection('chat_rooms').doc(canonicalRoomId).get();
    if (canonicalRoomSnap.exists) {
      roomIdsToDelete.add(canonicalRoomId);
    }

    final byPhoneRooms = await db
        .collection('chat_rooms')
        .where('client_phone', isEqualTo: clientId)
        .get();
    for (final roomDoc in byPhoneRooms.docs) {
      if (roomDoc.data()['type'] == 'private' ||
          roomDoc.id.startsWith('private_')) {
        roomIdsToDelete.add(roomDoc.id);
      }
    }

    for (final rId in roomIdsToDelete) {
      final roomRef = db.collection('chat_rooms').doc(rId);
      subDeleted += await _deleteSubcollection(
        roomRef.collection('messages'),
        deleter,
        driveIds,
      );
      await deleter.delete(roomRef);
    }

    // 3. Связанные переводы бонусов (однопольные запросы, 0 составных индексов)
    final sentTx = await db
        .collection('bonus_transactions')
        .where('sender_phone', isEqualTo: clientId)
        .get();
    for (final txDoc in sentTx.docs) {
      await deleter.delete(txDoc.reference);
      subDeleted++;
    }

    final recvTx = await db
        .collection('bonus_transactions')
        .where('recipient_phone', isEqualTo: clientId)
        .get();
    for (final txDoc in recvTx.docs) {
      await deleter.delete(txDoc.reference);
      subDeleted++;
    }

    // 4. Сам документ клиента
    await deleter.delete(clientRef);
    return subDeleted;
  }

  Future<int> _deepDeleteOrderDoc(
    FirebaseFirestore db,
    String orderId,
    _ChunkedBatchDeleter deleter,
    Set<String> driveIds,
  ) async {
    int subDeleted = 0;
    final orderRef = db.collection('orders').doc(orderId);
    final snap = await orderRef.get();
    if (snap.exists) {
      driveIds.addAll(MediaService.extractDriveFileIds(snap.data()));
    }

    subDeleted += await _deleteSubcollection(
      orderRef.collection('comments'),
      deleter,
      driveIds,
    );
    subDeleted += await _deleteSubcollection(
      orderRef.collection('history'),
      deleter,
      driveIds,
    );

    await deleter.delete(orderRef);
    return subDeleted;
  }

  Future<int> _deepDeleteChatRoomDoc(
    FirebaseFirestore db,
    String roomId,
    _ChunkedBatchDeleter deleter,
    Set<String> driveIds,
  ) async {
    final roomRef = db.collection('chat_rooms').doc(roomId);
    final snap = await roomRef.get();
    if (snap.exists) {
      driveIds.addAll(MediaService.extractDriveFileIds(snap.data()));
    }

    final subDeleted = await _deleteSubcollection(
      roomRef.collection('messages'),
      deleter,
      driveIds,
    );
    await deleter.delete(roomRef);
    return subDeleted;
  }

  Future<int> _deepDeleteNewsPostDoc(
    FirebaseFirestore db,
    String postId,
    _ChunkedBatchDeleter deleter,
    Set<String> driveIds,
  ) async {
    final postRef = db.collection('news_feed').doc(postId);
    final snap = await postRef.get();
    if (snap.exists) {
      driveIds.addAll(MediaService.extractDriveFileIds(snap.data()));
    }

    final subDeleted = await _deleteSubcollection(
      postRef.collection('comments'),
      deleter,
      driveIds,
    );
    await deleter.delete(postRef);
    return subDeleted;
  }

  /// Выполняет глубокое удаление набора документов выбранной коллекции.
  Future<void> _executeDeepDelete({
    required String collection,
    required List<String> docIds,
    required String title,
    required String summary,
    Set<String>? selectionSetToClear,
  }) async {
    if (docIds.isEmpty || _isDeleting) return;
    _assertSafeToDelete(collection);

    final confirmed = await _confirmIrreversibleDeletion(
      title: title,
      summary: summary,
    );
    if (!confirmed || !mounted) return;

    setState(() {
      _isDeleting = true;
      _deleteProgressText = 'Подготовка к удалению (${docIds.length})...';
    });

    final db = FirebaseFirestore.instance;
    final deleter = _ChunkedBatchDeleter(db);
    final driveIds = <String>{};
    int rootProcessed = 0;
    int subDeletedTotal = 0;
    int queuedDrive = 0;

    try {
      for (int i = 0; i < docIds.length; i++) {
        final id = docIds[i];
        _assertSafeToDelete(collection, id);

        if (mounted && (i == 0 || (i + 1) % 5 == 0 || i == docIds.length - 1)) {
          setState(() {
            _deleteProgressText =
                'Удаление ${i + 1} из ${docIds.length} (подколлекций: $subDeletedTotal)...';
          });
        }

        switch (collection) {
          case 'clients':
            subDeletedTotal +=
                await _deepDeleteClientDoc(db, id, deleter, driveIds);
            break;
          case 'orders':
            subDeletedTotal +=
                await _deepDeleteOrderDoc(db, id, deleter, driveIds);
            break;
          case 'chat_rooms':
            subDeletedTotal +=
                await _deepDeleteChatRoomDoc(db, id, deleter, driveIds);
            break;
          case 'news_feed':
            subDeletedTotal +=
                await _deepDeleteNewsPostDoc(db, id, deleter, driveIds);
            break;
          default:
            final ref = db.collection(collection).doc(id);
            final snap = await ref.get();
            if (snap.exists) {
              driveIds.addAll(MediaService.extractDriveFileIds(snap.data()));
            }
            if (collection == 'media_uploads') {
              subDeletedTotal += await _deleteSubcollection(
                ref.collection('chunks'),
                deleter,
                driveIds,
              );
            }
            await deleter.delete(ref);
            break;
        }

        rootProcessed++;
        selectionSetToClear?.remove(id);
      }

      await deleter.flush();

      if (driveIds.isNotEmpty) {
        if (mounted) {
          setState(() {
            _deleteProgressText =
                'Постановка ${driveIds.length} файлов Google Drive в очередь удаления...';
          });
        }
        queuedDrive = await MediaService.enqueueDriveDeletes(
          driveIds,
          source: 'database_cleanup:$collection',
        );
      }

      if (mounted) {
        setState(() {});
        final driveSuffix = queuedDrive > 0
            ? ' • В очередь Google Drive: $queuedDrive ф.'
            : '';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Удалено записей: $rootProcessed (вложенных док.: $subDeletedTotal)$driveSuffix',
            ),
            backgroundColor: context.appColors.success,
            duration: const Duration(seconds: 4),
          ),
        );
      }
    } catch (e) {
      // Фиксируем то, что уже успело набраться в буфере, либо сообщаем об ошибке
      if (mounted) {
        setState(() {});
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка очистки: $e'),
            backgroundColor: context.appColors.danger,
            duration: const Duration(seconds: 5),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isDeleting = false;
          _deleteProgressText = 'Выполняется глубокая очистка...';
        });
      }
    }
  }

  /// Полная очистка одной служебной/рабочей коллекции (для вкладки «Прочее»).
  Future<void> _purgeUtilityCollection({
    required String collection,
    required String label,
    bool onlyFinished = false,
  }) async {
    _assertSafeToDelete(collection);

    final db = FirebaseFirestore.instance;
    final snap = await db.collection(collection).get();
    final ids = <String>[];
    for (final doc in snap.docs) {
      if (onlyFinished) {
        final st = (doc.data()['status'] ?? '').toString();
        if (st != 'done' && st != 'error' && st != 'completed' && st != 'failed') {
          continue;
        }
      }
      ids.add(doc.id);
    }

    if (ids.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('В разделе «$label» нет записей для очистки')),
        );
      }
      return;
    }

    await _executeDeepDelete(
      collection: collection,
      docIds: ids,
      title: 'Очистка: $label',
      summary: 'Будет безвозвратно удалено ${ids.length} записей из коллекции «$collection».',
    );
  }

  // --- ВКЛАДКА 1: КЛИЕНТЫ ---
  Widget _buildClientsTab() {
    final c = context.appColors;
    return StreamBuilder<QuerySnapshot>(
      stream: _clientsStream,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          return Center(
            child: Text(
              'Ошибка загрузки: ${snapshot.error}',
              style: TextStyle(color: c.danger),
            ),
          );
        }
        final docs = snapshot.data?.docs ?? [];
        if (docs.isEmpty) {
          return Center(
            child: Text(
              'База пользователей пуста',
              style: TextStyle(color: c.textSecondary),
            ),
          );
        }

        final existingIds = docs.map((d) => d.id).toSet();
        _selectedClients.removeWhere((id) => !existingIds.contains(id));
        final allSelected =
            _selectedClients.length == docs.length && docs.isNotEmpty;

        return Column(
          children: [
            _buildSelectionHeader(
              totalCount: docs.length,
              selectedCount: _selectedClients.length,
              allSelected: allSelected,
              onToggleAll: () {
                setState(() {
                  if (allSelected) {
                    _selectedClients.clear();
                  } else {
                    _selectedClients.addAll(existingIds);
                  }
                });
              },
            ),
            Expanded(
              child: SafeArea(
                top: false,
                child: ListView.builder(
                  padding: EdgeInsets.only(
                    left: 12,
                    right: 12,
                    top: 10,
                    bottom: MediaQuery.of(context).padding.bottom + 88,
                  ),
                  itemCount: docs.length,
                  itemBuilder: (context, index) {
                    final doc = docs[index];
                    final data = (doc.data() as Map<String, dynamic>?) ?? {};
                    final name = (data['name'] ?? 'Без имени').toString();
                    final phone = (data['phone'] ?? doc.id).toString();
                    final isApproved = data['is_approved'] == true;
                    final bonuses = (data['bonus_points'] as num?)?.toInt() ?? 0;
                    final isSelected = _selectedClients.contains(doc.id);

                    return Card(
                      elevation: isSelected ? 2 : 1,
                      color: isSelected
                          ? c.danger.withOpacity(0.12)
                          : c.surface,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                        side: BorderSide(
                          color: isSelected ? c.danger : c.border,
                          width: isSelected ? 2 : 1,
                        ),
                      ),
                      margin: const EdgeInsets.only(bottom: 8),
                      child: CheckboxListTile(
                        value: isSelected,
                        activeColor: c.danger,
                        checkColor: Colors.white,
                        controlAffinity: ListTileControlAffinity.leading,
                        contentPadding:
                            const EdgeInsets.only(left: 8, right: 8),
                        onChanged: (val) {
                          setState(() {
                            if (val == true) {
                              _selectedClients.add(doc.id);
                            } else {
                              _selectedClients.remove(doc.id);
                            }
                          });
                        },
                        title: Row(
                          children: [
                            Icon(
                              isApproved ? Icons.person : Icons.person_outline,
                              color: isApproved ? c.success : c.textSecondary,
                              size: 20,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                name,
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: c.textPrimary,
                                ),
                              ),
                            ),
                          ],
                        ),
                        subtitle: Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            '$phone • Бонусы: $bonuses TMT',
                            style: TextStyle(color: c.textSecondary, fontSize: 12.5),
                          ),
                        ),
                        secondary: IconButton(
                          icon: Icon(Icons.delete_outline, color: c.danger),
                          tooltip: 'Глубоко удалить клиента',
                          onPressed: () => _executeDeepDelete(
                            collection: 'clients',
                            docIds: [doc.id],
                            title: 'Удаление клиента',
                            summary:
                                'Удалить клиента «$name» ($phone) вместе с историей бонусов, уведомлениями, комментариями, переводами и личным чатом?',
                            selectionSetToClear: _selectedClients,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  // --- ВКЛАДКА 2: ЗАКАЗЫ ---
  Widget _buildOrdersTab() {
    final c = context.appColors;
    return StreamBuilder<QuerySnapshot>(
      stream: _ordersStream,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          return Center(
            child: Text(
              'Ошибка загрузки: ${snapshot.error}',
              style: TextStyle(color: c.danger),
            ),
          );
        }
        final allDocs = snapshot.data?.docs ?? [];
        if (allDocs.isEmpty) {
          return Center(
            child: Text(
              'База заказов пуста',
              style: TextStyle(color: c.textSecondary),
            ),
          );
        }

        final cutoff6m = DateTime.now().subtract(const Duration(days: 180));
        final filteredDocs = allDocs.where((doc) {
          final data = (doc.data() as Map<String, dynamic>?) ?? {};
          final status = (data['status'] ?? '').toString();
          if (_ordersFilter == 'archive') {
            return status == 'completed' || status == 'canceled';
          }
          if (_ordersFilter == 'older_6m') {
            if (status != 'completed' && status != 'canceled') return false;
            final ts = data['completed_at'] ?? data['created_at'];
            if (ts is Timestamp) {
              return ts.toDate().isBefore(cutoff6m);
            }
            return false;
          }
          return true;
        }).toList();

        // Сортируем локально в Dart по дате создания (новые сверху, 0 составных индексов)
        filteredDocs.sort((a, b) {
          final tsA = (a.data() as Map<String, dynamic>?)?['created_at'];
          final tsB = (b.data() as Map<String, dynamic>?)?['created_at'];
          if (tsA is Timestamp && tsB is Timestamp) {
            return tsB.compareTo(tsA);
          }
          return 0;
        });

        final existingIds = allDocs.map((d) => d.id).toSet();
        _selectedOrders.removeWhere((id) => !existingIds.contains(id));

        final visibleIds = filteredDocs.map((d) => d.id).toSet();
        final allVisibleSelected = visibleIds.isNotEmpty &&
            visibleIds.every((id) => _selectedOrders.contains(id));

        return Column(
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
              color: c.surfaceSubtle,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    ChoiceChip(
                      label: Text('Все (${allDocs.length})'),
                      selected: _ordersFilter == 'all',
                      onSelected: (_) => setState(() => _ordersFilter = 'all'),
                    ),
                    const SizedBox(width: 8),
                    ChoiceChip(
                      label: const Text('Архив'),
                      selected: _ordersFilter == 'archive',
                      onSelected: (_) =>
                          setState(() => _ordersFilter = 'archive'),
                    ),
                    const SizedBox(width: 8),
                    ChoiceChip(
                      label: const Text('Архив > 6 мес.'),
                      selected: _ordersFilter == 'older_6m',
                      onSelected: (_) =>
                          setState(() => _ordersFilter = 'older_6m'),
                    ),
                  ],
                ),
              ),
            ),
            _buildSelectionHeader(
              totalCount: filteredDocs.length,
              selectedCount: _selectedOrders.length,
              allSelected: allVisibleSelected,
              onToggleAll: () {
                setState(() {
                  if (allVisibleSelected) {
                    _selectedOrders.removeAll(visibleIds);
                  } else {
                    _selectedOrders.addAll(visibleIds);
                  }
                });
              },
            ),
            Expanded(
              child: filteredDocs.isEmpty
                  ? Center(
                      child: Text(
                        'По фильтру заказов не найдено',
                        style: TextStyle(color: c.textSecondary),
                      ),
                    )
                  : SafeArea(
                      top: false,
                      child: ListView.builder(
                        padding: EdgeInsets.only(
                          left: 12,
                          right: 12,
                          top: 10,
                          bottom: MediaQuery.of(context).padding.bottom + 88,
                        ),
                        itemCount: filteredDocs.length,
                        itemBuilder: (context, index) {
                          final doc = filteredDocs[index];
                          final data =
                              (doc.data() as Map<String, dynamic>?) ?? {};
                          final device =
                              (data['device_type'] ?? 'Заказ').toString();
                          final clientName =
                              (data['client_name'] ?? 'Неизвестный').toString();
                          final status = (data['status'] ?? '').toString();
                          final docNumber =
                              (data['doc_number'] ?? '').toString().trim();
                          final hasDriveMedia =
                              MediaService.extractDriveFileIds(data).isNotEmpty;
                          final isSelected = _selectedOrders.contains(doc.id);

                          String dateLabel = '';
                          if (data['created_at'] is Timestamp) {
                            dateLabel = DateFormat('dd.MM.yy').format(
                              (data['created_at'] as Timestamp).toDate(),
                            );
                          }

                          return Card(
                            elevation: isSelected ? 2 : 1,
                            color: isSelected
                                ? c.danger.withOpacity(0.12)
                                : c.surface,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                              side: BorderSide(
                                color: isSelected ? c.danger : c.border,
                                width: isSelected ? 2 : 1,
                              ),
                            ),
                            margin: const EdgeInsets.only(bottom: 8),
                            child: CheckboxListTile(
                              value: isSelected,
                              activeColor: c.danger,
                              checkColor: Colors.white,
                              controlAffinity: ListTileControlAffinity.leading,
                              contentPadding:
                                  const EdgeInsets.only(left: 8, right: 8),
                              onChanged: (val) {
                                setState(() {
                                  if (val == true) {
                                    _selectedOrders.add(doc.id);
                                  } else {
                                    _selectedOrders.remove(doc.id);
                                  }
                                });
                              },
                              title: Row(
                                children: [
                                  Icon(
                                    data['is_from_store'] == true
                                        ? Icons.shopping_bag_outlined
                                        : Icons.build_outlined,
                                    color: c.textSecondary,
                                    size: 18,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      '${docNumber.isNotEmpty ? '$docNumber • ' : ''}$device ($clientName)',
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        color: c.textPrimary,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              subtitle: Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: Text(
                                  'Статус: $status${dateLabel.isNotEmpty ? ' • $dateLabel' : ''}${hasDriveMedia ? ' • Фото Drive' : ''}',
                                  style: TextStyle(
                                    color: c.textSecondary,
                                    fontSize: 12.5,
                                  ),
                                ),
                              ),
                              secondary: IconButton(
                                icon:
                                    Icon(Icons.delete_outline, color: c.danger),
                                tooltip: 'Удалить заказ',
                                onPressed: () => _executeDeepDelete(
                                  collection: 'orders',
                                  docIds: [doc.id],
                                  title: 'Удаление заказа',
                                  summary:
                                      'Удалить заказ «$device» ($clientName) и поставить его фото на Google Drive в очередь удаления?',
                                  selectionSetToClear: _selectedOrders,
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
            ),
          ],
        );
      },
    );
  }

  // --- ВКЛАДКА 3: ЧАТЫ (С ПОДКОЛЛЕКЦИЕЙ MESSAGES И ФАЙЛАМИ DRIVE) ---
  Widget _buildChatsTab() {
    final c = context.appColors;
    return StreamBuilder<QuerySnapshot>(
      stream: _chatsStream,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          return Center(
            child: Text(
              'Ошибка загрузки: ${snapshot.error}',
              style: TextStyle(color: c.danger),
            ),
          );
        }
        final docs = snapshot.data?.docs ?? [];
        if (docs.isEmpty) {
          return Center(
            child: Text(
              'Чат-комнаты отсутствуют',
              style: TextStyle(color: c.textSecondary),
            ),
          );
        }

        final existingIds = docs.map((d) => d.id).toSet();
        _selectedChats.removeWhere((id) => !existingIds.contains(id));
        final allSelected =
            _selectedChats.length == docs.length && docs.isNotEmpty;

        return Column(
          children: [
            _buildSelectionHeader(
              totalCount: docs.length,
              selectedCount: _selectedChats.length,
              allSelected: allSelected,
              onToggleAll: () {
                setState(() {
                  if (allSelected) {
                    _selectedChats.clear();
                  } else {
                    _selectedChats.addAll(existingIds);
                  }
                });
              },
            ),
            Expanded(
              child: SafeArea(
                top: false,
                child: ListView.builder(
                  padding: EdgeInsets.only(
                    left: 12,
                    right: 12,
                    top: 10,
                    bottom: MediaQuery.of(context).padding.bottom + 88,
                  ),
                  itemCount: docs.length,
                  itemBuilder: (context, index) {
                    final doc = docs[index];
                    final data = (doc.data() as Map<String, dynamic>?) ?? {};
                    final isGeneral = doc.id == kTeamGeneralChatRoomId ||
                        data['is_general'] == true;
                    final isGroup = data['is_group'] == true;
                    final isTeam =
                        data['type'] == 'team' || doc.id.startsWith('team_');
                    final roomTitle = isGeneral
                        ? (data['group_name'] ?? 'Общий чат команды').toString()
                        : isGroup
                            ? 'Группа: ${(data['group_name'] ?? doc.id).toString()}'
                            : isTeam
                                ? 'Команда: ${doc.id}'
                                : 'Клиент: ${(data['client_phone'] ?? doc.id).toString()}';
                    final lastMsg = (data['last_message'] ?? '').toString();
                    final isSelected = _selectedChats.contains(doc.id);

                    return Card(
                      elevation: isSelected ? 2 : 1,
                      color: isSelected
                          ? c.danger.withOpacity(0.12)
                          : c.surface,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                        side: BorderSide(
                          color: isSelected ? c.danger : c.border,
                          width: isSelected ? 2 : 1,
                        ),
                      ),
                      margin: const EdgeInsets.only(bottom: 8),
                      child: CheckboxListTile(
                        value: isSelected,
                        activeColor: c.danger,
                        checkColor: Colors.white,
                        controlAffinity: ListTileControlAffinity.leading,
                        contentPadding:
                            const EdgeInsets.only(left: 8, right: 8),
                        onChanged: (val) {
                          setState(() {
                            if (val == true) {
                              _selectedChats.add(doc.id);
                            } else {
                              _selectedChats.remove(doc.id);
                            }
                          });
                        },
                        title: Row(
                          children: [
                            Icon(
                              isGroup || isTeam
                                  ? Icons.groups_outlined
                                  : Icons.chat_bubble_outline,
                              color: c.accentText,
                              size: 18,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                roomTitle,
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: c.textPrimary,
                                ),
                              ),
                            ),
                          ],
                        ),
                        subtitle: Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            lastMsg.isNotEmpty ? lastMsg : doc.id,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: c.textSecondary,
                              fontSize: 12.5,
                            ),
                          ),
                        ),
                        secondary: IconButton(
                          icon: Icon(Icons.delete_outline, color: c.danger),
                          tooltip: 'Удалить чат и все сообщения',
                          onPressed: () => _executeDeepDelete(
                            collection: 'chat_rooms',
                            docIds: [doc.id],
                            title: 'Удаление чата',
                            summary:
                                'Удалить «$roomTitle», всю переписку (messages) и все вложения Google Drive в этом чате?',
                            selectionSetToClear: _selectedChats,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  // --- ВКЛАДКА 4: НОВОСТИ И АКЦИИ (С КОММЕНТАРИЯМИ И ФОТО DRIVE) ---
  Widget _buildNewsTab() {
    final c = context.appColors;
    return StreamBuilder<QuerySnapshot>(
      stream: _newsStream,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          return Center(
            child: Text(
              'Ошибка загрузки: ${snapshot.error}',
              style: TextStyle(color: c.danger),
            ),
          );
        }
        final docs = snapshot.data?.docs ?? [];
        if (docs.isEmpty) {
          return Center(
            child: Text(
              'Лента новостей пуста',
              style: TextStyle(color: c.textSecondary),
            ),
          );
        }

        final existingIds = docs.map((d) => d.id).toSet();
        _selectedNews.removeWhere((id) => !existingIds.contains(id));
        final allSelected =
            _selectedNews.length == docs.length && docs.isNotEmpty;

        return Column(
          children: [
            _buildSelectionHeader(
              totalCount: docs.length,
              selectedCount: _selectedNews.length,
              allSelected: allSelected,
              onToggleAll: () {
                setState(() {
                  if (allSelected) {
                    _selectedNews.clear();
                  } else {
                    _selectedNews.addAll(existingIds);
                  }
                });
              },
            ),
            Expanded(
              child: SafeArea(
                top: false,
                child: ListView.builder(
                  padding: EdgeInsets.only(
                    left: 12,
                    right: 12,
                    top: 10,
                    bottom: MediaQuery.of(context).padding.bottom + 88,
                  ),
                  itemCount: docs.length,
                  itemBuilder: (context, index) {
                    final doc = docs[index];
                    final data = (doc.data() as Map<String, dynamic>?) ?? {};
                    final title = (data['title'] ?? 'Без заголовка').toString();
                    final type = (data['type'] ?? 'Новость').toString();
                    final comments =
                        (data['comments_count'] as num?)?.toInt() ?? 0;
                    final hasDrive =
                        MediaService.extractDriveFileIds(data).isNotEmpty;
                    final isSelected = _selectedNews.contains(doc.id);

                    return Card(
                      elevation: isSelected ? 2 : 1,
                      color: isSelected
                          ? c.danger.withOpacity(0.12)
                          : c.surface,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                        side: BorderSide(
                          color: isSelected ? c.danger : c.border,
                          width: isSelected ? 2 : 1,
                        ),
                      ),
                      margin: const EdgeInsets.only(bottom: 8),
                      child: CheckboxListTile(
                        value: isSelected,
                        activeColor: c.danger,
                        checkColor: Colors.white,
                        controlAffinity: ListTileControlAffinity.leading,
                        contentPadding:
                            const EdgeInsets.only(left: 8, right: 8),
                        onChanged: (val) {
                          setState(() {
                            if (val == true) {
                              _selectedNews.add(doc.id);
                            } else {
                              _selectedNews.remove(doc.id);
                            }
                          });
                        },
                        title: Text(
                          title,
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            color: c.textPrimary,
                          ),
                        ),
                        subtitle: Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            '$type • Комментариев: $comments${hasDrive ? ' • Фото Drive' : ''}',
                            style: TextStyle(
                              color: c.textSecondary,
                              fontSize: 12.5,
                            ),
                          ),
                        ),
                        secondary: IconButton(
                          icon: Icon(Icons.delete_outline, color: c.danger),
                          tooltip: 'Удалить пост и комментарии',
                          onPressed: () => _executeDeepDelete(
                            collection: 'news_feed',
                            docIds: [doc.id],
                            title: 'Удаление публикации',
                            summary:
                                'Удалить пост «$title», его комментарии и фото на Google Drive?',
                            selectionSetToClear: _selectedNews,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  // --- ВКЛАДКА 5: ПРОЧИЕ РАБОЧИЕ КОЛЛЕКЦИИ + ЗАЩИТА СИСТЕМНЫХ ДАННЫХ ---
  Widget _buildUtilitiesTab() {
    final c = context.appColors;

    Widget buildActionCard({
      required IconData icon,
      required String title,
      required String subtitle,
      required String collection,
      bool onlyFinished = false,
    }) {
      return Card(
        color: c.surface,
        margin: const EdgeInsets.only(bottom: 10),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: c.border),
        ),
        child: ListTile(
          leading: Icon(icon, color: c.danger),
          title: Text(
            title,
            style: TextStyle(
              fontWeight: FontWeight.bold,
              color: c.textPrimary,
            ),
          ),
          subtitle: Text(
            subtitle,
            style: TextStyle(color: c.textSecondary, fontSize: 12.5),
          ),
          trailing: OutlinedButton(
            style: OutlinedButton.styleFrom(
              foregroundColor: c.danger,
              side: BorderSide(color: c.danger.withOpacity(0.6)),
            ),
            onPressed: _isDeleting
                ? null
                : () => _purgeUtilityCollection(
                      collection: collection,
                      label: title,
                      onlyFinished: onlyFinished,
                    ),
            child: const Text('Очистить'),
          ),
        ),
      );
    }

    return SafeArea(
      top: false,
      child: ListView(
        padding: EdgeInsets.only(
          left: 16,
          right: 16,
          top: 14,
          bottom: MediaQuery.of(context).padding.bottom + 32,
        ),
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: c.success.withOpacity(0.10),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.success.withOpacity(0.35)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.shield_outlined, color: c.success, size: 22),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Защита критичных данных активна: настройки (settings/*) и учётные записи сотрудников/Владельца (employees/*) полностью защищены и не могут быть очищены с этого экрана.',
                    style: TextStyle(
                      color: c.textPrimary,
                      fontSize: 13,
                      height: 1.35,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          buildActionCard(
            icon: Icons.cloud_upload_outlined,
            title: 'Временные загрузки (media_uploads)',
            subtitle:
                'Удаляет завершённые/зависшие задачи загрузки вместе с подколлекцией chunks.',
            collection: 'media_uploads',
          ),
          buildActionCard(
            icon: Icons.auto_delete_outlined,
            title: 'Архив очереди Google Drive (media_deletes)',
            subtitle:
                'Удаляет только уже обработанные (done/error) записи очереди удаления.',
            collection: 'media_deletes',
            onlyFinished: true,
          ),
          buildActionCard(
            icon: Icons.campaign_outlined,
            title: 'История push-рассылок (push_campaigns)',
            subtitle: 'Удаляет завершённые логи массовых рассылок.',
            collection: 'push_campaigns',
            onlyFinished: true,
          ),
          buildActionCard(
            icon: Icons.reviews_outlined,
            title: 'Отзывы клиентов (reviews)',
            subtitle: 'Полная очистка коллекции отзывов.',
            collection: 'reviews',
          ),
          buildActionCard(
            icon: Icons.task_alt_outlined,
            title: 'Задачи и напоминания (tasks)',
            subtitle: 'Полная очистка списка задач CRM.',
            collection: 'tasks',
          ),
        ],
      ),
    );
  }

  Widget _buildSelectionHeader({
    required int totalCount,
    required int selectedCount,
    required bool allSelected,
    required VoidCallback onToggleAll,
  }) {
    final c = context.appColors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      color: c.surfaceSubtle,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            'Всего: $totalCount • Выбрано: $selectedCount',
            style: TextStyle(
              fontWeight: FontWeight.bold,
              color: c.textSecondary,
              fontSize: 13,
            ),
          ),
          TextButton.icon(
            onPressed: onToggleAll,
            icon: Icon(
              allSelected ? Icons.deselect : Icons.select_all,
              color: c.accentText,
            ),
            label: Text(
              allSelected ? 'Снять всё' : 'Выбрать всё',
              style: TextStyle(
                color: c.accentText,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
  }

  int _getSelectedCountForActiveTab() {
    switch (_tabController.index) {
      case 0:
        return _selectedClients.length;
      case 1:
        return _selectedOrders.length;
      case 2:
        return _selectedChats.length;
      case 3:
        return _selectedNews.length;
      default:
        return 0;
    }
  }

  void _triggerBatchDeleteForActiveTab() {
    switch (_tabController.index) {
      case 0:
        _executeDeepDelete(
          collection: 'clients',
          docIds: _selectedClients.toList(),
          title: 'Массовое удаление клиентов',
          summary:
              'Будет удалено ${_selectedClients.length} клиентов вместе с их бонусами, уведомлениями, комментариями, переводами и личными чатами.',
          selectionSetToClear: _selectedClients,
        );
        break;
      case 1:
        _executeDeepDelete(
          collection: 'orders',
          docIds: _selectedOrders.toList(),
          title: 'Массовое удаление заказов',
          summary:
              'Будет удалено ${_selectedOrders.length} заказов и все прикреплённые к ним фото на Google Drive.',
          selectionSetToClear: _selectedOrders,
        );
        break;
      case 2:
        _executeDeepDelete(
          collection: 'chat_rooms',
          docIds: _selectedChats.toList(),
          title: 'Массовое удаление чатов',
          summary:
              'Будет удалено ${_selectedChats.length} чат-комнат, все их сообщения (messages) и вложения Google Drive.',
          selectionSetToClear: _selectedChats,
        );
        break;
      case 3:
        _executeDeepDelete(
          collection: 'news_feed',
          docIds: _selectedNews.toList(),
          title: 'Массовое удаление постов',
          summary:
              'Будет удалено ${_selectedNews.length} публикаций, все их комментарии и фото на Google Drive.',
          selectionSetToClear: _selectedNews,
        );
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;

    if (_isCheckingOwner) {
      return Scaffold(
        backgroundColor: c.background,
        appBar: AppBar(title: const Text('Глубокая очистка БД')),
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    if (!_isOwner) {
      return Scaffold(
        backgroundColor: c.background,
        appBar: AppBar(title: const Text('Глубокая очистка БД')),
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.admin_panel_settings_outlined,
                      size: 64, color: c.danger),
                  const SizedBox(height: 14),
                  Text(
                    'Доступ только для Владельца',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: c.textPrimary,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Глубокая очистка базы данных и файлов Google Drive доступна строго учётной записи с ролью «Владелец».',
                    style: TextStyle(fontSize: 13.5, color: c.textSecondary),
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final selectedCount = _getSelectedCountForActiveTab();

    return PopScope(
      canPop: !_isDeleting,
      child: Stack(
        children: [
          Scaffold(
            backgroundColor: c.background,
            appBar: AppBar(
              title: const Text('Глубокая очистка БД'),
              bottom: TabBar(
                controller: _tabController,
                isScrollable: true,
                indicatorColor: c.danger,
                labelColor: c.danger,
                unselectedLabelColor: c.textSecondary,
                dividerColor: c.border,
                tabs: const [
                  Tab(icon: Icon(Icons.group_outlined), text: 'Клиенты'),
                  Tab(icon: Icon(Icons.home_repair_service_outlined), text: 'Заказы'),
                  Tab(icon: Icon(Icons.forum_outlined), text: 'Чаты'),
                  Tab(icon: Icon(Icons.newspaper_outlined), text: 'Новости'),
                  Tab(icon: Icon(Icons.cleaning_services_outlined), text: 'Прочее'),
                ],
              ),
            ),
            floatingActionButton: selectedCount > 0 && !_isDeleting
                ? FloatingActionButton.extended(
                    onPressed: _triggerBatchDeleteForActiveTab,
                    backgroundColor: c.danger,
                    foregroundColor: Colors.white,
                    icon: const Icon(Icons.delete_sweep),
                    label: Text(
                      'УДАЛИТЬ ($selectedCount)',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  )
                : null,
            body: ResponsiveBody(
              preset: ResponsivePreset.list,
              child: TabBarView(
                controller: _tabController,
                children: [
                  _buildClientsTab(),
                  _buildOrdersTab(),
                  _buildChatsTab(),
                  _buildNewsTab(),
                  _buildUtilitiesTab(),
                ],
              ),
            ),
          ),
          if (_isDeleting)
            Container(
              color: Colors.black.withOpacity(0.75),
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const CircularProgressIndicator(color: Colors.redAccent),
                      const SizedBox(height: 18),
                      Text(
                        _deleteProgressText,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          decoration: TextDecoration.none,
                        ),
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        'Не закрывайте приложение до завершения операции.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: 13,
                          decoration: TextDecoration.none,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Диалог второго (окончательного) подтверждения с ручным вводом слова «УДАЛИТЬ».
class _TypedDeleteConfirmDialog extends StatefulWidget {
  final String summary;

  const _TypedDeleteConfirmDialog({required this.summary});

  @override
  State<_TypedDeleteConfirmDialog> createState() =>
      _TypedDeleteConfirmDialogState();
}

class _TypedDeleteConfirmDialogState extends State<_TypedDeleteConfirmDialog> {
  final TextEditingController _ctrl = TextEditingController();
  bool _matches = false;

  @override
  void initState() {
    super.initState();
    _ctrl.addListener(() {
      final ok = _ctrl.text.trim().toUpperCase() == 'УДАЛИТЬ';
      if (ok != _matches) {
        setState(() => _matches = ok);
      }
    });
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    return AlertDialog(
      title: Text(
        'Окончательное подтверждение (2/2)',
        style: TextStyle(
          color: c.danger,
          fontWeight: FontWeight.bold,
          fontSize: 16,
        ),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.summary,
            style: TextStyle(color: c.textPrimary, fontSize: 13.5),
          ),
          const SizedBox(height: 12),
          Text(
            'Это действие НЕОБРАТИМО. Введите слово УДАЛИТЬ для запуска очистки:',
            style: TextStyle(
              color: c.danger,
              fontWeight: FontWeight.w600,
              fontSize: 13,
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _ctrl,
            autofocus: true,
            textCapitalization: TextCapitalization.characters,
            decoration: const InputDecoration(
              hintText: 'УДАЛИТЬ',
              border: OutlineInputBorder(),
            ),
          ),
        ],
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text('Отмена', style: TextStyle(color: c.textSecondary)),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: c.danger,
            disabledBackgroundColor: c.border,
          ),
          onPressed: _matches ? () => Navigator.pop(context, true) : null,
          child: const Text(
            'УНИЧТОЖИТЬ',
            style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
          ),
        ),
      ],
    );
  }
}
