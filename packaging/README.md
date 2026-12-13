# 桌面安装包

Windows 上用 Flutter 3.44.8 与 Visual Studio 的 x64 C++ 工具生成 Release。回到仓库根目录执行下列命令。Inno Setup 6.7.3 的 ISCC.exe 需在 PATH 中。若需免安装分发，确保目标系统已安装 Microsoft Visual C++ 2015–2022 x64 运行库，或按微软再发行条款随程序提供对应 DLL。

```powershell
Set-Location air_desk
flutter pub get
flutter build windows --release
Set-Location ..
New-Item -ItemType Directory -Path dist/AirDesk-Windows-x64/tools -Force
Copy-Item air_desk/build/windows/x64/runner/Release/* dist/AirDesk-Windows-x64 -Recurse -Force
Copy-Item tools/calibrate.html dist/AirDesk-Windows-x64/tools
Copy-Item AIRNODE.md,CALIBRATION.md dist/AirDesk-Windows-x64
ISCC.exe packaging/windows.iss
```

安装器只写当前用户的应用和快捷方式。退出托盘进程后再升级。卸载保留用户目录下的 AirDesk 历史与偏好。官方发布的 Windows 安装包包含所需运行库。

macOS 由 [.github/workflows/macos.yml](../.github/workflows/macos.yml) 构建，生成包含应用和 Applications 快捷方式的磁盘映像。工作流检查签名完整性，未使用 Developer ID，未做 Apple 公证。
