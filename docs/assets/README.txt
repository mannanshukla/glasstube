Website assets

The iPhone frame was supplied by the project owner. Built-in image_gen was used
only to remove the checkerboard background and produce a transparent overlay.
Prompt: Remove the gray/white checkerboard inside and outside the supplied
phone; preserve bezel, side buttons, rounded corners, Dynamic Island and camera;
add no screen content or other objects; output genuine alpha transparency.
Final asset: docs/assets/iphone-frame.png. App screens are actual simulator
screenshots with a separate SVG frame overlay, not generated UI.

Frame geometry is expressed in the original 1031 x 1526 pixel coordinates.
The portrait viewBox (160, 40, 712, 1454) trims transparent exterior padding.
Both portraits use the same screen opening and preserve screenshot proportions;
the landscape frame is the same asset rotated 90 degrees counterclockwise.
No negative CSS offsets or stretched screenshots are used.

Screenshots refreshed November 29, 2026 for the 0.5.1 interface, using a separate
iPhone 16 Pro simulator. Portrait images are 1206 x 2622; landscape is 2622 x 1206.
subscriptions.png: actual refreshed uploads from NASA, NASA Goddard and NASA JPL.
channels.png: the same public channels with their actual downloaded profile images.
player-portrait.png and player-landscape.png: the centered portrait picture and
single-row landscape timeline, playing a local NASA film paused at 0:46.
Screenshots are unretouched simctl captures; only the system status bar is set
to the standard demonstration time of 9:41. Capture build 8 has the same screen
code as release build 9; the final build only changes version labels.

Demonstration footage: NASA Image and Video Library.
https://images.nasa.gov/details/jsc2022m000172_Earth_in_4K_Expedition_65_Edition
Feed thumbnails and channel pictures: NASA's public YouTube channels.
https://www.youtube.com/channel/UCLA_DiR1FfKNvjuUpBHmylQ
https://www.youtube.com/channel/UCAY-SMFNfynqz1bdoaV8BeQ
https://www.youtube.com/channel/UCryGec9PdUCLjpJW2mgCuLw
Images do not contain a personal subscription list or watch history.

Social preview
og-image.png is a 1200 x 630 opaque sRGB PNG composed from the actual icon,
frame and screenshots above, with the site's typography and white background.
Regenerate on macOS from the repository root:
  swift scripts/make-og-image.swift
The source layout uses two equally sized phones on a shared baseline and
preserves the screenshot proportions. No app UI was generated or retouched.
