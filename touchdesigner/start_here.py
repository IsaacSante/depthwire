# Start here: the whole DepthWire-to-visuals network in one script.
# Movement shows up as radar green: move and you light up and leave a trail, stand still and you fade out.
#
# How to use:
#   1. Open TouchDesigner. Press Alt+T to open the Textport.
#   2. Paste this line, with the path to this file, and press Enter:
#        exec(open('/path/to/depthwire/touchdesigner/start_here.py').read())
#   3. The result opens in its own window. It is the 'out' TOP in the network.
#
# Calibrate the room in DepthWire first, so only people show. Without that the whole room
# lights up, not just the people.
#
# No phone to hand? Set USE_TEST_CLIP to True: a looping clip that looks like the DepthWire
# camera (people in grey on black) stands in for it.
#
# Safe to run again: it replaces the operators it made last time.

USE_TEST_CLIP = False
TEST_CLIP = ''                       # full path to test_depth.mp4, only needed for the test clip
WHERE = '/project1'                  # the network to build in

p = op(WHERE)

def make(kind, name, col, row=0):
    if p.op(name): p.op(name).destroy()
    o = p.create(kind, name)
    o.nodeX = col * 200
    o.nodeY = -600 + row * -160
    return o

# --- the picture coming in -------------------------------------------------------------
cam    = make(videodeviceinTOP, 'depthwire', 0)      # the DepthWire camera
clip   = make(moviefileinTOP,   'testclip',  0, 1)   # the stand-in clip
source = make(switchTOP,        'source',    1)      # which of the two is used

labels = cam.par.device.menuLabels
match = [i for i, label in enumerate(labels) if 'DepthWire' in label]
if match:
    cam.par.device = cam.par.device.menuNames[match[0]]
else:
    print('DepthWire camera not found. Open DepthWire on the Mac, then run this again.')
if TEST_CLIP:
    clip.par.file = TEST_CLIP
source.setInputs([cam, clip])
source.par.index = 1 if USE_TEST_CLIP else 0
source.par.outputresolution = 'custom'               # everything after this is 1280 x 720
source.par.resolutionw, source.par.resolutionh = 1280, 720

# --- the visuals -----------------------------------------------------------------------
# The idea: keep a slow-moving memory of the picture and compare it with the picture now.
# Whatever differs has just moved. Stand still and you fade out; move and you light up.
smooth = make(blurTOP,      'smooth',  2)       # blur away the speckle in the depth picture
memory = make(feedbackTOP,  'memory',  2, 1)    # what 'slow' looked like one frame ago
slow   = make(crossTOP,     'slow',    3, 1)    # the memory, nudged a little toward the picture now
moved  = make(compositeTOP, 'moved',   4)       # picture now vs memory = what has just moved
ramp   = make(rampTOP,      'palette', 4, 1)    # the colours, from no movement (left) to a lot (right)
out    = make(lookupTOP,    'out',     5)       # paint the movement with the palette

smooth.setInputs([source])
memory.setInputs([smooth])
slow.setInputs([memory, smooth])
memory.par.top = slow                # close the loop
moved.setInputs([smooth, slow])
out.setInputs([moved, ramp])

smooth.par.size = 6
slow.par.cross = 0.06                # how fast the memory catches up: 0.02 = long trails, 0.3 = short
moved.par.operand = 'difference'
out.par.channel = 'luminance'
memory.par.format = 'rgba16float'    # finer steps, so the memory can creep all the way to the picture
slow.par.format = 'rgba16float'
memory.par.outputaspect = 'resolution'   # keep the loop 16:9; left alone it settles on square
slow.par.outputaspect = 'resolution'

# The palette: radar green on black. Each row is how much something moved (0 = not at all)
# and the colour it gets. Change these, or edit the 'palette' Ramp TOP by hand.
keys = ramp.par.dat.eval()
keys.clear()
keys.appendRows([
    ['pos', 'r',  'g',  'b',  'a'],
    [0.00,  0.00, 0.00, 0.00, 1],    # black: nothing moved
    [0.03,  0.00, 0.00, 0.00, 1],
    [0.15,  0.00, 0.30, 0.10, 1],    # dark green: the trail dying away
    [0.45,  0.10, 0.90, 0.30, 1],    # green
    [1.00,  0.80, 1.00, 0.85, 1],    # pale green: a big, fast move
])
out.viewer = True

# --- show it ---------------------------------------------------------------------------
for pane in ui.panes:                # bring the new operators into view
    if pane.type == PaneType.NETWORKEDITOR:
        pane.owner = p
        pane.home()
view = make(containerCOMP, 'view', 6)    # a 960 x 540 panel with the result scaled to fit it
view.par.w, view.par.h = 960, 540
view.par.top = out
view.par.topfill = 'best'
show = make(windowCOMP, 'show', 7)   # and open that panel in its own window
show.par.winop = view
show.par.borders = True
show.par.winopen.pulse()
