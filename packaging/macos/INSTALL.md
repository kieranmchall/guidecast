# Guidecast Nightly for Apple silicon

Download the DMG from the [nightly prerelease](https://github.com/kieranmchall/guidecast/releases/tag/nightly). Compare the SHA-256 printed by `shasum -a 256 <downloaded-file>` with the release notes before opening it.

1. Use an Apple silicon Mac running macOS 15 or newer. Install [Homebrew](https://brew.sh) and run `brew install mpv` in Terminal. The test build uses Homebrew's libmpv at runtime. It does not bundle mpv or require Flutter or Xcode to run.
2. Open the disk image, drag Guidecast Nightly into Applications and eject the image. Quit any older nightly before replacing it.
3. This build is ad hoc signed and has no Apple notarisation. macOS may block it. Review [Apple's guidance](https://support.apple.com/en-gb/102445) before deciding whether to open a verified download. Leave system security settings enabled.
4. Sign in with your own provider. The nightly uses the Guidecast application support directory, separate from Guidecast Fresh. A changed signature can cause a new Keychain prompt after an update.

This rolling test build comes from the commit that passed the scheduled checks. It is not a release candidate or a claim of real-provider, hardware or upgrade verification. Synthetic checks do not use a real account.
