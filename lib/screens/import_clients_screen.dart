import '../theme/app_theme.dart';
import '../widgets/responsive_layout.dart';
import 'dart:io';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:file_picker/file_picker.dart'; 
import 'package:share_plus/share_plus.dart'; // Пакет для кнопки "Поделиться"
import '../utils/phone_helper.dart';

class ParsedContact {
  String phone;
  TextEditingController nameController;
  bool isSelected = false; 

  ParsedContact({required this.phone, required String name}) 
    : nameController = TextEditingController(text: name);
}

class ImportClientsScreen extends StatefulWidget {
  const ImportClientsScreen({super.key});

  @override
  State<ImportClientsScreen> createState() => _ImportClientsScreenState();
}

class _ImportClientsScreenState extends State<ImportClientsScreen> {
  final TextEditingController _pasteController = TextEditingController();
  
  bool _isProcessing = false;
  int _step = 1; 
  
  List<ParsedContact> _readyContacts = [];
  int _totalFound = 0;
  int _duplicatesInText = 0;
  int _alreadyInDb = 0;

  // --- БРОНЕБОЙНЫЙ ДЕКОДЕР ДЛЯ VCF ФАЙЛОВ ---
  String _decodeQuotedPrintable(String input) {
    if (!input.contains('=')) return input;
    try {
      List<int> bytes = [];
      int i = 0;
      while (i < input.length) {
        if (input[i] == '=' && i + 2 < input.length) {
          String hex = input.substring(i + 1, i + 3);
          int? byteValue = int.tryParse(hex, radix: 16);
          if (byteValue != null) {
            bytes.add(byteValue);
            i += 3;
            continue;
          }
        }
        bytes.add(input.codeUnitAt(i));
        i++;
      }
      return utf8.decode(bytes, allowMalformed: true);
    } catch (e) {
      return input; 
    }
  }

  Future<void> _pickVcfFile() async {
    try {
      FilePickerResult? result = await FilePicker.platform.pickFiles(type: FileType.any);

      if (result != null && result.files.single.path != null) {
        setState(() => _isProcessing = true);
        File file = File(result.files.single.path!);
        String content = await file.readAsString();

        // 1. Склеиваем разорванные строки (VCF часто бьет длинные имена на 2 строки)
        content = content.replaceAll('=\r\n', '').replaceAll('=\n', '');
        content = content.replaceAll(RegExp(r'\r\n[ \t]+'), '');
        content = content.replaceAll(RegExp(r'\n[ \t]+'), '');

        String extractedText = '';
        List<String> cards = content.split('BEGIN:VCARD');

        for (String card in cards) {
          if (card.trim().isEmpty) continue;
          
          String currentName = 'Без имени';
          List<String> phones = [];

          for (String line in card.split('\n')) {
            line = line.trim();
            if (line.startsWith('FN')) {
              int colonIdx = line.indexOf(':');
              if (colonIdx != -1) {
                String rawName = line.substring(colonIdx + 1).trim();
                currentName = _decodeQuotedPrintable(rawName);
              }
            } else if (line.startsWith('TEL')) {
              int colonIdx = line.indexOf(':');
              if (colonIdx != -1) {
                phones.add(line.substring(colonIdx + 1).trim());
              }
            }
          }

          // Добавляем всех найденных телефонов из одной карточки
          for (String p in phones) {
            // Разделитель "|" поможет нам потом четко разбить колонки
            extractedText += '$currentName | $p\n';
          }
        }

        if (extractedText.isNotEmpty) {
          setState(() {
            _pasteController.text = extractedText; 
          });
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Файл расшифрован! Нажмите "Анализировать"'), backgroundColor: Colors.green)
          );
        } else {
           ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Не удалось найти контакты в файле'), backgroundColor: context.appColors.warning)
          );
        }
      }
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Ошибка чтения файла: $e'), backgroundColor: Colors.red)
      );
    } finally {
      setState(() => _isProcessing = false);
    }
  }

  Future<void> _analyzeText() async {
    final text = _pasteController.text.trim();
    if (text.isEmpty) return;

    setState(() {
      _isProcessing = true;
      _readyContacts.clear();
      _totalFound = 0;
      _duplicatesInText = 0;
      _alreadyInDb = 0;
    });

    try {
      final snap = await FirebaseFirestore.instance.collection('clients').get();
      final Set<String> existingDbPhones = snap.docs
          .map((doc) => (doc.data()['phone'] ?? '').toString())
          .toSet();

      final Set<String> seenPhonesInText = {};
      final lines = text.split('\n');

      final phoneExp = kTmPhoneExtractRegex;

      for (String line in lines) {
        if (line.trim().isEmpty) continue;

        final match = phoneExp.firstMatch(line);
        if (match != null) {
          String rawMatched = match.group(0)!;
          final cleanPhone = normalizeTmPhone(rawMatched);
          if (cleanPhone == null) continue;

          _totalFound++;

          if (seenPhonesInText.contains(cleanPhone)) {
            _duplicatesInText++;
            continue;
          }
          if (existingDbPhones.contains(cleanPhone)) {
            _alreadyInDb++;
            continue;
          }

          seenPhonesInText.add(cleanPhone);

          String name = 'Без имени';
          
          // Если строка пришла из VCF (с разделителем |), разбиваем точно!
          if (line.contains('|')) {
             name = line.split('|')[0].trim();
          } else {
             // Резервный метод, если текст вставили вручную без "|"
             name = line.replaceAll(rawMatched, '').trim();
             name = name.replaceAll(RegExp(r'^[^a-zA-Zа-яА-Я0-9]+|[^a-zA-Zа-яА-Я0-9]+$'), '').trim();
          }

          if (name.isEmpty) name = 'Без имени';

          _readyContacts.add(ParsedContact(phone: cleanPhone, name: name));
        }
      }

      setState(() {
        _step = 2;
        _isProcessing = false;
      });

    } catch (e) {
      setState(() => _isProcessing = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Ошибка анализа: $e')));
    }
  }

  // ФУНКЦИЯ "ПОДЕЛИТЬСЯ"
  Future<void> _shareUnselected(List<ParsedContact> unselected) async {
    if (unselected.isEmpty) return;
    String textToShare = "Остаток контактов для импорта:\n\n";
    textToShare += unselected.map((c) => '${c.nameController.text.trim()} | ${c.phone}').join('\n');
    await Share.share(textToShare, subject: 'Отложенные контакты CRM');
  }

  Future<void> _importSelected() async {
    final toImport = _readyContacts.where((c) => c.isSelected).toList();
    final toDelay = _readyContacts.where((c) => !c.isSelected).toList();

    if (toImport.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Сначала отметьте галочками тех, кого хотите импортировать!')));
      return;
    }

    setState(() => _isProcessing = true);

    try {
      final collection = FirebaseFirestore.instance.collection('clients');

      // Дробим по 450 записей (лимит WriteBatch = 500) и используем doc(normalizedPhone)
      for (int i = 0; i < toImport.length; i += 450) {
        final batch = FirebaseFirestore.instance.batch();
        final end = (i + 450 < toImport.length) ? i + 450 : toImport.length;
        final chunk = toImport.sublist(i, end);

        for (var contact in chunk) {
          final normalizedPhone = normalizeTmPhone(contact.phone);
          if (normalizedPhone == null) continue;
          final docRef = collection.doc(normalizedPhone);
          batch.set(docRef, {
            'name': contact.nameController.text.trim(),
            'phone': normalizedPhone,
            'is_offline': true,
            'is_approved': false,
            'created_at': FieldValue.serverTimestamp(),
          }, SetOptions(merge: true));
        }

        await batch.commit();
      }
      setState(() => _isProcessing = false);

      if (toDelay.isNotEmpty && context.mounted) {
        showDialog(
          context: context,
          barrierDismissible: false,
          builder: (context) => AlertDialog(
            title: const Text('Успешный импорт! 🎉'),
            content: Text('Импортировано в базу: ${toImport.length}\n\nОсталось неотмеченных: ${toDelay.length}\n\nХотите поделиться оставшимися контактами (например, отправить в Избранное Telegram)?'),
            actions: [
              TextButton(
                onPressed: () {
                  Navigator.pop(context); 
                  Navigator.pop(context); 
                },
                child: Text('Просто выйти', style: TextStyle(color: context.appColors.textSecondary)),
              ),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(backgroundColor: context.appColors.accent),
                icon: const Icon(Icons.share, color: Colors.white, size: 18),
                label: const Text('Поделиться', style: TextStyle(color: Colors.white)),
                onPressed: () async {
                  await _shareUnselected(toDelay);
                  if (context.mounted) {
                    Navigator.pop(context);
                    Navigator.pop(context);
                  }
                },
              )
            ],
          )
        );
      } else if (context.mounted) {
         Navigator.pop(context);
         ScaffoldMessenger.of(context).showSnackBar(
           SnackBar(content: Text('Все ${toImport.length} клиентов импортированы!'), backgroundColor: Colors.green)
         );
      }

    } catch (e) {
      setState(() => _isProcessing = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Ошибка сохранения: $e'), backgroundColor: Colors.red));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    return Scaffold(
      backgroundColor: c.background,
      appBar: AppBar(
        title: const Text('Массовый импорт базы'),
      ),
      body: ResponsiveBody(
        preset: ResponsivePreset.form,
        child: SafeArea(
        top: false,
        child: _step == 1 ? _buildStep1Input() : _buildStep2Review(),
      ),
      ),
    );
  }

  Widget _buildStep1Input() {
    final c = context.appColors;
    return Padding(
      padding: const EdgeInsets.all(16.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: c.accent.withOpacity(0.12),
              borderRadius: BorderRadius.circular(AppTheme.radiusControl),
              border: Border.all(color: c.accent.withOpacity(0.35)),
            ),
            child: Row(
              children: [
                Icon(Icons.info_outline, color: c.accentText),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Загрузите файл с контактами (.vcf) или вставьте текст, скопированный из Заметок.',
                    style: TextStyle(color: c.textPrimary, fontSize: 13.5),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 14),
              side: BorderSide(color: c.accent.withOpacity(0.6), width: 1.4),
            ),
            onPressed: _isProcessing ? null : _pickVcfFile,
            icon: Icon(Icons.contact_phone_outlined, color: c.accentText),
            label: Text('ВЫБРАТЬ ФАЙЛ КОНТАКТОВ (.vcf)', style: TextStyle(color: c.accentText, fontWeight: FontWeight.w700)),
          ),
          const SizedBox(height: 16),
          Text('Или вставьте текст вручную:', style: TextStyle(color: c.textSecondary, fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          Expanded(
            child: TextField(
              controller: _pasteController,
              maxLines: null,
              expands: true,
              textAlignVertical: TextAlignVertical.top,
              style: TextStyle(color: c.textPrimary),
              decoration: const InputDecoration(
                hintText: 'Иван | +99365112233\nМердан | 864 12-34-56...',
              ),
            ),
          ),
          const SizedBox(height: 16),
          ElevatedButton(
            style: ElevatedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 16)),
            onPressed: _isProcessing ? null : _analyzeText,
            child: _isProcessing
                ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                : const Text('Анализировать', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  Widget _buildStep2Review() {
    final c = context.appColors;
    int selectedCount = _readyContacts.where((item) => item.isSelected).length;
    int unselectedCount = _readyContacts.length - selectedCount;

    return Column(
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: c.surface,
            border: Border(bottom: BorderSide(color: c.border)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Результаты анализа:', style: AppTheme.displayStyle(fontSize: 16, fontWeight: FontWeight.w700, color: c.textPrimary)),
              const SizedBox(height: 8),
              Text('Найдено номеров: $_totalFound', style: TextStyle(fontSize: 14, color: c.textPrimary)),
              Text('Дубликатов в тексте: $_duplicatesInText', style: TextStyle(fontSize: 14, color: c.warning)),
              Text('Уже есть в базе: $_alreadyInDb', style: TextStyle(fontSize: 14, color: c.danger)),
              Divider(color: c.border),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('К импорту: $selectedCount / ${_readyContacts.length}', style: AppTheme.displayStyle(fontSize: 16, fontWeight: FontWeight.w700, color: c.success)),
                  TextButton.icon(
                    onPressed: () {
                      setState(() {
                        bool allSelected = selectedCount == _readyContacts.length;
                        for (var item in _readyContacts) {
                          item.isSelected = !allSelected;
                        }
                      });
                    },
                    icon: const Icon(Icons.checklist, size: 18),
                    label: Text(selectedCount == _readyContacts.length ? 'Снять все' : 'Выбрать все'),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.only(top: 8.0, left: 45, right: 12),
                child: Row(
                  children: [
                    Expanded(flex: 2, child: Text('НОМЕР', style: TextStyle(fontSize: 12, color: c.textSecondary, fontWeight: FontWeight.bold))),
                    Expanded(flex: 3, child: Text('ИМЯ (можно менять)', style: TextStyle(fontSize: 12, color: c.textSecondary, fontWeight: FontWeight.bold))),
                  ],
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: _readyContacts.isEmpty
          ? Center(child: Text('Новых уникальных контактов не найдено.', style: TextStyle(color: c.textSecondary)))
          : ListView.builder(
              padding: const EdgeInsets.symmetric(vertical: 6),
              itemCount: _readyContacts.length,
              itemBuilder: (context, index) {
                final contact = _readyContacts[index];
                return Card(
                  color: c.surface,
                  elevation: 0,
                  margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppTheme.radiusCard),
                    side: BorderSide(color: contact.isSelected ? c.accent : c.border),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 8),
                    child: Row(
                      children: [
                        Checkbox(
                          value: contact.isSelected,
                          onChanged: (val) {
                            setState(() => contact.isSelected = val ?? false);
                          },
                        ),
                        Expanded(
                          flex: 2,
                          child: Text(contact.phone, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, letterSpacing: 0.5, color: c.textPrimary)),
                        ),
                        Expanded(
                          flex: 3,
                          child: TextField(
                            controller: contact.nameController,
                            decoration: const InputDecoration(
                              isDense: true,
                              filled: false,
                              border: InputBorder.none,
                              enabledBorder: InputBorder.none,
                              focusedBorder: InputBorder.none,
                              hintText: 'Введите имя',
                            ),
                            style: TextStyle(fontSize: 14, color: contact.isSelected ? c.textPrimary : c.textSecondary),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
        ),
        Container(
          padding: const EdgeInsets.only(bottom: 12, top: 12, left: 16, right: 16),
          decoration: BoxDecoration(
            color: c.surface,
            border: Border(top: BorderSide(color: c.border)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (unselectedCount > 0)
                OutlinedButton.icon(
                  onPressed: () async {
                    await _shareUnselected(_readyContacts.where((item) => !item.isSelected).toList());
                  },
                  icon: const Icon(Icons.share, size: 20),
                  label: Text('Поделиться отложенными ($unselectedCount)'),
                  style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 12)),
                ),
              if (unselectedCount > 0) const SizedBox(height: 8),
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: c.success, foregroundColor: Colors.white, padding: const EdgeInsets.symmetric(vertical: 16)),
                onPressed: _isProcessing || selectedCount == 0 ? null : _importSelected,
                child: _isProcessing
                    ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                    : Text('СОХРАНИТЬ В БАЗУ ($selectedCount)', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

