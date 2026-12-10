"""A stack of screens for menus and dialogs (ludens-engine #202): which screen is on top, where focus goes when one opens
and when it closes, and what each screen keeps while another covers it.

    var screens = ScreenStack()
    screens.push(ui, MAIN_MENU)                       # the first screen
    ...
    if ui.button(r, "Options"):
        screens.push(ui, OPTIONS)                     # the focused button is remembered as the opener
    if ui.button(r, "Quit"):
        screens.push(ui, CONFIRM, modal=True, initial_focus=ui.layer_id(CONFIRM, 1))
    # every frame, after ui.begin_frame:
    screens.begin(ui)                                 # sets ui.modal_layer
    for i in range(screens.count()):                 # bottom to top, each in its own layer
        ui.begin_layer(screens.at(i).id)
        draw_screen(ui, screens.at(i))
        ui.end_layer()
    # Back / Escape:
    screens.pop(ui)                                   # focus goes back to the opener

- A screen's widgets are keyed by its layer (`Ui.begin_layer`), so focus stored for one screen never lands on another's.
- `modal`: arrow-key focus and the pointer stay on the top screen's widgets; the screens below are drawn and inert.
- `push` remembers the focused widget of the screen being covered; `pop` gives focus back to it. `initial_focus` (a widget
  id: `Ui.layer_id`, `Ui.id_for`) is where focus starts on the new screen, -1 = nothing focused until an arrow key.
- Each screen keeps `scroll` offsets (slots the game numbers) and a `state` integer while covered, so returning to a page
  finds it as it was left.

No transitions or looks: a game that animates a screen in or out does it with ludens-core's springs or tweens
(Hundo1018/ludens-core#171). Standard library and `ui` only.
"""
from ui.immediate import Ui


struct Screen(Copyable, Movable):
    var id: Int  # the game's screen number, also its `Ui` layer (>= 0)
    var modal: Bool
    var opener: Int  # the widget focused on the screen below when this one opened, -1 = none
    var focus: Int  # this screen's focus while another covers it
    var scroll: List[Float32]  # offsets the game keeps per screen, by slot
    var state: Int  # anything else the game keeps per screen (a selected tab, a page number)

    def __init__(out self, id: Int, modal: Bool, opener: Int):
        self.id = id
        self.modal = modal
        self.opener = opener
        self.focus = -1
        self.scroll = List[Float32]()
        self.state = 0

    def get_scroll(self, slot: Int) -> Float32:
        return self.scroll[slot] if slot >= 0 and slot < len(self.scroll) else Float32(0)

    def set_scroll(mut self, slot: Int, v: Float32):
        while len(self.scroll) <= slot:
            self.scroll.append(0)
        self.scroll[slot] = v


struct ScreenStack(Movable):
    var screens: List[Screen]

    def __init__(out self):
        self.screens = List[Screen]()

    def count(self) -> Int:
        return len(self.screens)

    def at(mut self, i: Int) -> ref [self.screens[i]] Screen:
        return self.screens[i]

    def top(mut self) -> ref [self.screens[len(self.screens) - 1]] Screen:
        """The top screen. The stack must not be empty."""
        return self.screens[len(self.screens) - 1]

    def top_id(self) -> Int:
        return self.screens[len(self.screens) - 1].id if len(self.screens) > 0 else -1

    def push(mut self, mut ui: Ui, id: Int, modal: Bool = False, initial_focus: Int = -1) raises:
        """Open screen `id` over the current one: the current focus is kept as its opener, focus moves to `initial_focus`."""
        if id < 0:
            raise Error("ScreenStack.push: screen ids are >= 0")
        for i in range(len(self.screens)):
            if self.screens[i].id == id:
                raise Error("ScreenStack.push: screen " + String(id) + " is already open")
        if len(self.screens) > 0:
            self.screens[len(self.screens) - 1].focus = ui.focus
        self.screens.append(Screen(id, modal, ui.focus))
        ui.focus = initial_focus
        ui.active = -1
        self._modal(ui)

    def pop(mut self, mut ui: Ui) -> Bool:
        """Close the top screen; focus returns to the widget that opened it. False when only one screen (or none) is left:
        the bottom screen is not popped."""
        if len(self.screens) < 2:
            return False
        var gone = self.screens.pop()
        ui.focus = gone.opener
        ui.active = -1
        self._modal(ui)
        return True

    def begin(self, mut ui: Ui):
        """Call after `Ui.begin_frame`: sets `Ui.modal_layer` from the top screen."""
        self._modal(ui)

    def _modal(self, mut ui: Ui):
        ui.modal_layer = -1
        if len(self.screens) > 0 and self.screens[len(self.screens) - 1].modal:
            ui.modal_layer = self.screens[len(self.screens) - 1].id
