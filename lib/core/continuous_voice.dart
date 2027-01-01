part of 'voice.dart';

/// A bounded, time-aligned matcher for optional navigation inside speech.
/// Inputs are local TinyASR word hypotheses, never recorded audio. Nothing
/// here can confirm a prompt, submit a document, or bypass a VoiceTarget.
class _NavWord {
  const _NavWord(this.text, this.start, this.end);
  final String text;
  final int start, end;
}

class _NavCandidate {
  const _NavCandidate(this.command, this.warehouse, this.start, this.end);
  final Command? command;
  final bool warehouse;
  final int start, end;
  bool sameAction(_NavCandidate other) =>
      command == other.command && warehouse == other.warehouse;
  bool sameOccurrence(_NavCandidate other) {
    final overlap =
        (end < other.end ? end : other.end) -
        (start > other.start ? start : other.start);
    final duration =
        (end - start < other.end - other.start
                ? end - start
                : other.end - other.start)
            .clamp(1, 1000000);
    return ((start - other.start).abs() <= 160 &&
            (end - other.end).abs() <= 280) ||
        overlap > duration * .60;
  }
}

class _NavBatch {
  const _NavBatch(this.all, this.fresh);
  final List<_NavCandidate> all, fresh;
}

class _ContinuousScanner {
  List<_NavCandidate> _previous = [];
  final _used = <_NavCandidate>[];
  int _latest = -1;
  void contextChanged() => _previous = [];
  void reset() {
    contextChanged();
    _used.clear();
    _latest = -1;
  }

  _NavBatch observe(
    String payload, {
    required bool committed,
    bool settled = false,
  }) {
    if (payload.length > 16384) return const _NavBatch([], []);
    final words = <_NavWord>[];
    try {
      final raw = jsonDecode(payload);
      if (raw is! List || raw.length > 128) return const _NavBatch([], []);
      for (final entry in raw) {
        if (entry is! Map ||
            entry['text'] is! String ||
            entry['start'] is! num ||
            entry['end'] is! num)
          continue;
        final start = (entry['start'] as num).toDouble();
        final end = (entry['end'] as num).toDouble();
        if (!start.isFinite ||
            !end.isFinite ||
            start < 0 ||
            end < start ||
            end > 86400)
          continue;
        final text = _key(entry['text'] as String);
        if (text.isEmpty || text.contains(' ') || text.length > 64) continue;
        final word = _NavWord(
          text,
          (start * 1000).round(),
          (end * 1000).round(),
        );
        if (words.any(
          (w) => w.text == word.text && (w.start - word.start).abs() < 80,
        ))
          continue;
        words.add(word);
      }
    } catch (_) {
      return const _NavBatch([], []);
    }
    words.sort((a, b) => a.start.compareTo(b.start));
    final candidates = <_NavCandidate>[];
    const openers = {'открыть', 'открой', 'откройте'};
    for (var i = 0; i < words.length; i++) {
      final word = words[i];
      if ((i > 0 && words[i - 1].text == 'не') ||
          (i > 1 &&
              words[i - 2].text == 'не' &&
              const {
                'надо',
                'нужно',
                'открывай',
                'открой',
                'открывать',
                'открыть',
              }.contains(words[i - 1].text))) {
        continue;
      }
      Command? command;
      var warehouse = false;
      var end = word.end;
      if (openers.contains(word.text) && i + 1 < words.length) {
        final next = words[i + 1];
        // Never assemble a command across a long pause.
        if (next.start - word.end > 800) continue;
        if (next.text == 'склад' || next.text == 'склады') {
          warehouse = true;
          end = next.end;
          i++;
        } else {
          command = parseCommand('${word.text} ${next.text}');
          if (command != null &&
              command != Command.next &&
              command != Command.back) {
            end = next.end;
            i++;
          } else {
            command = null;
          }
        }
      } else if (word.text == 'далее') {
        command = Command.next;
      } else if (word.text == 'назад' || (committed && word.text == 'наза')) {
        command = Command.back;
      } else if (word.text == 'склад' || word.text == 'склады') {
        if (i > 0 && openers.contains(words[i - 1].text)) continue;
        warehouse = true;
      }
      if (command != null || warehouse) {
        candidates.add(_NavCandidate(command, warehouse, word.start, end));
      }
    }

    if (settled &&
        (words.length != 1 ||
            (words.single.text != 'далее' && words.single.text != 'назад'))) {
      return const _NavBatch([], []);
    }
    final fresh = <_NavCandidate>[];
    for (final candidate in candidates) {
      final stable =
          committed ||
          // Native sends settled only after a full-context exact open word
          // and an independently detected pause. Tail guesses do not qualify.
          (settled &&
              words.length == 1 &&
              (words.single.text == 'далее' || words.single.text == 'назад') &&
              (candidate.command == Command.next ||
                  candidate.command == Command.back)) ||
          _previous.any(
            (old) => old.sameAction(candidate) && old.sameOccurrence(candidate),
          );
      if (!stable ||
          candidate.start < _latest - 180 ||
          _used.any((old) => old.sameOccurrence(candidate)))
        continue;
      fresh.add(candidate);
      _used.add(candidate);
      if (candidate.start > _latest) _latest = candidate.start;
    }
    if (_used.length > 128) _used.removeRange(0, _used.length - 128);
    _previous = committed ? [] : candidates;
    return _NavBatch(candidates, fresh);
  }
}
