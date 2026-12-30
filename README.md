# Dominion

A coding agent for your Mac and iPhone. Each thread works in an orb, a Linux container with its own copy of your code.

- `apps/apple` is the app for Mac, iPhone and iPad.
- `apps/agent` runs on your Mac, inside the Mac app. It talks to the model, runs the orbs and keeps the threads.
- `design` holds the art, theme, logos and icons.

## Use it

You need a Mac with Apple silicon and macOS 26 or later, and an [Anthropic API key](https://platform.claude.com/settings/keys).

Open Dominion on the Mac and press Start on this Mac. It installs Apple's container tool, checks your key and asks which Git repositories he may copy. The first thread also downloads the container image, about 1 GB. The agent runs while Dominion is open, even with its window closed.

To use an iPhone, install [Tailscale](https://tailscale.com) on both, press the phone button on the Mac, and scan the code.

## Build it

You need Xcode.

```sh
brew install xcodegen
cd apps/apple
xcodegen generate
open Dominion.xcodeproj
```

The Mac app builds the agent and carries it inside.

## Run the agent without the app

```sh
cd apps/agent
export ANTHROPIC_API_KEY=...
swift run dominion-agent ~/code/my-project
```

It prints an address and a code. Install Apple's [container](https://github.com/apple/container) first, or use Docker with `DOMINION_CONTAINER="docker container"`. To start orbs from another image, set `DOMINION_IMAGE`. The image needs `bash`, `git` and `timeout`.

For an iPhone, add `--host` and your Mac's Tailscale address. Without Tailscale, the code and your conversations cross the network unencrypted.

## What an orb can and cannot do

He starts from your last commit, so uncommitted changes stay behind. Inside the orb he can change, install and run anything without asking, and he can reach the internet and your local network. He cannot see your Mac's files, your Git remotes or your API key. Nothing enters your repository until you press Add branch to my repo, which adds a branch and leaves your files alone.

Orbs sleep when he stops working. To delete one, run `container rm dominion-<thread id>`. Threads are in `~/Library/Application Support/Dominion`.
