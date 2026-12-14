"""Render a GtkGLArea using stock GTK and Mesa's software GLES implementation."""

import gi

gi.require_version("Gtk", "4.0")
from gi.repository import GLib, Gtk

Gtk.init()
loop = GLib.MainLoop()
failures = []
window = Gtk.Window()
area = Gtk.GLArea()
area.set_use_es(True)
area.set_required_version(3, 0)
window.set_child(area)


def finish(*_):
    error = area.get_error()
    if error:
        failures.append(str(error))
    else:
        context = area.get_context()
        if not context.get_use_es() or context.get_version()[0] < 3:
            failures.append("Did not obtain a GLES 3.x context")
    loop.quit()
    return GLib.SOURCE_REMOVE


def timed_out():
    failures.append("Software GLES rendering timed out")
    loop.quit()
    return GLib.SOURCE_REMOVE


area.connect("render", finish)
area.connect("realize", lambda *_: GLib.idle_add(finish) if area.get_error() else None)
GLib.timeout_add_seconds(15, timed_out)
window.present()
loop.run()
window.destroy()
assert not failures, failures
print("GtkGLArea rendered with stock GTK and software GLES 3.x.")
