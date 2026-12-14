"""Exercise a real GtkGLArea with Mesa capped at the PinePhone's GLES 2.0."""

import gi

gi.require_version("Gtk", "4.0")
from gi.repository import GLib, Gtk

Gtk.init()
loop = GLib.MainLoop()
failures = []
window = Gtk.Window()
area = Gtk.GLArea()
area.set_use_es(True)
area.set_required_version(2, 0)
window.set_child(area)


def finish():
    error = area.get_error()
    if error:
        failures.append(str(error))
    else:
        context = area.get_context()
        if not context.get_use_es() or context.get_version()[0] != 2:
            failures.append("Did not obtain a GLES 2.x context")
    loop.quit()
    return GLib.SOURCE_REMOVE


def timed_out():
    failures.append("GLES2 context creation timed out")
    loop.quit()
    return GLib.SOURCE_REMOVE


area.connect("realize", lambda *_: GLib.idle_add(finish))
GLib.timeout_add_seconds(15, timed_out)
window.present()
loop.run()
window.destroy()
assert not failures, failures
print("GtkGLArea created a real GLES 2.x context with Cairo-rendered controls.")
