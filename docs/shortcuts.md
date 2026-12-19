# Editor shortcuts and the unsupported-device page

Step 9 of the A2 editor (issue #10). Code: `editor/shortcuts.mojo` (the action map and `shortcuts_of`),
`editor/editor_mode.mojo` (`run_shortcuts`, `open_help`, the 說明 panel), `shell/web/unsupported.ts` (`explain`),
`shell/web/app.ts` (`showUnsupported`, key capture). Tests: the `step 9` module of `tests/editor_layout.mojo`,
`tests/editor_journal.mojo` (`delete_many`), `tests/test_unsupported.mjs`, `scripts/editor_web_check.mjs`.

## Keys

Every key runs the same journal line as the button it stands for, so a replay does not depend on how the edit was made.
Ctrl and Cmd are held keys (`ctrl`, `meta` actions), because the action map has no modifier syntax; only the left-hand
ones are bound.

| Key | Does |
|---|---|
| V, B, M | select, brush, box-select tool |
| Ctrl/Cmd+Z, Ctrl/Cmd+Shift+Z, Ctrl/Cmd+Y | undo, redo, redo |
| Ctrl/Cmd+C, Ctrl/Cmd+V | copy the first selected body, paste at the scene centre |
| F5 | play or stop |
| Delete, Backspace | `delete_body selection` (one undo step) |
| Esc | close the popup, else the panel, else deselect |
| H | the 說明 panel |

Nothing edits the scene while playing. The page stops the browser's own F5, Delete, Backspace and Ctrl+D/Z/Y/F/C/V
while the editor has the keyboard.

## Not done

Search in the entity list (typed text reaches only the console), Ctrl+D, mouse wheel zoom and right-drag orbit, right-hand
modifier keys.

## Devices that cannot start

The engine is wasm64 and needs WebGPU and wasm memory64. iPhone and iPad Safari have no memory64; a Samsung Exynos
(Xclipse) Chrome has no WebGPU. `explain` returns the reason, and the page lists what works (Android 12+ Chrome 121+
with WebGPU, desktop Chrome 133, Firefox 134) and a copy-link button; drafts move to a computer as files.
