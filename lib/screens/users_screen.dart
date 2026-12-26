import '../theme/app_theme.dart';
import '../widgets/responsive_layout.dart';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart'; 
import 'private_chat_screen.dart'; 
import 'import_clients_screen.dart';
import 'client_profile_screen.dart';
import '../utils/chat_helper.dart';
import '../utils/phone_helper.dart';
import 'package:intl/intl.dart'; // Нужно для форматирования даты

class UsersScreen extends StatefulWidget {
  final int tabType;
  final String title;

  const UsersScreen({
    super.key, 
    required this.tabType,
    required this.title,
  });

  @override
  State<UsersScreen> createState() => _UsersScreenState();
}

class _UsersScreenState extends State<UsersScreen> {
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  String _myRole = 'Сотрудник';
  List<dynamic> _myPermissions = [];
  late final Stream<QuerySnapshot> _clientsStream;

  bool get _canManageClients =>
      _myRole == 'Владелец' || _myPermissions.contains('manage_clients');

  @override
  void initState() {
    super.initState();
    _clientsStream =
        FirebaseFirestore.instance.collection('clients').snapshots();
    _loadStaffRole();
  }

  Future<void> _loadStaffRole() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final phone = (prefs.getString('employee_phone') ?? '').trim();
      if (phone.isEmpty) return;
      final doc = await FirebaseFirestore.instance
          .collection('employees')
          .doc(phone)
          .get();
      if (doc.exists && mounted) {
        setState(() {
          _myRole = (doc.data()?['role'] ?? 'Сотрудник').toString();
          _myPermissions = (doc.data()?['permissions'] as List<dynamic>?) ?? [];
        });
      }
    } catch (_) {}
  }

  Future<void> _showEditClientNameDialog(
      String docId, String currentName) async {
    if (!_canManageClients) return;
    final c = context.appColors;
    final ctrl = TextEditingController(
      text: currentName == 'Без имени' ? '' : currentName,
    );
    String? errorText;
    bool isSaving = false;

    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (dialogCtx, setDlgState) => AlertDialog(
          title: Text(
            'Изменить имя клиента',
            style: AppTheme.displayStyle(fontSize: 17.5, color: c.textPrimary),
          ),
          content: TextField(
            controller: ctrl,
            autofocus: true,
            maxLength: 50,
            textCapitalization: TextCapitalization.words,
            style: TextStyle(color: c.textPrimary),
            decoration: InputDecoration(
              labelText: 'ФИО или никнейм',
              prefixIcon: const Icon(Icons.person_outline_rounded),
              errorText: errorText,
            ),
            onChanged: (_) {
              if (errorText != null) setDlgState(() => errorText = null);
            },
          ),
          actions: [
            TextButton(
              onPressed: isSaving ? null : () => Navigator.pop(ctx),
              child: Text('Отмена', style: TextStyle(color: c.textSecondary)),
            ),
            ElevatedButton(
              onPressed: isSaving
                  ? null
                  : () async {
                      final trimmed =
                          ctrl.text.trim().replaceAll(RegExp(r'\s+'), ' ');
                      if (trimmed.length < 2) {
                        setDlgState(
                            () => errorText = 'Введите имя (от 2 символов)');
                        return;
                      }
                      if (trimmed.length > 50) {
                        setDlgState(() => errorText = 'Максимум 50 символов');
                        return;
                      }
                      setDlgState(() => isSaving = true);
                      try {
                        await FirebaseFirestore.instance
                            .collection('clients')
                            .doc(docId)
                            .set(
                          {
                            'name': trimmed,
                            'updated_at': FieldValue.serverTimestamp(),
                          },
                          SetOptions(merge: true),
                        );
                        if (mounted) {
                          Navigator.pop(ctx);
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: const Text('Имя клиента обновлено'),
                              backgroundColor: c.success,
                            ),
                          );
                        }
                      } catch (e) {
                        setDlgState(() {
                          isSaving = false;
                          errorText = 'Ошибка: $e';
                        });
                      }
                    },
              child: isSaving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Text('Сохранить'),
            ),
          ],
        ),
      ),
    );
    Future.delayed(const Duration(milliseconds: 300), ctrl.dispose);
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _makePhoneCall(String phoneNumber) async {
    final Uri launchUri = Uri(
      scheme: 'tel',
      path: phoneNumber,
    );
    try {
      if (await canLaunchUrl(launchUri)) {
        await launchUrl(launchUri);
      } else {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Не удалось открыть звонилку на этом устройстве')),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка вызова: $e')),
        );
      }
    }
  }

  void _approveUser(String docId) {
    FirebaseFirestore.instance.collection('clients').doc(docId).update({
      'is_approved': true,
      'rejection_reason': null,
    });
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Клиент одобрен'), backgroundColor: Colors.green));
  }

  void _rejectUser(BuildContext context, String docId) {
    String selectedReason = 'Неверный номер';
    final reasons = ['Неверный номер', 'Неверный код', 'Спам'];
    final isDark = Theme.of(context).brightness == Brightness.dark;

    showDialog(
      context: context,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setState) {
            return AlertDialog(
              title: Text('Причина отклонения', style: TextStyle(fontWeight: FontWeight.bold, color: context.appColors.textPrimary)),
              content: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  value: selectedReason,
                  dropdownColor: context.appColors.surface,
                  isExpanded: true,
                  style: TextStyle(color: context.appColors.textPrimary, fontSize: 16),
                  items: reasons.map((r) => DropdownMenuItem(value: r, child: Text(r))).toList(),
                  onChanged: (val) {
                    if (val != null) setState(() => selectedReason = val);
                  },
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context), 
                  child: Text('Отмена', style: TextStyle(color: context.appColors.textSecondary))
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(backgroundColor: Colors.red[700]),
                  onPressed: () {
                    FirebaseFirestore.instance.collection('clients').doc(docId).update({
                      'is_approved': false,
                      'rejection_reason': selectedReason,
                    });
                    Navigator.pop(context);
                  },
                  child: const Text('Отклонить', style: TextStyle(color: Colors.white)),
                ),
              ],
            );
          }
        );
      }
    );
  }

  Future<void> _deepDeleteClient(String docId, String name) async {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Удаление клиента', style: TextStyle(color: Colors.red, fontWeight: FontWeight.bold)),
        content: Text(
          'Вы уверены, что хотите безвозвратно удалить клиента "$name"?\n\nВся его история бонусов, комментариев и профиль будут удалены навсегда.',
          style: TextStyle(color: context.appColors.textSecondary),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text('Отмена', style: TextStyle(color: context.appColors.textSecondary))),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red[700]),
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.delete_forever, color: Colors.white, size: 18),
            label: const Text('Удалить навсегда', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    try {
      final clientRef = FirebaseFirestore.instance.collection('clients').doc(docId);
      final batch = FirebaseFirestore.instance.batch();

      final bonusHistory = await clientRef.collection('bonus_history').get();
      for (var doc in bonusHistory.docs) {
        batch.delete(doc.reference);
      }

      final comments = await clientRef.collection('comments').get();
      for (var doc in comments.docs) {
        batch.delete(doc.reference);
      }

      batch.delete(clientRef);
      await batch.commit();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Клиент и вся его история успешно удалены'), backgroundColor: Colors.green));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Ошибка удаления: $e'), backgroundColor: Colors.red));
      }
    }
  }

  Future<void> _openPrivateChat(BuildContext context, String targetPhone, String targetName) async {
    if (!_canManageClients) return;
    final roomId = await getOrCreateClientChatRoom(targetPhone);
    if (context.mounted) {
      Navigator.push(context, MaterialPageRoute(
        builder: (_) => PrivateChatScreen(roomId: roomId, targetName: targetName)
      ));
    }
  }

  void _showAddOfflineClientDialog() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final nameController = TextEditingController();
    final phoneController = TextEditingController(text: '+993');
    bool isSaving = false;
    bool isChecking = false;
    String warningMessage = '';

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            
            void checkPhone(String currentPhone) async {
              final normalized = normalizeTmPhone(currentPhone);
              if (normalized == null) {
                setModalState(() => warningMessage = '');
                return;
              }
              setModalState(() { isChecking = true; warningMessage = ''; });

              final directDoc = await FirebaseFirestore.instance
                  .collection('clients')
                  .doc(normalized)
                  .get();
              final existingCheck = directDoc.exists
                  ? null
                  : await FirebaseFirestore.instance
                      .collection('clients')
                      .where('phone', isEqualTo: normalized)
                      .limit(1)
                      .get();

              setModalState(() {
                isChecking = false;
                if (directDoc.exists) {
                  final clientName = directDoc.data()?['name'] ?? 'Неизвестно';
                  warningMessage = 'Этот номер уже принадлежит клиенту: $clientName';
                } else if (existingCheck != null && existingCheck.docs.isNotEmpty) {
                  final clientName = existingCheck.docs.first.data()['name'] ?? 'Неизвестно';
                  warningMessage = 'Этот номер уже принадлежит клиенту: $clientName';
                }
              });
            }

            return AlertDialog(
              title: Text('Новый клиент (Оффлайн)', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: context.appColors.textPrimary)),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: phoneController,
                    style: TextStyle(color: context.appColors.textPrimary),
                    decoration: InputDecoration(
                      labelText: 'Номер телефона',
                      prefixIcon: Icon(Icons.phone, color: context.appColors.textSecondary),
                      suffixIcon: isChecking ? const Padding(padding: EdgeInsets.all(12), child: CircularProgressIndicator(strokeWidth: 2)) : null,
                      focusedBorder: OutlineInputBorder(borderSide: BorderSide(color: isDark ? context.appColors.accentText : context.appColors.accentText)),
                    ),
                    keyboardType: TextInputType.phone,
                    onChanged: checkPhone, 
                  ),
                  
                  if (warningMessage.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8.0),
                      child: Text(warningMessage, style: const TextStyle(color: Colors.red, fontSize: 12, fontWeight: FontWeight.bold)),
                    ),

                  const SizedBox(height: 16),
                  
                  TextField(
                    controller: nameController,
                    style: TextStyle(color: context.appColors.textPrimary),
                    decoration: InputDecoration(
                      labelText: 'Имя клиента',
                      prefixIcon: Icon(Icons.person, color: context.appColors.textSecondary),
                      focusedBorder: OutlineInputBorder(borderSide: BorderSide(color: isDark ? context.appColors.accentText : context.appColors.accentText)),
                    ),
                    textCapitalization: TextCapitalization.words,
                  ),
                ],
              ),
              actions: [
                if (!isSaving)
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: Text('Отмена', style: TextStyle(color: context.appColors.textSecondary)),
                  ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: context.appColors.accent,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: (isSaving || isChecking || warningMessage.isNotEmpty) ? null : () async {
                    final name = nameController.text.trim();
                    final normalizedPhone = normalizeTmPhone(phoneController.text.trim());

                    if (name.isEmpty || normalizedPhone == null) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Укажите имя и корректный номер (+993 + коды 60–65, 70–72)')),
                      );
                      return;
                    }

                    setModalState(() => isSaving = true);

                    try {
                      await FirebaseFirestore.instance
                          .collection('clients')
                          .doc(normalizedPhone)
                          .set({
                        'name': name,
                        'phone': normalizedPhone,
                        'is_offline': true, 
                        'is_approved': false,
                        'created_at': FieldValue.serverTimestamp(),
                      }, SetOptions(merge: true));

                      Navigator.pop(context);
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Оффлайн клиент успешно добавлен!'), backgroundColor: Colors.green));
                    } catch (e) {
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Ошибка: $e'), backgroundColor: Colors.red));
                      setModalState(() => isSaving = false);
                    }
                  },
                  child: isSaving 
                      ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                      : const Text('Сохранить', style: TextStyle(color: Colors.white)),
                ),
              ],
            );
          },
        );
      }
    );
  }

  // Вспомогательная функция для красивого формата даты
  String _formatDate(Timestamp? timestamp) {
    if (timestamp == null) return 'Неизвестно';
    return DateFormat('dd.MM.yyyy HH:mm').format(timestamp.toDate());
  }

  Widget _buildUsersList(bool isDark) {
    return StreamBuilder<QuerySnapshot>(
      stream: _clientsStream,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
          return Center(child: Text('Пусто', style: TextStyle(color: context.appColors.textSecondary, fontSize: 16)));
        }

        var docs = snapshot.data!.docs.where((doc) {
          final data = doc.data() as Map<String, dynamic>;
          final reason = data['rejection_reason'];
          final isApproved = data['is_approved'] == true;
          final isOffline = data['is_offline'] == true;

          // ФИЛЬТРАЦИЯ ПО ВКЛАДКАМ (0 - Ждут, 1 - Оффлайн, 2 - С приложением, 3 - Отклоненные)
          bool matchesTab = false;
          if (widget.tabType == 0) matchesTab = !isApproved && reason == null && !isOffline; 
          if (widget.tabType == 1) matchesTab = isOffline; 
          if (widget.tabType == 2) matchesTab = isApproved && !isOffline; 
          if (widget.tabType == 3) matchesTab = !isApproved && reason != null; 

          if (!matchesTab) return false;

          // УМНЫЙ ПОИСК
          if (_searchQuery.isNotEmpty) {
            final query = _searchQuery.toLowerCase();
            final phone = (data['phone'] ?? '').toLowerCase();
            final name = (data['name'] ?? '').toLowerCase();
            
            if (!phone.contains(query) && !name.contains(query)) {
              return false; 
            }
          }

          return true;
        }).toList();

        docs.sort((a, b) {
          final aTime = (a.data() as Map<String, dynamic>)['created_at'] as Timestamp?;
          final bTime = (b.data() as Map<String, dynamic>)['created_at'] as Timestamp?;
          if (aTime == null || bTime == null) return 0;
          return bTime.compareTo(aTime);
        });

        if (docs.isEmpty) {
          return Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.search_off_rounded, size: 64, color: context.appColors.textSecondary.withOpacity(0.55)),
                const SizedBox(height: 16),
                Text(_searchQuery.isNotEmpty ? 'Ничего не найдено' : 'В этой категории пока пусто', style: TextStyle(color: context.appColors.textSecondary, fontSize: 16)),
              ],
            ),
          );
        }

        return SafeArea(
          top: false,
          child: ListView.builder(
          padding: EdgeInsets.only(bottom: MediaQuery.of(context).padding.bottom + 96, top: 12, left: 12, right: 12),
          itemCount: docs.length,
          itemBuilder: (context, index) {
            final doc = docs[index];
            final data = doc.data() as Map<String, dynamic>;
            
            final isPending = widget.tabType == 0;
            final isRejected = widget.tabType == 3;
            final isActive = widget.tabType == 2;
            final isOfflineTab = widget.tabType == 1;
            
            final phone = (data['phone'] ?? '').toString().trim();
            final rawName = (data['name'] ?? '').toString().trim();
            final name = rawName.isNotEmpty ? rawName : 'Без имени';
            final lastSeen = data['last_seen'] as Timestamp?;
            final fcmToken = data['fcm_token'] as String?;
            
            // Проверка: удалил ли человек приложение (нет токена, но он в табе "С приложением")
            final bool hasDeletedApp = isActive && (fcmToken == null || fcmToken.isEmpty);

            List<Widget> trailingActions = [];

            if (phone.isNotEmpty) {
              trailingActions.add(
                IconButton(
                  icon: Icon(Icons.phone_in_talk, color: context.appColors.success),
                  onPressed: () => _makePhoneCall(phone),
                  tooltip: 'Позвонить',
                )
              );
            }

            if (isPending) {
              trailingActions.add(
                IconButton(
                  icon: Icon(Icons.check_circle, color: context.appColors.success),
                  onPressed: () => _approveUser(doc.id),
                  tooltip: 'Одобрить',
                )
              );
              trailingActions.add(
                IconButton(
                  icon: Icon(Icons.cancel, color: context.appColors.danger),
                  onPressed: () => _rejectUser(context, doc.id),
                  tooltip: 'Отклонить',
                )
              );
            } else if (isActive && phone.isNotEmpty && _canManageClients) {
              trailingActions.add(
                IconButton(
                  icon: Icon(Icons.chat, color: context.appColors.accentText),
                  onPressed: () => _openPrivateChat(context, phone, name),
                  tooltip: 'Написать сообщение',
                )
              );
            }

            trailingActions.add(
              IconButton(
                icon: Icon(Icons.delete_forever, color: context.appColors.danger),
                onPressed: () => _deepDeleteClient(doc.id, name),
                tooltip: 'Удалить клиента и историю',
              )
            );

            return Card(
              elevation: 1,
              color: context.appColors.surface,
              margin: const EdgeInsets.only(bottom: 12),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(color: hasDeletedApp ? Colors.red.withOpacity(0.5) : (context.appColors.border))
              ),
              child: InkWell(
                onTap: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => ClientProfileScreen(
                        clientId: doc.id,
                        clientData: data,
                      ),
                    ),
                  );
                },
                borderRadius: BorderRadius.circular(12),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8.0),
                  child: ListTile(
                    leading: CircleAvatar(
                      backgroundColor: isActive 
                          ? (isDark ? Colors.green[900]?.withOpacity(0.4) : Colors.green[100]) 
                          : (isRejected ? (isDark ? Colors.red[900]?.withOpacity(0.4) : Colors.red[100]) 
                          : (isOfflineTab ? (context.appColors.border) 
                          : (isDark ? context.appColors.warning.withOpacity(0.4) : context.appColors.warning.withOpacity(0.12)))),
                      child: Icon(
                        isActive ? Icons.verified_user : (isRejected ? Icons.person_off : (isOfflineTab ? Icons.person_outline : Icons.person_add)),
                        color: isActive ? Colors.green : (isRejected ? Colors.red : (isOfflineTab ? context.appColors.textSecondary : context.appColors.warning)),
                      ),
                    ),
                    title: Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          name,
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 16,
                            color: context.appColors.textPrimary,
                          ),
                        ),
                        if (_canManageClients)
                          InkWell(
                            borderRadius: BorderRadius.circular(14),
                            onTap: () =>
                                _showEditClientNameDialog(doc.id, name),
                            child: Padding(
                              padding: const EdgeInsets.all(2.0),
                              child: Icon(
                                Icons.edit_outlined,
                                size: 16,
                                color: context.appColors.accentText,
                              ),
                            ),
                          ),
                        if (hasDeletedApp)
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: context.appColors.danger.withOpacity(0.12),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color:
                                    context.appColors.danger.withOpacity(0.35),
                              ),
                            ),
                            child: Text(
                              'Удалил App',
                              maxLines: 1,
                              softWrap: false,
                              style: TextStyle(
                                color: context.appColors.danger,
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                      ],
                    ),
                    subtitle: Padding(
                      padding: const EdgeInsets.only(top: 8.0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(Icons.phone, size: 16, color: context.appColors.textSecondary),
                              const SizedBox(width: 6),
                              Text(phone, style: TextStyle(color: context.appColors.textSecondary, fontSize: 14)),
                            ],
                          ),
                          
                          // НОВОЕ: ОТОБРАЖЕНИЕ LAST_SEEN (ДАТА ПОСЛЕДНЕГО ВХОДА)
                          if (isActive && lastSeen != null) ...[
                            const SizedBox(height: 6),
                            Row(
                              children: [
                                Icon(Icons.access_time, size: 16, color: context.appColors.textSecondary),
                                const SizedBox(width: 6),
                                Text('Был(а): ${_formatDate(lastSeen)}', style: TextStyle(color: context.appColors.textSecondary, fontSize: 12)),
                              ],
                            ),
                          ],

                          const SizedBox(height: 6),
                          if (isPending)
                            Row(
                              children: [
                                Icon(Icons.sms, size: 16, color: isDark ? context.appColors.warning.withOpacity(0.45) : context.appColors.warning),
                                const SizedBox(width: 6),
                                Text('Код из SMS: ${data['sms_code'] ?? '-'}', style: TextStyle(color: isDark ? context.appColors.warning.withOpacity(0.45) : context.appColors.warning, fontWeight: FontWeight.bold)),
                              ],
                            ),
                          if (isRejected)
                            Row(
                              children: [
                                Icon(Icons.error_outline, size: 16, color: context.appColors.danger),
                                const SizedBox(width: 6),
                                Expanded(child: Text('Причина: ${data['rejection_reason'] ?? '-'}', style: TextStyle(color: context.appColors.danger))),
                              ],
                            ),
                          if (isOfflineTab)
                            Row(
                              children: [
                                Icon(Icons.app_blocking, size: 16, color: context.appColors.textSecondary),
                                const SizedBox(width: 6),
                                Text('Добавлен вручную', style: TextStyle(color: context.appColors.textSecondary)),
                              ],
                            ),
                        ],
                      ),
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min, 
                      children: [
                        ...trailingActions,
                      ]
                    ),
                  ),
                ),
              ),
            );
          },
        ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final c = context.appColors;
    return Scaffold(
      backgroundColor: c.background,
      appBar: AppBar(
        title: Text(widget.title),
        actions: [
          if (widget.tabType == 1)
            IconButton(
              icon: const Icon(Icons.upload_file_outlined),
              tooltip: 'Массовый импорт базы',
              onPressed: () {
                Navigator.push(context, MaterialPageRoute(builder: (_) => const ImportClientsScreen()));
              },
            ),
        ],
      ),
      floatingActionButton: widget.tabType == 1
          ? FloatingActionButton.extended(
              onPressed: _showAddOfflineClientDialog,
              backgroundColor: c.accent,
              foregroundColor: Colors.white,
              icon: const Icon(Icons.person_add_outlined),
              label: const Text('Добавить', style: TextStyle(fontWeight: FontWeight.bold)),
            )
          : null,
      body: ResponsiveBody(
        preset: ResponsivePreset.list,
        child: Column(
        children: [
          // ПОЛОСА УМНОГО ПОИСКА
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: context.appColors.surface,
              boxShadow: [BoxShadow(color: Colors.black.withOpacity(isDark ? 0.3 : 0.05), blurRadius: 5, offset: const Offset(0, 2))],
            ),
            child: TextField(
              controller: _searchController,
              style: TextStyle(color: context.appColors.textPrimary),
              onChanged: (val) {
                setState(() {
                  _searchQuery = val.trim();
                });
              },
              decoration: InputDecoration(
                hintText: 'Поиск по имени или телефону...',
                prefixIcon: Icon(Icons.search, color: context.appColors.textSecondary),
                suffixIcon: _searchQuery.isNotEmpty 
                    ? IconButton(
                        icon: const Icon(Icons.clear, color: Colors.red),
                        onPressed: () {
                          _searchController.clear();
                          setState(() => _searchQuery = '');
                        },
                      )
                    : null,
                filled: true,
                contentPadding: const EdgeInsets.symmetric(vertical: 0),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
              ),
            ),
          ),
          
          // СПИСОК КЛИЕНТОВ
          Expanded(child: _buildUsersList(isDark)),
        ],
      ),
      ), 
    );
  }
}

