# Your KronPal data

KronPal keeps this folder up to date with a copy of everything you have in it. The copy only goes one way: KronPal does not read changes made here, and overwrites them.

| File | Content |
|---|---|
| `kronpal.json` | Everything, for moving to another app or back into KronPal (Settings > Data > Import) |
| `projects/*.md` | Each project as an outline with its tasks, their notes and tags, and the project's notes, also archived ones |
| `inbox.md` | Tasks and notes without a project |
| `time.csv` | Logged time, for spreadsheets |
| `plan.ics` | Planned tasks and time blocks, for calendar apps. Open tasks and time blocks of archived projects and groups are left out. |

Events from Apple Calendar are not included, as they belong to your calendar.

## kronpal.json

The file has `"format": "kronpal"`, a `"version"` (currently 2) and a list for each of the tables below. The order of a list is the order in the app. Empty fields are left out.

- **IDs** are UUIDs. You can leave them out for things nothing else refers to.
- **Exact times** are in UTC: `2026-12-25T09:30:00.000Z`
- **Days** have no time zone: `2026-12-25`. A deadline can have a local time: `2026-12-25T15:00:00`

### project

- `name` (required)
- `color`: a name such as `blue`, or `#rrggbb`
- `deadline`: a day
- `archived_at`: exact time, empty while the project is in use

### task_group

A section inside a project.

- `project_id`, `name` (required)
- `archived_at`: exact time, empty while the group is in use

### task

- `title` (required)
- `project_id`, `group_id`: empty for tasks in the inbox
- `parent_id`: the task this is a subtask of
- `estimate_minutes`: how long it should take, 30 if empty
- `planned_start`: exact time
- `planned_minutes`: length in the calendar, if it differs from the estimate
- `deadline`: a day, with or without a time
- `done`: true or false
- `last_touched`: exact time of the last change
- `reminder_key`: the ID of the linked reminder in Apple Reminders
- `notes`: plain text, with line breaks
- `important`: true or false
- `completed_at`: exact time it was done, empty for open tasks and those finished in early versions

### task_tag

A tag on a task. Upper and lower case do not matter, so each task has a name only once.

- `task_id`, `name` (required, up to 50 characters)

### event

Entries of KronPal's own calendar.

- `title`, `start` (exact time), `minutes` (required)
- `kind`: `event`, `travel` or `rest`
- `all_day`: true or false

### time_block

Time set aside for a project, without picking the tasks yet.

- `project_id`, `start` (exact time), `minutes` (required)
- `group_id`: empty for the whole project

### habit

Makes a task come back. At most one for each task.

- `task_id`, `since` (the day it was set up, required)
- `every` and `unit`: how long after the last time, such as 2 and `week`. The unit is `day`, `week`, `month` or `year`.
- `weekdays`: fixed days instead, such as `mon,thu`

### habit_entry

A day on which a habit was done. The task itself stays open.

- `task_id`, `day` (required)

### note

- `text` (required)
- `project_id`: empty for general notes

### time_entry

Time spent on a task. The timer splits work past midnight into two entries. Time added or changed by hand can go past midnight. It is listed on the day it started.

- `task_id`, `day`, `seconds` (required)
- `started_at`: exact time, empty for time logged by early versions
- `countdown_id`: groups the entries of one countdown of the timer. Empty for time added by hand.
- `edited`: true if it was added or changed by hand

### setting

`id` is the name of the setting, `value` is always text.

### dismissed_day

`id` is a day on which you chose to keep a full plan.

### hidden_reminder

`id` is the `reminder_key` of a reminder you deleted only in KronPal.

## The database

KronPal itself works with `kronpal.sqlite`, a normal SQLite database with the same tables and fields. Settings > Data shows where it is. Please only read it, or work on a copy. It also contains:

- `position`: the order, from low to high
- `deleted_at`: when a row was deleted. Its text is erased after 30 days. Backups keep it until they are deleted themselves.
- `stamps`: when and on which device each field was last changed, to combine changes from several devices. `notes@` with a device is the last change of the notes there that they contain.
- `reminder_list_id` in `task`: the reminder's list on this Mac
- `timer`: the running timer, with `task_id`, `step_id`, `planned_seconds`, `elapsed_seconds`, `running_since`, `away_since`, `device_id` and `countdown_id`. With a `countdown_id`, the time so far is the sum of its entries in `time_entry`, and `elapsed_seconds` can be out of date.
- `calendar_cache`: a copy of your events from Apple Calendar
- `event_detail`: more about those events, such as their location, notes and alerts
- `device_setting`: settings only for this Mac
- `pending_change`: rows not yet sent to other devices
