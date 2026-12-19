"""Host-side CLI tests. No Android device or actual privilege is used."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import threading
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer

GATES = Path(__file__).resolve().parents[2] / 'app/src/main/assets/gates'
BASH = os.environ.get('TEST_BASH') or shutil.which('bash')


def gate(*args, port=1, stdin=None):
    # Simulate only the identity predicate. Commands run as the host test user.
    env = dict(os.environ, _DSH_REEXEC='1', DSH_BRIDGE_PORT=str(port),
               DSH_BRIDGE_HOST='127.0.0.1', DSH_BRIDGE_TOKEN='', DSH_HTTP_TIMEOUT='3')
    result = subprocess.run([BASH, '-c', 'id(){ echo 0; }; source "$0" "$@"', *args],
                            cwd=GATES, env=env, input=stdin, capture_output=True, timeout=10)
    return result.returncode, json.loads(result.stdout)


class Feedback(unittest.TestCase):
    def test_root_failure(self):
        rc, body = gate('./root', 'exec', 'printf sample; exit 7', 'confirm=1')
        self.assertEqual((body['exit_code'], body['output'], body['ok']), (7, 'sample', False))
        self.assertEqual(rc, 7)

    def test_root_preview_success(self):
        rc, body = gate('./root', 'exec', 'exit 7')
        self.assertEqual((rc, body['dry_run'], body['ok']), (0, True, False))
        rc, body = gate('./root', 'exec', 'printf ok', 'confirm=1')
        self.assertEqual((rc, body['output'], body['ok']), (0, 'ok', True))

    def test_bridge_wiring(self):
        bridge = (GATES.parents[1] / 'java/app/dsh/mobile/engine/AgentBridge.kt').read_text(encoding='utf-8')
        wait = bridge.split('private fun wait(body:', 1)[1].split('private fun diffScreen(', 1)[0]
        batch = bridge.split('private fun batch(body:', 1)[1].split('private fun interference(', 1)[0]
        self.assertIn('svc.observeText(text)', wait)
        self.assertIn('since = batchT0, deadline = deadline', batch)
        self.assertIn('BatchContract.once(screenExec, budget', batch)
        self.assertNotIn('withScreenTimeout(', batch)
        self.assertIn('BatchContract.cliCode(json)', bridge)
        self.assertIn('diffScreen(parseQuery(q)["reset"] == "1")', bridge)
        self.assertIn('svc.diffScreen(reset)', bridge)
        loop = bridge.split('private fun loopRun(', 1)[1].split('\n    }', 1)[0]
        self.assertLess(loop.index('BatchContract.once('), loop.index('OnScreenTask.runOrNull('))
        self.assertIn('?: return 504', loop)
        self.assertIn('?: return 409', loop)
        wait_text = bridge.split('private fun waitText(body:', 1)[1].split('waitTextPermits.release()', 1)[0]
        self.assertIn('svc.observeText(text)', wait_text)
        self.assertNotIn('dump.contains(text', wait_text)

    def test_input_guards(self):
        svc = (GATES.parents[1] / 'java/app/dsh/mobile/DshAccessibilityService.kt').read_text(encoding='utf-8')
        self.assertIn('PhoneTask.shared().isPaused()', svc)
        entry = svc.split('fun inputText(', 1)[1].split('private fun findEditableByText', 1)[0]
        self.assertIn('guard = guard', svc)
        for action in ['ACTION_SET_TEXT, args', 'cm.setPrimaryClip', 'ACTION_PASTE)', 'ACTION_FOCUS)']:
            self.assertIn(action, entry)
            for prev, line in zip(entry.splitlines(), entry.splitlines()[1:]):
                if action in line:
                    self.assertEqual('guard()', prev.strip())

    def test_feedback_header(self):
        class Handler(BaseHTTPRequestHandler):
            def do_POST(self):
                self.server.request_body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
                self.server.route = self.path
                self.send_response(status)
                self.send_header('Content-Length', str(len(payload)))
                if code is not None:
                    self.send_header('X-DSH-Exit-Code', str(code))
                self.end_headers()
                self.wfile.write(payload)

            def log_message(self, *args):
                pass

        for args, status, code, expected in [
            (('./scr', 'wait-text', 'ok', '--gone', '--timeout', '250'), 200, 1, 1),
            (('./scr', 'wait-text', 'ok', '--timeout', '250'), 200, 0, 0),
            (('./scr', 'wait', 'ok', '250'), 200, 0, 0),
            (('./scr', 'wait', 'ok', 'gone', '250'), 200, 1, 1),
            (('./scr', 'batch', '-'), 200, 1, 1),
            (('./scr', 'batch', '-'), 200, 0, 0),
            (('./scr', 'batch', '-'), 200, None, 125),
            (('./shz', 'exec', 'exit 7'), 200, 7, 7),
            (('./shz', 'echo', 'ok'), 200, 0, 0),
            (('./shz', 'exec', 'exit 0'), 200, 124, 124),
            (('./shz', 'exec', 'exit 0'), 403, 0, 2),
            (('./shz', 'exec', 'exit 0'), 200, None, 125),
            (('./shz', 'exec', 'exit 0'), 200, '300', 125),
        ]:
            with self.subTest(args=args, status=status, code=code), HTTPServer(('127.0.0.1', 0), Handler) as server:
                payload = json.dumps({'ok': expected == 0, 'output': 'text with "exit_code":0'}).encode()
                server.timeout = 6
                t = threading.Thread(target=server.handle_request, daemon=True)
                t.start()
                request = b'{"steps":[{"type":"wait","text":"ok"}]}'
                rc, body = gate(*args, port=server.server_port, stdin=request)
                t.join(7)
                if args[0] == './shz':
                    self.assertEqual(server.route, '/dev/shz')
                    self.assertEqual(server.request_body['op'], 'exec')
                elif args[1] == 'batch':
                    self.assertEqual(server.route, '/batch')
                    self.assertEqual(server.request_body, json.loads(request))
                else:
                    self.assertEqual(server.route, '/' + args[1])
                    self.assertEqual(server.request_body, {'text': 'ok', 'gone': 'gone' in args or '--gone' in args, 'timeoutMs': 250})
                self.assertEqual(body, json.loads(payload))
                self.assertEqual(rc, expected)


if __name__ == '__main__':
    unittest.main(verbosity=2)
