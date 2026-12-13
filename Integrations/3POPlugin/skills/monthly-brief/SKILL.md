---
name: monthly-brief
description: Give a monthly brief from 3PO - the month ahead week by week (big dates, deadlines, trips, busy weeks, project milestones) plus things to sort and a short look back at the past month. Use for "monthly brief", "what's coming up this month", "plan January", end-of-month reviews. Use weekly-brief for the next seven days.
---

# Monthly brief

Follow the [3PO operating contract](../../references/3po-contract.md).

Read only; propose changes, make them only when asked.

## Gather

1. **The month.** The next 30 days from today, or the calendar month the human names. The look back is the 30 days (or month) before.
2. **Their rules.** `read_instructions` with target `brief`.
3. **Calendar.** `read_calendar` for the month ahead and, separately, the month behind (each at most 90 days, end exclusive).
4. **Due.** `read_reminders`: dated ones inside the month, and overdue ones. `read_life_items` with `unfinished: true`, `dueBefore` the month's last day, blank `query`, plus the blank-query overview for project milestones.
5. **Dates in mail.** `read_attention`: email follow-ups with future dates inside the month. Check each against the calendar and reminders.
6. **Bookings.** When the human asks about travel or events, or the month clearly has some, `search_mail` over the last 60 days on inbox with terms such as `booking`, `confirmation`, `tickets`, `reservation`, then `read_email` for ones dated inside the month that are not in the calendar.

## Write

Skip any section with nothing in it.

- **One line** on the month: its shape and its biggest date.
- **Week by week:** for each week, the notable things only. Group recurring and routine items ("6 lectures, 2 lessons") and call out the busiest week.
- **Key dates and deadlines:** date, what, days left.
- **Projects:** milestones and deadlines falling in the month, with their project.
- **To sort:** dates found in mail but missing from the calendar, overdue or undated items that need a date, decisions waiting.
- **Last month:** three bullets on what happened and what is still open.
- **Coverage:** one line only when something was missing or stale.

## After

Offer to add the missing dates or set reminders ahead of deadlines. Save only on the human's yes, using the add method.
