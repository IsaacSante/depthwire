<h1 align="center">DepthWire</h1>

<p align="center">Use an iPhone's LiDAR as a depth camera on your Mac, for interactive installs.</p>

<p align="center">
  <img src="media/apps-phone-and-mac.png" width="820" alt="DepthWire on a MacBook receiving depth from DepthWire on an iPhone">
</p>

<p align="center">
  <a href="https://github.com/IsaacSante/depthwire/releases"><img src="https://img.shields.io/badge/Download-DepthWire_for_Mac-FF4A1C?style=for-the-badge&logo=apple&logoColor=white" alt="Download DepthWire for Mac"></a>
  <a href="https://apps.apple.com/us/app/depthwire/id6841162107"><img src="https://img.shields.io/badge/App_Store-DepthWire_for_iPhone-FF4A1C?style=for-the-badge&logo=apple&logoColor=white" alt="Get DepthWire for iPhone on the App Store"></a>
</p>

<p align="center"><img src="media/how-it-wires-up.svg" width="820" alt="iPhone to Mac to your visuals to a projector"></p>

---

## 1 · What you need

- **An iPhone with LiDAR** (12 Pro or any later Pro)
- **A Mac**
- **A tripod** for the phone
- **A projector**

That's it for Wi-Fi. For installs that run for hours, add two Ethernet adapters and a long cable, about $70 in all.

→ [The full gear list, with models and prices](guide/gear.md)

## 2 · Get the apps talking

<p align="center"><img src="media/phone-sending.png" width="620" alt="DepthWire on an iPhone held sideways: Sending depth to Mac, the depth picture, and Wi-Fi in use"></p>

<p align="center"><img src="media/mac-receiving.png" width="720" alt="DepthWire for Mac on a MacBook: a person in depth on black, and a card that says Receiving depth from phone"></p>

1. **Mac:** install [DepthWire for Mac](https://github.com/IsaacSante/depthwire/releases) and approve its camera.
2. **iPhone:** get [DepthWire on the App Store](https://apps.apple.com/us/app/depthwire/id6841162107), free. Open it on the same Wi-Fi and turn the phone sideways. It looks for your Mac by itself.
3. The phone says **Sending depth to Mac**, the Mac says **Receiving depth from phone**, and the room appears.
4. Pick **DepthWire** as the camera in any app.

<p align="center"><img src="media/phone-other-screens.png" width="620" alt="Two other screens: held upright, the phone asks you to turn it sideways; sideways, it looks for the Mac"></p>

Got an Ethernet cable between them? DepthWire uses it by itself, even with Wi-Fi on.

## 3 · Set up the room

Place the phone on the tripod, low, facing the people. Then calibrate:

<table>
<tr>
<td width="50%"><img src="media/step-1-room.png" alt="DepthWire showing a person and the whole room in depth, not yet calibrated"><br><b>1. Start.</b> The phone sees the whole room.</td>
<td width="50%"><img src="media/step-2-countdown.png" alt="The countdown: Step out of view, 2"><br><b>2. Press Calibrate</b> and step out of view. You get 5 seconds.</td>
</tr>
<tr>
<td><img src="media/step-3-recording.png" alt="The panel turns orange while DepthWire records the empty room, 63%"><br><b>3. Stay out while it's orange.</b> It learns the empty room in a few seconds.</td>
<td><img src="media/step-4-walk-in.png" alt="A person shown as a clean shape on black, the room hidden"><br><b>4. Walk in.</b> The room is gone. Only you show up.</td>
</tr>
</table>

Then set how near and how far to look. It works in the dark.

→ [Watch the whole flow](media/calibrate-walkthrough.gif) · [Room setup guide](guide/room-setup.md)

## 4 · Make visuals

<p align="center"><img src="media/output-person.png" width="620" alt="What other apps get from DepthWire: a person as a grey shape on black"></p>

This is what your visuals get: only what wasn't in the empty room. White is near, dark is far.

In **TouchDesigner**, add a Video Device In TOP and pick DepthWire. Paste in a starter and build from there.

→ [TouchDesigner starters](touchdesigner/)

## 5 · Run the install

<table><tr>
<td width="270"><img src="media/install-loop.gif" width="250" alt="The install: a projection reacting to a person"></td>
<td>

- **Use a cable** for anything that runs for hours.
- **Keep the phone charging** through its adapter.
- **Calibrate with the room empty** before people arrive.
- **Walk the whole area** and watch the edges.

→ [Install checklist and fixes](guide/run-the-install.md)

</td>
</tr></table>

---

<p align="center">
  <a href="docs/development.md">Build from source</a> ·
  <a href="guide/run-the-install.md#if-it-stops">Troubleshooting</a> ·
  <a href="LICENSE">MIT license</a>, free for anything
</p>
