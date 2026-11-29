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

Demonstration footage and thumbnails: NASA Image and Video Library.
https://images.nasa.gov/details/jsc2022m000172_Earth_in_4K_Expedition_65_Edition
Images do not contain a personal subscription list or watch history.

Social preview
og-image.png is a 1200 x 630 opaque sRGB PNG composed from the actual icon,
frame and screenshots above, with the site's typography and white background.
Regenerate on macOS from the repository root:
  swift scripts/make-og-image.swift
The source layout uses two equally sized phones on a shared baseline and
preserves the screenshot proportions. No app UI was generated or retouched.
