import 'dart:ffi';

import 'package:ffi/ffi.dart';

/// PCM16 LE.
const paSampleS16le = 3;

/// Context is ready.
const paContextReady = 4;

/// Context failed.
const paContextFailed = 5;

/// Context terminated.
const paContextTerminated = 6;

/// `PA_CONTEXT_NOAUTOSPAWN`: the watch never starts a daemon.
const paContextNoAutospawn = 1;

/// Operation still running (`PA_OPERATION_RUNNING`).
const paOperationRunning = 0;

/// Operation completed (`PA_OPERATION_DONE`).
const paOperationDone = 1;

/// Operation cancelled (`PA_OPERATION_CANCELLED`).
const paOperationCancelled = 2;

/// Stream failed (`PA_STREAM_FAILED`).
const paStreamFailed = 3;

/// Stream terminated (`PA_STREAM_TERMINATED`).
const paStreamTerminated = 4;

/// `PA_STREAM_ADJUST_LATENCY`: the device latency follows the buffer asked for.
const paStreamAdjustLatency = 0x2000;

/// `PA_SEEK_RELATIVE`: a write appends to what is queued.
const paSeekRelative = 0;

/// `(uint32_t) -1`: let the daemon choose a buffer metric.
const paBufferDefault = 0xffffffff;

/// Pulse `pa_stream_notify_cb_t`.
typedef PaStreamNotify = Void Function(Pointer<PaStream>, Pointer<Void>);

/// Pulse `pa_stream_request_cb_t`: bytes readable or writable now.
typedef PaStreamRequest = Void Function(Pointer<PaStream>, Size, Pointer<Void>);

/// Pulse `pa_sample_spec`.
final class PaSampleSpec extends Struct {
  @Int()
  external int format;

  @Uint32()
  external int rate;

  @Uint8()
  external int channels;
}

/// Pulse `pa_channel_map` (`PA_CHANNELS_MAX` is 32).
final class PaChannelMap extends Struct {
  @Uint8()
  external int channels;

  @Array(32)
  external Array<Int32> map;
}

/// Pulse `pa_cvolume`.
final class PaCvolume extends Struct {
  @Uint8()
  external int channels;

  @Array(32)
  external Array<Uint32> values;
}

/// Prefix of `pa_source_info` / `pa_sink_info` through `card`.
///
/// Sink and source share this layout: `monitor_source` vs `monitor_of_sink`
/// is the same width. Dart FFI supplies LP64 padding so callers do not
/// hard-code Pulse struct offsets.
final class PaNamedDevice extends Struct {
  external Pointer<Char> name;

  @Uint32()
  external int index;

  external Pointer<Char> description;

  external PaSampleSpec sampleSpec;

  external PaChannelMap channelMap;

  @Uint32()
  external int ownerModule;

  external PaCvolume volume;

  @Int()
  external int mute;

  @Uint32()
  external int monitorIndex;

  external Pointer<Char> monitorName;

  @Uint64()
  external int latency;

  external Pointer<Char> driver;

  @Uint32()
  external int flags;

  external Pointer<PaProplist> proplist;

  @Uint64()
  external int configuredLatency;

  @Uint32()
  external int baseVolume;

  @Int()
  external int state;

  @Uint32()
  external int nVolumeSteps;

  @Uint32()
  external int card;
}

/// Opaque Pulse mainloop.
final class PaMainloop extends Opaque {}

/// Opaque Pulse threaded mainloop.
final class PaThreadedMainloop extends Opaque {}

/// Opaque Pulse mainloop API.
final class PaMainloopApi extends Opaque {}

/// Opaque Pulse context.
final class PaContext extends Opaque {}

/// Opaque Pulse operation.
final class PaOperation extends Opaque {}

/// Opaque Pulse property list.
final class PaProplist extends Opaque {}

/// Opaque Pulse stream.
final class PaStream extends Opaque {}

/// Pulse `pa_buffer_attr`.
final class PaBufferAttr extends Struct {
  @Uint32()
  external int maxlength;

  @Uint32()
  external int tlength;

  @Uint32()
  external int prebuf;

  @Uint32()
  external int minreq;

  @Uint32()
  external int fragsize;
}

/// Reads `proplist` from a `pa_source_info` / `pa_sink_info` pointer.
///
/// A null or unaligned pointer is skipped so a layout mismatch does not
/// dereference garbage.
Pointer<PaProplist> pulseProplist(Pointer<PaNamedDevice> info) {
  if (info == nullptr) {
    return nullptr;
  }
  final value = info.ref.proplist;
  if (value == nullptr || value.address & 7 != 0) {
    return nullptr;
  }
  return value;
}

/// Reads `card` from a `pa_source_info` / `pa_sink_info` pointer.
int pulseCard(Pointer<PaNamedDevice> info) {
  if (info == nullptr) {
    return 0xffffffff;
  }
  return info.ref.card;
}

/// libpulse catalog bindings.
final class PulseAsync {
  /// Opens `libpulse.so.0`.
  PulseAsync(DynamicLibrary lib)
    : mainloopNew = lib
          .lookupFunction<
            Pointer<PaMainloop> Function(),
            Pointer<PaMainloop> Function()
          >('pa_mainloop_new'),
      mainloopGetApi = lib
          .lookupFunction<
            Pointer<PaMainloopApi> Function(Pointer<PaMainloop>),
            Pointer<PaMainloopApi> Function(Pointer<PaMainloop>)
          >('pa_mainloop_get_api'),
      mainloopIterate = lib
          .lookupFunction<
            Int32 Function(Pointer<PaMainloop>, Int32, Pointer<Int32>),
            int Function(Pointer<PaMainloop>, int, Pointer<Int32>)
          >('pa_mainloop_iterate'),
      mainloopFree = lib
          .lookupFunction<
            Void Function(Pointer<PaMainloop>),
            void Function(Pointer<PaMainloop>)
          >('pa_mainloop_free'),
      threadedMainloopNew = lib
          .lookupFunction<
            Pointer<PaThreadedMainloop> Function(),
            Pointer<PaThreadedMainloop> Function()
          >('pa_threaded_mainloop_new'),
      threadedMainloopGetApi = lib
          .lookupFunction<
            Pointer<PaMainloopApi> Function(Pointer<PaThreadedMainloop>),
            Pointer<PaMainloopApi> Function(Pointer<PaThreadedMainloop>)
          >('pa_threaded_mainloop_get_api'),
      threadedMainloopStart = lib
          .lookupFunction<
            Int32 Function(Pointer<PaThreadedMainloop>),
            int Function(Pointer<PaThreadedMainloop>)
          >('pa_threaded_mainloop_start'),
      threadedMainloopStop = lib
          .lookupFunction<
            Void Function(Pointer<PaThreadedMainloop>),
            void Function(Pointer<PaThreadedMainloop>)
          >('pa_threaded_mainloop_stop'),
      threadedMainloopFree = lib
          .lookupFunction<
            Void Function(Pointer<PaThreadedMainloop>),
            void Function(Pointer<PaThreadedMainloop>)
          >('pa_threaded_mainloop_free'),
      threadedMainloopLock = lib
          .lookupFunction<
            Void Function(Pointer<PaThreadedMainloop>),
            void Function(Pointer<PaThreadedMainloop>)
          >('pa_threaded_mainloop_lock'),
      threadedMainloopUnlock = lib
          .lookupFunction<
            Void Function(Pointer<PaThreadedMainloop>),
            void Function(Pointer<PaThreadedMainloop>)
          >('pa_threaded_mainloop_unlock'),
      contextSetStateCallback = lib
          .lookupFunction<
            Void Function(
              Pointer<PaContext>,
              Pointer<
                NativeFunction<Void Function(Pointer<PaContext>, Pointer<Void>)>
              >,
              Pointer<Void>,
            ),
            void Function(
              Pointer<PaContext>,
              Pointer<
                NativeFunction<Void Function(Pointer<PaContext>, Pointer<Void>)>
              >,
              Pointer<Void>,
            )
          >('pa_context_set_state_callback'),
      contextNew = lib
          .lookupFunction<
            Pointer<PaContext> Function(Pointer<PaMainloopApi>, Pointer<Char>),
            Pointer<PaContext> Function(Pointer<PaMainloopApi>, Pointer<Char>)
          >('pa_context_new'),
      contextConnect = lib
          .lookupFunction<
            Int32 Function(
              Pointer<PaContext>,
              Pointer<Char>,
              Int32,
              Pointer<Void>,
            ),
            int Function(Pointer<PaContext>, Pointer<Char>, int, Pointer<Void>)
          >('pa_context_connect'),
      contextGetState = lib
          .lookupFunction<
            Int32 Function(Pointer<PaContext>),
            int Function(Pointer<PaContext>)
          >('pa_context_get_state'),
      contextDisconnect = lib
          .lookupFunction<
            Void Function(Pointer<PaContext>),
            void Function(Pointer<PaContext>)
          >('pa_context_disconnect'),
      contextUnref = lib
          .lookupFunction<
            Void Function(Pointer<PaContext>),
            void Function(Pointer<PaContext>)
          >('pa_context_unref'),
      getSourceInfoList = lib
          .lookupFunction<
            Pointer<PaOperation> Function(
              Pointer<PaContext>,
              Pointer<
                NativeFunction<
                  Void Function(
                    Pointer<PaContext>,
                    Pointer<PaNamedDevice>,
                    Int32,
                    Pointer<Void>,
                  )
                >
              >,
              Pointer<Void>,
            ),
            Pointer<PaOperation> Function(
              Pointer<PaContext>,
              Pointer<
                NativeFunction<
                  Void Function(
                    Pointer<PaContext>,
                    Pointer<PaNamedDevice>,
                    Int32,
                    Pointer<Void>,
                  )
                >
              >,
              Pointer<Void>,
            )
          >('pa_context_get_source_info_list'),
      getSinkInfoList = lib
          .lookupFunction<
            Pointer<PaOperation> Function(
              Pointer<PaContext>,
              Pointer<
                NativeFunction<
                  Void Function(
                    Pointer<PaContext>,
                    Pointer<PaNamedDevice>,
                    Int32,
                    Pointer<Void>,
                  )
                >
              >,
              Pointer<Void>,
            ),
            Pointer<PaOperation> Function(
              Pointer<PaContext>,
              Pointer<
                NativeFunction<
                  Void Function(
                    Pointer<PaContext>,
                    Pointer<PaNamedDevice>,
                    Int32,
                    Pointer<Void>,
                  )
                >
              >,
              Pointer<Void>,
            )
          >('pa_context_get_sink_info_list'),
      getSinkInfoByName = lib
          .lookupFunction<
            Pointer<PaOperation> Function(
              Pointer<PaContext>,
              Pointer<Char>,
              Pointer<
                NativeFunction<
                  Void Function(
                    Pointer<PaContext>,
                    Pointer<PaNamedDevice>,
                    Int32,
                    Pointer<Void>,
                  )
                >
              >,
              Pointer<Void>,
            ),
            Pointer<PaOperation> Function(
              Pointer<PaContext>,
              Pointer<Char>,
              Pointer<
                NativeFunction<
                  Void Function(
                    Pointer<PaContext>,
                    Pointer<PaNamedDevice>,
                    Int32,
                    Pointer<Void>,
                  )
                >
              >,
              Pointer<Void>,
            )
          >('pa_context_get_sink_info_by_name'),
      getSourceInfoByName = lib
          .lookupFunction<
            Pointer<PaOperation> Function(
              Pointer<PaContext>,
              Pointer<Char>,
              Pointer<
                NativeFunction<
                  Void Function(
                    Pointer<PaContext>,
                    Pointer<PaNamedDevice>,
                    Int32,
                    Pointer<Void>,
                  )
                >
              >,
              Pointer<Void>,
            ),
            Pointer<PaOperation> Function(
              Pointer<PaContext>,
              Pointer<Char>,
              Pointer<
                NativeFunction<
                  Void Function(
                    Pointer<PaContext>,
                    Pointer<PaNamedDevice>,
                    Int32,
                    Pointer<Void>,
                  )
                >
              >,
              Pointer<Void>,
            )
          >('pa_context_get_source_info_by_name'),
      operationGetState = lib
          .lookupFunction<
            Int32 Function(Pointer<PaOperation>),
            int Function(Pointer<PaOperation>)
          >('pa_operation_get_state'),
      operationUnref = lib
          .lookupFunction<
            Void Function(Pointer<PaOperation>),
            void Function(Pointer<PaOperation>)
          >('pa_operation_unref'),
      contextSetSubscribeCallback = lib
          .lookupFunction<
            Void Function(
              Pointer<PaContext>,
              Pointer<
                NativeFunction<
                  Void Function(
                    Pointer<PaContext>,
                    Uint32,
                    Uint32,
                    Pointer<Void>,
                  )
                >
              >,
              Pointer<Void>,
            ),
            void Function(
              Pointer<PaContext>,
              Pointer<
                NativeFunction<
                  Void Function(
                    Pointer<PaContext>,
                    Uint32,
                    Uint32,
                    Pointer<Void>,
                  )
                >
              >,
              Pointer<Void>,
            )
          >('pa_context_set_subscribe_callback'),
      contextSubscribe = lib
          .lookupFunction<
            Pointer<PaOperation> Function(
              Pointer<PaContext>,
              Uint32,
              Pointer<Void>,
              Pointer<Void>,
            ),
            Pointer<PaOperation> Function(
              Pointer<PaContext>,
              int,
              Pointer<Void>,
              Pointer<Void>,
            )
          >('pa_context_subscribe'),
      contextErrno = lib
          .lookupFunction<
            Int32 Function(Pointer<PaContext>),
            int Function(Pointer<PaContext>)
          >('pa_context_errno'),
      _strerror = lib
          .lookupFunction<
            Pointer<Char> Function(Int32),
            Pointer<Char> Function(int)
          >('pa_strerror'),
      streamNew = lib
          .lookupFunction<
            Pointer<PaStream> Function(
              Pointer<PaContext>,
              Pointer<Char>,
              Pointer<PaSampleSpec>,
              Pointer<Void>,
            ),
            Pointer<PaStream> Function(
              Pointer<PaContext>,
              Pointer<Char>,
              Pointer<PaSampleSpec>,
              Pointer<Void>,
            )
          >('pa_stream_new'),
      streamConnectRecord = lib
          .lookupFunction<
            Int32 Function(
              Pointer<PaStream>,
              Pointer<Char>,
              Pointer<PaBufferAttr>,
              Uint32,
            ),
            int Function(
              Pointer<PaStream>,
              Pointer<Char>,
              Pointer<PaBufferAttr>,
              int,
            )
          >('pa_stream_connect_record'),
      streamConnectPlayback = lib
          .lookupFunction<
            Int32 Function(
              Pointer<PaStream>,
              Pointer<Char>,
              Pointer<PaBufferAttr>,
              Uint32,
              Pointer<Void>,
              Pointer<PaStream>,
            ),
            int Function(
              Pointer<PaStream>,
              Pointer<Char>,
              Pointer<PaBufferAttr>,
              int,
              Pointer<Void>,
              Pointer<PaStream>,
            )
          >('pa_stream_connect_playback'),
      streamUnref = lib
          .lookupFunction<
            Void Function(Pointer<PaStream>),
            void Function(Pointer<PaStream>)
          >('pa_stream_unref'),
      streamGetState = lib
          .lookupFunction<
            Int32 Function(Pointer<PaStream>),
            int Function(Pointer<PaStream>)
          >('pa_stream_get_state'),
      streamSetStateCallback = lib
          .lookupFunction<
            Void Function(
              Pointer<PaStream>,
              Pointer<NativeFunction<PaStreamNotify>>,
              Pointer<Void>,
            ),
            void Function(
              Pointer<PaStream>,
              Pointer<NativeFunction<PaStreamNotify>>,
              Pointer<Void>,
            )
          >('pa_stream_set_state_callback'),
      streamSetReadCallback = lib
          .lookupFunction<
            Void Function(
              Pointer<PaStream>,
              Pointer<NativeFunction<PaStreamRequest>>,
              Pointer<Void>,
            ),
            void Function(
              Pointer<PaStream>,
              Pointer<NativeFunction<PaStreamRequest>>,
              Pointer<Void>,
            )
          >('pa_stream_set_read_callback'),
      streamSetWriteCallback = lib
          .lookupFunction<
            Void Function(
              Pointer<PaStream>,
              Pointer<NativeFunction<PaStreamRequest>>,
              Pointer<Void>,
            ),
            void Function(
              Pointer<PaStream>,
              Pointer<NativeFunction<PaStreamRequest>>,
              Pointer<Void>,
            )
          >('pa_stream_set_write_callback'),
      streamPeek = lib
          .lookupFunction<
            Int32 Function(
              Pointer<PaStream>,
              Pointer<Pointer<Void>>,
              Pointer<Size>,
            ),
            int Function(
              Pointer<PaStream>,
              Pointer<Pointer<Void>>,
              Pointer<Size>,
            )
          >('pa_stream_peek'),
      streamDrop = lib
          .lookupFunction<
            Int32 Function(Pointer<PaStream>),
            int Function(Pointer<PaStream>)
          >('pa_stream_drop'),
      streamWritableSize = lib
          .lookupFunction<
            Size Function(Pointer<PaStream>),
            int Function(Pointer<PaStream>)
          >('pa_stream_writable_size'),
      streamWrite = lib
          .lookupFunction<
            Int32 Function(
              Pointer<PaStream>,
              Pointer<Void>,
              Size,
              Pointer<Void>,
              Int64,
              Int32,
            ),
            int Function(
              Pointer<PaStream>,
              Pointer<Void>,
              int,
              Pointer<Void>,
              int,
              int,
            )
          >('pa_stream_write'),
      streamFlush = lib
          .lookupFunction<
            Pointer<PaOperation> Function(
              Pointer<PaStream>,
              Pointer<Void>,
              Pointer<Void>,
            ),
            Pointer<PaOperation> Function(
              Pointer<PaStream>,
              Pointer<Void>,
              Pointer<Void>,
            )
          >('pa_stream_flush'),
      _proplistGets = lib
          .lookupFunction<
            Pointer<Char> Function(Pointer<PaProplist>, Pointer<Char>),
            Pointer<Char> Function(Pointer<PaProplist>, Pointer<Char>)
          >('pa_proplist_gets');

  /// Creates a mainloop.
  final Pointer<PaMainloop> Function() mainloopNew;

  /// Mainloop API for a context.
  final Pointer<PaMainloopApi> Function(Pointer<PaMainloop>) mainloopGetApi;

  /// Iterates the mainloop.
  final int Function(Pointer<PaMainloop>, int, Pointer<Int32>) mainloopIterate;

  /// Frees a mainloop.
  final void Function(Pointer<PaMainloop>) mainloopFree;

  /// Creates a threaded mainloop; Pulse runs it on its own thread once started.
  final Pointer<PaThreadedMainloop> Function() threadedMainloopNew;

  /// Mainloop API of a threaded mainloop.
  final Pointer<PaMainloopApi> Function(Pointer<PaThreadedMainloop>)
  threadedMainloopGetApi;

  /// Starts the mainloop thread.
  final int Function(Pointer<PaThreadedMainloop>) threadedMainloopStart;

  /// Stops and joins the mainloop thread. The lock must not be held.
  final void Function(Pointer<PaThreadedMainloop>) threadedMainloopStop;

  /// Frees a stopped threaded mainloop.
  final void Function(Pointer<PaThreadedMainloop>) threadedMainloopFree;

  /// Locks the mainloop; every context call from another thread needs it.
  final void Function(Pointer<PaThreadedMainloop>) threadedMainloopLock;

  /// Unlocks the mainloop.
  final void Function(Pointer<PaThreadedMainloop>) threadedMainloopUnlock;

  /// Sets the context state callback.
  final void Function(
    Pointer<PaContext>,
    Pointer<NativeFunction<Void Function(Pointer<PaContext>, Pointer<Void>)>>,
    Pointer<Void>,
  )
  contextSetStateCallback;

  /// Creates a context.
  final Pointer<PaContext> Function(Pointer<PaMainloopApi>, Pointer<Char>)
  contextNew;

  /// Connects a context.
  final int Function(Pointer<PaContext>, Pointer<Char>, int, Pointer<Void>)
  contextConnect;

  /// Context state.
  final int Function(Pointer<PaContext>) contextGetState;

  /// Disconnects a context.
  final void Function(Pointer<PaContext>) contextDisconnect;

  /// Releases a context.
  final void Function(Pointer<PaContext>) contextUnref;

  /// Lists sources.
  final Pointer<PaOperation> Function(
    Pointer<PaContext>,
    Pointer<
      NativeFunction<
        Void Function(
          Pointer<PaContext>,
          Pointer<PaNamedDevice>,
          Int32,
          Pointer<Void>,
        )
      >
    >,
    Pointer<Void>,
  )
  getSourceInfoList;

  /// Lists sinks.
  final Pointer<PaOperation> Function(
    Pointer<PaContext>,
    Pointer<
      NativeFunction<
        Void Function(
          Pointer<PaContext>,
          Pointer<PaNamedDevice>,
          Int32,
          Pointer<Void>,
        )
      >
    >,
    Pointer<Void>,
  )
  getSinkInfoList;

  /// Looks up one sink, including `@DEFAULT_SINK@`.
  final Pointer<PaOperation> Function(
    Pointer<PaContext>,
    Pointer<Char>,
    Pointer<
      NativeFunction<
        Void Function(
          Pointer<PaContext>,
          Pointer<PaNamedDevice>,
          Int32,
          Pointer<Void>,
        )
      >
    >,
    Pointer<Void>,
  )
  getSinkInfoByName;

  /// Looks up one source, including `@DEFAULT_SOURCE@`.
  final Pointer<PaOperation> Function(
    Pointer<PaContext>,
    Pointer<Char>,
    Pointer<
      NativeFunction<
        Void Function(
          Pointer<PaContext>,
          Pointer<PaNamedDevice>,
          Int32,
          Pointer<Void>,
        )
      >
    >,
    Pointer<Void>,
  )
  getSourceInfoByName;

  /// Operation state.
  final int Function(Pointer<PaOperation>) operationGetState;

  /// Releases an operation.
  final void Function(Pointer<PaOperation>) operationUnref;

  /// Sets the sink/source subscribe callback.
  final void Function(
    Pointer<PaContext>,
    Pointer<
      NativeFunction<
        Void Function(Pointer<PaContext>, Uint32, Uint32, Pointer<Void>)
      >
    >,
    Pointer<Void>,
  )
  contextSetSubscribeCallback;

  /// Subscribes to Pulse catalog events.
  final Pointer<PaOperation> Function(
    Pointer<PaContext>,
    int,
    Pointer<Void>,
    Pointer<Void>,
  )
  contextSubscribe;

  /// Last error of a context.
  final int Function(Pointer<PaContext>) contextErrno;

  final Pointer<Char> Function(int) _strerror;

  /// Text of a Pulse error number.
  String strerror(int error) => pulseString(_strerror(error)) ?? '$error';

  /// Creates a stream; a null channel map is the default for the spec.
  final Pointer<PaStream> Function(
    Pointer<PaContext>,
    Pointer<Char>,
    Pointer<PaSampleSpec>,
    Pointer<Void>,
  )
  streamNew;

  /// Connects a record stream to a source (null is the default source).
  final int Function(
    Pointer<PaStream>,
    Pointer<Char>,
    Pointer<PaBufferAttr>,
    int,
  )
  streamConnectRecord;

  /// Connects a playback stream to a sink (null is the default sink).
  final int Function(
    Pointer<PaStream>,
    Pointer<Char>,
    Pointer<PaBufferAttr>,
    int,
    Pointer<Void>,
    Pointer<PaStream>,
  )
  streamConnectPlayback;

  /// Releases a stream.
  final void Function(Pointer<PaStream>) streamUnref;

  /// Stream state.
  final int Function(Pointer<PaStream>) streamGetState;

  /// Sets the stream state callback.
  final void Function(
    Pointer<PaStream>,
    Pointer<NativeFunction<PaStreamNotify>>,
    Pointer<Void>,
  )
  streamSetStateCallback;

  /// Sets the callback for data ready to read.
  final void Function(
    Pointer<PaStream>,
    Pointer<NativeFunction<PaStreamRequest>>,
    Pointer<Void>,
  )
  streamSetReadCallback;

  /// Sets the callback for room to write.
  final void Function(
    Pointer<PaStream>,
    Pointer<NativeFunction<PaStreamRequest>>,
    Pointer<Void>,
  )
  streamSetWriteCallback;

  /// Next captured fragment without copying; a null data pointer is a hole.
  final int Function(Pointer<PaStream>, Pointer<Pointer<Void>>, Pointer<Size>)
  streamPeek;

  /// Drops the fragment [streamPeek] returned.
  final int Function(Pointer<PaStream>) streamDrop;

  /// Bytes the daemon accepts now; `(size_t) -1` (read as -1) on error.
  final int Function(Pointer<PaStream>) streamWritableSize;

  /// Queues playback. A null free callback makes Pulse copy the data.
  final int Function(
    Pointer<PaStream>,
    Pointer<Void>,
    int,
    Pointer<Void>,
    int,
    int,
  )
  streamWrite;

  /// Drops queued playback on the daemon.
  final Pointer<PaOperation> Function(
    Pointer<PaStream>,
    Pointer<Void>,
    Pointer<Void>,
  )
  streamFlush;

  final Pointer<Char> Function(Pointer<PaProplist>, Pointer<Char>)
  _proplistGets;

  /// Reads a string property, or null when missing.
  String? proplistGets(Pointer<PaProplist> list, String key) {
    if (list == nullptr) {
      return null;
    }
    final keyPtr = key.toNativeUtf8();
    try {
      return pulseString(_proplistGets(list, keyPtr.cast()));
    } finally {
      malloc.free(keyPtr);
    }
  }
}

/// UTF-8 helper for Pulse `char*`.
String? pulseString(Pointer<Char> pointer) {
  if (pointer == nullptr) {
    return null;
  }
  return pointer.cast<Utf8>().toDartString();
}
