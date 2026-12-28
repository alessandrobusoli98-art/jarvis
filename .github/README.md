# Jarvis

English · [Italiano, full documentation](../README.md)

**A voice assistant for macOS built on Claude Code. Speak, and parallel agents do the work.**

![The reactor listens, splits a request into three agents and asks for confirmation](../docs/jarvis.gif)

*Animation rendered from the app's own interface, with a sample conversation.*

Dictate several tasks in a row. Jarvis repeats them back in one line, starts a separate `claude -p` agent for each, and shows them as spheres orbiting the reactor. When they finish, a verifier agent checks the results and a report opens with files, open points and a link to resume each session in Terminal.

**Jarvis speaks and understands Italian.** The interface and prompts are in Italian too. Adapting it to another language is a good first contribution.

## What it does

- **Uses your Claude Code login:** the brain is a persistent `claude -p` session, with the memory, connectors and skills you already set up.
- **On-device speech recognition:** Apple's recogniser follows you live, then Whisper large-v3-turbo rewrites the final text on the GPU.
- **Interruptible only by you:** a local voiceprint (ECAPA-TDNN in Core ML) lets your voice stop Jarvis, while the TV and other people don't.
- **Spoken confirmations:** sending mail, deleting important files and spending money need a yes. Silence counts as no.
- **Sees and uses the screen:** it reads and operates apps through accessibility, using components from [Freefall](https://github.com/walidboulanouar/freefall). Press Esc twice to stop it.
- **Instant commands:** scrolling, tabs, keys and opening apps run locally, without calling Claude.
- **Stays out of the way:** it stops listening during calls, and while music plays it listens only after ⇧⌥Space.

## Requirements

- macOS 14 or later. macOS 26 enables the newer Apple recogniser.
- Xcode, [XcodeGen](https://github.com/yonaskolb/XcodeGen) and an Apple developer certificate
- [Claude Code](https://claude.com/claude-code), installed and signed in
- Optional: an ElevenLabs or Fish Audio key for a neural voice, and `whisper-cpp` for local Whisper

## Build

```bash
git clone --recurse-submodules https://github.com/alessandrobusoli98-art/jarvis.git
cd jarvis
```

The project is signed with the author's team. Replace `57T4QPB58Z` with your own team ID in `project.yml`, `Shared/StatoJarvis.swift`, `Resources/Jarvis.entitlements` and `Widget/JarvisWidget.entitlements`, then:

```bash
brew install xcodegen
./scripts/build.sh        # builds, then installs into /Applications
open -a /Applications/Jarvis.app
```

Say "sveglia Jarvis" to wake it. To use the built-in macOS voice, set `"ttsProvider": "system"` in `~/.jarvis/config.json`. Whisper, voiceprint, permissions and every setting are described in the [Italian documentation](../README.md).

## Before you run it

Jarvis can run commands, edit files and control apps on your Mac. The rules that decide what needs a confirmation are in [`hooks/approve.py`](../hooks/approve.py): read them first. If you tell Jarvis not to ask for a request, it approves that request's actions itself, except mail and messages. Speech recognition runs on the Mac when Apple's recogniser supports it for your language; your requests go to Claude, and spoken replies go to the voice provider you choose.

## License

[MIT](../LICENSE). An independent project, not affiliated with Anthropic, Apple or Marvel.
