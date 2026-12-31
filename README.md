# Dominion

A coding agent for your Mac and iPhone. Each thread works in an orb, a Linux container with its own copy of your code.

- `apps/apple` is the app for Mac, iPhone and iPad.
- `apps/agent` runs on your Mac, inside the Mac app. It talks to the model, runs the orbs and keeps the threads.
- `design` holds the art, theme, logos and icons.

## Use it

You need a Mac with Apple silicon and macOS 26 or later, and at least one account for the models. You pay its company directly.

| Account | Models | How it connects |
|---|---|---|
| Claude plan | Claude | Your own [Claude Code](https://code.claude.com/docs/en/setup) on the Mac, signed in with `claude auth login` |
| ChatGPT plan | GPT | You approve Dominion on OpenAI's page |
| [Anthropic API key](https://platform.claude.com/settings/keys) | Claude | Paste the key |
| [OpenAI API key](https://platform.openai.com/api-keys) | GPT | Paste the key |
| [OpenRouter](https://openrouter.ai) | Both | You approve Dominion on OpenRouter's page, or paste a key |

Open Dominion on the Mac and press Start on this Mac. It installs Apple's container tool, connects your account and asks which Git repositories he may copy. The first thread also downloads the container image, about 1 GB. The agent runs while Dominion is open, even with its window closed.

To use an iPhone, install [Tailscale](https://tailscale.com) on both, press the phone button on the Mac, and scan the code. You can connect more accounts from either device, under Connections. Keys and sign-ins stay on the Mac. Each new thread chooses its project, model and account.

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
export ANTHROPIC_API_KEY=... # or OPENAI_API_KEY or OPENROUTER_API_KEY
swift run dominion-agent ~/code/my-project
```

It also uses Claude Code if that is signed in with a plan. It prints an address and a code. Install Apple's [container](https://github.com/apple/container) first, or use Docker with `DOMINION_CONTAINER="docker container"`. To start orbs from another image, set `DOMINION_IMAGE`. The image needs `bash`, `git` and `timeout`.

For an iPhone, add `--host` and your Mac's Tailscale address. Without Tailscale, the code and your conversations cross the network unencrypted.

## What an orb can and cannot do

He starts from your last commit, so uncommitted changes stay behind. Inside the orb he can change, install and run anything without asking, and he can reach the internet and your local network. He cannot see your Mac's files, your Git remotes or your keys. He does get the files you attach to a message, in `/attachments`.

Ship asks him to commit, rebase onto `origin/HEAD`, run the tests and push to the default branch. The orb itself cannot reach your remote. The agent fetches and pushes for him with your Mac's own Git login, pushes only after you press Ship, and never forces. Your checkout stays as it is. If a project has no `origin`, Ship adds his branch to the repository on your Mac.

With a Claude plan, Claude Code runs on your Mac with its own tools turned off, so it too can only act inside the orb.

Orbs sleep when he stops working. To delete one, run `container rm dominion-<thread id>`. Threads are in `~/Library/Application Support/Dominion`.
