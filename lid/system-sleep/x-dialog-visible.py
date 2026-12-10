#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Report whether a window of a given class is really on screen.

xfce4-screensaver starts its password dialog and feeds keystrokes to it
through the daemon, so a running xfce4-screensaver-dialog process does *not*
mean the password box is visible: when the daemon has built its windows for a
stale monitor layout (the case right after resume) the dialog window stays
10x10 and unmapped, the desktop looks normal, the saver keeps the input grab
and typing the password still authenticates against the hidden dialog.

The EWMH lists are no help here: xfwm4's _NET_CLIENT_LIST never contains the
screensaver's windows while locked.  So walk the window tree and look for a
mapped, panel-sized window carrying the class we are interested in.

Exit status: 0 = such a window exists, 1 = it does not, 2 = no display.
"""

import ctypes
import sys

CLASS = "xfce4-screensaver-dialog"
MIN_W, MIN_H = 200, 100
MAX_DEPTH = 8

if len(sys.argv) > 1:
    CLASS = sys.argv[1]

x11 = ctypes.CDLL("libX11.so.6")


class Attrs(ctypes.Structure):
    _fields_ = [
        ("x", ctypes.c_int), ("y", ctypes.c_int),
        ("width", ctypes.c_int), ("height", ctypes.c_int),
        ("border_width", ctypes.c_int), ("depth", ctypes.c_int),
        ("visual", ctypes.c_void_p), ("root", ctypes.c_ulong),
        ("class", ctypes.c_int), ("bit_gravity", ctypes.c_int),
        ("win_gravity", ctypes.c_int), ("backing_store", ctypes.c_int),
        ("backing_planes", ctypes.c_ulong), ("backing_pixel", ctypes.c_ulong),
        ("save_under", ctypes.c_int), ("colormap", ctypes.c_ulong),
        ("map_installed", ctypes.c_int), ("map_state", ctypes.c_int),
        ("all_event_masks", ctypes.c_long), ("your_event_mask", ctypes.c_long),
        ("do_not_propagate_mask", ctypes.c_long),
        ("override_redirect", ctypes.c_int), ("screen", ctypes.c_void_p),
    ]


x11.XOpenDisplay.restype = ctypes.c_void_p
x11.XOpenDisplay.argtypes = [ctypes.c_char_p]
x11.XDefaultRootWindow.restype = ctypes.c_ulong
x11.XDefaultRootWindow.argtypes = [ctypes.c_void_p]
x11.XInternAtom.restype = ctypes.c_ulong
x11.XInternAtom.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_int]
x11.XQueryTree.restype = ctypes.c_int
x11.XQueryTree.argtypes = [
    ctypes.c_void_p, ctypes.c_ulong,
    ctypes.POINTER(ctypes.c_ulong), ctypes.POINTER(ctypes.c_ulong),
    ctypes.POINTER(ctypes.POINTER(ctypes.c_ulong)),
    ctypes.POINTER(ctypes.c_uint),
]
x11.XGetWindowAttributes.restype = ctypes.c_int
x11.XGetWindowAttributes.argtypes = [
    ctypes.c_void_p, ctypes.c_ulong, ctypes.POINTER(Attrs),
]
x11.XGetWindowProperty.restype = ctypes.c_int
x11.XGetWindowProperty.argtypes = [
    ctypes.c_void_p, ctypes.c_ulong, ctypes.c_ulong, ctypes.c_long,
    ctypes.c_long, ctypes.c_int, ctypes.c_ulong,
    ctypes.POINTER(ctypes.c_ulong), ctypes.POINTER(ctypes.c_int),
    ctypes.POINTER(ctypes.c_ulong), ctypes.POINTER(ctypes.c_ulong),
    ctypes.POINTER(ctypes.POINTER(ctypes.c_ubyte)),
]
x11.XFree.restype = ctypes.c_int
x11.XFree.argtypes = [ctypes.c_void_p]

WM_CLASS = 67  # XA_WM_CLASS


def window_class(dpy, win):
    """First field of WM_CLASS, or None."""
    actual_type = ctypes.c_ulong()
    actual_format = ctypes.c_int()
    nitems = ctypes.c_ulong()
    after = ctypes.c_ulong()
    data = ctypes.POINTER(ctypes.c_ubyte)()
    if x11.XGetWindowProperty(
            dpy, win, WM_CLASS, 0, 64, 0, 0,
            ctypes.byref(actual_type), ctypes.byref(actual_format),
            ctypes.byref(nitems), ctypes.byref(after),
            ctypes.byref(data)) != 0 or not data:
        return None
    try:
        if actual_format.value != 8 or nitems.value < 1:
            return None
        raw = ctypes.string_at(data, nitems.value)
    finally:
        x11.XFree(data)
    parts = raw.split(b"\0")
    return parts[0].decode("ascii", "replace") if parts else None


def walk(dpy, win, depth=0):
    if depth > MAX_DEPTH:
        return False
    root = ctypes.c_ulong()
    parent = ctypes.c_ulong()
    children = ctypes.POINTER(ctypes.c_ulong)()
    n = ctypes.c_uint()
    if not x11.XQueryTree(dpy, win, ctypes.byref(root), ctypes.byref(parent),
                          ctypes.byref(children), ctypes.byref(n)):
        return False
    try:
        for i in range(n.value):
            child = children[i]
            a = Attrs()
            if (x11.XGetWindowAttributes(dpy, child, ctypes.byref(a))
                    and a.map_state == 2
                    and a.width >= MIN_W and a.height >= MIN_H
                    and window_class(dpy, child) == CLASS):
                return True
            if walk(dpy, child, depth + 1):
                return True
    finally:
        if children:
            x11.XFree(children)
    return False


def main():
    dpy = x11.XOpenDisplay(None)
    if not dpy:
        return 2
    return 0 if walk(dpy, x11.XDefaultRootWindow(dpy)) else 1


sys.exit(main())
