part of 'voice.dart';

const _unifiedMenuOpeners = {'открой', 'открыть', 'откройте'};
const _unifiedMenuCourtesy = {
  'ну',
  'так',
  'пожалуйста',
  'давай',
  'давайте',
  'можешь',
  'можете',
  'мне',
  'сейчас',
  'теперь',
};

/// A conservative fallback for otherwise-unrecognized, complete menu phrases.
/// A section needs an explicit opener and a complete catalog label. A small
/// whitelist of surrounding courtesy words permits natural requests, without
/// mining a command out of ordinary speech, alternatives or a data tail.
/// The caller supplies only sections actually available on the current menu.
Command? parseUnifiedMenuCommand(String phrase, Set<Command> allowed) {
  if (allowed.isEmpty || phrase.length > 256) return null;
  final words = _key(phrase).split(' ');
  if (words.length < 2 || words.length > 24) return null;
  final openers = <int>[
    for (var i = 0; i < words.length; i++)
      if (_unifiedMenuOpeners.contains(words[i])) i,
  ];
  if (openers.length != 1) return null;
  final opener = openers.single;
  if (!words.take(opener).every(_unifiedMenuCourtesy.contains)) return null;
  final tail = words.skip(opener + 1).toList();
  final candidates = <Command>{};
  // Resolve the complete label against all menu sections before looking at
  // the allowed subset: disallowed alternatives never break an ambiguity tie.
  for (final section in _sections.entries) {
    for (final label in section.value) {
      final names = _key(label).split(' ');
      if (tail.length < names.length) continue;
      if (tail.take(names.length).join(' ') != names.join(' ')) continue;
      if (!tail.skip(names.length).every(_unifiedMenuCourtesy.contains)) {
        continue;
      }
      candidates.add(section.key);
    }
  }
  if (candidates.length != 1) return null;
  final command = candidates.single;
  return allowed.contains(command) ? command : null;
}
