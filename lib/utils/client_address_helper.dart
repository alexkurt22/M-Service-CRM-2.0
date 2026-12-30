import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../screens/map_picker_screen.dart';
import '../theme/app_theme.dart';
import 'map_url_helper.dart';
import 'phone_helper.dart';

/// Один сохранённый адрес клиента (`clients/{phone}.addresses[]`).
/// Без лишних подписей («Дом / Работа») — только текстовый адрес и опциональная точка на карте.
class ClientAddress {
  final String id;
  final String address;
  final String mapUrl;
  final double? lat;
  final double? lng;

  const ClientAddress({
    required this.id,
    required this.address,
    this.mapUrl = '',
    this.lat,
    this.lng,
  });

  factory ClientAddress.create({
    String? id,
    required String address,
    String mapUrl = '',
    double? lat,
    double? lng,
  }) {
    final cleanAddr = address.trim();
    String cleanUrl = mapUrl.trim();
    double? resolvedLat = lat;
    double? resolvedLng = lng;

    if (cleanUrl.isNotEmpty && (resolvedLat == null || resolvedLng == null)) {
      final parsed = parseMapCoordinates(cleanUrl);
      if (parsed != null) {
        resolvedLat = parsed.lat;
        resolvedLng = parsed.lng;
      }
    } else if (cleanUrl.isEmpty && resolvedLat != null && resolvedLng != null) {
      cleanUrl = buildGoogleMapsPointUrl(resolvedLat, resolvedLng);
    }

    final cleanId = (id ?? '').trim();
    return ClientAddress(
      id: cleanId.isNotEmpty ? cleanId : generateClientAddressId(),
      address: cleanAddr,
      mapUrl: cleanUrl,
      lat: resolvedLat,
      lng: resolvedLng,
    );
  }

  factory ClientAddress.fromMap(
    Map<String, dynamic> map, {
    int fallbackIndex = 0,
  }) {
    final rawId = (map['id'] ?? '').toString().trim();
    final rawAddr = (map['address'] ?? '').toString().trim();
    final rawUrl =
        (map['address_map_url'] ?? map['map_url'] ?? '').toString().trim();
    final double? parsedLat = _parseCoordValue(map['lat']);
    final double? parsedLng = _parseCoordValue(map['lng']);

    return ClientAddress.create(
      id: rawId.isNotEmpty ? rawId : 'addr_idx_$fallbackIndex',
      address: rawAddr,
      mapUrl: rawUrl,
      lat: parsedLat,
      lng: parsedLng,
    );
  }

  String get effectiveMapUrl {
    final trimmed = mapUrl.trim();
    if (trimmed.isNotEmpty) return trimmed;
    if (lat != null && lng != null) {
      return buildGoogleMapsPointUrl(lat!, lng!);
    }
    return '';
  }

  double? get resolvedLat {
    if (lat != null) return lat;
    return parseMapCoordinates(mapUrl)?.lat;
  }

  double? get resolvedLng {
    if (lng != null) return lng;
    return parseMapCoordinates(mapUrl)?.lng;
  }

  bool get hasMapPoint => effectiveMapUrl.isNotEmpty;

  bool get isEmpty => address.trim().isEmpty && !hasMapPoint;

  String get displayText {
    final clean = address.trim();
    if (clean.isNotEmpty) return clean;
    if (hasMapPoint) return 'Точка на карте';
    return '';
  }

  ClientAddress copyWith({
    String? id,
    String? address,
    String? mapUrl,
    double? lat,
    double? lng,
    bool clearMapPoint = false,
  }) {
    if (clearMapPoint) {
      return ClientAddress.create(
        id: id ?? this.id,
        address: address ?? this.address,
        mapUrl: '',
        lat: null,
        lng: null,
      );
    }
    return ClientAddress.create(
      id: id ?? this.id,
      address: address ?? this.address,
      mapUrl: mapUrl ?? this.mapUrl,
      lat: lat ?? this.lat,
      lng: lng ?? this.lng,
    );
  }

  Map<String, dynamic> toMap() {
    final cleanAddr = address.trim();
    final cleanUrl = effectiveMapUrl;
    final rLat = resolvedLat;
    final rLng = resolvedLng;
    return {
      'id': id.trim().isNotEmpty ? id.trim() : generateClientAddressId(),
      'address': cleanAddr,
      if (cleanUrl.isNotEmpty) 'address_map_url': cleanUrl,
      if (rLat != null) 'lat': rLat,
      if (rLng != null) 'lng': rLng,
    };
  }
}

int _addressIdSeq = 0;

String generateClientAddressId() {
  _addressIdSeq++;
  return 'addr_${DateTime.now().microsecondsSinceEpoch}_$_addressIdSeq';
}

double? _parseCoordValue(dynamic raw) {
  if (raw == null) return null;
  if (raw is num) return raw.toDouble();
  final s = raw.toString().trim().replaceAll(',', '.');
  return double.tryParse(s);
}

/// Нормализация текста адреса для защиты от дублей.
String normalizeClientAddressText(String raw) {
  return raw
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAll(RegExp(r'[.,;]+$'), '')
      .trim();
}

/// Извлекает список адресов клиента с полной обратной совместимостью:
/// если `addresses` отсутствует или пуст, но заполнены старые поля `address` / `address_map_url`,
/// возвращает их как Адрес №1.
List<ClientAddress> parseClientAddresses(Map<String, dynamic>? clientData) {
  if (clientData == null) return const [];

  final rawList = clientData['addresses'];
  final List<ClientAddress> parsed = [];
  final Set<String> seenIds = {};

  if (rawList is List && rawList.isNotEmpty) {
    for (int i = 0; i < rawList.length; i++) {
      final item = rawList[i];
      if (item is! Map) continue;
      final map = Map<String, dynamic>.from(item);
      ClientAddress entry = ClientAddress.fromMap(map, fallbackIndex: i);
      if (entry.isEmpty) continue;
      if (seenIds.contains(entry.id)) {
        entry = entry.copyWith(id: '${entry.id}_$i');
      }
      seenIds.add(entry.id);
      parsed.add(entry);
    }
    if (parsed.isNotEmpty) return parsed;
  }

  // Обратная совместимость со старыми полями клиента
  final legacyAddr = (clientData['address'] ?? '').toString().trim();
  final legacyUrl = (clientData['address_map_url'] ?? '').toString().trim();
  final legacyLat = _parseCoordValue(clientData['lat']);
  final legacyLng = _parseCoordValue(clientData['lng']);

  final legacy = ClientAddress.create(
    id: 'legacy_0',
    address: legacyAddr,
    mapUrl: legacyUrl,
    lat: legacyLat,
    lng: legacyLng,
  );
  if (!legacy.isEmpty) {
    return [legacy];
  }
  return const [];
}

/// Формирует Firestore-payload для сохранения списка `addresses`
/// с обязательной синхронизацией индекса `0` со старыми полями `address` и `address_map_url`.
Map<String, dynamic> buildClientAddressesFirestorePayload(
  List<ClientAddress> addresses,
) {
  final List<ClientAddress> cleaned = [];
  final Set<String> seenIds = {};
  for (final item in addresses) {
    if (item.isEmpty) continue;
    String id = item.id.trim().isNotEmpty
        ? item.id.trim()
        : generateClientAddressId();
    while (seenIds.contains(id)) {
      id = generateClientAddressId();
    }
    seenIds.add(id);
    cleaned.add(item.copyWith(id: id));
  }

  final ClientAddress? primary = cleaned.isNotEmpty ? cleaned.first : null;
  return {
    'addresses': cleaned.map((a) => a.toMap()).toList(),
    'address': primary?.address.trim() ?? '',
    'address_map_url': primary?.effectiveMapUrl ?? '',
    'updated_at': FieldValue.serverTimestamp(),
  };
}

/// Добавляет или обновляет адрес в списке с защитой от дублей по нормализованному тексту:
/// - если такой текстовый адрес уже есть, но без точки на карте, а новая запись содержит точку —
///   обновляет координаты/ссылку у существующего адреса;
/// - если такой текстовый адрес уже есть и точка уже задана — дубль не создаётся;
/// - иначе добавляет адрес следующим элементом в список.
List<ClientAddress> mergeClientAddressIntoList(
  List<ClientAddress> existing, {
  required String address,
  required String mapUrl,
  bool overwriteExistingMapPoint = false,
}) {
  final list = List<ClientAddress>.from(existing);
  final candidate = ClientAddress.create(address: address, mapUrl: mapUrl);
  if (candidate.isEmpty) return list;

  final normText = normalizeClientAddressText(candidate.address);
  if (normText.isNotEmpty) {
    final idx = list.indexWhere(
      (a) => normalizeClientAddressText(a.address) == normText,
    );
    if (idx >= 0) {
      final current = list[idx];
      if (candidate.hasMapPoint &&
          (!current.hasMapPoint || overwriteExistingMapPoint)) {
        list[idx] = current.copyWith(
          mapUrl: candidate.effectiveMapUrl,
          lat: candidate.resolvedLat,
          lng: candidate.resolvedLng,
        );
      }
      return list;
    }
  } else if (candidate.hasMapPoint) {
    final alreadyHasUrl = list.any(
      (a) =>
          a.address.trim().isEmpty &&
          a.effectiveMapUrl == candidate.effectiveMapUrl,
    );
    if (alreadyHasUrl) return list;
  }

  list.add(candidate);
  return list;
}

/// Сохраняет переданный список адресов в профиль клиента (`clients/{clientDocId}`)
/// с автоматической синхронизацией 1-го адреса со старыми полями.
Future<void> saveClientAddressesList({
  required FirebaseFirestore db,
  required String clientDocId,
  required List<ClientAddress> addresses,
}) async {
  final cleanId = clientDocId.trim();
  if (cleanId.isEmpty) return;
  await db.collection('clients').doc(cleanId).set(
        buildClientAddressesFirestorePayload(addresses),
        SetOptions(merge: true),
      );
}

/// Автосохранение уточнённого/нового адреса из заказа в профиль клиента (`clients/{phone}.addresses`)
/// с защитой от дублей и обновлением координат у существующего адреса без точки.
Future<void> upsertAddressInClientProfile({
  required FirebaseFirestore db,
  required String rawPhone,
  required String address,
  required String mapUrl,
  bool overwriteExistingMapPoint = false,
}) async {
  final cleanAddr = address.trim();
  final cleanUrl = mapUrl.trim();
  if (cleanAddr.isEmpty && cleanUrl.isEmpty) return;

  final normPhone = normalizeTmPhone(rawPhone.trim()) ?? rawPhone.trim();
  if (normPhone.isEmpty) return;

  DocumentReference<Map<String, dynamic>> targetRef =
      db.collection('clients').doc(normPhone);
  DocumentSnapshot<Map<String, dynamic>> doc = await targetRef.get();

  if (!doc.exists) {
    final q = await db
        .collection('clients')
        .where('phone', isEqualTo: normPhone)
        .limit(1)
        .get();
    if (q.docs.isNotEmpty) {
      doc = q.docs.first;
      targetRef = doc.reference;
    }
  }

  final existing = parseClientAddresses(doc.data());
  final merged = mergeClientAddressIntoList(
    existing,
    address: cleanAddr,
    mapUrl: cleanUrl,
    overwriteExistingMapPoint: overwriteExistingMapPoint,
  );

  await targetRef.set(
    buildClientAddressesFirestorePayload(merged),
    SetOptions(merge: true),
  );
}

/// Компактная кнопка «Найти на карте» (отображается ТОЛЬКО если задана точка на карте).
class FindOnMapButton extends StatelessWidget {
  final String mapUrl;

  const FindOnMapButton({
    super.key,
    required this.mapUrl,
  });

  @override
  Widget build(BuildContext context) {
    final cleanUrl = mapUrl.trim();
    if (cleanUrl.isEmpty) return const SizedBox.shrink();

    final c = context.appColors;
    return Material(
      color: c.accent.withOpacity(0.11),
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => launchExternalMapUrl(context, cleanUrl),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: c.accent.withOpacity(0.45)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.map_outlined, size: 14, color: c.accentText),
              const SizedBox(width: 4),
              Text(
                'Найти на карте',
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: c.accentText,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Единая компактная строка адреса:
/// слева — текстовый адрес (с аккуратным переносом), прямо справа — кнопка «Найти на карте»
/// (только если задана точка) и опциональный trailing (меню/иконки).
class ClientAddressRow extends StatelessWidget {
  final ClientAddress item;
  final Widget? leading;
  final Widget? trailing;
  final bool selected;
  final VoidCallback? onTap;

  const ClientAddressRow({
    super.key,
    required this.item,
    this.leading,
    this.trailing,
    this.selected = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.appColors;
    final content = LayoutBuilder(
      builder: (context, constraints) {
        final bool stackMapBelow =
            item.hasMapPoint && constraints.maxWidth < 460;
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          decoration: BoxDecoration(
            color: selected ? c.accent.withOpacity(0.08) : c.surfaceSubtle,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected ? c.accent : c.border,
              width: selected ? 1.4 : 1.0,
            ),
          ),
          child: Row(
            crossAxisAlignment: stackMapBelow
                ? CrossAxisAlignment.start
                : CrossAxisAlignment.center,
            children: [
              if (leading != null) ...[
                Padding(
                  padding: EdgeInsets.only(top: stackMapBelow ? 2 : 0),
                  child: leading!,
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      item.displayText,
                      softWrap: true,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight:
                            selected ? FontWeight.w700 : FontWeight.w600,
                        color: c.textPrimary,
                        height: 1.3,
                      ),
                    ),
                    if (stackMapBelow) ...[
                      const SizedBox(height: 6),
                      FindOnMapButton(mapUrl: item.effectiveMapUrl),
                    ],
                  ],
                ),
              ),
              if (item.hasMapPoint && !stackMapBelow) ...[
                const SizedBox(width: 8),
                FindOnMapButton(mapUrl: item.effectiveMapUrl),
              ],
              if (trailing != null) ...[
                const SizedBox(width: 2),
                trailing!,
              ],
            ],
          ),
        );
      },
    );

    if (onTap == null) return content;
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: content,
      ),
    );
  }
}

/// Единый диалог добавления или редактирования адреса (текстовый адрес + опциональная точка на карте).
/// Без поля подписи («Дом / Работа»).
Future<ClientAddress?> showClientAddressEditorDialog({
  required BuildContext context,
  ClientAddress? initial,
  String? title,
}) async {
  final addrCtrl = TextEditingController(text: initial?.address ?? '');
  final mapCtrl = TextEditingController(text: initial?.effectiveMapUrl ?? '');
  String? errorText;

  final ClientAddress? result = await showDialog<ClientAddress>(
    context: context,
    builder: (ctx) => SafeArea(
      child: StatefulBuilder(
        builder: (dialogCtx, setDlgState) {
          final c = dialogCtx.appColors;
          final bool hasMap = mapCtrl.text.trim().isNotEmpty;

          return AlertDialog(
            title: Text(
              title ??
                  (initial == null ? 'Новый адрес' : 'Редактировать адрес'),
              style: AppTheme.displayStyle(
                fontSize: 17.5,
                fontWeight: FontWeight.w700,
                color: c.textPrimary,
              ),
            ),
            content: SizedBox(
              width: 420,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      controller: addrCtrl,
                      maxLines: 3,
                      minLines: 1,
                      autofocus: true,
                      style: TextStyle(color: c.textPrimary),
                      onChanged: (_) {
                        if (errorText != null) {
                          setDlgState(() => errorText = null);
                        }
                      },
                      decoration: const InputDecoration(
                        labelText: 'Адрес',
                        hintText: 'Например: 11 мкр, дом 15, кв 42',
                        prefixIcon: Icon(Icons.location_on_outlined),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: mapCtrl,
                      keyboardType: TextInputType.url,
                      style: TextStyle(color: c.textPrimary),
                      onChanged: (_) => setDlgState(() => errorText = null),
                      decoration: InputDecoration(
                        labelText: 'Точка на карте / ссылка (необязательно)',
                        hintText: 'https://maps.google.com/... или 37.95, 58.38',
                        prefixIcon: const Icon(Icons.map_outlined),
                        suffixIcon: hasMap
                            ? IconButton(
                                tooltip: 'Очистить точку на карте',
                                icon: Icon(
                                  Icons.close_rounded,
                                  size: 18,
                                  color: c.danger,
                                ),
                                onPressed: () =>
                                    setDlgState(() => mapCtrl.clear()),
                              )
                            : null,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      alignment: WrapAlignment.start,
                      children: [
                        OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: c.accentText,
                            side: BorderSide(color: c.accent.withOpacity(0.6)),
                          ),
                          onPressed: () async {
                            final pickedUrl = await Navigator.push<String>(
                              ctx,
                              MaterialPageRoute(
                                builder: (_) => MapPickerScreen(
                                  initialMapUrl: mapCtrl.text.trim(),
                                ),
                              ),
                            );
                            if (pickedUrl != null &&
                                pickedUrl.trim().isNotEmpty) {
                              setDlgState(() {
                                mapCtrl.text = pickedUrl.trim();
                                errorText = null;
                              });
                            }
                          },
                          icon: const Icon(
                            Icons.add_location_alt_outlined,
                            size: 18,
                          ),
                          label: Text(
                            hasMap
                                ? 'Изменить точку на карте'
                                : 'Выбрать на карте',
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                    if (errorText != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        errorText!,
                        style: TextStyle(
                          color: c.danger,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child:
                    Text('Отмена', style: TextStyle(color: c.textSecondary)),
              ),
              ElevatedButton(
                onPressed: () {
                  final text = addrCtrl.text.trim();
                  final url = mapCtrl.text.trim();
                  if (text.isEmpty && url.isEmpty) {
                    setDlgState(
                      () => errorText = 'Укажите адрес или выберите точку на карте',
                    );
                    return;
                  }
                  final created = ClientAddress.create(
                    id: initial?.id,
                    address: text,
                    mapUrl: url,
                  );
                  Navigator.pop(ctx, created);
                },
                child: const Text('Сохранить'),
              ),
            ],
          );
        },
      ),
    ),
  );

  Future.delayed(const Duration(milliseconds: 300), () {
    addrCtrl.dispose();
    mapCtrl.dispose();
  });

  return result;
}
