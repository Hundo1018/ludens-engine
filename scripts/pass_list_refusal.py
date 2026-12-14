#!/usr/bin/env python3
"""#90: a pass list whose shadow pass casts skinned items with another blend than its skinned pass draws them must not
compile, and the matching lists must.

    pixi run -e wasm test-pass-list-refusal

Each case is a small program (written to build/pass_list_refusal/) built natively with the engine on the include path.
A case marked `refuse` passes when the build fails with the `Then.create` constraint message; a case marked `build`
passes when the build succeeds. Prints one line per case and exits non-zero if any case does not behave."""
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
import build_core  # noqa: E402

MESSAGE = "the shadow pass casts skinned items with another blend than the skinned pass draws them"
SKIN_MESSAGE = "two skinned passes with different blends in one pass list"

PROGRAM = """from wgpu import Instance, WGPUTextureFormat
from game.camera_view import View
from geometry.vec import Real, Vec3
from procedural.camera_math import CameraPose, look_rotation
from app.render3d import SceneRendererOf, DefaultPasses
from app.render_pass import Then
from app.primitive_pass import PrimitivePass
from app.mesh_pass import MeshPass
from app.skin_draw import SkinnedPass, MotorSkinnedPass
from app.shadow_pass import ShadowPass, MotorShadowPass


def main() raises:
    var device = Instance().request_adapter().request_device()
    var eye = Vec3(0, 3, 9, 0)
    var cam = CameraPose(eye, look_rotation(Vec3(0, 0, 0, 0) - eye, Vec3(0, 1, 0, 0)), 0.9, Real(1.7), 0.1, 500.0)
    var r = SceneRendererOf[{passes}](device, WGPUTextureFormat.RGBA8Unorm, View(cam, Real(1.7)))
    print(r.passes.sig())
"""

# (name, pass list, expected: "build" or the constraint message the build must fail with)
CASES = [
    ("LBS shadow, LBS skin", "Then[ShadowPass, DefaultPasses]", "build"),
    ("motor shadow, motor skin", "Then[MotorShadowPass, Then[PrimitivePass, Then[MeshPass, MotorSkinnedPass]]]", "build"),
    ("motor shadow after the passes", "Then[Then[PrimitivePass, Then[MeshPass, MotorSkinnedPass]], MotorShadowPass]", "build"),
    ("motor shadow, no skinned pass", "Then[MotorShadowPass, Then[PrimitivePass, MeshPass]]", "build"),
    ("LBS shadow, motor skin", "Then[ShadowPass, Then[PrimitivePass, Then[MeshPass, MotorSkinnedPass]]]", MESSAGE),
    ("motor shadow, LBS skin (DefaultPasses)", "Then[MotorShadowPass, DefaultPasses]", MESSAGE),
    ("LBS shadow nested deep, motor skin", "Then[PrimitivePass, Then[MeshPass, Then[MotorSkinnedPass, ShadowPass]]]", MESSAGE),
    ("two skinned passes, two blends", "Then[SkinnedPass, MotorSkinnedPass]", SKIN_MESSAGE),
]


def main() -> int:
    out = ROOT / "build/pass_list_refusal"
    out.mkdir(parents=True, exist_ok=True)
    bad = 0
    for i, (name, passes, want) in enumerate(CASES):
        src = ROOT / f"tests/_pass_list_case{i}.mojo"  # inside tests/: the engine's include paths are relative to the repo
        src.write_text(PROGRAM.format(passes=passes))
        try:
            build_core.build_native(str(src.relative_to(ROOT)), out / f"case{i}", asserts=True, force=True, engine=True)
            got, log = "build", ""
        except SystemExit as e:  # build_native exits with the compiler's output on a failed build
            got, log = "refused", str(e.code)
        except Exception as e:  # noqa: BLE001
            got, log = "refused", str(e)
        finally:
            src.unlink(missing_ok=True)
        ok = (want == "build" and got == "build") or (want != "build" and got == "refused" and want in log)
        bad += not ok
        print(f"{'PASS' if ok else 'FAIL'}  {name}: {passes} -> {got}" + ("" if ok or not log else "\n" + log[-800:]))
    print(f"pass_list_refusal: {len(CASES) - bad} / {len(CASES)} cases behave")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
