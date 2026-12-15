"""Exercise the selected portal and libadwaita's actual appearance consumer."""
import os
from pathlib import Path
import subprocess
import sys
import time

import gi

gi.require_version("Adw", "1")
from gi.repository import Adw, Gio, GLib

config = Path(os.environ["HOME"]) / ".config"
os.environ["XDG_CONFIG_HOME"] = str(config)
portal_config = config / "xdg-desktop-portal" / "phosh-portals.conf"
portal_config.parent.mkdir(parents=True, exist_ok=True)
portal_config.write_text("[preferred]\ndefault=gtk\norg.freedesktop.impl.portal.Settings=gtk\n")

bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
settings = Gio.Settings.new("org.gnome.desktop.interface")
settings.set_string("accent-color", "blue")
Gio.Settings.sync()


def call(method, signature, args):
    return bus.call_sync(
        "org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop",
        "org.freedesktop.portal.Settings", method,
        GLib.Variant(signature, args), None, Gio.DBusCallFlags.NONE, 1500, None,
    ).unpack()[0]


def wait_for(predicate):
    deadline = time.monotonic() + 12
    while time.monotonic() < deadline:
        while GLib.MainContext.default().iteration(False):
            pass
        try:
            if predicate():
                return
        except GLib.Error:
            pass  # The portal may still be starting.
        time.sleep(0.05)
    raise AssertionError("Timed out waiting for portal appearance state")


def owned(name):
    return bus.call_sync(
        "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
        "NameHasOwner", GLib.Variant("(s)", (name,)), None,
        Gio.DBusCallFlags.NONE, 1500, None,
    ).unpack()[0]


processes = []
try:
    processes.append(subprocess.Popen([sys.argv[1]]))
    wait_for(lambda: owned("org.freedesktop.impl.portal.desktop.gtk"))
    processes.append(subprocess.Popen([sys.argv[2]]))
    wait_for(lambda: owned("org.freedesktop.portal.Desktop"))
    wait_for(lambda: len(call("Read", "(ss)", ("org.freedesktop.appearance", "accent-color"))) == 3)
    Adw.init()
    style = Adw.StyleManager.get_default()
    assert style.get_system_supports_accent_colors()
    changes = []
    bus.signal_subscribe(
        None, "org.freedesktop.portal.Settings", "SettingChanged",
        "/org/freedesktop/portal/desktop", "org.freedesktop.appearance",
        Gio.DBusSignalFlags.NONE,
        lambda connection, sender, path, interface, signal, params, *unused: changes.append(params.unpack()),
    )
    for name, color, rgb in [
        ("red", Adw.AccentColor.RED, (230 / 255, 45 / 255, 66 / 255)),
        ("green", Adw.AccentColor.GREEN, (58 / 255, 148 / 255, 74 / 255)),
    ]:
        changes.clear()
        settings.set_string("accent-color", name)
        Gio.Settings.sync()
        wait_for(lambda: style.get_accent_color() == color and
                 any(change[1] == "accent-color" for change in changes))
        value = call("Read", "(ss)", ("org.freedesktop.appearance", "accent-color"))
        assert all(abs(actual - expected) < 1e-6 for actual, expected in zip(value, rgb))
        values = call("ReadAll", "(as)", (["org.freedesktop.appearance"],))
        assert values["org.freedesktop.appearance"]["accent-color"] == value
    print("Portal Read/ReadAll/SettingChanged and live libadwaita accent colors passed.")
finally:
    for process in reversed(processes):
        process.terminate()
        try:
            process.wait(timeout=3)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()
