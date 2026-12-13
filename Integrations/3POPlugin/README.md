# 3PO plugins

Use your running 3PO Mac app from the Claude app, Claude Code/Cowork or ChatGPT/Codex. Every package includes the same ten skills and works with the same app-backed MCP tools. The connected assistant reasons and replies; 3PO supplies permitted records and verifies requested changes.

## Workflows

| Skill | Purpose |
| --- | --- |
| daily-brief | Today or a named day: schedule, what's due, what needs a reply, weather |
| catch-up | Email and WhatsApp since a time, grouped by matter: needs you, dates to add, for information |
| weekly-brief | The past week and the next seven days, with priorities |
| monthly-brief | The month ahead week by week, things to sort, a short look back |
| add | Capture anything into Calendar, Reminders or a project task; change, complete, delete, undo |
| reply | Copyable reply options for an email or WhatsApp message; never sends |
| find | Find a record, or pull together everything on one person, matter or event |
| review | Work through the saved Review inbox |
| projects | Projects, subprojects, tasks, notes, order and links |
| teach | Remember and forget facts, edit context notes, change 3PO's rules |

Ask naturally or select a skill. In Claude Code, skills are also commands such as /3po:daily-brief and /3po:add. In ChatGPT/Codex, select 3PO from the plugin picker and use its packaged skills.

## Claude app (chat)

The skills reach ordinary Claude chats as a plugin saved to your Claude account, which also appears in Cowork and, as a synced plugin, in Claude Code. The best route is a Git marketplace, so updates arrive by themselves:

1. Create an empty (private) GitHub repository and clone it, by default to `~/Developer/3po-plugin`.
2. Run `python3 Integrations/3POPlugin/publish.py` (add `--repository <path>` for another checkout). It builds the skills-only package, writes `.claude-plugin/marketplace.json` and `plugins/3po/` into the checkout, commits and pushes.
3. In the Claude desktop app, open Customize > Plugins > Add > Add marketplace, enter the repository, give the Claude GitHub App access to it, install 3PO from it and turn on Sync automatically.

To ship a change, raise `version` in `catalog.json` and run `publish.py` again; it refuses changed content under an unchanged version. Without a repository, upload `build/plugins/3po-claude-app-<version>.zip` under Customize > Plugins > Add > Upload plugin instead, and upload again for each update.

The package contains skills only. The Claude app ignores a plugin's local MCP server in chat, so the skills use the 3PO connection the desktop app already has: add 3PO under Settings > Developer (its server runs `Contents/Resources/MCPBridge/run.sh` inside the installed app). Skills need Settings > Capabilities > Code execution and file creation turned on. They only work where that connection runs, the desktop app on the Mac with 3PO running; on the web or a phone the skills load but say that 3PO is unreachable. If Claude Code also has a local 3po plugin installed, uninstall it so each skill appears once.

## Requirements

Install 3PO in your user or system Applications folder and keep it running. Enable source context, select the intended Calendar/Reminder sources, and enable Settings > External assistants. The optional THREEPO_APP_PATH environment variable chooses another installed app bundle. An explicit invalid path fails instead of silently using another app.

The launcher uses the adapter and Node runtime bundled with 3PO. No separate Node installation or copied credentials are needed. The rotating private connection file stays with the Mac app.

Local plugin servers work in supported local ChatGPT/Codex sessions and native Claude Code. Claude also loads them in locally running Cowork sessions, but a runtime must be able to reach the Mac app. A loaded skill alone does not prove that connection. Ordinary Claude chat can keep its independent local MCP connection. Cloud/web use requires a separately configured supported transport.

## Build

Run from the repository root:

    python3 Integrations/3POPlugin/build.py

The build creates the plugin folders, ZIPs, local marketplace layouts for Codex and Claude Code, the skills-only Claude app package (`claude-app/` and `3po-claude-app-<version>.zip`) and a release manifest under build/plugins/. The output is self-contained apart from its explicit dependency on the installed 3PO app. It contains no personal context, source snapshots, app data or credentials.

Use the OpenAI marketplace layout with the installed Codex plugin marketplace/add commands or the desktop plugin directory. Use the Claude marketplace layout with Claude Code's plugin marketplace/install commands, or upload the Claude ZIP in Customize > Plugins for Cowork. Validate the actual native client before claiming a connection works.

From the repository root, install a locally built package with the appropriate client:

    codex plugin marketplace add ./build/plugins/openai-marketplace
    codex plugin add 3po@3po-local

    claude plugin marketplace add ./build/plugins/claude-marketplace
    claude plugin install 3po@3po-local

Keep the marketplace folder at a stable location when installing it permanently. In a running Claude Code session, use /reload-plugins to load newly installed skills. Desktop plugin availability can require a new chat or a client restart.

## Data and permissions

Skills read 3PO's current guidance and relevant context on demand. Requested changes use the host's normal permissions in the conversation where you are working; the plugin adds no approval-policy overrides. Projects, Reminders, Calendar, Review and memory remain separate stores. Only completed, verified outcomes confirm saves.

Email and WhatsApp are read-only. Generated pages remain read-only; human notes, memory and instructions have their own editable owners. Reading a saved Brief or Review does not start a new AI scan. No startup hook scans sources or silently saves conversations.

After a timeout, keep the original operation ID and check its status. An uncertain change must not be retried as a new operation. Undo has the existing app's latest-operation restrictions and is not an arbitrary rollback.

## Checks

Run the package/launcher checks:

    python3 -m unittest discover -s Integrations/3POPlugin/tests -v

These checks use temporary fictional app bundles, validate distribution contents and do not change personal records or make model requests. Client discovery and live connection checks are separate evidence.
