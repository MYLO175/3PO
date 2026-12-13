---
name: review
description: Work through 3PO's saved Review inbox with the human - explain each item, carry out the actions they accept (Calendar, Reminders, projects, memory) and dismiss the ones they are done with. Use for "go through my Review", "what's in Review", "clear my Review inbox". Not for code reviews or a raw mail inbox; use catch-up for that.
---

# Work through Review

Follow the [3PO operating contract](../../references/3po-contract.md).

Reading Review starts no new scan, and an item's proposal is a suggestion, not permission.

## Read

1. `read_instructions` with target `review` for what the human wants flagged.
2. `read_review_inbox` from offset 0, then `nextOffset` until done. If it is empty, say so and offer catch-up instead.
3. When an item needs more than its summary, read its source: `read_email` for the email, or the related calendar, reminder or project item.

## Present

A numbered list, most urgent first, one line each: **title:** what it is about, and the proposed action or question. Then ask which to act on. Don't walk through every item one message at a time unless the human wants that.

## Act on what the human accepts

- **An action** (event, reminder, task, date change): read the current target first and save it with its own tool (`change_calendar`, `change_reminder`, `change_life_item`), following the add method. Report each result separately.
- **A question 3PO asked:** store the answer where it belongs: a fact with `save_memory`, a rule with `change_instructions` (teach method).
- **Feedback about Review itself** ("stop flagging newsletters"): update the `review` instructions with `change_instructions`, keeping the existing text.
- **Dismiss** with `dismiss_review_item` and the item's exact ID and revision when the human says it's done or not needed, after any accepted action is verified. Use `dismiss_suggestion` only for a suggestion. Dismissing is not the same as doing the work.

Finish with what was done, what was dismissed and what is still open.
