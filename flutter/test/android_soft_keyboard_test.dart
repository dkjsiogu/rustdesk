import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_hbb/mobile/android_soft_keyboard.dart';
import 'package:flutter_test/flutter_test.dart';

final _sentinel = kAndroidSoftKeyboardSentinelChar * 1024;

TextEditingValue _value(String spec, {int lead = 1024}) {
  final text = StringBuffer(kAndroidSoftKeyboardSentinelChar * lead);
  int? composingStart;
  int? composingEnd;
  int? caret;
  for (final rune in spec.runes) {
    final char = String.fromCharCode(rune);
    if (char == '[') {
      composingStart = text.length;
    } else if (char == ']') {
      composingEnd = text.length;
    } else if (char == '|') {
      caret = text.length;
    } else {
      text.write(char);
    }
  }
  return TextEditingValue(
    text: text.toString(),
    selection: TextSelection.collapsed(offset: caret ?? text.length),
    composing: composingStart == null
        ? TextRange.empty
        : TextRange(start: composingStart, end: composingEnd!),
  );
}

List<String> _actions(List<AndroidSoftKeyboardAction> actions) => [
      for (final action in actions)
        switch (action) {
          AndroidSoftKeyboardBackspace(:final count) =>
            count == 1 ? '<BS>' : '<BS*$count>',
          AndroidSoftKeyboardText(:final text) => text,
        }
    ];

List<String> _typed(AndroidSoftKeyboardReducer reducer, List<String> values) => [
      for (final value in values) ..._actions(reducer.update(_value(value)))
    ];

void main() {
  group('Android soft keyboard reducer', () {
    test('keeps composing edits instead of dropping equal-length changes', () {
      expect(
        _typed(AndroidSoftKeyboardReducer(_value('')), [
          '[n]', '[ni]', '[nih]', '[niha]', '[nihao]', '你好'
        ]),
        ['n', 'i', 'h', 'a', 'o', '<BS*5>', '你好'],
      );
    });

    test('replays an equal-length IME replacement', () {
      expect(
        _typed(AndroidSoftKeyboardReducer(_value('')), ['[ㅁ]', '[마]', '[만]', '마나']),
        ['ㅁ', '<BS>', '마', '<BS>', '만', '<BS>', '마나'],
      );
    });

    test('handles insertion inside paired punctuation', () {
      final reducer = AndroidSoftKeyboardReducer(_value(''));
      expect(
        [
          ..._actions(reducer.update(_value('“|”'))),
          ..._actions(reducer.update(_value('“你好|”'))),
          ..._actions(reducer.update(_value('“你好吗|”'))),
        ],
        ['“”', '<BS>', '你好”', '<BS>', '吗”'],
      );
    });

    test('turns a multi-character deletion into matching backspaces', () {
      expect(
        _typed(AndroidSoftKeyboardReducer(_value('')), ['one two', 'one ']),
        ['one two', '<BS*3>'],
      );
    });

    test('sends Return separately when it arrives with text', () {
      expect(
        _typed(AndroidSoftKeyboardReducer(_value('')), ['abc', 'abc\n']),
        ['abc', '\n'],
      );
    });
  });

  test('waits for Backspace before sending the replacement text', () async {
    final pending = <Completer<void>>[];
    final sent = <String>[];
    final dispatcher = AndroidSoftKeyboardDispatcher(
      sendBackspace: () {
        sent.add('<BS>');
        final result = Completer<void>();
        pending.add(result);
        return result.future;
      },
      sendText: (text) async => sent.add(text),
    );

    dispatcher.dispatch(const [
      AndroidSoftKeyboardBackspace(2),
      AndroidSoftKeyboardText('你好'),
    ]);
    await pumpEventQueue();
    expect(sent, ['<BS>', '<BS>']);
    pending[0].complete();
    pending[1].complete();
    await pumpEventQueue();
    expect(sent, ['<BS>', '<BS>', '你好']);
  });
}
