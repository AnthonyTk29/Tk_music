#include "floating_bubble.h"
#include "resource.h"

#include <windows.h>
#include <windowsx.h>
#include <gdiplus.h>
#include <shlobj.h>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <string>
#include <vector>

namespace {

constexpr wchar_t kBubbleClass[] = L"TkMusicFloatingBubble";
constexpr wchar_t kPanelClass[] = L"TkMusicFloatingPanel";
constexpr UINT kMenuOpen = 1;
constexpr UINT kMenuStop = 2;
constexpr UINT kMenuHide = 3;
constexpr UINT_PTR kSpinTimer = 7;

struct DeviceRow {
  std::string id;
  std::wstring name;
  bool enabled = true;
  int volume = 80;
  bool supports_live = true;
  bool switch_enabled = true;
  std::wstring receive_label;
  int delay_ms = 0;
  std::wstring sync_label;
  std::string channels;
  bool show_channels = false;
};

HWND g_bubble = nullptr;
HWND g_panel = nullptr;
FloatingBubble::ActionFn g_action;
bool g_transmitting = false;
bool g_can_transmit = false;
bool g_show_connect = false;
bool g_panel_open = false;
int g_count = 0;
std::wstring g_source = L"Sonido de la PC";
std::wstring g_status;
std::wstring g_transport;
std::wstring g_receiving_from;
int g_receive_level = 0;
bool g_listening = false;
bool g_show_sync = false;
bool g_auto_sync = true;
std::vector<DeviceRow> g_devices;
POINT g_drag_start{};
POINT g_window_start{};
bool g_dragging = false;
bool g_moved = false;
float g_angle = 0;
ULONG_PTR g_gdiplus = 0;
int g_dpi = 96;

int Scale(int value) { return MulDiv(value, g_dpi, 96); }

// 96 era el lado anterior. 77 es un 20 % menos. El panel no usa esta escala.
constexpr int kBubbleDp = 77;
int BubbleScale(int value) { return MulDiv(value * kBubbleDp, g_dpi, 96 * 96); }
int BubbleSize() { return Scale(kBubbleDp); }
void SnapAndRemember(HWND hwnd);
void FitBubbleWindow();
void RestoreBubblePosition(int* x, int* y, int size);

int ReadDpi(HWND hwnd) {
  using Fn = UINT(WINAPI*)(HWND);
  static Fn get_dpi = reinterpret_cast<Fn>(
      GetProcAddress(GetModuleHandleW(L"user32.dll"), "GetDpiForWindow"));
  if (get_dpi && hwnd) return static_cast<int>(get_dpi(hwnd));
  HDC dc = GetDC(nullptr);
  const int dpi = GetDeviceCaps(dc, LOGPIXELSX);
  ReleaseDC(nullptr, dc);
  return dpi > 0 ? dpi : 96;
}

bool AnimationsEnabled() {
  BOOL enabled = TRUE;
  SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, &enabled, 0);
  return enabled == TRUE;
}

std::wstring Utf8ToWide(const std::string& text) {
  if (text.empty()) return L"";
  const int size = MultiByteToWideChar(CP_UTF8, 0, text.c_str(), -1, nullptr, 0);
  if (size <= 1) return L"";
  std::wstring out(static_cast<size_t>(size - 1), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, text.c_str(), -1, out.data(), size);
  return out;
}

void Emit(const std::string& type, const std::string& id = "", bool enabled = false, int volume = 0) {
  if (g_action) g_action(type, id, enabled, volume);
}

void ReadSnapshot(const BubbleSnapshot& snapshot) {
  g_transmitting = snapshot.transmitting;
  g_can_transmit = snapshot.can_transmit;
  g_show_connect = snapshot.show_connect;
  g_panel_open = snapshot.panel_open;
  g_count = snapshot.receiving_count;
  g_source = Utf8ToWide(snapshot.source_label.empty() ? "Sonido de la PC" : snapshot.source_label);
  g_status = Utf8ToWide(snapshot.status);
  g_transport = Utf8ToWide(snapshot.transport_label);
  g_receiving_from = Utf8ToWide(snapshot.receiving_from);
  g_receive_level = snapshot.receive_level;
  g_listening = snapshot.listening;
  g_show_sync = snapshot.show_sync;
  g_auto_sync = snapshot.auto_sync;
  g_devices.clear();
  for (const auto& device : snapshot.devices) {
    DeviceRow row;
    row.id = device.id;
    row.name = Utf8ToWide(device.name);
    row.enabled = device.enabled;
    row.volume = device.volume;
    row.supports_live = device.supports_live;
    row.switch_enabled = device.switch_enabled;
    row.receive_label = Utf8ToWide(device.receive_label);
    row.delay_ms = device.delay_ms;
    row.sync_label = Utf8ToWide(device.sync_label);
    row.channels = device.channels;
    row.show_channels = device.show_channels;
    g_devices.push_back(std::move(row));
  }
}

void EnsureGdiplus() {
  if (g_gdiplus != 0) return;
  Gdiplus::GdiplusStartupInput input;
  Gdiplus::GdiplusStartup(&g_gdiplus, &input, nullptr);
}

void Present(HWND hwnd, int width, int height, void (*draw)(Gdiplus::Graphics&, int, int)) {
  BITMAPINFO info{};
  info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  info.bmiHeader.biWidth = width;
  info.bmiHeader.biHeight = -height;
  info.bmiHeader.biPlanes = 1;
  info.bmiHeader.biBitCount = 32;
  info.bmiHeader.biCompression = BI_RGB;
  void* bits = nullptr;
  HDC screen = GetDC(nullptr);
  HDC memory = CreateCompatibleDC(screen);
  HBITMAP bitmap = CreateDIBSection(screen, &info, DIB_RGB_COLORS, &bits, nullptr, 0);
  HGDIOBJ old = SelectObject(memory, bitmap);
  {
    Gdiplus::Bitmap surface(width, height, width * 4, PixelFormat32bppPARGB, static_cast<BYTE*>(bits));
    Gdiplus::Graphics graphics(&surface);
    graphics.SetSmoothingMode(Gdiplus::SmoothingModeAntiAlias);
    graphics.SetTextRenderingHint(Gdiplus::TextRenderingHintAntiAlias);
    graphics.Clear(Gdiplus::Color(0, 0, 0, 0));
    draw(graphics, width, height);
  }
  POINT source{0, 0};
  SIZE size{width, height};
  BLENDFUNCTION blend{AC_SRC_OVER, 0, 255, AC_SRC_ALPHA};
  RECT window;
  GetWindowRect(hwnd, &window);
  POINT dest{window.left, window.top};
  UpdateLayeredWindow(hwnd, screen, &dest, &size, memory, &source, 0, &blend, ULW_ALPHA);
  SelectObject(memory, old);
  DeleteObject(bitmap);
  DeleteDC(memory);
  ReleaseDC(nullptr, screen);
}

const wchar_t* UiFont() {
  static wchar_t chosen[32] = L"Segoe UI";
  static bool ready = false;
  if (!ready) {
    const wchar_t* candidates[] = {L"Segoe UI", L"Liberation Sans", L"DejaVu Sans", L"Tahoma"};
    for (const wchar_t* name : candidates) {
      Gdiplus::FontFamily family(name);
      if (family.GetLastStatus() == Gdiplus::Ok) {
        wcscpy_s(chosen, name);
        break;
      }
    }
    ready = true;
  }
  return chosen;
}

void DrawHeadphones(Gdiplus::Graphics& graphics, float cx, float cy, float radius) {
  Gdiplus::Pen pen(Gdiplus::Color(255, 255, 255, 255), radius * 0.08f);
  pen.SetStartCap(Gdiplus::LineCapRound);
  pen.SetEndCap(Gdiplus::LineCapRound);
  Gdiplus::RectF band(cx - radius * 0.42f, cy - radius * 0.38f, radius * 0.84f, radius * 0.62f);
  graphics.DrawArc(&pen, band, 200, 140);
  Gdiplus::SolidBrush white(Gdiplus::Color(255, 255, 255, 255));
  const float cup_w = radius * 0.16f;
  const float cup_h = radius * 0.32f;
  graphics.FillRectangle(&white, cx - radius * 0.48f, cy - cup_h * 0.15f, cup_w, cup_h);
  graphics.FillRectangle(&white, cx + radius * 0.32f, cy - cup_h * 0.15f, cup_w, cup_h);
}

void DrawBubble(Gdiplus::Graphics& graphics, int width, int height) {
  const float cx = width / 2.0f;
  const float cy = height / 2.0f;
  const float radius = (std::min)(width, height) / 2.0f;
  const float bubble_radius = radius - BubbleScale(14);
  if (g_listening && !g_transmitting) {
    Gdiplus::Pen listen_ring(Gdiplus::Color(255, 63, 211, 255), static_cast<Gdiplus::REAL>(BubbleScale(2)));
    graphics.DrawEllipse(&listen_ring, BubbleScale(4) * 1.0f, BubbleScale(4) * 1.0f,
                         width - BubbleScale(8) * 1.0f, height - BubbleScale(8) * 1.0f);
  }
  if (g_transmitting) {
    Gdiplus::Pen ring(Gdiplus::Color(255, 63, 211, 255), static_cast<Gdiplus::REAL>(BubbleScale(2)));
    ring.SetDashStyle(Gdiplus::DashStyleDash);
    graphics.DrawEllipse(&ring, BubbleScale(4) * 1.0f, BubbleScale(4) * 1.0f,
                         width - BubbleScale(8) * 1.0f, height - BubbleScale(8) * 1.0f);
    Gdiplus::SolidBrush dot(Gdiplus::Color(255, 126, 231, 255));
    const float orbit = radius - BubbleScale(4);
    for (int i = 0; i < 3; i++) {
      const float radians = (g_angle + i * 120.0f) * 3.14159265f / 180.0f;
      const float x = cx + std::cos(radians) * orbit;
      const float y = cy + std::sin(radians) * orbit;
      const float d = BubbleScale(4) * 1.0f;
      graphics.FillEllipse(&dot, x - d, y - d, d * 2, d * 2);
    }
  }
  // Sombra azul del logo, en el mismo tono de la marca.
  Gdiplus::SolidBrush shadow(Gdiplus::Color(110, 63, 211, 255));
  graphics.FillEllipse(&shadow, cx - bubble_radius - BubbleScale(3), cy - bubble_radius + BubbleScale(2),
                       bubble_radius * 2 + BubbleScale(6), bubble_radius * 2 + BubbleScale(6));
  wchar_t exe[MAX_PATH]{};
  GetModuleFileNameW(nullptr, exe, MAX_PATH);
  std::wstring logo_path(exe);
  const auto slash = logo_path.find_last_of(L"\\/");
  if (slash != std::wstring::npos) logo_path.resize(slash + 1);
  logo_path += L"data\\flutter_assets\\assets\\logo\\app_icon.png";
  Gdiplus::Bitmap logo_png(logo_path.c_str());
  HICON icon = LoadIconW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON));
  if (logo_png.GetLastStatus() == Gdiplus::Ok) {
    graphics.DrawImage(&logo_png, cx - bubble_radius, cy - bubble_radius, bubble_radius * 2, bubble_radius * 2);
  } else if (icon) {
    Gdiplus::Bitmap logo(icon);
    graphics.DrawImage(&logo, cx - bubble_radius, cy - bubble_radius, bubble_radius * 2, bubble_radius * 2);
  } else {
    Gdiplus::SolidBrush fill(Gdiplus::Color(255, 47, 127, 255));
    graphics.FillEllipse(&fill, cx - bubble_radius, cy - bubble_radius, bubble_radius * 2, bubble_radius * 2);
    DrawHeadphones(graphics, cx, cy, bubble_radius);
  }
  if (g_transmitting && g_count > 0) {
    const float bx = cx + bubble_radius * 0.72f;
    const float by = cy - bubble_radius * 0.72f;
    const float badge = BubbleScale(10) * 1.0f;
    Gdiplus::SolidBrush white(Gdiplus::Color(255, 255, 255, 255));
    graphics.FillEllipse(&white, bx - badge, by - badge, badge * 2, badge * 2);
    Gdiplus::FontFamily family(UiFont());
    Gdiplus::Font font(&family, BubbleScale(11) * 1.0f, Gdiplus::FontStyleBold, Gdiplus::UnitPixel);
    Gdiplus::SolidBrush ink(Gdiplus::Color(255, 16, 70, 214));
    wchar_t text[8];
    swprintf_s(text, L"%d", g_count);
    Gdiplus::StringFormat format;
    format.SetAlignment(Gdiplus::StringAlignmentCenter);
    format.SetLineAlignment(Gdiplus::StringAlignmentCenter);
    graphics.DrawString(text, -1, &font, Gdiplus::RectF(bx - badge, by - badge, badge * 2, badge * 2),
                        &format, &ink);
  }
}

void AddRoundRect(Gdiplus::GraphicsPath& path, float x, float y, float w, float h, float r) {
  path.AddArc(x, y, r * 2, r * 2, 180, 90);
  path.AddArc(x + w - r * 2, y, r * 2, r * 2, 270, 90);
  path.AddArc(x + w - r * 2, y + h - r * 2, r * 2, r * 2, 0, 90);
  path.AddArc(x, y + h - r * 2, r * 2, r * 2, 90, 90);
  path.CloseFigure();
}

int PanelHeight() {
  const int connect_height = g_devices.empty() ? Scale(72) : 0;
  const int receiving = g_receiving_from.empty() ? 0 : Scale(36);
  const int sync = g_show_sync ? Scale(52) : 0;
  const int extra = std::any_of(g_devices.begin(), g_devices.end(),
                                [](const DeviceRow& device) { return device.show_channels; })
                        ? Scale(28)
                        : 0;
  const int row = (g_show_sync ? Scale(104) : Scale(78)) + extra;
  return Scale(168) + connect_height + receiving + sync + static_cast<int>(g_devices.size()) * row;
}

void DrawPanel(Gdiplus::Graphics& graphics, int width, int height) {
  Gdiplus::GraphicsPath card;
  AddRoundRect(card, 1, 1, width - 2.0f, height - 2.0f, Scale(18) * 1.0f);
  Gdiplus::SolidBrush background(Gdiplus::Color(245, 16, 22, 36));
  graphics.FillPath(&background, &card);

  Gdiplus::FontFamily family(UiFont());
  Gdiplus::Font title(&family, Scale(18) * 1.0f, Gdiplus::FontStyleBold, Gdiplus::UnitPixel);
  Gdiplus::Font body(&family, Scale(13) * 1.0f, Gdiplus::FontStyleRegular, Gdiplus::UnitPixel);
  // No puede llamarse "small": Windows lo define como char.
  Gdiplus::Font small_font(&family, Scale(11) * 1.0f, Gdiplus::FontStyleRegular, Gdiplus::UnitPixel);
  Gdiplus::SolidBrush white(Gdiplus::Color(255, 255, 255, 255));
  Gdiplus::SolidBrush muted(Gdiplus::Color(255, 168, 180, 200));
  Gdiplus::SolidBrush accent(Gdiplus::Color(255, 126, 200, 255));

  graphics.DrawString(L"Transmitir sonido", -1, &title, Gdiplus::PointF(Scale(16) * 1.0f, Scale(14) * 1.0f), &white);
  Gdiplus::Pen close_pen(Gdiplus::Color(255, 255, 255, 255), Scale(2) * 1.0f);
  const float close_x = width - Scale(28) * 1.0f;
  const float close_y = Scale(18) * 1.0f;
  graphics.DrawLine(&close_pen, close_x, close_y, close_x + Scale(12), close_y + Scale(12));
  graphics.DrawLine(&close_pen, close_x + Scale(12), close_y, close_x, close_y + Scale(12));

  graphics.DrawString(g_source.c_str(), -1, &body, Gdiplus::PointF(Scale(16) * 1.0f, Scale(42) * 1.0f), &muted);
  if (!g_transport.empty()) {
    graphics.DrawString(g_transport.c_str(), -1, &small_font,
                        Gdiplus::PointF(width - Scale(92) * 1.0f, Scale(44) * 1.0f), &accent);
  }

  int y = Scale(68);
  if (!g_receiving_from.empty()) {
    graphics.DrawString(g_receiving_from.c_str(), -1, &small_font, Gdiplus::PointF(Scale(16) * 1.0f, y * 1.0f), &accent);
    y += Scale(18);
    Gdiplus::SolidBrush track(Gdiplus::Color(255, 49, 64, 92));
    graphics.FillRectangle(&track, Scale(16) * 1.0f, y * 1.0f, width - Scale(32) * 1.0f, Scale(6) * 1.0f);
    Gdiplus::SolidBrush fill(Gdiplus::Color(255, 63, 211, 255));
    graphics.FillRectangle(&fill, Scale(16) * 1.0f, y * 1.0f,
                           (width - Scale(32)) * g_receive_level / 100.0f, Scale(6) * 1.0f);
    y += Scale(16);
  }

  wchar_t header[64];
  swprintf_s(header, L"DISPOSITIVOS CONECTADOS · %d", static_cast<int>(g_devices.size()));
  graphics.DrawString(header, -1, &small_font, Gdiplus::PointF(Scale(16) * 1.0f, y * 1.0f), &muted);
  y += Scale(22);
  if (g_show_sync) {
    graphics.DrawString(g_auto_sync ? L"Autosincronizar: sí" : L"Autosincronizar: no", -1, &small_font,
                        Gdiplus::PointF(Scale(16) * 1.0f, y * 1.0f), &accent);
    y += Scale(18);
    graphics.DrawString(L"Volver a sincronizar", -1, &small_font,
                        Gdiplus::PointF(Scale(16) * 1.0f, y * 1.0f), &white);
    y += Scale(22);
  }
  if (g_show_connect) {
    graphics.DrawString(L"No hay dispositivos conectados.", -1, &body,
                        Gdiplus::PointF(Scale(16) * 1.0f, y * 1.0f), &muted);
    y += Scale(24);
    Gdiplus::GraphicsPath connect_path;
    AddRoundRect(connect_path, Scale(16) * 1.0f, y * 1.0f, width - Scale(32) * 1.0f, Scale(34) * 1.0f,
                 Scale(10) * 1.0f);
    Gdiplus::SolidBrush connect_brush(Gdiplus::Color(255, 47, 127, 255));
    graphics.FillPath(&connect_brush, &connect_path);
    Gdiplus::StringFormat connect_center;
    connect_center.SetAlignment(Gdiplus::StringAlignmentCenter);
    connect_center.SetLineAlignment(Gdiplus::StringAlignmentCenter);
    graphics.DrawString(L"Conectar dispositivos", -1, &body,
                        Gdiplus::RectF(Scale(16) * 1.0f, y * 1.0f, width - Scale(32) * 1.0f, Scale(34) * 1.0f),
                        &connect_center, &white);
    y += Scale(46);
  }
  for (const auto& device : g_devices) {
    Gdiplus::GraphicsPath row;
    const float row_h = (g_show_sync ? Scale(96) : Scale(70)) * 1.0f +
                        (device.show_channels ? Scale(28) * 1.0f : 0);
    AddRoundRect(row, Scale(12) * 1.0f, y * 1.0f, width - Scale(24) * 1.0f, row_h, Scale(12) * 1.0f);
    Gdiplus::SolidBrush row_bg(Gdiplus::Color(255, 27, 36, 56));
    graphics.FillPath(&row_bg, &row);

    Gdiplus::SolidBrush icon_bg(Gdiplus::Color(255, 47, 127, 255));
    graphics.FillEllipse(&icon_bg, Scale(22) * 1.0f, y + Scale(12) * 1.0f, Scale(28) * 1.0f, Scale(28) * 1.0f);
    Gdiplus::Pen device_pen(Gdiplus::Color(255, 255, 255, 255), Scale(1) * 1.0f);
    graphics.DrawRectangle(&device_pen, Scale(31) * 1.0f, y + Scale(18) * 1.0f, Scale(10) * 1.0f, Scale(16) * 1.0f);

    graphics.DrawString(device.name.c_str(), -1, &body,
                        Gdiplus::RectF(Scale(58) * 1.0f, y + Scale(8) * 1.0f, width - Scale(130) * 1.0f, Scale(20) * 1.0f),
                        nullptr, &white);
    const wchar_t* state = !device.receive_label.empty()
                               ? device.receive_label.c_str()
                               : (!device.enabled ? L"Apagado" : (device.supports_live ? L"Listo" : L"Comprobando..."));
    graphics.DrawString(state, -1, &small_font,
                        Gdiplus::RectF(Scale(58) * 1.0f, y + Scale(28) * 1.0f, width - Scale(130) * 1.0f, Scale(18) * 1.0f),
                        nullptr, &muted);

    const float pill_x = width - Scale(62) * 1.0f;
    const float pill_y = y + Scale(12) * 1.0f;
    const float pill_w = Scale(40) * 1.0f;
    const float pill_h = Scale(22) * 1.0f;
    Gdiplus::GraphicsPath pill;
    AddRoundRect(pill, pill_x, pill_y, pill_w, pill_h, pill_h / 2);
    const bool on = device.enabled;
    Gdiplus::SolidBrush pill_brush(on ? Gdiplus::Color(255, 47, 127, 255) : Gdiplus::Color(255, 74, 85, 104));
    graphics.FillPath(&pill_brush, &pill);
    Gdiplus::SolidBrush thumb(Gdiplus::Color(255, 255, 255, 255));
    const float thumb_x = on ? pill_x + pill_w - pill_h + Scale(2) : pill_x + Scale(2);
    graphics.FillEllipse(&thumb, thumb_x, pill_y + Scale(2) * 1.0f, pill_h - Scale(4), pill_h - Scale(4));

    const float bar_x = Scale(22) * 1.0f;
    const float bar_y = y + Scale(52) * 1.0f;
    const float bar_w = width - Scale(78) * 1.0f;
    Gdiplus::SolidBrush track(Gdiplus::Color(255, 49, 64, 92));
    graphics.FillRectangle(&track, bar_x, bar_y, bar_w, Scale(6) * 1.0f);
    Gdiplus::SolidBrush fill(on ? Gdiplus::Color(255, 63, 211, 255) : Gdiplus::Color(255, 90, 98, 116));
    graphics.FillRectangle(&fill, bar_x, bar_y, bar_w * device.volume / 100.0f, Scale(6) * 1.0f);
    wchar_t volume[8];
    swprintf_s(volume, L"%d%%", device.volume);
    graphics.DrawString(volume, -1, &small_font, Gdiplus::PointF(width - Scale(50) * 1.0f, y + Scale(46) * 1.0f), &white);
    if (g_show_sync) {
      wchar_t delay[48];
      swprintf_s(delay, L"−  %d ms  +   Restablecer", device.delay_ms);
      graphics.DrawString(delay, -1, &small_font, Gdiplus::PointF(Scale(22) * 1.0f, y + Scale(68) * 1.0f), &white);
      if (!device.sync_label.empty()) {
        graphics.DrawString(device.sync_label.c_str(), -1, &small_font,
                            Gdiplus::PointF(Scale(180) * 1.0f, y + Scale(68) * 1.0f), &muted);
      }
    }
    if (device.show_channels) {
      const bool supported = !device.channels.empty();
      const bool left_on = device.channels != "right";
      const bool right_on = device.channels != "left";
      const float channel_y = y + (g_show_sync ? Scale(88) : Scale(62)) * 1.0f;
      auto draw_side = [&](const wchar_t* label, float x, bool active) {
        Gdiplus::SolidBrush brush(!supported ? Gdiplus::Color(255, 74, 85, 104)
                                             : (active ? Gdiplus::Color(255, 47, 127, 255)
                                                   : Gdiplus::Color(255, 49, 64, 92)));
        graphics.FillRectangle(&brush, x, channel_y, Scale(28) * 1.0f, Scale(20) * 1.0f);
        graphics.DrawString(label, -1, &small_font, Gdiplus::PointF(x + Scale(8) * 1.0f, channel_y), &white);
      };
      draw_side(L"L", Scale(22) * 1.0f, left_on);
      draw_side(L"R", Scale(56) * 1.0f, right_on);
    }
    y += (g_show_sync ? Scale(104) : Scale(78)) + (device.show_channels ? Scale(28) : 0);
  }

  Gdiplus::GraphicsPath button;
  AddRoundRect(button, Scale(16) * 1.0f, height - Scale(52) * 1.0f, width - Scale(32) * 1.0f, Scale(36) * 1.0f,
               Scale(10) * 1.0f);
  const bool transmit_enabled = g_transmitting || g_can_transmit;
  Gdiplus::SolidBrush button_brush(
      g_transmitting ? Gdiplus::Color(255, 220, 64, 72)
                     : (transmit_enabled ? Gdiplus::Color(255, 47, 127, 255)
                                         : Gdiplus::Color(255, 49, 64, 92)));
  graphics.FillPath(&button_brush, &button);
  const wchar_t* button_text = g_transmitting ? L"Detener transmisión" : L"Transmitir";
  Gdiplus::StringFormat center;
  center.SetAlignment(Gdiplus::StringAlignmentCenter);
  center.SetLineAlignment(Gdiplus::StringAlignmentCenter);
  graphics.DrawString(button_text, -1, &body,
                      Gdiplus::RectF(Scale(16) * 1.0f, height - Scale(52) * 1.0f, width - Scale(32) * 1.0f, Scale(36) * 1.0f),
                      &center, &white);
  if (!g_status.empty()) {
    graphics.DrawString(g_status.c_str(), -1, &small_font,
                        Gdiplus::RectF(Scale(16) * 1.0f, height - Scale(72) * 1.0f, width - Scale(32) * 1.0f, Scale(16) * 1.0f),
                        nullptr, &accent);
  }
}

void PaintBubbleWindow(HWND hwnd) {
  EnsureGdiplus();
  g_dpi = ReadDpi(hwnd);
  const int size = BubbleSize();
  Present(hwnd, size, size, DrawBubble);
}

void PaintPanelWindow(HWND hwnd) {
  EnsureGdiplus();
  g_dpi = ReadDpi(hwnd);
  Present(hwnd, Scale(320), PanelHeight(), DrawPanel);
}

void SyncSpin(HWND hwnd) {
  const bool spin = g_transmitting && AnimationsEnabled() && IsWindowVisible(hwnd);
  if (spin) {
    SetTimer(hwnd, kSpinTimer, 40, nullptr);
  } else {
    KillTimer(hwnd, kSpinTimer);
    if (!g_transmitting) g_angle = 0;
  }
}

RECT WorkAreaOf(HMONITOR monitor) {
  MONITORINFO info{};
  info.cbSize = sizeof(info);
  if (monitor != nullptr && GetMonitorInfoW(monitor, &info)) return info.rcWork;
  return RECT{0, 0, GetSystemMetrics(SM_CXSCREEN), GetSystemMetrics(SM_CYSCREEN)};
}

RECT WorkAreaForWindow(HWND hwnd) {
  return WorkAreaOf(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST));
}

RECT WorkAreaForPoint(int x, int y) {
  const POINT point{x, y};
  return WorkAreaOf(MonitorFromPoint(point, MONITOR_DEFAULTTONEAREST));
}

int ClampInto(int value, int low, int high) {
  if (high < low) return low;
  if (value < low) return low;
  if (value > high) return high;
  return value;
}

void PlacePanel() {
  if (!g_bubble || !g_panel) return;
  g_dpi = ReadDpi(g_panel);
  RECT bubble;
  GetWindowRect(g_bubble, &bubble);
  const RECT work = WorkAreaForWindow(g_bubble);
  const int width = Scale(320);
  const int height = PanelHeight();
  const int gap = Scale(8);
  const int left_x = bubble.left - width - gap;
  const int right_x = bubble.right + gap;
  int x = left_x;
  if (left_x < work.left) {
    x = right_x + width <= work.right ? right_x : left_x;
    if (right_x + width > work.right) {
      const int room_left = bubble.left - work.left;
      const int room_right = work.right - bubble.right;
      x = room_right >= room_left ? right_x : left_x;
    }
  }
  x = ClampInto(x, work.left, work.right - width);
  const int y = ClampInto(bubble.top, work.top, work.bottom - height);
  SetWindowPos(g_panel, HWND_TOPMOST, x, y, width, height, SWP_SHOWWINDOW);
  PaintPanelWindow(g_panel);
}

LRESULT CALLBACK PanelProc(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam) {
  switch (message) {
    case WM_LBUTTONUP: {
      const int x = GET_X_LPARAM(lparam);
      const int y = GET_Y_LPARAM(lparam);
      RECT rect;
      GetClientRect(hwnd, &rect);
      if (y <= Scale(40) && x >= rect.right - Scale(40)) {
        Emit("closePanel");
        ShowWindow(hwnd, SW_HIDE);
        return 0;
      }
      if (y >= rect.bottom - Scale(52)) {
        if (g_transmitting || g_can_transmit) Emit("transmit");
        return 0;
      }
      const int shift = (g_receiving_from.empty() ? 0 : Scale(34)) + (g_show_sync ? Scale(40) : 0);
      if (g_show_sync) {
        const int sync_top = Scale(90) + (g_receiving_from.empty() ? 0 : Scale(34));
        if (y >= sync_top && y < sync_top + Scale(18)) {
          Emit("autosync", "", !g_auto_sync, 0);
          return 0;
        }
        if (y >= sync_top + Scale(18) && y < sync_top + Scale(40)) {
          Emit("resync");
          return 0;
        }
      }
      int row_y = Scale(90) + shift;
      if (g_show_connect) {
        const int connect_top = Scale(114) + shift;
        if (y >= connect_top && y < connect_top + Scale(34)) {
          Emit("connect");
          return 0;
        }
        row_y = Scale(160) + shift;
      }
      const int row_h = (g_show_sync ? Scale(104) : Scale(78));
      for (const auto& device : g_devices) {
        const int this_h = row_h + (device.show_channels ? Scale(28) : 0);
        if (y >= row_y && y < row_y + this_h) {
          if (device.show_channels && y >= row_y + row_h - Scale(8)) {
            if (!device.channels.empty()) {
              const bool left_on = device.channels != "right";
              const bool right_on = device.channels != "left";
              bool next_left = left_on;
              bool next_right = right_on;
              if (x < Scale(52)) next_left = !left_on;
              else if (x < Scale(90)) next_right = !right_on;
              if (next_left || next_right) {
                const int side = next_left && next_right ? 0 : (next_left ? 1 : 2);
                Emit("channels", device.id, device.enabled, side);
              }
            }
          } else if (x >= rect.right - Scale(70) && y < row_y + Scale(40) && device.switch_enabled) {
            Emit("toggle", device.id, !device.enabled, device.volume);
          } else if (g_show_sync && y >= row_y + Scale(64) && y < row_y + row_h) {
            if (x < Scale(50)) Emit("delay", device.id, device.enabled, device.delay_ms - 10);
            else if (x < Scale(110)) Emit("delay", device.id, device.enabled, device.delay_ms + 10);
            else Emit("delay", device.id, device.enabled, 0);
          } else if (y >= row_y + Scale(44) && y < row_y + Scale(64)) {
            const int left = Scale(22);
            const int right = rect.right - Scale(56);
            const int volume = std::clamp((x - left) * 100 / (std::max)(1, right - left), 0, 100);
            Emit("volume", device.id, device.enabled, volume);
          }
          return 0;
        }
        row_y += this_h;
      }
      return 0;
    }
    case WM_CLOSE:
      Emit("closePanel");
      ShowWindow(hwnd, SW_HIDE);
      return 0;
  }
  return DefWindowProc(hwnd, message, wparam, lparam);
}

LRESULT CALLBACK BubbleProc(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam) {
  switch (message) {
    case WM_TIMER:
      if (wparam == kSpinTimer) {
        g_angle += 8;
        if (g_angle >= 360) g_angle -= 360;
        PaintBubbleWindow(hwnd);
      }
      return 0;
    case WM_LBUTTONDOWN:
      g_dragging = true;
      g_moved = false;
      GetCursorPos(&g_drag_start);
      {
        RECT rect;
        GetWindowRect(hwnd, &rect);
        g_window_start = {rect.left, rect.top};
      }
      SetCapture(hwnd);
      return 0;
    case WM_MOUSEMOVE:
      if (g_dragging) {
        POINT now;
        GetCursorPos(&now);
        const int dx = now.x - g_drag_start.x;
        const int dy = now.y - g_drag_start.y;
        if (dx * dx + dy * dy > 16) g_moved = true;
        SetWindowPos(hwnd, HWND_TOPMOST, g_window_start.x + dx, g_window_start.y + dy, 0, 0, SWP_NOSIZE);
        if (g_panel_open) PlacePanel();
      }
      return 0;
    case WM_LBUTTONUP:
      if (g_dragging) {
        ReleaseCapture();
        g_dragging = false;
        if (!g_moved) {
          Emit("tap");
        } else {
          SnapAndRemember(hwnd);
        }
      }
      return 0;
    case WM_RBUTTONUP: {
      POINT pt;
      GetCursorPos(&pt);
      HMENU menu = CreatePopupMenu();
      AppendMenuW(menu, MF_STRING, kMenuOpen, L"Abrir panel");
      AppendMenuW(menu, g_transmitting ? MF_STRING : MF_GRAYED, kMenuStop, L"Detener transmisión");
      AppendMenuW(menu, MF_STRING, kMenuHide, L"Ocultar burbuja");
      const UINT cmd = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON, pt.x, pt.y, 0, hwnd, nullptr);
      DestroyMenu(menu);
      if (cmd == kMenuOpen) Emit("tap");
      if (cmd == kMenuStop) Emit("stop");
      if (cmd == kMenuHide) Emit("hide");
      return 0;
    }
    case WM_SHOWWINDOW:
      SyncSpin(hwnd);
      return 0;
  }
  return DefWindowProc(hwnd, message, wparam, lparam);
}

void BubblePosPath(wchar_t* path, size_t count) {
  path[0] = L'\0';
  PWSTR local = nullptr;
  if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &local)) && local != nullptr) {
    wcsncpy_s(path, count, local, _TRUNCATE);
    CoTaskMemFree(local);
    wcsncat_s(path, count, L"\\TK Music", _TRUNCATE);
    CreateDirectoryW(path, nullptr);
    wcsncat_s(path, count, L"\\bubble_pos.txt", _TRUNCATE);
  }
}

void RestoreBubblePosition(int* x, int* y, int size) {
  wchar_t path[MAX_PATH]{};
  BubblePosPath(path, MAX_PATH);
  if (path[0] == L'\0') return;
  FILE* file = nullptr;
  if (_wfopen_s(&file, path, L"r") != 0 || file == nullptr) return;
  int saved_x = *x;
  int saved_y = *y;
  if (fwscanf_s(file, L"%d %d", &saved_x, &saved_y) == 2) {
    const RECT work = WorkAreaForPoint(saved_x, saved_y);
    *x = ClampInto(saved_x, work.left, work.right - size);
    *y = ClampInto(saved_y, work.top, work.bottom - size);
  }
  fclose(file);
}

void SnapAndRemember(HWND hwnd) {
  RECT rect{};
  GetWindowRect(hwnd, &rect);
  const int size = rect.right - rect.left;
  const RECT work = WorkAreaForWindow(hwnd);
  const int center = rect.left + size / 2;
  const int middle = work.left + (work.right - work.left) / 2;
  const int x = center < middle ? work.left : work.right - size;
  const int y = ClampInto(rect.top, work.top, work.bottom - size);
  SetWindowPos(hwnd, HWND_TOPMOST, x, y, size, size, SWP_NOACTIVATE);
  wchar_t path[MAX_PATH]{};
  BubblePosPath(path, MAX_PATH);
  FILE* file = nullptr;
  if (path[0] != L'\0' && _wfopen_s(&file, path, L"w") == 0 && file != nullptr) {
    fwprintf(file, L"%d %d\n", x, y);
    fclose(file);
  }
  if (g_panel_open) PlacePanel();
}

void FitBubbleWindow() {
  if (!g_bubble) return;
  RECT rect{};
  GetWindowRect(g_bubble, &rect);
  const int size = BubbleSize();
  const RECT work = WorkAreaForWindow(g_bubble);
  const int x = ClampInto(rect.left, work.left, work.right - size);
  const int y = ClampInto(rect.top, work.top, work.bottom - size);
  SetWindowPos(g_bubble, HWND_TOPMOST, x, y, size, size, SWP_NOACTIVATE);
}

void EnsureWindows() {
  static bool registered = false;
  if (!registered) {
    WNDCLASSW bubble{};
    bubble.lpfnWndProc = BubbleProc;
    bubble.hInstance = GetModuleHandle(nullptr);
    bubble.lpszClassName = kBubbleClass;
    bubble.hCursor = LoadCursor(nullptr, IDC_HAND);
    RegisterClassW(&bubble);
    WNDCLASSW panel{};
    panel.lpfnWndProc = PanelProc;
    panel.hInstance = GetModuleHandle(nullptr);
    panel.lpszClassName = kPanelClass;
    panel.hCursor = LoadCursor(nullptr, IDC_ARROW);
    RegisterClassW(&panel);
    registered = true;
  }
  if (!g_bubble) {
    g_dpi = ReadDpi(nullptr);
    const int size = BubbleSize();
    int x = GetSystemMetrics(SM_CXSCREEN) - size - Scale(24);
    int y = GetSystemMetrics(SM_CYSCREEN) / 3;
    RestoreBubblePosition(&x, &y, size);
    g_bubble = CreateWindowExW(WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_LAYERED, kBubbleClass,
                               L"TK Music", WS_POPUP, x, y, size, size, nullptr, nullptr,
                               GetModuleHandle(nullptr), nullptr);
  }
  if (!g_panel) {
    g_panel = CreateWindowExW(WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_LAYERED, kPanelClass,
                              L"Transmitir sonido", WS_POPUP, 0, 0, Scale(320), Scale(360), nullptr,
                              nullptr, GetModuleHandle(nullptr), nullptr);
  }
}

}  // namespace

void FloatingBubble::SetActionHandler(ActionFn handler) {
  action_ = std::move(handler);
  g_action = action_;
}

void FloatingBubble::Show(const BubbleSnapshot& snapshot) {
  ReadSnapshot(snapshot);
  EnsureWindows();
  FitBubbleWindow();
  ShowWindow(g_bubble, SW_SHOWNOACTIVATE);
  PaintBubbleWindow(g_bubble);
  SyncSpin(g_bubble);
  if (g_panel_open) {
    PlacePanel();
  } else if (g_panel) {
    ShowWindow(g_panel, SW_HIDE);
  }
}

void FloatingBubble::Hide() {
  if (g_bubble) KillTimer(g_bubble, kSpinTimer);
  if (g_panel) ShowWindow(g_panel, SW_HIDE);
  if (g_bubble) ShowWindow(g_bubble, SW_HIDE);
}
