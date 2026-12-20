"""Typed text for a game (ludens-engine #10, #8; step 10c of the editor plan): what the user types or composes with the
system keyboard or an IME reaches a text field of the game's UI, and the game says where its caret is so the host can
open the keyboard there.

    GameMode.text_input(typed, preedit, cursor)   before `step`: code points committed since the last frame, the IME's
                                                  composition and its caret (in code points)
    GameMode.text_want()                          after `step`: whether a text field has focus and its caret rectangle,
                                                  in the pixels of the frame (what `Ui.wants_text` and `Ui.text_input_rect` say)

The host opens, moves and closes its text input to match `text_want` (a hidden <textarea> on the web, an InputConnection on
Android: docs/platform.md "os_text_input_*"), and only calls the imports when the answer changed. A host without a text
input (node, the Linux probe) delivers nothing. Standard library only."""


struct TextWant(Copyable, Movable):
    var wants: Bool  # a text field has focus
    var x: Float32  # the caret rectangle, frame pixels
    var y: Float32
    var w: Float32
    var h: Float32

    def __init__(out self):
        self.wants = False
        self.x = 0
        self.y = 0
        self.w = 0
        self.h = 0

    def __init__(out self, wants: Bool, x: Float32, y: Float32, w: Float32, h: Float32):
        self.wants = wants
        self.x = x
        self.y = y
        self.w = w
        self.h = h
