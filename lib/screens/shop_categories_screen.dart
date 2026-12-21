import '../widgets/responsive_layout.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

/// Управление динамическими категориями магазина (`shop_categories`).
/// Поддерживает корневые категории и 1 уровень подкатегорий (`parent_id`), а также `sort_order`.
class ShopCategoriesScreen extends StatefulWidget {
  const ShopCategoriesScreen({super.key});

  @override
  State<ShopCategoriesScreen> createState() => _ShopCategoriesScreenState();
}

class _ShopCategoriesScreenState extends State<ShopCategoriesScreen> {
  Future<void> _showCategoryDialog({
    DocumentSnapshot? existing,
    required List<QueryDocumentSnapshot> rootCategories,
    String? initialParentId,
  }) async {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final existingData = existing?.data() as Map<String, dynamic>?;
    final nameCtrl = TextEditingController(
      text: (existingData?['name'] ?? '').toString(),
    );
    final sortCtrl = TextEditingController(
      text: ((existingData?['sort_order'] ?? 0) as num).toInt().toString(),
    );
    String? parentId = existing != null
        ? (existingData?['parent_id']?.toString().trim().isNotEmpty == true
            ? existingData!['parent_id'].toString().trim()
            : null)
        : initialParentId;

    // Не позволяем выбрать самого себя родителем
    final selectableParents = rootCategories
        .where((c) => existing == null || c.id != existing.id)
        .toList();
    if (parentId != null && !selectableParents.any((c) => c.id == parentId)) {
      parentId = null;
    }

    bool isSaving = false;

    await showDialog(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (sheetCtx, setDialogState) {
          return AlertDialog(
            backgroundColor: Theme.of(context).cardColor,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: Text(
              existing == null
                  ? 'Новая категория'
                  : 'Редактировать категорию',
              style: TextStyle(
                fontWeight: FontWeight.bold,
                color: isDark ? Colors.white : Colors.black87,
              ),
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: nameCtrl,
                    autofocus: true,
                    style: TextStyle(
                        color: isDark ? Colors.white : Colors.black87),
                    decoration: const InputDecoration(
                      labelText: 'Название категории *',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String?>(
                    value: parentId,
                    dropdownColor: Theme.of(context).cardColor,
                    style: TextStyle(
                        color: isDark ? Colors.white : Colors.black87),
                    decoration: const InputDecoration(
                      labelText: 'Родительская категория (опционально)',
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      const DropdownMenuItem<String?>(
                        value: null,
                        child: Text('— Корневая категория —'),
                      ),
                      ...selectableParents.map((c) {
                        final cName =
                            ((c.data() as Map<String, dynamic>)['name'] ?? '')
                                .toString();
                        return DropdownMenuItem<String?>(
                          value: c.id,
                          child: Text(cName),
                        );
                      }),
                    ],
                    onChanged: (val) => setDialogState(() => parentId = val),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: sortCtrl,
                    keyboardType: TextInputType.number,
                    style: TextStyle(
                        color: isDark ? Colors.white : Colors.black87),
                    decoration: const InputDecoration(
                      labelText: 'Порядок сортировки (меньше — выше)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: isSaving ? null : () => Navigator.pop(dialogCtx),
                child: const Text('Отмена', style: TextStyle(color: Colors.grey)),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.blueGrey[800],
                  foregroundColor: Colors.white,
                ),
                onPressed: isSaving
                    ? null
                    : () async {
                        final name = nameCtrl.text.trim();
                        if (name.isEmpty) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Введите название категории'),
                              backgroundColor: Colors.red,
                            ),
                          );
                          return;
                        }
                        final sortOrder =
                            int.tryParse(sortCtrl.text.trim()) ?? 0;

                        setDialogState(() => isSaving = true);
                        try {
                          final payload = <String, dynamic>{
                            'name': name,
                            'parent_id': parentId,
                            'sort_order': sortOrder,
                            'updated_at': FieldValue.serverTimestamp(),
                          };

                          if (existing == null) {
                            payload['created_at'] =
                                FieldValue.serverTimestamp();
                            await FirebaseFirestore.instance
                                .collection('shop_categories')
                                .add(payload);
                          } else {
                            await existing.reference.update(payload);
                          }

                          if (dialogCtx.mounted) Navigator.pop(dialogCtx);
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(existing == null
                                    ? 'Категория добавлена'
                                    : 'Категория обновлена'),
                                backgroundColor: Colors.green,
                              ),
                            );
                          }
                        } catch (e) {
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text('Ошибка: $e'),
                                backgroundColor: Colors.red,
                              ),
                            );
                          }
                        } finally {
                          if (dialogCtx.mounted) {
                            setDialogState(() => isSaving = false);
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
                    : Text(existing == null ? 'Добавить' : 'Сохранить'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _confirmDeleteCategory(
    DocumentSnapshot doc,
    List<QueryDocumentSnapshot> allDocs,
  ) async {
    final data = doc.data() as Map<String, dynamic>;
    final name = (data['name'] ?? '').toString();
    final children = allDocs
        .where((d) =>
            ((d.data() as Map<String, dynamic>)['parent_id'] ?? '')
                .toString() ==
            doc.id)
        .toList();

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Удалить категорию?',
            style: TextStyle(fontWeight: FontWeight.bold, color: Colors.red)),
        content: Text(
          children.isNotEmpty
              ? 'Удалить категорию «$name» и её подкатегории (${children.length} шт.)? Товары останутся в базе, просто без этой категории.'
              : 'Удалить категорию «$name»? Товары останутся в базе.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена', style: TextStyle(color: Colors.grey)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child:
                const Text('Удалить', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    try {
      final batch = FirebaseFirestore.instance.batch();
      batch.delete(doc.reference);
      for (final child in children) {
        batch.delete(child.reference);
      }
      await batch.commit();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Категория «$name» удалена'),
            backgroundColor: Colors.orange[800],
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка удаления: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  int _compareCats(QueryDocumentSnapshot a, QueryDocumentSnapshot b) {
    final aMap = a.data() as Map<String, dynamic>;
    final bMap = b.data() as Map<String, dynamic>;
    final aSort = ((aMap['sort_order'] ?? 0) as num).toInt();
    final bSort = ((bMap['sort_order'] ?? 0) as num).toInt();
    if (aSort != bSort) return aSort.compareTo(bSort);
    final aName = (aMap['name'] ?? '').toString().toLowerCase();
    final bName = (bMap['name'] ?? '').toString().toLowerCase();
    return aName.compareTo(bName);
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return StreamBuilder<QuerySnapshot>(
      stream: FirebaseFirestore.instance
          .collection('shop_categories')
          .snapshots(),
      builder: (context, snapshot) {
        final allDocs = snapshot.data?.docs.toList() ?? [];
        final rootDocs = allDocs.where((d) {
          final pid =
              ((d.data() as Map<String, dynamic>)['parent_id'] ?? '')
                  .toString()
                  .trim();
          return pid.isEmpty;
        }).toList()
          ..sort(_compareCats);

        return Scaffold(
          backgroundColor: Theme.of(context).scaffoldBackgroundColor,
          appBar: AppBar(
            backgroundColor: isDark ? Colors.grey[900] : Colors.blueGrey[900],
            foregroundColor: Colors.white,
            title: const Text('Категории магазина',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          ),
          floatingActionButton: FloatingActionButton.extended(
            onPressed: () =>
                _showCategoryDialog(rootCategories: rootDocs),
            backgroundColor: Colors.blueGrey[800],
            icon: const Icon(Icons.add, color: Colors.white),
            label: const Text('Добавить',
                style: TextStyle(
                    color: Colors.white, fontWeight: FontWeight.bold)),
          ),
          body: ResponsiveBody(
        preset: ResponsivePreset.list,
        child: snapshot.connectionState == ConnectionState.waiting
              ? const Center(child: CircularProgressIndicator())
              : allDocs.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.category_outlined,
                                size: 64, color: Colors.grey[400]),
                            const SizedBox(height: 12),
                            Text(
                              'Категорий пока нет',
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                                color: isDark
                                    ? Colors.white70
                                    : Colors.blueGrey[600],
                              ),
                            ),
                            const SizedBox(height: 6),
                            const Text(
                              'Создайте корневые категории (например, «Смартфоны», «Ноутбуки», «Аксессуары») и при желании добавьте подкатегории.',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: Colors.grey),
                            ),
                          ],
                        ),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.fromLTRB(12, 12, 12, 90),
                      itemCount: rootDocs.length,
                      itemBuilder: (context, index) {
                        final root = rootDocs[index];
                        final rootData = root.data() as Map<String, dynamic>;
                        final rootName = (rootData['name'] ?? '').toString();
                        final rootSort =
                            ((rootData['sort_order'] ?? 0) as num).toInt();

                        final subs = allDocs.where((d) {
                          final pid = ((d.data()
                                      as Map<String, dynamic>)['parent_id'] ??
                                  '')
                              .toString()
                              .trim();
                          return pid == root.id;
                        }).toList()
                          ..sort(_compareCats);

                        return Card(
                          color: Theme.of(context).cardColor,
                          margin: const EdgeInsets.only(bottom: 10),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                            side: BorderSide(
                              color: isDark
                                  ? Colors.grey[800]!
                                  : Colors.grey.shade200,
                            ),
                          ),
                          child: Column(
                            children: [
                              ListTile(
                                leading: CircleAvatar(
                                  backgroundColor:
                                      Colors.blueGrey.withOpacity(0.15),
                                  child: const Icon(Icons.folder_outlined,
                                      color: Colors.blueGrey),
                                ),
                                title: Text(
                                  rootName,
                                  style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    color: isDark
                                        ? Colors.white
                                        : Colors.black87,
                                  ),
                                ),
                                subtitle: Text(
                                  'Порядок: $rootSort${subs.isNotEmpty ? ' • Подкатегорий: ${subs.length}' : ''}',
                                  style: const TextStyle(fontSize: 12),
                                ),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                      tooltip: 'Добавить подкатегорию',
                                      icon: const Icon(
                                        Icons.create_new_folder_outlined,
                                        color: Colors.teal,
                                        size: 20,
                                      ),
                                      onPressed: () => _showCategoryDialog(
                                        rootCategories: rootDocs,
                                        initialParentId: root.id,
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: 'Переименовать',
                                      icon: Icon(Icons.edit,
                                          color: Colors.blue[600], size: 20),
                                      onPressed: () => _showCategoryDialog(
                                        existing: root,
                                        rootCategories: rootDocs,
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: 'Удалить',
                                      icon: const Icon(Icons.delete_outline,
                                          color: Colors.red, size: 20),
                                      onPressed: () => _confirmDeleteCategory(
                                          root, allDocs),
                                    ),
                                  ],
                                ),
                              ),
                              if (subs.isNotEmpty)
                                Divider(
                                  height: 1,
                                  color: isDark
                                      ? Colors.grey[800]
                                      : Colors.grey[200],
                                ),
                              ...subs.map((sub) {
                                final sData =
                                    sub.data() as Map<String, dynamic>;
                                final sName = (sData['name'] ?? '').toString();
                                final sSort =
                                    ((sData['sort_order'] ?? 0) as num).toInt();
                                return ListTile(
                                  dense: true,
                                  contentPadding: const EdgeInsets.only(
                                      left: 44, right: 8),
                                  leading: const Icon(
                                    Icons.subdirectory_arrow_right,
                                    size: 18,
                                    color: Colors.grey,
                                  ),
                                  title: Text(
                                    sName,
                                    style: TextStyle(
                                      fontWeight: FontWeight.w600,
                                      color: isDark
                                          ? Colors.white70
                                          : Colors.black87,
                                    ),
                                  ),
                                  subtitle: Text('Порядок: $sSort',
                                      style: const TextStyle(fontSize: 11)),
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      IconButton(
                                        tooltip: 'Переименовать',
                                        icon: Icon(Icons.edit,
                                            color: Colors.blue[400], size: 18),
                                        onPressed: () => _showCategoryDialog(
                                          existing: sub,
                                          rootCategories: rootDocs,
                                        ),
                                      ),
                                      IconButton(
                                        tooltip: 'Удалить',
                                        icon: const Icon(Icons.delete_outline,
                                            color: Colors.redAccent, size: 18),
                                        onPressed: () => _confirmDeleteCategory(
                                            sub, allDocs),
                                      ),
                                    ],
                                  ),
                                );
                              }),
                            ],
                          ),
                        );
                      },
                    ),
      ),
        );
      },
    );
  }
}
