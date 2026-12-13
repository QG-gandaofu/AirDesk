#pragma once
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <memory>
using BleChannel = flutter::MethodChannel<flutter::EncodableValue>;
std::unique_ptr<BleChannel> MakeBleChannel(flutter::BinaryMessenger* messenger);
