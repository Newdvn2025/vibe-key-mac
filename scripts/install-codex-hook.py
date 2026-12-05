#!/usr/bin/env python3
"""Prepare, explicitly install, or remove Vibe Key hooks without replacing other hooks."""
import argparse
import datetime
import json
from pathlib import Path
import shlex
import shutil

EVENTS = ['SessionStart', 'UserPromptSubmit', 'PreToolUse', 'PostToolUse', 'PermissionRequest', 'Stop', 'Interrupt', 'SessionEnd']
DESCRIPTION = 'Vibe Key lifecycle metadata'

def merge(existing, command, remove=False):
    hooks = existing.setdefault('hooks', {})
    if not isinstance(hooks, dict): raise ValueError('Existing hooks must be an object')
    for event in EVENTS:
        groups = hooks.get(event, [])
        if not isinstance(groups, list): raise ValueError('Existing event hooks must be an array')
        kept=[]
        for group in groups:
            if not isinstance(group, dict) or not isinstance(group.get('hooks', []), list):
                raise ValueError('Unrecognized hook group; no changes made')
            handlers=[h for h in group.get('hooks', []) if not (isinstance(h, dict) and h.get('statusMessage') == DESCRIPTION and any(name in str(h.get('command','')) for name in ['vibekey-hook', 'VibeKeyHook']))]
            if handlers or not group.get('hooks'):
                kept.append(dict(group, hooks=handlers))
        if not remove:
            kept.append({'hooks':[{'type':'command','command':command,'timeout':2,'statusMessage':DESCRIPTION}]})
        if kept: hooks[event]=kept
        else: hooks.pop(event,None)
    return existing

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    modes=parser.add_mutually_exclusive_group(); modes.add_argument('--install',action='store_true'); modes.add_argument('--remove',action='store_true')
    args=parser.parse_args()
    source=Path(__file__).resolve().parent/'vibekey-hook'
    destination=Path.home()/'Library/Application Support/VibeKey/integration/vibekey-hook'
    command='/usr/bin/python3 '+shlex.quote(str(destination))
    config=Path.home()/'.codex/hooks.json'
    if not args.install and not args.remove:
        print(json.dumps(merge({},command),ensure_ascii=False,indent=2));return
    existing=json.loads(config.read_text()) if config.exists() else {}
    if not isinstance(existing,dict): raise ValueError('Existing configuration must be an object')
    updated=merge(existing,command,remove=args.remove)
    if args.install:
        destination.parent.mkdir(parents=True,exist_ok=True)
        shutil.copy2(source,destination)
        destination.chmod(0o700)
    config.parent.mkdir(parents=True,exist_ok=True)
    if config.exists():
        backup=config.with_name('hooks.json.vibekey-backup-'+datetime.datetime.now().strftime('%Y%m%d-%H%M%S-%f'))
        shutil.copy2(config,backup)
        print('Backup:',backup)
    temporary=config.with_name('hooks.json.vibekey-new')
    temporary.write_text(json.dumps(updated,ensure_ascii=False,indent=2)+'\n'); temporary.replace(config)
    print('Removed Vibe Key hooks.' if args.remove else 'Configured Vibe Key hooks. Review and trust them in Codex before use.')

if __name__=='__main__': main()
