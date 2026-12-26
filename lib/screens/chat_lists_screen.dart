import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/media_service.dart';
import '../theme/app_theme.dart';
import '../utils/chat_helper.dart';
import '../utils/phone_helper.dart';
import '../widgets/responsive_layout.dart';
import 'private_chat_screen.dart';

/// Единый хаб чатов CRM с чётким разграничением:
/// 1. «Клиенты» (переписка поддержки и по заказам) — только при наличии права `manage_clients` / роли «Владелец».
/// 2. «Команда» (общий чат сотрудников, групповые чаты и личные 1-на-1 диалоги без самого себя).
class ChatsHubScreen extends StatefulWidget {
  final int initialTab; // 0 = Клиенты, 1 = Команда

  const ChatsHubScreen({super.key, this.initialTab = 0});

  @override
  State<ChatsHubScreen> createState() => _ChatsHubScreenState();
}

class _ChatsHubScreenState extends State<ChatsHubScreen>
    with TickerProviderStateMixin {
  String _myPhone = '';
  String _myRole = 'Сотрудник';
  List<dynamic> _myPermissions = [];
  bool _isLoadingUser = true;
  TabController? _tabController;
  StreamSubscription<QuerySnapshot>? _ordersSub;
  Map<String, Set<String>> _activeMastersByClient = {};
  late final Stream<QuerySnapshot> _chatRoomsStream;
  late final Stream<QuerySnapshot> _employeesStream;

  bool get _canShowClientChatsTab =>
      _myRole == 'Владелец' ||
      _myPermissions.contains('manage_clients') ||
      hasAssignedActiveOrderForEmployee(
        employeePhone: _myNormalizedPhone,
        activeMastersByClient: _activeMastersByClient,
      );

  bool get _canDeleteChats =>
      _myRole == 'Владелец' || _myRole == 'Администратор';

  String get _myNormalizedPhone =>
      normalizeTmPhone(_myPhone) ?? _myPhone.trim();

  @override
  void initState() {
    super.initState();
    final db = FirebaseFirestore.instance;
    _chatRoomsStream = db.collection('chat_rooms').snapshots();
    _employeesStream = db.collection('employees').snapshots();
    _loadMyData();
    _startOrdersListener();
  }

  @override
  void dispose() {
    _ordersSub?.cancel();
    _tabController?.dispose();
    super.dispose();
  }

  void _startOrdersListener() {
    _ordersSub = FirebaseFirestore.instance
        .collection('orders')
        .snapshots()
        .listen((snap) {
      if (!mounted) return;
      final nextMap = buildActiveClientMastersMap(snap.docs);
      setState(() {
        _activeMastersByClient = nextMap;
        _syncTabController();
      });
    }, onError: (_) {});
  }

  void _syncTabController() {
    if (_canShowClientChatsTab) {
      if (_tabController == null) {
        final idx = widget.initialTab.clamp(0, 1);
        _tabController = TabController(
          length: 2,
          vsync: this,
          initialIndex: idx,
        )..addListener(() {
            if (mounted) setState(() {});
          });
      }
    } else {
      _tabController?.dispose();
      _tabController = null;
    }
  }

  Future<void> _loadMyData() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final rawPhone = (prefs.getString('employee_phone') ?? '').trim();
      final phone = normalizeTmPhone(rawPhone) ?? rawPhone;
      String role = 'Сотрудник';
      List<dynamic> perms = [];

      if (phone.isNotEmpty) {
        final doc = await FirebaseFirestore.instance
            .collection('employees')
            .doc(phone)
            .get();
        if (doc.exists && doc.data() != null) {
          role = (doc.data()!['role'] ?? 'Сотрудник').toString();
          perms = (doc.data()!['permissions'] as List<dynamic>?) ?? [];
        }
      }

      if (mounted) {
        setState(() {
          _myPhone = phone;
          _myRole = role;
          _myPermissions = perms;
          _isLoadingUser = false;
          _syncTabController();
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _isLoadingUser = false;
          _syncTabController();
        });
      }
    }
  }

  /// Проверяет, является ли документ сотрудника самим текущим пользователем.
  bool _isSelfEmployee(String docId, Map<String, dynamic> empData) {
    final myNorm = _myNormalizedPhone;
    if (myNorm.isEmpty) return true;
    final idNorm = normalizeTmPhone(docId) ?? docId.trim();
    final rawField = (empData['phone'] ?? '').toString().trim();
    final fieldNorm = normalizeTmPhone(rawField) ?? rawField;
    return idNorm == myNorm ||
        (fieldNorm.isNotEmpty && fieldNorm == myNorm) ||
        docId.trim() == _myPhone.trim();
  }

  String _resolveEmployeePhone(String docId, Map<String, dynamic> empData) {
    final rawField = (empData['phone'] ?? '').toString().trim();
    final candidate = rawField.isNotEmpty ? rawField : docId.trim();
    return normalizeTmPhone(candidate) ?? candidate;
  }

  bool _participantsContainMe(List<dynamic> participants) {
    final myNorm = _myNormalizedPhone;
    if (myNorm.isEmpty) return false;
    for (final p in participants) {
      final s = p.toString().trim();
      final norm = normalizeTmPhone(s) ?? s;
      if (norm == myNorm || s == _myPhone) return true;
    }
    return false;
  }

  Future<void> _deleteChat(String roomId) async {
    if (!_canDeleteChats) return;
    final c = context.appColors;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          'Удалить чат?',
          style: AppTheme.displayStyle(fontSize: 18, color: c.textPrimary),
        ),
        content: Text(
          'Это удалит комнату из списка без возможности восстановления.',
          style: TextStyle(color: c.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Отмена', style: TextStyle(color: c.textSecondary)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(
              'Удалить',
              style: TextStyle(color: c.danger, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );

    if (confirm == true) {
      try {
        final db = FirebaseFirestore.instance;
        final roomRef = db.collection('chat_rooms').doc(roomId);
        final driveIds = <String>{};

        // Удаляем подколлекцию сообщений чанками по 400 и собираем Drive-файлы
        while (true) {
          final msgSnap = await roomRef.collection('messages').limit(400).get();
          if (msgSnap.docs.isEmpty) break;
          final batch = db.batch();
          for (final msgDoc in msgSnap.docs) {
            driveIds.addAll(MediaService.extractDriveFileIds(msgDoc.data()));
            batch.delete(msgDoc.reference);
          }
          await batch.commit();
        }

        if (driveIds.isNotEmpty) {
          await MediaService.enqueueDriveDeletes(driveIds, source: 'chat_rooms');
        }

        await roomRef.delete();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Чат, сообщения и медиафайлы удалены')),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Ошибка удаления чата: $e'),
              backgroundColor: context.appColors.danger,
            ),
          );
        }
      }
    }
  }

  Future<void> _openGeneralTeamChat() async {
    final roomId = await getOrCreateTeamGeneralChatRoom(_myNormalizedPhone);
    if (!mounted) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PrivateChatScreen(
          roomId: roomId,
          targetName: 'Общий чат команды',
        ),
      ),
    );
  }

  Future<void> _startChatWithEmployee(
      String empPhone, String empName) async {
    final myNorm = _myNormalizedPhone;
    final otherNorm = normalizeTmPhone(empPhone) ?? empPhone.trim();
    if (myNorm.isEmpty || otherNorm.isEmpty || otherNorm == myNorm) return;

    final List<String> participants = [myNorm, otherNorm]..sort();
    final String roomId = buildTeamDirectChatRoomId(myNorm, otherNorm);

    final roomRef =
        FirebaseFirestore.instance.collection('chat_rooms').doc(roomId);
    final doc = await roomRef.get();

    if (!doc.exists) {
      await roomRef.set(
        {
          'type': 'team',
          'is_group': false,
          'participants': participants,
          'created_at': FieldValue.serverTimestamp(),
          'last_message': 'Чат создан',
          'last_message_time': FieldValue.serverTimestamp(),
          'unread_count': 0,
          'last_sender': myNorm,
        },
        SetOptions(merge: true),
      );
    }

    if (mounted) {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) =>
              PrivateChatScreen(roomId: roomId, targetName: empName),
        ),
      );
    }
  }

  void _showCreateGroupDialog() {
    final nameController = TextEditingController();
    final List<String> selectedPhones = [];
    bool isSaving = false;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (modalCtx, setModalState) {
          final c = context.appColors;
          return SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.of(ctx).viewInsets.bottom,
                left: 16,
                right: 16,
                top: 16,
              ),
              child: FractionallySizedBox(
                heightFactor: 0.85,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Container(
                        width: 44,
                        height: 4,
                        decoration: BoxDecoration(
                          color: c.border,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Создание новой группы',
                      style: AppTheme.displayStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: c.textPrimary,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: nameController,
                      style: TextStyle(color: c.textPrimary),
                      decoration: InputDecoration(
                        labelText: 'Название группы',
                        labelStyle: TextStyle(color: c.textSecondary),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Выберите участников:',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: c.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: FutureBuilder<QuerySnapshot>(
                        future: FirebaseFirestore.instance
                            .collection('employees')
                            .get(),
                        builder: (context, snapshot) {
                          if (snapshot.connectionState ==
                              ConnectionState.waiting) {
                            return const Center(
                                child: CircularProgressIndicator());
                          }
                          if (!snapshot.hasData ||
                              snapshot.data!.docs.isEmpty) {
                            return const Center(
                                child: Text('Нет сотрудников для добавления'));
                          }

                          final emps = snapshot.data!.docs.where((d) {
                            final empData = d.data() as Map<String, dynamic>;
                            if (empData['is_approved'] == false) return false;
                            return !_isSelfEmployee(d.id, empData);
                          }).toList();

                          if (emps.isEmpty) {
                            return Center(
                              child: Text(
                                'Нет других одобренных сотрудников',
                                style: TextStyle(color: c.textSecondary),
                              ),
                            );
                          }

                          return ListView.builder(
                            itemCount: emps.length,
                            itemBuilder: (context, i) {
                              final empDoc = emps[i];
                              final empData =
                                  empDoc.data() as Map<String, dynamic>;
                              final phone =
                                  _resolveEmployeePhone(empDoc.id, empData);
                              final name =
                                  (empData['name'] ?? 'Сотрудник').toString();
                              final role = (empData['role'] ?? '').toString();
                              return CheckboxListTile(
                                activeColor: c.accent,
                                checkColor: Colors.white,
                                title: Text(
                                  name,
                                  style: TextStyle(color: c.textPrimary),
                                ),
                                subtitle: Text(
                                  role.isNotEmpty ? '$role • $phone' : phone,
                                  style: TextStyle(
                                    color: c.textSecondary,
                                    fontSize: 12,
                                  ),
                                ),
                                value: selectedPhones.contains(phone),
                                onChanged: (val) {
                                  setModalState(() {
                                    if (val == true) {
                                      if (!selectedPhones.contains(phone)) {
                                        selectedPhones.add(phone);
                                      }
                                    } else {
                                      selectedPhones.remove(phone);
                                    }
                                  });
                                },
                              );
                            },
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: 16),
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 15),
                        backgroundColor: c.accent,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius:
                              BorderRadius.circular(AppTheme.radiusControl),
                        ),
                      ),
                      onPressed: isSaving
                          ? null
                          : () async {
                              final groupTitle = nameController.text.trim();
                              if (groupTitle.isEmpty) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                      content: Text('Введите название группы')),
                                );
                                return;
                              }
                              if (selectedPhones.isEmpty) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                      content: Text(
                                          'Выберите хотя бы 1 сотрудника')),
                                );
                                return;
                              }
                              setModalState(() => isSaving = true);
                              try {
                                final myNorm = _myNormalizedPhone;
                                final participants = <String>{
                                  if (myNorm.isNotEmpty) myNorm,
                                  ...selectedPhones,
                                }.toList();
                                final roomId =
                                    'team_group_${DateTime.now().millisecondsSinceEpoch}';
                                await FirebaseFirestore.instance
                                    .collection('chat_rooms')
                                    .doc(roomId)
                                    .set({
                                  'type': 'team',
                                  'is_group': true,
                                  'is_general': false,
                                  'group_name': groupTitle,
                                  'participants': participants,
                                  'created_at': FieldValue.serverTimestamp(),
                                  'last_message': 'Группа создана',
                                  'last_message_time':
                                      FieldValue.serverTimestamp(),
                                  'unread_count': 0,
                                  'last_sender': myNorm,
                                });
                                if (context.mounted) {
                                  Navigator.pop(ctx);
                                  Navigator.push(
                                    context,
                                    MaterialPageRoute(
                                      builder: (_) => PrivateChatScreen(
                                        roomId: roomId,
                                        targetName: groupTitle,
                                      ),
                                    ),
                                  );
                                }
                              } catch (e) {
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(content: Text('Ошибка: $e')),
                                  );
                                }
                              } finally {
                                if (ctx.mounted) {
                                  setModalState(() => isSaving = false);
                                }
                              }
                            },
                      child: isSaving
                          ? const SizedBox(
                              height: 20,
                              width: 20,
                              child: CircularProgressIndicator(
                                color: Colors.white,
                                strokeWidth: 2,
                              ),
                            )
                          : const Text(
                              'СОЗДАТЬ ГРУППУ',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                    ),
                    const SizedBox(height: 16),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Future<String> _resolveClientDisplayName(String clientPhone) async {
    final normalized = normalizeTmPhone(clientPhone) ?? clientPhone.trim();
    if (normalized.isEmpty) return 'Клиент';
    try {
      final direct = await FirebaseFirestore.instance
          .collection('clients')
          .doc(normalized)
          .get();
      if (direct.exists && direct.data() != null) {
        final name = (direct.data()!['name'] ?? '').toString().trim();
        if (name.isNotEmpty) return name;
      }
      final q = await FirebaseFirestore.instance
          .collection('clients')
          .where('phone', isEqualTo: normalized)
          .limit(1)
          .get();
      if (q.docs.isNotEmpty) {
        final name = (q.docs.first.data()['name'] ?? '').toString().trim();
        if (name.isNotEmpty) return name;
      }
    } catch (_) {}
    return normalized;
  }

  Widget _buildClientChatsTab(List<QueryDocumentSnapshot> allRooms) {
    final c = context.appColors;
    final rooms = allRooms.where((doc) {
      final data = doc.data() as Map<String, dynamic>;
      final isPrivate =
          data['type'] == 'private' || doc.id.startsWith('private_');
      if (!isPrivate) return false;
      final clientPhone = extractClientPhoneFromRoom(data, roomId: doc.id);
      if (clientPhone.isEmpty) return _myRole == 'Владелец';
      return canEmployeeSeeClientChat(
        role: _myRole,
        permissions: _myPermissions,
        employeePhone: _myNormalizedPhone,
        clientPhone: clientPhone,
        activeMastersByClient: _activeMastersByClient,
      );
    }).toList();

    if (rooms.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.support_agent_outlined, size: 64, color: c.border),
              const SizedBox(height: 16),
              Text(
                'Нет активных чатов с клиентами',
                style: TextStyle(
                  color: c.textSecondary,
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      );
    }

    rooms.sort((a, b) {
      final aTime = (a.data() as Map<String, dynamic>)['last_message_time']
          as Timestamp?;
      final bTime = (b.data() as Map<String, dynamic>)['last_message_time']
          as Timestamp?;
      if (aTime == null && bTime == null) return 0;
      if (aTime == null) return 1;
      if (bTime == null) return -1;
      return bTime.compareTo(aTime);
    });

    return SafeArea(
      top: false,
      child: ListView.builder(
        padding: EdgeInsets.only(
          top: 8.0,
          left: 8.0,
          right: 8.0,
          bottom: MediaQuery.of(context).padding.bottom + 24,
        ),
        itemCount: rooms.length,
        itemBuilder: (context, i) {
          final roomDoc = rooms[i];
          final data = roomDoc.data() as Map<String, dynamic>;
          final String clientPhone =
              extractClientPhoneFromRoom(data, roomId: roomDoc.id);

          final int unreadCount = (data['unread_count'] as num?)?.toInt() ?? 0;
          final String lastSender = (data['last_sender'] ?? '').toString();
          final bool isClientSender = clientPhone.isNotEmpty &&
              (lastSender == clientPhone ||
                  (normalizeTmPhone(lastSender) ?? lastSender) ==
                      (normalizeTmPhone(clientPhone) ?? clientPhone));

          return FutureBuilder<String>(
            future: _resolveClientDisplayName(clientPhone),
            builder: (context, nameSnap) {
              final displayName = nameSnap.data ?? clientPhone;
              return Card(
                elevation: 0,
                color: c.surface,
                margin: const EdgeInsets.symmetric(vertical: 4, horizontal: 8),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppTheme.radiusCard),
                  side: BorderSide(
                    color: isClientSender && unreadCount > 0
                        ? c.accent.withOpacity(0.5)
                        : c.border,
                    width: 1,
                  ),
                ),
                child: ListTile(
                  leading: Badge(
                    isLabelVisible: isClientSender && unreadCount > 0,
                    backgroundColor: c.danger,
                    label: Text(unreadCount.toString()),
                    child: Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: c.accent.withOpacity(0.14),
                        shape: BoxShape.circle,
                        border: Border.all(color: c.accent.withOpacity(0.3)),
                      ),
                      child: Icon(Icons.person_outline, color: c.accentText),
                    ),
                  ),
                  title: Text(
                    displayName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 15.5,
                      color: c.textPrimary,
                    ),
                  ),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (displayName != clientPhone && clientPhone.isNotEmpty)
                        Text(
                          clientPhone,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: c.textSecondary,
                          ),
                        ),
                      Text(
                        (data['last_message'] ?? 'Нет сообщений').toString(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: c.textSecondary),
                      ),
                    ],
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_canDeleteChats)
                        IconButton(
                          tooltip: 'Удалить чат',
                          icon: Icon(Icons.delete_outline, color: c.danger),
                          onPressed: () => _deleteChat(roomDoc.id),
                        ),
                      Icon(Icons.chevron_right_rounded, color: c.textSecondary),
                    ],
                  ),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => PrivateChatScreen(
                        roomId: roomDoc.id,
                        targetName: displayName,
                      ),
                    ),
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }

  Widget _buildTeamChatsTab(List<QueryDocumentSnapshot> allRooms) {
    final c = context.appColors;
    final myNorm = _myNormalizedPhone;

    // Индексируем командные комнаты локально в Dart (0 составных индексов!)
    final Map<String, Map<String, dynamic>> roomsById = {};
    final List<QueryDocumentSnapshot> customGroups = [];

    for (final doc in allRooms) {
      final data = doc.data() as Map<String, dynamic>;
      final bool isTeam = data['type'] == 'team' || doc.id.startsWith('team_');
      if (!isTeam) continue;
      roomsById[doc.id] = data;

      if (doc.id == kTeamGeneralChatRoomId || data['is_general'] == true) {
        continue;
      }
      if (data['is_group'] == true) {
        final participants = data['participants'] as List<dynamic>? ?? [];
        if (_participantsContainMe(participants)) {
          customGroups.add(doc);
        }
      }
    }

    customGroups.sort((a, b) {
      final aTime = (a.data() as Map<String, dynamic>)['last_message_time']
          as Timestamp?;
      final bTime = (b.data() as Map<String, dynamic>)['last_message_time']
          as Timestamp?;
      if (aTime == null && bTime == null) return 0;
      if (aTime == null) return 1;
      if (bTime == null) return -1;
      return bTime.compareTo(aTime);
    });

    final generalData = roomsById[kTeamGeneralChatRoomId];
    final int generalUnread =
        (generalData?['unread_count'] as num?)?.toInt() ?? 0;
    final String generalLastSender =
        (generalData?['last_sender'] ?? '').toString();
    final bool generalHasUnread = generalUnread > 0 &&
        generalLastSender.isNotEmpty &&
        (normalizeTmPhone(generalLastSender) ?? generalLastSender) != myNorm;
    final String generalLastMsg =
        (generalData?['last_message'] ?? 'Общая переписка всех сотрудников')
            .toString();

    return StreamBuilder<QuerySnapshot>(
      stream: _employeesStream,
      builder: (context, empSnapshot) {
        if (empSnapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }

        // Строго исключаем самого текущего сотрудника и неодобренных
        final employees = (empSnapshot.data?.docs ?? []).where((d) {
          final data = d.data() as Map<String, dynamic>;
          if (data['is_approved'] == false) return false;
          return !_isSelfEmployee(d.id, data);
        }).toList();

        employees.sort((a, b) {
          final aName = ((a.data() as Map<String, dynamic>)['name'] ?? '')
              .toString()
              .toLowerCase();
          final bName = ((b.data() as Map<String, dynamic>)['name'] ?? '')
              .toString()
              .toLowerCase();
          return aName.compareTo(bName);
        });

        return SafeArea(
          top: false,
          child: ListView(
            padding: EdgeInsets.only(
              top: 8.0,
              left: 8.0,
              right: 8.0,
              bottom: MediaQuery.of(context).padding.bottom + 84,
            ),
            children: [
              // 1. ОБЩИЙ ЧАТ СОТРУДНИКОВ
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Text(
                  'ОБЩИЙ ЧАТ',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: c.textSecondary,
                    fontSize: 12,
                    letterSpacing: 0.8,
                  ),
                ),
              ),
              Card(
                elevation: 0,
                color: c.surface,
                margin: const EdgeInsets.symmetric(vertical: 4, horizontal: 8),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppTheme.radiusCard),
                  side: BorderSide(
                    color: generalHasUnread
                        ? c.accent.withOpacity(0.55)
                        : c.border,
                    width: 1,
                  ),
                ),
                child: ListTile(
                  leading: Badge(
                    isLabelVisible: generalHasUnread,
                    backgroundColor: c.danger,
                    label: Text(generalUnread.toString()),
                    child: Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: c.accent.withOpacity(0.14),
                        shape: BoxShape.circle,
                        border: Border.all(color: c.accent.withOpacity(0.35)),
                      ),
                      child: Icon(Icons.forum_outlined, color: c.accentText),
                    ),
                  ),
                  title: Text(
                    'Общий чат команды',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: c.textPrimary,
                    ),
                  ),
                  subtitle: Text(
                    generalLastMsg,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: c.textSecondary),
                  ),
                  trailing:
                      Icon(Icons.chevron_right_rounded, color: c.textSecondary),
                  onTap: _openGeneralTeamChat,
                ),
              ),

              // 2. ГРУППОВЫЕ ЧАТЫ СОТРУДНИКОВ
              if (customGroups.isNotEmpty) ...[
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  child: Text(
                    'ГРУППЫ',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: c.textSecondary,
                      fontSize: 12,
                      letterSpacing: 0.8,
                    ),
                  ),
                ),
                ...customGroups.map((g) {
                  final data = g.data() as Map<String, dynamic>;
                  final int unreadCount =
                      (data['unread_count'] as num?)?.toInt() ?? 0;
                  final String lastSender =
                      (data['last_sender'] ?? '').toString();
                  final bool isOther = lastSender.isNotEmpty &&
                      (normalizeTmPhone(lastSender) ?? lastSender) != myNorm;
                  return Card(
                    elevation: 0,
                    color: c.surface,
                    margin:
                        const EdgeInsets.symmetric(vertical: 4, horizontal: 8),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppTheme.radiusCard),
                      side: BorderSide(color: c.border),
                    ),
                    child: ListTile(
                      leading: Badge(
                        isLabelVisible: isOther && unreadCount > 0,
                        backgroundColor: c.danger,
                        label: Text(unreadCount.toString()),
                        child: Container(
                          width: 42,
                          height: 42,
                          decoration: BoxDecoration(
                            color: c.accent.withOpacity(0.14),
                            shape: BoxShape.circle,
                            border:
                                Border.all(color: c.accent.withOpacity(0.3)),
                          ),
                          child:
                              Icon(Icons.group_outlined, color: c.accentText),
                        ),
                      ),
                      title: Text(
                        (data['group_name'] ?? 'Группа').toString(),
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: c.textPrimary,
                        ),
                      ),
                      subtitle: Text(
                        (data['last_message'] ?? '').toString(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: c.textSecondary),
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_canDeleteChats)
                            IconButton(
                              tooltip: 'Удалить группу',
                              icon: Icon(Icons.delete_outline, color: c.danger),
                              onPressed: () => _deleteChat(g.id),
                            ),
                          Icon(Icons.chevron_right_rounded,
                              color: c.textSecondary),
                        ],
                      ),
                      onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => PrivateChatScreen(
                            roomId: g.id,
                            targetName:
                                (data['group_name'] ?? 'Группа').toString(),
                          ),
                        ),
                      ),
                    ),
                  );
                }),
              ],

              // 3. ЛИЧНЫЕ 1-НА-1 ДИАЛОГИ С КОЛЛЕГАМИ (БЕЗ САМОГО СЕБЯ)
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Text(
                  'ЛИЧНЫЕ ЧАТЫ (1-НА-1)',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: c.textSecondary,
                    fontSize: 12,
                    letterSpacing: 0.8,
                  ),
                ),
              ),
              if (employees.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(20),
                  child: Center(
                    child: Text(
                      'Других сотрудников пока нет',
                      style: TextStyle(color: c.textSecondary),
                    ),
                  ),
                )
              else
                ...employees.map((e) {
                  final data = e.data() as Map<String, dynamic>;
                  final empPhone = _resolveEmployeePhone(e.id, data);
                  final empName = (data['name'] ?? 'Сотрудник').toString();
                  final empRole = (data['role'] ?? '').toString();
                  final roomId = buildTeamDirectChatRoomId(myNorm, empPhone);
                  final roomData = roomsById[roomId];

                  final int unreadCount =
                      (roomData?['unread_count'] as num?)?.toInt() ?? 0;
                  final String lastSender =
                      (roomData?['last_sender'] ?? '').toString();
                  final bool isOtherSender = lastSender.isNotEmpty &&
                      (normalizeTmPhone(lastSender) ?? lastSender) != myNorm;
                  final String lastMsg =
                      (roomData?['last_message'] ?? 'Начать переписку')
                          .toString();

                  return Card(
                    elevation: 0,
                    color: c.surface,
                    margin:
                        const EdgeInsets.symmetric(vertical: 4, horizontal: 8),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppTheme.radiusCard),
                      side: BorderSide(color: c.border),
                    ),
                    child: ListTile(
                      leading: Badge(
                        isLabelVisible: isOtherSender && unreadCount > 0,
                        backgroundColor: c.danger,
                        label: Text(unreadCount.toString()),
                        child: Container(
                          width: 42,
                          height: 42,
                          decoration: BoxDecoration(
                            color: c.surfaceSubtle,
                            shape: BoxShape.circle,
                            border: Border.all(color: c.border),
                          ),
                          child: Icon(Icons.person_outline, color: c.accentText),
                        ),
                      ),
                      title: Row(
                        children: [
                          Expanded(
                            child: Text(
                              empName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                color: c.textPrimary,
                              ),
                            ),
                          ),
                          if (empRole.isNotEmpty) ...[
                            const SizedBox(width: 6),
                            Text(
                              empRole,
                              style: TextStyle(
                                fontSize: 11,
                                color: c.textSecondary,
                              ),
                            ),
                          ],
                        ],
                      ),
                      subtitle: Text(
                        lastMsg,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: c.textSecondary),
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_canDeleteChats && roomData != null)
                            IconButton(
                              tooltip: 'Удалить чат',
                              icon: Icon(Icons.delete_outline, color: c.danger),
                              onPressed: () => _deleteChat(roomId),
                            ),
                          Icon(Icons.chevron_right_rounded,
                              color: c.textSecondary),
                        ],
                      ),
                      onTap: () => _startChatWithEmployee(empPhone, empName),
                    ),
                  );
                }),
            ],
          ),
        );
      },
    );
  }

  int _countClientUnread(List<QueryDocumentSnapshot> allRooms) {
    int total = 0;
    for (final doc in allRooms) {
      final data = doc.data() as Map<String, dynamic>;
      if (data['type'] != 'private' && !doc.id.startsWith('private_')) continue;
      final cnt = (data['unread_count'] as num?)?.toInt() ?? 0;
      if (cnt <= 0) continue;
      final clientPhone = extractClientPhoneFromRoom(data, roomId: doc.id);
      if (clientPhone.isEmpty) continue;
      if (!canEmployeeSeeClientChat(
        role: _myRole,
        permissions: _myPermissions,
        employeePhone: _myNormalizedPhone,
        clientPhone: clientPhone,
        activeMastersByClient: _activeMastersByClient,
      )) {
        continue;
      }
      final lastSender = (data['last_sender'] ?? '').toString();
      if ((normalizeTmPhone(lastSender) ?? lastSender) == clientPhone) {
        total += cnt;
      }
    }
    return total;
  }

  int _countTeamUnread(List<QueryDocumentSnapshot> allRooms) {
    final myNorm = _myNormalizedPhone;
    int total = 0;
    for (final doc in allRooms) {
      final data = doc.data() as Map<String, dynamic>;
      if (data['type'] != 'team' && !doc.id.startsWith('team_')) continue;
      final cnt = (data['unread_count'] as num?)?.toInt() ?? 0;
      if (cnt <= 0) continue;
      final lastSender = (data['last_sender'] ?? '').toString();
      if ((normalizeTmPhone(lastSender) ?? lastSender) == myNorm) continue;
      final bool isGeneral =
          doc.id == kTeamGeneralChatRoomId || data['is_general'] == true;
      final participants = data['participants'] as List<dynamic>? ?? [];
      if (isGeneral || _participantsContainMe(participants)) {
        total += cnt;
      }
    }
    return total;
  }

  Widget _buildTabTitle(String label, IconData icon, int unreadCount) {
    final c = context.appColors;
    return Tab(
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 18),
          const SizedBox(width: 6),
          Text(label),
          if (unreadCount > 0) ...[
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
              decoration: BoxDecoration(
                color: c.danger,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                unreadCount > 99 ? '99+' : '$unreadCount',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;

    if (_isLoadingUser) {
      return Scaffold(
        backgroundColor: c.background,
        appBar: AppBar(title: const Text('Чаты')),
        body: Center(child: CircularProgressIndicator(color: c.accent)),
      );
    }

    final bool showTabs = _canShowClientChatsTab && _tabController != null;
    final bool isOnTeamTab = !showTabs || _tabController!.index == 1;

    return StreamBuilder<QuerySnapshot>(
      stream: _chatRoomsStream,
      builder: (context, snapshot) {
        final allRooms = snapshot.data?.docs ?? const <QueryDocumentSnapshot>[];
        final clientUnread = showTabs ? _countClientUnread(allRooms) : 0;
        final teamUnread = _countTeamUnread(allRooms);

        return Scaffold(
          backgroundColor: c.background,
          appBar: AppBar(
            title: Text(showTabs ? 'Чаты' : 'Чат команды'),
            bottom: showTabs
                ? TabBar(
                    controller: _tabController,
                    labelColor: c.accentText,
                    unselectedLabelColor: c.textSecondary,
                    indicatorColor: c.accent,
                    tabs: [
                      _buildTabTitle(
                        'Клиенты',
                        Icons.support_agent_rounded,
                        clientUnread,
                      ),
                      _buildTabTitle(
                        'Команда',
                        Icons.groups_outlined,
                        teamUnread,
                      ),
                    ],
                  )
                : null,
          ),
          floatingActionButton: isOnTeamTab
              ? FloatingActionButton(
                  tooltip: 'Создать групповой чат',
                  onPressed: _showCreateGroupDialog,
                  backgroundColor: c.accent,
                  foregroundColor: Colors.white,
                  child: const Icon(Icons.group_add_outlined),
                )
              : null,
          body: ResponsiveBody(
            preset: ResponsivePreset.list,
            child: snapshot.connectionState == ConnectionState.waiting &&
                    !snapshot.hasData
                ? Center(child: CircularProgressIndicator(color: c.accent))
                : (showTabs
                    ? TabBarView(
                        controller: _tabController,
                        children: [
                          _buildClientChatsTab(allRooms),
                          _buildTeamChatsTab(allRooms),
                        ],
                      )
                    : _buildTeamChatsTab(allRooms)),
          ),
        );
      },
    );
  }
}

// ============================================================================
// СОВМЕСТИМЫЕ ОБЁРТКИ ДЛЯ ПЕРЕХОДОВ ИЗ DASHBOARD, PUSH И WINDOWS TOAST
// ============================================================================
class ClientChatsListScreen extends StatelessWidget {
  const ClientChatsListScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return const ChatsHubScreen(initialTab: 0);
  }
}

class TeamChatsListScreen extends StatelessWidget {
  const TeamChatsListScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return const ChatsHubScreen(initialTab: 1);
  }
}
