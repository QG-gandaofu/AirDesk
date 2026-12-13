#pragma once
#include <windows.h>
#include <flutter/method_channel.h>
#include <flutter/encodable_value.h>
#include <memory>
#include <optional>

class Desktop {
 public:
  void Attach(HWND hwnd, flutter::BinaryMessenger* messenger);
  void Detach();
  std::optional<LRESULT> Handle(UINT msg, WPARAM wp, LPARAM lp);
 private:
  void AddIcon();
  void Show();
  void Menu();
  void Clear();
  void Border();
  void Notify(const std::string& text);
  HWND hwnd_ = nullptr;
  HWND edge_ = nullptr;
  bool tray_ = false;
  bool quiet_ = false;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
};
