#ifndef FLUTTER_PLUGIN_LINUX_CAMERA_GRAPH_H_
#define FLUTTER_PLUGIN_LINUX_CAMERA_GRAPH_H_

#include <flutter_linux/flutter_linux.h>
#include <linux/videodev2.h>

#include "video_processor.h"

#include <atomic>
#include <cstdint>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

struct MappedBuffer {
  void* start = nullptr;
  size_t length = 0;
};

class CameraGraph {
 public:
  explicit CameraGraph(FlTextureRegistrar* textures);
  ~CameraGraph();

  CameraGraph(const CameraGraph&) = delete;
  CameraGraph& operator=(const CameraGraph&) = delete;

  FlValue* Enumerate();
  std::string RequestPermission();
  void EnsureTexture();
  uint64_t LifecycleEpoch() const;
  uint64_t MuteRevision() const;
  FlValue* Start(const std::string& camera_id,
                 int width,
                 int height,
                 int frame_rate,
                 bool enabled,
                 bool muted,
                 uint64_t epoch,
                 uint64_t mute_revision);
  void Stop();
  void Select(const std::string& camera_id);
  void SetEnabled(bool enabled);
  void SetMuted(bool muted);
  std::string SetProcessor(FlValue* args);
  void SetOnProcessorUnavailable(std::function<void()> callback);
  FlValue* Stats() const;
  void SetMarksAllowed(bool allowed);
  void RefreshTexture();
  gboolean CopyPixels(const uint8_t** buffer,
                      uint32_t* width,
                      uint32_t* height,
                      GError** error);
#ifndef NDEBUG
  // Debug builds only (the Debug harness, ADR-0035): the graph runs with no
  // camera behind it. No V4L2 node is opened. Frames come from PushInjected
  // and then take the same Video processor, texture and stats path.
  FlValue* StartInjected(int width,
                         int height,
                         int frame_rate,
                         bool enabled,
                         bool muted);
  bool PushInjected(const uint8_t* rgba, int width, int height);
#endif

 private:
  void StopCapture();
  bool StartCapture(const std::string& camera_id, int width, int height,
                    int frame_rate);
  void CaptureLoop();
  void ConvertFrame(const uint8_t* src, size_t src_len);
  void RequestTextureMark();
  void CancelPendingMark();
  void FillBlackLocked();
  bool StartCancelled(uint64_t epoch) const;
  bool TrySetFormat(uint32_t fourcc, int width, int height, v4l2_format* out);
  static std::string FacingFor(const std::string& name,
                               const std::string& bus_info);

  FlTextureRegistrar* textures_;
  FlPixelBufferTexture* texture_ = nullptr;
  int64_t texture_id_ = -1;
  std::recursive_mutex lifecycle_;
  std::atomic<uint64_t> lifecycle_epoch_{0};
  std::mutex mute_mu_;
  std::atomic<uint64_t> mute_revision_{0};
  std::shared_ptr<std::atomic<bool>> alive_ =
      std::make_shared<std::atomic<bool>>(true);
  std::atomic<guint> mark_source_{0};
  std::mutex mutex_;
  std::vector<uint8_t> front_;
  std::vector<uint8_t> decoded_;
  std::vector<uint8_t> display_;
  std::atomic<bool> running_{false};
  std::atomic<bool> muted_{false};
  std::atomic<bool> enabled_{true};
  std::atomic<bool> marks_allowed_{true};
#ifndef NDEBUG
  // The graph is the injected one: StartCapture must never open a device.
  std::atomic<bool> injected_{false};
#endif
  std::atomic<bool> mark_pending_{false};
  std::atomic<uint64_t> texture_epoch_{0};
  std::atomic<int64_t> frame_count_{0};
  std::atomic<int64_t> live_frames_{0};
  std::thread capture_thread_;
  int fd_ = -1;
  std::vector<MappedBuffer> buffers_;
  uint32_t pixelformat_ = 0;
  int bytesperline_ = 0;
  std::string camera_id_;
  std::string cached_name_;
  std::string cached_facing_;
  struct CachedMode {
    int width = 1280;
    int height = 720;
    int frame_rate = 30;
  };
  std::vector<CachedMode> cached_modes_;
  int width_ = 1280;
  int height_ = 720;
  int frame_rate_ = 30;
  int request_width_ = 1280;
  int request_height_ = 720;
  int request_frame_rate_ = 30;
  PersonBackgroundProcessor processor_;
  std::function<void()> on_processor_unavailable_;
};

#endif  // FLUTTER_PLUGIN_LINUX_CAMERA_GRAPH_H_
