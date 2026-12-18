# `overlays/` — RRO Overlays for Xiaomi 13 Pro (`nuwa`)

Place lightweight compiled Runtime Resource Overlay (RRO) APKs (or source XML configs) here to be injected into `product/overlay/` by `scripts/03_patch_pixel.sh`.

Recommended overlay targets for `nuwa`:

| Overlay | Purpose | Key Specs |
|---|---|---|
| `FrameworkResOverlayNuwa` | Display resolution, rounded corners, cutout, brightness curves, refresh rate defaults | 1440x3200 (2K), centered punch-hole cutout, 120Hz LTPO |
| `SystemUIOverlayNuwa` | Status bar height, cutout padding, UDFPS icon positioning | 6.73" curved AMOLED, optical UDFPS |
| `SettingsOverlayNuwa` | Refresh rate options, adaptive brightness, battery info | 1–120Hz LTPO steps |

## Injection Convention

Any `*.apk` placed directly in `overlays/` (or in `overlays/product/`) is copied into:

```text
<unpacked_product>/overlay/
```

with mode `0644` and `u:object_r:system_file:s0` context during `scripts/03_patch_pixel.sh`.

The repo `.gitignore` explicitly allows `overlays/**/*.apk` while ignoring all other APKs elsewhere.
