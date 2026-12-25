# Run the install

What to sort out before people arrive.

## Wi-Fi or cable

| | Wi-Fi | Cable (Ethernet) |
|---|---|---|
| Setup | Nothing to do | Two adapters and a cable, see [the gear list](gear.md) |
| Good for | Testing, short pieces | Anything running for hours |
| Risk | Busy Wi-Fi in a public space drops frames | A cable people can trip on: tape it down |

Plug in a cable and DepthWire moves to it by itself, even with Wi-Fi on. Pull it and depth goes back to Wi-Fi. Both apps show which one is in use. On the Mac it's in the panel on the right; on the phone it's at the bottom left.

## Keep the phone alive

- **Power.** Use a phone-side adapter with a charging port, and plug the charger into it. Streaming depth for hours will drain the battery otherwise.
- **Screen.** DepthWire keeps the screen awake while it's sending. Leave the app open and in front.
- **Heat.** A phone that gets hot slows itself down. Keep it out of direct sun and out of a case if it runs warm.
- **Notifications.** Turn on a Focus mode so a call or an alert doesn't interrupt.

## Before people arrive

1. The Mac says "Receiving depth from phone".
2. Calibrate with the room empty and the lights as they'll be while the install is running.
3. Walk the whole active area and watch your visuals respond at the edges.
4. Leave it running for an hour as a test, with the phone charging.

## If it stops

- **The Mac says "No depth from phone":** check the phone. Is DepthWire still open? Is the cable still in? It reconnects by itself once the phone is sending again.
- **Visuals react to nothing, or to everything:** the phone moved. Press **Reset**, then **Calibrate**.
- **The camera disappears from your app:** quit and reopen DepthWire on the Mac.
- **"Waiting for camera extension" after you approved it:** quit and reopen DepthWire on the Mac.
- **"Bonjour blocked":** allow DepthWire under System Settings → Privacy & Security → Local Network.
- **Movement leaves a trail:** open Settings and lower Steadiness.
