import '../theme/app_theme.dart';
import '../widgets/responsive_layout.dart';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

class CategoriesManagementScreen extends StatelessWidget {
  const CategoriesManagementScreen({super.key});

  static const String defaultCategoryName = 'Компьютерная техника';
  static const List<String> defaultSubCategories = [
    'Компьютер (ПК)',
    'Ноутбук',
    'Принтер / Картридж',
    'Монитор',
    'Комплектующие',
    'Другое',
  ];

  // Путь к единому справочнику категорий заявок в Firestore
  DocumentReference get _categoriesDoc =>
      FirebaseFirestore.instance.collection('settings').doc('categories_v2');

  // --- 1. ДОБАВИТЬ НОВОЕ НАПРАВЛЕНИЕ ---
  Future<void> _addDirection(BuildContext context) async {
    final controller = TextEditingController();
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Новое направление',
            style: TextStyle(
                fontWeight: FontWeight.bold,
                color: context.appColors.textPrimary)),
        content: TextField(
          controller: controller,
          style: TextStyle(color: context.appColors.textPrimary),
          decoration: const InputDecoration(
            hintText: 'Например: Ремонт принтеров',
          ),
          autofocus: true,
          textCapitalization: TextCapitalization.sentences,
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text('Отмена',
                  style: TextStyle(color: context.appColors.textSecondary))),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: context.appColors.accent,
                foregroundColor: Colors.white),
            onPressed: () async {
              final val = controller.text.trim();
              if (val.isNotEmpty) {
                await _categoriesDoc.set({val: []}, SetOptions(merge: true));
              }
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('Добавить'),
          ),
        ],
      ),
    );
    controller.dispose();
  }

  // --- 2. ДОБАВИТЬ ПОДКАТЕГОРИЮ В НАПРАВЛЕНИЕ ---
  Future<void> _addSubCategory(BuildContext context, String direction) async {
    final controller = TextEditingController();
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Новая подкатегория в\n"$direction"',
            style: TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 16,
                color: context.appColors.textPrimary)),
        content: TextField(
          controller: controller,
          style: TextStyle(color: context.appColors.textPrimary),
          decoration: const InputDecoration(
            hintText: 'Например: Ноутбук',
          ),
          autofocus: true,
          textCapitalization: TextCapitalization.sentences,
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text('Отмена',
                  style: TextStyle(color: context.appColors.textSecondary))),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: context.appColors.accent,
                foregroundColor: Colors.white),
            onPressed: () async {
              final val = controller.text.trim();
              if (val.isNotEmpty) {
                await _categoriesDoc.set({
                  direction: FieldValue.arrayUnion([val])
                }, SetOptions(merge: true));
              }
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('Добавить'),
          ),
        ],
      ),
    );
    controller.dispose();
  }

  // --- 3. ПЕРЕИМЕНОВАТЬ ПОДКАТЕГОРИЮ ---
  Future<void> _editSubCategory(
      BuildContext context, String direction, String oldName) async {
    final controller = TextEditingController(text: oldName);
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Переименовать',
            style: TextStyle(
                fontWeight: FontWeight.bold,
                color: context.appColors.textPrimary)),
        content: TextField(
          controller: controller,
          style: TextStyle(color: context.appColors.textPrimary),
          decoration: const InputDecoration(border: OutlineInputBorder()),
          autofocus: true,
          textCapitalization: TextCapitalization.sentences,
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text('Отмена',
                  style: TextStyle(color: context.appColors.textSecondary))),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: context.appColors.accent,
                foregroundColor: Colors.white),
            onPressed: () async {
              final val = controller.text.trim();
              if (val.isNotEmpty && val != oldName) {
                await _categoriesDoc.update({
                  direction: FieldValue.arrayRemove([oldName])
                });
                await _categoriesDoc.update({
                  direction: FieldValue.arrayUnion([val])
                });
              }
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('Сохранить'),
          ),
        ],
      ),
    );
    controller.dispose();
  }

  // --- 4. УДАЛИТЬ ПОДКАТЕГОРИЮ ---
  Future<void> _removeSubCategory(String direction, String subCategory) async {
    await _categoriesDoc.set({
      direction: FieldValue.arrayRemove([subCategory])
    }, SetOptions(merge: true));
  }

  // --- 5. УДАЛИТЬ ЦЕЛОЕ НАПРАВЛЕНИЕ ---
  Future<void> _removeDirection(String direction) async {
    await _categoriesDoc.update({direction: FieldValue.delete()});
  }

  // --- ЗАГРУЗКА 1 БАЗОВОЙ КАТЕГОРИИ ПО УМОЛЧАНИЮ ---
  Future<void> _loadDefaultBaseCategory() async {
    await _categoriesDoc.set({
      defaultCategoryName: defaultSubCategories,
    }, SetOptions(merge: true));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    return Scaffold(
      backgroundColor: c.background,
      appBar: AppBar(
        title: const Text('Категории заявок'),
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: c.accent,
        foregroundColor: Colors.white,
        onPressed: () => _addDirection(context),
        icon: const Icon(Icons.add),
        label: const Text('Добавить категорию',
            style: TextStyle(fontWeight: FontWeight.bold)),
      ),
      body: ResponsiveBody(
        preset: ResponsivePreset.list,
        child: StreamBuilder<DocumentSnapshot>(
          stream: _categoriesDoc.snapshots(),
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const Center(child: CircularProgressIndicator());
            }

            final Map<String, List<String>> parsed = {};
            if (snapshot.hasData &&
                snapshot.data!.exists &&
                snapshot.data!.data() != null) {
              final raw = snapshot.data!.data() as Map<String, dynamic>;
              raw.forEach((key, value) {
                final cleanKey = key.trim();
                if (cleanKey.isNotEmpty && value is List) {
                  parsed[cleanKey] = value
                      .map((e) => e.toString().trim())
                      .where((e) => e.isNotEmpty)
                      .toList();
                }
              });
            }

            if (parsed.isEmpty) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(24.0),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.computer_outlined,
                          size: 64, color: c.textSecondary),
                      const SizedBox(height: 16),
                      Text(
                        'Список категорий пуст.\nПо умолчанию клиентам и сотрудникам доступна базовая категория «$defaultCategoryName».\nВы можете загрузить её для настройки или добавить свои направления.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: c.textSecondary, fontSize: 14.5),
                      ),
                      const SizedBox(height: 24),
                      ElevatedButton.icon(
                        onPressed: _loadDefaultBaseCategory,
                        icon: const Icon(Icons.download_outlined),
                        label: const Text('Загрузить базовую категорию'),
                      )
                    ],
                  ),
                ),
              );
            }

            final directions = parsed.keys.toList()..sort();

            return SafeArea(
              top: false,
              child: ListView.builder(
                padding: EdgeInsets.only(
                  left: 16,
                  right: 16,
                  top: 16,
                  bottom: MediaQuery.of(context).padding.bottom + 84,
                ),
                itemCount: directions.length,
                itemBuilder: (context, index) {
                  final dirName = directions[index];
                  final subCategories = List<String>.from(parsed[dirName] ?? [])
                    ..sort();

                  return Card(
                    elevation: 0,
                    color: c.surface,
                    margin: const EdgeInsets.only(bottom: 12),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppTheme.radiusCard),
                        side: BorderSide(color: c.border)),
                    clipBehavior: Clip.antiAlias,
                    child: ExpansionTile(
                      backgroundColor: c.surfaceSubtle,
                      leading: Icon(Icons.category_outlined,
                          color: c.accentText),
                      title: Text(dirName,
                          style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                              color: c.textPrimary)),
                      childrenPadding: const EdgeInsets.only(bottom: 8),
                      children: [
                        Divider(height: 1, color: c.border),
                        ...subCategories.map((sub) => ListTile(
                              contentPadding:
                                  const EdgeInsets.only(left: 32, right: 16),
                              leading: Icon(Icons.subdirectory_arrow_right,
                                  size: 20, color: c.textSecondary),
                              title: Text(sub,
                                  style: TextStyle(
                                      fontSize: 14, color: c.textSecondary)),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  IconButton(
                                    icon: Icon(Icons.edit,
                                        color: c.accentText, size: 20),
                                    onPressed: () =>
                                        _editSubCategory(context, dirName, sub),
                                  ),
                                  IconButton(
                                    icon: Icon(Icons.delete_outline,
                                        color: c.danger, size: 20),
                                    onPressed: () =>
                                        _removeSubCategory(dirName, sub),
                                  ),
                                ],
                              ),
                            )),
                        Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 8),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              TextButton.icon(
                                style: TextButton.styleFrom(
                                    foregroundColor: c.danger),
                                onPressed: () => _removeDirection(dirName),
                                icon: const Icon(Icons.delete_forever, size: 18),
                                label: const Text('Удалить категорию'),
                              ),
                              ElevatedButton.icon(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: c.surfaceSubtle,
                                  foregroundColor: c.textPrimary,
                                  elevation: 0,
                                ),
                                onPressed: () =>
                                    _addSubCategory(context, dirName),
                                icon: const Icon(Icons.add, size: 18),
                                label: const Text('Добавить пункт'),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            );
          },
        ),
      ),
    );
  }
}

