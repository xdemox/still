# Still for Mac

A local meeting recorder for Apple silicon Macs running macOS 26 or later.

## Features

- Record your microphone, Mac audio, or both. Mute and unmute your microphone during recording while Mac audio continues.
- Transcribe recordings on your Mac with Parakeet TDT v3.
- Search meetings and jump to timestamped passages. Press ⌘F to search inside a transcript.
- Drag the playback bar, pause, or skip 15 seconds. The bar shows when each audio source has speech.
- Add notes, review actions, and mark important moments.
- Draft a meeting summary, decisions, and action items on your Mac with Apple Intelligence. Open a suggested item’s transcript passage before you keep it.
- Regenerate a transcript from saved audio. Still backs up the previous version and keeps notes and actions.
- Copy meeting notes and transcripts as text or Markdown, or export them to files.
- Filter meetings by date, topic, or speaker label.
- Use a compact side panel or expand it into the Meetings view.
- Choose a day or night theme, or follow your Mac’s appearance.

## Privacy

Audio and transcripts stay on your Mac. The app runs in the macOS sandbox without network permissions. Tell participants before recording.

## Build

You need Xcode with Swift 6.2 or later. Follow the [build and test instructions](BUILD.md).

This is an early version. Search uses keyword matching, highlights select transcript passages, and speaker labels use audio sources or names you assign. Scheduled recording requires Still to stay open and your Mac to stay awake.

See the [release checklist](RELEASE.md) for distribution requirements.

## License

[MIT](LICENSE). Third-party components have [their own notices](ThirdParty/README.md).
