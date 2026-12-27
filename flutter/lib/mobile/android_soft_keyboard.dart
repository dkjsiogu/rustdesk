import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart'
    show CharacterRange, FocusNode, StringCharacters, TextEditingController;

/// The padding that keeps Backspace visible in the hidden input field.
const String kAndroidSoftKeyboardSentinelChar = '1';

sealed class AndroidSoftKeyboardAction {
  const AndroidSoftKeyboardAction();
}

class AndroidSoftKeyboardBackspace extends AndroidSoftKeyboardAction {
  const AndroidSoftKeyboardBackspace(this.count) : assert(count > 0);

  final int count;
}

class AndroidSoftKeyboardText extends AndroidSoftKeyboardAction {
  const AndroidSoftKeyboardText(this.text) : assert(text != '');

  final String text;
}

/// Keeps Backspace and the text that follows it in order across bridge workers.
class AndroidSoftKeyboardDispatcher {
  AndroidSoftKeyboardDispatcher({
    required this.sendBackspace,
    required this.sendText,
  });

  final Future<void> Function() sendBackspace;
  final Future<void> Function(String text) sendText;
  final Queue<AndroidSoftKeyboardAction> _pending = Queue();
  bool _draining = false;

  void dispatch(List<AndroidSoftKeyboardAction> actions) {
    _pending.addAll(actions);
    if (_pending.isNotEmpty && !_draining) unawaited(_drain());
  }

  void cancel() {
    _pending.clear();
  }

  Future<void> _drain() async {
    _draining = true;
    try {
      while (_pending.isNotEmpty) {
        final action = _pending.removeFirst();
        try {
          switch (action) {
            case AndroidSoftKeyboardBackspace(:final count):
              await Future.wait([
                for (var i = 0; i < count; i++) sendBackspace(),
              ]);
            case AndroidSoftKeyboardText(:final text):
              await sendText(text);
          }
        } catch (error) {
          // A closed session must not block later local edits.
          debugPrint('Android soft keyboard send failed: ${error.runtimeType}');
        }
      }
    } finally {
      _draining = false;
    }
  }
}

/// Mirrors the hidden Android field and translates edits into remote actions.
class AndroidSoftKeyboardReducer {
  AndroidSoftKeyboardReducer(TextEditingValue initial)
      : _baseline = initial.text,
        _last = initial {
    _start(initial.text);
  }

  static const int _maxReplay = 64;
  String _baseline;
  TextEditingValue _last;
  int _sentinel = 0;
  int _floor = 0;

  List<AndroidSoftKeyboardAction> update(TextEditingValue value) {
    if (value == _last) return const [];
    _last = value;
    if (value.text == _baseline) return const [];

    final actions = _apply(_baseline, value.text);
    _baseline = value.text;
    return actions;
  }

  void _start(String text) {
    var count = 0;
    while (count < text.length &&
        text[count] == kAndroidSoftKeyboardSentinelChar) {
      count++;
    }
    _sentinel = count;
    _floor = count;
  }

  List<AndroidSoftKeyboardAction> _apply(String oldText, String newText) {
    final prefix = _commonPrefix(oldText, newText);
    final suffix = _commonSuffix(oldText, newText, prefix);
    final removedEnd = oldText.length - suffix;
    final removed = oldText.substring(prefix, removedEnd);
    final inserted = newText.substring(prefix, newText.length - suffix);

    if (prefix >= _floor) {
      if (suffix == 0 && removed.isEmpty) return _type(inserted);
      if (suffix == 0 && inserted.isEmpty) {
        return [_backspace(removed.characters.length, newText.length)];
      }
      final replayCount = _replayCount(oldText, prefix);
      if (replayCount != null) {
        return [
          if (replayCount > 0) AndroidSoftKeyboardBackspace(replayCount),
          ..._type(inserted, oldText.substring(removedEnd)),
        ];
      }
    }

    final inSentinel = prefix < _sentinel;
    var backspaces = 0;
    if (inSentinel) {
      backspaces = 1;
      if (removedEnd > _sentinel) {
        backspaces +=
            oldText.substring(_sentinel, removedEnd).characters.length;
      }
    } else if (removed.isNotEmpty) {
      backspaces = removed.characters.length;
    }
    _sentinel = math.min(_sentinel, prefix);

    if (suffix == 0 && inserted.isEmpty) {
      _floor = math.min(_floor, prefix);
      return [_backspace(backspaces, newText.length)];
    }

    _floor = newText.length;
    if (inSentinel && inserted.isNotEmpty) return _type(inserted);
    if (removed.isNotEmpty && inserted.isNotEmpty) return const [];
    return inserted.isEmpty
        ? [_backspace(backspaces, newText.length)]
        : _type(inserted);
  }

  static List<AndroidSoftKeyboardAction> _type(String inserted,
      [String after = '']) {
    if (!inserted.endsWith('\n') || inserted.length + after.length == 1) {
      return [AndroidSoftKeyboardText(inserted + after)];
    }
    final before = inserted.substring(0, inserted.length - 1);
    return [
      if (before.isNotEmpty) AndroidSoftKeyboardText(before),
      const AndroidSoftKeyboardText('\n'),
      if (after.isNotEmpty) AndroidSoftKeyboardText(after),
    ];
  }

  AndroidSoftKeyboardBackspace _backspace(int count, int newLength) {
    if (count <= _maxReplay) return AndroidSoftKeyboardBackspace(count);
    _floor = newLength;
    return const AndroidSoftKeyboardBackspace(_maxReplay);
  }

  int? _replayCount(String text, int from) {
    var count = 0;
    for (final character in text.substring(from).characters) {
      if (character.runes.length != 1 || character.codeUnitAt(0) < 0x20) {
        return null;
      }
      if (++count > _maxReplay) return null;
    }
    if (CharacterRange.at(text, from).stringBeforeLength != from) return null;
    return count;
  }

  static int _commonPrefix(String a, String b) {
    final max = math.min(a.length, b.length);
    var count = 0;
    while (count < max && a.codeUnitAt(count) == b.codeUnitAt(count)) {
      count++;
    }
    if (count > 0 && _isHighSurrogate(a.codeUnitAt(count - 1))) count--;
    return count;
  }

  static int _commonSuffix(String a, String b, int prefix) {
    final max = math.min(a.length, b.length) - prefix;
    var count = 0;
    while (count < max &&
        a.codeUnitAt(a.length - 1 - count) ==
            b.codeUnitAt(b.length - 1 - count)) {
      count++;
    }
    if (count > 0 && _isLowSurrogate(a.codeUnitAt(a.length - count))) count--;
    return count;
  }

  static bool _isHighSurrogate(int unit) => (unit & 0xFC00) == 0xD800;

  static bool _isLowSurrogate(int unit) => (unit & 0xFC00) == 0xDC00;
}

/// Connects the reducer to the hidden text field on the remote page.
class AndroidSoftKeyboardInput {
  AndroidSoftKeyboardInput({
    required this.controller,
    required this.focusNode,
    required this.sentinel,
    required this.dispatcher,
    required this.isAllowed,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String sentinel;
  final AndroidSoftKeyboardDispatcher dispatcher;
  final bool Function() isAllowed;
  late AndroidSoftKeyboardReducer _reducer;
  bool _untouched = false;

  void attach() {
    refill();
    controller.addListener(_handleValue);
    focusNode.addListener(_handleFocus);
  }

  void detach() {
    controller.removeListener(_handleValue);
    focusNode.removeListener(_handleFocus);
    dispatcher.cancel();
  }

  void refill() {
    final initial = TextEditingValue(text: sentinel);
    _reducer = AndroidSoftKeyboardReducer(initial);
    controller.value = initial;
    _untouched = true;
  }

  void _handleValue() {
    if (!focusNode.hasFocus) return;
    _untouched = false;
    if (!isAllowed()) return;
    dispatcher.dispatch(_reducer.update(controller.value));
  }

  void _handleFocus() {
    if (!focusNode.hasFocus && !_untouched) refill();
  }
}
