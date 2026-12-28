# Set up the room

About 15 minutes, once the apps are installed and talking to each other.

## 1. Place the phone

- **Landscape, on a tripod, and don't touch it afterwards.** Calibration only holds while the phone stays put.
- **Low and looking up slightly** works well: about 2 ft off the floor, a few feet in front of the projection wall, facing the people.
- **Know the range.** The LiDAR sees to roughly 5 m (16 ft). People beyond that don't register.
- **Light doesn't matter.** LiDAR works in a dark room, and the projector's picture on the wall isn't mistaken for movement.

## 2. Calibrate the empty room

In DepthWire on the Mac:

1. Clear the space. Nobody in the phone's view.
2. Press **Calibrate** and step out. You get 5 seconds, then it records the empty room for a few more. Stay out until the panel stops being orange.
3. Walk back in. You should appear on a black background, with the room gone.

**Still seeing specks?** Press **Refine**. It records the empty room again and adds it to the last recording instead of replacing it: DepthWire keeps the nearest it has ever seen the empty room at each point, so noise that got through the first time is gone after the second or third.

Refine again whenever the furniture moves. If the phone moved or you change rooms, press **Reset** and calibrate from nothing.

## 3. Choose the area

- **Nearest / Farthest:** set these to where people will actually stand. Anything outside is ignored, so a doorway or a back wall stops triggering things. DepthWire opens on the whole range, 0 to 10 m, every time. To keep your distances for next time, press **Save near / far**; **Reset near / far** goes back to the whole range and forgets them.
- **Crop:** zoom in or out, move the picture, or cut its left, right, top or bottom to black to keep one part of the room.

The small corner view shows everything the phone sees. Red stripes are too near, blue stripes too far, grey stripes are the hidden room, and the white outline is the part your visuals get.

## 4. Set the output

- **Grayscale** for feeding visuals: white is near, dark is far.
- **Size:** match your project's resolution. For one that isn't in the list, open Crop and press **Custom…**. The picture fills it, and the virtual camera restarts.
- **Flip left ↔ right** if the picture should act like a mirror for people facing the wall.

## Tips from the first install

- **Mark the floor.** A line of tape where the active area starts saves you explaining it all night.
- **Keep a little distance from the wall.** Right up against the picture, people cast the biggest shadows.
- **If the picture trails behind people,** open Advanced and lower Steadiness.
- **If someone standing still slowly fades out,** open Advanced and turn off "Let the recorded room adapt to slow changes".
