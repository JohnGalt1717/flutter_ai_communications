import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';

/// The Playback tap (ADR-0035): a bounded record of the playback bytes a Session
/// hands to its render Endpoint, so a harness can check what the app played
/// without a speaker. For the silent injected output it is the only place the
/// bytes go.
///
/// Offsets count bytes since the tap was built or cleared, so a reader that
/// polls keeps a cursor and never sees a byte twice. When the record is full
/// the oldest bytes are dropped, and a reader that fell behind starts at
/// [firstOffset].
final class PlaybackTap {
  /// Creates a tap that keeps at most [capacity] bytes.
  PlaybackTap({this.capacity = 8 * 1024 * 1024});

  /// Most bytes kept.
  final int capacity;

  final ListQueue<Uint8List> _chunks = ListQueue<Uint8List>();
  final StreamController<Uint8List> _played =
      StreamController<Uint8List>.broadcast();
  int _buffered = 0;
  int _firstOffset = 0;
  AudioFormat? _format;

  /// Every played chunk as it arrives, a copy.
  Stream<Uint8List> get played => _played.stream;

  /// Offset of the oldest byte still kept.
  int get firstOffset => _firstOffset;

  /// Offset one past the newest byte.
  int get endOffset => _firstOffset + _buffered;

  /// Bytes kept now.
  int get buffered => _buffered;

  /// The Format of the bytes, as the render Endpoint received them.
  AudioFormat? get format => _format;

  /// Records [bytes] of [format].
  void add(Uint8List bytes, AudioFormat? format) {
    if (bytes.isEmpty) {
      return;
    }
    _format = format ?? _format;
    final copy = Uint8List.fromList(bytes);
    _chunks.add(copy);
    _buffered += copy.length;
    while (_buffered > capacity && _chunks.isNotEmpty) {
      final dropped = _chunks.removeFirst();
      _buffered -= dropped.length;
      _firstOffset += dropped.length;
    }
    if (_played.hasListener) {
      _played.add(Uint8List.fromList(copy));
    }
  }

  /// The bytes from [offset] on, at most [max]. An [offset] before
  /// [firstOffset] starts at [firstOffset]; the returned `from` says where.
  ({Uint8List bytes, int from}) read({int offset = 0, int max = 1 << 30}) {
    final from = offset < _firstOffset ? _firstOffset : offset;
    final out = BytesBuilder(copy: false);
    var position = _firstOffset;
    for (final chunk in _chunks) {
      final end = position + chunk.length;
      if (end > from && out.length < max) {
        final start = from > position ? from - position : 0;
        final take = chunk.length - start;
        final room = max - out.length;
        out.add(
          Uint8List.sublistView(
            chunk,
            start,
            start + (take < room ? take : room),
          ),
        );
      }
      position = end;
    }
    return (bytes: out.takeBytes(), from: from);
  }

  /// Forgets every byte and restarts the offsets at zero.
  void clear() {
    _chunks.clear();
    _buffered = 0;
    _firstOffset = 0;
  }

  /// Closes [played].
  void dispose() {
    clear();
    unawaited(_played.close());
  }
}
