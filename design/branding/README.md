# Fritz identity

The macOS and iOS targets share [AppIcon.icon](AppIcon.icon), an Icon Composer document with a charcoal raven on ivory. The same vector takes a light fill for dark and tinted system icon styles. Xcode generates the app icon sizes and formats for both platforms. macOS uses the bundle icon for Finder, the Dock and the standard About panel. The menu bar uses a separate template mark.

[FritzRaven.svg](AppIcon.icon/Assets/FritzRaven.svg) is the hand-traced vector of the original bird reference. It preserves the full silhouette, long tail and angular cutouts. Edit the vector here and adjust its placement and background in Icon Composer.

After editing the raven, run `python3 design/branding/export.py` from the repository root on macOS with librsvg installed. The script exports the light and dark SVG logos and marks, and writes the home page's raven mask, adaptive favicon, transparent touch icon and social card to `website/public/`. The wordmarks use Avenir Next with Avenir and sans-serif fallbacks.

Build with `mise build` to stage the macOS app or `mise ios-build` to build for the iOS simulator.
