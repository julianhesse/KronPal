# Habits

How tasks that come back work, such as cleaning, the dentist or checkups.

## Goal

See at a glance how urgent each habit is and how regularly you keep it up.

## Agreed

- **Rhythm:** A task can repeat in one of two ways:
  - **After a while**, such as every 7 days or every 6 months, counted from the last time you did it. Suits cleaning and checkups.
  - **On fixed days**, such as every Monday, or Monday and Thursday. Doing it late does not move the next day.
- **Checking off:** Records the date and leads to the next time. The task stays open.
- **Health:** Full right after you did it, empty when it is due again. Habits with low health appear under "Needs attention".
- **Consistency:** "8 of the last 10 on time" instead of a streak, because one missed day would reset a streak. The [audit](audit-2026-12-25.md) also advises against streaks.
- **No habits page:** Habits show up in their projects or the inbox, and under "Needs attention".
- **Own branch:** Habits change the stored data, so they are separate from the scheduling work in #17.

## Details

### Behavior

| Topic | Behavior |
|---|---|
| Setting it up | "Repeat" in the task popover: either a number and days, weeks, months or years, or a choice of weekdays |
| Health | Time left until due, as a share of the rhythm. After 3 of 7 days it is 57%. With fixed days, the rhythm is the time between the last and the next one, or since you did it if that was later. |
| Never done | Counts from the day the rhythm was set |
| Needs attention | From 20% health. Not while the habit is planned for today or later. |
| "Untouched for 3 weeks" | Does not apply to habits, or a yearly checkup would always be listed |
| Which fixed day counts | Checking off counts for the last fixed day if that is still open, otherwise for the next one. So a missed Monday can be made up on Wednesday, and Sunday can count for Monday. |
| Missed fixed days | Stay due until the next fixed day, then count as missed. They do not pile up. |
| On time | Done by the due day, plus a tenth of the rhythm, rounded down. A weekly habit gets no extra day, a monthly one gets 2 or 3. Fixed days get no extra time. |
| Consistency | Shown from the third time on. Counts at most the last 10. |
| Doing it early | Fine. It restarts the rhythm, or counts for the next fixed day. |
| Forgot to check off | The date can be changed to an earlier day |
| Planned time | Removed when checked off. The next time is planned by hand, by dragging it from the panel. |
| Checking off by mistake | The circle stays checked for the rest of the day. Clicking it again takes it back. |
| New rhythm | Nothing before the day it was set counts as late or missed. It is due on that day at the earliest. |
| Deadline | Habits have none, as the rhythm says when they are due |
| Subtasks | Open again when the habit restarts. They cannot repeat on their own. |
| Focus | Checking off ends the timer as usual. Logged time stays. |
| Project progress | Habits do not count towards "4 of 11 done". Otherwise a project with a habit could never be finished. |
| "Anytime today" | Leaves habits out, as they show up under "Needs attention" when it is time |
| Numbers in the sidebar | Count a habit only while its health is low |
| Tasks from Apple Reminders | Cannot repeat at first. Reminders has its own repeats, and the two would conflict. |

Health is only a hint. It never blocks or moves anything.

### Look

- The health is a small bar in the task row, green, then yellow, then red. The ring around the circle is already used for subtasks in #17.
- The row also says it in words, such as "Due in 2 days" or "3 days late", so color is not the only signal.
- The task popover shows the last times, the consistency and the rhythm. The last day can be corrected there.

### Data

KronPal does not store when a task was completed, so this needs two new tables:

| Table | Fields | Notes |
|---|---|---|
| `habit` | `task_id`, `every`, `unit`, `weekdays`, `since` | The rhythm, with either `every` and `unit` or `weekdays`. One per task, with an ID made from the task ID. |
| `habit_entry` | `task_id`, `day` | One per time done. The ID is made from task and day, so checking off on two devices counts once. |

- Separate tables work like `time_block` in #17: older versions ignore them, and existing files need no conversion.
- In an older version a habit looks like a normal task. Checking it off there completes it.
- `day` is a calendar day without a time zone, so it stays the same when you travel.
- Both tables need sync, backups, export, import, restoring deleted items, undo and a description in `Format.md`.
- Health and consistency are calculated and not stored.

## Not included

Reminders for habits without a planned time, several times a day, fixed dates in a month such as every 1st, and automatic planning.
