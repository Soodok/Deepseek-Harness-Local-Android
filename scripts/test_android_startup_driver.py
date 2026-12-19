import importlib.util
from pathlib import Path
import unittest
from unittest.mock import call, patch


spec = importlib.util.spec_from_file_location(
    "android_startup", Path(__file__).with_name("test-android-startup.py")
)
startup = importlib.util.module_from_spec(spec)
spec.loader.exec_module(startup)


def screen(page, *nodes):
    bounds = {
        "btnNext": "[520,1400][640,1480]",
        "obModelLater": "[250,1100][470,1190]",
        "obUiWeb": "[48,620][672,770]",
        "obDoneEnter": "[48,1320][672,1410]",
    }
    views = (f'<node resource-id="app.dsh.mobile:id/{name}" enabled="{enabled}" '
             f'checked="false" selected="{selected[0] if selected else "false"}" '
             f'bounds="{bounds[name]}" />' for name, enabled, *selected in nodes)
    return (f'UI dump\n<hierarchy rotation="0"><node resource-id="app.dsh.mobile:id/{page}" '
            'scrollable="true" bounds="[0,0][720,1500]">'
            + "".join(views) + "</node></hierarchy>\n")


class OnboardingDriverTest(unittest.TestCase):
    def test_selects_web_without_signing_in_and_waits_for_the_ready_button(self):
        frames = iter([
            screen("pageWelcome", ("btnNext", "true")),
            screen("pageWelcome", ("btnNext", "true")),  # Must not advance the previous page again.
            screen("pagePermissions", ("btnNext", "true")),
            screen("pageModel", ("btnNext", "true"), ("obModelLater", "true")),
            screen("pageInterface", ("obUiWeb", "true"), ("btnNext", "true")),
            screen("pageInterface", ("obUiWeb", "true"), ("btnNext", "true")),
            screen("pageInterface", ("obUiWeb", "true", "true"), ("btnNext", "true")),
            screen("obDoneOverlay", ("btnNext", "true"), ("obDoneEnter", "false")),
            screen("obDoneOverlay", ("obDoneEnter", "true")),
        ])

        def fake_adb(*args, **kwargs):
            if args[:2] == ("exec-out", "uiautomator"):
                return next(frames)
            if args[:2] == ("shell", "dumpsys"):
                return "topResumedActivity=ActivityRecord{1 app.dsh.mobile/.MainActivity t1}"
            return ""

        with patch.object(startup, "adb", side_effect=fake_adb) as adb, \
             patch.object(startup.time, "sleep"):
            startup.onboard()
        taps = [c for c in adb.call_args_list if c.args[:3] == ("shell", "input", "tap")]
        self.assertEqual(taps, [
            call("shell", "input", "tap", x, y)
            for x, y in [(580, 1440), (580, 1440), (360, 1145),
                         (360, 695), (580, 1440), (360, 1365)]
        ])

    def test_scrolls_only_in_the_requested_page_when_the_choice_is_offscreen(self):
        with patch.object(startup, "adb", side_effect=[
            screen("pageModel", ("btnNext", "true")),
            "",
            screen("pageModel", ("obModelLater", "true")),
            "",
        ]) as adb, patch.object(startup.time, "sleep"):
            startup.tap_onboarding("pageModel", "obModelLater", scroll=True)
        self.assertEqual(adb.call_args_list[1].args[:3], ("shell", "input", "swipe"))
        self.assertEqual(adb.call_args_list[3].args[:3], ("shell", "input", "tap"))

    def test_never_taps_a_button_in_a_different_page(self):
        with patch.object(startup, "adb", return_value=screen(
                "pageWelcome", ("btnNext", "true"))) as adb, \
             patch.object(startup.time, "monotonic", side_effect=[0, 0, 30]), \
             patch.object(startup.time, "sleep"):
            with self.assertRaisesRegex(AssertionError, "pagePermissions/btnNext"):
                startup.tap_onboarding("pagePermissions", "btnNext", timeout=20)
        self.assertEqual(len(adb.call_args_list), 1)
        self.assertEqual(adb.call_args.args[:2], ("exec-out", "uiautomator"))


if __name__ == "__main__":
    unittest.main()
