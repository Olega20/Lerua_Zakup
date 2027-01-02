import 'package:flutter_test/flutter_test.dart';
import 'package:lerua_zakup/core/search/prefix_search.dart';

void main() {
  test(
    'matches all independent word prefixes, case and punctuation normalized',
    () {
      expect(PrefixSearch('УПА кру').matches('Упаковка круассан'), isTrue);
      expect(PrefixSearch('  КРУ\tупа ').matches('Упаковка круассан'), isTrue);
      expect(PrefixSearch('ло ки').matches('Лосось на киш'), isTrue);
      expect(
        PrefixSearch('ма сли вы').matches('Масло сливочное высшее качество'),
        isTrue,
      );
      expect(PrefixSearch('мед-цвет').matches('Мёд цветочный'), isTrue);
      expect(PrefixSearch('упа ябл').matches('Упаковка круассан'), isFalse);
      expect(PrefixSearch('паковка кру').matches('Упаковка круассан'), isFalse);
      expect(PrefixSearch('упа кру').matches('Упаковка эклер'), isFalse);
      expect(PrefixSearch(' ').matches(''), isTrue);
    },
  );
  test('identifier fields maintain literal and multi-part matching without searching arbitrary JSON', () {
    final row = {
      'name': 'Упаковка круассан',
      'moysklad_id': 'private-id',
      'raw_sync_json':
          '{"article":"XK 55","code":"AB-123","other":"secret-tag"}',
    };
    expect(PrefixSearch('AB-123').matchesReference(row), isTrue);
    expect(PrefixSearch('XK 55').matchesReference(row), isTrue);
    expect(PrefixSearch('123').matchesReference(row), isTrue);
    expect(PrefixSearch('secret').matchesReference(row), isFalse);
    expect(PrefixSearch('private-id').matchesReference(row), isFalse);
    expect(PrefixSearch('упа 123').matchesReference(row), isTrue);
    expect(PrefixSearch('AB-999').matchesReference(row), isFalse);
    expect(
      PrefixSearch('нет')
          .matchesReference({'name': 'Товар', 'raw_sync_json': 'malformed'}),
      isFalse,
    );
  });
  test(
    'one remote anchor preserves original identifier and strongest token',
    () {
      expect(PrefixSearch('цен упак').remoteAnchor, 'упак');
      expect(PrefixSearch(' Ёлка Лес ').remoteAnchor, 'Ёлка');
      expect(PrefixSearch('AB-123').remoteAnchor, 'AB-123');
    },
  );
}
