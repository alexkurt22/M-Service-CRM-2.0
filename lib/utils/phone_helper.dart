/// Единая валидация и нормализация туркменских мобильных номеров (+993).
/// Разрешённые коды операторов: 60–65, 70–72 + 6 цифр.
const List<String> kValidTmOperatorCodes = [
  '60',
  '61',
  '62',
  '63',
  '64',
  '65',
  '70',
  '71',
  '72',
];

final RegExp kTmShortPhoneRegex = RegExp(r'^(6[0-5]|7[0-2])\d{6}$');

final RegExp kTmPhoneExtractRegex = RegExp(
  r'(\+?993|8)?[\s\-]?\(?(6[0-5]|7[0-2])\)?[\s\-]?(\d{2})[\s\-]?(\d{2})[\s\-]?(\d{2})',
);

/// Проверяет 8-значную часть номера (без +993).
bool isValidTmShortPhone(String digits8) {
  return kTmShortPhoneRegex.hasMatch(digits8.trim());
}

/// Нормализует произвольный ввод (+993..., 993..., 8..., 65XXXXXX)
/// к единому формату '+993XXXXXXXX'. Возвращает null, если номер некорректен.
String? normalizeTmPhone(String raw) {
  String digits = raw.replaceAll(RegExp(r'\D'), '');

  if (digits.length == 11 && digits.startsWith('993')) {
    digits = digits.substring(3);
  } else if (digits.length == 9 && digits.startsWith('8')) {
    digits = digits.substring(1);
  }

  if (!kTmShortPhoneRegex.hasMatch(digits)) {
    return null;
  }

  return '+993$digits';
}
