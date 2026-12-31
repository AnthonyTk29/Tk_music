#include "floating_live_plugin.h"

#include <flutter/event_channel.h>
#include <flutter/event_stream_handler_functions.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <windows.h>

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
    bubble_.SetActionHandler([this](const std::string& type, const std::string& id, bool enabled, int volume) {
      EncodableMap payload;
      if (!id.empty()) payload[EncodableValue("id")] = EncodableValue(id);
      if (type == "toggle") payload[EncodableValue("enabled")] = EncodableValue(enabled);
      if (type == "volume") payload[EncodableValue("volume")] = EncodableValue(volume);
      if (type == "delay") payload[EncodableValue("delayMs")] = EncodableValue(volume);
      if (type == "autosync") payload[EncodableValue("enabled")] = EncodableValue(enabled);
      if (type == "channels") {
        payload[EncodableValue("channels")] =
            EncodableValue(volume == 1 ? "left" : (volume == 2 ? "right" : "both"));
      }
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
    } else if (method == "playTiming") {
      const int latency = player_.OutputLatencyMs();
      const long long played = player_.PlayedFrames();
      if (latency < 0 && played < 0) {
        result->Success();
      } else {
        EncodableMap timing;
        if (latency >= 0) timing[EncodableValue("outputLatencyMs")] = EncodableValue(latency);
        if (played >= 0) {
          timing[EncodableValue("presentedFrames")] = EncodableValue(played);
        }
        timing[EncodableValue("sampleRate")] = EncodableValue(player_.SampleRate());
        timing[EncodableValue("confident")] = EncodableValue(player_.ClockConfident());
        const long long freq = player_.QpcFrequency();
        LARGE_INTEGER now{};
        QueryPerformanceCounter(&now);
        if (freq > 0) {
          timing[EncodableValue("stampNs")] =
              EncodableValue(player_.StampQpc() * 1000000000LL / freq);
          timing[EncodableValue("monoNs")] =
              EncodableValue(now.QuadPart * 1000000000LL / freq);
        }
        FILETIME file_time{};
        GetSystemTimeAsFileTime(&file_time);
        ULARGE_INTEGER ticks{};
        ticks.LowPart = file_time.dwLowDateTime;
        ticks.HighPart = file_time.dwHighDateTime;
        const long long wall_ms = static_cast<long long>(ticks.QuadPart / 10000ULL - 11644473600000ULL);
        timing[EncodableValue("wallMs")] = EncodableValue(wall_ms);
        result->Success(EncodableValue(timing));
      }
    } else if (method == "overlayPermission") {
      result->Success(EncodableValue("granted"));
    } else if (method == "overlayShow") {
      if (args) bubble_.Show(SnapshotFrom(*args));
      result->Success();
    } else if (method == "overlayHide") {
      bubble_.Hide();
      result->Success();
    } else {
      result->NotImplemented();
    }
  }

  static BubbleSnapshot SnapshotFrom(const EncodableMap& map) {
    BubbleSnapshot snapshot;
    auto flag = [&](const char* key, bool fallback) {
      auto it = map.find(EncodableValue(key));
      if (it == map.end()) return fallback;
      if (const auto* value = std::get_if<bool>(&it->second)) return *value;
      return fallback;
    };
    snapshot.transmitting = flag("transmitting", false);
    snapshot.panel_open = flag("panelOpen", false);
    snapshot.can_transmit = flag("canTransmit", false);
    snapshot.show_connect = flag("showConnect", false);
    auto it = map.find(EncodableValue("receivingCount"));
    if (it != map.end()) {
      if (const auto* value = std::get_if<int32_t>(&it->second)) snapshot.receiving_count = *value;
    }
    auto text = [&](const char* key) {
      auto found = map.find(EncodableValue(key));
      if (found == map.end()) return std::string();
      if (const auto* value = std::get_if<std::string>(&found->second)) return *value;
      return std::string();
    };
    const std::string source = text("sourceLabel");
    if (!source.empty()) snapshot.source_label = source;
    snapshot.status = text("status");
    snapshot.transport_label = text("transportLabel");
    snapshot.receiving_from = text("receivingFrom");
    auto listening = map.find(EncodableValue("listening"));
    if (listening != map.end()) {
      if (const auto* value = std::get_if<bool>(&listening->second)) snapshot.listening = *value;
    }
    auto show_sync = map.find(EncodableValue("showSync"));
    if (show_sync != map.end()) {
      if (const auto* value = std::get_if<bool>(&show_sync->second)) snapshot.show_sync = *value;
    }
    auto auto_sync = map.find(EncodableValue("autoSync"));
    if (auto_sync != map.end()) {
      if (const auto* value = std::get_if<bool>(&auto_sync->second)) snapshot.auto_sync = *value;
    }
    auto level = map.find(EncodableValue("receiveLevel"));
    if (level != map.end()) {
      if (const auto* value = std::get_if<int32_t>(&level->second)) snapshot.receive_level = *value;
    }
    auto devices = map.find(EncodableValue("devices"));
    if (devices != map.end()) {
      if (const auto* list = std::get_if<flutter::EncodableList>(&devices->second)) {
        for (const auto& item : *list) {
          const auto* row = std::get_if<EncodableMap>(&item);
          if (!row) continue;
          BubbleDevice device;
          auto field = [&](const char* key) {
            auto found = row->find(EncodableValue(key));
            return found == row->end() ? nullptr : &found->second;
          };
          if (const auto* value = field("id")) {
            if (const auto* text_value = std::get_if<std::string>(value)) device.id = *text_value;
          }
          if (const auto* value = field("name")) {
            if (const auto* text_value = std::get_if<std::string>(value)) device.name = *text_value;
          }
          if (const auto* value = field("enabled")) {
            if (const auto* flag_value = std::get_if<bool>(value)) device.enabled = *flag_value;
          }
          if (const auto* value = field("volume")) {
            if (const auto* number = std::get_if<int32_t>(value)) device.volume = *number;
          }
          if (const auto* value = field("supportsLive")) {
            if (const auto* flag_value = std::get_if<bool>(value)) device.supports_live = *flag_value;
          }
          if (const auto* value = field("switchEnabled")) {
            if (const auto* flag_value = std::get_if<bool>(value)) device.switch_enabled = *flag_value;
          }
          if (const auto* value = field("receiveLabel")) {
            if (const auto* text_value = std::get_if<std::string>(value)) device.receive_label = *text_value;
          }
          if (const auto* value = field("delayMs")) {
            if (const auto* number = std::get_if<int32_t>(value)) device.delay_ms = *number;
          }
          if (const auto* value = field("syncLabel")) {
            if (const auto* text_value = std::get_if<std::string>(value)) device.sync_label = *text_value;
          }
          if (const auto* value = field("channels")) {
            if (const auto* text_value = std::get_if<std::string>(value)) device.channels = *text_value;
          }
          if (const auto* value = field("showChannels")) {
            if (const auto* flag_value = std::get_if<bool>(value)) device.show_channels = *flag_value;
          }
          snapshot.devices.push_back(std::move(device));
        }
      }
    }
    return snapshot;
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
