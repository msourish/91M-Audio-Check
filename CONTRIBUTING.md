# Contributing to 91M Audio Check

Found a WAV that behaves unexpectedly? Have an idea for a faster stem check? [Search the issues](https://github.com/msourish/91M-Audio-Check/issues) and join a discussion or [open an issue](https://github.com/msourish/91M-Audio-Check/issues/new/choose). For a larger change, describe the workflow first so others can help shape it.

## A first contribution

- **WAV parsing** — Add a case in `tests/test_scan.py` for a numbered stem with accented characters and an uppercase `.WAV` extension.
- **Metering** — Use the `wav` helper in `tests/test_meter.swift` to put a single peak in the last frame of one channel. Check that the meter catches it.
- **Accessibility** — Try the file list in `Views.swift` with VoiceOver. Improve one label so someone can hear the check result without relying on colour.

## Build and test

Fork the repository, clone your fork and create a branch for one change. From the project root on macOS, run both commands in order.

```sh
/bin/zsh build.zsh
/bin/zsh test.zsh
```

For a stem preparation bug, use `makewave()` and `Prepare.project()` in `tests/test_prepare.py`. The helper writes a temporary set of three generated stems. Pass `zip=True` to exercise archive handling. Change one detail at a time, reproduce the failure, then verify the fix. Check that originals stay byte-for-byte intact and that prepared copies retain the same audio samples.

For interface changes, describe the steps you tried and what appeared on screen. Open a pull request against the default branch with the result of each check and any tests you skipped.

## Keep studio work private

Issues, pull requests and commit history are public. Use synthetic data and generic filenames. Leave out personal identifiers, local paths, tokens, recordings, unreleased audio, presets, screenshots and unredacted reports. Share only the relevant error text after removing private details. Check your staged diff and commit email before pushing.
