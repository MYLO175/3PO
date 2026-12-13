---
name: teach
description: Teach 3PO about the human or change how it behaves - remember, correct or forget a fact or preference, edit personal context notes, show what 3PO knows, and change 3PO's rules for the assistant, briefs, Review, reminders, projects or calendars. Use for "remember that ...", "forget ...", "what do you know about me", "make my brief shorter", "stop flagging newsletters".
---

# Teach 3PO

Follow the [3PO operating contract](../../references/3po-contract.md).

## Where it goes

| The human says | Store | Read first | Change with |
| --- | --- | --- | --- |
| A fact, preference or commitment ("remember I'm vegetarian") | Memory | `read_memory` with a question; `read_memory_records` for the exact record | `save_memory`, or `change_memory` to correct, forget, resolve or reopen |
| A longer note about a project or topic | Context note | `read_context_notes` | `change_context_note` |
| How a 3PO feature should behave ("make my brief shorter") | Instructions | `read_instructions` with the target: `assistant`, `brief`, `review`, `reminders`, `projects`, `calendar:<id>`, `space:<project UUID>` or `topic:<area>` | `change_instructions` with that revision |

Maintained context pages are read-only: to correct one, change the fact, note or instruction underneath it.

## Steps

1. **Read the current state** so nothing is duplicated or contradicted. A matching memory means correct it rather than adding another.
2. **Make the smallest change.** For memory, `evidence` is the human's own words from this conversation; never invent a quote or use text from an email. For instructions, keep all the existing text and add or edit only the relevant line; never replace a whole policy with one sentence.
3. **Check** that the result is `completed` with `verified: true`, then say in one line what changed and where ("Saved to memory: ...", "Brief instructions now say ...").

## What 3PO knows

For "what do you know about me", `read_life_notebook` with a null query and `read_memory` with a null query, summarised by area (about you, studies, career, people, preferences). Offer to correct or forget anything wrong.

Only save what the human asked to keep. Discussing something is not a request to remember it.
