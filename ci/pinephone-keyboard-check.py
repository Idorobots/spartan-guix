"""Exercise the actual XKB layout, including the case's printed symbols."""

import ctypes as c
import os
import sys

lib = c.CDLL(sys.argv[1])


class Names(c.Structure):
    _fields_ = [(name, c.c_char_p)
                for name in ("rules", "model", "layout", "variant", "options")]


def bind(name, result, *args):
    function = getattr(lib, name)
    function.restype = result
    function.argtypes = args
    return function


context_new = bind("xkb_context_new", c.c_void_p, c.c_int)
keymap_new = bind("xkb_keymap_new_from_names", c.c_void_p,
                 c.c_void_p, c.POINTER(Names), c.c_int)
state_new = bind("xkb_state_new", c.c_void_p, c.c_void_p)
key_by_name = bind("xkb_keymap_key_by_name", c.c_uint, c.c_void_p, c.c_char_p)
update_key = bind("xkb_state_update_key", c.c_uint, c.c_void_p, c.c_uint, c.c_int)
get_text = bind("xkb_state_key_get_utf8", c.c_int,
                c.c_void_p, c.c_uint, c.c_char_p, c.c_size_t)
# Phoc passes a NULL model and lets libxkbcommon read the session environment.
# Test that exact path rather than only an explicitly selected model.
os.environ["XKB_DEFAULT_MODEL"] = sys.argv[2]
names = Names(None, None, b"us", None, sys.argv[3].encode())
context = context_new(0)
keymap = keymap_new(context, c.byref(names), 0)
assert keymap, "Could not compile PinePhone XKB layout"
state = state_new(keymap)
assert state


def text(key):
    buffer = c.create_string_buffer(32)
    get_text(state, key_by_name(keymap, key), buffer, len(buffer))
    return buffer.value.decode()


assert text(b"AE07") == "7"
update_key(state, key_by_name(keymap, b"RALT"), 1)
for key, expected in ((b"AE01", "|"), (b"AE02", "\\"), (b"AE03", "£"),
                      (b"AE04", "€"), (b"AE05", "~"), (b"AE06", "`"), (b"AE07", "-"),
                      (b"AE08", "="), (b"AE09", "_"), (b"AE10", "+")):
    assert text(key) == expected, (key, text(key), expected)
update_key(state, key_by_name(keymap, b"RALT"), 0)
assert text(b"AE07") == "7", "Releasing AltGr did not restore the number row"
update_key(state, key_by_name(keymap, b"LFSH"), 1)
assert text(b"AE07") == "&", "Normal Shift layer changed"
print("PinePhone number row, AltGr symbols and Shift layer passed.")
