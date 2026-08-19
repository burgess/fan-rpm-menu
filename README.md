# Fan RPM

[简体中文](README.zh-CN.md)

Fan RPM is a tiny, read-only macOS menu bar app that shows the actual speed of your Mac's cooling fans.

## Highlights

- Displays live fan speed in the menu bar and refreshes every 2 seconds.
- Keeps the menu bar compact: one fan appears as `2500`; two fans are stacked vertically in the same status item. The menu and tooltip retain localized values and the `RPM` unit.
- Clearly distinguishes `0` (the fan reports stopped, which may be normal at low load) from `—` (the speed is unavailable). The menu and tooltip include the `RPM` unit.
- Uses the native macOS menu, SF Symbols, localized number formatting, and VoiceOver labels.
- Supports English and Simplified Chinese, following the macOS language preference.
- Can optionally open at login through Apple's `SMAppService` API.
- Reconnects automatically if AppleSMC becomes temporarily unavailable.
- Never writes to the SMC, changes fan speed, or modifies the system thermal policy.
- Has no networking, analytics, privileged helper, or administrator requirement.

## Requirements

- macOS 13 or later
- A Mac with at least one cooling fan
- Apple Command Line Tools to build from source

Fan RPM is tested on a 14-inch M3 MacBook Pro (`Mac15,3`) running macOS 26. The SMC reader also understands the Apple Silicon `flt ` and Intel `fpe2` RPM formats, but other models have not yet been verified by the project.

## Build

```sh
chmod +x build.sh
./build.sh
```

The app is created at `build/Fan RPM.app` and uses an ad-hoc signature by default. If Gatekeeper blocks its first launch, Control-click the app in Finder and choose **Open**.

For reliable **Open at Login** registration, sign the app with a stable development or distribution identity and install it in `/Applications` before enabling the option:

```sh
CODE_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./build.sh
ditto "build/Fan RPM.app" "/Applications/Fan RPM.app"
open "/Applications/Fan RPM.app"
```

Ad-hoc builds launched directly from `build/` may not be discoverable by the Service Management framework.

Run a one-shot, read-only sensor check:

```sh
./build/Fan\ RPM.app/Contents/MacOS/FanRPMMenu --once
```

Print read-only SMC diagnostics:

```sh
./build/Fan\ RPM.app/Contents/MacOS/FanRPMMenu --diagnose
```

## How it works

Fan RPM opens the `AppleSMC` IOKit service and reads:

- `FNum` — number of fans
- `F0Ac`, `F1Ac`, … — actual fan speed

The application intentionally implements only the SMC read path. There is no write command, fan curve, manual mode, or privileged service in the codebase.

## Privacy

Fan RPM works entirely on-device. It does not connect to the internet, collect analytics, or store sensor history.

## Acknowledgements

The AppleSMC protocol structure and data decoding were informed by the MIT-licensed [MacFanControl](https://github.com/raminsharifi/MacFanControl) project and earlier open-source SMC research.

## License

[MIT](LICENSE)
