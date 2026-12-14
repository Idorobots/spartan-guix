#!/usr/bin/env python3
"""Select a persistent writable profile and install only managed CSS imports."""

import configparser
import os
from pathlib import Path
import sys

BINARY = "@FIREFOX@"
STYLES = Path("@STYLES@")
MARKER = "/* Guix mobile Firefox: managed import */\n"


def default_profile(home, config):
    """Retain an existing registered default before creating a stable profile."""
    bases = [home / ".mozilla/firefox", config / "mozilla/firefox", config / "firefox"]
    for base in bases:
        ini = configparser.ConfigParser(interpolation=None)
        ini.read(base / "profiles.ini")
        profiles = [ini[s] for s in ini.sections() if s.startswith("Profile")]
        defaults = [p for p in profiles if p.get("Default") == "1"]
        installs = [ini[s] for s in ini.sections() if s.startswith("Install")]
        if defaults:
            value = defaults[0].get("Path")
            if value:
                return base / value if defaults[0].get("IsRelative", "1") == "1" else Path(value)
        for install in installs:
            value = install.get("Default")
            if value and (base / value).is_dir():
                return base / value
        if len(profiles) == 1 and profiles[0].get("Path"):
            profile = profiles[0]
            value = profile["Path"]
            return base / value if profile.get("IsRelative", "1") == "1" else Path(value)
    return bases[0] / "pinephone"


def install_styles(profile):
    chrome = profile / "chrome"
    chrome.mkdir(exist_ok=True, mode=0o700)
    for name in ("userChrome", "userContent"):
        target = chrome / (name + ".css")
        contents = target.read_text() if target.exists() else ""
        if contents.startswith(MARKER):
            contents = "\n".join(contents.split("\n")[2:])
        updated = MARKER + f'@import url("{(STYLES / (name + ".css")).as_uri()}");\n' + contents
        if not target.exists() or updated != target.read_text():
            # Replace our CSS file, never turn profile state into store symlinks.
            temporary = target.with_suffix(".css.new")
            temporary.write_text(updated)
            temporary.chmod(0o600)
            temporary.replace(target)


def main():
    args = sys.argv[1:]
    if not any(a in ("-profile", "--profile", "-P", "-p", "--ProfileManager", "-ProfileManager")
               or a.startswith("--profile=") for a in args):
        home = Path.home()
        config = Path(os.environ.get("XDG_CONFIG_HOME", home / ".config"))
        profile = default_profile(home, config).resolve()
        if str(profile).startswith("/gnu/store/"):
            raise RuntimeError(f"Firefox profile points into the immutable store: {profile}")
        profile.mkdir(parents=True, exist_ok=True, mode=0o700)
        if not os.access(profile, os.W_OK):
            raise RuntimeError(f"Firefox profile is not writable by this user: {profile}")
        install_styles(profile)
        args = ["--profile", str(profile), *args]
    os.environ["MOZ_APP_REMOTINGNAME"] = "firefox"
    os.environ["XDG_DATA_DIRS"] = "@GTK_SHARE@:" + os.environ.get("XDG_DATA_DIRS", "/usr/local/share:/usr/share")
    os.execv(BINARY, [BINARY, *args])


if __name__ == "__main__":
    main()
