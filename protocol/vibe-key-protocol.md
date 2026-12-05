# Vibe Key 线协议 v1

当前为配套开发原型，Mac 应用和设备固件需一并更新。链路有两条：USB-Serial-JTAG（烧录与日常）和 BLE（固件 0.3.0 起）。两条链路搬运完全相同的帧，上层不区分；只有语音编码随链路切换（USB 为 PCM，BLE 为 ADPCM）。

## 帧格式

所有多字节整数均为 Little Endian：

```
56 4B version:u8 type:u8 length:u16 session:u32 sequence:u32 payload crc32:u32
```

固定开销 18 字节，version=1，payload 上限 1024 字节。CRC32 使用 reflected 多项式 0xEDB88320，初始/最终取反，覆盖 CRC 之前的全部帧字节。噪声逐字节重同步；音频流中损坏帧必须终止会话，不把缺失的录音记作完整。

USB 原生 CDC 串口的 115200 设置不代表物理 UART 吞吐限制。音频为 16 kHz、16bit、单声道 PCM，20ms/640字节一包；BLE 版本需另行验证编码与带宽。

## 设备 → Mac

| type | 名称 | payload 与标识 |
| --- | --- | --- |
| 0x01 | HELLO | 设备0.6.0为13字节（原12字节后加capabilities=1）；此前12字节：`[1, battery(0..100/255未知), audioReady(0/1)] + ASCII "VibeKey/2"`；session 为非零启动标识。握手前每2秒、握手后每1秒发送 |
| 0x02 | BUTTON | `[key(1上/2录音/3下), down(0/1)]`。录音键必须携带非零语音 session；上/下普通按键 session=0 |
| 0x03 | AUDIO | 640字节 PCM16；同一语音 session 的 sequence 从0连续递增 |
| 0x04 | VOICE_END | 空payload；sequence 为已发音频帧数。正常收尾，不表示豆包已经完成识别 |
| 0x05 | VOICE_ABORT | 指定 session 已中断；旧版空 payload，新版可带原因 u8：1 按键队列溢出、2 蓝牙下行队列溢出、3 心跳/校验异常、4 电脑拒绝、5 蓝牙断开、6 麦克风读取失败、7 READY 超时、8 音频发送失败。未知原因按一般中断处理。 |
| 0x06 | AUDIO_ADPCM | 160字节 IMA ADPCM（4-bit、16kHz），代表320样本/20ms；BLE 链路专用，session/sequence 规则与 AUDIO 相同。一段录音只允许一种编码 |
| 0x08 | KEY_GESTURE | 设备0.6.0：`[key(1上/3下), gesture(0短/1长), hostHandled(0/1)]`，session=启动标识。短按已由设备本地翻页时hostHandled=0，电脑只计数不重复执行；长按hostHandled=1 |
| 0x09 | KEY_CONFIG_ACK | `[remoteShortMask]`，session=启动标识。只有与当前配置一致的确认才显示已同步 |
| 0x07 | DIAG | 15字节：`[link(0=USB/1=BLE), mtu:u16, txFrames:u32, rxFrames:u32, droppedFrames:u32]`；与 HELLO 同频（握手前2秒、握手后1秒）。dropped 为发送失败计数，蓝牙上即“装不进一个 notification”或链路已断 |

## Mac → 设备

| type | 名称 | payload 与标识 |
| --- | --- | --- |
| 0x14 | KEY_CONFIG | 设备0.6.0：`[remoteShortMask]`，仅低两位（bit0上短按/bit1下短按），session必须为当前启动标识；收到后回0x09。失联超时复位为0 |
| 0x15 | PAGE | 设备0.6.0：`[direction(0上一页/1下一页)]`，session为启动标识，已握手且未录音时入工作队列执行 |
| 0x10 | STATE | `[AgentState, voiceConfigured, agentKind(0=Codex/1=WorkBuddy)]`；每秒一次，设备接受长度≥2的旧格式。状态0未知/1空闲/2工作/3等待用户/4本轮结束/5错误/6中断。voiceConfigured 只表明回环设备配置与辅助功能权限具备，不代表豆包真实识别成功 |
| 0x11 | HELLO_ACK | payload `[1]`，session 必须等于 HELLO 的启动标识 |
| 0x12 | STATS | UTF8 JSON：`presses, voices, seconds, interrupted, turns`。voices 包含正常与异常会话，interrupted 单列 |
| 0x13 | VOICE_READY | 空payload，session 对应正在申请的语音会话。Mac 完成回环准备、语音触发键按下之后才发送 |
| 0x1F | ERROR | session 对应被拒绝或中断的语音；设备显示固定 ASCII 提示 `See Mac app`，完整原因在 Mac 窗口显示 |

## 按键与语音生命周期

- 录音键 PRESS 即开始采集并请求电脑准备。设备最多缓存16个20ms音频块；等待 READY 超过300ms则显式中断。编码与缓冲不落盘。
- 收到匹配 READY 后，严格先发送旧缓冲，再发送新采集的块；READY 在 I2S 读中途抵达也不能改变这一顺序。
- 松开后额外读取一个 I2S 尾块，按顺序发送所有尾部音频，然后发 BUTTON(up)、VOICE_END。正常松键不 flush。
- Mac 按 session/sequence 校验；收到 END 后等待播放器的 dataPlayedBack 回调，并额外保留120ms回环尾部时间，然后松开模拟语音键。这个时间是待真机调优的开发参数。
- 前一段排空期间的新会话被明确拒绝，不打断前段尾音。过期 session 的 END/ABORT 不影响当前会话。
- 设备心跳或电脑下行失联4秒，录音数据中断2秒，或音频排空超过3秒均按异常结束，释放触发键，显示原因；不误报完整成功。
- 默认上下短按在设备五页中导航；0.6.0允许短按、长按独立设置。只有替换本地翻页的短按才开启对应remoteShortMask位。长按仍由电脑执行，默认上键长按发送（回车）、下键长按无动作，已有配置保留。断连后短按恢复本地翻页。录音键没有额外手势。
- 0.6.0的13字节HELLO用于能力协商。旧Mac拒绝此扩展身份；新Mac兼容12字节旧固件，但明确提示短按自定义需要升级。未收到当前启动ID的匹配配置确认时不执行远程短按，避免一次按键又翻页又发送。
- “停止Codex”发送Esc中断指令；“发送/停止”只在已知工作中停止，已知空闲/结束时发送回车，等待确认或未知时拒绝自动动作。只向前台Codex/ChatGPT桌面窗口发送这两种动作，不根据按键假造已停止状态。
- 按键布局版本用 HELLO 中的 `VibeKey/2` 标识，封包版本仍为1。Mac0.1.5拒绝旧 `VibeKey/1` 固件，避免把旧版短按翻页误解释为发送。设备0.2.0需搭配Mac0.1.5。

## 蓝牙链路

BLE 只当管道用：GATT 服务 `0000564B-8E7A-4F31-B3A9-5F7C2D1E6B40`，TX `…564C`（Notify，设备→Mac）、RX `…564D`（Write/Write-No-Rsp），广播名 `VibeKey-<MAC后两位>`，首选 ATT MTU 512。一帧必须装进一个 notification，因此语音在 BLE 上走 0x06 ADPCM（160+18=178 字节）；Mac 侧按 `maximumWriteValueLength(for: .withoutResponse)` 分片写出，设备侧流式解码拼回。

## 验证边界

C 与 Swift 分别有封包、分片、校验与重同步测试，ADPCM 编解码两侧逐位对齐，Mac 另有会话状态机与链路诊断解析测试。物理按键、USB 吞吐、首字延迟、尾字完整、豆包上屏与 Codex 真事件仍需实机验收；蓝牙还需真机确认广播名、连接稳定性与 64 kbps 实测吞吐。
