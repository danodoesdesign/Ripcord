<p align="center">
  <a href="docs/hero.gif">
    <picture>
      <source media="(prefers-reduced-motion: no-preference)" srcset="docs/hero.gif">
      <img src="docs/hero.png" width="100%" alt="The pointer clicks Eject in Ripcord. A progress indicator appears, then the menu confirms that both simulated drives were ejected.">
    </picture>
  </a>
</p>

# Ripcord

Ripcord ejects a saved group of external drives from the Mac menu bar.

## Features

- Choose drives in Settings and keep your selection across reconnects.
- Review which drives are eligible before ejecting. Internal and startup drives stay protected.
- See which drives ejected and which still need attention. Option-click is an optional shortcut.

## Run it yourself

Use macOS 26 or later and Xcode 26 or later. Keep [BarKit at c24d6cb](https://github.com/danodoesdesign/BarKit/tree/c24d6cb4e25b39d2818a46be89c76681181ea30e) and `Ripcord` in adjacent folders named `BarKit` and `Ripcord`. Run these commands inside `Ripcord`.

```sh
sh scripts/build-local.sh
open build/Ripcord.app
```

Open Settings and choose the drives to include. Eject acts on the connected selection without forcing a busy drive to unmount.

## Local development

Open `Package.swift` in Xcode or use Swift 6.2 or later. The build checks the local BarKit sources against [the expected hashes](scripts/BarKit.sha256). These tests use simulated drives.

```sh
sh scripts/check-barkit.sh
swift build
swift test --filter 'DriveCatalogTests|BatchEjectorTests|protectedDriveCannotBeIncluded'
```
