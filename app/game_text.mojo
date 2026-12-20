"""The host side of `GameMode.text_input` / `text_want` (game/text.mojo): opens the system text input where the game's focused
text field has its caret and gives the game what the user commits or composes, over `app/os_text.mojo` (`OsTextInput`:
the os_text_input_* imports, kind 6 packets from the router).

Nothing is made before the game first wants text, so a game without text fields costs one `Bool` test a frame; the 64 KiB
packet buffer is made then. A host with no text input answers the import with -1 and nothing arrives."""
from game.mode import GameMode
from game.text import TextWant
from os_router import OsRouter
from os_text import OsTextInput
from ui.geom import Rect


struct GameTextHost(Movable):
    var _router: OsRouter
    var _ti: List[OsTextInput]  # empty until the game first wants text; then one
    var delivered: Int  # frames in which the game was given text or a composition (a test counts them)

    def __init__(out self, router: OsRouter):
        self._router = router
        self._ti = List[OsTextInput]()
        self.delivered = 0

    def deliver[M: GameMode](mut self, mut m: M):
        """Before `step`: the committed code points and the composition since the last frame."""
        if len(self._ti) == 0:
            return
        self._ti[0].take(self._router)
        var got = len(self._ti[0].typed) > 0 or self._ti[0].preedit.byte_length() > 0
        m.text_input(self._ti[0].typed, self._ti[0].preedit, self._ti[0].preedit_cursor)
        self._ti[0].typed.clear()
        if got:
            self.delivered += 1

    def sync[M: GameMode](mut self, m: M):
        """After `step`: open, move or close the host's text input to match the game's caret."""
        var w = m.text_want()
        if len(self._ti) == 0:
            if not w.wants:
                return
            self._ti.append(OsTextInput())
        _ = self._ti[0].sync(w.wants, Rect(w.x, w.y, w.w, w.h))
