import importlib.machinery
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / 'scripts/vibekey-hook'
class HookTests(unittest.TestCase):
    def test_official_event_fields_and_content_exclusion(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)/'events.jsonl'
            event = dict(hook_event_name='UserPromptSubmit', session_id='secret-session', turn_id='turn-1', prompt='SECRET-PROMPT', transcript_path='/private/history', tool_input={'text':'SECRET-TOOL'})
            p = subprocess.run([str(SCRIPT)], input=json.dumps(event), text=True, capture_output=True, env=dict(os.environ,VIBEKEY_EVENTS=str(path)))
            self.assertEqual(p.returncode,0); self.assertEqual(p.stdout,'')
            raw = path.read_text(); record=json.loads(raw)
            self.assertEqual(record['event'],'UserPromptSubmit')
            self.assertEqual(set(record),{'event','session','turn','timestamp'})
            for text in ['secret-session','SECRET-PROMPT','SECRET-TOOL','/private/history']: self.assertNotIn(text,raw)
    def test_invalid_and_subagent_fail_open(self):
        with tempfile.TemporaryDirectory() as directory:
            path=Path(directory)/'events.jsonl'
            for raw in ['not-json',json.dumps({'hook_event_name':'Unknown','session_id':'a'}),json.dumps({'hook_event_name':'Stop','session_id':'a','agent_id':'b'})]:
                p=subprocess.run([str(SCRIPT)],input=raw,text=True,capture_output=True,env=dict(os.environ,VIBEKEY_EVENTS=str(path)))
                self.assertEqual(p.returncode,0);self.assertEqual(p.stdout,'')
            self.assertFalse(path.exists())
if __name__=='__main__': unittest.main()
