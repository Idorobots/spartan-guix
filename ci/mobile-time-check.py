"""Exercise real timedate1 methods against a disposable Shepherd service."""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import threading
import time

import dbus
import dbus.mainloop.glib
import dbus.service
from gi.repository import GLib

shepherd, config, daemon, control, directory = sys.argv[1:]
directory = Path(directory)
directory.mkdir(mode=0o700)
dbus.mainloop.glib.DBusGMainLoop(set_as_default=True)
dbus.mainloop.glib.threads_init()
bus = dbus.SessionBus()


class Policy(dbus.service.Object):
    @dbus.service.method("org.freedesktop.PolicyKit1.Authority",
                         in_signature="(sa{sv})sa{ss}us", out_signature="(bba{ss})")
    def CheckAuthorization(self, subject, action, details, flags, cancellation):
        # Timezone files go to a disposable directory. Never authorize a change
        # to the builder's actual system clock or hardware RTC.
        return (action in ("org.freedesktop.timedate1.set-ntp",
                           "org.freedesktop.timedate1.set-timezone"), False, {})


name = dbus.service.BusName("org.freedesktop.PolicyKit1", bus)
policy = Policy(bus, "/org/freedesktop/PolicyKit1/Authority")
loop = GLib.MainLoop()
thread = threading.Thread(target=loop.run, daemon=True)
thread.start()
env = {**os.environ, "DBUS_SYSTEM_BUS_ADDRESS": os.environ["DBUS_SESSION_BUS_ADDRESS"]}
processes = []
try:
    processes.append(subprocess.Popen(
        [shepherd, "--socket", str(directory / "socket"), "--pid=" + str(directory / "pid"),
         "--logfile", str(directory / "shepherd.log"), "--config", config]))
    for _ in range(100):
        assert processes[0].poll() is None, "Private Shepherd exited during startup"
        if (directory / "socket").exists():
            break
        time.sleep(0.1)
    assert subprocess.run([control, "status"]).returncode == 1
    processes.append(subprocess.Popen([daemon], env=env))
    for _ in range(100):
        if bus.name_has_owner("org.freedesktop.timedate1"):
            break
        assert processes[1].poll() is None, "timedate1 exited during startup"
        time.sleep(0.1)
    # A separate connection keeps synchronous client calls from blocking the
    # mock authority's incoming CheckAuthorization requests.
    client_bus = dbus.SessionBus(private=True)
    proxy = client_bus.get_object("org.freedesktop.timedate1", "/org/freedesktop/timedate1",
                           introspect=False)
    props = dbus.Interface(proxy, "org.freedesktop.DBus.Properties")
    for _ in range(100):
        try:
            values = props.GetAll("org.freedesktop.timedate1")
            break
        except dbus.DBusException:
            time.sleep(0.1)
    else:
        raise RuntimeError("timedate1 did not start")
    assert values["CanNTP"] and not values["NTP"], values
    api = dbus.Interface(proxy, "org.freedesktop.timedate1")
    api.SetNTP(True, False)
    assert subprocess.run([control, "status"]).returncode == 0
    assert props.Get("org.freedesktop.timedate1", "NTP")
    api.SetNTP(False, False)
    assert subprocess.run([control, "status"]).returncode == 1
    assert not props.Get("org.freedesktop.timedate1", "NTP")
    api.SetTimezone("Europe/Paris", False)
    assert props.Get("org.freedesktop.timedate1", "Timezone") == "Europe/Paris"
    assert (directory / "localtime").is_symlink()
    try:
        api.SetTimezone("../not-a-zone", False)
    except dbus.DBusException as error:
        assert "Invalid timezone identifier" in str(error), error
    else:
        raise AssertionError("Invalid timezone escaped the zoneinfo directory")
    try:
        api.SetTime(dbus.Int64(-1), False, False)
    except dbus.DBusException as error:
        assert "not authorized" in str(error), error
    else:
        raise AssertionError("Time changes bypassed Polkit")
    print("timedate1 properties, NTP start/stop, and Polkit authorization passed.")
finally:
    for process in reversed(processes):
        process.terminate()
        try:
            process.wait(timeout=10)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()
    loop.quit()
    thread.join(timeout=5)
    shutil.rmtree(directory)
