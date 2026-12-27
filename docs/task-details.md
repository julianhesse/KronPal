# Notes, tags and other task details

Status: built on 27 December 2026. Astra (GPT-6.3) reviewed the plan and then the code. The findings of both reviews are worked in.

## Goal

Keep what belongs to a task with the task, and find it again. A title alone cannot hold the address, the link or the reason, and projects cannot say "all errands" or "everything I wait for".

## What is included

| # | Feature | Why |
|---|---|---|
| 1 | **Notes** on a task, with links that open | Asked for. Also feature 10 of the [audit](audit-2026-12-25.md). |
| 2 | **Tags** on a task | Asked for. Groups tasks across projects. |
| 3 | **Search** across everything | Notes and tags are of little use if you cannot find them. Today only the open project can be searched, and only by title. Audit feature 8. |
| 4 | **Important** mark | Deadline and length say nothing about what matters. One mark, no levels. |
| 5 | **When a task was done** | Never stored so far and impossible to rebuild later. The audit advises to start recording it. |
| 6 | **Duplicate** a task with its subtasks | Notes, tags and steps make a task worth reusing. |

## Behavior

### Notes

| Topic | Behavior |
|---|---|
| Text | Plain text with line breaks. No formatting, so it stays portable. |
| Where to edit | On the line below the title, in the task card, in the rows of projects and the inbox, and in Focus below the current task |
| Selected task | Its row shows the notes and all tags |
| Links | Web and mail addresses are underlined and can be clicked, also in the notes of a project. While editing they are listed below the field in the card and in Focus. Nothing is loaded from them. |
| In lists | A small icon says that there are notes |
| Escape in the field | Leaves the field first, in a row to the title. A second Escape does what it always did: it drops changes to an existing task and keeps a new one. This is one step more than for a title, as text takes longer to write than a title. |
| No title yet | A new task with notes but no title is called "Untitled task", so closing the popover never throws them away. The title says nothing about the notes, as AI apps can always see titles. |
| Changed elsewhere meanwhile | If the notes also changed outside the open editor, or on two devices at the same time, both versions are kept below each other, without repeating paragraphs they share |
| Focus | The text belongs to the task it was typed for, even if another one starts meanwhile |
| Apple Reminders | Notes stay in KronPal, in both directions. Title and deadline remain locked as before. |

### Editing in a row

The same in projects and in the inbox. One click selects a task, a double click or Return edits it.

| Topic | Behavior |
|---|---|
| Lines | Title, notes and tags, in this order, as in the card |
| Shift-Return | Goes on in the next line, and from the tags back to the title |
| Return | In the title it saves and starts the next task. In the notes it is a line break. In the tags it adds the tag, or does the same as in the title if nothing was typed. |
| Escape | Leaves notes and tags for the title. There it drops changes to a task, and keeps a new one that has a name. A reminder has no title to go to, so what was typed is kept. |
| Tab | Indents from the title. A new task in the inbox goes below the one it was started from. In notes and tags it goes to the next line, Shift-Tab to the one before. |
| Pills | One for time, deadline and repeat, which shows only what is set. Then estimate, project, important and focus. |
| New task in the inbox | Is typed on top and moves to where the sorting puts it when it is finished |
| Apple Reminders | The title cannot be changed, so typing starts in the notes |

### Tags

| Topic | Behavior |
|---|---|
| Name | Any text up to 50 characters, spaces allowed. A leading `#`, commas and line breaks are removed. |
| Same tag | Upper and lower case do not matter, and neither does how an accented letter is encoded. The spelling that is already in use wins. |
| Adding | Type and press Return or comma, or pick one of the suggestions. Text still in the field when the popover closes counts as a tag. |
| In lists | Shown next to the title as `#tag`, if there is room. The title always comes first. |
| Subtasks | Do not inherit tags. Search shows the task they belong to. |
| Rename and remove everywhere | From the list of tags in Search, as one step to undo. Includes archived tasks, or the old tag would come back with them. It does not count as working on the tasks, so "untouched for three weeks" stays right. |
| Unused tags | Disappear on their own, as a tag only exists on tasks |

### Search

- A new screen in the sidebar between Focus and Inbox, also with Command-K.
- Looks through titles, notes, tags and project names. All words have to occur, in any order. A word with `#` only matches tags.
- Without text it lists all tags with the number of open tasks. Clicking one shows its tasks. Tag and text can be combined.
- Sorted by best match, or like the inbox: by project, newest, importance, time, deadline, last change or length, with the same sections. The choice is kept.
- Open tasks first, finished ones behind a line as in the inbox. Tasks ticked off here keep their place for a moment, as elsewhere.
- Rows open the usual popover. "Show in project" goes to where the task is.
- The search inside a project follows the same rules, plus group names as before.
- Tasks in archived projects and groups are left out, and so are tags that only they have. The archived project itself still shows their notes and tags.

### Important

- A star in the card, in the row of a selected task and in the menus. Rows show it in front of the title.
- The inbox can be sorted by "Important first".
- "Today is filling up" suggests moving other tasks first. "Anytime today" shows important ones before the rest, after those that are due.
- It is only a hint. It never blocks or moves anything.

### Done and duplicate

- Completing a task stores the time, and reopening removes it. Reminders finished in Apple's app bring their own time. The popover shows it.
- Tasks that were finished before have no time. Habits have their own record and do not use this.
- In a project, a copy lies right below the original. The inbox sorts it like any other task. It comes with subtasks, notes, tags, estimate, deadline and importance. The copy is open, without a planned time, habit, logged time or link to Apple Reminders.

### AI access

- `create_tasks` accepts `notes`, `tags` and `important`. `list_tasks` returns tags and importance, and can filter by `tag`. `list_projects` lists the tags in use, so that the AI does not invent similar ones.
- Notes are more private than titles. They are only shared if the new setting "Share task notes" is on, which is off at first. Without it the AI only learns that there are notes, and its search does not look into them.
- Every answer that contains a task leaves its notes out by default, also after creating or scheduling one. Tags of a task that is still being typed are left out too.
- Even with the setting on, `list_tasks` only returns them with `include_notes`, to keep answers short.

## Data

| Place | Change |
|---|---|
| `task` | New fields `notes`, `important` and `completed_at` |
| `task_tag` | New table with `task_id` and `name`. The ID is made from the task ID and the tag, without the difference between upper and lower case. |

- **Tags are rows, not one field.** Changes are merged per field, so with one field two devices that each add a tag would lose one of them. In memory a task simply has a list of tags. It is split into rows like the groups of a project.
- **Notes remember which edits they contain**, as one stamp per device next to the other stamps. So text written after reading the other version replaces it, and text written at the same time is added to it. For all other fields the latest change wins.
- **Existing databases get the new fields when they are opened.** `CREATE TABLE IF NOT EXISTS` does not add fields to a table that exists, so missing ones are added with `ALTER TABLE`, all of it or nothing.
- **The version of the database and of `kronpal.json` goes up to 2.** An older app would treat a reminder with notes as an unused copy and delete it with its list, and would drop notes when importing. Now it refuses instead. Files of version 1 can still be read. Before the first change, a copy of the old database is put into the Backups folder, so there is a way back.
- **Old `journal.json` files** have none of this, so reading them must not require the new fields. The same goes for the saved AI settings: a new switch in there must not reset them.
- **Reminders** that were only imported are not synced and disappear with their list. One with notes, tags or the mark is no longer just a copy and stays. Such a change only marks the fields it touches as changed. So far, adding a subtask to a reminder marked all of them, which could override an edit from another device.
- **Deleted tasks** take their tags along and get them back when restored. Their notes and tag names are erased after 30 days like titles, checked once a day, also if a device that was offline sends them again. Backups are separate copies and keep them for as long as the backup exists.
- **Undo** compares tags one by one, so taking back an edit keeps tags that were added since. Undoing "New Task" leaves a task alone that got notes, tags or the mark elsewhere since.
- `completed_at` belongs to `done`: undo takes back both, both are always saved with the same stamp, and it is ignored for a task that is open.
- **Export**: `kronpal.json` has the new fields and table. The Markdown outlines list tags with the other details and show notes as a quote below the task. `plan.ics` has notes as the description. `Format.md` describes all of it. Importing checks that each tag has a name of at most 50 characters and that its task is in the file. The ID of a tag is always made anew.
- **Before an import**, open editors are saved, so the backup made at that moment has everything. Undo and delete also save open notes first, as they could take the task away.

## Steps

1. Model, database, export and `Format.md`, with tests for upgrading an existing file, old journals, merging, restoring and undo
2. Search, renaming tags, duplicate, planning and inbox order in the store, with tests
3. Popover, rows, outline, Focus and the Search screen
4. AI access, with tests for what stays private
5. Full test run, and a look at the screens

## Depends on

**Sending changes between devices** does not exist yet. The database can merge them, and this plan keeps that right for the new data, but nothing transports them so far. Importing a file still replaces everything.

## Not included

- **Tags typed as `#tag` in a title.** "Fix issue #12" would lose a part of its name.
- **Colors for tags.** Colors already stand for projects.
- **Notes from Apple Reminders.** Needs a rule for changes on both sides first.
- **Attachments.** They need file storage and sync of their own.
- **Changing existing tasks through AI**, dependencies between tasks, several levels of priority, turning a project note into a task, and saved searches. Each can follow later.
