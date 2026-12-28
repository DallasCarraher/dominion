# Dominion

A coding agent for your Mac that works in orbs, each one a computer of its own.

The Mac client is in `apps/desktop`, and runs on scripted threads for now. `src/threads.ts` defines what the client needs from the agent, and `src/demo.ts` fakes it. The art, theme, logos and icons are in `design`.

## Run it

You need Node 22 or later, pnpm, Rust and the Xcode command line tools.

```sh
pnpm install
pnpm app      # the Mac app
pnpm dev      # the interface alone, in a browser
pnpm check    # types
```

`pnpm --filter @dominion/desktop tauri build` makes a release build. It is not signed yet.
