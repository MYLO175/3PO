---
name: projects
description: Explain, plan and organise 3PO Projects - projects, subprojects, tasks, notes, order and links - and suggest what to work on next. Use for "my projects", "what's next on ...", "add a task to ...", "reorganise ...", "restore the task I deleted". Apple Reminders are separate; use add for those.
---

# Projects

Follow the [3PO operating contract](../../references/3po-contract.md).

Call them projects and subprojects, never spaces or folders. Project tasks are separate from Apple Reminders, even when linked.

## Read

1. `read_instructions` with target `projects`, and the project's own guidance (`space:<project UUID>`) when it has one.
2. `read_life_items`: blank `query` for an overview, identifying words for one project, or `root` set to a project's ID for its branch; `unfinished: true` and `dueBefore` for what is due.
3. `read_context_page` for a project's purpose and progress; the human's own description wins over an older maintained summary.
4. `read_project_notes` before changing a note.

## What next

When asked what to work on: list the open tasks with deadlines and estimates, weigh them against calendar free time (`read_calendar` for the next few days) and the project's priorities, and suggest one to three tasks with a reason each. A passed deadline doesn't mean a task is done.

## Change

Do what the human asked, nothing more:
- Create with `create_life_items` (projects as kind `space`, work as kind `task`; check names first so nothing is duplicated).
- Edit, move or complete with `change_life_item`; order with `reorder_life_item`; delete with `delete_life_item`.
- Link with `link_life_item` and `unlink_life_item`; a link never merges items or syncs completion.
- Change a note card with `change_project_note`, keeping other cards as they are.
- `show_project_view` only when the human asks to open or show a view.

Each change gets its own fresh `requestID`; report what changed and where.

## Recover

`undo_life_edit` reverses the latest project edit (not creations or links). For a deleted item, `read_life_items` with `deleted: true` finds it and `restore_life_item` brings back that exact record.
