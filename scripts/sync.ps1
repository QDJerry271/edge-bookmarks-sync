# ============================================================
# Edge Bookmarks → IMA Knowledge Base Sync Script (Universal)
# Usage: sync.ps1 [-KnowledgeBaseId <id>] [-KnowledgeBaseName <name>]
#   -KnowledgeBaseId:   Target KB ID (skip if -KnowledgeBaseName provided)
#   -KnowledgeBaseName: Target KB name (will search by name to find ID)
# ============================================================
param(
    [string]$KnowledgeBaseId = "",
    [string]$KnowledgeBaseName = ""
)

$ErrorActionPreference = "Stop"

# --- Resolve paths relative to script location ---
$SKILL_DIR = Split-Path -Parent $MyInvocation.MyCommand.Path
while (-not (Test-Path "$SKILL_DIR\SKILL.md")) {
    $SKILL_DIR = Split-Path -Parent $SKILL_DIR
}
$IMA_DIR = Split-Path -Parent $SKILL_DIR  # parent of edge-bookmarks-sync = skills dir

# Find IMA skill directory (bundled or managed)
$IMA_SKILL_DIR = ""
foreach ($candidate in @(
    "$IMA_DIR\ima",
    (Join-Path $env:USERPROFILE ".qclaw\skills\ima"),
    "F:\QClaw\resources\openclaw\config\skills\ima"
)) {
    if (Test-Path "$candidate\SKILL.md") { $IMA_SKILL_DIR = $candidate; break }
}

if (-not $IMA_SKILL_DIR) {
    Write-Error "[ERROR] IMA skill not found. Install the IMA skill first."
    exit 1
}

# --- Config ---
$BOOKMARKS_FILE = "$env:USERPROFILE\AppData\Local\Microsoft\Edge\User Data\Default\Bookmarks"
$STATE_DIR = Join-Path $env:USERPROFILE ".qclaw\workspace\edge-bookmarks-sync"
$STATE_FILE = "$STATE_DIR\sync_state.json"
$LOG_FILE = "$STATE_DIR\sync_log.txt"
$BATCH_SIZE = 10

# Ensure state directory exists
if (-not (Test-Path $STATE_DIR)) { New-Item -ItemType Directory -Path $STATE_DIR -Force | Out-null }

# --- Logging ---
function Write-Log($msg) {
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $line = "[$ts] $msg"
    Add-Content -Path $LOG_FILE -Value $line -Encoding UTF8
    Write-Host $line
}

# --- Get IMA Credentials ---
function Get-ImaCreds {
    $getTokenScript = "$IMA_SKILL_DIR\get-token.ps1"
    if (-not (Test-Path $getTokenScript)) {
        Write-Error "[ERROR] get-token.ps1 not found in IMA skill: $getTokenScript"
        exit 1
    }

    # Write temp script to avoid PS5.1 execution policy & encoding issues
    $tmpScript = "$STATE_DIR\_get_creds_tmp.ps1"
    $content = @"
`$output = & "$getTokenScript"
`$creds = `$output | ConvertFrom-Json
Write-Output (ConvertTo-Json -Compress -InputObject @{
    client_id = `$creds.client_id
    api_key   = `$creds.api_key
})
"@
    Set-Content -Path $tmpScript -Value $content -Encoding UTF8

    try {
        $result = powershell -ExecutionPolicy Bypass -File $tmpScript 2>&1
        Remove-Item $tmpScript -Force -ErrorAction SilentlyContinue
        return $result | ConvertFrom-Json
    } catch {
        Remove-Item $tmpScript -Force -ErrorAction SilentlyContinue
        Write-Log "[ERROR] Failed to get IMA credentials: $($_.Exception.Message)"
        exit 1
    }
}

# --- Resolve Knowledge Base ID ---
function Resolve-KBId($creds) {
    if ($KnowledgeBaseId -ne "") { return $KnowledgeBaseId }

    if ($KnowledgeBaseName -ne "") {
        Write-Log "Searching for knowledge base '$KnowledgeBaseName'..."
        $headers = @{
            "ima-openapi-clientid" = $creds.client_id
            "ima-openapi-apikey"   = $creds.api_key
        }

        $bodyObj = @{ query = $KnowledgeBaseName; cursor = ""; limit = 20 }
        $bodyJson = $bodyObj | ConvertTo-Json -Compress
        $bodyBytes = [System.Text.Encoding]::UTF8.GetBytes($bodyJson)

        $resp = irm "https://ima.qq.com/openapi/wiki/v1/search_knowledge_base" `
            -Method Post -Headers $headers `
            -ContentType "application/json; charset=utf-8" `
            -Body $bodyBytes

        # search_knowledge_base may return empty; try get_addable_knowledge_base_list as fallback
        if ($resp.data.info_list.Count -eq 0) {
            Write-Log "  search_knowledge_base returned empty, trying get_addable_knowledge_base_list..."
            $bodyObj2 = @{ cursor = ""; limit = 20 }
            $bodyJson2 = $bodyObj2 | ConvertTo-Json -Compress
            $bodyBytes2 = [System.Text.Encoding]::UTF8.GetBytes($bodyJson2)

            $resp2 = irm "https://ima.qq.com/openapi/wiki/v1/get_addable_knowledge_base_list" `
                -Method Post -Headers $headers `
                -ContentType "application/json; charset=utf-8" `
                -Body $bodyBytes2

            foreach ($kb in $resp2.data.info_list) {
                # Name may have GBK mojibake; match by checking if decoded contains target
                if ($kb.knowledge_base_id -and $kb.knowledge_base_name) {
                    # Try direct match first
                    if ($kb.knowledge_base_name -eq $KnowledgeBaseName) { return $kb.knowledge_base_id }
                    # Also try get_knowledge_base for clean name
                }
            }

            # Use get_knowledge_base to get proper names
            $kbIds = ($resp2.data.info_list | ForEach-Object { $_.knowledge_base_id })
            if ($kbIds.Count -gt 0) {
                $bodyObj3 = @{ ids = $kbIds }
                $bodyJson3 = $bodyObj3 | ConvertTo-Json -Compress
                $bodyBytes3 = [System.Text.Encoding]::UTF8.GetBytes($bodyJson3)

                $resp3 = irm "https://ima.qq.com/openapi/wiki/v1/get_knowledge_base" `
                    -Method Post -Headers $headers `
                    -ContentType "application/json; charset=utf-8" `
                    -Body $bodyBytes3

                foreach ($id in $kbIds) {
                    $kbInfo = $resp3.data.infos.$id
                    if ($kbInfo.name -eq $KnowledgeBaseName) { return $id }
                }
            }
        } else {
            foreach ($kb in $resp.data.info_list) {
                if ($kb.knowledge_base_id) { return $kb.knowledge_base_id }
            }
        }

        Write-Error "[ERROR] Knowledge base '$KnowledgeBaseName' not found. Available KBs listed above."
        exit 1
    }

    # No ID or name provided - list available KBs and ask user
    Write-Log "No knowledge base specified. Listing available ones..."
    $headers = @{
        "ima-openapi-clientid" = $creds.client_id
        "ima-openapi-apikey"   = $creds.api_key
    }

    $bodyObj = @{ cursor = ""; limit = 20 }
    $bodyJson = $bodyObj | ConvertTo-Json -Compress
    $bodyBytes = [System.Text.Encoding]::UTF8.GetBytes($bodyJson)

    $resp = irm "https://ima.qq.com/openapi/wiki/v1/get_addable_knowledge_base_list" `
        -Method Post -Headers $headers `
        -ContentType "application/json; charset=utf-8" `
        -Body $bodyBytes

    # Get proper names via get_knowledge_base
    $kbIds = ($resp.data.info_list | ForEach-Object { $_.knowledge_base_id })
    if ($kbIds.Count -gt 0) {
        $bodyObj3 = @{ ids = $kbIds }
        $bodyJson3 = $bodyObj3 | ConvertTo-Json -Compress
        $bodyBytes3 = [System.Text.Encoding]::UTF8.GetBytes($bodyJson3)

        $resp3 = irm "https://ima.qq.com/openapi/wiki/v1/get_knowledge_base" `
            -Method Post -Headers $headers `
            -ContentType "application/json; charset=utf-8" `
            -Body $bodyBytes3

        Write-Host "Available knowledge bases:"
        foreach ($id in $kbIds) {
            $kbInfo = $resp3.data.infos.$id
            Write-Host "  - $($kbInfo.name) (ID: $id)"
        }
    }

    Write-Error "[ERROR] Please specify -KnowledgeBaseId or -KnowledgeBaseName"
    exit 1
}

# --- Parse Edge Bookmarks ---
function Get-AllBookmarks($node, [string]$parentFolder = "") {
    $results = @()
    if ($node.children) {
        foreach ($child in $node.children) {
            if ($child.url) {
                $results += [PSCustomObject]@{
                    name   = $child.name
                    url    = $child.url
                    folder = $parentFolder
                }
            }
            if ($child.children) {
                $results += Get-AllBookmarks $child -parentFolder $child.name
            }
        }
    }
    return $results
}

function Read-EdgeBookmarks() {
    # Try Chrome first, then Edge
    $paths = @(
        "$env:USERPROFILE\AppData\Local\Microsoft\Edge\User Data\Default\Bookmarks",
        "$env:USERPROFILE\AppData\Local\Google\Chrome\User Data\Default\Bookmarks"
    )

    $foundFile = ""
    foreach ($p in $paths) {
        if (Test-Path $p) { $foundFile = $p; break }
    }

    if (-not $foundFile) {
        Write-Error "[ERROR] No bookmarks file found (tried Edge and Chrome)"
        exit 1
    }

    Write-Log "Using bookmarks from: $foundFile"

    # Read as bytes to avoid PS5.1 encoding issues
    $bytes = [System.IO.File]::ReadAllBytes($foundFile)
    $content = [System.Text.Encoding]::UTF8.GetString($bytes)
    $json = $content | ConvertFrom-Json

    $allBookmarks = @()
    foreach ($rootName in $json.roots.PSObject.Properties.Name) {
        $root = $json.roots.$rootName
        if ($root -and $root.children) {
            $allBookmarks += Get-AllBookmarks $root -parentFolder ""
        }
    }

    return $allBookmarks
}

# --- Load/Save Sync State ---
function Load-State($kbId) {
    $kbStateFile = "$STATE_DIR\sync_state_$kbId.json"
    if (Test-Path $kbStateFile) {
        $bytes = [System.IO.File]::ReadAllBytes($kbStateFile)
        $content = [System.Text.Encoding]::UTF8.GetString($bytes)
        # PS5.1 ConvertFrom-Json fails on large files; use smaller state format
        try {
            return $content | ConvertFrom-Json
        } catch {
            Write-Log "[WARN] Could not parse state file, starting fresh"
            return @{ synced_urls = @{} }
        }
    }
    return @{ synced_urls = @{} }
}

function Save-State($state, $kbId) {
    $kbStateFile = "$STATE_DIR\sync_state_$kbId.json"
    $json = $state | ConvertTo-Json -Depth 5
    [System.IO.File]::WriteAllBytes($kbStateFile, [System.Text.Encoding]::UTF8.GetBytes($json))
}

# --- Import URLs to IMA KB ---
function Import-To-IMA($urls, $kbId, $creds) {
    $headers = @{
        "ima-openapi-clientid" = $creds.client_id
        "ima-openapi-apikey"   = $creds.api_key
    }

    $bodyObj = @{
        knowledge_base_id = $kbId
        urls              = $urls
    }
    $bodyJson = $bodyObj | ConvertTo-Json -Depth 3 -Compress
    $bodyBytes = [System.Text.Encoding]::UTF8.GetBytes($bodyJson)

    try {
        $resp = irm "https://ima.qq.com/openapi/wiki/v1/import_urls" `
            -Method Post `
            -Headers $headers `
            -ContentType "application/json; charset=utf-8" `
            -Body $bodyBytes
        return $resp
    } catch {
        Write-Log "[ERROR] import_urls API call failed: $($_.Exception.Message)"
        return @{ code = -1; msg = $_.Exception.Message }
    }
}

# ============================================================
# MAIN
# ============================================================

Write-Log "========== Browser Bookmarks → IMA Sync Start =========="

# 1. Get credentials & resolve KB
$creds = Get-ImaCreds
$kbId = Resolve-KBId $creds
Write-Log "Target knowledge base ID: $kbId"

# 2. Read browser bookmarks
Write-Log "Reading browser bookmarks..."
$bookmarks = Read-EdgeBookmarks
Write-Log "Found $($bookmarks.Count) total bookmarks"

# 3. Load sync state
$state = Load-State $kbId
$prevCount = $state.synced_urls.Count
Write-Log "Previously synced: $prevCount URLs"

# 4. Find new bookmarks
$newBookmarks = @()
foreach ($bm in $bookmarks) {
    $urlHash = [System.Security.Cryptography.SHA256]::Create().ComputeHash(
        [System.Text.Encoding]::UTF8.GetBytes($bm.url)
    ) -join ''
    if (-not ($state.synced_urls.PSObject.Properties.Name -contains $urlHash)) {
        $newBookmarks += $bm
    }
}
Write-Log "New bookmarks to sync: $($newBookmarks.Count)"

if ($newBookmarks.Count -eq 0) {
    Write-Log "Nothing new to sync. Done!"
    # Output summary for agent parsing
    Write-Output "SYNC_RESULT|new=0|skipped=$prevCount|failed=0"
    exit 0
}

# 5. Import in batches
$successCount = 0
$failCount = 0
$totalBatches = [Math]::Ceiling($newBookmarks.Count / $BATCH_SIZE)

for ($i = 0; $i -lt $newBookmarks.Count; $i += $BATCH_SIZE) {
    $batchNum = [Math]::Floor($i / $BATCH_SIZE) + 1
    $endIdx = [Math]::Min($i + $BATCH_SIZE - 1, $newBookmarks.Count - 1)
    $batch = $newBookmarks[$i..$endIdx]
    $batchUrls = @($batch | ForEach-Object { $_.url })

    Write-Log "Importing batch ${batchNum}/${totalBatches}: $($batchUrls.Count) URLs..."

    $result = Import-To-IMA $batchUrls $kbId $creds

    if ($result.code -eq 0) {
        $successCount += $batchUrls.Count
        foreach ($bm in $batch) {
            $urlHash = [System.Security.Cryptography.SHA256]::Create().ComputeHash(
                [System.Text.Encoding]::UTF8.GetBytes($bm.url)
            ) -join ''
            $state.synced_urls | Add-Member -NotePropertyName $urlHash -NotePropertyValue $bm.name -Force
        }
        Write-Log "  OK Batch ${batchNum} succeeded"
    } else {
        $failCount += $batchUrls.Count
        Write-Log "  FAIL Batch ${batchNum}: code=$($result.code) msg=$($result.msg)"

        if ($result.code -eq 429) {
            Write-Log "  Rate limited, waiting 30s and retrying..."
            Start-Sleep -Seconds 30
            $retryResult = Import-To-IMA $batchUrls $kbId $creds
            if ($retryResult.code -eq 0) {
                $successCount += $batchUrls.Count
                $failCount -= $batchUrls.Count
                foreach ($bm in $batch) {
                    $urlHash = [System.Security.Cryptography.SHA256]::Create().ComputeHash(
                        [System.Text.Encoding]::UTF8.GetBytes($bm.url)
                    ) -join ''
                    $state.synced_urls | Add-Member -NotePropertyName $urlHash -NotePropertyValue $bm.name -Force
                }
                Write-Log "  OK Retry succeeded"
            }
        }
    }

    # Delay between batches
    if ($i + $BATCH_SIZE -lt $newBookmarks.Count) {
        Start-Sleep -Seconds 2
    }
}

# 6. Save state
Save-State $state $kbId

Write-Log "========== Sync Complete =========="
Write-Log "Success: $successCount | Failed: $failCount | Total synced: $($state.synced_urls.Count)"

# Machine-readable summary
Write-Output "SYNC_RESULT|new=$successCount|skipped=$prevCount|failed=$failCount|total=$($state.synced_urls.Count)"