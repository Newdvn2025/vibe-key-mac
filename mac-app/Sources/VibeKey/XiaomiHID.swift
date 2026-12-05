import Foundation
import CoreGraphics
import IOKit.hid
import VibeKeyCore

/// Only observes this model. No global keyboard event tap or global remapping.
final class XiaomiHID {
    var onKey: ((XiaomiKey,Bool)->Void)?
    var onStatus: ((String)->Void)?
    var onRemoved: (()->Void)?
    private var manager: IOHIDManager?
    private var capturing=false
    private var originalMapping: [[String:UInt64]]?
    private let matching="{\"VendorID\":10007,\"ProductID\":12984}"
    private let recovery=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/VibeKey/xiaomi-keymap-restore.json")
    var permitted: Bool { CGPreflightListenEventAccess() }
    func requestPermission() { _=CGRequestListenEventAccess() }
    func start() {
        guard manager == nil else { return }
        guard permitted else { onStatus?("请允许 Vibe Key 的输入监控权限，再点重新检测");return }
        let m=IOHIDManagerCreate(kCFAllocatorDefault,IOOptionBits(kIOHIDOptionsTypeNone));manager=m
        IOHIDManagerSetDeviceMatching(m,[kIOHIDVendorIDKey:10007,kIOHIDProductIDKey:12984] as CFDictionary)
        let context=Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterInputValueCallback(m,{ context,_,_,value in
            guard let context else { return }
            let owner=Unmanaged<XiaomiHID>.fromOpaque(context).takeUnretainedValue()
            let element=IOHIDValueGetElement(value)
            guard IOHIDElementGetUsagePage(element)==7,let key=XiaomiKey.from(usage:IOHIDElementGetUsage(element)),owner.capturing else { return }
            owner.onKey?(key,IOHIDValueGetIntegerValue(value) != 0)
        },context)
        IOHIDManagerRegisterDeviceMatchingCallback(m,{ context,_,_,_ in
            guard let context else { return };let owner=Unmanaged<XiaomiHID>.fromOpaque(context).takeUnretainedValue()
            owner.installMapping()
        },context)
        IOHIDManagerRegisterDeviceRemovalCallback(m,{ context,_,_,_ in
            guard let context else { return };let owner=Unmanaged<XiaomiHID>.fromOpaque(context).takeUnretainedValue()
            owner.onStatus?("遥控器按键连接已断开");owner.onRemoved?()
        },context)
        IOHIDManagerScheduleWithRunLoop(m,CFRunLoopGetMain(),CFRunLoopMode.commonModes.rawValue)
        let result=IOHIDManagerOpen(m,IOOptionBits(kIOHIDOptionsTypeNone))
        if result != kIOReturnSuccess { onStatus?("无法监听遥控器按键，请检查输入监控权限") }
    }
    func stop() {
        capturing=false
        if let m=manager {
            IOHIDManagerUnscheduleFromRunLoop(m,CFRunLoopGetMain(),CFRunLoopMode.commonModes.rawValue)
            IOHIDManagerClose(m,IOOptionBits(kIOHIDOptionsTypeNone));manager=nil
        }
        restoreMapping()
    }
    private func run(_ arguments:[String]) throws -> String {
        let p=Process();p.executableURL=URL(fileURLWithPath:"/usr/bin/hidutil");p.arguments=["property","--matching",matching]+arguments
        let pipe=Pipe();p.standardOutput=pipe;p.standardError=FileHandle.nullDevice
        try p.run();let result=pipe.fileHandleForReading.readDataToEndOfFile();p.waitUntilExit()
        guard p.terminationStatus==0 else { throw BridgeError.message("无法设置遥控器专属按键映射") }
        return String(decoding:result,as:UTF8.self)
    }
    private func readMapping() throws -> [[String:UInt64]] {
        let text=try run(["--get","UserKeyMapping"])
        // hidutil prints dictionary keys in lexical order (Dst then Src) on some OS versions.
        let blocks=try NSRegularExpression(pattern:#"\{[^}]*\}"#).matches(in:text,range:NSRange(text.startIndex...,in:text))
        var values=[[String:UInt64]]()
        for block in blocks {
            let part=(text as NSString).substring(with:block.range)
            var entry=[String:UInt64]()
            for field in ["HIDKeyboardModifierMappingSrc","HIDKeyboardModifierMappingDst"] {
                let r=try NSRegularExpression(pattern:field+#"\s*=\s*(\d+)"#)
                guard let match=r.firstMatch(in:part,range:NSRange(part.startIndex...,in:part)),let value=UInt64((part as NSString).substring(with:match.range(at:1))) else { throw BridgeError.message("无法读取原有按键映射，已停止接管") }
                entry[field]=value
            }
            values.append(entry)
        }
        guard !blocks.isEmpty || text.contains("(null)") || text.contains("(") else { throw BridgeError.message("无法识别原有按键映射") }
        return values
    }
    private var ours:[[String:UInt64]] {
        XiaomiKey.allCases.filter { $0 != .back }.map { ["HIDKeyboardModifierMappingSrc":0x700000000+UInt64($0.usage),"HIDKeyboardModifierMappingDst":0x700000070] }
    }
    private func writeMapping(_ entries:[[String:UInt64]]) throws {
        let json=try JSONSerialization.data(withJSONObject:["UserKeyMapping":entries],options:[.sortedKeys])
        _=try run(["--set",String(decoding:json,as:UTF8.self)])
    }
    private func installMapping() {
        do {
            let current=try readMapping()
            if originalMapping == nil {
                if let data=try? Data(contentsOf:recovery),let saved=try? JSONDecoder().decode([[String:UInt64]].self,from:data) {
                    originalMapping=saved
                } else {
                    originalMapping=current
                    try FileManager.default.createDirectory(at:recovery.deletingLastPathComponent(),withIntermediateDirectories:true)
                    try JSONEncoder().encode(current).write(to:recovery,options:.atomic)
                }
            }
            let sources=Set(ours.compactMap { $0["HIDKeyboardModifierMappingSrc"] })
            let foreign=current.filter { !sources.contains($0["HIDKeyboardModifierMappingSrc"] ?? 0) }
            try writeMapping(foreign+ours)
            capturing=true
            onStatus?("按键已就绪 · 短按 / 长按分别设置")
        } catch { onStatus?(error.localizedDescription) }
    }
    private func restoreMapping() {
        guard let saved=originalMapping else { return }
        do {
            let current=try readMapping();let sources=Set(ours.compactMap { $0["HIDKeyboardModifierMappingSrc"] })
            // Preserve entries changed by another application since our installation.
            let foreign=current.filter { entry in !ours.contains(where:{$0==entry}) }
            let restored=saved.filter { entry in
                guard let source=entry["HIDKeyboardModifierMappingSrc"],sources.contains(source) else { return false }
                return !foreign.contains { $0["HIDKeyboardModifierMappingSrc"]==source }
            }
            try writeMapping(foreign+restored);originalMapping=nil;try? FileManager.default.removeItem(at:recovery)
        } catch { onStatus?("按键恢复待重试：\(error.localizedDescription)") }
    }
}
