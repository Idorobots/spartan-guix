"""Exercise the installed browser, profile persistence and narrow-screen CSS."""
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import time


class Marionette:
    def __init__(self, process, port):
        for _ in range(200):
            if process.poll() is not None:
                raise RuntimeError(f"Firefox exited with {process.returncode}")
            try:
                self.sock = socket.create_connection(("127.0.0.1", port), timeout=1)
                self.sock.settimeout(120)
                break
            except OSError:
                time.sleep(0.1)
        else:
            raise RuntimeError("Firefox did not open Marionette")
        self.stream = self.sock.makefile("rb")
        self.receive()
        self.sequence = 0
        self.call("WebDriver:NewSession", {"capabilities": {}})

    def receive(self):
        digits = b""
        while (byte := self.stream.read(1)) != b":":
            if not byte:
                raise RuntimeError("Marionette closed its connection")
            digits += byte
        return json.loads(self.stream.read(int(digits)))

    def call(self, method, params=None):
        self.sequence += 1
        payload = json.dumps([0, self.sequence, method, params or {}]).encode()
        self.sock.sendall(str(len(payload)).encode() + b":" + payload)
        _, sequence, error, result = self.receive()
        assert sequence == self.sequence
        if error:
            raise RuntimeError(error)
        return result

    def chrome(self, script):
        self.call("Marionette:SetContext", {"value": "chrome"})
        return self.call("WebDriver:ExecuteScript", {"script": script, "args": []})["value"]


with tempfile.TemporaryDirectory(prefix="firefox-mobile-") as temporary:
    home = Path(temporary)
    root = home / ".mozilla/firefox"
    profile = root / "existing.default"
    profile.mkdir(parents=True)
    (root / "profiles.ini").write_text(
        "[Profile0]\nName=default\nIsRelative=1\nPath=existing.default\nDefault=1\n")
    (profile / "chrome").mkdir()
    (profile / "chrome/userChrome.css").write_text("/* existing user CSS */\n")
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    (profile / "user.js").write_text(
        f'user_pref("marionette.port", {port});\n'
        'user_pref("marionette.log.level", "Trace");\n'
        'user_pref("browser.startup.homepage_override.mstone", "ignore");\n')
    env = {**os.environ, "HOME": temporary, "XDG_CONFIG_HOME": str(home / ".config"),
           "MOZ_REMOTE_ALLOW_SYSTEM_ACCESS": "1"}
    for iteration in range(2):
        with (home / f"firefox-{iteration}.log").open("w") as log:
            process = subprocess.Popen(
                [sys.argv[1], "--headless", "--marionette", "--remote-allow-system-access",
                 "--width", "360", "--height", "720", "about:blank"],
                env=env, stdout=log, stderr=subprocess.STDOUT)
            try:
                client = Marionette(process, port)
                actual = client.chrome('return Services.dirsvc.get("ProfD", Ci.nsIFile).path;')
                assert actual == str(profile), (actual, profile)
                assert client.chrome('return Services.appinfo.name;') == "Firefox"
                assert client.chrome('return Services.prefs.getBoolPref("browser.aboutwelcome.enabled");') is False
                if iteration == 0:
                    client.chrome('Services.prefs.setIntPref("homelab.persistence.probe", 42); '
                                  'Services.prefs.savePrefFile(null); return true;')
                else:
                    assert client.chrome('return Services.prefs.getIntPref("homelab.persistence.probe");') == 42
                width = client.chrome('return window.outerWidth;')
                minimum = client.chrome('return getComputedStyle(document.documentElement).minWidth;')
                assert minimum == "300px", minimum
                assert width <= 360, width
                client.call("Marionette:Quit", {"flags": ["eAttemptQuit"]})
                process.wait(timeout=30)
                assert process.returncode == 0, process.returncode
            except BaseException:
                if process.poll() is None:
                    process.kill()
                process.wait()
                print((home / f"firefox-{iteration}.log").read_text())
                raise
            finally:
                if process.poll() is None:
                    process.kill()
                    process.wait()
        css = (profile / "chrome/userChrome.css").read_text()
        assert css.count("@import") == 1, css
        assert "existing user CSS" in css
        assert (profile / "prefs.js").is_file()
    print("Firefox preserves its existing profile and preferences, and fits a 360px window.")
