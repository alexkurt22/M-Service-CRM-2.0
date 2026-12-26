import '../theme/app_theme.dart';
import '../widgets/responsive_layout.dart';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

class ReviewsManagementScreen extends StatefulWidget {
  const ReviewsManagementScreen({super.key});

  @override
  State<ReviewsManagementScreen> createState() =>
      _ReviewsManagementScreenState();
}

class _ReviewsManagementScreenState extends State<ReviewsManagementScreen> {
  late final Stream<QuerySnapshot> _pendingReviewsStream;
  late final Stream<QuerySnapshot> _approvedReviewsStream;

  @override
  void initState() {
    super.initState();
    final reviewsCol = FirebaseFirestore.instance.collection('reviews');
    _pendingReviewsStream =
        reviewsCol.where('is_approved', isEqualTo: false).snapshots();
    _approvedReviewsStream =
        reviewsCol.where('is_approved', isEqualTo: true).snapshots();
  }

  void _approveReview(BuildContext context, String docId) async {
    await FirebaseFirestore.instance.collection('reviews').doc(docId).update({
      'is_approved': true,
      'needs_edit': FieldValue.delete(),
      'admin_message': FieldValue.delete(),
    });
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Отзыв опубликован!'), backgroundColor: Colors.green));
    }
  }

  void _deleteReview(BuildContext context, String docId) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Удаление'),
        content: const Text('Точно удалить этот отзыв навсегда?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Удалить', style: TextStyle(color: Colors.red))),
        ],
      ),
    );

    if (confirm == true) {
      await FirebaseFirestore.instance.collection('reviews').doc(docId).delete();
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Отзыв удален.')));
      }
    }
  }

  Widget _buildReviewsList(BuildContext context, bool isApproved) {
    final c = context.appColors;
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
                Icon(isApproved ? Icons.verified_outlined : Icons.hourglass_empty_rounded, size: 64, color: c.textSecondary.withOpacity(0.5)),
                const SizedBox(height: 16),
                Text(isApproved ? 'Нет опубликованных отзывов' : 'Новых отзывов нет', style: TextStyle(color: c.textSecondary)),
              ],
            ),
          );
        }

        var docs = snapshot.data!.docs.toList();
        docs.sort((a, b) {
          final aTime = (a.data() as Map<String, dynamic>)['created_at'] as Timestamp?;
          final bTime = (b.data() as Map<String, dynamic>)['created_at'] as Timestamp?;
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
              final text = data['text'] ?? '';
              final author = data['author_name'] ?? 'Клиент';
              final device = data['device_type'] ?? '';

              return Card(
                margin: const EdgeInsets.only(bottom: 14),
                elevation: 0,
                color: c.surface,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppTheme.radiusCard),
                  side: BorderSide(color: isApproved ? c.success.withOpacity(0.45) : c.border, width: 1),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(child: Text(author, style: AppTheme.displayStyle(fontWeight: FontWeight.w700, fontSize: 16, color: c.textPrimary))),
                          Row(children: List.generate(5, (i) => Icon(i < rating ? Icons.star_rounded : Icons.star_border_rounded, color: c.warning, size: 20))),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(device, style: TextStyle(color: c.textSecondary, fontSize: 13)),
                      Divider(height: 24, color: c.border),
                      Text(
                        text.isEmpty ? 'Пользователь не оставил комментарий, только оценку.' : text,
                        style: TextStyle(fontStyle: text.isEmpty ? FontStyle.italic : FontStyle.normal, color: text.isEmpty ? c.textSecondary : c.textPrimary, fontSize: 15),
                      ),
                      const SizedBox(height: 16),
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
                          if (!isApproved) ...[
                            ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(backgroundColor: c.success, foregroundColor: Colors.white),
                              onPressed: () => _approveReview(context, doc.id),
                              icon: const Icon(Icons.check),
                              label: const Text('Одобрить'),
                            )
                          ]
                        ],
                      )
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
