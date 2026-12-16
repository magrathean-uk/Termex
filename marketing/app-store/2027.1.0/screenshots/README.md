# App Store screenshots, 2027.1.0

Eight framed screenshots per device, iOS 27 design, demo data only. Not uploaded; they go up with 2027.1.0.

- `iPhone17ProMax/`: iPhone 6.9", 1320x2868
- `iPad13/`: iPad 13", 2064x2752
- `copy.json`: caption copy (en-GB), one title and subtitle per shot

Captured on iOS 27.2 simulators (iPhone 17 Pro Max, iPad Pro 13-inch M5) by
`MarketingScreenshotTests/testAppStoreScreenshots`: onboarding with demo values, then the demo root with a scripted
shell session (`uptime`, `df -h`, `ls -lh`, `tmux ls`) on the on-device demo server, seeded demo transfers and the
fake shared-server list. No real accounts, hosts, keys or terminal output.

Regenerate:

1. `scripts/capture_asc_screenshots.sh --device <simulator UDID> --out <raw dir>` for each device. It sets a clean
   status bar (09:41, full battery) and writes opaque PNGs to `<raw dir>/iphone` or `<raw dir>/ipad`.
2. Frame with asc-screens (Apple Frames CLI 2.0.4, asset pack 4.3.3):
   `asc-screens <raw dir> --kind all --copy-file copy.json --template title-top --background '#05070D,#0B1B33,#123A6B' --output-root <out>`
3. Check: `asc-screens --check iPhone17ProMax` and `asc-screens --check iPad13`.
