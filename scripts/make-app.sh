#!/bin/bash
# 把 swift build 的产物包成 VibeKey.app（LSUIElement 菜单栏应用）。
# 签名使用本机稳定身份（scripts/setup-signing.sh 创建），使辅助功能授权锚定在证书上，
# 避免 ad-hoc 签名时每次重建二进制都让授权失配。缺少身份时退回 ad-hoc 并给出警告。
set -euo pipefail
cd "$(dirname "$0")/.."
SIGN_IDENTITY="${VIBEKEY_SIGN_IDENTITY:-Vibe Key Local}"
identity_available() {
    security find-identity -p codesigning 2>/dev/null | grep -qF "$SIGN_IDENTITY"
}
if identity_available; then
    SIGN_ARGS=("--sign" "$SIGN_IDENTITY" "--timestamp=none")
else
    echo "警告：未找到签名身份「${SIGN_IDENTITY}」，退回 ad-hoc 签名；辅助功能授权会在下次重建后失效。先运行 scripts/setup-signing.sh" >&2
    SIGN_ARGS=("--sign" "-")
fi

python3 audio-driver/build.py
python3 audio-driver/package.py

# --disable-sandbox：CI/受限环境下 SwiftPM 的清单编译沙箱会嵌套失败。
# 构建目录默认放到 /tmp：本机安全策略会清理仓库内的 .build 中间文件，导致 build.db 损坏。
SCRATCH="${VIBEKEY_SCRATCH:-/tmp/vibekey-swift-build}"
swift build --disable-keychain --disable-sandbox -c release --package-path mac-app --scratch-path "$SCRATCH"

APP="build/VibeKey.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$SCRATCH/release/VibeKey" "$APP/Contents/MacOS/VibeKey"
cp docs/codex-integration.md "$APP/Contents/Resources/codex-integration.md"
cp scripts/vibekey-hook "$APP/Contents/Resources/vibekey-hook"
cp scripts/vibekey-workbuddy-hook "$APP/Contents/Resources/vibekey-workbuddy-hook"
cp "$SCRATCH/release/VibeKeyHook" "$APP/Contents/Resources/VibeKeyHook"
codesign --force "${SIGN_ARGS[@]}" "$APP/Contents/Resources/VibeKeyHook"

# 应用与设备图标
cp docs/xiaomi-protocol-reference.txt "$APP/Contents/Resources/xiaomi-protocol-reference.txt"
cp assets/icons/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp assets/icons/DeviceIcon.png "$APP/Contents/Resources/DeviceIcon.png"
cp outputs/Vibe-Key-Microphone-0.5.0.pkg "$APP/Contents/Resources/VibeKeyMicrophone.pkg"

# 随包带上已验证的合并镜像与应用内一键烧录使用的哈希记录。
mkdir -p "$APP/Contents/Resources/firmware"
python3 - "$APP/Contents/Resources/firmware" <<'PYFIRMWARE'
from pathlib import Path
import hashlib, json, re, shutil, sys
candidates=[]
for image in Path("outputs").glob("Vibe-Key-*-full.bin"):
    match=re.fullmatch(r"Vibe-Key-(\d+)\.(\d+)\.(\d+)-full\.bin",image.name)
    if match:candidates.append((tuple(map(int,match.groups())),image))
if not candidates:
    print("No optional verified firmware image present; packaging Mac client only")
    raise SystemExit(0)
version,image=max(candidates)
provenance=Path("outputs")/("firmware-provenance-"+".".join(map(str,version))+".json")
record=json.loads(provenance.read_text())
if hashlib.sha256(image.read_bytes()).hexdigest()!=record.get("full_bin_sha256"):
    raise SystemExit("Latest firmware hash does not match provenance")
target=Path(sys.argv[1])
shutil.copy2(image,target/image.name)
shutil.copy2(provenance,target/(image.stem+".json"))
print("Bundled only latest verified firmware:",image.name)
PYFIRMWARE

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>VibeKey</string>
    <key>CFBundleIdentifier</key>
    <string>cn.aigchong.vibekey</string>
    <key>CFBundleName</key>
    <string>Vibe Key</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleShortVersionString</key>
    <string>0.8.1</string>
    <key>CFBundleVersion</key>
    <string>81</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>用于将 Vibe Key 设备的语音传送到所选音频回环设备，交给豆包输入法处理。</string>
    <key>NSBluetoothAlwaysUsageDescription</key>
    <string>用于连接 Vibe Key 设备的蓝牙链路，传输按键、状态与语音数据。</string>
    <key>LSUIElement</key>
    <true/>
</dict>
</plist>
PLIST

codesign --force "${SIGN_ARGS[@]}" "$APP"
codesign --verify --deep --strict "$APP"
if identity_available; then
    echo "签名身份：${SIGN_IDENTITY}（辅助功能授权跨重建保持有效）"
    codesign -d --requirements - "$APP" 2>/dev/null | tail -1
fi

echo "打包完成：$APP"
echo "运行：open $APP"
