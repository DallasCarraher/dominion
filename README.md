# Dominion

A coding agent for your Mac and iPhone. Each thread works in an orb, a Linux container with its own copy of your code.

- `apps/agent` runs on your Mac. It talks to the model, runs the orbs and keeps the threads.
- `apps/apple` is the app for Mac, iPhone and iPad.
- `design` holds the art, theme, logos and icons.

## Start the agent

You need a Mac with Apple silicon, macOS 26 or later, Xcode, and an Anthropic API key.

```sh
brew install container
container system start

cd apps/agent
export ANTHROPIC_API_KEY=...
swift run dominion-agent ~/code/my-project
```

It prints an address and a code. The first thread also downloads the container image, about 1 GB. To use Docker instead, set `DOMINION_CONTAINER="docker container"`. To start orbs from another image, set `DOMINION_IMAGE`. The image needs `bash`, `git` and `timeout`.

## Open the app

```sh
brew install xcodegen
cd apps/apple
xcodegen generate
open Dominion.xcodeproj
```

Run the Dominion scheme on My Mac, and press Connect. The code is already filled in.

An iPhone needs to reach the Mac. With [Tailscale](https://tailscale.com) on both, start the agent with `--host` and your Mac's Tailscale address, then type that address with `:4242` and the code into the app. Without Tailscale, the code and your conversations cross the network unencrypted.

## What an orb can and cannot do

He starts from your last commit, so uncommitted changes stay behind. Inside the orb he can change, install and run anything without asking, and he can reach the internet and your local network. He cannot see your Mac's files, your Git remotes or your API key. Nothing enters your repository until you press Add branch to my repo, which adds a branch and leaves your files alone.

Orbs sleep when he stops working. To delete one, run `container rm dominion-<thread id>`. Threads are in `~/Library/Application Support/Dominion`.
