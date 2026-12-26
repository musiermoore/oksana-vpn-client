'''Windows-only detached coordinator handshake fixture.

No registry, installed application, real VPN helper, or real installer is
modified or launched. Only the fixture copy of the script replaces registration
lookup, process names, message boxes and all executable launch commands.
'''
import base64
import hashlib
import os
from pathlib import Path
import re
import subprocess
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[2]


@unittest.skipUnless(os.name == "nt", "Windows PowerShell fixture")
class WindowsUpdateCoordinatorTests(unittest.TestCase):
    def test_ready_waits_for_normal_exit_and_honors_cancel(self):
        for blocked in (True, False):
            with self.subTest(blocked=blocked), tempfile.TemporaryDirectory(
                prefix="oksana-coordinator-fixture-"
            ) as directory:
                self.exercise(Path(directory), blocked)

    def test_launcher_survives_parent_exit_and_can_launch_next_process(self):
        # Exercise the exact application launcher, with a harmless coordinator
        # and simulated installer. The installer marker is written only by a
        # second real Windows PowerShell process after the fixture parent exits.
        source = (ROOT / "app/lib/services/windows_update_handoff.dart").read_text(encoding="utf-8")
        launcher = source.split('const _coordinatorLauncher = r' + '"' * 3, 1)[1].split('"' * 3 + ';', 1)[0]
        ps = Path(os.environ["SystemRoot"]) / "System32/WindowsPowerShell/v1.0/powershell.exe"
        def encoded(code):
            return base64.b64encode(code.encode("utf-16-le")).decode("ascii")
        with tempfile.TemporaryDirectory(prefix="oksana-launcher-fixture-") as folder:
            directory = Path(folder)
            ready, leave, done = (directory / name for name in ("ready", "leave", "done"))
            env = {key.upper(): value for key, value in os.environ.items()}
            env.update({
                "PSMODULEPATH": str(ps.parent / "Modules"),
                "OKSANA_UPGRADE_POWERSHELL": str(ps),
                "OKSANA_UPGRADE_STDOUT": str(directory / "stdout.log"),
                "OKSANA_UPGRADE_STDERR": str(directory / "stderr.log"),
                "OKSANA_FIXTURE_READY": str(ready),
                "OKSANA_FIXTURE_LEAVE": str(leave),
                "OKSANA_FIXTURE_DONE": str(done),
                "OKSANA_FIXTURE_CHILD_CODE": encoded("Set-Content -LiteralPath $env:OKSANA_FIXTURE_DONE -Value 'installed-and-restarted' -Encoding ASCII"),
            })
            child = subprocess.Popen(
                [str(ps), "-NoProfile", "-NonInteractive", "-Command",
                 "for ($i=0; $i -lt 200; $i++) { if (Test-Path -LiteralPath $env:OKSANA_FIXTURE_LEAVE) { exit 0 }; Start-Sleep -Milliseconds 100 }; exit 3"],
                env=env, creationflags=subprocess.CREATE_NO_WINDOW,
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            )
            try:
                env["OKSANA_FIXTURE_PARENT_PID"] = str(child.pid)
                env["OKSANA_UPGRADE_CODE"] = encoded("""
$ErrorActionPreference='Stop'
$parent = Get-Process -Id ([int]$env:OKSANA_FIXTURE_PARENT_PID)
$null = $parent.Handle
Set-Content -LiteralPath $env:OKSANA_FIXTURE_READY -Value 'ready' -Encoding ASCII
if (-not $parent.WaitForExit(20000) -or $parent.ExitCode -ne 0) { exit 3 }
$next = Start-Process -FilePath $env:OKSANA_UPGRADE_POWERSHELL -ArgumentList @('-NoProfile','-NonInteractive','-EncodedCommand',$env:OKSANA_FIXTURE_CHILD_CODE) -WindowStyle Hidden -Wait -PassThru
exit $next.ExitCode
""")
                # Wait for the actual launcher exit, not inherited pipe EOF.
                launch = subprocess.Popen([str(ps), "-NoProfile", "-NonInteractive", "-EncodedCommand", encoded(launcher)], env=env, creationflags=subprocess.CREATE_NO_WINDOW, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                self.assertEqual(launch.wait(timeout=15), 0)
                deadline = time.monotonic() + 10
                while not ready.exists() and time.monotonic() < deadline:
                    time.sleep(0.05)
                self.assertTrue(ready.exists())
                self.assertFalse(done.exists(), "simulated installer ran before app closed")
                leave.write_text("exit", encoding="ascii")
                self.assertEqual(child.wait(timeout=10), 0)
                deadline = time.monotonic() + 10
                while not done.exists() and time.monotonic() < deadline:
                    time.sleep(0.05)
                self.assertTrue(done.exists(), "coordinator stopped after parent exited")
                self.assertEqual(done.read_text(encoding="ascii").strip(), "installed-and-restarted")
                # Allow independent redirected streams to close before cleanup.
                time.sleep(1)
            finally:
                leave.write_text("exit", encoding="ascii")
                if child.poll() is None:
                    child.wait(timeout=10)

    def exercise(self, directory, blocked):
        root = Path(os.environ["SystemRoot"])
        ps = root / "System32/WindowsPowerShell/v1.0/powershell.exe"
        source = (ROOT / "app/lib/services/windows_update_handoff.dart").read_text(
            encoding="utf-8"
        )
        script = source.split("const _coordinator = r" + "'" * 3, 1)[1].split(
            "'" * 3 + ";", 1
        )[0]
        script = re.sub(
            r"function Confirm-Registration \{.*?\n\}",
            "function Confirm-Registration { if ($env:OKSANA_FIXTURE_BLOCK) "
            "{ throw 'Fixture registration mismatch' } }",
            script,
            count=1,
            flags=re.S,
        )
        script = re.sub(
            r"function Show-UpdateMessage\(\[string\] \$message\) \{.*?\n\}",
            "function Show-UpdateMessage([string] $message) { Write-Output $message }",
            script,
            count=1,
            flags=re.S,
        )
        script = script.replace("'oksana_vpn_privileged_helper'", "'oksana_fixture_unused'").replace(
            "'xray'", "'oksana_fixture_unused'"
        ).replace("'oksana_vpn_desktop'", "'oksana_fixture_unused'")
        # A fixture must never launch any executable from this script, even
        # on unexpected failure/recovery.
        script = re.sub(
            r"(?m)^[ \t]*(?:\$process = )?Start-Process .*",
            "  throw 'Fixture forbids executable launch'",
            script,
        )
        assert "Start-Process " not in script
        exit_marker = directory / "child-exit"
        cancel = directory / "cancel"
        status = directory / "status"
        installer = directory / "not-an-installer.txt"
        installer.write_text("fixture, never executed", encoding="ascii")
        env = os.environ.copy()
        env.update({
            "PSModulePath": str(ps.parent / "Modules"),
            "OKSANA_FIXTURE_EXIT": str(exit_marker),
            "OKSANA_UPGRADE_APP": str(ps),
            "OKSANA_UPGRADE_INSTALLER": str(installer),
            "OKSANA_UPGRADE_HASH": hashlib.sha256(installer.read_bytes()).hexdigest(),
            "OKSANA_UPGRADE_CANCEL": str(cancel),
            "OKSANA_UPGRADE_STATUS": str(status),
        })
        env.pop("OKSANA_FIXTURE_BLOCK", None)
        if blocked:
            env["OKSANA_FIXTURE_BLOCK"] = "1"
        child = subprocess.Popen(
            [str(ps), "-NoProfile", "-NonInteractive", "-Command",
             "for ($i=0; $i -lt 200; $i++) { if (Test-Path -LiteralPath "
             "$env:OKSANA_FIXTURE_EXIT) { exit 0 }; Start-Sleep -Milliseconds 100 }; exit 3"],
            env=env, creationflags=subprocess.CREATE_NO_WINDOW,
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        proc = None
        try:
            env["OKSANA_UPGRADE_PID"] = str(child.pid)
            encoded = base64.b64encode(script.encode("utf-16-le")).decode("ascii")
            proc = subprocess.Popen(
                [str(ps), "-NoProfile", "-NonInteractive", "-EncodedCommand", encoded],
                env=env, creationflags=subprocess.CREATE_NO_WINDOW,
                stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            )
            deadline = time.monotonic() + 10
            while not status.exists() and time.monotonic() < deadline and proc.poll() is None:
                time.sleep(0.05)
            expected = "failed" if blocked else "ready"
            self.assertTrue(status.exists(), "coordinator did not communicate readiness")
            self.assertEqual(status.read_text(encoding="ascii").strip(), expected)
            self.assertIsNone(child.poll(), "fixture app exited before readiness")
            # Deliberately cancel before letting the fixture process exit.
            cancel.write_text("cancel", encoding="ascii")
            exit_marker.write_text("exit", encoding="ascii")
            self.assertEqual(child.wait(timeout=10), 0)
            stdout, stderr = proc.communicate(timeout=10)
            self.assertEqual(proc.returncode, 1, (stdout, stderr))
            self.assertNotIn(b"Fixture forbids executable launch", stdout + stderr)
            self.assertNotIn(b"Update not installed", stdout + stderr)
            self.assertTrue(installer.exists())
        finally:
            # Only fixture children may be stopped; never the actual app/helper.
            exit_marker.write_text("exit", encoding="ascii")
            for process in (proc, child):
                if process is not None and process.poll() is None:
                    try:
                        process.wait(timeout=3)
                    except subprocess.TimeoutExpired:
                        process.kill()
                        process.wait()


if __name__ == "__main__":
    unittest.main()
