# TouchDesigner starters

Small scripts that build a working network from the DepthWire camera. Each one is short enough to read and rebuild by hand.

## Before you start

1. In DepthWire on the Mac, **calibrate** the room. Leave Colours on **Grayscale**, the default: white is near, black is far.
2. In TouchDesigner, add a **Video Device In TOP** and pick **DepthWire**.

You now have people in grey on black: white is near, dark is far.

## The five-minute version

[`start_here.py`](start_here.py) builds everything for you, camera included: movement shows up as radar green. Move and you light up and leave a trail; stand still and you fade out.

1. Open TouchDesigner and press **Alt+T** to open the Textport.
2. Paste this line with the path to your copy of the file, and press Enter:

   ```python
   exec(open('/path/to/depthwire/touchdesigner/start_here.py').read())
   ```

3. The result opens in its own window. It is the **out** TOP in the network.

**No phone to hand?** [`test_depth.mp4`](test_depth.mp4) is a short looping clip that looks like the DepthWire camera: two figures in grey on black, one walking nearer and farther. At the top of `start_here.py`, set `USE_TEST_CLIP = True` and `TEST_CLIP` to the clip's full path, then run it the same way.

How it uses movement: the network keeps a slow-moving memory of the depth picture and compares it with the picture now. Whatever differs has just moved, and a Lookup TOP paints that difference with the green in the **palette** Ramp TOP. The output is 1280 x 720, scaled to fit a 960 x 540 window.

The numbers with comments in the script are the ones worth playing with: how long the trails last (the **slow** TOP) and the colours.

**Flicker where nobody is?** The room is not calibrated, so the background's depth noise counts as movement. Calibrate in DepthWire so only people show.

## Other starters

Paste the script into a **Text DAT**, set its first line to the name of your Video Device In TOP, then right-click the DAT and choose **Run Script**.

| Starter | What it makes |
|---|---|
| [`echo_outlines.py`](echo_outlines.py) | An outline of each body that echoes outward, built from a Video Device In TOP you already have. |

## Building your own

Useful first steps from the depth picture:

- **A mask of people:** Threshold TOP (anything not black is a person), then a small Blur TOP.
- **Colour by distance:** Lookup TOP with a Ramp TOP as its second input.
- **How close is someone:** Analyze TOP (Maximum) into a TOP to CHOP.
- **Where people are:** Blob Track TOP on the mask.
- **Real distances:** `distance = Farthest − brightness × (Farthest − Nearest)`, using the two distances set in DepthWire.
