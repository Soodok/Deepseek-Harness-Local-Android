"""Run with python scripts/test_chat_receipts.py (Playwright + Chrome)."""
from pathlib import Path
import unittest

from playwright.sync_api import sync_playwright


CLIENT = Path(__file__).resolve().parents[1] / 'app/src/main/assets/android-plugins/chat-perf/client.js'


class ReceiptTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.driver = sync_playwright().start()
        cls.browser = cls.driver.chromium.launch(channel='chrome')

    @classmethod
    def tearDownClass(cls):
        cls.browser.close()
        cls.driver.stop()

    def setUp(self):
        self.page = self.browser.new_page(viewport={'width': 320, 'height': 640})
        self.addCleanup(self.page.close)
        self.page.set_content('<main data-slot="conversation.chat.flow"><div data-chat-turn="1"></div></main>')
        self.page.evaluate('''() => {
          window.__ModuleLoader__ = {load: m => window.activate = m.factory().apply};
          window.pushRow = ([command, result, tool]) => {
            const row = document.createElement('div');
            if (tool === 'bash') {
              row.dataset.sample = 'bash';
              row.dataset.variant = 'bash';
              row.setAttribute('role', 'button');
            } else row.dataset.tool = tool;
            row.dataset.state = 'ok';
            row.innerHTML = '<button>private-input</button>';
            const text = typeof result === 'string' ? result : JSON.stringify(result);
            const block = {kind:'tool', args:{}, call:{name:tool, argsRaw:JSON.stringify({command})}, content:[{type:'text',text}]};
            row.__reactFiber$test = {return:{memoizedProps:{block}}};
            const card = document.createElement('div');
            card.append(row);
            document.querySelector('[data-chat-turn]').append(card);
          };
        }''')
        self.page.add_script_tag(path=str(CLIENT))
        self.page.evaluate('window.dispose = activate({effect: f => f()}); undefined')

    def add(self, command, result, tool='bash'):
        self.page.evaluate('args => pushRow(args)', [command, result, tool])

    def test_batch(self):
        self.add('scr batch -', {'ok': True, 'steps': [
            {'i': 0, 'attempted': True, 'verified': False, 'detail': 'private-input'},
            {'i': 1, 'attempted': True, 'asserted': True, 'verified': True}], 'terminationReason': 'completed'})
        self.assertEqual(self.page.locator('summary').all_text_contents(), ['屏幕操作 · 已尝试 2 步，已验证 1 步'])
        self.assertFalse(self.page.locator('details').evaluate('e => e.open'))
        self.assertEqual(self.page.locator('[role=button] details').count(), 0)
        self.page.locator('summary').press('Enter')
        self.assertIn('第 1 步：未验证', self.page.locator('body').inner_text())
        self.assertNotIn('private-input', self.page.locator('body').inner_text())
        self.assertFalse(self.page.evaluate('document.body.scrollWidth > innerWidth'))
        self.page.evaluate('dispose()')
        self.assertEqual(self.page.locator('body').inner_text(), 'private-input')

    def test_stopped(self):
        self.add('scr batch /tmp/a', {'ok': False, 'firstFailedStep': 0, 'terminationReason': 'assertion_failed',
                                     'steps': [{'i': 0, 'attempted': True, 'asserted': False, 'verified': False}]})
        self.add('scr batch -', '{"ok":false,"terminationReason":"timeout"}\n[exit code: 2]')
        self.assertEqual(self.page.locator('summary').all_text_contents(),
                         ['屏幕操作 · 第 1 步失败 · 断言未通过', '屏幕操作 · 超时，结果待确认'])

    def test_stdin_batch(self):
        cmd = "scr batch - <<'JSON'\n" + '[{"type":"input","text":"private-input"}]\nJSON'
        result = {'ok': True, 'steps': [{'attempted': True, 'verified': False}], 'terminationReason': 'completed'}
        self.add(cmd, result)
        self.add(cmd + '\necho other', result)
        self.assertEqual(self.page.locator('summary').all_text_contents(), ['屏幕操作 · 已尝试 1 步，已验证 0 步'])

    def test_memory_and_shell(self):
        self.add('curl -s http://127.0.0.1:3083/memory/run -d private-input',
                 {'ok': False, 'fallback': True, 'failedAt': 1, 'reason': 'anchor-mismatch: private-input'})
        self.add('shz exec private-input', {'exit_code': 0, 'timed_out': True})
        self.add('shz exec private-input', {'exit_code': 7, 'timed_out': False})
        self.assertEqual(self.page.locator('summary').all_text_contents(),
                         ['记忆回放 · 第 2 步失败 · 需接管', 'Shizuku · 超时，结果待确认', 'Shizuku · 退出码 7'])
        self.page.locator('summary').first.click()
        self.assertIn('定位不匹配', self.page.locator('body').inner_text())
        self.assertNotIn('private-input', self.page.locator('body').inner_text())

    def test_verified_replay(self):
        for flag in [None, False, True]:
            data = dict(ok=True, fallback=False, failedAt=-1, reason='')
            if flag is not None:
                data['verified'] = flag
            self.add('curl -s http://127.0.0.1:3083/memory/run', data)
        self.assertEqual(self.page.locator('summary').all_text_contents(),
                         ['记忆回放 · 已执行，效果未验证'] * 2 + ['记忆回放 · 目标已验证'])

    def test_ignore_other_calls(self):
        for cmd in ['echo shz exec', 'shz status', 'root exec x', 'scr batch-other', 'shz exec x && echo y']:
            self.add(cmd, {'exit_code': 0, 'timed_out': False})
        self.add('shz exec x', {'exit_code': 0, 'timed_out': False}, 'read')
        self.add('scr batch -', '{"ok":true,"steps":[')
        self.add('scr batch -', {'ok': True, 'steps': [{'target': 'x'}]})
        self.assertEqual(self.page.locator('details').count(), 0)

    def test_settlement_and_reuse(self):
        self.add('shz exec private-input', {'exit_code': 0, 'timed_out': False})
        self.assertEqual(self.page.locator('summary').all_text_contents(), ['Shizuku · 退出码 0'])
        self.page.evaluate('''() => {
          const row = document.querySelector('[data-sample]');
          row.__reactFiber$test.return.memoizedProps.block = {phase:'start'};
          row.dataset.state = 'running';
        }''')
        self.assertEqual(self.page.locator('details').count(), 0)


if __name__ == '__main__':
    unittest.main()
