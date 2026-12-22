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

  String _myPhone = 'admin';
  String _myName = 'Администратор';
  String _myRole = 'Сотрудник';
  List<dynamic> _myPermissions = [];
  int _punchCycle = 5;

  bool get _canManageDebts => canManageOrdersAndDebts(_myRole, _myPermissions);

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
    final phone = prefs.getString('employee_phone') ?? 'admin';
    String name = 'Администратор';
    String role = phone == 'admin' ? 'admin' : 'Сотрудник';
    List<dynamic> perms = [];

    if (phone != 'admin') {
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
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Отмена', style: TextStyle(color: Colors.grey)),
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
              backgroundColor: Theme.of(context).cardColor,
              title: Text('Оценить клиента', style: TextStyle(fontWeight: FontWeight.bold, color: isDark ? Colors.white : Colors.black87)),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('Рейтинг:', style: TextStyle(color: isDark ? Colors.white70 : Colors.black87)),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: List.generate(5, (index) {
                      return IconButton(
                        icon: Icon(
                          index < selectedStars ? Icons.star : Icons.star_border,
                          color: index < selectedStars ? Colors.amber : Colors.grey,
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
                    style: TextStyle(color: isDark ? Colors.white : Colors.black87),
                    decoration: InputDecoration(
                      hintText: 'Опишите поведение клиента...',
                      hintStyle: TextStyle(color: isDark ? Colors.white54 : Colors.grey),
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ],
              ),
              actions: [
                TextButton(onPressed: () => Navigator.pop(context), child: const Text('Отмена', style: TextStyle(color: Colors.grey))),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(backgroundColor: Colors.blueGrey[900]),
                  onPressed: () async {
                    if (textController.text.trim().isEmpty) return;
                    
                    final prefs = await SharedPreferences.getInstance();
                    final author = prefs.getString('employee_phone') ?? 'admin';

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
    if (_commentsCount == 0) return const Color(0xFF1E2229);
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
    final name = widget.clientData['name'] ?? 'Без имени';
    final phone = widget.clientData['phone'] ?? '';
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
          int currentRefills = 0;
          int currentBonuses = 0;
          bool isDeleted = false;
          Timestamp? lastActive;
          String clientAddress = (widget.clientData['address'] ?? '').toString().trim();

          if (clientSnap.hasData && clientSnap.data!.exists) {
            final clientMap = clientSnap.data!.data() as Map<String, dynamic>?;
            if (clientMap != null) {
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
                    flexibleSpace: FlexibleSpaceBar(
                      background: Container(
                        decoration: BoxDecoration(
                          color: context.appColors.surface,
                          border: Border(
                            bottom: BorderSide(color: context.appColors.border, width: 1),
                          ),
                        ),
                        child: SafeArea(
                          child: Padding(
                            padding: const EdgeInsets.only(top: 44.0, left: 16, right: 16, bottom: 10),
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
                              color: isDark ? Colors.grey[850] : Colors.blueGrey[50],
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.location_on,
                                  size: 20,
                                  color: clientAddress.isNotEmpty ? Colors.redAccent : Colors.grey,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    clientAddress.isNotEmpty ? clientAddress : 'Адрес не указан',
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: clientAddress.isNotEmpty ? FontWeight.w600 : FontWeight.normal,
                                      color: clientAddress.isNotEmpty
                                          ? (isDark ? Colors.white : Colors.black87)
                                          : Colors.grey,
                                    ),
                                  ),
                                ),
                                if (clientAddress.isNotEmpty)
                                  IconButton(
                                    icon: const Icon(Icons.copy, size: 18, color: Colors.blue),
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
                                  icon: Icon(Icons.edit_location_alt_outlined, size: 20, color: Colors.orange[700]),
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
                                  style: ElevatedButton.styleFrom(backgroundColor: Colors.teal, padding: const EdgeInsets.symmetric(vertical: 12)),
                                  onPressed: phone.isNotEmpty ? () => _makePhoneCall(phone) : null,
                                  icon: const Icon(Icons.phone, color: Colors.white),
                                  label: const Text('Позвонить', style: TextStyle(color: Colors.white)),
                                ),
                              ),
                              if (!isOffline) ...[
                                const SizedBox(width: 12),
                                Expanded(
                                  child: ElevatedButton.icon(
                                    style: ElevatedButton.styleFrom(backgroundColor: Colors.blue, padding: const EdgeInsets.symmetric(vertical: 12)),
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
                                color: Theme.of(context).cardColor,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                  side: BorderSide(
                                    color: isNextFree
                                        ? Colors.green
                                        : (isDark
                                            ? Colors.grey[800]!
                                            : Colors.grey.shade300),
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
                                                      : Colors.orange,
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
                                                          color: isDark
                                                              ? Colors.white
                                                              : Colors.black87,
                                                        ),
                                                      ),
                                                      const SizedBox(height: 2),
                                                      Text(
                                                        'На круге: $progress/$_punchCycle • Всего: $currentRefills шт. • Закрыто карт: $completedCards',
                                                        style: TextStyle(
                                                          fontSize: 12,
                                                          color: isDark
                                                              ? Colors.white70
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
                                                color: isDark
                                                    ? Colors.grey[800]
                                                    : Colors.grey[200],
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
                              Text('СЛУЖЕБНЫЕ ЗАМЕТКИ', style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: isDark ? Colors.white70 : Colors.blueGrey)),
                              TextButton.icon(
                                onPressed: _showAddCommentDialog, 
                                icon: const Icon(Icons.add_comment, size: 18), 
                                label: const Text('Оценить')
                              )
                            ],
                          ),
                          
                          if (!snapshot.hasData || snapshot.data!.docs.isEmpty)
                            const Padding(
                              padding: EdgeInsets.all(16.0),
                              child: Text('Пока нет комментариев о клиенте.', style: TextStyle(color: Colors.grey, fontStyle: FontStyle.italic)),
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
                                  color: Theme.of(context).cardColor,
                                  margin: const EdgeInsets.only(bottom: 8),
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8), side: BorderSide(color: isDark ? Colors.grey[800]! : Colors.transparent)),
                                  child: ListTile(
                                    leading: Container(
                                      padding: const EdgeInsets.all(6),
                                      decoration: BoxDecoration(color: stars >= 4 ? Colors.green[100] : (stars >= 3 ? Colors.orange[100] : Colors.red[100]), shape: BoxShape.circle),
                                      child: Text(stars.toString(), style: TextStyle(fontWeight: FontWeight.bold, color: stars >= 4 ? Colors.green[800] : (stars >= 3 ? Colors.orange[800] : Colors.red[800]))),
                                    ),
                                    title: Text(text, style: TextStyle(fontSize: 14, color: isDark ? Colors.white : Colors.black87)),
                                    subtitle: Text('$author • $dateStr', style: TextStyle(fontSize: 11, color: isDark ? Colors.grey[400] : Colors.grey)),
                                  ),
                                );
                              },
                            ),

                          const SizedBox(height: 24),

                          // --- БЛОК ФИНАНСОВ И ИСТОРИИ (С РАСЧЕТОМ LTV) ---
                          Text('ИСТОРИЯ ЗАКАЗОВ', style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: isDark ? Colors.white70 : Colors.blueGrey)),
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
                                          decoration: BoxDecoration(color: isDark ? Colors.blue[900]?.withOpacity(0.3) : Colors.blue[50], borderRadius: BorderRadius.circular(8)),
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Text('Баланс бонусов', style: TextStyle(fontSize: 11, color: isDark ? Colors.white54 : Colors.blueGrey)),
                                              Text('$currentBonuses Б', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.blue)),
                                            ],
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Container(
                                          padding: const EdgeInsets.all(12),
                                          decoration: BoxDecoration(color: isDark ? Colors.green[900]?.withOpacity(0.3) : Colors.green[50], borderRadius: BorderRadius.circular(8)),
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Text('Принес сервису', style: TextStyle(fontSize: 11, color: isDark ? Colors.white54 : Colors.green[700])),
                                              Text('${totalSpent.toStringAsFixed(0)} TMT', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.green[600])),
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
                                        color: isDark ? Colors.red[900]?.withOpacity(0.35) : Colors.red[50],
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
                                                    color: isDark ? Colors.red[200] : Colors.red[800],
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
                                                          color: isDark ? Colors.white : Colors.black87,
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
                                    const Text('Нет истории заказов', style: TextStyle(color: Colors.grey))
                                  else
                                    ListView.builder(
                                      shrinkWrap: true,
                                      physics: const NeverScrollableScrollPhysics(),
                                      itemCount: orders.length,
                                      itemBuilder: (context, i) {
                                        final oData = orders[i].data() as Map<String, dynamic>;
                                        final oStatus = oData['status'] ?? 'unknown';
                                        
                                        Color sColor = Colors.grey;
                                        if (oStatus == 'new') sColor = Colors.blue;
                                        if (oStatus == 'in_progress') sColor = Colors.orange;
                                        if (oStatus == 'completed') sColor = Colors.teal;

                                        return Card(
                                          color: Theme.of(context).cardColor,
                                          margin: const EdgeInsets.only(bottom: 8),
                                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8), side: BorderSide(color: isDark ? Colors.grey[800]! : Colors.transparent)),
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
                                            borderRadius: BorderRadius.circular(8),
                                            child: ListTile(
                                              leading: Icon(Icons.build_circle, color: sColor),
                                              title: Text(oData['device_type'] ?? 'Устройство', style: TextStyle(fontWeight: FontWeight.bold, color: isDark ? Colors.white : Colors.black87)),
                                              subtitle: Text(oData['problem'] ?? '', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: isDark ? Colors.grey[400] : Colors.black54)),
                                              trailing: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  Text('${oData['price'] ?? '?'} TMT', style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.green)),
                                                  const SizedBox(width: 8),
                                                  const Icon(Icons.chevron_right, color: Colors.grey), 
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

