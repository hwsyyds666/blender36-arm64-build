"""Run inside the staged Windows ARM64 build: blender -b -t 2 --factory-startup --python-exit-code 21 -P this_script.py -- <output-dir>."""
from pathlib import Path
import sys

import addon_utils
import bpy
import numpy

out = Path(sys.argv[sys.argv.index("--") + 1]).resolve()
out.mkdir(parents=True, exist_ok=True)
assert bpy.app.version == (3, 6, 23), bpy.app.version_string
assert sys.version_info[:2] == (3, 10), sys.version
assert numpy.__version__ == "1.23.5", numpy.__version__
assert "io_scene_fbx" in {m.__name__ for m in addon_utils.modules()}, "Official FBX addon missing"
assert bpy.app.build_options.cycles and bpy.app.build_options.cycles_osl, "Cycles/OSL was disabled"
assert bpy.app.build_options.usd and bpy.app.build_options.alembic, "USD/Alembic was disabled"
assert bpy.app.build_options.codec_ffmpeg, "FFmpeg support was disabled"

scene = bpy.context.scene
scene.render.engine = "CYCLES"
scene.cycles.device = "CPU"
scene.cycles.samples = 4
scene.render.resolution_x = scene.render.resolution_y = 48
scene.render.resolution_percentage = 100
scene.render.image_settings.file_format = "PNG"
scene.cycles.use_denoising = True
scene.render.filepath = str(out / "cycles-denoised.png")
bpy.ops.render.render(write_still=True)
assert (out / "cycles-denoised.png").stat().st_size > 128, "No Cycles output"

usd_file = out / "arm64-interop.usda"
assert bpy.ops.wm.usd_export(filepath=str(usd_file)) == {"FINISHED"}
assert usd_file.stat().st_size > 64
from pxr import Usd, UsdGeom
import MaterialX

usd_stage = Usd.Stage.Open(str(usd_file))
assert usd_stage
meshes = [prim.GetPath() for prim in usd_stage.Traverse() if prim.IsA(UsdGeom.Mesh)]
assert meshes, "The exported USD stage contains no mesh"
assert MaterialX.createDocument()
before = set(bpy.data.objects)
assert bpy.ops.wm.usd_import(filepath=str(usd_file)) == {"FINISHED"}
imported = set(bpy.data.objects) - before
assert any(obj.type == "MESH" for obj in imported), "USD importer created no mesh"
for obj in imported:
    bpy.data.objects.remove(obj, do_unlink=True)
print("BLENDER36_USD_CP310_ROUNDTRIP_OK")

scene.cycles.shading_system = True
scene.cycles.use_denoising = False
scene.view_settings.view_transform = "Raw"
cube = bpy.data.objects["Cube"]
mat = bpy.data.materials.new("ARM64 OSL probe material")
mat.use_nodes = True
cube.data.materials.clear()
cube.data.materials.append(mat)
nodes = mat.node_tree.nodes
nodes.clear()
script = nodes.new("ShaderNodeScript")
script.mode = "EXTERNAL"
src = out / "bl36_probe.osl"
src.write_text(
    "shader bl36_probe(output closure color Surface = 0) { "
    "Surface = color(0.85, 0.1, 0.02) * emission(); }\n",
    encoding="ascii",
)
script.filepath = str(src)
from cycles.osl import update_script_node
update_script_node(script, lambda kind, info: print("OSL shader:", kind, info))
assert "Surface" in script.outputs, "Imported OSL output missing"
output = nodes.new("ShaderNodeOutputMaterial")
mat.node_tree.links.new(script.outputs["Surface"], output.inputs["Surface"])
scene.render.filepath = str(out / "osl-executed.png")
bpy.ops.render.render(write_still=True)
img = bpy.data.images.load(scene.render.filepath, check_existing=False)
width, height = img.size[:]
pixels = numpy.asarray(img.pixels[:]).reshape(height, width, 4)
assert numpy.count_nonzero((pixels[:, :, 0] > 0.5) & (pixels[:, :, 0] > 2 * pixels[:, :, 1])) >= 12, (
    "Rendered pixels do not show the OSL shader's red emission"
)
bpy.ops.wm.save_as_mainfile(filepath=str(out / "arm64-verified.blend"))
print("BLENDER36_ARM64_RUNTIME_OK")
