import base64
from collections import deque
import json
import os
import re
import subprocess
import sys

import gi

gi.require_version("Atspi", "2.0")
from gi.repository import Atspi, GLib

WINDOW_ROLES = (Atspi.Role.FRAME, Atspi.Role.DIALOG, Atspi.Role.WINDOW)
CLICK_ACTIONS = ("click", "press", "activate", "toggle", "select", "open")


def children(element, limit=160):
    for index in range(min(limit, element.get_child_count())):
        child = element.get_child_at_index(index)
        if child is not None:
            yield child


def process_start(pid):
    with open(f"/proc/{pid}/stat", encoding="utf-8") as info:
        return info.read().rsplit(")", 1)[1].split()[19]


def access_windows():
    for app in children(Atspi.get_desktop(0)):
        try:
            pid = app.get_process_id()
            started = process_start(pid)
            app_name = app.get_name()
            for window in children(app):
                if window.get_role() in WINDOW_ROLES:
                    yield ({
                        "Id": f"atspi:{pid}:{started}:{window.path}",
                        "Pid": pid,
                        "Process": app_name,
                        "Title": window.get_name(),
                        "Minimized": window.get_state_set().contains(Atspi.StateType.ICONIFIED),
                    }, window)
        except (GLib.Error, OSError):
            continue


def x11_windows():
    output = subprocess.check_output(["wmctrl", "-lp"], text=True)
    for line in output.splitlines():
        fields = line.split(None, 4)
        if len(fields) < 4 or not re.fullmatch(r"0x[0-9a-fA-F]+", fields[0]):
            continue
        xid, _, pid, _ = fields[:4]
        if not pid.isdecimal():
            continue
        title = fields[4] if len(fields) > 4 else ""
        yield xid, int(pid), title


def windows(wayland):
    accessible = list(access_windows())
    if wayland:
        return [(details, root, None) for details, root in accessible]

    x_windows = list(x11_windows())
    result = []
    matched = set()
    for details, root in accessible:
        candidates = [(xid, title) for xid, pid, title in x_windows if pid == details["Pid"]]
        titled = [xid for xid, title in candidates if title == details["Title"]]
        xid = titled[0] if len(titled) == 1 else None
        if xid is None and len(candidates) == 1 and sum(w["Pid"] == details["Pid"] for w, _ in accessible) == 1:
            xid = candidates[0][0]
        if xid:
            matched.add(xid)
        result.append((details, root, xid))
    for xid, pid, title in x_windows:
        if xid in matched:
            continue
        try:
            started = process_start(pid)
        except OSError:
            started = "unknown"
        details = {"Id": f"x11:{xid}:{pid}:{started}", "Title": title, "Pid": pid, "Process": None, "Minimized": False}
        result.append((details, None, xid))
    return result[:200]


def walk(root):
    if root is None:
        return
    queue = deque([(root, None)])
    for visited in range(160):
        if not queue:
            return
        element, parent = queue.popleft()
        yield element, parent
        try:
            room = 159 - visited - len(queue)
            queue.extend((child, element.path) for child in children(element, room))
        except GLib.Error:
            continue


def actions(element):
    states = element.get_state_set()
    enabled = states.contains(Atspi.StateType.SENSITIVE)
    action = element.get_action_iface()
    index = None
    if enabled and action is not None:
        for i in range(Atspi.Action.get_n_actions(action)):
            if Atspi.Action.get_action_name(action, i).lower() in CLICK_ACTIONS:
                index = i
                break
    editable = (enabled and states.contains(Atspi.StateType.EDITABLE)
                and element.get_role() != Atspi.Role.PASSWORD_TEXT)
    edit = element.get_editable_text_iface() if editable else None
    return states, enabled, action, index, edit


def describe(element, parent):
    states, enabled, _, click, edit = actions(element)
    protected = element.get_role() == Atspi.Role.PASSWORD_TEXT
    text = None if protected else element.get_text_iface()
    component = element.get_component_iface()
    bounds = component.get_extents(Atspi.CoordType.SCREEN) if component else None
    return {
        "Id": element.path, "Parent": parent, "Name": "" if protected else element.get_name()[:4096],
        "Role": element.get_role_name(), "AutomationId": element.get_accessible_id(),
        "Value": Atspi.Text.get_text(text, 0, min(Atspi.Text.get_character_count(text), 4096)) if text else None,
        "Enabled": enabled, "Offscreen": not states.contains(Atspi.StateType.SHOWING),
        "Bounds": ({"X": bounds.x, "Y": bounds.y, "Width": bounds.width, "Height": bounds.height} if bounds else None),
        "Actions": (["click"] if click is not None else []) + (["set_text"] if edit is not None else []),
    }


def observe(request, details, root, xid):
    result = {"window": details, "elements": [], "screenshot": None, "screenshotError": None}
    for element, parent in walk(root):
        try:
            result["elements"].append(describe(element, parent))
        except GLib.Error:
            continue
    if request["screenshot"]:
        try:
            if xid is None or details["Minimized"]:
                raise ValueError("Window capture needs a visible X11 window.")
            png = subprocess.check_output(["import", "-silent", "-window", xid, "-resize", "1600x1600>", "png:-"], stderr=subprocess.PIPE)
            result["screenshot"] = base64.b64encode(png).decode("ascii")
        except (subprocess.SubprocessError, OSError, ValueError) as error:
            result["screenshotError"] = str(error)
    return result


def record(request):
    display = os.environ.get("DISPLAY")
    if request["wayland"] or not display:
        raise ValueError("Screen recording requires an X11 desktop session.")
    settings = subprocess.check_output(["xdpyinfo"], text=True)
    size = re.search(r"dimensions:\s+(\d+)x(\d+)\s+pixels", settings)
    if size is None:
        raise ValueError("No X11 root screen is available.")
    screen_width, screen_height = map(int, size.groups())
    region = request.get("region") or {"x": 0, "y": 0, "width": screen_width, "height": screen_height}
    x, y, width, height = (region[key] for key in ("x", "y", "width", "height"))
    if x < 0 or y < 0 or x + width > screen_width or y + height > screen_height:
        raise ValueError("Recording region lies outside the X11 screen.")
    os.execvp("ffmpeg", [
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-nostdin", "-n",
        "-f", "x11grab", "-video_size", f"{width}x{height}", "-framerate", str(request["fps"]),
        "-i", f"{display}+{x},{y}", "-t", str(request["seconds"]), "-an",
        "-vf", "pad=ceil(iw/2)*2:ceil(ih/2)*2", "-c:v", "libx264",
        "-preset", "veryfast", "-pix_fmt", "yuv420p", "-movflags", "+faststart",
        "-abort_on", "empty_output", request["output"],
    ])


def dispatch(request):
    operation = request["operation"]
    if operation == "record":
        record(request)
    listed = windows(request["wayland"])
    if operation == "list":
        return {"windows": [details for details, _, _ in listed]}
    target = next((entry for entry in listed if entry[0]["Id"] == request["window"]), None)
    if target is None:
        raise ValueError("Window is unavailable. Call list_windows again.")
    if operation == "observe":
        return observe(request, *target)
    for element, _ in walk(target[1]):
        if element.path != request["element"]:
            continue
        _, _, action, index, edit = actions(element)
        if operation == "click" and index is not None and Atspi.Action.do_action(action, index):
            return {"ok": True}
        if operation == "set_text" and edit is not None and Atspi.EditableText.set_text_contents(edit, request["text"]):
            return {"ok": True}
        raise ValueError("The control could not perform that action.")
    raise ValueError("Control is unavailable. Call observe_window again.")


if __name__ == "__main__":
    try:
        print(json.dumps(dispatch(json.load(sys.stdin)), ensure_ascii=True))
    except (GLib.Error, OSError, ValueError, subprocess.SubprocessError) as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)
