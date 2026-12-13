---
name: add
description: Add or change things in Apple Calendar, Apple Reminders or a 3PO project task from anything the human types, pastes or screenshots - appointments, bookings, deadlines, to-dos - including moving, editing, completing, deleting and undoing. Use for "add ...", "remind me to ...", "put ... in my calendar", "move ... to Friday", "tick off ...", "undo that".
---

# Add or change Calendar, Reminders and tasks

Follow the [3PO operating contract](../../references/3po-contract.md).

The human asking is the permission: do it, then report. Don't ask "shall I?" for a clear request.

## Add

1. **Pull out every item.** One message, email or screenshot can hold several: what, date, time, end, place, useful notes. For a screenshot or pasted message, work out relative dates ("tomorrow") from the message's own date. If that date can't be known, ask.
2. **Pick where each goes.**
   - **Calendar event:** something that happens at a time or on a day (appointment, lesson, booking, trip).
   - **Reminder:** something the human has to do by a date (pay, renew, reply, buy, return).
   - **Project task:** work that belongs to a 3PO project, when the human names one or it clearly fits one (`read_life_items` with identifying words to find it). Tasks are separate from Reminders.
   If it could be either an event or a reminder, pick the more natural one and say so.
3. **Read their defaults.** `read_instructions` with `assistant` and `reminders`; their learned guidance often says which calendar or list suits what (for example life admin in one calendar, work in another).
4. **Choose rather than ask** (3PO's tools work the same way). No time: an all-day event, or a reminder due that day with no time. A start with no end: one hour, or the obvious length. Calendar or list: the one the guidance points to, passed as its issued ID from `read_calendar` or `read_reminders`; null only when no guidance applies, which means the default. Say in a short clause what you chose. Ask only for an appointment with no date at all, or when two existing items could be the one meant.
5. **Check for a duplicate.** `read_calendar` from the day before to the day after, and `read_reminders`. If the same thing already exists, don't add it again: say so, or update it if that is what they meant. Also notice a related item (a reminder to book the thing being added) and offer to update it.
6. **Save** each item with its own fresh `requestID`, one call at a time: `change_calendar` or `change_reminder` with `operation: "create"`, or `create_life_items` for tasks. Timed values are ISO 8601 with the offset, for example `2026-03-05T13:00:00+00:00`; all-day dates are `YYYY-MM-DD` with an exclusive end. Fill only fields set from the request or a stated default; leave the rest null, including `options` (when `options` is used, every field inside it must be present, null where unchanged).

## Change, complete, delete

1. **Find the exact item.** `read_calendar` over the likely range, `read_reminders`, or `read_life_items`. Never pick by title alone when two match; ask which.
2. `read_item_details` for an event or reminder, so notes, alerts and repeats survive.
3. **Change only what was asked.** Repeating events need a scope: `occurrence` or `futureEvents`; repeating reminders use `reminderSeries`. Ask when the scope is unclear.
4. **Deletes** of events have no Undo: ask once before deleting an event or a whole repeating series. Completing a reminder is not deleting it.

## Report

One line per item: what, when, where it went (calendar, list or project), and anything you chose. Only `completed` with `verified: true` counts as saved. If a save timed out or is unclear, check it with `action_status` using the same `requestID`; never send it again with a new ID.

## Undo

`undo_apple_change` reverses the latest 3PO edit or reminder completion in Calendar or Reminders (not creations, deletions or series changes). `undo_life_edit` reverses the latest project edit. If "latest" is unclear, or the change isn't covered, say so and offer a specific fix instead, such as deleting the event you just created.
