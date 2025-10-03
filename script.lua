local AntiHackerServer = {}

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")
local HttpService = game:GetService("HttpService")

local REPORT_RE = ReplicatedStorage:WaitForChild("AntiCheatReport")
local FETCH_RF = ReplicatedStorage:WaitForChild("AntiCheatFetchReport")

local ADMIN_IDS = {
    [1421087116] = true, -- replace with real admin id(s)
}

local MAX_REMOTE_PER_SEC = 8 -- threshold for rapid remote calls
local REMOTE_WINDOW_SEC = 2

local playerStats = {} -- userId -> {timestamps = {...}, violations = {...}}
local reports = {}     -- list of report entries

local function now() return os.time() end

local function ensurePlayerEntry(userId)
    playerStats[userId] = playerStats[userId] or { timestamps = {}, violations = {} }
    return playerStats[userId]
end

local function record_remote_call(userId)
    local entry = ensurePlayerEntry(userId)
    table.insert(entry.timestamps, now())
    while entry.timestamps[1] and entry.timestamps[1] < now() - REMOTE_WINDOW_SEC do
        table.remove(entry.timestamps, 1)
    end
    return #entry.timestamps
end

-- Simple analyzer you can call from server-side event handlers
function AntiHackerServer.AnalyzeAction(player, actionType, payload)
    local calls = record_remote_call(player.UserId)
    local reasons = {}

    if calls > MAX_REMOTE_PER_SEC then
        table.insert(reasons, ("High remote call rate: %d calls in %d sec"):format(calls, REMOTE_WINDOW_SEC))
    end

    -- Example payload sanity-check: adjusts per your game logic
    if actionType == "TeleportRequest" and type(payload) == "table" and payload.Position then
        local pos = payload.Position
        if math.abs(pos.X) > 100000 or math.abs(pos.Y) > 100000 or math.abs(pos.Z) > 100000 then
            table.insert(reasons, "Teleport position out of reasonable bounds")
        end
    end

    if #reasons > 0 then
        local rep = {
            time = os.date("%Y-%m-%d %H:%M:%S", now()),
            targetUserId = player.UserId,
            targetName = player.Name,
            reason = table.concat(reasons, "; "),
            details = { calls = calls, actionType = actionType, payload = payload }
        }
        table.insert(reports, rep)
        table.insert(playerStats[player.UserId].violations, rep)
        -- keep reports size bounded
        while #reports > 500 do table.remove(reports, 1) end
        return true, rep
    end
    return false, nil
end

-- Allows server to monitor an existing RemoteEvent placed under ReplicatedStorage (or custom path)
-- remoteObj should be a RemoteEvent object that the game uses.
function AntiHackerServer.MonitorRemote(remoteObj, actionTypeName)
    if not remoteObj or not remoteObj:IsA("RemoteEvent") then
        warn("AntiHackerServer.MonitorRemote: invalid remoteObj")
        return
    end
    local name = actionTypeName or remoteObj.Name
    remoteObj.OnServerEvent:Connect(function(player, ...)
        local payload = {...}
        -- call analyzer with basic payload sample (trim large payloads in production)
        local simplified = nil
        if #payload > 0 then
            simplified = payload[1]
        end
        AntiHackerServer.AnalyzeAction(player, name, simplified)
    end)
end

-- Client-submitted reports (informational)
REPORT_RE.OnServerEvent:Connect(function(player, report)
    if type(report) ~= "table" then return end
    local entry = {
        time = os.date("%Y-%m-%d %H:%M:%S", now()),
        reporterUserId = player.UserId,
        reporterName = player.Name,
        targetUserId = report.targetUserId,
        targetName = report.targetName or "Unknown",
        reason = report.reason or "Client report",
        evidence = report.evidence or {}
    }
    table.insert(reports, entry)
    while #reports > 500 do table.remove(reports, 1) end
end)

-- Admin request for text report
FETCH_RF.OnServerInvoke = function(requestingPlayer)
    if not ADMIN_IDS[requestingPlayer.UserId] then
        return false, "Access denied"
    end

    local lines = {}
    table.insert(lines, "Anti-hacker tool report generated: " .. os.date("%Y-%m-%d %H:%M:%S", now()))
    for i, r in ipairs(reports) do
        local target = r.targetName or (r.targetUserId and tostring(r.targetUserId)) or "N/A"
        local reporter = r.reporterName or "system"
        local s = ("[%s] Target: %s -- Reason: %s -- Reporter: %s"):format(r.time, target, r.reason or "N/A", reporter)
        table.insert(lines, s)
    end
    local text = table.concat(lines, "\n")
    return true, text
end

return AntiHackerServer

-- =========================
-- CLIENT: AntiHackerClient (LocalScript)
-- Paste this into a LocalScript named "AntiHackerClient" in StarterPlayerScripts
-- Requires Rayfield (Module in ReplicatedStorage named "Rayfield") or adapt to ScreenGui

--[[
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local player = Players.LocalPlayer

local REPORT_RE = ReplicatedStorage:WaitForChild("AntiCheatReport")
local FETCH_RF = ReplicatedStorage:WaitForChild("AntiCheatFetchReport")

-- Replace this require with how you import Rayfield in your project
local Rayfield = require(ReplicatedStorage:WaitForChild("Rayfield"))

-- Local monitoring config
local REMOTE_WINDOW_SEC = 2
local REMOTE_THRESHOLD = 8
local monitoredRemotes = {} -- name -> {timestamps}
local localBuffer = {}

local function nowStr() return os.date("%Y-%m-%d %H:%M:%S") end

local function push_local_report(targetUserId, reason, evidence)
    table.insert(localBuffer, { time = nowStr(), targetUserId = targetUserId, reason = reason, evidence = evidence or {} })
    if #localBuffer > 200 then table.remove(localBuffer, 1) end
end

local function send_report_to_server(targetUserId, reason, evidence)
    pcall(function()
        REPORT_RE:FireServer({ targetUserId = targetUserId, targetName = tostring(targetUserId), reason = reason, evidence = evidence or {} })
    end)
end

-- Call this in your client scripts when you fire a RemoteEvent (to track frequency locally)
local function track_remote(remoteName)
    monitoredRemotes[remoteName] = monitoredRemotes[remoteName] or { timestamps = {} }
    local m = monitoredRemotes[remoteName]
    table.insert(m.timestamps, tick())
    while m.timestamps[1] and m.timestamps[1] < tick() - REMOTE_WINDOW_SEC do table.remove(m.timestamps, 1) end
    return #m.timestamps
end

local function on_local_suspicion(targetUserId, reason, evidence)
    push_local_report(targetUserId, reason, evidence)
    send_report_to_server(targetUserId, reason, evidence)
end

-- Example API usage: call this where your client would normally call remotes
-- local calls = track_remote("SomeRemote")
-- if calls > REMOTE_THRESHOLD then
--     on_local_suspicion(targetUserId, "High call rate on SomeRemote", { remote = "SomeRemote", calls = calls })
-- end

-- Rayfield UI
local Window = Rayfield:CreateWindow({ Name = "Anti-hacker tool", LoadingTitle = "Anti-hacker tool", ConfigurationSaving = { Enabled = false } })
local Tab = Window:CreateTab("Monitor")
local Section = Tab:CreateSection("Controls")

local reportParagraph = Tab:CreateParagraph({ Title = "Local logs", Content = "No logs yet" })

local function refresh()
    if #localBuffer == 0 then
        reportParagraph:Set("No logs yet")
        return
    end
    local parts = {}
    for i = #localBuffer, math.max(1, #localBuffer-30+1), -1 do
        local r = localBuffer[i]
        table.insert(parts, ("[%s] Target:%s Reason:%s"):format(r.time, tostring(r.targetUserId or "N/A"), r.reason or "-"))
    end
    reportParagraph:Set(table.concat(parts, "\n"))
end

spawn(function()
    while true do
        refresh()
        wait(2)
    end
end)

Tab:CreateButton({ Name = "Request server report (admin)", Callback = function()
    local ok, resp = pcall(function() return FETCH_RF:InvokeServer() end)
    if not ok then
        Rayfield:Notify({ Title = "Error", Content = tostring(resp) or "No response", Duration = 6 })
        return
    end
    local allowed, text = resp
    if allowed then
        -- Open simple window with the report (many UIs have length limits; copy manually)
        local repTab = Window:CreateTab("Server Report")
        repTab:CreateSection("TXT Report")
        repTab:CreateParagraph({ Title = "Report", Content = text })
        Rayfield:Notify({ Title = "Report", Content = "Report fetched. Open Server Report tab.", Duration = 5 })
    else
        Rayfield:Notify({ Title = "Denied", Content = tostring(text), Duration = 4 })
    end
end })

-- Expose global helper for other local scripts
_G.AntiHackerTool = {
    TrackRemote = track_remote,
    ManualReport = function(targetUserId, reason, evidence) on_local_suspicion(targetUserId, reason, evidence) end
}

Rayfield:Notify({ Title = "Anti-hacker tool", Content = "Client monitoring active", Duration = 4 })
]]
