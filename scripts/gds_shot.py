# KLayout batch script: render a GDS (or a zoomed window of it) to PNG.
#
# klayout -zz -r scripts/gds_shot.py -rd gds=<file.gds> -rd lyp=<sky130A.lyp> \
#         -rd out=<file.png> [-rd box="x1,y1,x2,y2"] [-rd w=1600] [-rd h=1600] [-rd hide="..."]
#
# box is in micrometres; without it the whole design is shown. hide is a comma list
# of layer names (from the .lyp) to switch off, e.g. "met4,met5" to see the cells
# under the power grid.
import pya

w = int(globals().get("w", 1600))
h = int(globals().get("h", 1600))
view = pya.LayoutView()
view.set_config("background-color", "#ffffff")
view.set_config("grid-visible", "false")
view.set_config("text-visible", "false")
view.load_layout(gds, 0)
view.load_layer_props(lyp)
view.max_hier()
hidden = [s.strip() for s in globals().get("hide", "").split(",") if s.strip()]
it = view.begin_layers()
while not it.at_end():
    lp = it.current()
    name = lp.name or ""
    if any(name.startswith(hname) for hname in hidden):
        lp.visible = False
        view.set_layer_properties(it, lp)
    it.next()
if "box" in globals():
    x1, y1, x2, y2 = [float(v) for v in box.split(",")]
    view.zoom_box(pya.DBox(x1, y1, x2, y2))
else:
    view.zoom_fit()
view.save_image(out, w, h)
print("wrote", out)
