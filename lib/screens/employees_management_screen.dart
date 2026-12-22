import '../theme/app_theme.dart';
import '../widgets/responsive_layout.dart';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

class EmployeesManagementScreen extends StatefulWidget {
  const EmployeesManagementScreen({super.key});

  @override
  State<EmployeesManagementScreen> createState() => _EmployeesManagementScreenState();
}

class _EmployeesManagementScreenState extends State<EmployeesManagementScreen> {
  final List<String> _roles = [
    'Исполнитель (Мастер)',
    'Менеджер',
    'Администратор',
    'Маркетолог',
    'Владелец'
  ];

  // Одобрение сотрудника с назначением роли
  Future<void> _approveEmployee(String phoneId, String role) async {
    try {
      await FirebaseFirestore.instance.collection('employees').doc(phoneId).update({
        'is_approved': true,
        'role': role,
        // По умолчанию новому сотруднику даем базовые права
        'permissions': ['view_own_orders'] 
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Сотрудник одобрен!'), backgroundColor: Colors.green));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Ошибка: $e'), backgroundColor: Colors.red));
    }
  }

  // Удаление (отклонение заявки или увольнение)
  Future<void> _deleteEmployee(String phoneId) async {
    try {
      await FirebaseFirestore.instance.collection('employees').doc(phoneId).delete();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Доступ удален'), backgroundColor: context.appColors.warning));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Ошибка: $e'), backgroundColor: Colors.red));
    }
  }

  // --- НОВОЕ: ОБНОВЛЕНИЕ ПРАВ ДОСТУПА ---
  Future<void> _updatePermissions(String phoneId, List<dynamic> permissions) async {
    try {
      await FirebaseFirestore.instance.collection('employees').doc(phoneId).update({
        'permissions': permissions,
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Права обновлены!'), backgroundColor: Colors.green));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Ошибка: $e'), backgroundColor: Colors.red));
    }
  }

  // Всплывающее окно для НОВЫХ заявок
  void _showApprovalDialog(Map<String, dynamic> data, String phoneId) {
    String selectedRole = 'Исполнитель (Мастер)';
    
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setState) {
          return AlertDialog(
            title: const Text('Модерация заявки', style: TextStyle(fontWeight: FontWeight.bold)),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Имя: ${data['name']}', style: const TextStyle(fontSize: 16)),
                const SizedBox(height: 4),
                Text('Телефон: ${data['phone']}', style: const TextStyle(fontSize: 16)),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(color: context.appColors.warning.withOpacity(0.12), borderRadius: BorderRadius.circular(8), border: Border.all(color: context.appColors.warning.withOpacity(0.45))),
                  child: Row(
                    children: [
                      Icon(Icons.sms, color: context.appColors.warning),
                      const SizedBox(width: 8),
                      Text('Код СМС: ${data['verification_code'] ?? 'Нет'}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                    ],
                  ),
                ),
                const SizedBox(height: 24),
                DropdownButtonFormField<String>(
                  value: selectedRole,
                  decoration: const InputDecoration(labelText: 'Назначить должность'),
                  items: _roles.map((r) => DropdownMenuItem(value: r, child: Text(r))).toList(),
                  onChanged: (val) => setState(() => selectedRole = val!),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () {
                  _deleteEmployee(phoneId);
                  Navigator.pop(ctx);
                },
                style: TextButton.styleFrom(foregroundColor: Colors.red),
                child: const Text('Отклонить'),
              ),
              ElevatedButton(
                onPressed: () {
                  _approveEmployee(phoneId, selectedRole);
                  Navigator.pop(ctx);
                },
                style: ElevatedButton.styleFrom(backgroundColor: Colors.green[700], foregroundColor: Colors.white),
                child: const Text('Одобрить доступ'),
              ),
            ],
          );
        }
      ),
    );
  }

  // --- НОВОЕ: ВСПЛЫВАЮЩЕЕ ОКНО НАСТРОЙКИ ПРАВ ---
  void _showPermissionsDialog(Map<String, dynamic> data, String phoneId) {
    List<dynamic> currentPermissions = data['permissions'] ?? [];
    
    // Вспомогательная функция для чекбоксов
    Widget buildCheckbox(String key, String title, StateSetter setStateDialog) {
      return CheckboxListTile(
        title: Text(title, style: const TextStyle(fontSize: 14)),
        value: currentPermissions.contains(key),
        activeColor: context.appColors.accent,
        onChanged: (bool? value) {
          setStateDialog(() {
            if (value == true) {
              currentPermissions.add(key);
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
            title: Text('Права: ${data['name']}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
            contentPadding: const EdgeInsets.symmetric(vertical: 16),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  buildCheckbox('view_all_orders', 'Видеть все заказы (чужие)', setStateDialog),
                  buildCheckbox('view_finance', 'Видеть финансы и статистику', setStateDialog),
                  buildCheckbox('manage_clients', 'Управлять базой клиентов', setStateDialog),
                  buildCheckbox('manage_settings', 'Настройки, Услуги и Контент', setStateDialog),
                  buildCheckbox('send_push', 'Отправлять Push-рассылки', setStateDialog),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: Text('Отмена', style: TextStyle(color: context.appColors.textSecondary))),
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: context.appColors.accent, foregroundColor: Colors.white),
                onPressed: () {
                  _updatePermissions(phoneId, currentPermissions);
                  Navigator.pop(ctx);
                },
                child: const Text('Сохранить права'),
              ),
            ],
          );
        }
      ),
    );
  }

  // Всплывающее окно для АКТИВНЫХ сотрудников
  void _showEditDialog(Map<String, dynamic> data, String phoneId) {
    String currentRole = data['role'] ?? 'Исполнитель (Мастер)';
    if (!_roles.contains(currentRole)) currentRole = _roles[0];
    
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setState) {
          return AlertDialog(
            title: Text(data['name'], style: const TextStyle(fontWeight: FontWeight.bold)),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Телефон: ${data['phone']}', style: TextStyle(color: context.appColors.textSecondary)),
                const SizedBox(height: 24),
                DropdownButtonFormField<String>(
                  value: currentRole,
                  decoration: const InputDecoration(labelText: 'Изменить должность'),
                  items: _roles.map((r) => DropdownMenuItem(value: r, child: Text(r))).toList(),
                  onChanged: (val) => setState(() => currentRole = val!),
                ),
              ],
            ),
            actions: [
              TextButton.icon(
                onPressed: () {
                  _deleteEmployee(phoneId);
                  Navigator.pop(ctx);
                },
                style: TextButton.styleFrom(foregroundColor: Colors.red),
                icon: const Icon(Icons.person_off),
                label: const Text('Уволить'),
              ),
              ElevatedButton(
                onPressed: () async {
                   await FirebaseFirestore.instance.collection('employees').doc(phoneId).update({
                    'role': currentRole,
                  });
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Должность обновлена'), backgroundColor: Colors.green));
                  }
                  Navigator.pop(ctx);
                },
                style: ElevatedButton.styleFrom(backgroundColor: context.appColors.accent, foregroundColor: Colors.white),
                child: const Text('Сохранить'),
              ),
            ],
          );
        }
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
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
          stream: FirebaseFirestore.instance.collection('employees').orderBy('created_at', descending: true).snapshots(),
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const Center(child: CircularProgressIndicator());
            }
            if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
              return Center(child: Text('Список сотрудников пуст', style: TextStyle(color: c.textSecondary, fontSize: 16)));
            }

            final docs = snapshot.data!.docs;
            final pending = docs.where((d) => (d.data() as Map<String, dynamic>)['is_approved'] == false).toList();
            final active = docs.where((d) => (d.data() as Map<String, dynamic>)['is_approved'] == true).toList();

            return TabBarView(
              children: [
                // ВКЛАДКА 1: ОЖИДАЮТ
                pending.isEmpty
                    ? Center(child: Text('Нет новых заявок', style: TextStyle(color: c.textSecondary)))
                    : SafeArea(
                        top: false,
                        child: ListView.builder(
                          padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
                          itemCount: pending.length,
                          itemBuilder: (ctx, i) {
                            final data = pending[i].data() as Map<String, dynamic>;
                            final docId = pending[i].id;
                            return Card(
                              elevation: 0,
                              color: c.surface,
                              margin: const EdgeInsets.only(bottom: 12),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppTheme.radiusCard), side: BorderSide(color: c.warning.withOpacity(0.6), width: 1.4)),
                              child: ListTile(
                                contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                                leading: CircleAvatar(backgroundColor: c.warning.withOpacity(0.14), child: Icon(Icons.person_add, color: c.warning)),
                                title: Text(data['name'] ?? 'Без имени', style: TextStyle(fontWeight: FontWeight.bold, color: c.textPrimary)),
                                subtitle: Text(data['phone'] ?? '', style: TextStyle(color: c.textSecondary)),
                                trailing: ElevatedButton(
                                  onPressed: () => _showApprovalDialog(data, docId),
                                  child: const Text('Смотреть'),
                                ),
                              ),
                            );
                          },
                        ),
                      ),

                // ВКЛАДКА 2: АКТИВНЫЕ
                active.isEmpty
                    ? Center(child: Text('Нет активных сотрудников', style: TextStyle(color: c.textSecondary)))
                    : SafeArea(
                        top: false,
                        child: ListView.builder(
                          padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
                          itemCount: active.length,
                          itemBuilder: (ctx, i) {
                            final data = active[i].data() as Map<String, dynamic>;
                            final docId = active[i].id;
                            return Card(
                              elevation: 0,
                              color: c.surface,
                              margin: const EdgeInsets.only(bottom: 8),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppTheme.radiusCard), side: BorderSide(color: c.border, width: 1)),
                              child: ListTile(
                                leading: CircleAvatar(backgroundColor: c.accent.withOpacity(0.14), child: Icon(Icons.person_outline, color: c.accentText)),
                                title: Text(data['name'] ?? 'Без имени', style: TextStyle(fontWeight: FontWeight.bold, color: c.textPrimary)),
                                subtitle: Text('${data['role']} • ${data['phone']}', style: TextStyle(color: c.textSecondary)),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                      icon: Icon(Icons.security_outlined, color: c.warning),
                                      tooltip: 'Права доступа',
                                      onPressed: () => _showPermissionsDialog(data, docId),
                                    ),
                                    IconButton(
                                      icon: Icon(Icons.settings_outlined, color: c.textSecondary),
                                      tooltip: 'Настройки',
                                      onPressed: () => _showEditDialog(data, docId),
                                    ),
                                  ],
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

