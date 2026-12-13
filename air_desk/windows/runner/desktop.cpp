#include "desktop.h"
#include <flutter/standard_method_codec.h>
#include <shellapi.h>
#include "resource.h"

namespace {
using Value = flutter::EncodableValue;
constexpr UINT kTray = WM_APP + 42;
constexpr UINT_PTR kEndBorder = 402;
const UINT kTaskbarCreated = RegisterWindowMessageW(L"TaskbarCreated");
NOTIFYICONDATAW Icon(HWND hwnd) {
  NOTIFYICONDATAW data{};
  data.cbSize = sizeof(data);
  data.hWnd = hwnd;
  data.uID = 1;
  return data;
}
}

void Desktop::Attach(HWND hwnd, flutter::BinaryMessenger* messenger) {
  hwnd_ = hwnd;
  AddIcon();
  channel_ = std::make_unique<flutter::MethodChannel<Value>>(
      messenger, "airdesk/desktop", &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    const auto* arg = call.arguments();
    if (call.method_name() == "quiet" && arg && std::holds_alternative<bool>(*arg)) {
      quiet_ = std::get<bool>(*arg);
      if (quiet_) Clear();
    } else if (call.method_name() == "border") {
      if (!quiet_) Border();
    } else if (call.method_name() == "notify" && arg && std::holds_alternative<std::string>(*arg)) {
      if (!quiet_) Notify(std::get<std::string>(*arg));
    } else {
      result->NotImplemented();
      return;
    }
    result->Success();
  });
}

void Desktop::AddIcon() {
  auto data = Icon(hwnd_);
  data.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  data.uCallbackMessage = kTray;
  data.hIcon = LoadIconW(GetModuleHandle(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON));
  wcscpy_s(data.szTip, L"清气 AirDesk");
  tray_ = Shell_NotifyIconW(NIM_ADD, &data) != FALSE;
  if (!tray_ && !IsWindowVisible(hwnd_)) Show();
}

void Desktop::Show() {
  ShowWindow(hwnd_, IsIconic(hwnd_) ? SW_RESTORE : SW_SHOW);
  SetForegroundWindow(hwnd_);
}

void Desktop::Menu() {
  POINT pos{};
  GetCursorPos(&pos);
  HMENU menu = CreatePopupMenu();
  AppendMenuW(menu, MF_STRING, 1, L"显示清气");
  AppendMenuW(menu, MF_STRING | (quiet_ ? MF_CHECKED : MF_UNCHECKED), 2, L"免打扰");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, 3, L"退出");
  SetForegroundWindow(hwnd_);
  const int action = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON,
                                   pos.x, pos.y, 0, hwnd_, nullptr);
  DestroyMenu(menu);
  PostMessageW(hwnd_, WM_NULL, 0, 0);
  if (action == 1) Show();
  if (action == 2 && channel_) channel_->InvokeMethod("toggleQuiet", nullptr);
  if (action == 3) DestroyWindow(hwnd_);
}

void Desktop::Notify(const std::string& text) {
  if (!tray_) return;
  auto data = Icon(hwnd_);
  data.uFlags = NIF_INFO;
  data.dwInfoFlags = NIIF_WARNING | NIIF_NOSOUND | NIIF_RESPECT_QUIET_TIME;
  wcscpy_s(data.szInfoTitle, L"清气 · 空气指标超限");
  MultiByteToWideChar(CP_UTF8, 0, text.c_str(), -1, data.szInfo, 256);
  Shell_NotifyIconW(NIM_MODIFY, &data);
}

void Desktop::Clear() {
  if (!hwnd_) return;
  KillTimer(hwnd_, kEndBorder);
  if (edge_) DestroyWindow(edge_);
  edge_ = nullptr;
  if (tray_) {
    auto data = Icon(hwnd_);
    data.uFlags = NIF_INFO;
    Shell_NotifyIconW(NIM_MODIFY, &data);
  }
}

void Desktop::Border() {
  MONITORINFO monitor{};
  monitor.cbSize = sizeof(monitor);
  if (!GetMonitorInfoW(MonitorFromWindow(hwnd_, MONITOR_DEFAULTTONEAREST), &monitor)) return;
  const auto& r = monitor.rcMonitor;
  const int w = r.right - r.left, h = r.bottom - r.top;
  const int b = MulDiv(7, GetDpiForWindow(hwnd_), 96);
  if (edge_) DestroyWindow(edge_);
  // A hollow, click-through frame. It never owns focus or covers the work area.
  edge_ = CreateWindowExW(WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE |
      WS_EX_LAYERED | WS_EX_TRANSPARENT, L"STATIC", L"", WS_POPUP,
      r.left, r.top, w, h, nullptr, nullptr, GetModuleHandle(nullptr), nullptr);
  if (!edge_) return;
  HRGN outer = CreateRectRgn(0, 0, w, h);
  HRGN inner = CreateRectRgn(b, b, w-b, h-b);
  const int shape = CombineRgn(outer, outer, inner, RGN_DIFF);
  DeleteObject(inner);
  if (shape == ERROR || !SetWindowRgn(edge_, outer, FALSE)) {
    DeleteObject(outer);
    Clear();
    return;
  }
  SetLayeredWindowAttributes(edge_, 0, 215, LWA_ALPHA);
  ShowWindow(edge_, SW_SHOWNOACTIVATE);
  UpdateWindow(edge_);
  HDC dc = GetDC(edge_);
  HBRUSH amber = CreateSolidBrush(RGB(255, 200, 26));
  RECT area{0, 0, w, h};
  FillRect(dc, &area, amber);
  DeleteObject(amber);
  ReleaseDC(edge_, dc);
  if (!SetTimer(hwnd_, kEndBorder, 5000, nullptr)) Clear();
}

std::optional<LRESULT> Desktop::Handle(UINT msg, WPARAM wp, LPARAM lp) {
  if (!hwnd_) return {};
  if (msg == kTaskbarCreated && kTaskbarCreated != 0) {
    AddIcon();
    return 0;
  }
  if (msg == WM_CLOSE && tray_) {
    ShowWindow(hwnd_, SW_HIDE);
    return 0;
  }
  if (msg == WM_APP + 43) {
    Show();
    return 0;
  }
  if (msg == kTray) {
    if (lp == WM_LBUTTONUP || lp == NIN_BALLOONUSERCLICK || lp == NIN_KEYSELECT) Show();
    if (lp == WM_RBUTTONUP || lp == WM_CONTEXTMENU) Menu();
    return 0;
  }
  if (msg == WM_TIMER && wp == kEndBorder) {
    KillTimer(hwnd_, kEndBorder);
    if (edge_) DestroyWindow(edge_);
    edge_ = nullptr;
    return 0;
  }
  return {};
}

void Desktop::Detach() {
  if (!hwnd_) return;
  Clear();
  auto data = Icon(hwnd_);
  Shell_NotifyIconW(NIM_DELETE, &data);
  channel_->SetMethodCallHandler(nullptr);
  channel_.reset();
  hwnd_ = nullptr;
}
