import gi
import os

gi.require_version("Gtk", "3.0")
from gi.repository import Gtk

window = Gtk.Window(title=os.environ["POINTER_TWO_TEST_TITLE"])
window.set_default_size(560, 360)
window.move(40, 40)
body = Gtk.Fixed()
entry = Gtk.Entry()
entry.set_size_request(450, 30)
body.put(entry, 28, 40)
button = Gtk.Button(label="Apply test value")
body.put(button, 28, 88)
status = Gtk.Label(label="Waiting")
body.put(status, 28, 150)
button.connect("clicked", lambda _: status.set_text("Applied: " + entry.get_text()))
window.add(body)
window.connect("destroy", Gtk.main_quit)
window.show_all()
Gtk.main()
