# Roomy app icon

Generated with the built-in image_gen tool on 2026-10-04. The selected asset is saved in this repository as `app-icon.png` (1024 × 1024, RGBA). The transparent area around the rounded tile is preserved.

`app/tools/build-icon.sh` uses the source PNG to generate all ten standard macOS icon representations in `app/Resources/AppIcon.icns`. `app/build.sh` packages the ICNS for Dock/Finder and the PNG for the window toolbar. The ICNS and intermediate iconsets are generated build artifacts.

## Generation prompt

Use case: logo-brand. Create one final macOS application icon for Roomy, a lightweight disk cleanup utility that makes breathing room on a Mac. Asset: a 1024x1024 square PNG app icon with a genuinely transparent outer canvas. Single centered macOS rounded-square tile, inset about 9% from all canvas edges, optical size similar to Apple's native utility icons. Tile has a refined vivid blue to indigo-purple gradient, subtly dimensional and polished, no heavy texture. Inside the tile: one very simple, bold, white sculptural open storage cube / open room viewed in gentle isometric perspective. Its generous empty interior is the focal point, expressing available space. Use two or three crisp broad geometric surfaces with a small cyan accent on the inner bottom surface; the open front is clearly visible. Keep it minimal and highly recognizable at 32px. Clean straight geometry, soft corners, subtle restrained shading, sophisticated native macOS utility aesthetic. No lettering, no words, no numbers, no trash can, no broom, no sparkle, no mascot, no hard disk illustration, no secondary icons, no mockup scene, no presentation board, no watermark. Output exactly one icon, transparent outside the rounded-square tile.

## Validation

All ten ICNS sizes were decoded successfully. Application metadata and copied resources were checked; ad-hoc signature verification and application startup probe passed. The existing 38 JavaScript tests still pass. Only resources were repackaged for this update; Swift source and behavior were unchanged from the previous verified build.
