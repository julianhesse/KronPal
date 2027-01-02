# KronPal

A planner for the Mac that puts your tasks, projects and calendar in one place.

- **Overview:** Your tasks and events side by side on a calendar, next to a list for today. Drag tasks onto the calendar to plan them, or reserve time for a whole project.
- **Projects:** Groups, subtasks, notes and deadlines. Everything without a project waits in the inbox.
- **Focus:** A timer for the task at hand, also in the menu bar and as picture in picture. The time you spend is logged and can be corrected.
- **Habits:** Tasks that come back after a while or on fixed days, without streaks.
- **Search:** Finds tasks by title, notes, tags and project (Command-K).
- **Apple Calendar and Reminders:** Can be connected separately, each only if you want to.
- **AI apps:** Can read and change your plan, if you allow it.

There is also an iPhone app with widgets and a Live Activity, and an Apple Watch app. They are not released yet, see [iPhone and Apple Watch](#iphone-and-apple-watch).

KronPal recommends planning at most 80% of your working hours. That is a hint and never stops you.

## Requirements

macOS 27.0 or later.

## Installing

1. Download the disk image from the [releases page](https://github.com/julianhesse/KronPal/releases) and open it.
2. Drag KronPal to the Applications folder and open it from there. AI apps can only be connected once it is there.

KronPal does not update itself. **KronPal > Check for Updates…** opens the releases page in your browser.

## Your data

Everything is stored on your Mac, in a SQLite database in this folder:

`~/Library/Containers/com.julianhesse.kronpal/Data/Library/Application Support/KronPal`

**Settings > Data** has what you need to get it out again:

- **Export** writes everything into one JSON file, and **Import** reads it back in. Importing replaces what is there, after a backup.
- **Open folder** keeps a readable copy in a folder you choose, as JSON, Markdown, CSV and calendar files.
- **Backups** are made every day KronPal runs. The last 30 are kept.
- **Recently deleted** brings back what you deleted in the last 30 days.

Events from Apple Calendar are not part of these files, as they belong to your calendar. The format is described in [Format.md](KronPal/Data/Format.md).

[PRIVACY.md](PRIVACY.md) says what is stored and what can leave your Mac.

## AI apps

KronPal has an MCP server for apps such as Claude. It is off until you turn it on under **Settings > AI**, where you also find what to paste into your AI app. It works while KronPal is open.

Connected apps can

- read your projects, tasks, tags and calendar, including deadlines, habits and logged time. Events only appear as busy time and notes stay hidden, unless you share them.
- add tasks, and schedule, move or unschedule existing ones. In the Edit menu these steps start with "AI:", and you can undo them until you close KronPal.

They cannot delete anything. What they read may be sent to the company behind the AI.

## iPhone and Apple Watch

Both need version 27.2 or later and can only be built from source so far.

- **iPhone:** Overview, Focus and Projects like on the Mac. Widgets for the Home Screen and the Lock Screen, and the timer in the Dynamic Island. Events from Apple Calendar can only be read, and the rhythm of a habit can only be changed on the Mac.
- **Apple Watch:** The timer, what is next and today's tasks, with two widgets for the watch face and the Smart Stack. Tasks from Apple Reminders show up there once you planned or changed them in KronPal.

iPhone and Apple Watch keep each other up to date. **The Mac does not sync with them yet.** To move your data, export it on one and import it on the other, which replaces what is there.

## Building and testing

You need Xcode 27. Open `KronPal.xcodeproj` and run the `KronPal` scheme. With the launch argument `--demo` it starts with made-up data and saves nothing. The `KronPal iPhone` and `KronPal Watch` schemes work the same way. Their demo leaves widgets and the Dynamic Island alone, unless you add `--widgets`. To run them on your own devices, choose your team under Signing & Capabilities.

```sh
./test.sh        # Quick tests, no windows
./test.sh all    # Also clicks, drags and scrolls in real windows, so leave the Mac alone meanwhile
./test.sh iphone # Tests of the iPhone app in a simulator
./release.sh     # Builds the signed disk image for a release, needs an Apple developer account
```

## License

[MIT](LICENSE)
