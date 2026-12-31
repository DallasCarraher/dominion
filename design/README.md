# Dominion design assets

Use `art/` in the product. The app shows only `night` and `wizard.png`. The large poses are kept for places with room for them, such as a widget or the website. `originals/` holds the largest version of each drawing, for new crops and for redrawing.

| File | Use it for |
|---|---|
| `wizard.png` | The small wizard in threads: eleven 48 pixel frames for standing, two steps, Needs you, Done, Stuck, Orb lost and Asleep, then standing, Needs you and Stuck with his eyes shut. Show it at 48 points or a multiple, without smoothing |
| `night` | Login screen and the top of the website |
| `orb` | Explaining what an orb is: website, docs |
| `wake` | Waking, and an empty new thread |
| `walk` | Working. Also the reference to give an image model for a new pose |
| `ask` | Needs you |
| `stuck` | Stuck: something is in his way, and the orb is fine |
| `lost` | Only when the machine broke and cannot be restarted |
| `bow` | Done |
| `done`, `present`, `rest`, `thumbs` | Spare poses, for illustrations such as changelog entries. Not a status |
| `sleep` | Asleep |

Six originals (`ask`, `done`, `sleep`, `wake`, `orb`, `night`) predate the gray hat, brown gloves and glowing eyes. Do not give them to an image model. Their finished files in `art/` are correct.

`theme.css` is the shadcn/ui theme for Tailwind 4, for a web version. The app keeps the same values in `apps/apple/Dominion/Theme.swift`.

`thread-icons.js` (an ES module) and `thread-icons.css` are the sidebar orb. Add `CLIP` to the page once, then call `setOrb(element, status, n, previousStatus)` whenever a status changes. `n` is the thread's position, which keeps neighboring orbs out of step. The CSS needs `--k: 1` on `:root`; a larger number slows the motion down. The statuses are `waking`, `working`, `asks` (Needs you), `stuck`, `lost`, `done` and `asleep`.

`logos/app-icon.svg` is the Mac app icon. `logos/logo.svg` is the hat and orb with the name, and `logos/mark.svg` is the hat and orb alone. Both are for dark backgrounds, because the face is see-through. On light backgrounds use `logo-on-light.svg` and `mark-on-light.svg`, where the face is filled in. The name is outlined from Young Serif, from Google Fonts.

Rules for the logo, color, type, motion and the wizard are in the [style guide](https://ampcode.com/artifacts/dominion-style-guide-18e7daea-cd96-4c9e-9307-eed8f13f55c9). The [mockups](https://ampcode.com/artifacts/dominion-mockups-40a7a274-e53f-49ba-ac5c-7f100b94010e) show an earlier look with square corners.
