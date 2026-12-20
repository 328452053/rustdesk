# patch_ps2.py <qemu-src>/hw/input/ps2.c
# Make QEMU's PS/2 keyboard send the "fake shift" codes a real AT keyboard
# sends around the gray navigation keys (Microsoft Keyboard Scan Code
# Specification, notes on Insert/Delete/Home/End/PageUp/PageDown/arrows):
#   Num Lock on, no Shift held:   make E0 2A E0 xx, break E0 xx|80 E0 AA
#   Num Lock off, Shift held:     make E0 AA (LShift) / E0 B6 (RShift) E0 xx,
#                                 break E0 xx|80 E0 36 / E0 2A
#   otherwise:                    no fake codes
# Scan code set 2 uses E0 12 / E0 59 and the F0 break prefix. Every fake code
# is also printed to stderr so the run shows that the patch fired.
import sys

path = sys.argv[1]
s = open(path).read()

helpers = r'''
static bool ps2_gray_nav(int key)
{
    switch (key) {
    case KEY_INSERT: case KEY_DELETE: case KEY_HOME: case KEY_END:
    case KEY_PAGEUP: case KEY_PAGEDOWN: case KEY_UP: case KEY_DOWN:
    case KEY_LEFT: case KEY_RIGHT:
        return true;
    }
    return false;
}

static void ps2_fake_shift(PS2KbdState *s, bool right, bool down)
{
    fprintf(stderr, "e2e-ps2: fake %s %s (set %d)\n", right ? "RShift" : "LShift",
            down ? "down" : "up", s->scancode_set);
    ps2_put_keycode(s, 0xe0);
    if (s->scancode_set == 1) {
        ps2_put_keycode(s, (right ? 0x36 : 0x2a) | (down ? 0 : 0x80));
    } else {
        if (!down) {
            ps2_put_keycode(s, 0xf0);
        }
        ps2_put_keycode(s, right ? 0x59 : 0x12);
    }
}

static void ps2_fake_shifts(PS2KbdState *s, int key, bool down, bool before)
{
    bool numlock = s->ledstate & 0x02;
    bool ls = s->modifiers & MOD_SHIFT_L;
    bool rs = s->modifiers & MOD_SHIFT_R;

    if (!ps2_gray_nav(key)) {
        return;
    }
    if (numlock && !ls && !rs) {
        if (down && before) {
            ps2_fake_shift(s, false, true);
        } else if (!down && !before) {
            ps2_fake_shift(s, false, false);
        }
    } else if (!numlock && (ls || rs)) {
        if (down && before) {
            if (ls) {
                ps2_fake_shift(s, false, false);
            }
            if (rs) {
                ps2_fake_shift(s, true, false);
            }
        } else if (!down && !before) {
            if (rs) {
                ps2_fake_shift(s, true, true);
            }
            if (ls) {
                ps2_fake_shift(s, false, true);
            }
        }
    }
}

static void ps2_keyboard_event(DeviceState *dev, QemuConsole *src,'''

anchor = '\nstatic void ps2_keyboard_event(DeviceState *dev, QemuConsole *src,'
assert s.count(anchor) == 1, 'anchor'
s = s.replace(anchor, helpers, 1)

before = '            if (keycode) {\n                if (keycode & 0xff00) {'
assert s.count(before) == 2, ('before', s.count(before))
s = s.replace(before, '            if (keycode) {\n                ps2_fake_shifts(s, evt->key.key, evt->key.down, true);\n                if (keycode & 0xff00) {')

after = '                ps2_put_keycode(s, keycode & 0xff);\n            } else {'
assert s.count(after) == 2, ('after', s.count(after))
s = s.replace(after, '                ps2_put_keycode(s, keycode & 0xff);\n                ps2_fake_shifts(s, evt->key.key, evt->key.down, false);\n            } else {')

# Log the scan code set and every key the PS/2 keyboard gets, so a run shows
# which keyboard (PS/2 or USB) received the injected keys.
entry = '    mod = ps2_modifier_bit(evt->key.key);\n'
assert s.count(entry) == 1, 'entry'
s = s.replace(entry, entry + '    fprintf(stderr, "e2e-ps2: key %d %s set=%d leds=%d\\n", evt->key.key, evt->key.down ? "down" : "up", s->scancode_set, s->ledstate);\n')

open(path, 'w').write(s)
print('ps2.c patched')
