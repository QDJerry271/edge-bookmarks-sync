---
name: edge-bookmarks-sync
description: "Sync Edge/Chrome browser bookmarks (favorites) to IMA knowledge base. Use when user wants to: (1) Sync browser bookmarks to IMA, (2) Import favorites/bookmarks into IMA knowledge base, (3) Set up automatic bookmark sync, (4) Check bookmark sync status. Supports incremental sync, multiple browsers (Edge & Chrome), and multiple knowledge base targets."
---

# Edge Bookmarks Sync

Sync browser bookmarks to IMA knowledge base with incremental deduplication.

## Quick Start

```powershell
# Sync to a specific knowledge base (by name)
powershell -ExecutionPolicy Bypass -File <SKILL_DIR>/scripts/sync.ps1 -KnowledgeBaseName "Jerry的知识库"

# Sync to a specific knowledge base (by ID)
powershell -ExecutionPolicy Bypass -File <SKILL_DIR>/scripts/sync.ps1 -KnowledgeBaseId "bi2QmiF4G6Kj3i25TEewkLDMvrHmekwAJDXp5B3Fcq8="
```

## How It Works

1. **Read bookmarks** from Edge/Chrome JSON file (UTF-8, no BOM — read as bytes to avoid PS5.1 encoding bugs)
2. **Incremental sync**: SHA256 hash each URL, compare with saved state → only import new ones
3. **Batch import**: Call IMA `import_urls` API in batches of 10 URLs, 2-second delay between batches
4. **Save state**: Persist synced URL hashes to `sync_state_<kb_id>.json` for future dedup

## Workflow

When user asks to sync bookmarks:

### One-time Sync

1. Determine target knowledge base (by name or ID). If unspecified, list available KBs for user to choose.
2. Run the sync script:
   ```
   powershell -ExecutionPolicy Bypass -File <SKILL_DIR>/scripts/sync.ps1 -KnowledgeBaseName "<kb_name>"
   ```
3. Parse `SYNC_RESULT` line from output: `new=N|skipped=N|failed=N|total=N`
4. Report results to user.

### Set Up Automatic Sync (Recurring)

1. Ask user for sync frequency (monthly recommended, weekly/daily also possible).
2. Create a cron job:
   ```
   cron add → schedule: cron expression, payload: agentTurn with message to run sync script
   ```
3. Monthly example: `0 2 1 * *` (1st of each month at 2:00 AM, timezone Asia/Shanghai).

### Check Sync Status

1. Read the state file: `~/.qclaw/workspace/edge-bookmarks-sync/sync_state_<kb_id>.json`
2. Report how many URLs are synced, last sync date from log file.

## Prerequisites

- **IMA skill** must be installed (provides `get-token.ps1` for authentication)
- **Edge or Chrome** browser with bookmarks file at:
  - Edge: `%USERPROFILE%\AppData\Local\Microsoft\Edge\User Data\Default\Bookmarks`
  - Chrome: `%USERPROFILE%\AppData\Local\Google\Chrome\User Data\Default\Bookmarks`
- **Windows** with PowerShell 5.1+

## Important Notes

- PS5.1 silently converts string bodies to GBK — all API calls must convert body to UTF-8 byte arrays first
- Script auto-detects Edge or Chrome bookmarks (tries Edge first)
- State files are KB-specific (`sync_state_<kb_id>.json`) — can sync to multiple KBs independently
- Log file at `~/.qclaw/workspace/edge-bookmarks-sync/sync_log.txt`
- Rate limit handling: 429 → wait 30s + retry once
- `import_urls` accepts max 10 URLs per call