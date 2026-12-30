import '../theme/app_theme.dart';
import '../utils/phone_helper.dart';
import '../widgets/responsive_layout.dart';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

class ReviewsManagementScreen extends StatefulWidget {
  const ReviewsManagementScreen({super.key});

  @override
  State<ReviewsManagementScreen> createState() =>
      _ReviewsManagementScreenState();
}

class _ReviewsManagementScreenState extends State<ReviewsManagementScreen> {
  late final Stream<QuerySnapshot> _pendingReviewsStream;
  late final Stream<QuerySnapshot> _approvedReviewsStream;
  String _myName = 'Администрация';

  @override
  void initState() {
    super.initState();
    final reviewsCol = FirebaseFirestore.instance.collection('reviews');
    _pendingReviewsStream =
        reviewsCol.where('is_approved', isEqualTo: false).snapshots();
    _approvedReviewsStream =
        reviewsCol.where('is_approved', isEqualTo: true).snapshots();
    _loadCurrentAuthorName();
  }

  Future<void> _loadCurrentAuthorName() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final rawPhone = (prefs.getString('employee_phone') ?? '').trim();
      final phone = normalizeTmPhone(rawPhone) ?? rawPhone;
      if (phone.isEmpty) return;
      final doc = await FirebaseFirestore.instance
          .collection('employees')
          .doc(phone)
          .get();
      final name = (doc.data()?['name'] ?? '').toString().trim();
      if (mounted && name.isNotEmpty) {
        setState(() => _myName = name);
      }
    } catch (_) {}
  }

  void _approveReview(BuildContext context, String docId) async {
    await FirebaseFirestore.instance.collection('reviews').doc(docId).update({
      'is_approved': true,
      'needs_edit': FieldValue.delete(),
      'admin_message': FieldValue.delete(),
    });
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Отзыв опубликован!'),
          backgroundColor: Colors.green,
        ),
      );
    }
  }

  Future<void> _showReplyDialog(
    BuildContext context,
    String docId,
    String existingReply,
  ) async {
    final ctrl = TextEditingController(text: existingReply);
    bool isSaving = false;
    String? errorText;

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => SafeArea(
        child: StatefulBuilder(
          builder: (dialogCtx, setDlgState) {
            final c = dialogCtx.appColors;
            return AlertDialog(
              title: Text(
                existingReply.isEmpty
                    ? 'Ответить на отзыв'
                    : 'Изменить ответ',
                style: AppTheme.displayStyle(
                  fontSize: 17.5,
                  fontWeight: FontWeight.w700,
                  color: c.textPrimary,
                ),
              ),
              content: SizedBox(
                width: 440,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      controller: ctrl,
                      autofocus: true,
                      minLines: 3,
                      maxLines: 6,
                      style: TextStyle(color: c.textPrimary),
                      onChanged: (_) {
                        if (errorText != null) {
                          setDlgState(() => errorText = null);
                        }
                      },
                      decoration: InputDecoration(
                        labelText: 'Ответ администрации',
                        hintText: 'Например: Спасибо за ваш отзыв! Будем рады помочь снова.',
                        alignLabelWithHint: true,
                        errorText: errorText,
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                if (existingReply.isNotEmpty)
                  TextButton(
                    onPressed: isSaving
                        ? null
                        : () async {
                            setDlgState(() => isSaving = true);
                            try {
                              await FirebaseFirestore.instance
                                  .collection('reviews')
                                  .doc(docId)
                                  .update({
                                'admin_reply': FieldValue.delete(),
                                'admin_reply_at': FieldValue.delete(),
                                'admin_reply_by': FieldValue.delete(),
                              });
                              if (ctx.mounted) Navigator.pop(ctx);
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('Ответ удалён')),
                                );
                              }
                            } catch (e) {
                              setDlgState(() {
                                isSaving = false;
                                errorText = 'Ошибка удаления: $e';
                              });
                            }
                          },
                    child: Text(
                      'Удалить ответ',
                      style: TextStyle(color: c.danger),
                    ),
                  ),
                TextButton(
                  onPressed: isSaving ? null : () => Navigator.pop(ctx),
                  child: Text('Отмена', style: TextStyle(color: c.textSecondary)),
                ),
                ElevatedButton(
                  onPressed: isSaving
                      ? null
                      : () async {
                          final trimmed = ctrl.text.trim();
                          if (trimmed.isEmpty) {
                            setDlgState(
                              () => errorText = 'Введите текст ответа',
                            );
                            return;
                          }
                          setDlgState(() => isSaving = true);
                          try {
                            await FirebaseFirestore.instance
                                .collection('reviews')
                                .doc(docId)
                                .update({
                              'admin_reply': trimmed,
                              'admin_reply_at': FieldValue.serverTimestamp(),
                              'admin_reply_by': _myName,
                            });
                            if (ctx.mounted) Navigator.pop(ctx);
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text('Ответ сохранён'),
                                  backgroundColor: Colors.green,
                                ),
                              );
                            }
                          } catch (e) {
                            setDlgState(() {
                              isSaving = false;
                              errorText = 'Не удалось сохранить: $e';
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
            );
          },
        ),
      ),
    );

    Future.delayed(const Duration(milliseconds: 300), ctrl.dispose);
  }

  void _deleteReview(BuildContext context, String docId) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Удаление'),
        content: const Text('Точно удалить этот отзыв навсегда?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Удалить', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );

    if (confirm == true) {
      await FirebaseFirestore.instance.collection('reviews').doc(docId).delete();
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Отзыв удален.')),
        );
      }
    }
  }

  Widget _buildReviewsList(BuildContext context, bool isApproved) {
    final c = context.appColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return StreamBuilder<QuerySnapshot>(
      stream: isApproved ? _approvedReviewsStream : _pendingReviewsStream,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
          return Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  isApproved
                      ? Icons.verified_outlined
                      : Icons.hourglass_empty_rounded,
                  size: 64,
                  color: c.textSecondary.withOpacity(0.5),
                ),
                const SizedBox(height: 16),
                Text(
                  isApproved
                      ? 'Нет опубликованных отзывов'
                      : 'Новых отзывов нет',
                  style: TextStyle(color: c.textSecondary),
                ),
              ],
            ),
          );
        }

        var docs = snapshot.data!.docs.toList();
        docs.sort((a, b) {
          final aTime =
              (a.data() as Map<String, dynamic>)['created_at'] as Timestamp?;
          final bTime =
              (b.data() as Map<String, dynamic>)['created_at'] as Timestamp?;
          if (aTime == null || bTime == null) return 0;
          return bTime.compareTo(aTime);
        });

        return SafeArea(
          top: false,
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
            itemCount: docs.length,
            itemBuilder: (context, index) {
              final doc = docs[index];
              final data = doc.data() as Map<String, dynamic>;
              final rating = data['rating'] ?? 5;
              final text = (data['text'] ?? '').toString();
              final author = (data['author_name'] ?? 'Клиент').toString();
              final device = (data['device_type'] ?? '').toString();
              final adminReply = (data['admin_reply'] ?? '').toString().trim();
              final adminReplyBy =
                  (data['admin_reply_by'] ?? '').toString().trim();
              final Timestamp? adminReplyAt =
                  data['admin_reply_at'] is Timestamp
                      ? data['admin_reply_at'] as Timestamp
                      : null;
              final String replyDateLabel = adminReplyAt != null
                  ? DateFormat('dd.MM.yyyy HH:mm').format(adminReplyAt.toDate())
                  : '';

              return Card(
                margin: const EdgeInsets.only(bottom: 14),
                elevation: 0,
                color: c.surface,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppTheme.radiusCard),
                  side: BorderSide(
                    color: isApproved ? c.success.withOpacity(0.45) : c.border,
                    width: 1,
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(
                            child: Text(
                              author,
                              style: AppTheme.displayStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 16,
                                color: c.textPrimary,
                              ),
                            ),
                          ),
                          Row(
                            children: List.generate(
                              5,
                              (i) => Icon(
                                i < rating
                                    ? Icons.star_rounded
                                    : Icons.star_border_rounded,
                                color: c.warning,
                                size: 20,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        device,
                        style: TextStyle(color: c.textSecondary, fontSize: 13),
                      ),
                      Divider(height: 24, color: c.border),
                      Text(
                        text.isEmpty
                            ? 'Пользователь не оставил комментарий, только оценку.'
                            : text,
                        style: TextStyle(
                          fontStyle: text.isEmpty
                              ? FontStyle.italic
                              : FontStyle.normal,
                          color: text.isEmpty ? c.textSecondary : c.textPrimary,
                          fontSize: 15,
                        ),
                      ),
                      if (adminReply.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: c.accent.withOpacity(isDark ? 0.14 : 0.08),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: c.accent.withOpacity(0.35),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    Icons.reply_rounded,
                                    size: 16,
                                    color: c.accentText,
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      adminReplyBy.isNotEmpty
                                          ? 'Ответ администрации • $adminReplyBy'
                                          : 'Ответ администрации',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color: c.accentText,
                                      ),
                                    ),
                                  ),
                                  if (replyDateLabel.isNotEmpty)
                                    Text(
                                      replyDateLabel,
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: c.textSecondary,
                                      ),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              Text(
                                adminReply,
                                style: TextStyle(
                                  fontSize: 14,
                                  color: c.textPrimary,
                                  height: 1.35,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      const SizedBox(height: 14),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        alignment: WrapAlignment.end,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          IconButton(
                            onPressed: () => _deleteReview(context, doc.id),
                            icon: Icon(Icons.delete_outline, color: c.danger),
                            tooltip: 'Удалить',
                          ),
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: c.accentText,
                              side: BorderSide(
                                color: c.accent.withOpacity(0.55),
                              ),
                            ),
                            onPressed: () =>
                                _showReplyDialog(context, doc.id, adminReply),
                            icon: Icon(
                              adminReply.isEmpty
                                  ? Icons.reply_rounded
                                  : Icons.edit_outlined,
                              size: 18,
                            ),
                            label: Text(
                              adminReply.isEmpty
                                  ? 'Ответить'
                                  : 'Изменить ответ',
                            ),
                          ),
                          if (!isApproved)
                            ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: c.success,
                                foregroundColor: Colors.white,
                              ),
                              onPressed: () => _approveReview(context, doc.id),
                              icon: const Icon(Icons.check),
                              label: const Text('Одобрить'),
                            ),
                        ],
                      ),
                    ],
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
    final c = context.appColors;
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        backgroundColor: c.background,
        appBar: AppBar(
          title: const Text('Отзывы клиентов'),
          bottom: TabBar(
            labelColor: c.accentText,
            unselectedLabelColor: c.textSecondary,
            indicatorColor: c.accent,
            dividerColor: c.border,
            tabs: const [
              Tab(text: 'На проверке'),
              Tab(text: 'Опубликованы'),
            ],
          ),
        ),
        body: ResponsiveBody(
          preset: ResponsivePreset.list,
          child: TabBarView(
            children: [
              _buildReviewsList(context, false),
              _buildReviewsList(context, true),
            ],
          ),
        ),
      ),
    );
  }
}
