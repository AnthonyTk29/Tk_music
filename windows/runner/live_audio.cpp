#include "live_audio.h"

#include <windows.h>
#include <audioclient.h>
#include <mmdeviceapi.h>
#include <ksmedia.h>
#include <wrl/client.h>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <mutex>
#include <thread>

namespace live_audio {
namespace {

using Microsoft::WRL::ComPtr;

enum class SampleKind { kUnknown, kFloat32, kInt16, kInt24, kInt32 };

SampleKind KindOf(WAVEFORMATEX* format, int* channels, int* bytes_per_sample) {
  WORD tag = format->wFormatTag;
  if (tag == WAVE_FORMAT_EXTENSIBLE) {
    const auto* ext = reinterpret_cast<const WAVEFORMATEXTENSIBLE*>(format);
    if (IsEqualGUID(ext->SubFormat, KSDATAFORMAT_SUBTYPE_IEEE_FLOAT)) {
      tag = WAVE_FORMAT_IEEE_FLOAT;
    } else if (IsEqualGUID(ext->SubFormat, KSDATAFORMAT_SUBTYPE_PCM)) {
      tag = WAVE_FORMAT_PCM;
    }
  }
  *channels = format->nChannels;
  *bytes_per_sample = format->nChannels > 0 ? format->nBlockAlign / format->nChannels : 0;
  if (tag == WAVE_FORMAT_IEEE_FLOAT && *bytes_per_sample == 4) return SampleKind::kFloat32;
  if (tag == WAVE_FORMAT_PCM && *bytes_per_sample == 2) return SampleKind::kInt16;
  if (tag == WAVE_FORMAT_PCM && *bytes_per_sample == 3) return SampleKind::kInt24;
  if (tag == WAVE_FORMAT_PCM && *bytes_per_sample == 4) return SampleKind::kInt32;
  return SampleKind::kUnknown;
}

float ReadSample(SampleKind kind, const BYTE* p) {
  switch (kind) {
    case SampleKind::kFloat32: {
      float v;
      std::memcpy(&v, p, 4);
      return v;
    }
    case SampleKind::kInt16: {
      int16_t v;
      std::memcpy(&v, p, 2);
      return v / 32768.0f;
    }
    case SampleKind::kInt24: {
      int32_t v = p[0] | (p[1] << 8) | (p[2] << 16);
      if (v & 0x800000) v |= ~0xFFFFFF;
      return v / 8388608.0f;
    }
    case SampleKind::kInt32: {
      int32_t v;
      std::memcpy(&v, p, 4);
      return v / 2147483648.0f;
    }
    default:
      return 0;
  }
}

int16_t To16(float v) {
  const float scaled = std::round(v * 32767.0f);
  return static_cast<int16_t>(std::clamp(scaled, -32768.0f, 32767.0f));
}

}  // namespace

Capture::~Capture() { Stop(); }

std::string Capture::Start(ChunkFn on_chunk) {
  Stop();
  on_chunk_ = std::move(on_chunk);
  stop_ = false;
  startup_error_.clear();
  auto* thread = new std::thread([this]() { Run(); });
  thread_ = thread;
  // Espera corta a que el hilo publique el formato o el error.
  for (int i = 0; i < 200 && !running_ && startup_error_.empty(); i++) {
    Sleep(10);
  }
  if (!startup_error_.empty()) {
    Stop();
    return startup_error_;
  }
  if (!running_) {
    Stop();
    return "Windows no dejó capturar el sonido de la PC.";
  }
  return "";
}

void Capture::Stop() {
  stop_ = true;
  if (thread_) {
    auto* thread = static_cast<std::thread*>(thread_);
    if (thread->joinable()) thread->join();
    delete thread;
    thread_ = nullptr;
  }
  running_ = false;
}

void Capture::Run() {
  const HRESULT co = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  ComPtr<IMMDeviceEnumerator> enumerator;
  ComPtr<IMMDevice> device;
  ComPtr<IAudioClient> client;
  ComPtr<IAudioCaptureClient> capture;
  HRESULT hr = CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL,
                                IID_PPV_ARGS(&enumerator));
  if (SUCCEEDED(hr)) {
    hr = enumerator->GetDefaultAudioEndpoint(eRender, eConsole, &device);
  }
  if (FAILED(hr)) {
    startup_error_ = "No hay una salida de audio activa en Windows.";
    if (SUCCEEDED(co)) CoUninitialize();
    return;
  }
  hr = device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr,
                        reinterpret_cast<void**>(client.GetAddressOf()));
  WAVEFORMATEX* format = nullptr;
  if (SUCCEEDED(hr)) hr = client->GetMixFormat(&format);
  int channels = 0;
  int bytes_per_sample = 0;
  const SampleKind kind = format ? KindOf(format, &channels, &bytes_per_sample)
                                 : SampleKind::kUnknown;
  if (FAILED(hr) || !format || kind == SampleKind::kUnknown || channels < 1) {
    if (format) CoTaskMemFree(format);
    startup_error_ = "El formato de la salida de audio no se puede capturar.";
    if (SUCCEEDED(co)) CoUninitialize();
    return;
  }

  const REFERENCE_TIME buffer = 200000;  // 20 ms
  hr = client->Initialize(AUDCLNT_SHAREMODE_SHARED, AUDCLNT_STREAMFLAGS_LOOPBACK,
                          buffer, 0, format, nullptr);
  if (SUCCEEDED(hr)) hr = client->GetService(IID_PPV_ARGS(&capture));
  if (FAILED(hr)) {
    CoTaskMemFree(format);
    startup_error_ = "Windows no dejó grabar la salida de audio.";
    if (SUCCEEDED(co)) CoUninitialize();
    return;
  }

  sample_rate_ = static_cast<int>(format->nSamplesPerSec);
  channels_ = 2;  // siempre se entrega estéreo s16
  hr = client->Start();
  if (FAILED(hr)) {
    CoTaskMemFree(format);
    startup_error_ = "Windows no dejó grabar la salida de audio.";
    if (SUCCEEDED(co)) CoUninitialize();
    return;
  }
  running_ = true;

  std::vector<uint8_t> out;
  while (!stop_) {
    Sleep(10);
    UINT32 packet = 0;
    hr = capture->GetNextPacketSize(&packet);
    while (SUCCEEDED(hr) && packet > 0 && !stop_) {
      BYTE* data = nullptr;
      UINT32 frames = 0;
      DWORD flags = 0;
      hr = capture->GetBuffer(&data, &frames, &flags, nullptr, nullptr);
      if (FAILED(hr)) break;
      out.resize(static_cast<size_t>(frames) * 4);
      auto* samples = reinterpret_cast<int16_t*>(out.data());
      if (flags & AUDCLNT_BUFFERFLAGS_SILENT) {
        std::fill(out.begin(), out.end(), uint8_t{0});
      } else {
        for (UINT32 i = 0; i < frames; i++) {
          const BYTE* frame = data + static_cast<size_t>(i) * format->nBlockAlign;
          const float left = ReadSample(kind, frame);
          const float right =
              channels > 1 ? ReadSample(kind, frame + bytes_per_sample) : left;
          samples[i * 2] = To16(left);
          samples[i * 2 + 1] = To16(right);
        }
      }
      capture->ReleaseBuffer(frames);
      if (on_chunk_ && !out.empty()) on_chunk_(out);
      hr = capture->GetNextPacketSize(&packet);
    }
  }

  client->Stop();
  CoTaskMemFree(format);
  running_ = false;
  if (SUCCEEDED(co)) CoUninitialize();
}

Player::~Player() { Stop(); }

std::string Player::Start(int sample_rate, int channels) {
  Stop();
  sample_rate_ = sample_rate;
  channels_ = channels;
  stop_ = false;
  auto* thread = new std::thread([this]() { Run(); });
  thread_ = thread;
  return "";
}

void Player::Write(const uint8_t* pcm, size_t bytes) {
  std::lock_guard<std::mutex> lock(mutex_);
  queue_.insert(queue_.end(), pcm, pcm + bytes);
  // Tope de ~200 ms para no acumular demora si la red se adelanta.
  const size_t max_bytes = static_cast<size_t>(sample_rate_) * channels_ * 2 / 5;
  if (queue_.size() > max_bytes) {
    queue_.erase(queue_.begin(), queue_.begin() + (queue_.size() - max_bytes));
  }
}

void Player::SetVolume(float volume) {
  volume_ = std::clamp(volume, 0.0f, 1.0f);
}

int Player::OutputLatencyMs() const { return latency_ms_.load(); }

long long Player::PlayedFrames() const { return played_frames_.load(); }

long long Player::StampQpc() const { return stamp_qpc_.load(); }

long long Player::QpcFrequency() const { return qpc_frequency_.load(); }

bool Player::ClockConfident() const { return clock_confident_.load(); }

int Player::SampleRate() const { return sample_rate_; }

void Player::Stop() {
  stop_ = true;
  if (thread_) {
    auto* thread = static_cast<std::thread*>(thread_);
    if (thread->joinable()) thread->join();
    delete thread;
    thread_ = nullptr;
  }
  std::lock_guard<std::mutex> lock(mutex_);
  queue_.clear();
}

void Player::Run() {
  const HRESULT co = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  ComPtr<IMMDeviceEnumerator> enumerator;
  ComPtr<IMMDevice> device;
  ComPtr<IAudioClient> client;
  ComPtr<IAudioRenderClient> render;
  if (FAILED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL,
                              IID_PPV_ARGS(&enumerator))) ||
      FAILED(enumerator->GetDefaultAudioEndpoint(eRender, eConsole, &device)) ||
      FAILED(device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr,
                              reinterpret_cast<void**>(client.GetAddressOf())))) {
    if (SUCCEEDED(co)) CoUninitialize();
    return;
  }

  WAVEFORMATEX format = {};
  format.wFormatTag = WAVE_FORMAT_PCM;
  format.nChannels = static_cast<WORD>(channels_);
  format.nSamplesPerSec = static_cast<DWORD>(sample_rate_);
  format.wBitsPerSample = 16;
  format.nBlockAlign = static_cast<WORD>(channels_ * 2);
  format.nAvgBytesPerSec = format.nSamplesPerSec * format.nBlockAlign;
  // 40 ms de búfer: poca demora, con margen para el planificador.
  if (FAILED(client->Initialize(AUDCLNT_SHAREMODE_SHARED,
                                AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM |
                                    AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY,
                                400000, 0, &format, nullptr)) ||
      FAILED(client->GetService(IID_PPV_ARGS(&render)))) {
    if (SUCCEEDED(co)) CoUninitialize();
    return;
  }
  UINT32 buffer_frames = 0;
  client->GetBufferSize(&buffer_frames);
  client->Start();
  clock_baseline_ = -1;
  clock_confident_ = false;
  LARGE_INTEGER qpc_freq{};
  QueryPerformanceFrequency(&qpc_freq);
  qpc_frequency_ = qpc_freq.QuadPart;
  ComPtr<IAudioClock> clock;
  client->GetService(IID_PPV_ARGS(&clock));

  while (!stop_) {
    Sleep(8);
    UINT32 padding = 0;
    if (FAILED(client->GetCurrentPadding(&padding))) break;
    if (sample_rate_ > 0) {
      latency_ms_ = static_cast<int>(padding * 1000 / sample_rate_);
    }
    if (clock) {
      UINT64 position = 0;
      UINT64 qpc = 0;
      UINT64 frequency = 0;
      if (SUCCEEDED(clock->GetPosition(&position, &qpc)) &&
          SUCCEEDED(clock->GetFrequency(&frequency)) && frequency > 0) {
        if (clock_baseline_ < 0) clock_baseline_ = static_cast<long long>(position);
        const long long delta = static_cast<long long>(position) - clock_baseline_;
        played_frames_ = delta * sample_rate_ / static_cast<long long>(frequency);
        stamp_qpc_ = static_cast<long long>(qpc);
        clock_confident_ = true;
      }
    }
    const UINT32 free_frames = buffer_frames - padding;
    if (free_frames == 0) continue;
    BYTE* dest = nullptr;
    if (FAILED(render->GetBuffer(free_frames, &dest))) break;
    const size_t need = static_cast<size_t>(free_frames) * format.nBlockAlign;
    std::vector<uint8_t> chunk(need, 0);
    {
      std::lock_guard<std::mutex> lock(mutex_);
      const size_t take = (std::min)(need, queue_.size());
      if (take > 0) {
        std::memcpy(chunk.data(), queue_.data(), take);
        queue_.erase(queue_.begin(), queue_.begin() + static_cast<std::ptrdiff_t>(take));
      }
    }
    const float volume = volume_;
    auto* samples = reinterpret_cast<int16_t*>(chunk.data());
    const size_t count = need / 2;
    for (size_t i = 0; i < count; i++) {
      samples[i] = static_cast<int16_t>(samples[i] * volume);
    }
    std::memcpy(dest, chunk.data(), need);
    render->ReleaseBuffer(free_frames, 0);
  }

  client->Stop();
  latency_ms_ = -1;
  played_frames_ = -1;
  if (SUCCEEDED(co)) CoUninitialize();
}

}  // namespace live_audio
