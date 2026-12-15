<p align="center">
  <img src="docs/icon.png" width="112" height="112" alt="91M Audio Check icon">
</p>

# 91M Audio Check

**Check a WAV or a set of Suno Studio stems before you start mixing on macOS.** See which track is silent, which one ends early and whether the samples in your import copies match the originals. All checks run locally.

[Build on Mac](#build-on-mac) · [Try a check](#try-a-check) · [Report a bug](https://github.com/msourish/91M-Audio-Check/issues/new?template=bug_report.yml) · [Suggest a feature](https://github.com/msourish/91M-Audio-Check/issues/new?template=feature_request.yml)

## What it catches

Imagine opening a session with 14 stems. One backing vocal is silent, the guitar has a shorter tail and a drum track peaks at full scale. You can spot all three before importing the set into DaVinci Resolve or another DAW.

| What you see | What to check |
| --- | --- |
| Mixed rates, formats or lengths | Compare the tracks with the session settings and intended tails. |
| Silent, full scale or non-finite samples | Look at the waveform and listen to that stem. A full-scale sample alone does not prove distortion. |
| Verified | Each copy passed a read-back check of the WAV format block and the SHA-256 digest of its audio data. |
| Reverified | The prepared files already match an existing set byte for byte. No duplicate folder was needed. |
| Review needed | Read the reason before proceeding. Incomplete downloads, unsupported structures and protected metadata can stop preparation. |

The meter reports **sample peaks in dBFS**. Loudness, true peaks and listening checks are separate steps.

## Build on Mac

Use macOS 13 or later with a current Apple developer toolchain, including Swift, `iconutil` and `/usr/bin/python3`. If the command line tools are missing, run `xcode-select --install` first. The project uses the Python standard library and Apple frameworks.

```sh
git clone https://github.com/msourish/91M-Audio-Check.git
cd 91M-Audio-Check
/bin/zsh build.zsh
open "build/91M Audio Check.app"
```

The script builds for your Mac’s architecture, generates the icon and signs the app locally. The ZIP in `build/` contains the same local build. It is not notarized. The app also uses the developer tools’ Python at runtime.

## Try a check

1. **Start with one WAV.** Drop it into the window or use **Choose export…**. A single WAV is inspected read-only. Open its report to see format, duration, sample peak and audio digest when supported.
2. **Choose a work folder.** The first launch uses `~/Music/91M Audio Check`. Use **Change watch folder…** in the menu bar to pick a dedicated folder on another drive.
3. **Add a new multitrack.** Save a complete Studio ZIP or numbered stem folder there while the app is watching. It waits for the download to settle. Existing exports are skipped at launch. Use **Choose export…** to check one manually.
4. **Review before importing.** For a supported set, look under `FOI Resolve/<export> - Resolve/` in the watch folder. If a different set already has that name, a numbered folder keeps both versions. Import the verified WAVs into your DAW. Keep the originals.

### What changes in a copy?

Preparation is limited to recognized Suno Studio multitracks with 2–128 numbered mono or stereo RIFF WAVs such as `01 Voice.wav` and `02 Keys.wav`. Supported formats include 16-, 24- and 32-bit integer PCM and 32-bit float. The limits are 2 GiB per stem and 12 GiB per set. A generic folder of WAVs is outside this automatic workflow.

For eligible sets, the app removes specific plain-text editor comments, software names and standalone AI labels that exactly match the rules in [prepare.py](prepare.py). This changes file metadata, so a whole-file hash can differ even when the audio matches. Original files stay untouched. Recognized content credentials, structured source declarations and immersive master metadata stop copy preparation.

The app does not authenticate C2PA signatures, detect or remove embedded audio watermarks, establish authorship or determine distribution eligibility. Keep accurate production records and use the original files for provenance checks.

## Privacy

The app runs without a service account, analytics or audio uploads. Recent history stores up to 12 checks locally, including paths, filenames, waveform summaries and digests, in `~/Library/Application Support/91M Audio Check/Recent.plist`. Right-click a check and choose **Remove from history** to remove its entry. Reports omit full source and destination paths but can still identify a project by name. Review them before sharing.

## Help build the next version

[Open an issue](https://github.com/msourish/91M-Audio-Check/issues/new/choose) with a workflow you want to improve, or fork the project and send a pull request. Audio engineers can help by describing a reproducible problem using made-up track names and generated audio. Please keep real sessions and private reports out of public issues.

- **Swift** · `Views.swift` and `Session.swift` handle the interface and check history. `Meter.swift` measures sample peaks and builds the waveform.
- **Python** · `watch.py` monitors downloads, `scan.py` inspects containers and `prepare.py` verifies import copies.
- **Tests** · After building, run `/bin/zsh test.zsh`. It exercises synthetic WAVs, the meter and a simulated multitrack download using the packaged app resources.

See [CONTRIBUTING.md](CONTRIBUTING.md) for starter ideas, test helpers and the submission checklist.

## License and branding

The code and documentation are available under the [MIT License](LICENSE). The 91M name, logo in `Brand.png` and branded icon in `docs/icon.png` are separate from the code license. Please use your own identity when distributing a renamed fork.
