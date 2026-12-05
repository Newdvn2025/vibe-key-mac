#!/usr/bin/env python3
"""Build Vibe Key's independent HAL driver from a pinned Apple MIT sample."""
from pathlib import Path
import hashlib, json, plistlib, re, shutil, subprocess

ROOT = Path(__file__).resolve().parent
PROJECT = ROOT.parent
OUT = PROJECT / "build/audio-driver"
SOURCE = ROOT / "vendor/NullAudio.c"
assert hashlib.sha256(SOURCE.read_bytes()).hexdigest() == "8b61fb9f96c12356c7da6696a6c1bee5da73222dfb4e831aa9487244e7bf5dfc"
# 幂等：与 package.py 同样原因，已存在时不要调用 mkdir。
if not OUT.exists(): OUT.mkdir(parents=True, exist_ok=True)
s = SOURCE.read_text()
s = s.replace('#include <stdint.h>', '#include <stdint.h>\n#include <math.h>\n#include "VibeKeyRing.h"\nstatic VKRing gVibeKeyRing;')
s = s.replace('com.apple.audio.NullAudio', 'cn.aigchong.vibekey.audio')
for old, new in {
    'NullAudioBox_UID': 'cn.aigchong.vibekey.audio.box',
    'NullAudioDevice_UID': 'cn.aigchong.vibekey.microphone',
    'NullAudioDevice_ModelUID': 'cn.aigchong.vibekey.audio.model',
    'Null Box': 'Vibe Key', 'Null Model': 'Vibe Key Passport',
    'DeviceName': 'Vibe Key 麦克风', 'ManufacturerName': 'Vibe Key',
    'InputStreamName': 'Passport 麦克风输入', 'OutputStreamName': 'Vibe Key 音频桥接',
    'Apple Inc.': 'Vibe Key',
    'Data Source Item %d': 'Passport 麦克风 %d',
}.items():
    s = s.replace('"' + old + '"', '"' + new + '"')
s = re.sub(r'(gDevice_SampleRate\s*=\s*)44100.0;', r'\g<1>48000.0;', s)
s = re.sub(r'(kDataSource_NumberItems\s*=\s*)4;', r'\g<1>1;', s)
for direction in ('Input', 'Output'):
    s = re.sub(r'static Float32(\s+gVolume_' + direction + r'_Master_Value\s*=\s*)0.0;',
               r'static _Atomic(Float32)\g<1>0.9701425001453319f;', s)
    s = re.sub(r'static bool(\s+gMute_' + direction + r'_Master_Value)', r'static _Atomic(bool)\g<1>', s)
s = s.replace('gDevice_IOIsRunning = 1;', 'vk_ring_reset(&gVibeKeyRing);\n\t\tgDevice_IOIsRunning = 1;')
# Do not let the bridge steal the computer's default speaker/system-sound output.
start = s.index('static OSStatus\tNullAudio_GetDevicePropertyData(' , s.index('static OSStatus\tNullAudio_GetDevicePropertyData(') + 1) if s.count('static OSStatus\tNullAudio_GetDevicePropertyData(')>1 else s.index('static OSStatus\tNullAudio_GetDevicePropertyData(')
for selector, expression in [
    ('kAudioDevicePropertyDeviceCanBeDefaultDevice', '(inAddress->mScope == kAudioObjectPropertyScopeInput) ? 1 : 0'),
    ('kAudioDevicePropertyDeviceCanBeDefaultSystemDevice', '0'),
    ('kAudioDevicePropertyLatency', '(inAddress->mScope == kAudioObjectPropertyScopeInput) ? VK_INPUT_DELAY : 0'),
]:
    pos = s.index('case ' + selector + ':', start)
    end = s.index('break;', pos)
    block = s[pos:end]
    block, n = re.subn(r'\*\(\(UInt32\*\)outData\) = \d+;', '*((UInt32*)outData) = ' + expression + ';', block)
    assert n == 1, selector
    s = s[:pos] + block + s[end:]
old = '''\tif(inOperationID == kAudioServerPlugInIOOperationReadInput)
\t{
\t\t//\twe are always dealing with a 2 channel 32 bit float buffer
\t\tmemset(ioMainBuffer, 0, inIOBufferFrameSize * 8);
\t}'''
new = '''\tif(ioMainBuffer == NULL || inIOCycleInfo == NULL) return kAudioHardwareIllegalOperationError;
    if(inOperationID == kAudioServerPlugInIOOperationWriteMix) {
        double time=inIOCycleInfo->mOutputTime.mSampleTime;
        if(!isfinite(time)||time<0||time>(double)INT64_MAX)return noErr;
        Float32 scalar=atomic_load(&gVolume_Output_Master_Value);
        Float32 gain=atomic_load(&gMute_Output_Master_Value)?0:powf(10.0f,(-96.0f+scalar*scalar*102.0f)/20.0f);
        vk_ring_write(&gVibeKeyRing,(uint64_t)inIOCycleInfo->mOutputTime.mSampleTime,ioMainBuffer,inIOBufferFrameSize,gain);
    } else if(inOperationID == kAudioServerPlugInIOOperationReadInput) {
        double time=inIOCycleInfo->mInputTime.mSampleTime;
        if(!isfinite(time)||time<0||time>(double)INT64_MAX){memset(ioMainBuffer,0,inIOBufferFrameSize*8);return noErr;}
        Float32 scalar=atomic_load(&gVolume_Input_Master_Value);
        Float32 gain=atomic_load(&gMute_Input_Master_Value)?0:powf(10.0f,(-96.0f+scalar*scalar*102.0f)/20.0f);
        vk_ring_read(&gVibeKeyRing,(uint64_t)inIOCycleInfo->mInputTime.mSampleTime,ioMainBuffer,inIOBufferFrameSize,gain);
    }'''
assert s.count(old) == 1
s = s.replace(old, new)
generated = OUT / 'VibeKeyAudio.c'
generated.write_text(s)
bundle = OUT / 'VibeKeyAudio.driver'
if bundle.exists(): shutil.rmtree(bundle)
contents = bundle / 'Contents'
(contents / 'MacOS').mkdir(parents=True)
(contents / 'Resources').mkdir()
factory = '4C674851-C823-4831-81C3-7D93FE3389A0'
info = {
    'CFBundleExecutable': 'VibeKeyAudio', 'CFBundleIdentifier': 'cn.aigchong.vibekey.audio',
    'CFBundleName': 'Vibe Key 麦克风', 'CFBundlePackageType': 'BNDL',
    'CFBundleShortVersionString': '0.5.0', 'CFBundleVersion': '50',
    'CFPlugInFactories': {factory: 'NullAudio_Create'},
    'CFPlugInTypes': {'443ABAB8-E7B3-491A-B985-BEB9187030DB': [factory]},
}
with (contents / 'Info.plist').open('wb') as f: plistlib.dump(info, f)
shutil.copy2(ROOT/'vendor/LICENSE.txt', contents/'Resources/Apple-Sample-LICENSE.txt')
shutil.copy2(PROJECT/'assets/icons/AppIcon.icns', contents/'Resources/DeviceIcon.icns')
subprocess.run(['xcrun','clang','-std=c11','-fblocks','-O2','-bundle','-arch','arm64','-arch','x86_64',
                '-mmacosx-version-min=13.0','-I'+str(ROOT),str(generated),'-framework','CoreAudio',
                '-framework','CoreFoundation','-o',str(contents/'MacOS/VibeKeyAudio')],check=True)
subprocess.run(['codesign','--force','--sign','Vibe Key Local','--timestamp=none',str(bundle)],check=True)
subprocess.run(['codesign','--verify','--deep','--strict',str(bundle)],check=True)
print(bundle)
