#ifndef RUNNER_LIVE_AUDIO_H_
#define RUNNER_LIVE_AUDIO_H_

// Captura en vivo de lo que sale por los parlantes (loopback WASAPI) y
// reproducción del audio en vivo que llega de otro dispositivo.
// No escribe archivos: eso sigue siendo "Grabar mezcla" (loopback_recorder).

#include <atomic>
#include <cstdint>
#include <functional>
#include <mutex>
#include <string>
#include <vector>

namespace live_audio {

// PCM s16le. [on_chunk] se llama desde el hilo de captura.
class Capture {
 public:
  using ChunkFn = std::function<void(const std::vector<uint8_t>& pcm)>;

  ~Capture();
  // Devuelve "" si arrancó. [sample_rate] y [channels] quedan con el
  // formato real (el mix de Windows, pasado a s16).
  std::string Start(ChunkFn on_chunk);
  void Stop();
  bool running() const { return running_; }
  int sample_rate() const { return sample_rate_; }
  int channels() const { return channels_; }

 private:
  void Run();
  ChunkFn on_chunk_;
  void* thread_ = nullptr;
  volatile bool stop_ = false;
  volatile bool running_ = false;
  int sample_rate_ = 0;
  int channels_ = 0;
  std::string startup_error_;
};

class Player {
 public:
  ~Player();
  std::string Start(int sample_rate, int channels);
  void Write(const uint8_t* pcm, size_t bytes);
  void SetVolume(float volume);
  void Stop();
  // Latencia del búfer de salida, o -1 si todavía no se puede medir.
  int OutputLatencyMs() const;
  // Cuadros que el dispositivo ya reprodujo, o -1.
  long long PlayedFrames() const;
  long long StampQpc() const;
  long long QpcFrequency() const;
  bool ClockConfident() const;
  int SampleRate() const;

 private:
  void Run();
  void* thread_ = nullptr;
  volatile bool stop_ = false;
  int sample_rate_ = 48000;
  int channels_ = 2;
  float volume_ = 1.0f;
  std::mutex mutex_;
  std::vector<uint8_t> queue_;
  std::atomic<int> latency_ms_{-1};
  std::atomic<long long> played_frames_{-1};
  std::atomic<long long> stamp_qpc_{0};
  std::atomic<long long> qpc_frequency_{0};
  std::atomic<bool> clock_confident_{false};
  long long clock_baseline_ = -1;
};

}  // namespace live_audio

#endif  // RUNNER_LIVE_AUDIO_H_
