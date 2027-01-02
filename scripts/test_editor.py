#!/usr/bin/env python3
"""Build and run the editor command-layer test natively (no GPU).

    pixi run -e wasm test-editor"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import test_native  # noqa: E402

if __name__ == "__main__":
    sys.exit(test_native.main(["editor_command", "editor_table_rows", "editor_journal", "editor_touch", "editor_layout", "editor_lists", "editor_duplicate", "editor_sheet_page", "editor_hotspot", "editor_report", "editor_draft", "editor_shelf", "editor_material", "editor_names", "editor_ext", "editor_assets", "editor_play", "editor_reload", "editor_curve", "editor_curve_view", "editor_graph", "editor_graph_view", "editor_graph_cmd", "editor_sheet", "editor_dialogue", "editor_table", "editor_table_sim", "editor_live_table", "editor_table_slide", "editor_checks", "editor_reasons", "editor_sheet_refs", "editor_undo_play", "editor_transform", "editor_handles", "editor_merge", "editor_machine_play", "editor_sheet_debug", "editor_cvar", "editor_sheet_words", "sheet_vocab", "editor_line_fields", "editor_scene_rows", "eventsheet", "sim_cache_import", "geometry_cache"]))
