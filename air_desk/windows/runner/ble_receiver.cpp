#include "ble_receiver.h"

#include <flutter/standard_method_codec.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Devices.Bluetooth.Advertisement.h>
#include <winrt/Windows.Storage.Streams.h>

#include <map>
#include <memory>
#include <mutex>
#include <vector>
#include <stdexcept>

namespace {
using namespace winrt::Windows::Devices::Bluetooth::Advertisement;
using winrt::Windows::Storage::Streams::DataReader;
using Value = flutter::EncodableValue;

struct Inbox {
  std::mutex lock;
  std::map<uint32_t, std::vector<uint8_t>> frames;
};

class Scanner {
 public:
  ~Scanner() { Stop(); }
  void Stop() noexcept {
    if (watcher_) {
      try {
        watcher_.Received(token_);
        watcher_.Stop();
      } catch (...) {}
      watcher_ = nullptr;
    }
    inbox_.reset();
  }

  flutter::EncodableList Poll() {
    if (!watcher_) {
      inbox_ = std::make_shared<Inbox>();
      watcher_ = BluetoothLEAdvertisementWatcher();
      watcher_.ScanningMode(BluetoothLEScanningMode::Passive);
      const auto queue = inbox_;
      token_ = watcher_.Received([queue](const BluetoothLEAdvertisementWatcher&,
                  const BluetoothLEAdvertisementReceivedEventArgs& event) noexcept {
        try {
          for (const auto& part : event.Advertisement().ManufacturerData()) {
            if (part.CompanyId() != 0xffff || part.Data().Length() != 24) continue;
            std::vector<uint8_t> bytes(24);
            DataReader::FromBuffer(part.Data()).ReadBytes(bytes);
            if (bytes[0] != 'A' || bytes[1] != '1') continue;
            uint32_t id = 0;
            for (int i = 6; i >= 3; --i) id = (id << 8) | bytes[i];
            std::lock_guard<std::mutex> guard(queue->lock);
            if (queue->frames.size() < 32 || queue->frames.count(id)) {
              queue->frames[id] = std::move(bytes);
            }
          }
        } catch (...) {}  // A revoked radio must not unwind a WinRT callback.
      });
      watcher_.Start();
    }
    const auto status = watcher_.Status();
    if (status == BluetoothLEAdvertisementWatcherStatus::Aborted ||
        status == BluetoothLEAdvertisementWatcherStatus::Stopped) {
      throw std::runtime_error("BLE watcher stopped");
    }
    flutter::EncodableList result;
    std::lock_guard<std::mutex> guard(inbox_->lock);
    for (auto& entry : inbox_->frames) result.emplace_back(std::move(entry.second));
    inbox_->frames.clear();
    return result;
  }

 private:
  BluetoothLEAdvertisementWatcher watcher_{nullptr};
  winrt::event_token token_{};
  std::shared_ptr<Inbox> inbox_;
};
}  // namespace

std::unique_ptr<BleChannel> MakeBleChannel(flutter::BinaryMessenger* messenger) {
  auto channel = std::make_unique<BleChannel>(
      messenger, "airdesk/ble", &flutter::StandardMethodCodec::GetInstance());
  auto scanner = std::make_shared<Scanner>();
  channel->SetMethodCallHandler([scanner](const flutter::MethodCall<Value>& call,
                std::unique_ptr<flutter::MethodResult<Value>> result) {
    try {
      if (call.method_name() == "poll") {
        result->Success(Value(scanner->Poll()));
      } else if (call.method_name() == "stop") {
        scanner->Stop();
        result->Success();
      } else {
        result->NotImplemented();
      }
    } catch (...) {
      scanner->Stop();
      result->Error("bluetooth", "Bluetooth unavailable");
    }
  });
  return channel;
}
