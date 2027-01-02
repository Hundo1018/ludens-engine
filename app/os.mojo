"""Platform services: the os_* imports the JS host (shell/web/os_host.mjs) provides; declared in wasm.toml `host_imports`.

Results of the asynchronous calls arrive through `os_poll`, inside a frame; nothing calls back into wasm. See the host
file for the packet layout and the paths a game may use."""
from std.ffi import external_call


def os_clipboard_write(ptr: UInt64, length: UInt64) -> Int32:
    return external_call["os_clipboard_write", Int32](ptr, length)


def os_clipboard_read_request() -> Int32:
    return external_call["os_clipboard_read_request", Int32]()


def os_file_write(path_ptr: UInt64, path_len: UInt64, data_ptr: UInt64, data_len: UInt64) -> Int32:
    return external_call["os_file_write", Int32](path_ptr, path_len, data_ptr, data_len)


def os_file_read_request(id: Int32, path_ptr: UInt64, path_len: UInt64) -> Int32:
    return external_call["os_file_read_request", Int32](id, path_ptr, path_len)


def os_asset_request(id: Int32, name_ptr: UInt64, name_len: UInt64, offset: UInt64, length: UInt64) -> Int32:
    """Read a packed file (`<name>.<kind>` of assets/index.txt) in the background; the result is a kind 7 packet. `length` 0: the
    whole file, else `length` bytes from `offset`. -1: no such file, or it has no such bytes."""
    return external_call["os_asset_request", Int32](id, name_ptr, name_len, offset, length)


def os_dir_list_request(id: Int32, path_ptr: UInt64, path_len: UInt64) -> Int32:
    """The names in a directory of the app's storage ("" = its root); the result is a kind 3 packet."""
    return external_call["os_dir_list_request", Int32](id, path_ptr, path_len)


def os_file_open_dialog(id: Int32, accept_ptr: UInt64, accept_len: UInt64) -> Int32:
    """Ask the user to pick a file (`accept`: "" or ".png,.txt"); its name and bytes come back as a kind 4 packet."""
    return external_call["os_file_open_dialog", Int32](id, accept_ptr, accept_len)


def os_file_save_dialog(id: Int32, name_ptr: UInt64, name_len: UInt64, data_ptr: UInt64, data_len: UInt64) -> Int32:
    """Ask the user where to save these bytes (`name` is the suggested file name); kind 5 packet when done."""
    return external_call["os_file_save_dialog", Int32](id, name_ptr, name_len, data_ptr, data_len)


def os_text_input_start(x: Float32, y: Float32, w: Float32, h: Float32) -> Int32:
    """Open text input (the IME, the on-screen keyboard) with the caret at this rectangle (canvas pixels)."""
    return external_call["os_text_input_start", Int32](x, y, w, h)


def os_text_input_rect(x: Float32, y: Float32, w: Float32, h: Float32) -> Int32:
    """The caret moved: the IME's candidate window follows it."""
    return external_call["os_text_input_rect", Int32](x, y, w, h)


def os_text_input_end() -> Int32:
    return external_call["os_text_input_end", Int32]()


def os_poll(buf: UInt64, cap: UInt64) -> Int64:
    return external_call["os_poll", Int64](buf, cap)
