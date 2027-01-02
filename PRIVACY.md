# Privacy

KronPal has no account, no ads and no tracking. It sends nothing to its developer. macOS does not even let it use the network, as it runs in a sandbox without that permission.

## What is stored on your Mac

- **What you enter:** projects, tasks, notes, tags, habits, logged time and settings.
- **Events from Apple Calendar**, if you connect it: a copy of about one year back and one year ahead, with details such as location, notes, links and alerts. It is removed when you disconnect the calendar.
- **Reminders from Apple Reminders**, if you connect it: title, deadline and whether they are done. When you disconnect it, those you planned or worked on stay as tasks.
- **Backups**, one for each day you use KronPal. The last 30 are kept, and up to 10 more from before an import. They do not contain events from Apple Calendar.

All of this is in KronPal's own folder: `~/Library/Containers/com.julianhesse.kronpal`. The files are not encrypted by KronPal itself.

The text of deleted items is erased after 30 days. Backups can contain it for longer, until they are replaced or you delete them.

## What can leave KronPal

Only what you turn on or do yourself:

| What | When | Where it goes |
|---|---|---|
| Events you add, change or delete | You connected Apple Calendar | Apple Calendar, which syncs them with your calendar account as usual |
| Completing or reopening a reminder | You connected Apple Reminders | Apple Reminders, which syncs it with your account as usual |
| Titles and times of tasks and events | You turned on notifications | The notifications of macOS on this Mac |
| A copy of your data, without events from Apple Calendar | You export it or choose an open folder | The place you pick. If a cloud service syncs that folder, it gets the files too. |
| Your plan | You allowed AI apps and connected one | That AI app, see below |
| The app and macOS version | You choose "Report a Problem…" | A GitHub page in your browser. Nothing is posted until you submit it there. |

"Check for Updates…" and links in your notes and events open in your browser. The website then sees your visit as usual.

Ideas for subtasks come from Apple Intelligence and are made on your Mac.

## AI apps

This is off at first. When you turn it on under Settings > AI and connect an app, it can ask KronPal for the following while KronPal is open:

- names, groups, deadlines and progress of your projects, and your tags
- title, estimate, deadline, tags, planned time, rhythm and logged time of your tasks, also of those from Apple Reminders
- your calendar with free and busy times. Event names only if you turn on "Share event names". Location, notes and links of events are never shared.
- which tasks have notes. The text only if you turn on "Share task notes". Notes of projects are never shared.

Archived projects are left out, except for finished tasks that are still on your calendar.

AI apps can also add tasks, and schedule, move or unschedule existing ones. They cannot delete anything.

The connection itself stays on your Mac, but the AI app may send what it reads to the company behind it. The privacy policy of that company applies there. While access is on, any app on your Mac that starts this connection can use it, so turn it off when you do not need it.

## iPhone and Apple Watch

The same applies to these apps, apart from the following:

- iPhone and Apple Watch send each other your whole plan, including the notes of tasks, through the connection that Apple provides between them. Of calendar events, the watch only gets the titles and times from yesterday to the coming week, not their notes, links or guests.
- Widgets and the timer in the Dynamic Island read a copy of your plan without notes, which stays on the device. Titles can be visible on the Lock Screen.
- Nothing goes to the Mac or from there, unless you export and import a file.
- Deleting the app removes its data from that device. The other one keeps its copy until you delete the app there as well.

## Your control

- Turn off Apple Calendar, Apple Reminders, notifications and AI apps in KronPal's settings at any time. Access to the calendar and reminders can also be taken away in System Settings.
- To remove everything, quit KronPal and delete the folder above. Files you exported and the open folder stay where you put them.
