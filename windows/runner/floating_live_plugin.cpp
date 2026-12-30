#include "floating_live_plugin.h"

#include <flutter/event_channel.h>
#include <flutter/event_stream_handler_functions.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <memory>
#include <mutex>
#include <string>
#include <vector>

#include "floating_bubble.h"
#include "live_audio.h"

namespace {

using flutter::EncodableMap;
using flutter::EncodableValue;

class FloatingLivePlugin {
 public:
  explicit FloatingLivePlugin(flutter::PluginRegistrarWindows* registrar) {
    method_ = std::make_unique<flutter::MethodChannel<EncodableValue>>(
        registrar->messenger(), "tk_music/floating_live",
        &flutter::StandardMethodCodec::GetInstance());
    method_->SetMethodCallHandler(
        [this](const flutter::MethodCall<EncodableValue>& call,
               std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
          Handle(call, std::move(result));
        });
    events_ = std::make_unique<flutter::EventChannel<EncodableValue>>(
        registrar->messenger(), "tk_music/floating_live/events",
        &flutter::StandardMethodCodec::GetInstance());
    events_->SetStreamHandler(
        std::make_unique<flutter::StreamHandlerFunctions<EncodableValue>>(
            [this](const EncodableValue*,
                   std::unique_ptr<flutter::EventSink<EncodableValue>>&& sink) {
              sink_ = std::move(sink);
              return nullptr;
            },
            [this](const EncodableValue*) {
              sink_.reset();
              return nullptr;
            }));
    bubble_.SetActionHandler([this](const std::string& type, const EncodableMap& payload) {
      EmitAction(type, payload);
    });
  }

  ~FloatingLivePlugin() {
    capture_.Stop();
    player_.Stop();
    bubble_.Hide();
  }

 private:
  void Handle(const flutter::MethodCall<EncodableValue>& call,
              std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
    const auto* args =
        call.arguments() ? std::get_if<EncodableMap>(call.arguments()) : nullptr;
    const std::string& method = call.method_name();
    if (method == "captureStart") {
      const std::string error = capture_.Start([this](const std::vector<uint8_t>& pcm) {
        std::lock_guard<std::mutex> lock(mutex_);
        pending_.insert(pending_.end(), pcm.begin(), pcm.end());
      });
      if (!error.empty()) {
        result->Error("capture_failed", error);
        return;
      }
      result->Success(EncodableValue(EncodableMap{
          {EncodableValue("sampleRate"), EncodableValue(capture_.sample_rate())},
          {EncodableValue("channels"), EncodableValue(2)},
      }));
    } else if (method == "capturePoll") {
      std::vector<uint8_t> chunk;
      {
        std::lock_guard<std::mutex> lock(mutex_);
        chunk.swap(pending_);
      }
      result->Success(EncodableValue(chunk));
    } else if (method == "captureStop") {
      capture_.Stop();
      std::lock_guard<std::mutex> lock(mutex_);
      pending_.clear();
      result->Success();
    } else if (method == "playStart") {
      int rate = 48000;
      int channels = 2;
      if (args) {
        if (auto it = args->find(EncodableValue("sampleRate")); it != args->end()) {
          if (const auto* n = std::get_if<int32_t>(&it->second)) rate = *n;
        }
        if (auto it = args->find(EncodableValue("channels")); it != args->end()) {
          if (const auto* n = std::get_if<int32_t>(&it->second)) channels = *n;
        }
      }
      player_.Start(rate, channels);
      result->Success();
    } else if (method == "playWrite") {
      if (args) {
        auto it = args->find(EncodableValue("pcm"));
        if (it != args->end()) {
          if (const auto* bytes = std::get_if<std::vector<uint8_t>>(&it->second)) {
            player_.Write(bytes->data(), bytes->size());
          }
        }
      }
      result->Success();
    } else if (method == "playVolume") {
      double volume = 1;
      if (args) {
        auto it = args->find(EncodableValue("volume"));
        if (it != args->end()) {
          if (const auto* n = std::get_if<double>(&it->second)) volume = *n;
        }
      }
      player_.SetVolume(static_cast<float>(volume));
      result->Success();
    } else if (method == "playStop") {
      player_.Stop();
      result->Success();
    } else if (method == "overlayPermission") {
      result->Success(EncodableValue("granted"));
    } else if (method == "overlayShow") {
      if (args) bubble_.Show(*args);
      result->Success();
    } else if (method == "overlayHide") {
      bubble_.Hide();
      result->Success();
    } else {
      result->NotImplemented();
    }
  }

  void EmitAction(const std::string& type, const EncodableMap& payload) {
    if (!sink_) return;
    EncodableMap event = payload;
    event[EncodableValue("type")] = EncodableValue(type);
    sink_->Success(EncodableValue(event));
  }

  live_audio::Capture capture_;
  live_audio::Player player_;
  FloatingBubble bubble_;
  std::mutex mutex_;
  std::vector<uint8_t> pending_;
  std::unique_ptr<flutter::MethodChannel<EncodableValue>> method_;
  std::unique_ptr<flutter::EventChannel<EncodableValue>> events_;
  std::unique_ptr<flutter::EventSink<EncodableValue>> sink_;
};

}  // namespace

void RegisterFloatingLivePlugin(flutter::PluginRegistrarWindows* registrar) {
  static auto* plugin = new FloatingLivePlugin(registrar);
  (void)plugin;
}
