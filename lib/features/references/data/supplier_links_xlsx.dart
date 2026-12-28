import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

/// The Excel dependency does not read standard inline strings created by
/// openpyxl, and emits an A1 dimension for populated sheets. Handle the
/// narrow interchange format directly and keep the existing Excel exporter.
class SupplierLinksXlsx {
  static const _workbookPath = 'xl/workbook.xml';
  static const _relationshipPath = 'xl/_rels/workbook.xml.rels';

  static Iterable<XmlElement> _elements(XmlNode node, String local) => node
      .descendants
      .whereType<XmlElement>()
      .where((e) => e.name.local == local);
  static XmlDocument _xml(Archive archive, String path) {
    final file = archive.findFile(path);
    if (file == null || !file.isFile) {
      throw FormatException('В Excel отсутствует $path.');
    }
    return XmlDocument.parse(utf8.decode(file.content as List<int>));
  }

  static String _resolve(String target) {
    final result = p.posix.normalize(
      target.startsWith('/') ? target.substring(1) : p.posix.join('xl', target),
    );
    if (result.startsWith('../') || !result.startsWith('xl/')) {
      throw const FormatException('Некорректная ссылка на лист Excel.');
    }
    return result;
  }

  static Map<String, String> _sheets(Archive archive) {
    final relationships = _xml(archive, _relationshipPath);
    final rels = <String, String>{};
    for (final r in _elements(relationships, 'Relationship')) {
      final id = r.getAttribute('Id');
      final target = r.getAttribute('Target');
      if (id == null ||
          target == null ||
          r.getAttribute('TargetMode') == 'External') {
        continue;
      }
      if ((r.getAttribute('Type') ?? '').endsWith('/worksheet')) {
        rels[id] = _resolve(target);
      }
    }
    final result = <String, String>{};
    for (final e in _elements(_xml(archive, _workbookPath), 'sheet')) {
      final name = e.getAttribute('name');
      final id = e.attributes
          .where((a) => a.name.local == 'id')
          .firstOrNull
          ?.value;
      if (name == null || id == null || rels[id] == null) continue;
      if (result.containsKey(name)) {
        throw const FormatException('Повторяющийся лист Excel.');
      }
      result[name] = rels[id]!;
    }
    return result;
  }

  static String _string(XmlNode node) => _elements(node, 't')
      .where(
        (e) => !e.ancestors.whereType<XmlElement>().any(
          (a) => a.name.local == 'rPh',
        ),
      )
      .map((e) => e.innerText)
      .join();
  static List<String> _sharedStrings(Archive archive) {
    final rels = _xml(archive, _relationshipPath);
    final r = _elements(rels, 'Relationship')
        .where(
          (e) =>
              (e.getAttribute('Type') ?? '').endsWith('/sharedStrings') &&
              e.getAttribute('TargetMode') != 'External',
        )
        .firstOrNull;
    final target = r?.getAttribute('Target');
    if (target == null) return const [];
    return _elements(
      _xml(archive, _resolve(target)),
      'si',
    ).map(_string).toList();
  }

  static String _cellText(XmlElement cell, List<String> shared) {
    if (_elements(cell, 'f').isNotEmpty) {
      throw const FormatException('Формулы в листе связей запрещены.');
    }
    final type = cell.getAttribute('t');
    final value = _elements(cell, 'v').firstOrNull?.innerText;
    if (type == 'inlineStr') return _string(cell).trim();
    if (value == null || value.isEmpty) return '';
    if (type == 'str') return value.trim();
    if (type == 's') {
      final index = int.tryParse(value);
      if (index == null || index < 0 || index >= shared.length) {
        throw const FormatException('Некорректная строка Excel.');
      }
      return shared[index].trim();
    }
    throw const FormatException('Разрешён только текст, без формул и чисел.');
  }

  static List<List<String>> readRows(
    List<int> bytes,
    String name,
    int maxRows,
    int maxColumns,
  ) {
    final archive = ZipDecoder().decodeBytes(bytes);
    final sheet = _sheets(archive)[name];
    if (sheet == null) throw FormatException('Нет листа «$name».');
    final shared = _sharedStrings(archive);
    final rows = <int, List<String>>{};
    var lastRow = 0;
    final doc = _xml(archive, sheet);
    final cellReference = RegExp(r'^([A-Z]+)([1-9][0-9]*)$');
    for (final row in _elements(doc, 'row')) {
      final number = int.tryParse(row.getAttribute('r') ?? '');
      if (number == null ||
          number <= 0 ||
          number > maxRows ||
          rows.containsKey(number)) {
        throw const FormatException(
          'Некорректный номер строки Excel или слишком много строк.',
        );
      }
      final values = List.filled(maxColumns, '');
      final used = <int>{};
      for (final cell in row.children.whereType<XmlElement>().where(
        (e) => e.name.local == 'c',
      )) {
        final reference = cellReference.firstMatch(
          cell.getAttribute('r') ?? '',
        );
        if (reference == null || int.tryParse(reference.group(2)!) != number) {
          throw const FormatException('Некорректная ссылка на ячейку Excel.');
        }
        final letters = reference.group(1)!;
        var column = 0;
        for (final char in letters.codeUnits) {
          column = column * 26 + char - 64;
          if (column > maxColumns) break;
        }
        final value = _cellText(cell, shared);
        if (column > maxColumns) {
          if (value.isNotEmpty) {
            throw const FormatException('Лишние столбцы на листе «Связи».');
          }
          continue;
        }
        if (!used.add(column)) {
          throw const FormatException('Повторяющаяся ячейка Excel.');
        }
        values[column - 1] = value;
      }
      rows[number] = values;
      if (number > lastRow) lastRow = number;
    }
    return List.generate(
      lastRow,
      (i) => rows[i + 1] ?? List.filled(maxColumns, ''),
    );
  }

  static List<int> setDimensions(
    List<int> bytes,
    Map<String, String> dimensions,
  ) {
    final archive = ZipDecoder().decodeBytes(bytes);
    final names = _sheets(archive);
    final paths = <String, String>{};
    for (final entry in dimensions.entries) {
      final path = names[entry.key];
      if (path == null) throw StateError('Не найден лист ${entry.key}');
      paths[path] = entry.value;
    }
    final output = Archive();
    for (final file in archive.files) {
      final dimension = paths[file.name];
      if (dimension == null) {
        output.addFile(file);
        continue;
      }
      final xml = _xml(archive, file.name);
      final node = _elements(xml, 'dimension').firstOrNull;
      if (node == null) {
        throw StateError('Отсутствует размер листа ${file.name}');
      }
      node.setAttribute('ref', dimension);
      final content = utf8.encode(xml.toXmlString());
      output.addFile(ArchiveFile(file.name, content.length, content));
    }
    final encoded = ZipEncoder().encode(output);
    if (encoded == null || encoded.isEmpty) {
      throw StateError('Не удалось запаковать Excel.');
    }
    return encoded;
  }
}
