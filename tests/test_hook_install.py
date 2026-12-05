import importlib.util
from pathlib import Path
import unittest
path=Path(__file__).resolve().parents[1]/'scripts/install-codex-hook.py'
spec=importlib.util.spec_from_file_location('installer',path);module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module)
class InstallTests(unittest.TestCase):
    def test_preserves_existing_handlers_and_idempotence(self):
        existing={'other':'keep','hooks':{'Stop':[{'hooks':[{'type':'command','command':'echo existing'}]}]}}
        one=module.merge(existing,'python3 /test/vibekey-hook')
        two=module.merge(one,'python3 /test/vibekey-hook')
        self.assertEqual(len(two['hooks']['Stop']),2)
        self.assertEqual(two['hooks']['Stop'][0]['hooks'][0]['command'],'echo existing')
        self.assertEqual(two['other'],'keep')
        removed=module.merge(two,'',remove=True)
        self.assertEqual(len(removed['hooks']['Stop']),1)
        self.assertNotIn('UserPromptSubmit',removed['hooks'])
    def test_legacy_installer_can_remove_native_owned_hooks(self):
        existing={'hooks':{'Stop':[{'hooks':[{'type':'command','command':"'/tmp/VibeKeyHook'",'statusMessage':module.DESCRIPTION},{'type':'command','command':'echo preserve'}]}]}}
        removed=module.merge(existing,'',remove=True)
        self.assertEqual(removed['hooks']['Stop'][0]['hooks'],[{'type':'command','command':'echo preserve'}])
if __name__=='__main__': unittest.main()
