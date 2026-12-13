---
name: weekly-brief
description: Give a weekly brief from 3PO - a look back at the past seven days (what happened, what slipped) and the week ahead (commitments day by day, deadlines, free time and the few priorities that matter). Use for "weekly brief", "plan my week", "how did my week go", Sunday or Monday planning. Use daily-brief for one day and monthly-brief for a month.
---

# Weekly brief

Follow the [3PO operating contract](../../references/3po-contract.md).

Read only; a plan is a proposal until the human asks for changes.

## Gather

1. **The weeks.** The week ahead is the next seven days from today, or the week the human names. The week behind is the seven days before it.
2. **Their rules.** `read_instructions` with target `brief`: its tone and any fixed lines (such as an email and WhatsApp status line) apply to this brief too. `projects` says how they plan work.
3. **Calendar.** One `read_calendar` covering both weeks (14 days, end exclusive).
4. **Due and overdue.** `read_reminders`: overdue, and due in the week ahead. One `read_life_items` overview (see the contract): the projects, and their tasks due in the window.
5. **What needs them.** `read_attention` and `read_review_inbox` for open follow-ups and Review items.
6. **Priorities.** When the week's focus is not obvious from deadlines, `read_context_page` for the relevant project, or with `query` "priorities and goals" for the human's current aims.

## Write

Skip any section with nothing in it.

- **One line** on the week: its shape and the main thing.
- **Last week:** three to five bullets: what happened, what was done, what slipped (still-overdue reminders and tasks). Count something as done only when it is recorded: a completed project task, a verified 3PO change, or mail already read in this conversation. A passed date or an event in the calendar is not proof.
- **The week ahead:** one line per day (Mon 15: ...). Group routine items ("2 lessons"); name the busiest and the freest days and the useful free blocks.
- **Deadlines:** dated items in the window with days left.
- **Priorities:** the three things that matter most this week, each with a short reason from deadlines or the human's stated priorities.
- **Watch out:** clashes, travel, back-to-back days, a growing overdue pile.
- **Email and WhatsApp:** one line, as the Brief instructions ask, including gaps.

No hourly timetable unless asked. Keep proposed work blocks visibly separate from existing events. Link items about the same thing across sources, as in the daily brief.

## After

Offer at most two next steps, such as blocking time for a priority or re-dating overdue reminders. Change things only when the human asks, using the add method or the projects method.
