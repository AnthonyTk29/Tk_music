#include "floating_bubble.h"

#include <windows.h>
#include <windowsx.h>

#include <algorithm>
#include <string>
#include <vector>

namespace {

constexpr wchar_t kBubbleClass[] = L"TkMusicFloatingBubble";
constexpr wchar_t kPanelClass[] = L"TkMusicFloatingPanel";
constexpr int kBubbleSize = 72;
constexpr UINT kMenuOpen = 1;
constexpr UINT kMenuStop = 2;
constexpr UINT kMenuHide = 3;

struct DeviceRow {
  std::string id;
  std::wstring name;
  bool enabled = true;
  int volume = 80;
  bool supports_live = true;
};

HWND g_bubble = nullptr;
HWND g_panel = nullptr;
FloatingBubble::ActionFn g_action;
bool g_transmitting = false;
bool g_panel_open = false;
int g_count = 0;
std::wstring g_source = L"Sonido de la PC";
std::wstring g_status;
bool g_can_transmit = false;
std::vector<DeviceRow> g_devices;
POINT g_drag_start{};
POINT g_window_start{};
bool g_dragging = false;
bool g_moved = false;

std::wstring Utf8ToWide(const std::string& text) {
  if (text.empty()) return L"";
  const int size = MultiByteToWideChar(CP_UTF8, 0, text.c_str(), -1, nullptr, 0);
  if (size <= 1) return L"";
  std::wstring out(static_cast<size_t>(size - 1), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, text.c_str(), -1, out.data(), size);
  return out;
}

std::string WideToUtf8(const std::wstring& wide) {
  if (wide.empty()) return "";
  const int size = WideCharToMultiByte(CP_UTF8, 0, wide.c_str(), -1, nullptr, 0, nullptr, nullptr);
  if (size <= 1) return "";
  std::string out(static_cast<size_t>(size - 1), '\0');
  WideCharToMultiByte(CP_UTF8, 0, wide.c_str(), -1, out.data(), size, nullptr, nullptr);
  return out;
}

void Emit(const std::string& type, flutter::EncodableMap payload = {}) {
  if (g_action) g_action(type, payload);
}

const flutter::EncodableValue* Find(const flutter::EncodableMap& map, const char* key) {
  auto it = map.find(flutter::EncodableValue(key));
  return it == map.end() ? nullptr : &it->second;
}

void ReadSnapshot(const flutter::EncodableMap& snapshot) {
  if (const auto* v = Find(snapshot, "transmitting")) {
    if (const auto* b = std::get_if<bool>(v)) g_transmitting = *b;
  }
  if (const auto* v = Find(snapshot, "panelOpen")) {
    if (const auto* b = std::get_if<bool>(v)) g_panel_open = *b;
  }
  if (const auto* v = Find(snapshot, "receivingCount")) {
    if (const auto* n = std::get_if<int32_t>(v)) g_count = *n;
  }
  if (const auto* v = Find(snapshot, "sourceLabel")) {
    if (const auto* s = std::get_if<std::string>(v)) g_source = Utf8ToWide(*s);
  }
  if (const auto* v = Find(snapshot, "status")) {
    if (const auto* s = std::get_if<std::string>(v)) g_status = Utf8ToWide(*s);
  }
  if (const auto* v = Find(snapshot, "canTransmit")) {
    if (const auto* b = std::get_if<bool>(v)) g_can_transmit = *b;
  }
  g_devices.clear();
  if (const auto* v = Find(snapshot, "devices")) {
    if (const auto* list = std::get_if<flutter::EncodableList>(v)) {
      for (const auto& item : *list) {
        const auto* map = std::get_if<flutter::EncodableMap>(&item);
        if (!map) continue;
        DeviceRow row;
        if (const auto* id = Find(*map, "id")) {
          if (const auto* s = std::get_if<std::string>(id)) row.id = *s;
        }
        if (const auto* name = Find(*map, "name")) {
          if (const auto* s = std::get_if<std::string>(name)) row.name = Utf8ToWide(*s);
        }
        if (const auto* enabled = Find(*map, "enabled")) {
          if (const auto* b = std::get_if<bool>(enabled)) row.enabled = *b;
        }
        if (const auto* volume = Find(*map, "volume")) {
          if (const auto* n = std::get_if<int32_t>(volume)) row.volume = *n;
        }
        if (const auto* live = Find(*map, "supportsLive")) {
          if (const auto* b = std::get_if<bool>(live)) row.supports_live = *b;
        }
        g_devices.push_back(std::move(row));
      }
    }
  }
}

void PaintBubble(HWND hwnd) {
  PAINTSTRUCT ps;
  HDC hdc = BeginPaint(hwnd, &ps);
  RECT rect;
  GetClientRect(hwnd, &rect);
  HBRUSH clear = CreateSolidBrush(RGB(1, 1, 1));
  FillRect(hdc, &rect, clear);
  DeleteObject(clear);

  const int cx = (rect.right - rect.left) / 2;
  const int cy = (rect.bottom - rect.top) / 2;
  if (g_transmitting) {
    HPEN ring = CreatePen(PS_SOLID, 3, RGB(63, 211, 255));
    HGDIOBJ old = SelectObject(hdc, ring);
    SelectObject(hdc, GetStockObject(NULL_BRUSH));
    Ellipse(hdc, 4, 4, rect.right - 4, rect.bottom - 4);
    SelectObject(hdc, old);
    DeleteObject(ring);
  }
  HBRUSH fill = CreateSolidBrush(RGB(47, 127, 255));
  HGDIOBJ old_brush = SelectObject(hdc, fill);
  HPEN pen = CreatePen(PS_SOLID, 1, RGB(47, 127, 255));
  HGDIOBJ old_pen = SelectObject(hdc, pen);
  Ellipse(hdc, 14, 14, rect.right - 14, rect.bottom - 14);
  SelectObject(hdc, old_brush);
  SelectObject(hdc, old_pen);
  DeleteObject(fill);
  DeleteObject(pen);

  // Auriculares, dibujados a mano para no depender de una fuente de íconos.
  HPEN white = CreatePen(PS_SOLID, 3, RGB(255, 255, 255));
  HGDIOBJ old_white = SelectObject(hdc, white);
  SelectObject(hdc, GetStockObject(NULL_BRUSH));
  Arc(hdc, cx - 12, cy - 12, cx + 12, cy + 10, cx + 12, cy, cx - 12, cy);
  MoveToEx(hdc, cx - 12, cy, nullptr);
  LineTo(hdc, cx - 12, cy + 8);
  MoveToEx(hdc, cx + 12, cy, nullptr);
  LineTo(hdc, cx + 12, cy + 8);
  SelectObject(hdc, old_white);
  DeleteObject(white);

  if (g_transmitting && g_count > 0) {
    HBRUSH badge = CreateSolidBrush(RGB(255, 255, 255));
    HGDIOBJ old_badge = SelectObject(hdc, badge);
    Ellipse(hdc, rect.right - 26, 4, rect.right - 4, 26);
    SelectObject(hdc, old_badge);
    DeleteObject(badge);
    SetBkMode(hdc, TRANSPARENT);
    SetTextColor(hdc, RGB(16, 70, 214));
    wchar_t text[8];
    swprintf_s(text, L"%d", g_count);
    RECT badge_rect{rect.right - 26, 4, rect.right - 4, 26};
    DrawTextW(hdc, text, -1, &badge_rect, DT_CENTER | DT_VCENTER | DT_SINGLELINE);
  }
  EndPaint(hwnd, &ps);
}

void PaintPanel(HWND hwnd) {
  PAINTSTRUCT ps;
  HDC hdc = BeginPaint(hwnd, &ps);
  RECT rect;
  GetClientRect(hwnd, &rect);
  HBRUSH bg = CreateSolidBrush(RGB(18, 26, 44));
  FillRect(hdc, &rect, bg);
  DeleteObject(bg);
  SetBkMode(hdc, TRANSPARENT);
  SetTextColor(hdc, RGB(255, 255, 255));
  RECT title{16, 12, rect.right - 40, 36};
  DrawTextW(hdc, L"Transmitir sonido", -1, &title, DT_LEFT | DT_SINGLELINE);
  SetTextColor(hdc, RGB(180, 190, 210));
  RECT source{16, 36, rect.right - 16, 56};
  DrawTextW(hdc, g_source.c_str(), -1, &source, DT_LEFT | DT_SINGLELINE);

  int y = 68;
  for (const auto& device : g_devices) {
    SetTextColor(hdc, RGB(255, 255, 255));
    RECT name{16, y, rect.right - 70, y + 20};
    DrawTextW(hdc, device.name.c_str(), -1, &name, DT_LEFT | DT_SINGLELINE | DT_END_ELLIPSIS);
    SetTextColor(hdc, RGB(160, 170, 190));
    RECT state{16, y + 18, rect.right - 70, y + 36};
    const wchar_t* label = !device.supports_live
                               ? L"Actualizá TK Music en ese equipo"
                               : (device.enabled ? L"Conectado" : L"Apagado para esta transmisión");
    DrawTextW(hdc, label, -1, &state, DT_LEFT | DT_SINGLELINE);

    RECT toggle{rect.right - 58, y + 6, rect.right - 16, y + 28};
    HBRUSH toggle_brush = CreateSolidBrush(device.enabled && device.supports_live
                                               ? RGB(47, 127, 255)
                                               : RGB(70, 78, 96));
    FillRect(hdc, &toggle, toggle_brush);
    DeleteObject(toggle_brush);

    RECT bar{16, y + 42, rect.right - 56, y + 50};
    HBRUSH track = CreateSolidBrush(RGB(40, 50, 72));
    FillRect(hdc, &bar, track);
    DeleteObject(track);
    RECT fill = bar;
    fill.right = bar.left + (bar.right - bar.left) * device.volume / 100;
    HBRUSH fill_brush = CreateSolidBrush(device.enabled ? RGB(63, 180, 255) : RGB(90, 98, 116));
    FillRect(hdc, &fill, fill_brush);
    DeleteObject(fill_brush);
    wchar_t volume[8];
    swprintf_s(volume, L"%d%%", device.volume);
    SetTextColor(hdc, RGB(200, 210, 225));
    RECT volume_rect{rect.right - 50, y + 36, rect.right - 12, y + 56};
    DrawTextW(hdc, volume, -1, &volume_rect, DT_RIGHT | DT_SINGLELINE);
    y += 68;
  }

  RECT button{16, rect.bottom - 52, rect.right - 16, rect.bottom - 16};
  HBRUSH button_brush = CreateSolidBrush(g_transmitting ? RGB(220, 64, 72) : RGB(47, 160, 255));
  FillRect(hdc, &button, button_brush);
  DeleteObject(button_brush);
  SetTextColor(hdc, RGB(255, 255, 255));
  wchar_t button_text[64];
  if (g_transmitting) {
    wcscpy_s(button_text, L"Detener transmisión");
  } else {
    swprintf_s(button_text, L"Transmitir a %d dispositivos", g_count);
  }
  DrawTextW(hdc, button_text, -1, &button, DT_CENTER | DT_VCENTER | DT_SINGLELINE);
  if (!g_status.empty()) {
    SetTextColor(hdc, RGB(255, 196, 120));
    RECT status{16, rect.bottom - 74, rect.right - 16, rect.bottom - 54};
    DrawTextW(hdc, g_status.c_str(), -1, &status, DT_LEFT | DT_SINGLELINE | DT_END_ELLIPSIS);
  }
  EndPaint(hwnd, &ps);
}

void PlacePanel() {
  if (!g_bubble || !g_panel) return;
  RECT bubble;
  GetWindowRect(g_bubble, &bubble);
  const int height = 150 + static_cast<int>(g_devices.size()) * 68;
  SetWindowPos(g_panel, HWND_TOPMOST, bubble.left - 280, bubble.top, 300,
               (std::min)(height, 520), SWP_SHOWWINDOW);
}

LRESULT CALLBACK PanelProc(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam) {
  switch (message) {
    case WM_PAINT:
      PaintPanel(hwnd);
      return 0;
    case WM_LBUTTONUP: {
      const int x = GET_X_LPARAM(lparam);
      const int y = GET_Y_LPARAM(lparam);
      RECT rect;
      GetClientRect(hwnd, &rect);
      if (y >= rect.bottom - 52) {
        Emit("transmit");
        return 0;
      }
      int row_y = 68;
      for (const auto& device : g_devices) {
        if (y >= row_y && y < row_y + 68) {
          if (x >= rect.right - 58 && y < row_y + 32 && device.supports_live) {
            Emit("toggle", {{flutter::EncodableValue("id"), flutter::EncodableValue(device.id)},
                            {flutter::EncodableValue("enabled"), flutter::EncodableValue(!device.enabled)}});
          } else if (y >= row_y + 36) {
            const int left = 16;
            const int right = rect.right - 56;
            const int volume = std::clamp((x - left) * 100 / (std::max)(1, right - left), 0, 100);
            Emit("volume", {{flutter::EncodableValue("id"), flutter::EncodableValue(device.id)},
                            {flutter::EncodableValue("volume"), flutter::EncodableValue(volume)}});
          }
          return 0;
        }
        row_y += 68;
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
    case WM_PAINT:
      PaintBubble(hwnd);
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
        SetWindowPos(hwnd, HWND_TOPMOST, g_window_start.x + dx, g_window_start.y + dy, 0, 0,
                     SWP_NOSIZE);
        if (g_panel_open) PlacePanel();
      }
      return 0;
    case WM_LBUTTONUP:
      if (g_dragging) {
        ReleaseCapture();
        g_dragging = false;
        if (!g_moved) Emit("tap");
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
  }
  return DefWindowProc(hwnd, message, wparam, lparam);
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
    panel.hbrBackground = nullptr;
    RegisterClassW(&panel);
    registered = true;
  }
  if (!g_bubble) {
    const int x = GetSystemMetrics(SM_CXSCREEN) - kBubbleSize - 24;
    const int y = GetSystemMetrics(SM_CYSCREEN) / 3;
    g_bubble = CreateWindowExW(WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_LAYERED, kBubbleClass,
                               L"TK Music", WS_POPUP, x, y, kBubbleSize, kBubbleSize, nullptr,
                               nullptr, GetModuleHandle(nullptr), nullptr);
    SetLayeredWindowAttributes(g_bubble, RGB(1, 1, 1), 0, LWA_COLORKEY);
  }
  if (!g_panel) {
    g_panel = CreateWindowExW(WS_EX_TOPMOST | WS_EX_TOOLWINDOW, kPanelClass, L"Transmitir sonido",
                              WS_POPUP | WS_BORDER, 0, 0, 300, 360, nullptr, nullptr,
                              GetModuleHandle(nullptr), nullptr);
  }
}

}  // namespace

void FloatingBubble::SetActionHandler(ActionFn handler) {
  action_ = std::move(handler);
  g_action = action_;
}

void FloatingBubble::Show(const flutter::EncodableMap& snapshot) {
  ReadSnapshot(snapshot);
  EnsureWindows();
  ShowWindow(g_bubble, SW_SHOWNOACTIVATE);
  InvalidateRect(g_bubble, nullptr, TRUE);
  if (g_panel_open) {
    PlacePanel();
    InvalidateRect(g_panel, nullptr, TRUE);
  } else if (g_panel) {
    ShowWindow(g_panel, SW_HIDE);
  }
}

void FloatingBubble::Hide() {
  if (g_panel) ShowWindow(g_panel, SW_HIDE);
  if (g_bubble) ShowWindow(g_bubble, SW_HIDE);
}
