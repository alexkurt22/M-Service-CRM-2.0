import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import '../theme/app_theme.dart';
import '../utils/analytics_helper.dart';
import '../utils/chat_helper.dart';
import '../utils/client_address_helper.dart';
import '../utils/debt_helper.dart';
import '../utils/loyalty_helper.dart';
import '../widgets/responsive_layout.dart';
import 'order_details_screen.dart';
import 'private_chat_screen.dart';

class ClientProfileScreen extends StatefulWidget {
  final String clientId;
  final Map<String, dynamic> clientData;

  const ClientProfileScreen({
    super.key,
    required this.clientId,
    required this.clientData,
  });

  @override
  State<ClientProfileScreen> createState() => _ClientProfileScreenState();
}

class _ClientProfileScreenState extends State<ClientProfileScreen> {
  String _myPhone = '';
  String _myName = 'Сотрудник';
  String _myRole = 'Сотрудник';
  List<dynamic> _myPermissions = [];
  int _punchCycle = 5;

  late final Stream<DocumentSnapshot> _clientStream;
  late final Stream<QuerySnapshot> _commentsStream;
  late Stream<QuerySnapshot> _ordersStream;
  String _ordersPhone = '';

  bool get _canManageDebts => canManageOrdersAndDebts(_myRole, _myPermissions);

  bool get _canManageClients =>
      _myRole == 'Владелец' || _myPermissions.contains('manage_clients');

  @override
  void initState() {
    super.initState();
    final db = FirebaseFirestore.instance;
    _clientStream = db.collection('clients').doc(widget.clientId).snapshots();
    _commentsStream = db
        .collection('clients')
        .doc(widget.clientId)
        .collection('comments')
        .snapshots();

    final initialPhone = (widget.clientData['phone'] ?? '').toString().trim();
    _ordersPhone = initialPhone.isNotEmpty ? initialPhone : widget.clientId;
    _ordersStream = db
        .collection('orders')
        .where('phone', isEqualTo: _ordersPhone)
        .snapshots();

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
                          () => errorText = 'Введите имя (от 2 символов)',
                        );
                        return;
                      }
                      if (trimmed.length > 50) {
                        setDlgState(
                          () => errorText = 'Максимум 50 символов',
                        );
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

  bool get _canEditAddresses => _canManageClients || _canManageDebts;

  Future<void> _addClientAddress(List<ClientAddress> currentList) async {
    if (!_canEditAddresses) return;
    final added = await showClientAddressEditorDialog(
      context: context,
      title: 'Добавить адрес',
    );
    if (added == null || !mounted) return;

    final updated = mergeClientAddressIntoList(
      currentList,
      address: added.address,
      mapUrl: added.effectiveMapUrl,
      overwriteExistingMapPoint: true,
    );

    try {
      await saveClientAddressesList(
        db: FirebaseFirestore.instance,
        clientDocId: widget.clientId,
        addresses: updated,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Адрес сохранён'),
            backgroundColor: context.appColors.success,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка сохранения адреса: $e'),
            backgroundColor: context.appColors.danger,
          ),
        );
      }
    }
  }

  Future<void> _editClientAddress(
    List<ClientAddress> currentList,
    int index,
  ) async {
    if (!_canEditAddresses || index < 0 || index >= currentList.length) return;
    final target = currentList[index];
    final edited = await showClientAddressEditorDialog(
      context: context,
      initial: target,
      title: 'Редактировать адрес',
    );
    if (edited == null || !mounted) return;

    final updated = List<ClientAddress>.from(currentList);
    updated[index] = edited;

    try {
      await saveClientAddressesList(
        db: FirebaseFirestore.instance,
        clientDocId: widget.clientId,
        addresses: updated,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Адрес обновлён'),
            backgroundColor: context.appColors.success,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка обновления адреса: $e'),
            backgroundColor: context.appColors.danger,
          ),
        );
      }
    }
  }

  Future<void> _deleteClientAddress(
    List<ClientAddress> currentList,
    int index,
  ) async {
    if (!_canEditAddresses || index < 0 || index >= currentList.length) return;
    final target = currentList[index];
    final c = context.appColors;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          'Удалить адрес?',
          style: AppTheme.displayStyle(
            fontSize: 17,
            fontWeight: FontWeight.w700,
            color: c.textPrimary,
          ),
        ),
        content: Text(
          'Удалить «${target.displayText}» из профиля клиента?',
          style: TextStyle(color: c.textSecondary),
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
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;

    final updated = List<ClientAddress>.from(currentList)..removeAt(index);
    try {
      await saveClientAddressesList(
        db: FirebaseFirestore.instance,
        clientDocId: widget.clientId,
        addresses: updated,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Адрес удалён'),
            backgroundColor: context.appColors.warning,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка удаления адреса: $e'),
            backgroundColor: context.appColors.danger,
          ),
        );
      }
    }
  }

  Future<void> _makePhoneCall(String phoneNumber) async {
    final Uri launchUri = Uri(scheme: 'tel', path: phoneNumber);
    if (await canLaunchUrl(launchUri)) {
      await launchUrl(launchUri);
    } else {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Не удалось открыть звонилку')),
        );
      }
    }
  }

  Future<void> _openPrivateChat(String targetPhone, String targetName) async {
    if (!_canManageClients) return;
    final roomId = await getOrCreateClientChatRoom(targetPhone);
    if (mounted) {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) =>
              PrivateChatScreen(roomId: roomId, targetName: targetName),
        ),
      );
    }
  }

  // --- ЛОГИКА PUNCH-КАРТЫ (+1 и -1, только для Владельца/Админа/Менеджера) ---
  Future<void> _updateCartridgeRefills(int delta) async {
    if (!_canManageDebts) return;
    try {
      final clientRef =
          FirebaseFirestore.instance.collection('clients').doc(widget.clientId);

      await FirebaseFirestore.instance.runTransaction((transaction) async {
        final snapshot = await transaction.get(clientRef);
        final int currentRefills = getClientRefills(snapshot.data());

        int newRefills = currentRefills + delta;
        if (newRefills < 0) newRefills = 0;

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
          SnackBar(
            content: Text('Ошибка обновления: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  Future<void> _showAddCommentDialog() async {
    final textController = TextEditingController();
    int selectedStars = 5;
    bool isSaving = false;

    await showDialog(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            final c = ctx.appColors;
            return AlertDialog(
              title: Text(
                'Оценить клиента',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: c.textPrimary,
                ),
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('Рейтинг:', style: TextStyle(color: c.textSecondary)),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: List.generate(5, (index) {
                      return IconButton(
                        icon: Icon(
                          index < selectedStars
                              ? Icons.star
                              : Icons.star_border,
                          color: index < selectedStars
                              ? c.warning
                              : c.textSecondary,
                          size: 36,
                        ),
                        onPressed: () =>
                            setModalState(() => selectedStars = index + 1),
                      );
                    }),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: textController,
                    maxLines: 3,
                    style: TextStyle(color: c.textPrimary),
                    decoration: const InputDecoration(
                      hintText: 'Опишите поведение клиента...',
                    ),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: isSaving ? null : () => Navigator.pop(ctx),
                  child:
                      Text('Отмена', style: TextStyle(color: c.textSecondary)),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(backgroundColor: c.accent),
                  onPressed: isSaving
                      ? null
                      : () async {
                          if (textController.text.trim().isEmpty) return;
                          setModalState(() => isSaving = true);
                          try {
                            final prefs = await SharedPreferences.getInstance();
                            final author =
                                (prefs.getString('employee_phone') ?? '')
                                    .trim();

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

                            if (ctx.mounted) Navigator.pop(ctx);
                          } catch (e) {
                            setModalState(() => isSaving = false);
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text('Ошибка сохранения: $e'),
                                  backgroundColor: c.danger,
                                ),
                              );
                            }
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
                      : const Text(
                          'Сохранить',
                          style: TextStyle(color: Colors.white),
                        ),
                ),
              ],
            );
          },
        );
      },
    );
    Future.delayed(const Duration(milliseconds: 300), textController.dispose);
  }

  Color _getRatingColor(double rating, int commentsCount) {
    if (commentsCount == 0) return AppColors.dark.accent;
    if (rating >= 4.0) return AppColors.light.success;
    if (rating >= 2.5) return AppColors.light.warning;
    return AppColors.light.danger;
  }

  String _formatLastActive(Timestamp? timestamp) {
    if (timestamp == null) return 'Никогда';
    final date = timestamp.toDate();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final target = DateTime(date.year, date.month, date.day);
    final diffDays = today.difference(target).inDays;

    if (diffDays == 0) return 'Сегодня в ${DateFormat('HH:mm').format(date)}';
    if (diffDays == 1) return 'Вчера в ${DateFormat('HH:mm').format(date)}';
    return DateFormat('dd.MM.yyyy').format(date);
  }

  String _formatOrderNumber(String orderId, Map<String, dynamic> data) {
    final docNum = (data['doc_number'] ?? '').toString().trim();
    if (docNum.isNotEmpty) return docNum;
    final cleanId = orderId.trim();
    if (cleanId.isEmpty) return '#—';
    final shortId = cleanId.length > 6
        ? cleanId.substring(0, 6).toUpperCase()
        : cleanId.toUpperCase();
    return '#$shortId';
  }

  String _orderStatusLabel(String status, bool isJustDelayed) {
    if (isJustDelayed) return 'Перенесён';
    switch (status) {
      case 'new':
        return 'Новый';
      case 'awaiting_approval':
        return 'Согласование';
      case 'in_progress':
        return 'В работе';
      case 'completed':
        return 'Выполнен';
      case 'canceled':
        return 'Отменён';
      default:
        return status;
    }
  }

  String _formatDaysSinceLabel(int? days) {
    if (days == null) return 'Нет данных';
    if (days == 0) return 'Сегодня';
    if (days == 1) return 'Вчера (1 дн.)';
    return '$days дн. назад';
  }

  Future<void> _showClientSeasonalitySheet({
    required ClientSeasonalityAnalytics analytics,
    required String clientName,
    required String clientPhone,
    required bool isOffline,
  }) async {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetCtx) {
        final c = sheetCtx.appColors;
        final isDark = Theme.of(sheetCtx).brightness == Brightness.dark;
        final Color tooltipBg =
            isDark ? const Color(0xFF282D36) : const Color(0xFF1E2229);

        final double maxY = computeNiceMaxY(
          analytics.maxMonthlyCount.toDouble(),
          isCount: true,
        );
        final double yInterval = maxY <= 4 ? 1.0 : (maxY / 4.0);
        final hint = analytics.followUpHint;
        final bool canChat =
            !isOffline && _canManageClients && clientPhone.isNotEmpty;
        final bool canCall = clientPhone.isNotEmpty;

        final String peakMonthsText = analytics.peakMonths.isNotEmpty
            ? analytics.peakMonths
                .map((m) => kMonthFullRu[m - 1])
                .join(', ')
            : 'Не выявлен';

        final String avgIntervalText = analytics.averageIntervalDays != null
            ? 'Раз в ~${analytics.averageIntervalDays!.round()} дн.'
            : 'Мало данных';
        final String avgIntervalSub = analytics.averageIntervalDays != null
            ? 'По ${analytics.uniqueVisitDays} дн. визитов (${analytics.totalVisits} зак.)'
            : (analytics.totalVisits > 0
                ? 'Визитов: ${analytics.totalVisits} (нужно от 2 в разные дни)'
                : 'Заказов пока нет');

        final String lastVisitDateStr = analytics.lastVisitDate != null
            ? DateFormat('dd.MM.yyyy').format(analytics.lastVisitDate!)
            : 'Визитов не было';

        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(sheetCtx).height * 0.86,
            ),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: c.border,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: c.accent.withOpacity(isDark ? 0.20 : 0.12),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Icon(
                          Icons.bar_chart_rounded,
                          color: c.accentText,
                          size: 22,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Сезонность и частота',
                              style: AppTheme.displayStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w800,
                                color: c.textPrimary,
                              ),
                            ),
                            Text(
                              '$clientName • визитов: ${analytics.totalVisits}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: c.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        icon: Icon(Icons.close_rounded, color: c.textSecondary),
                        onPressed: () => Navigator.pop(sheetCtx),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),

                  // 3. Умная подсказка «Повод написать» (показываем сразу сверху, если сработала)
                  if (hint != null) ...[
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: (hint.isUrgent ? c.warning : c.accent)
                            .withOpacity(isDark ? 0.18 : 0.10),
                        borderRadius:
                            BorderRadius.circular(AppTheme.radiusCard),
                        border: Border.all(
                          color: (hint.isUrgent ? c.warning : c.accent)
                              .withOpacity(0.55),
                          width: 1.2,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Icon(
                                Icons.tips_and_updates_outlined,
                                size: 20,
                                color: hint.isUrgent ? c.warning : c.accentText,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  hint.title,
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w800,
                                    color: c.textPrimary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Text(
                            hint.message,
                            style: TextStyle(
                              fontSize: 13,
                              height: 1.35,
                              color: c.textPrimary,
                            ),
                          ),
                          if (canChat || canCall) ...[
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                if (canChat)
                                  Expanded(
                                    child: ElevatedButton.icon(
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: c.accent,
                                        foregroundColor: Colors.white,
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 10,
                                        ),
                                      ),
                                      onPressed: () {
                                        Navigator.pop(sheetCtx);
                                        _openPrivateChat(
                                          clientPhone,
                                          clientName,
                                        );
                                      },
                                      icon: const Icon(
                                        Icons.chat_outlined,
                                        size: 17,
                                      ),
                                      label: const Text(
                                        'Написать в чат',
                                        style: TextStyle(fontSize: 13),
                                      ),
                                    ),
                                  ),
                                if (canChat && canCall)
                                  const SizedBox(width: 10),
                                if (canCall)
                                  Expanded(
                                    child: OutlinedButton.icon(
                                      style: OutlinedButton.styleFrom(
                                        foregroundColor: c.accentText,
                                        side: BorderSide(color: c.accent),
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 10,
                                        ),
                                      ),
                                      onPressed: () {
                                        Navigator.pop(sheetCtx);
                                        _makePhoneCall(clientPhone);
                                      },
                                      icon: const Icon(
                                        Icons.phone_outlined,
                                        size: 17,
                                      ),
                                      label: const Text(
                                        'Позвонить',
                                        style: TextStyle(fontSize: 13),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],

                  // 2. Периодичность визитов
                  IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                          child: _buildLtvTile(
                            context: sheetCtx,
                            icon: Icons.repeat_rounded,
                            label: 'Периодичность',
                            value: avgIntervalText,
                            subtitle: avgIntervalSub,
                            accentColor: c.accentText,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _buildLtvTile(
                            context: sheetCtx,
                            icon: Icons.history_rounded,
                            label: 'Последний визит',
                            value: _formatDaysSinceLabel(
                              analytics.daysSinceLastVisit,
                            ),
                            subtitle: lastVisitDateStr,
                            accentColor: hint != null ? c.warning : c.success,
                            highlightBorder: hint != null,
                          ),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 18),

                  // 1. График активности по месяцам (Янв – Дек)
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'АКТИВНОСТЬ ПО МЕСЯЦАМ (ЯНВ – ДЕК)',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.bold,
                          color: c.textSecondary,
                          letterSpacing: 0.9,
                        ),
                      ),
                      if (analytics.maxMonthlyCount > 0)
                        Flexible(
                          child: Text(
                            'Пик: $peakMonthsText',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: c.accentText,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.fromLTRB(12, 16, 12, 10),
                    decoration: BoxDecoration(
                      color: c.surfaceSubtle,
                      borderRadius: BorderRadius.circular(AppTheme.radiusCard),
                      border: Border.all(color: c.border),
                    ),
                    child: analytics.totalVisits == 0
                        ? Padding(
                            padding: const EdgeInsets.symmetric(vertical: 28),
                            child: Text(
                              'У клиента пока нет заказов для построения графика по месяцам',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 13,
                                color: c.textSecondary,
                              ),
                            ),
                          )
                        : SizedBox(
                            height: 190,
                            child: BarChart(
                              BarChartData(
                                maxY: maxY,
                                alignment: BarChartAlignment.spaceAround,
                                gridData: FlGridData(
                                  show: true,
                                  drawVerticalLine: false,
                                  horizontalInterval: yInterval,
                                  getDrawingHorizontalLine: (_) => FlLine(
                                    color: c.border.withOpacity(0.75),
                                    strokeWidth: 1,
                                    dashArray: [4, 4],
                                  ),
                                ),
                                borderData: FlBorderData(
                                  show: true,
                                  border: Border(
                                    bottom: BorderSide(color: c.border),
                                    left: BorderSide(color: c.border),
                                    top: BorderSide.none,
                                    right: BorderSide.none,
                                  ),
                                ),
                                titlesData: FlTitlesData(
                                  topTitles: AxisTitles(
                                    sideTitles: SideTitles(showTitles: false),
                                  ),
                                  rightTitles: AxisTitles(
                                    sideTitles: SideTitles(showTitles: false),
                                  ),
                                  leftTitles: AxisTitles(
                                    sideTitles: SideTitles(
                                      showTitles: true,
                                      reservedSize: 28,
                                      interval: yInterval,
                                      getTitlesWidget: (value, meta) {
                                        if (value < 0 ||
                                            (value - value.round()).abs() >
                                                0.01) {
                                          return const SizedBox.shrink();
                                        }
                                        return SideTitleWidget(
                                          meta: meta,
                                          space: 4,
                                          child: Text(
                                            '${value.round()}',
                                            style: TextStyle(
                                              fontSize: 10.5,
                                              color: c.textSecondary,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        );
                                      },
                                    ),
                                  ),
                                  bottomTitles: AxisTitles(
                                    sideTitles: SideTitles(
                                      showTitles: true,
                                      reservedSize: 24,
                                      getTitlesWidget: (value, meta) {
                                        final idx = value.toInt();
                                        if (idx < 0 || idx >= 12) {
                                          return const SizedBox.shrink();
                                        }
                                        final isPeak = analytics.peakMonths
                                            .contains(idx + 1);
                                        return SideTitleWidget(
                                          meta: meta,
                                          space: 5,
                                          child: Text(
                                            kMonthShortRu[idx],
                                            style: TextStyle(
                                              fontSize: 10,
                                              fontWeight: isPeak
                                                  ? FontWeight.w800
                                                  : FontWeight.w600,
                                              color: isPeak
                                                  ? c.accentText
                                                  : c.textSecondary,
                                            ),
                                          ),
                                        );
                                      },
                                    ),
                                  ),
                                ),
                                barTouchData: BarTouchData(
                                  enabled: true,
                                  handleBuiltInTouches: true,
                                  touchTooltipData: BarTouchTooltipData(
                                    getTooltipColor: (_) => tooltipBg,
                                    tooltipBorderRadius:
                                        BorderRadius.circular(10),
                                    tooltipPadding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 7,
                                    ),
                                    fitInsideHorizontally: true,
                                    fitInsideVertically: true,
                                    getTooltipItem:
                                        (group, groupIndex, rod, rodIndex) {
                                      final mIdx = group.x.clamp(0, 11);
                                      final cnt =
                                          analytics.monthlyCounts[mIdx];
                                      final rev =
                                          analytics.monthlyRevenue[mIdx];
                                      return BarTooltipItem(
                                        '${kMonthFullRu[mIdx]}\n',
                                        const TextStyle(
                                          color: Colors.white70,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                        ),
                                        children: [
                                          TextSpan(
                                            text: 'Обращений: $cnt',
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 12,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                          if (rev > 0)
                                            TextSpan(
                                              text:
                                                  '\nСумма: ${formatOrderAmount(rev)} TMT',
                                              style: TextStyle(
                                                color: AppColors.dark.success,
                                                fontSize: 11,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                        ],
                                      );
                                    },
                                  ),
                                ),
                                barGroups: List<BarChartGroupData>.generate(
                                  12,
                                  (mIdx) {
                                    final int count =
                                        analytics.monthlyCounts[mIdx];
                                    final bool isPeak =
                                        analytics.peakMonths.contains(mIdx + 1);
                                    return BarChartGroupData(
                                      x: mIdx,
                                      barRods: [
                                        BarChartRodData(
                                          toY: count.toDouble(),
                                          color: isPeak
                                              ? c.accent
                                              : c.accent.withOpacity(
                                                  isDark ? 0.45 : 0.35,
                                                ),
                                          width: 14,
                                          borderRadius:
                                              const BorderRadius.vertical(
                                            top: Radius.circular(4),
                                          ),
                                        ),
                                      ],
                                    );
                                  },
                                ),
                              ),
                            ),
                          ),
                  ),

                  // 4. Частые услуги клиента
                  const SizedBox(height: 18),
                  Text(
                    'ЧАСТЫЕ УСЛУГИ КЛИЕНТА',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.bold,
                      color: c.textSecondary,
                      letterSpacing: 0.9,
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (analytics.topServices.isEmpty)
                    Text(
                      'Пока нет истории обращений.',
                      style: TextStyle(
                        fontSize: 13,
                        color: c.textSecondary,
                        fontStyle: FontStyle.italic,
                      ),
                    )
                  else
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: c.surface,
                        borderRadius:
                            BorderRadius.circular(AppTheme.radiusCard),
                        border: Border.all(color: c.border),
                      ),
                      child: Column(
                        children: List<Widget>.generate(
                          analytics.topServices.length,
                          (i) {
                            final srv = analytics.topServices[i];
                            final double progress =
                                (srv.sharePercent / 100.0).clamp(0.0, 1.0);
                            return Padding(
                              padding: EdgeInsets.only(
                                bottom: i == analytics.topServices.length - 1
                                    ? 0
                                    : 10,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          srv.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w700,
                                            color: c.textPrimary,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Text(
                                        '${srv.count} раз (${srv.sharePercent.toStringAsFixed(0)}%)',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                          color: c.textSecondary,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(4),
                                    child: LinearProgressIndicator(
                                      value: progress,
                                      minHeight: 6,
                                      backgroundColor: c.surfaceSubtle,
                                      valueColor: AlwaysStoppedAnimation<Color>(
                                        i == 0 ? c.accent : c.success,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildLtvTile({
    required BuildContext context,
    required IconData icon,
    required String label,
    required String value,
    String? subtitle,
    required Color accentColor,
    bool highlightBorder = false,
  }) {
    final c = context.appColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final Color bg = highlightBorder
        ? Color.alphaBlend(
            accentColor.withOpacity(isDark ? 0.18 : 0.10),
            c.surface,
          )
        : c.surface;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppTheme.radiusControl),
        border: Border.all(
          color: highlightBorder ? accentColor.withOpacity(0.65) : c.border,
          width: highlightBorder ? 1.5 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              Icon(icon, size: 17, color: accentColor),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: c.textSecondary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTheme.displayStyle(
              fontSize: 17,
              fontWeight: FontWeight.w800,
              color: highlightBorder ? accentColor : c.textPrimary,
            ),
          ),
          if (subtitle != null && subtitle.isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(
              subtitle,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                color: c.textSecondary,
              ),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final fallbackName =
        (widget.clientData['name'] ?? 'Без имени').toString().trim();
    final fallbackPhone = (widget.clientData['phone'] ?? '').toString().trim();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final c = context.appColors;

    return Scaffold(
      backgroundColor: c.background,
      body: SafeArea(
        top: false,
        child: ResponsiveBody(
          preset: ResponsivePreset.details,
          child: StreamBuilder<DocumentSnapshot>(
            stream: _clientStream,
            builder: (context, clientSnap) {
              String name = fallbackName.isNotEmpty ? fallbackName : 'Без имени';
              String phone = fallbackPhone.isNotEmpty
                  ? fallbackPhone
                  : widget.clientId;
              bool isOffline = widget.clientData['is_offline'] == true;
              int currentRefills = getClientRefills(widget.clientData);
              int currentBonuses = getClientBonuses(widget.clientData);
              bool isDeleted = widget.clientData['app_deleted'] == true;
              Timestamp? lastActive =
                  (widget.clientData['last_seen'] ??
                      widget.clientData['last_active']) as Timestamp?;
              List<ClientAddress> clientAddresses =
                  parseClientAddresses(widget.clientData);

              if (clientSnap.hasData && clientSnap.data!.exists) {
                final clientMap =
                    clientSnap.data!.data() as Map<String, dynamic>?;
                if (clientMap != null) {
                  final liveName = (clientMap['name'] ?? '').toString().trim();
                  if (liveName.isNotEmpty) name = liveName;
                  final livePhone =
                      (clientMap['phone'] ?? '').toString().trim();
                  if (livePhone.isNotEmpty) phone = livePhone;
                  isOffline = clientMap['is_offline'] == true;
                  currentRefills = getClientRefills(clientMap);
                  currentBonuses = getClientBonuses(clientMap);
                  lastActive = (clientMap['last_seen'] ??
                      clientMap['last_active']) as Timestamp?;
                  isDeleted = clientMap['app_deleted'] == true;
                  clientAddresses = parseClientAddresses(clientMap);
                }
              }

              // Обновляем стрим заказов только если телефон реально изменился
              if (phone.isNotEmpty && phone != _ordersPhone) {
                _ordersPhone = phone;
                _ordersStream = FirebaseFirestore.instance
                    .collection('orders')
                    .where('phone', isEqualTo: _ordersPhone)
                    .snapshots();
              }

              return StreamBuilder<QuerySnapshot>(
                stream: _commentsStream,
                builder: (context, commentsSnap) {
                  final commentDocs =
                      commentsSnap.hasData
                          ? commentsSnap.data!.docs.toList()
                          : <QueryDocumentSnapshot>[];
                  final int commentsCount = commentDocs.length;
                  double averageRating = 0.0;
                  if (commentsCount > 0) {
                    int totalStars = 0;
                    for (final doc in commentDocs) {
                      final d = doc.data() as Map<String, dynamic>;
                      totalStars += ((d['stars'] ?? 5) as num).toInt();
                    }
                    averageRating = totalStars / commentsCount;
                  }

                  commentDocs.sort((a, b) {
                    final aTime = (a.data()
                        as Map<String, dynamic>)['created_at'] as Timestamp?;
                    final bTime = (b.data()
                        as Map<String, dynamic>)['created_at'] as Timestamp?;
                    if (aTime == null && bTime == null) return 0;
                    if (aTime == null) return 1;
                    if (bTime == null) return -1;
                    return bTime.compareTo(aTime);
                  });

                  final headerColor =
                      _getRatingColor(averageRating, commentsCount);
                  final int punchProgress = currentRefills % _punchCycle;
                  final int completedPunchCycles =
                      currentRefills ~/ _punchCycle;
                  final bool isNextFree = punchProgress == _punchCycle - 1;

                  return CustomScrollView(
                    slivers: [
                      SliverAppBar(
                        expandedHeight: 248.0,
                        floating: false,
                        pinned: true,
                        backgroundColor: c.surface,
                        foregroundColor: c.textPrimary,
                        iconTheme: IconThemeData(color: c.textPrimary),
                        surfaceTintColor: Colors.transparent,
                        title: Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTheme.displayStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                            color: c.textPrimary,
                          ),
                        ),
                        actions: [
                          if (_canManageClients)
                            IconButton(
                              tooltip: 'Изменить имя клиента',
                              icon: Icon(
                                Icons.edit_outlined,
                                color: c.accentText,
                              ),
                              onPressed: () => _showEditClientNameDialog(name),
                            ),
                        ],
                        flexibleSpace: LayoutBuilder(
                          builder: (context, constraints) {
                            final settings = context
                                .dependOnInheritedWidgetOfExactType<
                                    FlexibleSpaceBarSettings>();
                            final double minExtent =
                                settings?.minExtent ?? kToolbarHeight;
                            final double maxExtent =
                                settings?.maxExtent ?? 248.0;
                            final double currentExtent =
                                settings?.currentExtent ??
                                    constraints.maxHeight;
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
                                  color: c.surface,
                                  border: Border(
                                    bottom: BorderSide(
                                      color: c.border,
                                      width: 1,
                                    ),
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
                                        bottom: 10,
                                      ),
                                      child: Column(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          CircleAvatar(
                                            radius: 34,
                                            backgroundColor:
                                                headerColor.withOpacity(0.16),
                                            child: Text(
                                              name.isNotEmpty
                                                  ? name[0].toUpperCase()
                                                  : '?',
                                              style: AppTheme.displayStyle(
                                                fontSize: 28,
                                                color: commentsCount > 0
                                                    ? headerColor
                                                    : c.accentText,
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
                                              color: c.textPrimary,
                                              fontWeight: FontWeight.w800,
                                            ),
                                          ),
                                          Text(
                                            phone,
                                            style: TextStyle(
                                              fontSize: 14.5,
                                              color: c.textSecondary,
                                            ),
                                          ),
                                          const SizedBox(height: 8),
                                          if (isOffline)
                                            Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 10,
                                                vertical: 3,
                                              ),
                                              decoration: BoxDecoration(
                                                color: c.surfaceSubtle,
                                                borderRadius:
                                                    BorderRadius.circular(12),
                                                border:
                                                    Border.all(color: c.border),
                                              ),
                                              child: Text(
                                                'ОФФЛАЙН КЛИЕНТ',
                                                style: TextStyle(
                                                  color: c.textSecondary,
                                                  fontSize: 10.5,
                                                  fontWeight: FontWeight.w700,
                                                ),
                                              ),
                                            )
                                          else if (isDeleted)
                                            Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 10,
                                                vertical: 3,
                                              ),
                                              decoration: BoxDecoration(
                                                color:
                                                    c.danger.withOpacity(0.14),
                                                borderRadius:
                                                    BorderRadius.circular(12),
                                                border: Border.all(
                                                  color:
                                                      c.danger.withOpacity(0.4),
                                                ),
                                              ),
                                              child: Text(
                                                'УДАЛИЛ ПРИЛОЖЕНИЕ',
                                                style: TextStyle(
                                                  color: c.danger,
                                                  fontSize: 10.5,
                                                  fontWeight: FontWeight.w700,
                                                ),
                                              ),
                                            )
                                          else
                                            Row(
                                              mainAxisAlignment:
                                                  MainAxisAlignment.center,
                                              children: [
                                                Container(
                                                  width: 8,
                                                  height: 8,
                                                  decoration: BoxDecoration(
                                                    color: c.success,
                                                    shape: BoxShape.circle,
                                                  ),
                                                ),
                                                const SizedBox(width: 6),
                                                Text(
                                                  'В сети: ${_formatLastActive(lastActive)}',
                                                  style: TextStyle(
                                                    color: c.textSecondary,
                                                    fontSize: 12,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          const SizedBox(height: 10),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 12,
                                              vertical: 4,
                                            ),
                                            decoration: BoxDecoration(
                                              color: c.surfaceSubtle,
                                              borderRadius:
                                                  BorderRadius.circular(20),
                                              border:
                                                  Border.all(color: c.border),
                                            ),
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Icon(
                                                  Icons.star_rounded,
                                                  color: c.warning,
                                                  size: 17,
                                                ),
                                                const SizedBox(width: 4),
                                                Text(
                                                  commentsCount > 0
                                                      ? '${averageRating.toStringAsFixed(1)} ($commentsCount отз.)'
                                                      : 'Нет оценок',
                                                  style: TextStyle(
                                                    color: c.textPrimary,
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
                              // Адрес и Google Карты клиента
                              // Адреса клиента (единая строка + «Найти на карте» + добавление/редактирование/удаление)
                              Container(
                                margin: const EdgeInsets.only(bottom: 12),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    if (clientAddresses.isEmpty)
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 10,
                                        ),
                                        decoration: BoxDecoration(
                                          color: c.surfaceSubtle,
                                          borderRadius:
                                              BorderRadius.circular(10),
                                          border: Border.all(color: c.border),
                                        ),
                                        child: Row(
                                          children: [
                                            Icon(
                                              Icons.location_on_outlined,
                                              size: 19,
                                              color: c.textSecondary,
                                            ),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: Text(
                                                'Адрес не указан',
                                                style: TextStyle(
                                                  fontSize: 13.5,
                                                  color: c.textSecondary,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      )
                                    else
                                      ...List.generate(
                                        clientAddresses.length,
                                        (idx) {
                                          final item = clientAddresses[idx];
                                          final bool hasCopy =
                                              item.address.trim().isNotEmpty;
                                          final bool hasActions =
                                              hasCopy || _canEditAddresses;
                                          return Padding(
                                            padding: EdgeInsets.only(
                                              bottom: idx ==
                                                      clientAddresses.length - 1
                                                  ? 0
                                                  : 8,
                                            ),
                                            child: ClientAddressRow(
                                              item: item,
                                              leading: const Icon(
                                                Icons.location_on,
                                                size: 18,
                                                color: Colors.redAccent,
                                              ),
                                              trailing: hasActions
                                                  ? PopupMenuButton<String>(
                                                      padding: EdgeInsets.zero,
                                                      icon: Icon(
                                                        Icons.more_vert_rounded,
                                                        size: 19,
                                                        color: c.textSecondary,
                                                      ),
                                                      onSelected: (action) {
                                                        if (action == 'copy') {
                                                          Clipboard.setData(
                                                            ClipboardData(
                                                              text:
                                                                  item.address,
                                                            ),
                                                          );
                                                          ScaffoldMessenger.of(
                                                            context,
                                                          ).showSnackBar(
                                                            const SnackBar(
                                                              content: Text(
                                                                'Адрес скопирован!',
                                                              ),
                                                            ),
                                                          );
                                                        } else if (action ==
                                                            'edit') {
                                                          _editClientAddress(
                                                            clientAddresses,
                                                            idx,
                                                          );
                                                        } else if (action ==
                                                            'delete') {
                                                          _deleteClientAddress(
                                                            clientAddresses,
                                                            idx,
                                                          );
                                                        }
                                                      },
                                                      itemBuilder: (_) => [
                                                        if (hasCopy)
                                                          const PopupMenuItem(
                                                            value: 'copy',
                                                            child: Row(
                                                              children: [
                                                                Icon(
                                                                  Icons
                                                                      .copy_rounded,
                                                                  size: 18,
                                                                ),
                                                                SizedBox(
                                                                    width: 8),
                                                                Text(
                                                                    'Скопировать'),
                                                              ],
                                                            ),
                                                          ),
                                                        if (_canEditAddresses)
                                                          const PopupMenuItem(
                                                            value: 'edit',
                                                            child: Row(
                                                              children: [
                                                                Icon(
                                                                  Icons
                                                                      .edit_outlined,
                                                                  size: 18,
                                                                ),
                                                                SizedBox(
                                                                    width: 8),
                                                                Text(
                                                                    'Редактировать'),
                                                              ],
                                                            ),
                                                          ),
                                                        if (_canEditAddresses)
                                                          PopupMenuItem(
                                                            value: 'delete',
                                                            child: Row(
                                                              children: [
                                                                Icon(
                                                                  Icons
                                                                      .delete_outline_rounded,
                                                                  size: 18,
                                                                  color:
                                                                      c.danger,
                                                                ),
                                                                const SizedBox(
                                                                    width: 8),
                                                                Text(
                                                                  'Удалить',
                                                                  style:
                                                                      TextStyle(
                                                                    color: c
                                                                        .danger,
                                                                  ),
                                                                ),
                                                              ],
                                                            ),
                                                          ),
                                                      ],
                                                    )
                                                  : null,
                                            ),
                                          );
                                        },
                                      ),
                                    if (_canEditAddresses) ...[
                                      const SizedBox(height: 8),
                                      Align(
                                        alignment: Alignment.centerLeft,
                                        child: OutlinedButton.icon(
                                          style: OutlinedButton.styleFrom(
                                            foregroundColor: c.accentText,
                                            side: BorderSide(
                                              color: c.accent.withOpacity(0.55),
                                            ),
                                            visualDensity:
                                                VisualDensity.compact,
                                          ),
                                          onPressed: () =>
                                              _addClientAddress(clientAddresses),
                                          icon: const Icon(
                                            Icons.add_location_alt_outlined,
                                            size: 17,
                                          ),
                                          label: const Text(
                                            '+ Добавить адрес',
                                            style: TextStyle(
                                              fontSize: 12.5,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),

                              // Кнопки связи
                              Row(
                                children: [
                                  Expanded(
                                    child: ElevatedButton.icon(
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: c.accent,
                                        foregroundColor: Colors.white,
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 12,
                                        ),
                                      ),
                                      onPressed: phone.isNotEmpty
                                          ? () => _makePhoneCall(phone)
                                          : null,
                                      icon: const Icon(
                                        Icons.phone,
                                        color: Colors.white,
                                      ),
                                      label: const Text(
                                        'Позвонить',
                                        style: TextStyle(color: Colors.white),
                                      ),
                                    ),
                                  ),
                                  if (!isOffline && _canManageClients) ...[
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: ElevatedButton.icon(
                                        style: ElevatedButton.styleFrom(
                                          backgroundColor: c.accentText,
                                          padding: const EdgeInsets.symmetric(
                                            vertical: 12,
                                          ),
                                        ),
                                        onPressed: phone.isNotEmpty
                                            ? () =>
                                                _openPrivateChat(phone, name)
                                            : null,
                                        icon: const Icon(
                                          Icons.chat,
                                          color: Colors.white,
                                        ),
                                        label: const Text(
                                          'Чат',
                                          style: TextStyle(color: Colors.white),
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),

                              const SizedBox(height: 24),

                              // --- БЛОК LTV, ФИНАНСОВ И ИСТОРИИ ЗАКАЗОВ ---
                              StreamBuilder<QuerySnapshot>(
                                stream: _ordersStream,
                                builder: (context, orderSnap) {
                                  if (orderSnap.connectionState ==
                                      ConnectionState.waiting) {
                                    return const Padding(
                                      padding: EdgeInsets.all(24.0),
                                      child: Center(
                                        child: CircularProgressIndicator(),
                                      ),
                                    );
                                  }

                                  final orders = orderSnap.hasData
                                      ? orderSnap.data!.docs.toList()
                                      : <QueryDocumentSnapshot>[];

                                  double totalPaidCash = 0;
                                  double totalOrderSum = 0;
                                  double totalBonusesUsed = 0;
                                  double totalDebt = 0;
                                  int completedOrdersCount = 0;
                                  int totalRealOrdersCount = 0;
                                  Timestamp? latestOrderTs;
                                  final List<QueryDocumentSnapshot> debtOrders =
                                      [];

                                  for (final o in orders) {
                                    final oData =
                                        o.data() as Map<String, dynamic>;
                                    final bool isDelayedParent =
                                        isOrderJustDelayed(oData);

                                    final ts = (oData['completed_at'] ??
                                        oData['created_at']) as Timestamp?;
                                    if (ts != null) {
                                      if (latestOrderTs == null ||
                                          ts.millisecondsSinceEpoch >
                                              latestOrderTs
                                                  .millisecondsSinceEpoch) {
                                        latestOrderTs = ts;
                                      }
                                    }

                                    if (isDelayedParent) continue;
                                    totalRealOrdersCount++;

                                    if (oData['status'] == 'completed') {
                                      completedOrdersCount++;
                                      totalOrderSum +=
                                          getOrderTotalPrice(oData);
                                      totalBonusesUsed +=
                                          getOrderBonusesUsed(oData);
                                      totalPaidCash += getOrderPaidCash(oData);
                                      final double d = getOrderDebt(oData);
                                      if (d > 0) {
                                        totalDebt += d;
                                        debtOrders.add(o);
                                      }
                                    }
                                  }

                                  final double averageCheck =
                                      completedOrdersCount > 0
                                          ? (totalOrderSum /
                                              completedOrdersCount)
                                          : 0;

                                  // Последний визит = наиболее свежая дата из last_active/last_seen и последнего заказа
                                  Timestamp? lastVisitTs = lastActive;
                                  String lastVisitSource =
                                      lastActive != null ? 'Активность' : '';
                                  if (latestOrderTs != null &&
                                      (lastVisitTs == null ||
                                          latestOrderTs.millisecondsSinceEpoch >=
                                              lastVisitTs
                                                  .millisecondsSinceEpoch)) {
                                    lastVisitTs = latestOrderTs;
                                    lastVisitSource = 'Последний заказ';
                                  }

                                  final clientSeasonality =
                                      buildClientSeasonalityAnalytics(orders);

                                  orders.sort((a, b) {
                                    final aTime = (a.data()
                                            as Map<String, dynamic>)[
                                        'created_at'] as Timestamp?;
                                    final bTime = (b.data()
                                            as Map<String, dynamic>)[
                                        'created_at'] as Timestamp?;
                                    if (aTime == null && bTime == null) {
                                      return 0;
                                    }
                                    if (aTime == null) return 1;
                                    if (bTime == null) return -1;
                                    return bTime.compareTo(aTime);
                                  });

                                  return Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      // Заголовок блока LTV
                                      Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.spaceBetween,
                                        children: [
                                          Text(
                                            'АНАЛИТИКА КЛИЕНТА (LTV)',
                                            style: TextStyle(
                                              fontSize: 12.5,
                                              fontWeight: FontWeight.bold,
                                              color: c.textSecondary,
                                              letterSpacing: 1.0,
                                            ),
                                          ),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 9,
                                              vertical: 3,
                                            ),
                                            decoration: BoxDecoration(
                                              color: c.accent.withOpacity(
                                                isDark ? 0.16 : 0.10,
                                              ),
                                              borderRadius:
                                                  BorderRadius.circular(12),
                                              border: Border.all(
                                                color:
                                                    c.accent.withOpacity(0.35),
                                              ),
                                            ),
                                            child: Text(
                                              'Бонусы: $currentBonuses Б',
                                              style: TextStyle(
                                                fontSize: 11.5,
                                                fontWeight: FontWeight.w700,
                                                color: c.accentText,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 10),

                                      // Сетка 6 метрик LTV (3 строки x 2 колонки)
                                      IntrinsicHeight(
                                        child: Row(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.stretch,
                                          children: [
                                            Expanded(
                                              child: _buildLtvTile(
                                                context: context,
                                                icon: Icons
                                                    .account_balance_wallet_outlined,
                                                label: 'Всего принёс денег',
                                                value:
                                                    '${formatOrderAmount(totalPaidCash)} TMT',
                                                subtitle: totalBonusesUsed > 0
                                                    ? 'Заказов на ${formatOrderAmount(totalOrderSum)} TMT • бонусами ${formatOrderAmount(totalBonusesUsed)} Б'
                                                    : 'Фактическая оплата',
                                                accentColor: c.success,
                                              ),
                                            ),
                                            const SizedBox(width: 10),
                                            Expanded(
                                              child: _buildLtvTile(
                                                context: context,
                                                icon: Icons
                                                    .receipt_long_outlined,
                                                label: 'Средний чек',
                                                value:
                                                    '${formatOrderAmount(averageCheck)} TMT',
                                                subtitle: completedOrdersCount >
                                                        0
                                                    ? 'По $completedOrdersCount завершённым'
                                                    : 'Нет завершённых заказов',
                                                accentColor: c.accentText,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(height: 10),
                                      IntrinsicHeight(
                                        child: Row(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.stretch,
                                          children: [
                                            Expanded(
                                              child: _buildLtvTile(
                                                context: context,
                                                icon: Icons
                                                    .assignment_turned_in_outlined,
                                                label: 'Обращений',
                                                value:
                                                    '$completedOrdersCount / $totalRealOrdersCount',
                                                subtitle:
                                                    'Завершённых: $completedOrdersCount • Всего: $totalRealOrdersCount',
                                                accentColor: c.accent,
                                              ),
                                            ),
                                            const SizedBox(width: 10),
                                            Expanded(
                                              child: _buildLtvTile(
                                                context: context,
                                                icon: Icons.print_outlined,
                                                label:
                                                    'Цикл $_punchCycle-й заправки',
                                                value:
                                                    '$punchProgress / $_punchCycle',
                                                subtitle: isNextFree
                                                    ? 'Бесплатных: $completedPunchCycles • След. БЕСПЛАТНО!'
                                                    : 'Бесплатных уже было: $completedPunchCycles',
                                                accentColor: isNextFree
                                                    ? c.success
                                                    : c.warning,
                                                highlightBorder: isNextFree,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(height: 10),
                                      IntrinsicHeight(
                                        child: Row(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.stretch,
                                          children: [
                                            Expanded(
                                              child: _buildLtvTile(
                                                context: context,
                                                icon: totalDebt > 0
                                                    ? Icons
                                                        .warning_amber_rounded
                                                    : Icons
                                                        .verified_outlined,
                                                label: 'Текущий долг',
                                                value:
                                                    '${formatOrderAmount(totalDebt)} TMT',
                                                subtitle: totalDebt > 0
                                                    ? 'Незакрытых заказов: ${debtOrders.length}'
                                                    : 'Долгов нет',
                                                accentColor: totalDebt > 0
                                                    ? c.danger
                                                    : c.success,
                                                highlightBorder: totalDebt > 0,
                                              ),
                                            ),
                                            const SizedBox(width: 10),
                                            Expanded(
                                              child: _buildLtvTile(
                                                context: context,
                                                icon: Icons.schedule_rounded,
                                                label: 'Последний визит',
                                                value: _formatLastActive(
                                                  lastVisitTs,
                                                ),
                                                subtitle: lastVisitSource
                                                        .isNotEmpty
                                                    ? lastVisitSource
                                                    : 'Нет визитов и заказов',
                                                accentColor: c.textSecondary,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),

                                      // Компактная кнопка «Сезонность и частота» (локальный расчёт, 0 запросов)
                                      const SizedBox(height: 10),
                                      OutlinedButton(
                                        style: OutlinedButton.styleFrom(
                                          backgroundColor:
                                              clientSeasonality.followUpHint !=
                                                      null
                                                  ? c.warning.withOpacity(
                                                      isDark ? 0.14 : 0.08,
                                                    )
                                                  : c.surface,
                                          side: BorderSide(
                                            color:
                                                clientSeasonality.followUpHint !=
                                                        null
                                                    ? c.warning.withOpacity(0.6)
                                                    : c.border,
                                          ),
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 14,
                                            vertical: 11,
                                          ),
                                        ),
                                        onPressed: () =>
                                            _showClientSeasonalitySheet(
                                          analytics: clientSeasonality,
                                          clientName: name,
                                          clientPhone: phone,
                                          isOffline: isOffline,
                                        ),
                                        child: Row(
                                          children: [
                                            Icon(
                                              Icons.bar_chart_rounded,
                                              size: 19,
                                              color: clientSeasonality
                                                          .followUpHint !=
                                                      null
                                                  ? c.warning
                                                  : c.accentText,
                                            ),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: Text(
                                                clientSeasonality
                                                            .followUpHint !=
                                                        null
                                                    ? 'Сезонность и частота • Повод написать'
                                                    : 'Сезонность и частота',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 13.5,
                                                  fontWeight: FontWeight.w700,
                                                  color: c.textPrimary,
                                                ),
                                              ),
                                            ),
                                            if (clientSeasonality
                                                    .averageIntervalDays !=
                                                null) ...[
                                              Text(
                                                '~${clientSeasonality.averageIntervalDays!.round()} дн.',
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.w600,
                                                  color: c.textSecondary,
                                                ),
                                              ),
                                              const SizedBox(width: 4),
                                            ],
                                            Icon(
                                              Icons.chevron_right_rounded,
                                              size: 20,
                                              color: c.textSecondary,
                                            ),
                                          ],
                                        ),
                                      ),

                                      if (totalDebt > 0) ...[
                                        const SizedBox(height: 12),
                                        Container(
                                          padding: const EdgeInsets.all(14),
                                          decoration: BoxDecoration(
                                            color: c.danger.withOpacity(0.12),
                                            borderRadius:
                                                BorderRadius.circular(12),
                                            border: Border.all(
                                              color: c.danger,
                                              width: 1.5,
                                            ),
                                          ),
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.stretch,
                                            children: [
                                              Row(
                                                children: [
                                                  Icon(
                                                    Icons.money_off_csred,
                                                    color: c.danger,
                                                  ),
                                                  const SizedBox(width: 8),
                                                  Expanded(
                                                    child: Text(
                                                      'НЕЗАКРЫТЫЙ ДОЛГ: ${formatOrderAmount(totalDebt)} TMT',
                                                      style: TextStyle(
                                                        fontWeight:
                                                            FontWeight.w900,
                                                        fontSize: 15,
                                                        color: c.danger,
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                              if (_canManageDebts) ...[
                                                const SizedBox(height: 8),
                                                ...debtOrders.map((dDoc) {
                                                  final dData = dDoc.data()
                                                      as Map<String, dynamic>;
                                                  final dVal =
                                                      getOrderDebt(dData);
                                                  final dTitle = (dData[
                                                              'problem'] ??
                                                          dData[
                                                              'device_type'] ??
                                                          'Заказ')
                                                      .toString();
                                                  return Padding(
                                                    padding:
                                                        const EdgeInsets.only(
                                                      top: 6,
                                                    ),
                                                    child: Row(
                                                      children: [
                                                        Expanded(
                                                          child: Text(
                                                            '$dTitle — ${formatOrderAmount(dVal)} TMT',
                                                            maxLines: 1,
                                                            overflow:
                                                                TextOverflow
                                                                    .ellipsis,
                                                            style: TextStyle(
                                                              fontSize: 13,
                                                              fontWeight:
                                                                  FontWeight
                                                                      .w600,
                                                              color:
                                                                  c.textPrimary,
                                                            ),
                                                          ),
                                                        ),
                                                        const SizedBox(
                                                          width: 8,
                                                        ),
                                                        ElevatedButton(
                                                          style: ElevatedButton
                                                              .styleFrom(
                                                            backgroundColor:
                                                                c.success,
                                                            foregroundColor:
                                                                Colors.white,
                                                            padding:
                                                                const EdgeInsets
                                                                    .symmetric(
                                                              horizontal: 10,
                                                              vertical: 6,
                                                            ),
                                                            minimumSize:
                                                                Size.zero,
                                                          ),
                                                          onPressed: () =>
                                                              showPayDebtDialog(
                                                            context: context,
                                                            orderId: dDoc.id,
                                                            orderData: dData,
                                                            staffPhone:
                                                                _myPhone,
                                                            staffName: _myName,
                                                            staffRole: _myRole,
                                                            staffPermissions:
                                                                _myPermissions,
                                                          ),
                                                          child: const Text(
                                                            'Оплатил долг',
                                                            style: TextStyle(
                                                              fontSize: 11,
                                                              fontWeight:
                                                                  FontWeight
                                                                      .bold,
                                                            ),
                                                          ),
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

                                      const SizedBox(height: 20),

                                      // --- БЛОК УПРАВЛЕНИЯ PUNCH-КАРТОЙ ---
                                      Card(
                                        elevation: isNextFree ? 2 : 0,
                                        color: c.surface,
                                        shape: RoundedRectangleBorder(
                                          borderRadius: BorderRadius.circular(
                                            AppTheme.radiusCard,
                                          ),
                                          side: BorderSide(
                                            color: isNextFree
                                                ? c.success
                                                : c.border,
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
                                                    MainAxisAlignment
                                                        .spaceBetween,
                                                children: [
                                                  Expanded(
                                                    child: Row(
                                                      children: [
                                                        Icon(
                                                          Icons.print,
                                                          color: isNextFree
                                                              ? c.success
                                                              : c.warning,
                                                        ),
                                                        const SizedBox(
                                                          width: 12,
                                                        ),
                                                        Expanded(
                                                          child: Column(
                                                            crossAxisAlignment:
                                                                CrossAxisAlignment
                                                                    .start,
                                                            children: [
                                                              Text(
                                                                'Карта заправок',
                                                                style:
                                                                    TextStyle(
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .bold,
                                                                  fontSize: 16,
                                                                  color: c
                                                                      .textPrimary,
                                                                ),
                                                              ),
                                                              const SizedBox(
                                                                height: 2,
                                                              ),
                                                              Text(
                                                                'На круге: $punchProgress/$_punchCycle • Всего: $currentRefills шт. • Бесплатных: $completedPunchCycles',
                                                                style:
                                                                    TextStyle(
                                                                  fontSize: 12,
                                                                  color: c
                                                                      .textSecondary,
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
                                                        color: c.surfaceSubtle,
                                                        borderRadius:
                                                            BorderRadius
                                                                .circular(20),
                                                        border: Border.all(
                                                          color: c.border,
                                                        ),
                                                      ),
                                                      child: Row(
                                                        mainAxisSize:
                                                            MainAxisSize.min,
                                                        children: [
                                                          IconButton(
                                                            tooltip:
                                                                '-1 заправка',
                                                            icon: Icon(
                                                              Icons.remove,
                                                              color: c.danger,
                                                            ),
                                                            onPressed:
                                                                currentRefills >
                                                                        0
                                                                    ? () =>
                                                                        _updateCartridgeRefills(
                                                                          -1,
                                                                        )
                                                                    : null,
                                                          ),
                                                          Text(
                                                            '$currentRefills',
                                                            style: TextStyle(
                                                              fontWeight:
                                                                  FontWeight
                                                                      .bold,
                                                              fontSize: 16,
                                                              color:
                                                                  c.textPrimary,
                                                            ),
                                                          ),
                                                          IconButton(
                                                            tooltip:
                                                                '+1 заправка',
                                                            icon: Icon(
                                                              Icons.add,
                                                              color: c.success,
                                                            ),
                                                            onPressed: () =>
                                                                _updateCartridgeRefills(
                                                              1,
                                                            ),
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
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                    horizontal: 10,
                                                    vertical: 8,
                                                  ),
                                                  decoration: BoxDecoration(
                                                    color: c.success,
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                      8,
                                                    ),
                                                  ),
                                                  child: const Row(
                                                    children: [
                                                      Icon(
                                                        Icons.card_giftcard,
                                                        color: Colors.white,
                                                        size: 18,
                                                      ),
                                                      SizedBox(width: 8),
                                                      Expanded(
                                                        child: Text(
                                                          'Следующая заправка — БЕСПЛАТНО!',
                                                          style: TextStyle(
                                                            color: Colors.white,
                                                            fontWeight:
                                                                FontWeight.bold,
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
                                      ),

                                      const SizedBox(height: 24),

                                      // --- БЛОК СЛУЖЕБНЫХ ЗАМЕТОК ---
                                      Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.spaceBetween,
                                        children: [
                                          Text(
                                            'СЛУЖЕБНЫЕ ЗАМЕТКИ',
                                            style: TextStyle(
                                              fontSize: 12.5,
                                              fontWeight: FontWeight.bold,
                                              color: c.textSecondary,
                                              letterSpacing: 1.0,
                                            ),
                                          ),
                                          TextButton.icon(
                                            onPressed: _showAddCommentDialog,
                                            icon: const Icon(
                                              Icons.add_comment,
                                              size: 18,
                                            ),
                                            label: const Text('Оценить'),
                                          ),
                                        ],
                                      ),

                                      if (commentDocs.isEmpty)
                                        Padding(
                                          padding: const EdgeInsets.all(12.0),
                                          child: Text(
                                            'Пока нет комментариев о клиенте.',
                                            style: TextStyle(
                                              color: c.textSecondary,
                                              fontStyle: FontStyle.italic,
                                            ),
                                          ),
                                        )
                                      else
                                        ListView.builder(
                                          shrinkWrap: true,
                                          physics:
                                              const NeverScrollableScrollPhysics(),
                                          itemCount: commentDocs.length,
                                          itemBuilder: (context, index) {
                                            final commentData =
                                                commentDocs[index].data()
                                                    as Map<String, dynamic>;
                                            final stars =
                                                ((commentData['stars'] ?? 5)
                                                        as num)
                                                    .toInt();
                                            final text =
                                                (commentData['text'] ?? '')
                                                    .toString();
                                            final author =
                                                (commentData['author'] ??
                                                        'Админ')
                                                    .toString();

                                            String dateStr = '';
                                            if (commentData['created_at']
                                                is Timestamp) {
                                              final dt = (commentData[
                                                      'created_at']
                                                  as Timestamp)
                                                  .toDate();
                                              dateStr = DateFormat(
                                                'dd.MM.yy HH:mm',
                                              ).format(dt);
                                            }

                                            final Color badgeColor = stars >= 4
                                                ? c.success
                                                : (stars >= 3
                                                    ? c.warning
                                                    : c.danger);

                                            return Card(
                                              elevation: 0,
                                              color: c.surface,
                                              margin: const EdgeInsets.only(
                                                bottom: 8,
                                              ),
                                              shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(8),
                                                side: BorderSide(
                                                  color: c.border,
                                                ),
                                              ),
                                              child: ListTile(
                                                leading: Container(
                                                  padding:
                                                      const EdgeInsets.all(8),
                                                  decoration: BoxDecoration(
                                                    color: badgeColor
                                                        .withOpacity(0.14),
                                                    shape: BoxShape.circle,
                                                  ),
                                                  child: Text(
                                                    stars.toString(),
                                                    style: TextStyle(
                                                      fontWeight:
                                                          FontWeight.bold,
                                                      color: badgeColor,
                                                    ),
                                                  ),
                                                ),
                                                title: Text(
                                                  text,
                                                  style: TextStyle(
                                                    fontSize: 14,
                                                    color: c.textPrimary,
                                                  ),
                                                ),
                                                subtitle: Text(
                                                  '$author • $dateStr',
                                                  style: TextStyle(
                                                    fontSize: 11,
                                                    color: c.textSecondary,
                                                  ),
                                                ),
                                              ),
                                            );
                                          },
                                        ),

                                      const SizedBox(height: 24),

                                      // --- ИСТОРИЯ ЗАКАЗОВ ---
                                      Text(
                                        'ИСТОРИЯ ЗАКАЗОВ (${orders.length})',
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.bold,
                                          color: c.textSecondary,
                                          letterSpacing: 1.0,
                                        ),
                                      ),
                                      const SizedBox(height: 8),

                                      if (orders.isEmpty)
                                        Text(
                                          'Нет истории заказов',
                                          style: TextStyle(
                                            color: c.textSecondary,
                                          ),
                                        )
                                      else
                                        ListView.builder(
                                          shrinkWrap: true,
                                          physics:
                                              const NeverScrollableScrollPhysics(),
                                          itemCount: orders.length,
                                          itemBuilder: (context, i) {
                                            final oDoc = orders[i];
                                            final oData = oDoc.data()
                                                as Map<String, dynamic>;
                                            final oStatus =
                                                (oData['status'] ?? 'unknown')
                                                    .toString();
                                            final bool isDelayedParent =
                                                isOrderJustDelayed(oData);
                                            final bool isStore =
                                                oData['is_from_store'] == true;

                                            final double orderTotal =
                                                getOrderTotalPrice(oData);
                                            final double orderPaid =
                                                getOrderPaidCash(oData);
                                            final double orderBonuses =
                                                getOrderBonusesUsed(oData);
                                            final double orderDebt =
                                                getOrderDebt(oData);

                                            Color sColor = c.textSecondary;
                                            if (isDelayedParent) {
                                              sColor = c.warning;
                                            } else if (oStatus == 'new' ||
                                                oStatus ==
                                                    'awaiting_approval') {
                                              sColor = c.accentText;
                                            } else if (oStatus ==
                                                'in_progress') {
                                              sColor = c.warning;
                                            } else if (oStatus == 'completed') {
                                              sColor = c.success;
                                            } else if (oStatus == 'canceled') {
                                              sColor = c.danger;
                                            }

                                            final String orderNum =
                                                _formatOrderNumber(
                                              oDoc.id,
                                              oData,
                                            );
                                            final String statusLabel =
                                                _orderStatusLabel(
                                              oStatus,
                                              isDelayedParent,
                                            );
                                            final String titleText = isStore
                                                ? 'Заказ из магазина ($orderNum)'
                                                : '${(oData['device_type'] ?? 'Заказ').toString()} • $orderNum';

                                            final String amountText;
                                            if (isDelayedParent) {
                                              amountText = 'Перенесён';
                                            } else if (oStatus == 'completed') {
                                              if (orderTotal > 0 &&
                                                  orderBonuses > 0) {
                                                amountText =
                                                    '${formatOrderAmount(orderPaid)} TMT + ${formatOrderAmount(orderBonuses)} Б';
                                              } else {
                                                amountText =
                                                    '${formatOrderAmount(orderTotal)} TMT';
                                              }
                                            } else if (orderTotal > 0) {
                                              amountText =
                                                  '${formatOrderAmount(orderTotal)} TMT';
                                            } else {
                                              amountText = statusLabel;
                                            }

                                            final ts = (oData['completed_at'] ??
                                                    oData['created_at'])
                                                as Timestamp?;
                                            final dateLabel = ts != null
                                                ? DateFormat('dd.MM.yy')
                                                    .format(ts.toDate())
                                                : '';

                                            return Card(
                                              color: c.surface,
                                              elevation: 0,
                                              margin: const EdgeInsets.only(
                                                bottom: 8,
                                              ),
                                              shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(
                                                  AppTheme.radiusCard,
                                                ),
                                                side: BorderSide(
                                                  color: orderDebt > 0
                                                      ? c.danger
                                                          .withOpacity(0.55)
                                                      : c.border,
                                                ),
                                              ),
                                              child: InkWell(
                                                onTap: () {
                                                  Navigator.push(
                                                    context,
                                                    MaterialPageRoute(
                                                      builder: (_) =>
                                                          OrderDetailsScreen(
                                                        orderId: oDoc.id,
                                                        orderData: oData,
                                                        fromProfile: true,
                                                      ),
                                                    ),
                                                  );
                                                },
                                                borderRadius:
                                                    BorderRadius.circular(
                                                  AppTheme.radiusCard,
                                                ),
                                                child: ListTile(
                                                  leading: Icon(
                                                    isStore
                                                        ? Icons
                                                            .local_mall_outlined
                                                        : Icons
                                                            .build_circle_outlined,
                                                    color: sColor,
                                                  ),
                                                  title: Text(
                                                    titleText,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                      fontWeight:
                                                          FontWeight.w700,
                                                      color: c.textPrimary,
                                                    ),
                                                  ),
                                                  subtitle: Text(
                                                    '${(oData['problem'] ?? statusLabel).toString()}${dateLabel.isNotEmpty ? ' • $dateLabel' : ''}',
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                      color: c.textSecondary,
                                                    ),
                                                  ),
                                                  trailing: Row(
                                                    mainAxisSize:
                                                        MainAxisSize.min,
                                                    children: [
                                                      Column(
                                                        mainAxisAlignment:
                                                            MainAxisAlignment
                                                                .center,
                                                        crossAxisAlignment:
                                                            CrossAxisAlignment
                                                                .end,
                                                        children: [
                                                          Text(
                                                            amountText,
                                                            style: AppTheme
                                                                .displayStyle(
                                                              fontSize: 13.5,
                                                              fontWeight:
                                                                  FontWeight
                                                                      .w800,
                                                              color: isDelayedParent
                                                                  ? c.warning
                                                                  : (oStatus ==
                                                                          'canceled'
                                                                      ? c.danger
                                                                      : c.success),
                                                            ),
                                                          ),
                                                          if (orderDebt > 0)
                                                            Text(
                                                              'Долг ${formatOrderAmount(orderDebt)} TMT',
                                                              style: TextStyle(
                                                                fontSize: 11,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w700,
                                                                color: c.danger,
                                                              ),
                                                            ),
                                                        ],
                                                      ),
                                                      const SizedBox(width: 4),
                                                      Icon(
                                                        Icons
                                                            .chevron_right_rounded,
                                                        color: c.textSecondary,
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              ),
                                            );
                                          },
                                        ),
                                    ],
                                  );
                                },
                              ),
                              const SizedBox(height: 36),
                            ],
                          ),
                        ),
                      ),
                    ],
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }
}
