import '../theme/app_theme.dart';
import '../widgets/responsive_layout.dart';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared_preferences/shared_preferences.dart';

class EmployeesManagementScreen extends StatefulWidget {
  const EmployeesManagementScreen({super.key});

  @override
  State<EmployeesManagementScreen> createState() =>
      _EmployeesManagementScreenState();
}

class _EmployeesManagementScreenState extends State<EmployeesManagementScreen> {
  final List<String> _allRoles = const [
    'Исполнитель (Мастер)',
    'Менеджер',
    'Администратор',
    'Маркетолог',
    'Владелец',
  ];

  String _myPhone = '';
  String _myRole = 'Сотрудник';
  List<dynamic> _myPermissions = [];
  bool _isLoadingMyRole = true;
  late final Stream<QuerySnapshot> _employeesStream;

  bool get _isOwner => _myRole == 'Владелец';

  bool get _canManageEmployees =>
      _myRole == 'Владелец' ||
      _myRole == 'Администратор' ||
      _myRole == 'Менеджер' ||
      _myPermissions.contains('manage_settings');

  List<String> get _assignableRoles => _isOwner
      ? _allRoles
      : _allRoles.where((r) => r != 'Владелец').toList();

  bool _isTargetOwner(Map<String, dynamic> data) =>
      (data['role'] ?? '').toString().trim() == 'Владелец';

  bool _isSelf(String phoneId) => _myPhone.isNotEmpty && phoneId == _myPhone;

  @override
  void initState() {
    super.initState();
    _employeesStream = FirebaseFirestore.instance
        .collection('employees')
        .orderBy('created_at', descending: true)
        .snapshots();
    _loadCurrentEmployeeRole();
  }

  Future<void> _loadCurrentEmployeeRole() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final phone = (prefs.getString('employee_phone') ?? '').trim();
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
          _isLoadingMyRole = false;
        });
      }
    } catch (e) {
      debugPrint('Ошибка загрузки прав сотрудника: $e');
      if (mounted) setState(() => _isLoadingMyRole = false);
    }
  }

  Future<int> _countActiveOwners() async {
    final snap = await FirebaseFirestore.instance
        .collection('employees')
        .where('role', isEqualTo: 'Владелец')
        .get();
    return snap.docs.where((d) => d.data()['is_approved'] == true).length;
  }

  // Одобрение сотрудника с назначением роли
  Future<void> _approveEmployee(String phoneId, String role) async {
    if (!_canManageEmployees) return;
    if (role == 'Владелец' && !_isOwner) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Только Владелец может назначать роль «Владелец»'),
            backgroundColor: context.appColors.danger,
          ),
        );
      }
      return;
    }

    try {
      await FirebaseFirestore.instance
          .collection('employees')
          .doc(phoneId)
          .update({
        'is_approved': true,
        'role': role,
        // По умолчанию новому сотруднику даем базовые права
        'permissions': ['view_own_orders'],
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: const Text('Сотрудник одобрен!'),
            backgroundColor: context.appColors.success));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Ошибка: $e'),
            backgroundColor: context.appColors.danger));
      }
    }
  }

  Future<bool> _confirmDeleteDialog({
    required String name,
    required String phoneId,
    required bool isPending,
  }) async {
    final c = context.appColors;
    final res = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          isPending ? 'Отклонить заявку?' : 'Уволить сотрудника?',
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
        content: Text(
          isPending
              ? 'Удалить заявку сотрудника $name ($phoneId)?'
              : 'Вы действительно хотите удалить доступ сотрудника $name ($phoneId)? Это действие нельзя отменить.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Отмена', style: TextStyle(color: c.textSecondary)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: c.danger,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(isPending ? 'Отклонить' : 'Удалить доступ'),
          ),
        ],
      ),
    );
    return res == true;
  }

  // Удаление (отклонение заявки или увольнение) с защитой Владельца и самого себя
  Future<bool> _deleteEmployee(
    String phoneId,
    Map<String, dynamic> targetData, {
    required bool isPending,
  }) async {
    if (!_canManageEmployees) return false;

    if (_isSelf(phoneId)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Нельзя удалить собственный аккаунт'),
            backgroundColor: context.appColors.danger,
          ),
        );
      }
      return false;
    }

    final bool targetIsOwner = _isTargetOwner(targetData);
    if (targetIsOwner && !_isOwner) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Только Владелец может удалить Владельца'),
            backgroundColor: context.appColors.danger,
          ),
        );
      }
      return false;
    }

    final targetName = (targetData['name'] ?? 'Сотрудник').toString();
    final confirmed = await _confirmDeleteDialog(
      name: targetName,
      phoneId: phoneId,
      isPending: isPending,
    );
    if (!confirmed) return false;

    try {
      final docRef =
          FirebaseFirestore.instance.collection('employees').doc(phoneId);
      final freshDoc = await docRef.get();
      final freshRole = (freshDoc.data()?['role'] ?? '').toString().trim();
      final freshApproved = freshDoc.data()?['is_approved'] == true;

      if (freshRole == 'Владелец') {
        if (!_isOwner) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: const Text('Только Владелец может удалить Владельца'),
                backgroundColor: context.appColors.danger,
              ),
            );
          }
          return false;
        }
        if (freshApproved) {
          final ownersCount = await _countActiveOwners();
          if (ownersCount <= 1) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: const Text('Нельзя удалить последнего Владельца'),
                  backgroundColor: context.appColors.danger,
                ),
              );
            }
            return false;
          }
        }
      }

      await docRef.delete();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: const Text('Доступ удален'),
            backgroundColor: context.appColors.warning));
      }
      return true;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Ошибка: $e'),
            backgroundColor: context.appColors.danger));
      }
      return false;
    }
  }

  // --- ОБНОВЛЕНИЕ ПРАВ ДОСТУПА ---
  Future<void> _updatePermissions(
      String phoneId, List<dynamic> permissions) async {
    if (!_canManageEmployees) return;
    try {
      await FirebaseFirestore.instance
          .collection('employees')
          .doc(phoneId)
          .update({
        'permissions': permissions,
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: const Text('Права обновлены!'),
            backgroundColor: context.appColors.success));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Ошибка: $e'),
            backgroundColor: context.appColors.danger));
      }
    }
  }

  // Всплывающее окно для НОВЫХ заявок
  void _showApprovalDialog(Map<String, dynamic> data, String phoneId) {
    final availableRoles = _assignableRoles;
    String selectedRole = 'Исполнитель (Мастер)';
    if (!availableRoles.contains(selectedRole)) {
      selectedRole = availableRoles.first;
    }

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDlgState) {
          return AlertDialog(
            title: const Text('Модерация заявки',
                style: TextStyle(fontWeight: FontWeight.bold)),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Имя: ${data['name'] ?? 'Без имени'}',
                    style: const TextStyle(fontSize: 16)),
                const SizedBox(height: 4),
                Text('Телефон: ${data['phone'] ?? phoneId}',
                    style: const TextStyle(fontSize: 16)),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                      color: context.appColors.warning.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                          color: context.appColors.warning.withOpacity(0.45))),
                  child: Row(
                    children: [
                      Icon(Icons.sms, color: context.appColors.warning),
                      const SizedBox(width: 8),
                      Text('Код СМС: ${data['verification_code'] ?? 'Нет'}',
                          style: const TextStyle(
                              fontWeight: FontWeight.bold, fontSize: 16)),
                    ],
                  ),
                ),
                const SizedBox(height: 24),
                DropdownButtonFormField<String>(
                  value: selectedRole,
                  decoration:
                      const InputDecoration(labelText: 'Назначить должность'),
                  items: availableRoles
                      .map((r) => DropdownMenuItem(value: r, child: Text(r)))
                      .toList(),
                  onChanged: (val) => setDlgState(() => selectedRole = val!),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () async {
                  final deleted =
                      await _deleteEmployee(phoneId, data, isPending: true);
                  if (deleted && ctx.mounted) Navigator.pop(ctx);
                },
                style: TextButton.styleFrom(
                    foregroundColor: context.appColors.danger),
                child: const Text('Отклонить'),
              ),
              ElevatedButton(
                onPressed: () async {
                  await _approveEmployee(phoneId, selectedRole);
                  if (ctx.mounted) Navigator.pop(ctx);
                },
                style: ElevatedButton.styleFrom(
                    backgroundColor: context.appColors.success,
                    foregroundColor: Colors.white),
                child: const Text('Одобрить доступ'),
              ),
            ],
          );
        },
      ),
    );
  }

  // --- ВСПЛЫВАЮЩЕЕ ОКНО НАСТРОЙКИ ПРАВ ---
  void _showPermissionsDialog(Map<String, dynamic> data, String phoneId) {
    if (_isTargetOwner(data) && !_isOwner) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Только Владелец может изменять права Владельца'),
          backgroundColor: context.appColors.danger,
        ),
      );
      return;
    }

    final List<dynamic> currentPermissions =
        List<dynamic>.from((data['permissions'] as List<dynamic>?) ?? []);

    // Вспомогательная функция для чекбоксов
    Widget buildCheckbox(
        String key, String title, StateSetter setStateDialog) {
      return CheckboxListTile(
        title: Text(title, style: const TextStyle(fontSize: 14)),
        value: currentPermissions.contains(key),
        activeColor: context.appColors.accent,
        onChanged: (bool? value) {
          setStateDialog(() {
            if (value == true) {
              if (!currentPermissions.contains(key)) {
                currentPermissions.add(key);
              }
            } else {
              currentPermissions.remove(key);
            }
          });
        },
      );
    }

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setStateDialog) {
          return AlertDialog(
            title: Text('Права: ${data['name'] ?? 'Сотрудник'}',
                style:
                    const TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
            contentPadding: const EdgeInsets.symmetric(vertical: 16),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  buildCheckbox('view_all_orders',
                      'Видеть все заказы (чужие)', setStateDialog),
                  buildCheckbox('view_finance',
                      'Видеть финансы и статистику', setStateDialog),
                  buildCheckbox('manage_clients', 'Управлять базой клиентов',
                      setStateDialog),
                  buildCheckbox('manage_settings',
                      'Настройки, Услуги и Контент', setStateDialog),
                  buildCheckbox('send_push', 'Отправлять Push-рассылки',
                      setStateDialog),
                ],
              ),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text('Отмена',
                      style:
                          TextStyle(color: context.appColors.textSecondary))),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                    backgroundColor: context.appColors.accent,
                    foregroundColor: Colors.white),
                onPressed: () async {
                  await _updatePermissions(phoneId, currentPermissions);
                  if (ctx.mounted) Navigator.pop(ctx);
                },
                child: const Text('Сохранить права'),
              ),
            ],
          );
        },
      ),
    );
  }

  // Всплывающее окно для АКТИВНЫХ сотрудников
  void _showEditDialog(Map<String, dynamic> data, String phoneId) {
    final bool targetIsOwner = _isTargetOwner(data);
    final bool self = _isSelf(phoneId);

    if (targetIsOwner && !_isOwner) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Только Владелец может редактировать роль Владельца'),
          backgroundColor: context.appColors.danger,
        ),
      );
      return;
    }

    final availableRoles = _assignableRoles;
    String currentRole = (data['role'] ?? 'Исполнитель (Мастер)').toString();
    if (!availableRoles.contains(currentRole)) {
      currentRole = availableRoles.first;
    }

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDlgState) {
          return AlertDialog(
            title: Text((data['name'] ?? 'Сотрудник').toString(),
                style: const TextStyle(fontWeight: FontWeight.bold)),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Телефон: ${data['phone'] ?? phoneId}',
                    style: TextStyle(color: context.appColors.textSecondary)),
                const SizedBox(height: 24),
                DropdownButtonFormField<String>(
                  value: currentRole,
                  decoration:
                      const InputDecoration(labelText: 'Изменить должность'),
                  items: availableRoles
                      .map((r) => DropdownMenuItem(value: r, child: Text(r)))
                      .toList(),
                  onChanged: (val) => setDlgState(() => currentRole = val!),
                ),
              ],
            ),
            actions: [
              if (!self)
                TextButton.icon(
                  onPressed: () async {
                    final deleted = await _deleteEmployee(
                      phoneId,
                      data,
                      isPending: false,
                    );
                    if (deleted && ctx.mounted) Navigator.pop(ctx);
                  },
                  style: TextButton.styleFrom(
                      foregroundColor: context.appColors.danger),
                  icon: const Icon(Icons.person_off),
                  label: const Text('Уволить'),
                ),
              ElevatedButton(
                onPressed: () async {
                  if (currentRole == 'Владелец' && !_isOwner) {
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: const Text(
                              'Только Владелец может назначать роль «Владелец»'),
                          backgroundColor: context.appColors.danger,
                        ),
                      );
                    }
                    return;
                  }
                  if (targetIsOwner && currentRole != 'Владелец') {
                    final ownersCount = await _countActiveOwners();
                    if (ownersCount <= 1) {
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: const Text(
                                'Нельзя снять роль у последнего Владельца'),
                            backgroundColor: context.appColors.danger,
                          ),
                        );
                      }
                      return;
                    }
                  }
                  try {
                    await FirebaseFirestore.instance
                        .collection('employees')
                        .doc(phoneId)
                        .update({
                      'role': currentRole,
                    });
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                          content: const Text('Должность обновлена'),
                          backgroundColor: context.appColors.success));
                    }
                    if (ctx.mounted) Navigator.pop(ctx);
                  } catch (e) {
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                          content: Text('Ошибка: $e'),
                          backgroundColor: context.appColors.danger));
                    }
                  }
                },
                style: ElevatedButton.styleFrom(
                    backgroundColor: context.appColors.accent,
                    foregroundColor: Colors.white),
                child: const Text('Сохранить'),
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;

    if (_isLoadingMyRole) {
      return Scaffold(
        backgroundColor: c.background,
        appBar: AppBar(title: const Text('Сотрудники')),
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    if (!_canManageEmployees) {
      return Scaffold(
        backgroundColor: c.background,
        appBar: AppBar(title: const Text('Сотрудники')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              'Недостаточно прав для управления сотрудниками.',
              textAlign: TextAlign.center,
              style: TextStyle(color: c.textSecondary, fontSize: 16),
            ),
          ),
        ),
      );
    }

    return DefaultTabController(
      length: 2,
      child: Scaffold(
        backgroundColor: c.background,
        appBar: AppBar(
          title: const Text('Сотрудники'),
          bottom: TabBar(
            labelColor: c.accentText,
            unselectedLabelColor: c.textSecondary,
            indicatorColor: c.accent,
            dividerColor: c.border,
            tabs: const [
              Tab(text: 'ОЖИДАЮТ', icon: Icon(Icons.timer_outlined)),
              Tab(text: 'АКТИВНЫЕ', icon: Icon(Icons.check_circle_outline)),
            ],
          ),
        ),
        body: ResponsiveBody(
          preset: ResponsivePreset.list,
          child: StreamBuilder<QuerySnapshot>(
            stream: _employeesStream,
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const Center(child: CircularProgressIndicator());
              }
              if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
                return Center(
                    child: Text('Список сотрудников пуст',
                        style:
                            TextStyle(color: c.textSecondary, fontSize: 16)));
              }

              final docs = snapshot.data!.docs;
              final pending = docs
                  .where((d) =>
                      (d.data() as Map<String, dynamic>)['is_approved'] ==
                      false)
                  .toList();
              final active = docs
                  .where((d) =>
                      (d.data() as Map<String, dynamic>)['is_approved'] == true)
                  .toList();

              return TabBarView(
                children: [
                  // ВКЛАДКА 1: ОЖИДАЮТ
                  pending.isEmpty
                      ? Center(
                          child: Text('Нет новых заявок',
                              style: TextStyle(color: c.textSecondary)))
                      : SafeArea(
                          top: false,
                          child: ListView.builder(
                            padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
                            itemCount: pending.length,
                            itemBuilder: (ctx, i) {
                              final data =
                                  pending[i].data() as Map<String, dynamic>;
                              final docId = pending[i].id;
                              return Card(
                                elevation: 0,
                                color: c.surface,
                                margin: const EdgeInsets.only(bottom: 12),
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(
                                        AppTheme.radiusCard),
                                    side: BorderSide(
                                        color: c.warning.withOpacity(0.6),
                                        width: 1.4)),
                                child: ListTile(
                                  contentPadding: const EdgeInsets.symmetric(
                                      horizontal: 16, vertical: 8),
                                  leading: CircleAvatar(
                                      backgroundColor:
                                          c.warning.withOpacity(0.14),
                                      child: Icon(Icons.person_add,
                                          color: c.warning)),
                                  title: Text(data['name'] ?? 'Без имени',
                                      style: TextStyle(
                                          fontWeight: FontWeight.bold,
                                          color: c.textPrimary)),
                                  subtitle: Text(data['phone'] ?? '',
                                      style:
                                          TextStyle(color: c.textSecondary)),
                                  trailing: ElevatedButton(
                                    onPressed: () =>
                                        _showApprovalDialog(data, docId),
                                    child: const Text('Смотреть'),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),

                  // ВКЛАДКА 2: АКТИВНЫЕ
                  active.isEmpty
                      ? Center(
                          child: Text('Нет активных сотрудников',
                              style: TextStyle(color: c.textSecondary)))
                      : SafeArea(
                          top: false,
                          child: ListView.builder(
                            padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
                            itemCount: active.length,
                            itemBuilder: (ctx, i) {
                              final data =
                                  active[i].data() as Map<String, dynamic>;
                              final docId = active[i].id;
                              final bool targetIsOwner = _isTargetOwner(data);
                              final bool canEditTarget =
                                  !targetIsOwner || _isOwner;

                              return Card(
                                elevation: 0,
                                color: c.surface,
                                margin: const EdgeInsets.only(bottom: 8),
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(
                                        AppTheme.radiusCard),
                                    side:
                                        BorderSide(color: c.border, width: 1)),
                                child: ListTile(
                                  leading: CircleAvatar(
                                      backgroundColor:
                                          c.accent.withOpacity(0.14),
                                      child: Icon(Icons.person_outline,
                                          color: c.accentText)),
                                  title: Text(data['name'] ?? 'Без имени',
                                      style: TextStyle(
                                          fontWeight: FontWeight.bold,
                                          color: c.textPrimary)),
                                  subtitle: Text(
                                      '${data['role']} • ${data['phone']}',
                                      style:
                                          TextStyle(color: c.textSecondary)),
                                  trailing: canEditTarget
                                      ? Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            IconButton(
                                              icon: Icon(
                                                  Icons.security_outlined,
                                                  color: c.warning),
                                              tooltip: 'Права доступа',
                                              onPressed: () =>
                                                  _showPermissionsDialog(
                                                      data, docId),
                                            ),
                                            IconButton(
                                              icon: Icon(
                                                  Icons.settings_outlined,
                                                  color: c.textSecondary),
                                              tooltip: 'Настройки',
                                              onPressed: () =>
                                                  _showEditDialog(data, docId),
                                            ),
                                          ],
                                        )
                                      : Tooltip(
                                          message:
                                              'Редактировать Владельца может только Владелец',
                                          child: Icon(
                                            Icons.lock_outline_rounded,
                                            color: c.textSecondary,
                                            size: 20,
                                          ),
                                        ),
                                ),
                              );
                            },
                          ),
                        ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

