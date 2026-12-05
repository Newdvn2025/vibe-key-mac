# Vibe Key for Mac

Vibe Key 是连接小米蓝牙遥控器 2 Pro 和 AI Passport 的 macOS 菜单栏客户端，提供语音输入与按键快捷操作。

![Vibe Key 双设备示意](assets/cover.jpg)

## 构建

需要 macOS 14 或以上和兼容 Swift 6 的工具链。

```sh
swift build --package-path mac-app
swift test --package-path mac-app
```

菜单栏应用打包可运行 `bash scripts/make-app.sh`。脚本同时构建虚拟麦克风组件。构建时可使用本机签名身份或临时签名。固件镜像是可选项，只有放入通过哈希校验的对应镜像和说明文件才会随应用打包。

AI Passport 的配套源码见 [硬件应用仓库](https://github.com/Newdvn2025/ai-passport-vibe-key)。

虚拟音频驱动使用的 Apple 示例源码保留在 `audio-driver/vendor`，其许可见 [Apple 示例许可](audio-driver/vendor/LICENSE.txt)。
