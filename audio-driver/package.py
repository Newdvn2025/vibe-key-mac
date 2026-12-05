#!/usr/bin/env python3
from pathlib import Path
import shutil, subprocess
ROOT=Path(__file__).resolve().parent.parent
stage=ROOT/'build/audio-driver/package-root'
if stage.exists():shutil.rmtree(stage)
target=stage/'Library/Audio/Plug-Ins/HAL/VibeKeyAudio.driver'
target.parent.mkdir(parents=True)
shutil.copytree(ROOT/'build/audio-driver/VibeKeyAudio.driver',target)
# 幂等：目录已存在时不要调用 mkdir。本机安全代理会把对已存在目录的
# mkdir(exist_ok=True) 也当成 EEXIST 抛出，导致重复运行 make-app.sh 失败。
scripts=ROOT/'build/audio-driver/package-scripts'
if not scripts.exists(): scripts.mkdir(parents=True)
post=scripts/'postinstall'
post.write_text('''#!/bin/sh
# Reload only the audio daemon so the new HAL device can be enumerated.
# launchd restarts it. No default audio device or other driver is changed.
/usr/bin/killall -TERM coreaudiod 2>/dev/null || true
exit 0
''')
post.chmod(0o755)
component=ROOT/'build/audio-driver/component.plist'
import plistlib
with component.open('wb') as f:
    plistlib.dump([{'BundleHasStrictIdentifier':True,'BundleIsRelocatable':False,
                   'BundleIsVersionChecked':True,'RootRelativeBundlePath':'Library/Audio/Plug-Ins/HAL/VibeKeyAudio.driver'}],f)
out=ROOT/'outputs/Vibe-Key-Microphone-0.5.0.pkg'
subprocess.run(['pkgbuild','--root',str(stage),'--component-plist',str(component),'--scripts',str(scripts),
                '--identifier','cn.aigchong.vibekey.audio.pkg','--version','0.5.0','--ownership','recommended',
                '--install-location','/',str(out)],check=True)
print(out)
