import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/voice_data.dart';

void main() {
  test('complete purchase item sequence with punctuation and without it', () {
    for (final phrase in [
      'черри 3 пака, помидор 2 кг',
      'черри три пака помидор два кг',
      'черри 3 пака. помидор 2 кг',
    ]) {
      final result = parseVoiceLines(phrase)!;
      expect(result, hasLength(2));
      expect(result[0].product, 'черри');
      expect(result[0].quantity, 3);
      expect(normalizeVoiceUnit(result[0].unit!), 'пак');
      expect(result[1].product, 'помидор');
      expect(result[1].quantity, 2);
      expect(normalizeVoiceUnit(result[1].unit!), 'кг');
    }
  });

  test('decimal forms and exact quantity-only commands', () {
    for (final phrase in [
      '25 точка 7',
      '25 и 7',
      '25 целых 7 десятых',
      '25,7',
      '25.7',
      'двадцать пять точка семь',
      'двадцать пять и семь',
    ]) {
      final line = parseVoiceLines(phrase)!.single;
      expect(line.product, '');
      expect(line.quantity, closeTo(25.7, 0.000001));
      expect(line.unit, isNull);
    }
    expect(
      parseVoiceLines('молоко 25 целых 7 сотых литра')!.single.quantity,
      closeTo(25.07, 0.000001),
    );
    expect(
      parseVoiceLines('25 точка 07')!.single.quantity,
      closeTo(25.07, 0.000001),
    );
    expect(parseVoiceLines('ноль кг')!.single.quantity, 0);
    expect(parseVoiceLines('мука сто двадцать пять кг')!.single.quantity, 125);
    expect(
      parseVoiceLines('мука две тысячи триста сорок пять кг')!.single.quantity,
      2345,
    );
  });

  test(
    'dynamic unit names are matched exactly, standard inflections normalized',
    () {
      final lines = parseVoiceLines(
        'торт 3 большие пачки помидор 2 килограмма',
        unitNames: ['большие пачки'],
      )!;
      expect(lines[0].unit, 'большие пачки');
      expect(lines[1].quantity, 2);
      expect(normalizeVoiceUnit(lines[1].unit!), 'кг');
      expect(normalizeVoiceUnit('пака'), normalizeVoiceUnit('пакетов'));
      expect(normalizeVoiceUnit('килограмм'), 'кг');
      expect(normalizeVoiceUnit('граммов'), 'г');
      expect(normalizeVoiceUnit('литров'), 'л');
      expect(normalizeVoiceUnit('штуки'), 'шт');
      expect(normalizeVoiceUnit('kg'), 'кг');
      expect(normalizeVoiceUnit('g'), 'г');
      expect(normalizeVoiceUnit('l'), 'л');
      expect(normalizeVoiceUnit('ml'), 'мл');
      expect(normalizeVoiceUnit('pcs'), 'шт');
      expect(normalizeVoiceUnit('кг'), isNot(normalizeVoiceUnit('г')));
      expect(normalizeVoiceUnit('кг'), isNot(normalizeVoiceUnit('л')));
      expect(normalizeVoiceUnit('упаковка'), isNot(normalizeVoiceUnit('пак')));
    },
  );

  test(
    'rejects invalid full phrases, unsupported operations, and uncertain split',
    () {
      for (final phrase in [
        '',
        'черри',
        'черри три неизвестницы',
        'черри 3 кг помидор',
        'черри 3 помидор 2 кг',
        'черри 3 кг, помидор',
        'черри 3 кг, отправь',
        'удали черри 3 кг',
        '25 и 6 плюс 32 и 8 плюс 18 умножить на 28',
        '-2 кг',
        'минус пять кг',
        '2+3 кг',
        'NaN кг',
        '25 целых 17 десятых',
        '25 и',
        '25 точка',
        '1e100 кг',
        '2 3 кг',
        'черри 3 кг 5 кг',
        '1000001 кг',
      ]) {
        expect(parseVoiceLines(phrase), isNull, reason: phrase);
      }
    },
  );

  test('explicit qualifiers keep rows distinct and do not infer missing qualifiers', () {
    final line = parseVoiceLines(
      'черри 3 пака склад 2 F место холодильник поставщик Грифон',
    )!.single;
    expect(line.product, 'черри');
    expect(line.warehouse, '2 f');
    expect(line.location, 'холодильник');
    expect(line.supplier, 'грифон');
    final rows = <Map<String, Object?>>[
      {
        'id': 1,
        'product_name_snapshot': 'Черри',
        'warehouse_name_snapshot': 'Линейная 2Ф',
        'location_name_snapshot': 'Холодильник',
        'supplier_name_snapshot': 'Грифон',
      },
      {
        'id': 2,
        'product_name_snapshot': 'Черри',
        'warehouse_name_snapshot': 'Линейная 2К2',
        'location_name_snapshot': 'Холодильник',
        'supplier_name_snapshot': 'Грифон',
      },
      {
        'id': 3,
        'product_name_snapshot': 'Черри',
        'warehouse_name_snapshot': 'Линейная 2Ф',
        'location_name_snapshot': 'Полка',
        'supplier_name_snapshot': 'Грифон',
      },
    ];
    expect(matchVoiceRows(line, rows).map((r) => r['id']), [1]);
    expect(
      matchVoiceRows(parseVoiceLines('черри 3 пака')!.single, rows),
      hasLength(3),
    );
    expect(
      matchVoiceRows(
        parseVoiceLines('черри 3 пака склад 2 K 2')!.single,
        rows,
      ).single['id'],
      2,
    );
    expect(
      matchVoiceRows(
        parseVoiceLines('черри три пака склад два эф')!.single,
        rows,
      ).map((r) => r['id']),
      [1, 3],
    );
    expect(
      matchVoiceRows(
        parseVoiceLines('черри три пака склад два ка два')!.single,
        rows,
      ).single['id'],
      2,
    );
    expect(parseVoiceLines('черри 3 пака склад'), isNull);
  });

  test(
    'exact product name wins only when unique, prefixes preserve ambiguity',
    () {
      final rows = <Map<String, Object?>>[
        {'id': 1, 'product_name_snapshot': 'Упаковка круассан'},
        {'id': 2, 'product_name_snapshot': 'Упаковка круассан мини'},
        {'id': 3, 'product_name_snapshot': 'Упаковка эклер'},
      ];
      expect(
        matchVoiceRows(
          parseVoiceLines('Упаковка круассан 2 шт')!.single,
          rows,
        ).single['id'],
        1,
      );
      expect(
        matchVoiceRows(parseVoiceLines('упа кру 2 шт')!.single, rows),
        hasLength(2),
      );
      expect(
        matchVoiceRows(parseVoiceLines('кру упа 2 шт')!.single, rows),
        hasLength(2),
      );
      expect(
        matchVoiceRows(
          parseVoiceLines('упа экл 2 шт')!.single,
          rows,
        ).single['id'],
        3,
      );
      expect(
        matchVoiceRows(parseVoiceLines('упа ябл 2 шт')!.single, rows),
        isEmpty,
      );
    },
  );
  test('explicit percent never matches a larger number or other unit', () {
    final line = parseVoiceLines('слив 33% 2 кг')!.single;
    final rows = <Map<String, Object?>>[
      {'id': 1, 'product_name_snapshot': 'Сливки 330 мл'},
      {'id': 2, 'product_name_snapshot': 'Сливки 33 кг'},
      {'id': 3, 'product_name_snapshot': 'Сливки 33,5%'},
      {'id': 4, 'product_name_snapshot': 'Сливки 133%'},
      {'id': 5, 'product_name_snapshot': 'Сливки 33 %'},
      {'id': 6, 'product_name_snapshot': 'Сливки 33% жирность'},
    ];
    expect(matchVoiceRows(line, rows).map((r) => r['id']), [5, 6]);
    expect(matchVoiceRows(line, rows.take(4).toList()), isEmpty);
    expect(
      matchVoiceRows(
        parseVoiceLines('слив 33.5% 2 кг')!.single,
        rows,
      ).single['id'],
      3,
    );
  });
}
