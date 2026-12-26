import 'dart:math' as math;
import 'dart:typed_data';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../theme/app_theme.dart';
import '../theme/brand_config.dart';
import '../utils/debt_helper.dart';
import '../utils/order_number_helper.dart';
import '../utils/phone_helper.dart';
import '../utils/store_helper.dart';
import '../utils/warranty_helper.dart';
import '../widgets/responsive_layout.dart';

/// Реквизиты компании для шапки PDF-документов (из Firestore `settings/company`
/// с безопасным fallback на `BrandConfig`).
class CompanyPdfRequisites {
  final String name;
  final String address;
  final String primaryPhone;
  final String secondaryPhone;
  final String schedule;
  final String extraRequisites;

  const CompanyPdfRequisites({
    required this.name,
    required this.address,
    required this.primaryPhone,
    required this.secondaryPhone,
    required this.schedule,
    required this.extraRequisites,
  });

  factory CompanyPdfRequisites.defaults() => const CompanyPdfRequisites(
        name: BrandConfig.name,
        address: BrandConfig.address,
        primaryPhone: BrandConfig.primaryPhone,
        secondaryPhone: BrandConfig.secondaryPhone,
        schedule: BrandConfig.schedule,
        extraRequisites: '',
      );

  static Future<CompanyPdfRequisites> load() async {
    try {
      final doc = await FirebaseFirestore.instance
          .collection('settings')
          .doc('company')
          .get();
      final data = doc.data();
      if (data == null) return CompanyPdfRequisites.defaults();

      String pick(String key, String fallback) {
        final raw = (data[key] ?? '').toString().trim();
        return raw.isNotEmpty ? raw : fallback;
      }

      return CompanyPdfRequisites(
        name: pick('company_name', BrandConfig.name),
        address: pick('address', BrandConfig.address),
        primaryPhone: pick('primary_phone', BrandConfig.primaryPhone),
        secondaryPhone: pick('secondary_phone', BrandConfig.secondaryPhone),
        schedule: pick('schedule', BrandConfig.schedule),
        extraRequisites: (data['extra_requisites'] ?? '').toString().trim(),
      );
    } catch (_) {
      return CompanyPdfRequisites.defaults();
    }
  }
}

/// Параметры генерации PDF из диалога предпросмотра.
class PdfDocumentOptions {
  final String organizationName;
  final DateTime documentDate;

  const PdfDocumentOptions({
    this.organizationName = '',
    required this.documentDate,
  });
}

class _CachedPdfAssets {
  final pw.Font displayBold;
  final pw.Font displaySemiBold;
  final pw.Font bodyRegular;
  final pw.Font bodySemiBold;
  final pw.MemoryImage? logoBw;

  const _CachedPdfAssets({
    required this.displayBold,
    required this.displaySemiBold,
    required this.bodyRegular,
    required this.bodySemiBold,
    required this.logoBw,
  });
}

/// Сервис генерации фирменных A4 PDF-документов MService:
/// - Акт выполненных работ и гарантийный талон (услуги / ремонт);
/// - Товарный чек и гарантийный талон (заказы из магазина `is_from_store: true`).
///
/// Работает полностью офлайн (встроенные TTF-шрифты Exo 2 / Open Sans и ч/б логотип),
/// оптимизирован под ч/б лазерную печать, оставляет чистое место под живую подпись и М.П.
class PdfDocumentService {
  PdfDocumentService._();

  static _CachedPdfAssets? _assetsCache;

  static Future<_CachedPdfAssets> _loadAssets() async {
    if (_assetsCache != null) return _assetsCache!;

    final results = await Future.wait([
      rootBundle.load('assets/fonts/Exo2-Bold.ttf'),
      rootBundle.load('assets/fonts/Exo2-SemiBold.ttf'),
      rootBundle.load('assets/fonts/OpenSans-Regular.ttf'),
      rootBundle.load('assets/fonts/OpenSans-SemiBold.ttf'),
    ]);

    pw.MemoryImage? logoBw;
    try {
      final logoData = await rootBundle.load(BrandConfig.logoBwAsset);
      logoBw = pw.MemoryImage(logoData.buffer.asUint8List());
    } catch (_) {
      logoBw = null;
    }

    _assetsCache = _CachedPdfAssets(
      displayBold: pw.Font.ttf(results[0]),
      displaySemiBold: pw.Font.ttf(results[1]),
      bodyRegular: pw.Font.ttf(results[2]),
      bodySemiBold: pw.Font.ttf(results[3]),
      logoBw: logoBw,
    );
    return _assetsCache!;
  }

  static const String kBlankClientNameLine = '____________________________';

  /// Возвращает дату документа для суффикса `{ММ}-{ГГ}`:
  /// для завершённого заказа — по `completed_at`, иначе по `created_at` (или текущую дату).
  static DateTime _resolveOrderDocDate(Map<String, dynamic> data) {
    final status = (data['status'] ?? '').toString().trim();
    if (status == 'completed' && data['completed_at'] is Timestamp) {
      return (data['completed_at'] as Timestamp).toDate();
    }
    if (data['created_at'] is Timestamp) {
      return (data['created_at'] as Timestamp).toDate();
    }
    return DateTime.now();
  }

  /// Гарантирует честный сквозной номер заказа `order_number` и документа `MS-{номер}-{ММ}-{ГГ}`.
  /// - Если у заказа уже есть `doc_number` — возвращает его без перезаписи.
  /// - Если у заказа есть `order_number`, но нет `doc_number` — форматирует и сохраняет.
  /// - Для старых заказов без `order_number` определяет реальный порядковый номер
  ///   по хронологии `created_at` среди всех заказов в `orders` (от самого старого к новому),
  ///   фиксирует `order_number` + `doc_number` в документе заказа и гарантирует
  ///   `settings/counters.order_seq >= общему числу заказов`.
  static Future<String> ensureOrderDocNumber({
    required String orderId,
    required Map<String, dynamic> orderData,
  }) async {
    final existingDocNum = (orderData['doc_number'] ?? '').toString().trim();
    if (existingDocNum.isNotEmpty) return existingDocNum;

    final db = FirebaseFirestore.instance;
    final orderRef = db.collection('orders').doc(orderId);
    final counterRef = db.collection('settings').doc('counters');

    try {
      int existingOrderNum =
          ((orderData['order_number'] ?? 0) as num?)?.toInt() ?? 0;
      int chronologicalRank = existingOrderNum;
      int totalOrdersCount = 0;

      if (existingOrderNum <= 0) {
        // Определяем реальный хронологический порядковый номер по created_at (0 составных индексов)
        final allOrdersSnap = await db.collection('orders').get();
        final allDocs = allOrdersSnap.docs.toList();
        totalOrdersCount = allDocs.length;

        allDocs.sort((a, b) {
          final aTs = a.data()['created_at'] as Timestamp?;
          final bTs = b.data()['created_at'] as Timestamp?;
          if (aTs != null && bTs != null) {
            final cmp = aTs.compareTo(bTs);
            if (cmp != 0) return cmp;
          } else if (aTs != null) {
            return -1;
          } else if (bTs != null) {
            return 1;
          }
          return a.id.compareTo(b.id);
        });

        final idx = allDocs.indexWhere((d) => d.id == orderId);
        chronologicalRank = idx >= 0 ? (idx + 1) : math.max(1, totalOrdersCount);
      }

      return await db.runTransaction<String>((tx) async {
        // Все чтения строго ДО любых записей
        final orderSnap = await tx.get(orderRef);
        final counterSnap = await tx.get(counterRef);

        final freshOrder = orderSnap.data() ?? orderData;
        final freshExistingDoc =
            (freshOrder['doc_number'] ?? '').toString().trim();
        if (freshExistingDoc.isNotEmpty) {
          return freshExistingDoc;
        }

        final int freshOrderNum =
            ((freshOrder['order_number'] ?? 0) as num?)?.toInt() ?? 0;
        final int finalOrderNum =
            freshOrderNum > 0 ? freshOrderNum : chronologicalRank;

        final DateTime docDate = _resolveOrderDocDate(freshOrder);
        final String assignedNumber =
            formatOrderDocNumber(finalOrderNum, docDate);

        final counterData = counterSnap.data() ?? <String, dynamic>{};
        final int storedOrderSeq =
            (counterData['order_seq'] as num?)?.toInt() ?? 0;
        final int nextSafeOrderSeq = math.max(
          math.max(storedOrderSeq, totalOrdersCount),
          finalOrderNum,
        );

        tx.set(
          counterRef,
          {
            'order_seq': nextSafeOrderSeq,
            'updated_at': FieldValue.serverTimestamp(),
          },
          SetOptions(merge: true),
        );

        if (orderSnap.exists) {
          tx.update(orderRef, {
            'order_number': finalOrderNum,
            'doc_number': assignedNumber,
          });
        }

        return assignedNumber;
      });
    } catch (e) {
      throw Exception(
        'Не удалось присвоить номер документа (проверьте интернет или права доступа): $e',
      );
    }
  }

  /// Читает необязательные ФИО клиента для акта (`full_name`) из заказа или `clients/{phone}`.
  /// Никогда не подставляет никнейм (`name` / `client_name`) — при пустом `full_name`
  /// возвращает пустую строку, чтобы в PDF напечаталась чистая линия под ручку.
  static Future<String> _resolveClientFullNameForPdf(
    Map<String, dynamic> orderData,
    String clientPhone,
  ) async {
    final fromOrder =
        (orderData['client_full_name'] ?? orderData['full_name'] ?? '')
            .toString()
            .trim();
    if (fromOrder.isNotEmpty) return fromOrder;

    final rawPhone = clientPhone.trim();
    if (rawPhone.isEmpty) return '';

    try {
      final normalized = normalizeTmPhone(rawPhone) ?? rawPhone;
      final clients = FirebaseFirestore.instance.collection('clients');
      final direct = await clients.doc(normalized).get();
      if (direct.exists && direct.data() != null) {
        final fn = (direct.data()!['full_name'] ?? '').toString().trim();
        if (fn.isNotEmpty) return fn;
      }
      if (normalized != rawPhone) {
        final alt = await clients.doc(rawPhone).get();
        if (alt.exists && alt.data() != null) {
          final fn = (alt.data()!['full_name'] ?? '').toString().trim();
          if (fn.isNotEmpty) return fn;
        }
      }
      final q =
          await clients.where('phone', isEqualTo: normalized).limit(1).get();
      if (q.docs.isNotEmpty) {
        final fn = (q.docs.first.data()['full_name'] ?? '').toString().trim();
        if (fn.isNotEmpty) return fn;
      }
    } catch (_) {}
    return '';
  }

  /// Формирует безопасное имя PDF-файла для сохранения / отправки.
  static String buildPdfFileName({
    required bool isStoreOrder,
    required String docNumber,
  }) {
    final cleanNum = docNumber
        .trim()
        .replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    final suffix = cleanNum.isNotEmpty ? cleanNum : 'Document';
    return isStoreOrder
        ? 'MService_Check_$suffix.pdf'
        : 'MService_Act_$suffix.pdf';
  }

  /// Генерирует байты A4 PDF для акта выполненных работ или товарного чека.
  static Future<Uint8List> buildOrderPdfBytes({
    required Map<String, dynamic> orderData,
    required String docNumber,
    required CompanyPdfRequisites requisites,
    required PdfDocumentOptions options,
    String effectiveAddress = '',
  }) async {
    final assets = await _loadAssets();
    final bool isStoreOrder = orderData['is_from_store'] == true;

    const PdfColor inkPrimary = PdfColor.fromInt(0xFF1E2229);
    const PdfColor inkSecondary = PdfColor.fromInt(0xFF4A5568);
    const PdfColor lineColor = PdfColor.fromInt(0xFFCBD5E1);
    const PdfColor strongLineColor = PdfColor.fromInt(0xFF1E2229);
    const PdfColor softFill = PdfColor.fromInt(0xFFF5F7FA);

    final doc = pw.Document(
      title: isStoreOrder
          ? 'Товарный чек № $docNumber'
          : 'Акт выполненных работ № $docNumber',
      author: requisites.name,
      creator: '${BrandConfig.name} CRM',
    );

    final theme = pw.ThemeData.withFont(
      base: assets.bodyRegular,
      bold: assets.bodySemiBold,
      italic: assets.bodyRegular,
      boldItalic: assets.bodySemiBold,
    );

    final pw.TextStyle h1Style = pw.TextStyle(
      font: assets.displayBold,
      fontSize: 13.5,
      color: inkPrimary,
    );
    final pw.TextStyle sectionTitleStyle = pw.TextStyle(
      font: assets.displaySemiBold,
      fontSize: 10.5,
      color: inkPrimary,
    );
    final pw.TextStyle bodyStyle = pw.TextStyle(
      font: assets.bodyRegular,
      fontSize: 9.2,
      color: inkPrimary,
      lineSpacing: 1.8,
    );
    final pw.TextStyle bodyBoldStyle = pw.TextStyle(
      font: assets.bodySemiBold,
      fontSize: 9.2,
      color: inkPrimary,
    );
    final pw.TextStyle mutedStyle = pw.TextStyle(
      font: assets.bodyRegular,
      fontSize: 8.2,
      color: inkSecondary,
      lineSpacing: 1.5,
    );
    final pw.TextStyle tableHeaderStyle = pw.TextStyle(
      font: assets.bodySemiBold,
      fontSize: 8.4,
      color: inkPrimary,
    );
    final pw.TextStyle tableCellStyle = pw.TextStyle(
      font: assets.bodyRegular,
      fontSize: 8.4,
      color: inkPrimary,
    );

    final String status = (orderData['status'] ?? '').toString();
    final bool isCompleted = status == 'completed';

    final DateTime docDate = normalizeCalendarDay(options.documentDate);
    final String docDateStr = formatWarrantyDate(docDate);
    final DateTime warrantyBaseDate = normalizeCalendarDay(
      isCompleted
          ? (resolveWarrantyStartDate(orderData) ?? options.documentDate)
          : options.documentDate,
    );

    final String clientPhone = (orderData['phone'] ?? '').toString().trim();
    final String resolvedFullName =
        await _resolveClientFullNameForPdf(orderData, clientPhone);
    final String pdfClientFullName = resolvedFullName.isNotEmpty
        ? resolvedFullName
        : kBlankClientNameLine;
    final String address = effectiveAddress.trim().isNotEmpty
        ? effectiveAddress.trim()
        : (orderData['address'] ?? '').toString().trim();
    final String orgName = options.organizationName.trim();

    // Финансовые показатели (раздельный учёт Деньги vs Бонусы)
    final int bonusesUsed =
        ((orderData['bonuses_used'] ?? 0) as num?)?.toInt() ?? 0;
    final bool bonusesActive = bonusesUsed > 0 &&
        orderData['bonuses_refunded'] != true &&
        orderData['bonuses_transferred'] != true;
    final double totalPrice = parseOrderAmount(
      orderData['total_price'] ??
          orderData['subtotal'] ??
          orderData['price_num'] ??
          orderData['price'],
    );
    final double cashDue = orderData['cash_due'] != null
        ? parseOrderAmount(orderData['cash_due'])
        : (bonusesActive
            ? (totalPrice - bonusesUsed > 0 ? totalPrice - bonusesUsed : 0.0)
            : totalPrice);
    final double paidCash = orderData['paid_cash'] != null ||
            orderData['paid_amount_num'] != null ||
            orderData['paid_amount'] != null
        ? parseOrderAmount(
            orderData['paid_cash'] ??
                orderData['paid_amount_num'] ??
                orderData['paid_amount'],
          )
        : (isCompleted ? cashDue : 0.0);
    final double debtAmount = getOrderDebt(orderData);

    // Заголовок шапки компании
    pw.Widget buildHeader() {
      final phonesLine = requisites.secondaryPhone.isNotEmpty
          ? 'Тел.: ${requisites.primaryPhone}  |  ${requisites.secondaryPhone}'
          : 'Тел.: ${requisites.primaryPhone}';

      return pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              if (assets.logoBw != null)
                pw.Container(
                  width: 82,
                  height: 54,
                  alignment: pw.Alignment.centerLeft,
                  margin: const pw.EdgeInsets.only(right: 12),
                  child: pw.Image(
                    assets.logoBw!,
                    fit: pw.BoxFit.contain,
                  ),
                ),
              pw.Expanded(
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(
                      '${requisites.name} — ${BrandConfig.tagline}',
                      style: pw.TextStyle(
                        font: assets.displayBold,
                        fontSize: 12,
                        color: inkPrimary,
                      ),
                    ),
                    pw.SizedBox(height: 2),
                    pw.Text(requisites.address, style: mutedStyle),
                    pw.Text(phonesLine, style: mutedStyle),
                    pw.Text('График работы: ${requisites.schedule}',
                        style: mutedStyle),
                    if (requisites.extraRequisites.isNotEmpty) ...[
                      pw.SizedBox(height: 2),
                      pw.Text(requisites.extraRequisites, style: mutedStyle),
                    ],
                  ],
                ),
              ),
            ],
          ),
          pw.SizedBox(height: 8),
          pw.Container(height: 1.2, color: strongLineColor),
          pw.SizedBox(height: 10),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            crossAxisAlignment: pw.CrossAxisAlignment.end,
            children: [
              pw.Expanded(
                child: pw.Text(
                  isStoreOrder
                      ? 'Товарный чек и гарантийный талон № $docNumber'
                      : 'Акт выполненных работ и гарантийный талон № $docNumber',
                  style: h1Style,
                ),
              ),
              pw.SizedBox(width: 10),
              pw.Text(
                'от $docDateStr',
                style: pw.TextStyle(
                  font: assets.bodySemiBold,
                  fontSize: 10,
                  color: inkPrimary,
                ),
              ),
            ],
          ),
          if (!isCompleted) ...[
            pw.SizedBox(height: 4),
            pw.Text(
              'Предварительный документ (заказ в процессе выполнения)',
              style: mutedStyle,
            ),
          ],
        ],
      );
    }

    pw.TableRow buildInfoRow(String label, String value) {
      return pw.TableRow(
        children: [
          pw.Padding(
            padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 5),
            child: pw.Text(label, style: mutedStyle),
          ),
          pw.Padding(
            padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 5),
            child: pw.Text(value, style: bodyBoldStyle),
          ),
        ],
      );
    }

    pw.Widget buildFinanceSummary() {
      final rows = <pw.Widget>[];

      pw.Widget line(String title, String val, {bool bold = false}) {
        return pw.Padding(
          padding: const pw.EdgeInsets.symmetric(vertical: 2.5),
          child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text(title, style: bold ? bodyBoldStyle : bodyStyle),
              pw.Text(
                val,
                style: bold
                    ? pw.TextStyle(
                        font: assets.displayBold,
                        fontSize: 10.5,
                        color: inkPrimary,
                      )
                    : bodyBoldStyle,
              ),
            ],
          ),
        );
      }

      rows.add(line(
        isStoreOrder ? 'Итого по товарам:' : 'Общая стоимость:',
        '${formatOrderAmount(totalPrice)} TMT',
      ));

      if (bonusesActive) {
        rows.add(line('Оплачено бонусами MService:', '−$bonusesUsed TMT'));
      }

      rows.add(pw.Divider(color: lineColor, height: 8, thickness: 0.7));
      rows.add(line(
        'К оплате деньгами:',
        cashDue < 0.009
            ? '0 TMT (оплачено бонусами)'
            : '${formatOrderAmount(cashDue)} TMT',
        bold: true,
      ));

      if (isCompleted) {
        rows.add(line(
          'Оплачено деньгами:',
          '${formatOrderAmount(paidCash)} TMT',
        ));
      }

      if (debtAmount > 0.009) {
        rows.add(line(
          'Остаток к доплате (долг):',
          '${formatOrderAmount(debtAmount)} TMT',
          bold: true,
        ));
      }

      return pw.Align(
        alignment: pw.Alignment.centerRight,
        child: pw.Container(
          width: 270,
          padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: pw.BoxDecoration(
            color: softFill,
            border: pw.Border.all(color: lineColor, width: 0.8),
            borderRadius: pw.BorderRadius.circular(4),
          ),
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.stretch,
            children: rows,
          ),
        ),
      );
    }

    pw.Widget buildSignatureBlock({required bool store}) {
      return pw.Container(
        padding: const pw.EdgeInsets.only(top: 12),
        child: pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Expanded(
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text(
                    store ? 'Продавец:' : 'Исполнитель:',
                    style: bodyBoldStyle,
                  ),
                  pw.Text(requisites.name, style: mutedStyle),
                  pw.SizedBox(height: 24),
                  pw.Container(height: 0.8, color: strongLineColor),
                  pw.SizedBox(height: 3),
                  pw.Row(
                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                    children: [
                      pw.Text('подпись / Ф.И.О.', style: mutedStyle),
                      pw.Container(
                        padding: const pw.EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2),
                        decoration: pw.BoxDecoration(
                          border: pw.Border.all(
                            color: lineColor,
                            width: 0.7,
                            style: pw.BorderStyle.dashed,
                          ),
                          borderRadius: pw.BorderRadius.circular(3),
                        ),
                        child: pw.Text('М.П.', style: mutedStyle),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            pw.SizedBox(width: 28),
            pw.Expanded(
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text(
                    store ? 'Покупатель:' : 'Заказчик:',
                    style: bodyBoldStyle,
                  ),
                  pw.Text(
                    orgName.isNotEmpty ? orgName : pdfClientFullName,
                    style: mutedStyle,
                  ),
                  pw.SizedBox(height: 24),
                  pw.Container(height: 0.8, color: strongLineColor),
                  pw.SizedBox(height: 3),
                  pw.Text(
                    store
                        ? 'Товар получен, комплектность и внешний вид проверены'
                        : 'Претензий к качеству работ и внешнему виду не имею',
                    style: mutedStyle,
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    if (isStoreOrder) {
      // === ШАБЛОН 2: ТОВАРНЫЙ ЧЕК И ГАРАНТИЙНЫЙ ТАЛОН (МАГАЗИН) ===
      final rawItems = orderData['store_items'];
      final List<Map<String, dynamic>> safeItems = [];
      int maxItemWarrantyDays = parseWarrantyDays(orderData['warranty_days']);

      if (rawItems is List) {
        for (final raw in rawItems) {
          if (raw is Map) {
            // Строго отбираем только клиентские поля позиции
            final int wDays = parseWarrantyDays(raw['warranty_days']);
            if (wDays > maxItemWarrantyDays) maxItemWarrantyDays = wDays;
            safeItems.add({
              'name': (raw['name'] ?? 'Товар').toString().trim(),
              'barcode': (raw['barcode'] ?? '').toString().trim(),
              'condition': (raw['condition'] ?? 'Новый').toString().trim(),
              'quantity': ((raw['quantity'] ?? 1) as num).toInt(),
              'price': parseStorePrice(raw['price']),
              'warranty_days': wDays,
            });
          }
        }
      }

      final clientRows = <pw.TableRow>[
        if (orgName.isNotEmpty) buildInfoRow('Организация', orgName),
        buildInfoRow(
          orgName.isNotEmpty ? 'Контактное лицо' : 'Покупатель',
          pdfClientFullName,
        ),
        buildInfoRow('Телефон', clientPhone.isNotEmpty ? clientPhone : '—'),
        buildInfoRow(
          'Получение',
          address.isNotEmpty ? 'Доставка: $address' : 'Доставка',
        ),
      ];

      final tableRows = <pw.TableRow>[
        pw.TableRow(
          decoration: const pw.BoxDecoration(color: softFill),
          children: [
            _cell('№', tableHeaderStyle, align: pw.TextAlign.center),
            _cell('Наименование (артикул)', tableHeaderStyle),
            _cell('Сост.', tableHeaderStyle, align: pw.TextAlign.center),
            _cell('Кол-во', tableHeaderStyle, align: pw.TextAlign.center),
            _cell('Цена', tableHeaderStyle, align: pw.TextAlign.right),
            _cell('Сумма', tableHeaderStyle, align: pw.TextAlign.right),
            _cell('Гарантия', tableHeaderStyle, align: pw.TextAlign.center),
          ],
        ),
      ];

      for (int i = 0; i < safeItems.length; i++) {
        final item = safeItems[i];
        final String itemName = item['name'] as String;
        final String barcode = item['barcode'] as String;
        final String fullName =
            barcode.isNotEmpty ? '$itemName\n(Арт.: $barcode)' : itemName;
        final String cond = item['condition'] as String;
        final int qty = item['quantity'] as int;
        final double unitPrice = item['price'] as double;
        final double lineTotal = unitPrice * qty;
        final int wDays = item['warranty_days'] as int;
        final wInfo = computeWarrantyInfo(
          days: wDays,
          startDate: warrantyBaseDate,
        );

        tableRows.add(
          pw.TableRow(
            children: [
              _cell('${i + 1}', tableCellStyle, align: pw.TextAlign.center),
              _cell(fullName, tableCellStyle),
              _cell(cond, tableCellStyle, align: pw.TextAlign.center),
              _cell('$qty', tableCellStyle, align: pw.TextAlign.center),
              _cell(formatStorePrice(unitPrice), tableCellStyle,
                  align: pw.TextAlign.right),
              _cell(formatStorePrice(lineTotal), tableHeaderStyle,
                  align: pw.TextAlign.right),
              _cell(wInfo.pdfShortLabel, tableCellStyle,
                  align: pw.TextAlign.center),
            ],
          ),
        );
      }

      if (safeItems.isEmpty) {
        final fallbackTitle =
            (orderData['problem'] ?? 'Заказ из магазина').toString().trim();
        final wInfo = computeWarrantyInfo(
          days: maxItemWarrantyDays,
          startDate: warrantyBaseDate,
        );
        tableRows.add(
          pw.TableRow(
            children: [
              _cell('1', tableCellStyle, align: pw.TextAlign.center),
              _cell(fallbackTitle, tableCellStyle),
              _cell('—', tableCellStyle, align: pw.TextAlign.center),
              _cell('1', tableCellStyle, align: pw.TextAlign.center),
              _cell(formatOrderAmount(totalPrice), tableCellStyle,
                  align: pw.TextAlign.right),
              _cell(formatOrderAmount(totalPrice), tableHeaderStyle,
                  align: pw.TextAlign.right),
              _cell(wInfo.pdfShortLabel, tableCellStyle,
                  align: pw.TextAlign.center),
            ],
          ),
        );
      }

      doc.addPage(
        pw.MultiPage(
          pageTheme: pw.PageTheme(
            pageFormat: PdfPageFormat.a4,
            margin: const pw.EdgeInsets.fromLTRB(34, 28, 34, 30),
            theme: theme,
          ),
          footer: (ctx) => pw.Align(
            alignment: pw.Alignment.centerRight,
            child: pw.Text(
              '${requisites.name} • Документ № $docNumber • Стр. ${ctx.pageNumber} из ${ctx.pagesCount}',
              style: mutedStyle,
            ),
          ),
          build: (ctx) => [
            buildHeader(),
            pw.SizedBox(height: 12),
            pw.Table(
              border: pw.TableBorder.all(color: lineColor, width: 0.7),
              columnWidths: const {
                0: pw.FixedColumnWidth(120),
                1: pw.FlexColumnWidth(),
              },
              children: clientRows,
            ),
            pw.SizedBox(height: 12),
            pw.Text('Состав заказа', style: sectionTitleStyle),
            pw.SizedBox(height: 6),
            pw.Table(
              border: pw.TableBorder.all(color: lineColor, width: 0.7),
              columnWidths: const {
                0: pw.FixedColumnWidth(24),
                1: pw.FlexColumnWidth(3.6),
                2: pw.FixedColumnWidth(46),
                3: pw.FixedColumnWidth(40),
                4: pw.FixedColumnWidth(58),
                5: pw.FixedColumnWidth(62),
                6: pw.FixedColumnWidth(88),
              },
              children: tableRows,
            ),
            pw.SizedBox(height: 12),
            buildFinanceSummary(),
            pw.SizedBox(height: 14),
            pw.Container(
              padding: const pw.EdgeInsets.all(10),
              decoration: pw.BoxDecoration(
                border: pw.Border.all(color: lineColor, width: 0.8),
                borderRadius: pw.BorderRadius.circular(4),
              ),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text('Условия гарантии', style: sectionTitleStyle),
                  pw.SizedBox(height: 4),
                  pw.Text(
                    maxItemWarrantyDays <= 0
                        ? 'На позиции со статусом «Стартовая» проверка работоспособности, комплектности и внешнего вида выполняется при получении товара. Последующие претензии по механическим повреждениям и условиям эксплуатации не принимаются.'
                        : 'Гарантийный срок указан индивидуально для каждой позиции в таблице выше и отсчитывается с даты выдачи ($docDateStr). Гарантия действует при сохранении заводских пломб/серийных номеров, товарного чека и отсутствии следов механических повреждений, влаги, перегрева или неквалифицированного вмешательства. Для позиций «Стартовая» проверка осуществляется при получении.',
                    style: mutedStyle,
                  ),
                ],
              ),
            ),
            pw.SizedBox(height: 12),
            buildSignatureBlock(store: true),
          ],
        ),
      );
    } else {
      // === ШАБЛОН 1: АКТ ВЫПОЛНЕННЫХ РАБОТ И ГАРАНТИЙНЫЙ ТАЛОН (УСЛУГИ / РЕМОНТ) ===
      final String deviceType =
          (orderData['device_type'] ?? 'Оборудование').toString().trim();
      final String problem = (orderData['problem'] ?? '—').toString().trim();
      final String jobDetails =
          (orderData['job_details'] ?? orderData['admin_comment'] ?? '')
              .toString()
              .trim();
      final String masterName =
          (orderData['master_name'] ?? orderData['assigned_master_name'] ?? '')
              .toString()
              .trim();

      final int warrantyDays = parseWarrantyDays(orderData['warranty_days']);
      final WarrantyInfo warrantyInfo = computeWarrantyInfo(
        days: warrantyDays,
        startDate: warrantyBaseDate,
      );

      final infoRows = <pw.TableRow>[
        if (orgName.isNotEmpty) buildInfoRow('Организация', orgName),
        buildInfoRow(
          orgName.isNotEmpty ? 'Контактное лицо' : 'Заказчик',
          pdfClientFullName,
        ),
        buildInfoRow('Телефон', clientPhone.isNotEmpty ? clientPhone : '—'),
        if (address.isNotEmpty) buildInfoRow('Адрес', address),
        buildInfoRow('Устройство / категория',
            deviceType.isNotEmpty ? deviceType : '—'),
        buildInfoRow('Заявленная задача', problem.isNotEmpty ? problem : '—'),
        if (masterName.isNotEmpty) buildInfoRow('Исполнитель', masterName),
      ];

      doc.addPage(
        pw.MultiPage(
          pageTheme: pw.PageTheme(
            pageFormat: PdfPageFormat.a4,
            margin: const pw.EdgeInsets.fromLTRB(34, 28, 34, 30),
            theme: theme,
          ),
          footer: (ctx) => pw.Align(
            alignment: pw.Alignment.centerRight,
            child: pw.Text(
              '${requisites.name} • Документ № $docNumber • Стр. ${ctx.pageNumber} из ${ctx.pagesCount}',
              style: mutedStyle,
            ),
          ),
          build: (ctx) => [
            buildHeader(),
            pw.SizedBox(height: 12),
            pw.Table(
              border: pw.TableBorder.all(color: lineColor, width: 0.7),
              columnWidths: const {
                0: pw.FixedColumnWidth(135),
                1: pw.FlexColumnWidth(),
              },
              children: infoRows,
            ),
            pw.SizedBox(height: 12),
            pw.Text('Выполненные работы и материалы', style: sectionTitleStyle),
            pw.SizedBox(height: 6),
            pw.Container(
              width: double.infinity,
              padding: const pw.EdgeInsets.all(10),
              decoration: pw.BoxDecoration(
                border: pw.Border.all(color: lineColor, width: 0.8),
                borderRadius: pw.BorderRadius.circular(4),
              ),
              child: pw.Text(
                jobDetails.isNotEmpty ? jobDetails : problem,
                style: bodyStyle,
              ),
            ),
            pw.SizedBox(height: 12),
            buildFinanceSummary(),
            pw.SizedBox(height: 14),
            pw.Container(
              padding: const pw.EdgeInsets.all(10),
              decoration: pw.BoxDecoration(
                border: pw.Border.all(color: lineColor, width: 0.8),
                borderRadius: pw.BorderRadius.circular(4),
              ),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Row(
                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                    children: [
                      pw.Text('Гарантийные обязательства',
                          style: sectionTitleStyle),
                      pw.Text(
                        warrantyInfo.isStarter
                            ? 'Стартовая (проверка при выдаче)'
                            : 'Срок: ${warrantyInfo.pdfShortLabel}',
                        style: bodyBoldStyle,
                      ),
                    ],
                  ),
                  pw.SizedBox(height: 5),
                  pw.Text(
                    warrantyInfo.isStarter
                        ? 'На выполненные работы установлена стартовая гарантия: проверка работоспособности оборудования и качества работ выполнена в присутствии заказчика при выдаче. Данный акт подтверждает отсутствие претензий на момент передачи.'
                        : 'Гарантия действует в течение ${warrantyInfo.days} календарных дней с даты выдачи (${formatWarrantyDate(warrantyInfo.startDate ?? warrantyBaseDate)}, до ${formatWarrantyDate(warrantyInfo.expiryDate ?? warrantyBaseDate)}) и распространяется на указанные в акте выполненные работы и установленные комплектующие при сохранении гарантийных пломб и отсутствии следов механических повреждений, попадания влаги, скачков напряжения или постороннего вмешательства.',
                    style: mutedStyle,
                  ),
                ],
              ),
            ),
            pw.SizedBox(height: 14),
            buildSignatureBlock(store: false),
          ],
        ),
      );
    }

    return doc.save();
  }

  static pw.Widget _cell(
    String text,
    pw.TextStyle style, {
    pw.TextAlign align = pw.TextAlign.left,
  }) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 5),
      child: pw.Text(text, style: style, textAlign: align),
    );
  }
}

/// Экран предпросмотра, печати и сохранения/отправки фирменного A4 PDF.
class PdfDocumentPreviewScreen extends StatelessWidget {
  final String docNumber;
  final bool isStoreOrder;
  final Map<String, dynamic> orderData;
  final CompanyPdfRequisites requisites;
  final PdfDocumentOptions options;
  final String effectiveAddress;

  const PdfDocumentPreviewScreen({
    super.key,
    required this.docNumber,
    required this.isStoreOrder,
    required this.orderData,
    required this.requisites,
    required this.options,
    this.effectiveAddress = '',
  });

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final String fileName = PdfDocumentService.buildPdfFileName(
      isStoreOrder: isStoreOrder,
      docNumber: docNumber,
    );

    return Scaffold(
      backgroundColor: c.background,
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              isStoreOrder ? 'Товарный чек (PDF)' : 'Акт / Гарантийник (PDF)',
              style: const TextStyle(fontSize: 16),
            ),
            Text(
              '№ $docNumber',
              style: TextStyle(fontSize: 12, color: c.textSecondary),
            ),
          ],
        ),
      ),
      body: SafeArea(
        top: false,
        child: ResponsiveBody(
          preset: ResponsivePreset.wide,
          child: PdfPreview(
            pdfFileName: fileName,
            initialPageFormat: PdfPageFormat.a4,
            allowPrinting: true,
            allowSharing: true,
            canChangePageFormat: false,
            canChangeOrientation: false,
            canDebug: false,
            loadingWidget: Center(
              child: CircularProgressIndicator(color: c.accent),
            ),
            build: (format) => PdfDocumentService.buildOrderPdfBytes(
              orderData: orderData,
              docNumber: docNumber,
              requisites: requisites,
              options: options,
              effectiveAddress: effectiveAddress,
            ),
          ),
        ),
      ),
    );
  }
}
