# 头控鼠标 · Windows x64

适用于 64 位 Windows 10 版本 2004（内部版本 19041）及以上或 Windows 11。下载 [Windows 预览版](https://github.com/cloudinnng/GazeMouseController/releases/tag/v0.1.0-windows) 的 `GazeMouseController.exe`。程序内置 .NET 运行时和人脸识别模型，无需单独下载模型。如果缺少 Visual C++ 运行库，请安装[微软官方 x64 运行库](https://aka.ms/vc14/vc_redist.x64.exe)。此版本没有代码签名。

## 使用

1. 打开程序，在 Windows 隐私设置中允许桌面应用访问摄像头。若提示占用，请关闭正在使用摄像头的应用，再点「打开相机」。
2. 选择相机、屏幕和分辨率。实际分辨率与处理速度显示在相机下方。点「显示预览」确认脸位于虚线椭圆内，保持光照均匀，让双眼、鼻子和嘴角清晰可见。
3. 看到「已锁定中央人脸」后开始校准。脸依次转向圆点并稳住，每屏 9 点校准、4 点验证。换屏后有 2 秒准备时间。按 Esc 或点「取消校准」可随时退出，旧校准会保留。
4. 点击「启动头控」。转头移动指针，用鼠标或触控板微调、点击、拖动或滚动。单屏模式下手动移出该屏，头控会暂停定位。屏幕布局变更后需手动重新启动。
5. 关闭窗口会隐藏到系统托盘，相机和已启动的头控继续运行。左键单击托盘图标恢复，右键可暂停或退出。暂停头控仍会采集画面，关闭相机或退出后停止采集。

程序启动时，若相机、实际采集尺寸和所选屏幕布局与保存的配置一致，锁定人脸后会自动启动一次。校准系数和设置保存在 `%LOCALAPPDATA%\GazeMouseController`。画面仅在本机处理，不保存、不上传。多屏位置与验证误差使用物理像素。验证要求每屏至少 3 个点预测到正确屏幕。

Windows 版用双眼、鼻尖和嘴角估计方向，macOS 版使用苹果 Vision 提供的眼部、鼻部与下颌轮廓。请在 Windows 上重新校准。静态样图和模拟测试无法反映实际转头时的精度、帧率或不同摄像头的兼容性。

## 从源码构建

在仓库根目录使用 .NET 10 SDK（本次构建使用 10.0.201）。首次还原依赖需访问 NuGet。macOS 和 Windows 均可执行下列命令。

```sh
dotnet run --project Windows/Tests -c Release
dotnet publish Windows/App -c Release -o build/windows
```

生成的单文件为 `build/windows/GazeMouseController.exe`。在 Windows PowerShell 中运行以下自检，退出码 0 表示模型加载、空画面检测、主窗口创建和屏幕枚举通过。自检不会打开相机或移动指针。

```powershell
(Start-Process .\build\windows\GazeMouseController.exe -ArgumentList '--self-test' -Wait -PassThru).ExitCode
```

## 依赖

- [OpenCV Zoo 的 YuNet 模型](https://github.com/opencv/opencv_zoo/tree/main/models/face_detection_yunet)，原文件 `face_detection_yunet_2023mar.onnx`，使用 [MIT 许可](Core/yunet.LICENSE)。SHA-256 为 `8f2383e4dd3cfbb4553ea8718107fc0423210dc964f9f4280604804ed2552fa4`。
- [ONNX Runtime](https://github.com/microsoft/onnxruntime) 在本机使用 CPU 推理，程序关闭了它的遥测。第三方许可可在主窗口查看。
- 窗口和托盘使用 Windows Forms，相机采集使用 MediaCapture，鼠标接管使用 Windows 原始输入。图标由仓库中的 [原图](../Assets/AppIcon.png) 转换而来。
