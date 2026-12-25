import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:intl/intl.dart'; 
import 'private_chat_screen.dart';
import 'order_details_screen.dart';
import '../theme/app_theme.dart';
import '../utils/chat_helper.dart';
import '../widgets/responsive_layout.dart';
import '../utils/debt_helper.dart';
import '../utils/loyalty_helper.dart';

class ClientProfileScreen extends StatefulWidget {
  final String clientId;
  final Map<String, dynamic> clientData;

  const ClientProfileScreen({super.key, required this.clientId, required this.clientData});

  @override
  State<ClientProfileScreen> createState() => _ClientProfileScreenState();
}

class _ClientProfileScreenState extends State<ClientProfileScreen> {
  double _averageRating = 0.0;
  int _commentsCount = 0;

  String _myPhone = '';
  String _myName = 'Сотрудник';
  String _myRole = 'Сотрудник';
  List<dynamic> _myPermissions = [];
  int _punchCycle = 5;

  bool get _canManageDebts => canManageOrdersAndDebts(_myRole, _myPermissions);

  bool get _canManageClients =>
      _myRole == 'Владелец' || _myPermissions.contains('manage_clients');

  @override
  void initState() {
    super.initState();
    _loadStaffRole();
    _loadPunchCycle();
  }

  Future<void> _loadPunchCycle() async {
    try {
      final doc = await FirebaseFirestore.instance
          .collection('settings')
          .doc('loyalty')
          .get();
      if (doc.exists && doc.data() != null) {
        final raw = ((doc.data()!['punch_cycle'] ?? 5) as num).toInt();
        if (raw >= 2 && mounted) {
          setState(() => _punchCycle = raw);
        }
      }
    } catch (_) {}
  }

  Future<void> _loadStaffRole() async {
    final prefs = await SharedPreferences.getInstance();
    final phone = (prefs.getString('employee_phone') ?? '').trim();
    String name = 'Сотрудник';
    String role = 'Сотрудник';
    List<dynamic> perms = [];

    if (phone.isNotEmpty) {
      try {
        final doc = await FirebaseFirestore.instance
            .collection('employees')
            .doc(phone)
            .get();
        if (doc.exists) {
          name = (doc.data()?['name'] ?? 'Сотрудник').toString();
          role = (doc.data()?['role'] ?? 'Сотрудник').toString();
          perms = (doc.data()?['permissions'] as List<dynamic>?) ?? [];
        }
      } catch (_) {}
    }

    if (mounted) {
      setState(() {
        _myPhone = phone;
        _myName = name;
        _myRole = role;
        _myPermissions = perms;
      });
    }
  }

  Future<void> _showEditClientNameDialog(String currentName) async {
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
                        setDlgState(
                            () => errorText = 'Максимум 50 символов');
                        return;
                      }
                      setDlgState(() => isSaving = true);
                      try {
                        await FirebaseFirestore.instance
                            .collection('clients')
                            .doc(widget.clientId)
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

  void _showEditClientAddressDialog(String currentAddress) {
    final ctrl = TextEditingController(text: currentAddress);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          currentAddress.isEmpty ? 'Добавить адрес' : 'Изменить адрес',
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
        content: TextField(
          controller: ctrl,
          maxLines: 3,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Адрес клиента',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('Отмена', style: TextStyle(color: context.appColors.textSecondary)),
          ),
          ElevatedButton(
            onPressed: () async {
              Navigator.pop(ctx);
              await FirebaseFirestore.instance
                  .collection('clients')
                  .doc(widget.clientId)
                  .set({'address': ctrl.text.trim()}, SetOptions(merge: true));
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('Адрес сохранён'),
                    backgroundColor: Colors.green,
                  ),
                );
              }
            },
            child: const Text('Сохранить'),
          ),
        ],
      ),
    );
  }

  Future<void> _makePhoneCall(String phoneNumber) async {
    final Uri launchUri = Uri(scheme: 'tel', path: phoneNumber);
    if (await canLaunchUrl(launchUri)) {
      await launchUrl(launchUri);
    } else {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Не удалось открыть звонилку')));
    }
  }

  Future<void> _openPrivateChat(String targetPhone, String targetName) async {
    if (!_canManageClients) return;
    final roomId = await getOrCreateClientChatRoom(targetPhone);
    if (mounted) {
      Navigator.push(context, MaterialPageRoute(builder: (_) => PrivateChatScreen(roomId: roomId, targetName: targetName)));
    }
  }

  // --- ИСПРАВЛЕННАЯ ЛОГИКА PUNCH-КАРТЫ ( +1 и -1, только для Владельца/Админа/Менеджера) ---
  Future<void> _updateCartridgeRefills(int delta) async {
    if (!_canManageDebts) return;
    try {
      final clientRef = FirebaseFirestore.instance.collection('clients').doc(widget.clientId);

      await FirebaseFirestore.instance.runTransaction((transaction) async {
        final snapshot = await transaction.get(clientRef);
        final int currentRefills = getClientRefills(snapshot.data());

        int newRefills = currentRefills + delta;
        if (newRefills < 0) newRefills = 0; // Защита от минуса

        transaction.set(
          clientRef,
          {
            'refills_count': newRefills,
            'cartridge_refills': newRefills,
            'last_refill_at': FieldValue.serverTimestamp(),
          },
          SetOptions(merge: true),
        );
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка обновления: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  void _showAddCommentDialog() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final textController = TextEditingController();
    int selectedStars = 5; 

    showDialog(
      context: context,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            return AlertDialog(
              title: Text('Оценить клиента', style: TextStyle(fontWeight: FontWeight.bold, color: context.appColors.textPrimary)),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('Рейтинг:', style: TextStyle(color: context.appColors.textSecondary)),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: List.generate(5, (index) {
                      return IconButton(
                        icon: Icon(
                          index < selectedStars ? Icons.star : Icons.star_border,
                          color: index < selectedStars ? context.appColors.warning : context.appColors.textSecondary,
                          size: 36,
                        ),
                        onPressed: () => setModalState(() => selectedStars = index + 1),
                      );
                    }),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: textController,
                    maxLines: 3,
                    style: TextStyle(color: context.appColors.textPrimary),
                    decoration: InputDecoration(
                      hintText: 'Опишите поведение клиента...',
                    ),
                  ),
                ],
              ),
              actions: [
                TextButton(onPressed: () => Navigator.pop(context), child: Text('Отмена', style: TextStyle(color: context.appColors.textSecondary))),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(backgroundColor: context.appColors.accent),
                  onPressed: () async {
                    if (textController.text.trim().isEmpty) return;
                    
                    final prefs = await SharedPreferences.getInstance();
                    final author = (prefs.getString('employee_phone') ?? '').trim();

                    await FirebaseFirestore.instance
                        .collection('clients')
                        .doc(widget.clientId)
                        .collection('comments')
                        .add({
                          'text': textController.text.trim(),
                          'stars': selectedStars,
                          'author': author,
                          'created_at': FieldValue.serverTimestamp(),
                        });
                    
                    if (context.mounted) Navigator.pop(context);
                  },
                  child: const Text('Сохранить', style: TextStyle(color: Colors.white)),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Color _getRatingColor(double rating) {
    if (_commentsCount == 0) return AppColors.dark.accent;
    if (rating >= 4.0) return AppColors.light.success;
    if (rating >= 2.5) return AppColors.light.warning;
    return AppColors.light.danger;
  }

  // Функция для красивого вывода даты
  String _formatLastActive(Timestamp? timestamp) {
    if (timestamp == null) return 'Никогда';
    final date = timestamp.toDate();
    final now = DateTime.now();
    final diff = now.difference(date);

    if (diff.inDays == 0) return 'Сегодня в ${DateFormat('HH:mm').format(date)}';
    if (diff.inDays == 1) return 'Вчера в ${DateFormat('HH:mm').format(date)}';
    return DateFormat('dd.MM.yy').format(date);
  }

  @override
  Widget build(BuildContext context) {
    final fallbackName = (widget.clientData['name'] ?? 'Без имени').toString().trim();
    final phone = (widget.clientData['phone'] ?? '').toString().trim();
    final isOffline = widget.clientData['is_offline'] == true;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final c = context.appColors;

    return Scaffold(
      backgroundColor: c.background,
      body: ResponsiveBody(
        preset: ResponsivePreset.details,
        child: StreamBuilder<DocumentSnapshot>(
        stream: FirebaseFirestore.instance.collection('clients').doc(widget.clientId).snapshots(),
        builder: (context, clientSnap) {
          String name = fallbackName.isNotEmpty ? fallbackName : 'Без имени';
          int currentRefills = 0;
          int currentBonuses = 0;
          bool isDeleted = false;
          Timestamp? lastActive;
          String clientAddress = (widget.clientData['address'] ?? '').toString().trim();

          if (clientSnap.hasData && clientSnap.data!.exists) {
            final clientMap = clientSnap.data!.data() as Map<String, dynamic>?;
            if (clientMap != null) {
              final liveName = (clientMap['name'] ?? '').toString().trim();
              if (liveName.isNotEmpty) name = liveName;
              currentRefills = getClientRefills(clientMap);
              currentBonuses = ((clientMap['bonus_points'] ?? clientMap['points'] ?? 0) as num).toInt();
              lastActive = (clientMap['last_seen'] ?? clientMap['last_active']) as Timestamp?;
              isDeleted = clientMap['app_deleted'] == true;
              clientAddress = (clientMap['address'] ?? '').toString().trim();
            }
          }

          return StreamBuilder<QuerySnapshot>(
            stream: FirebaseFirestore.instance.collection('clients').doc(widget.clientId).collection('comments').snapshots(),
            builder: (context, snapshot) {
              
              if (snapshot.hasData && snapshot.data!.docs.isNotEmpty) {
                _commentsCount = snapshot.data!.docs.length;
                int totalStars = 0;
                for (var doc in snapshot.data!.docs) {
                  totalStars += (doc.data() as Map<String, dynamic>)['stars'] as int? ?? 5;
                }
                _averageRating = totalStars / _commentsCount;
              } else {
                _commentsCount = 0;
                _averageRating = 0.0;
              }

              final headerColor = _getRatingColor(_averageRating);

              return CustomScrollView(
                slivers: [
                  SliverAppBar(
                    expandedHeight: 248.0,
                    floating: false,
                    pinned: true,
                    backgroundColor: context.appColors.surface,
                    foregroundColor: context.appColors.textPrimary,
                    iconTheme: IconThemeData(color: context.appColors.textPrimary),
                    surfaceTintColor: Colors.transparent,
                    title: Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.displayStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: context.appColors.textPrimary,
                      ),
                    ),
                    actions: [
                      if (_canManageClients)
                        IconButton(
                          tooltip: 'Изменить имя клиента',
                          icon: Icon(
                            Icons.edit_outlined,
                            color: context.appColors.accentText,
                          ),
                          onPressed: () => _showEditClientNameDialog(name),
                        ),
                    ],
                    flexibleSpace: LayoutBuilder(
                      builder: (context, constraints) {
                        final settings = context.dependOnInheritedWidgetOfExactType<
                            FlexibleSpaceBarSettings>();
                        final double minExtent =
                            settings?.minExtent ?? kToolbarHeight;
                        final double maxExtent =
                            settings?.maxExtent ?? 248.0;
                        final double currentExtent =
                            settings?.currentExtent ?? constraints.maxHeight;
                        final double delta = maxExtent - minExtent;
                        final double rawT = delta > 0
                            ? ((currentExtent - minExtent) / delta)
                                .clamp(0.0, 1.0)
                            : 1.0;
                        final double contentOpacity =
                            ((rawT - 0.28) / 0.72).clamp(0.0, 1.0);

                        return FlexibleSpaceBar(
                          collapseMode: CollapseMode.pin,
                          background: Container(
                            decoration: BoxDecoration(
                              color: context.appColors.surface,
                              border: Border(
                                bottom: BorderSide(
                                    color: context.appColors.border, width: 1),
                              ),
                            ),
                            child: Opacity(
                              opacity: contentOpacity,
                              child: SafeArea(
                                child: Padding(
                                  padding: const EdgeInsets.only(
                                      top: 44.0,
                                      left: 16,
                                      right: 16,
                                      bottom: 10),
                                  child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                CircleAvatar(
                                  radius: 34,
                                  backgroundColor: headerColor.withOpacity(0.16),
                                  child: Text(
                                    name.isNotEmpty ? name[0].toUpperCase() : '?',
                                    style: AppTheme.displayStyle(
                                      fontSize: 28,
                                      color: _commentsCount > 0 ? headerColor : context.appColors.accentText,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTheme.displayStyle(
                                    fontSize: 21,
                                    color: context.appColors.textPrimary,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                Text(
                                  phone,
                                  style: TextStyle(
                                    fontSize: 14.5,
                                    color: context.appColors.textSecondary,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                if (isOffline)
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                                    decoration: BoxDecoration(
                                      color: context.appColors.surfaceSubtle,
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(color: context.appColors.border),
                                    ),
                                    child: Text(
                                      'ОФФЛАЙН КЛИЕНТ',
                                      style: TextStyle(
                                        color: context.appColors.textSecondary,
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  )
                                else if (isDeleted)
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                                    decoration: BoxDecoration(
                                      color: context.appColors.danger.withOpacity(0.14),
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(color: context.appColors.danger.withOpacity(0.4)),
                                    ),
                                    child: Text(
                                      'УДАЛИЛ ПРИЛОЖЕНИЕ',
                                      style: TextStyle(
                                        color: context.appColors.danger,
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  )
                                else
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Container(
                                        width: 8,
                                        height: 8,
                                        decoration: BoxDecoration(
                                          color: context.appColors.success,
                                          shape: BoxShape.circle,
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        'В сети: ${_formatLastActive(lastActive)}',
                                        style: TextStyle(
                                          color: context.appColors.textSecondary,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ],
                                  ),
                                const SizedBox(height: 10),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: context.appColors.surfaceSubtle,
                                    borderRadius: BorderRadius.circular(20),
                                    border: Border.all(color: context.appColors.border),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(Icons.star_rounded, color: context.appColors.warning, size: 17),
                                      const SizedBox(width: 4),
                                      Text(
                                        _commentsCount > 0 ? '${_averageRating.toStringAsFixed(1)} ($_commentsCount отз.)' : 'Нет оценок',
                                        style: TextStyle(
                                          color: context.appColors.textPrimary,
                                          fontWeight: FontWeight.w700,
                                          fontSize: 12.5,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                      },
                    ),
                  ),
                  
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.all(16.0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // Адрес клиента
                          Container(
                            margin: const EdgeInsets.only(bottom: 12),
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                            decoration: BoxDecoration(
                              color: context.appColors.surfaceSubtle,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.location_on,
                                  size: 20,
                                  color: clientAddress.isNotEmpty ? Colors.redAccent : context.appColors.textSecondary,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    clientAddress.isNotEmpty ? clientAddress : 'Адрес не указан',
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: clientAddress.isNotEmpty ? FontWeight.w600 : FontWeight.normal,
                                      color: clientAddress.isNotEmpty
                                          ? (context.appColors.textPrimary)
                                          : context.appColors.textSecondary,
                                    ),
                                  ),
                                ),
                                if (clientAddress.isNotEmpty)
                                  IconButton(
                                    icon: Icon(Icons.copy, size: 18, color: context.appColors.accentText),
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                                    onPressed: () {
                                      Clipboard.setData(ClipboardData(text: clientAddress));
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        const SnackBar(content: Text('Адрес скопирован!')),
                                      );
                                    },
                                  ),
                                IconButton(
                                  icon: Icon(Icons.edit_location_alt_outlined, size: 20, color: context.appColors.warning),
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                                  onPressed: () => _showEditClientAddressDialog(clientAddress),
                                ),
                              ],
                            ),
                          ),
                          // Кнопки связи
                          Row(
                            children: [
                              Expanded(
                                child: ElevatedButton.icon(
                                  style: ElevatedButton.styleFrom(backgroundColor: context.appColors.accent, foregroundColor: Colors.white, padding: const EdgeInsets.symmetric(vertical: 12)),
                                  onPressed: phone.isNotEmpty ? () => _makePhoneCall(phone) : null,
                                  icon: const Icon(Icons.phone, color: Colors.white),
                                  label: const Text('Позвонить', style: TextStyle(color: Colors.white)),
                                ),
                              ),
                              if (!isOffline && _canManageClients) ...[
                                const SizedBox(width: 12),
                                Expanded(
                                  child: ElevatedButton.icon(
                                    style: ElevatedButton.styleFrom(backgroundColor: context.appColors.accentText, padding: const EdgeInsets.symmetric(vertical: 12)),
                                    onPressed: phone.isNotEmpty ? () => _openPrivateChat(phone, name) : null,
                                    icon: const Icon(Icons.chat, color: Colors.white),
                                    label: const Text('Чат', style: TextStyle(color: Colors.white)),
                                  ),
                                ),
                              ]
                            ],
                          ),
                          
                          const SizedBox(height: 24),

                          // --- БЛОК УПРАВЛЕНИЯ PUNCH-КАРТОЙ ---
                          Builder(
                            builder: (_) {
                              final int progress = currentRefills % _punchCycle;
                              final int completedCards =
                                  currentRefills ~/ _punchCycle;
                              final bool isNextFree =
                                  progress == _punchCycle - 1;

                              return Card(
                                elevation: isNextFree ? 2 : 1,
                                color: context.appColors.surface,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  side: BorderSide(
                                    color: isNextFree
                                        ? Colors.green
                                        : (context.appColors.border),
                                    width: isNextFree ? 1.8 : 1,
                                  ),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.all(16.0),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.spaceBetween,
                                        children: [
                                          Expanded(
                                            child: Row(
                                              children: [
                                                Icon(
                                                  Icons.print,
                                                  color: isNextFree
                                                      ? Colors.green
                                                      : context.appColors.warning,
                                                ),
                                                const SizedBox(width: 12),
                                                Expanded(
                                                  child: Column(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .start,
                                                    children: [
                                                      Text(
                                                        'Карта заправок',
                                                        style: TextStyle(
                                                          fontWeight:
                                                              FontWeight.bold,
                                                          fontSize: 16,
                                                          color: context.appColors.textPrimary,
                                                        ),
                                                      ),
                                                      const SizedBox(height: 2),
                                                      Text(
                                                        'На круге: $progress/$_punchCycle • Всего: $currentRefills шт. • Закрыто карт: $completedCards',
                                                        style: TextStyle(
                                                          fontSize: 12,
                                                          color: isDark
                                                              ? context.appColors.textSecondary
                                                              : Colors
                                                                  .blueGrey[700],
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                          if (_canManageDebts) ...[
                                            const SizedBox(width: 8),
                                            Container(
                                              decoration: BoxDecoration(
                                                color: context.appColors.border,
                                                borderRadius:
                                                    BorderRadius.circular(20),
                                              ),
                                              child: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  IconButton(
                                                    tooltip: '-1 заправка',
                                                    icon: const Icon(
                                                      Icons.remove,
                                                      color: Colors.redAccent,
                                                    ),
                                                    onPressed: currentRefills > 0
                                                        ? () =>
                                                            _updateCartridgeRefills(
                                                                -1)
                                                        : null,
                                                  ),
                                                  Text(
                                                    '$currentRefills',
                                                    style: const TextStyle(
                                                      fontWeight:
                                                          FontWeight.bold,
                                                      fontSize: 16,
                                                    ),
                                                  ),
                                                  IconButton(
                                                    tooltip: '+1 заправка',
                                                    icon: const Icon(
                                                      Icons.add,
                                                      color: Colors.green,
                                                    ),
                                                    onPressed: () =>
                                                        _updateCartridgeRefills(
                                                            1),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                      if (isNextFree) ...[
                                        const SizedBox(height: 10),
                                        Container(
                                          width: double.infinity,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: 8,
                                          ),
                                          decoration: BoxDecoration(
                                            color: Colors.green[700],
                                            borderRadius:
                                                BorderRadius.circular(8),
                                          ),
                                          child: const Row(
                                            children: [
                                              Icon(Icons.card_giftcard,
                                                  color: Colors.white, size: 18),
                                              SizedBox(width: 8),
                                              Expanded(
                                                child: Text(
                                                  'Следующая заправка — БЕСПЛАТНО!',
                                                  style: TextStyle(
                                                    color: Colors.white,
                                                    fontWeight: FontWeight.bold,
                                                    fontSize: 13,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),

                          const SizedBox(height: 24),
                          
                          // --- БЛОК ОТЗЫВОВ МАСТЕРОВ ---
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text('СЛУЖЕБНЫЕ ЗАМЕТКИ', style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: context.appColors.textSecondary)),
                              TextButton.icon(
                                onPressed: _showAddCommentDialog, 
                                icon: const Icon(Icons.add_comment, size: 18), 
                                label: const Text('Оценить')
                              )
                            ],
                          ),
                          
                          if (!snapshot.hasData || snapshot.data!.docs.isEmpty)
                            Padding(
                              padding: EdgeInsets.all(16.0),
                              child: Text('Пока нет комментариев о клиенте.', style: TextStyle(color: context.appColors.textSecondary, fontStyle: FontStyle.italic)),
                            )
                          else
                            ListView.builder(
                              shrinkWrap: true,
                              physics: const NeverScrollableScrollPhysics(),
                              itemCount: snapshot.data!.docs.length,
                              itemBuilder: (context, index) {
                                final sortedDocs = snapshot.data!.docs.toList();
                                sortedDocs.sort((a, b) {
                                  final aTime = (a.data() as Map<String, dynamic>)['created_at'] as Timestamp?;
                                  final bTime = (b.data() as Map<String, dynamic>)['created_at'] as Timestamp?;
                                  if (aTime == null || bTime == null) return 0;
                                  return bTime.compareTo(aTime);
                                });

                                final commentData = sortedDocs[index].data() as Map<String, dynamic>;
                                final stars = commentData['stars'] as int? ?? 5;
                                final text = commentData['text'] ?? '';
                                final author = commentData['author'] ?? 'Админ';
                                
                                String dateStr = '';
                                if (commentData['created_at'] != null) {
                                   final dt = (commentData['created_at'] as Timestamp).toDate();
                                   dateStr = DateFormat('dd.MM.yy HH:mm').format(dt);
                                }

                                return Card(
                                  color: context.appColors.surface,
                                  margin: const EdgeInsets.only(bottom: 8),
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8), side: BorderSide(color: context.appColors.border)),
                                  child: ListTile(
                                    leading: Container(
                                      padding: const EdgeInsets.all(6),
                                      decoration: BoxDecoration(color: stars >= 4 ? Colors.green[100] : (stars >= 3 ? context.appColors.warning.withOpacity(0.12) : Colors.red[100]), shape: BoxShape.circle),
                                      child: Text(stars.toString(), style: TextStyle(fontWeight: FontWeight.bold, color: stars >= 4 ? Colors.green[800] : (stars >= 3 ? context.appColors.warning : Colors.red[800]))),
                                    ),
                                    title: Text(text, style: TextStyle(fontSize: 14, color: context.appColors.textPrimary)),
                                    subtitle: Text('$author • $dateStr', style: TextStyle(fontSize: 11, color: context.appColors.textSecondary)),
                                  ),
                                );
                              },
                            ),

                          const SizedBox(height: 24),

                          // --- БЛОК ФИНАНСОВ И ИСТОРИИ (С РАСЧЕТОМ LTV) ---
                          Text('ИСТОРИЯ ЗАКАЗОВ', style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: context.appColors.textSecondary)),
                          const SizedBox(height: 8),
                          StreamBuilder<QuerySnapshot>(
                            stream: FirebaseFirestore.instance.collection('orders').where('phone', isEqualTo: phone).snapshots(),
                            builder: (context, orderSnap) {
                              if (orderSnap.connectionState == ConnectionState.waiting) return const CircularProgressIndicator();
                              
                              final orders = orderSnap.hasData ? orderSnap.data!.docs.toList() : [];
                              
                              // Считаем LTV (общую сумму) и общий долг клиента
                              double totalSpent = 0;
                              double totalDebt = 0;
                              final List<QueryDocumentSnapshot> debtOrders = [];

                              for (var o in orders) {
                                final oData = o.data() as Map<String, dynamic>;
                                if (oData['status'] == 'completed') {
                                  totalSpent += parseOrderAmount(oData['price_num'] ?? oData['price']);
                                  final d = getOrderDebt(oData);
                                  if (d > 0) {
                                    totalDebt += d;
                                    debtOrders.add(o);
                                  }
                                }
                              }

                              orders.sort((a, b) {
                                  final aTime = (a.data() as Map<String, dynamic>)['created_at'] as Timestamp?;
                                  final bTime = (b.data() as Map<String, dynamic>)['created_at'] as Timestamp?;
                                  if (aTime == null || bTime == null) return 0;
                                  return bTime.compareTo(aTime);
                              });

                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  // Мини-статистика по клиенту
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Container(
                                          padding: const EdgeInsets.all(12),
                                          decoration: BoxDecoration(
                                            color: context.appColors.accent.withOpacity(isDark ? 0.14 : 0.08),
                                            borderRadius: BorderRadius.circular(AppTheme.radiusControl),
                                            border: Border.all(color: context.appColors.accent.withOpacity(0.3)),
                                          ),
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Text('Баланс бонусов', style: TextStyle(fontSize: 11.5, color: context.appColors.textSecondary)),
                                              const SizedBox(height: 2),
                                              Text(
                                                '$currentBonuses Б',
                                                style: AppTheme.displayStyle(fontSize: 18, fontWeight: FontWeight.w800, color: context.appColors.accentText),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Container(
                                          padding: const EdgeInsets.all(12),
                                          decoration: BoxDecoration(
                                            color: context.appColors.success.withOpacity(isDark ? 0.14 : 0.08),
                                            borderRadius: BorderRadius.circular(AppTheme.radiusControl),
                                            border: Border.all(color: context.appColors.success.withOpacity(0.3)),
                                          ),
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Text('Принес сервису', style: TextStyle(fontSize: 11.5, color: context.appColors.textSecondary)),
                                              const SizedBox(height: 2),
                                              Text(
                                                '${totalSpent.toStringAsFixed(0)} TMT',
                                                style: AppTheme.displayStyle(fontSize: 18, fontWeight: FontWeight.w800, color: context.appColors.success),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 12),

                                  if (totalDebt > 0) ...[
                                    Container(
                                      padding: const EdgeInsets.all(14),
                                      margin: const EdgeInsets.only(bottom: 12),
                                      decoration: BoxDecoration(
                                        color: context.appColors.danger.withOpacity(0.12),
                                        borderRadius: BorderRadius.circular(12),
                                        border: Border.all(color: Colors.red, width: 1.5),
                                      ),
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.stretch,
                                        children: [
                                          Row(
                                            children: [
                                              const Icon(Icons.money_off_csred, color: Colors.red),
                                              const SizedBox(width: 8),
                                              Expanded(
                                                child: Text(
                                                  'НЕЗАКРЫТЫЙ ДОЛГ: ${formatOrderAmount(totalDebt)} TMT',
                                                  style: TextStyle(
                                                    fontWeight: FontWeight.w900,
                                                    fontSize: 15,
                                                    color: context.appColors.danger,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                          if (_canManageDebts) ...[
                                            const SizedBox(height: 8),
                                            ...debtOrders.map((dDoc) {
                                              final dData = dDoc.data() as Map<String, dynamic>;
                                              final dVal = getOrderDebt(dData);
                                              final dTitle = (dData['problem'] ?? dData['device_type'] ?? 'Заказ').toString();
                                              return Padding(
                                                padding: const EdgeInsets.only(top: 6),
                                                child: Row(
                                                  children: [
                                                    Expanded(
                                                      child: Text(
                                                        '$dTitle — ${formatOrderAmount(dVal)} TMT',
                                                        maxLines: 1,
                                                        overflow: TextOverflow.ellipsis,
                                                        style: TextStyle(
                                                          fontSize: 13,
                                                          fontWeight: FontWeight.w600,
                                                          color: context.appColors.textPrimary,
                                                        ),
                                                      ),
                                                    ),
                                                    const SizedBox(width: 8),
                                                    ElevatedButton(
                                                      style: ElevatedButton.styleFrom(
                                                        backgroundColor: Colors.green[600],
                                                        foregroundColor: Colors.white,
                                                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                                        minimumSize: Size.zero,
                                                      ),
                                                      onPressed: () => showPayDebtDialog(
                                                        context: context,
                                                        orderId: dDoc.id,
                                                        orderData: dData,
                                                        staffPhone: _myPhone,
                                                        staffName: _myName,
                                                      ),
                                                      child: const Text('Оплатил долг', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                                                    ),
                                                  ],
                                                ),
                                              );
                                            }),
                                          ],
                                        ],
                                      ),
                                    ),
                                  ],

                                  if (orders.isEmpty) 
                                    Text('Нет истории заказов', style: TextStyle(color: context.appColors.textSecondary))
                                  else
                                    ListView.builder(
                                      shrinkWrap: true,
                                      physics: const NeverScrollableScrollPhysics(),
                                      itemCount: orders.length,
                                      itemBuilder: (context, i) {
                                        final oData = orders[i].data() as Map<String, dynamic>;
                                        final oStatus = oData['status'] ?? 'unknown';
                                        
                                        final c = context.appColors;
                                        Color sColor = c.textSecondary;
                                        if (oStatus == 'new') sColor = c.accentText;
                                        if (oStatus == 'in_progress') sColor = c.warning;
                                        if (oStatus == 'completed') sColor = c.success;

                                        return Card(
                                          color: c.surface,
                                          elevation: 0,
                                          margin: const EdgeInsets.only(bottom: 8),
                                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppTheme.radiusCard), side: BorderSide(color: c.border)),
                                          child: InkWell(
                                            onTap: () {
                                              Navigator.push(
                                                context,
                                                MaterialPageRoute(
                                                  builder: (_) => OrderDetailsScreen(
                                                    orderId: orders[i].id,
                                                    orderData: oData,
                                                    fromProfile: true,
                                                  ),
                                                ),
                                              );
                                            },
                                            borderRadius: BorderRadius.circular(AppTheme.radiusCard),
                                            child: ListTile(
                                              leading: Icon(Icons.build_circle_outlined, color: sColor),
                                              title: Text(oData['device_type'] ?? 'Устройство', style: TextStyle(fontWeight: FontWeight.w700, color: c.textPrimary)),
                                              subtitle: Text(oData['problem'] ?? '', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: c.textSecondary)),
                                              trailing: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  Text('${oData['price'] ?? '?'} TMT', style: AppTheme.displayStyle(fontSize: 14, fontWeight: FontWeight.w800, color: c.success)),
                                                  const SizedBox(width: 6),
                                                  Icon(Icons.chevron_right_rounded, color: c.textSecondary),
                                                ],
                                              ),
                                            ),
                                          ),
                                        );
                                      }
                                    ),
                                ],
                              );
                            }
                          ),
                          const SizedBox(height: 40),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            }
          );
        }
      ),
      ),
    );
  }
}

