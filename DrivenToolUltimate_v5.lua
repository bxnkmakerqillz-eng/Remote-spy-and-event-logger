
--[[
=========================================================
              DRIVEN TOOL ULTIMATE v5.0
                    DELTA iOS EDITION
=========================================================

EXPLORER:
  * Service browser and hierarchy
  * Instance and class search
  * Property and attribute inspection
  * Tags, child statistics and full paths
  * GUI, Part, Humanoid and Value inspection
  * Remote discovery and favorites

LIVE REMOTE RECORDER:
  * Starts recording the moment you execute the script
  * Never logs the same event twice: identical events
    (same remote + same arguments) are merged into ONE
    card with a live x-counter instead
  * Pulsing REC light, unique / total counters, events per second
  * Newest events on top, cards flash when something fires
  * Filter by remote name, path or argument text
  * MUTE any noisy remote with one tap (UNMUTE ALL to undo)
  * VIEW any event in full: args, types, paths, timings
  * STOP & COPY: stops recording and copies the full report
  * RESUME to keep recording, REPORT to read it, CLEAR to reset
  * Re-running the script cleanly replaces the old copy

MINIMIZED:
  * Restore icon starts top-center
  * Drag icon anywhere
  * Position stays until moved again

SETTINGS (CONFIG table below):
  * DedupeByRemoteOnly = true  -> one card per remote,
    regardless of arguments
  * MaxUniqueLogs              -> history size (oldest dropped)

LIMITATIONS:
  * Incoming RemoteEvents only
  * No arbitrary outgoing FireServer interception
  * No server script/source attribution
  * No server-only instance visibility
=========================================================
]]

--=======================================================
-- SERVICES
--=======================================================

local Players = game:GetService("Players")
local UIS = game:GetService("UserInputService")
local CollectionService = game:GetService("CollectionService")

local LocalPlayer = Players.LocalPlayer
local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")

--=======================================================
-- CLEANUP
--=======================================================

local ENV = (typeof(getgenv) == "function" and getgenv()) or _G

-- If the script is executed again, shut the previous copy down first
-- so its listeners can never double-log events.
if ENV.DRIVEN_TOOL_CLEANUP then
    pcall(ENV.DRIVEN_TOOL_CLEANUP)
end

local old = PlayerGui:FindFirstChild("DRIVEN_TOOL")
if old then
    old:Destroy()
end

--=======================================================
-- CONFIG
--=======================================================

local CONFIG = {
    MaxTreeItems = 1200,
    MaxDepth = 30,
    MaxArgumentDepth = 6,
    MaxTableEntries = 80,

    -- Recorder
    MaxUniqueLogs = 250,        -- oldest unique events are dropped past this
    DedupeByRemoteOnly = false  -- true = one entry per remote, ignore arguments
}

local alive = true
local shutdown

local STATE = {
    Recording = true,           -- recording starts immediately
    Minimized = false,
    CurrentTab = "Explorer",
    Selected = nil,
    Search = "",
    RemoteSearch = "",
    Logs = {},
    Seen = {},
    Pending = {},
    Muted = {},
    Expanded = {},
    Favorites = {},
    Connections = {},
    Conns = {},
    Total = 0,
    NextId = 0,
    Dropped = 0,
    Rate = 0,
    StartClock = os.clock(),
    StartTime = os.date("%Y-%m-%d %H:%M:%S"),
    PausedTotal = 0,
    StopClock = nil,
    Note = nil,
    ViewText = ""
}

--=======================================================
-- COLORS
--=======================================================

local C = {
    Background = Color3.fromRGB(8, 12, 10),
    Panel = Color3.fromRGB(15, 22, 18),
    Panel2 = Color3.fromRGB(21, 31, 24),
    Panel3 = Color3.fromRGB(27, 42, 31),
    Green = Color3.fromRGB(47, 255, 119),
    GreenDark = Color3.fromRGB(20, 160, 70),
    Text = Color3.fromRGB(231, 245, 234),
    Muted = Color3.fromRGB(125, 153, 132),
    Red = Color3.fromRGB(255, 85, 85),
    Yellow = Color3.fromRGB(255, 208, 95),
    Blue = Color3.fromRGB(100, 170, 255),
    Border = Color3.fromRGB(40, 76, 49)
}

--=======================================================
-- UTILITIES
--=======================================================

local function safe(fn, fallback)
    local ok, result = pcall(fn)
    if ok then
        return result
    end
    return fallback
end

local function make(class, properties, parent)
    local obj = Instance.new(class)

    for key, value in pairs(properties or {}) do
        obj[key] = value
    end

    obj.Parent = parent
    return obj
end

local function round(obj, radius)
    make("UICorner", {
        CornerRadius = UDim.new(0, radius or 8)
    }, obj)
end

local function stroke(obj, color, thickness)
    make("UIStroke", {
        Color = color or C.Border,
        Thickness = thickness or 1,
        Transparency = 0.1
    }, obj)
end

local function button(parent, text, size, position, color)
    local obj = make("TextButton", {
        Size = size,
        Position = position,
        BackgroundColor3 = color or C.Panel2,
        BorderSizePixel = 0,
        Text = text,
        TextColor3 = C.Text,
        TextSize = 12,
        Font = Enum.Font.GothamBold,
        AutoButtonColor = true
    }, parent)

    round(obj, 7)
    return obj
end

local function label(parent, text, size, position, color, textSize)
    return make("TextLabel", {
        Size = size,
        Position = position,
        BackgroundTransparency = 1,
        Text = text,
        TextColor3 = color or C.Text,
        TextSize = textSize or 11,
        Font = Enum.Font.Gotham,
        TextWrapped = true,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextYAlignment = Enum.TextYAlignment.Center
    }, parent)
end

local function box(parent, size, position, color)
    local obj = make("Frame", {
        Size = size,
        Position = position,
        BackgroundColor3 = color or C.Panel,
        BorderSizePixel = 0
    }, parent)

    round(obj, 9)
    return obj
end

local function clear(parent)
    for _, child in ipairs(parent:GetChildren()) do
        if child:IsA("GuiObject")
            and not child:IsA("UIListLayout")
            and not child:IsA("UIPadding") then
            child:Destroy()
        end
    end
end

local function path(obj)
    return safe(function()
        return obj:GetFullName()
    end, obj.Name)
end

local function read(obj, property)
    return safe(function()
        return obj[property]
    end, "<Unavailable>")
end

local function clipboard(text)
    if typeof(setclipboard) == "function" then
        return pcall(setclipboard, tostring(text))
    end

    if typeof(toclipboard) == "function" then
        return pcall(toclipboard, tostring(text))
    end

    return false
end

local function timeString()
    return os.date("%Y-%m-%d %H:%M:%S")
end

local function countTable(t)
    local count = 0
    for _ in pairs(t) do
        count += 1
    end
    return count
end

--=======================================================
-- VALUE FORMATTER
--=======================================================

local function formatValue(value, depth, seen)
    depth = depth or 0
    seen = seen or {}

    local kind = typeof(value)

    if kind == "Instance" then
        return path(value) .. " <Instance:" .. value.ClassName .. ">"
    end

    if kind ~= "table" then
        return tostring(value) .. " <" .. kind .. ">"
    end

    if seen[value] then
        return "{Circular Reference}"
    end

    if depth >= CONFIG.MaxArgumentDepth then
        return "{Depth Limit}"
    end

    seen[value] = true

    local result = {}
    local count = 0

    for k, v in pairs(value) do
        count += 1

        if count > CONFIG.MaxTableEntries then
            table.insert(result, "... More entries omitted")
            break
        end

        table.insert(
            result,
            "[" .. tostring(k) .. "] = "
                .. formatValue(v, depth + 1, seen)
        )
    end

    seen[value] = nil

    return "{\n  " .. table.concat(result, ",\n  ") .. "\n}"
end

local function argumentDump(args, argumentCount)
    local result = {}

    for i = 1, argumentCount do
        local value = args[i]

        table.insert(result,
            "ARGUMENT " .. i
            .. "\nTYPE: " .. typeof(value)
            .. "\nVALUE: " .. formatValue(value)
        )
    end

    if argumentCount == 0 then
        return "No arguments were supplied."
    end

    return table.concat(result, "\n\n")
end

--=======================================================
-- GUI ROOT
--=======================================================

local gui = make("ScreenGui", {
    Name = "DRIVEN_TOOL",
    ResetOnSpawn = false,
    DisplayOrder = 999,
    ZIndexBehavior = Enum.ZIndexBehavior.Sibling
}, PlayerGui)

local main = make("Frame", {
    Name = "Main",
    Size = UDim2.fromOffset(350, 470),
    Position = UDim2.new(0.5, -175, 0.5, -235),
    BackgroundColor3 = C.Background,
    BorderSizePixel = 0,
    ClipsDescendants = true
}, gui)

round(main, 14)
stroke(main, C.GreenDark, 1)

make("UISizeConstraint", {
    MinSize = Vector2.new(285, 350),
    MaxSize = Vector2.new(550, 750)
}, main)

--=======================================================
-- HEADER
--=======================================================

local header = box(
    main,
    UDim2.new(1, 0, 0, 47),
    UDim2.new(),
    C.Panel
)

local title = label(
    header,
    "DRIVEN TOOL",
    UDim2.new(0.7, 0, 0, 24),
    UDim2.new(0, 13, 0, 5),
    C.Green,
    16
)

title.Font = Enum.Font.GothamBlack

label(
    header,
    "ULTIMATE INSPECTION SUITE",
    UDim2.new(0.8, 0, 0, 12),
    UDim2.new(0, 14, 0, 28),
    C.Muted,
    8
)

local minimize = button(
    header,
    "−",
    UDim2.fromOffset(29, 27),
    UDim2.new(1, -65, 0, 9)
)

minimize.TextSize = 19

local close = button(
    header,
    "×",
    UDim2.fromOffset(29, 27),
    UDim2.new(1, -32, 0, 9)
)

close.TextColor3 = C.Red
close.TextSize = 18

local accent = make("Frame", {
    Position = UDim2.new(0, 12, 1, -2),
    Size = UDim2.new(1, -24, 0, 2),
    BackgroundColor3 = C.Green,
    BorderSizePixel = 0
}, header)

round(accent, 2)

--=======================================================
-- FLOATING RESTORE ICON
--=======================================================

local restore = button(
    gui,
    "D",
    UDim2.fromOffset(49, 49),
    UDim2.new(0.5, -24, 0, 12),
    C.Panel
)

restore.TextColor3 = C.Green
restore.TextSize = 21
restore.Font = Enum.Font.GothamBlack
restore.Visible = false
restore.Active = true
stroke(restore, C.Green, 1)

--=======================================================
-- TABS
--=======================================================

local tabs = box(
    main,
    UDim2.new(1, -16, 0, 36),
    UDim2.new(0, 8, 0, 54),
    C.Panel
)

local explorerTab = button(
    tabs,
    "EXPLORER",
    UDim2.new(0.5, -3, 1, -6),
    UDim2.new(0, 3, 0, 3),
    C.GreenDark
)

local remoteTab = button(
    tabs,
    "REMOTE SPY",
    UDim2.new(0.5, -3, 1, -6),
    UDim2.new(0.5, 0, 0, 3)
)

local content = make("Frame", {
    Position = UDim2.new(0, 0, 0, 98),
    Size = UDim2.new(1, 0, 1, -98),
    BackgroundTransparency = 1
}, main)

local explorerPage = make("Frame", {
    Size = UDim2.fromScale(1, 1),
    BackgroundTransparency = 1
}, content)

local remotePage = make("Frame", {
    Size = UDim2.fromScale(1, 1),
    BackgroundTransparency = 1,
    Visible = false
}, content)

--=======================================================
-- SEARCH INPUT
--=======================================================

local function searchBox(parent, placeholder, position, size)
    local input = make("TextBox", {
        Position = position,
        Size = size,
        BackgroundColor3 = C.Panel,
        BorderSizePixel = 0,
        PlaceholderText = placeholder,
        PlaceholderColor3 = C.Muted,
        Text = "",
        TextColor3 = C.Text,
        Font = Enum.Font.Gotham,
        TextSize = 11,
        ClearTextOnFocus = false
    }, parent)

    round(input, 8)
    stroke(input, C.Border)

    return input
end

--=======================================================
-- EXPLORER UI
--=======================================================

local search = searchBox(
    explorerPage,
    "Search instances by name or class...",
    UDim2.new(0, 8, 0, 6),
    UDim2.new(1, -16, 0, 32)
)

local tree = make("ScrollingFrame", {
    Position = UDim2.new(0, 8, 0, 45),
    Size = UDim2.new(1, -16, 0, 165),
    BackgroundColor3 = C.Panel,
    BorderSizePixel = 0,
    ScrollBarThickness = 3,
    ScrollBarImageColor3 = C.Green,
    CanvasSize = UDim2.new()
}, explorerPage)

round(tree, 8)

local treeLayout = make("UIListLayout", {
    Padding = UDim.new(0, 2),
    SortOrder = Enum.SortOrder.LayoutOrder
}, tree)

local treeFooter = label(
    explorerPage,
    "SELECT AN OBJECT TO INSPECT",
    UDim2.new(1, -16, 0, 17),
    UDim2.new(0, 10, 0, 212),
    C.Green,
    9
)

treeFooter.Font = Enum.Font.GothamBold

local details = make("ScrollingFrame", {
    Position = UDim2.new(0, 8, 0, 232),
    Size = UDim2.new(1, -16, 1, -240),
    BackgroundColor3 = C.Panel,
    BorderSizePixel = 0,
    ScrollBarThickness = 3,
    ScrollBarImageColor3 = C.Green,
    CanvasSize = UDim2.new()
}, explorerPage)

round(details, 8)

local detailLayout = make("UIListLayout", {
    Padding = UDim.new(0, 4),
    SortOrder = Enum.SortOrder.LayoutOrder
}, details)

local function updateCanvas(frame, layout)
    frame.CanvasSize = UDim2.new(
        0, 0, 0, layout.AbsoluteContentSize.Y + 10
    )
end

treeLayout:GetPropertyChangedSignal("AbsoluteContentSize"):Connect(function()
    updateCanvas(tree, treeLayout)
end)

detailLayout:GetPropertyChangedSignal("AbsoluteContentSize"):Connect(function()
    updateCanvas(details, detailLayout)
end)

--=======================================================
-- INSPECTOR
--=======================================================

local function inspect(obj)
    if not obj then return end

    STATE.Selected = obj
    clear(details)

    local function property(name, value)
        local row = make("Frame", {
            Size = UDim2.new(1, -8, 0, 42),
            BackgroundColor3 = C.Panel2,
            BorderSizePixel = 0
        }, details)

        round(row, 6)

        label(
            row,
            name,
            UDim2.new(1, -12, 0, 15),
            UDim2.new(0, 7, 0, 3),
            C.Green,
            9
        )

        label(
            row,
            tostring(value),
            UDim2.new(1, -12, 0, 20),
            UDim2.new(0, 7, 0, 19),
            C.Text,
            10
        )
    end

    local children = safe(function()
        return obj:GetChildren()
    end, {})

    local descendants = safe(function()
        return obj:GetDescendants()
    end, {})

    property("NAME", obj.Name)
    property("CLASS", obj.ClassName)
    property("FULL PATH", path(obj))
    property("PARENT", obj.Parent and path(obj.Parent) or "None")
    property("DIRECT CHILDREN", #children)
    property("DESCENDANTS", #descendants)
    property("ARCHIVABLE", read(obj, "Archivable"))

    if obj:IsA("BasePart") then
        property("POSITION", read(obj, "Position"))
        property("SIZE", read(obj, "Size"))
        property("ORIENTATION", read(obj, "Orientation"))
        property("COLOR", read(obj, "Color"))
        property("MATERIAL", read(obj, "Material"))
        property("TRANSPARENCY", read(obj, "Transparency"))
        property("ANCHORED", read(obj, "Anchored"))
        property("CAN COLLIDE", read(obj, "CanCollide"))
        property("CAN TOUCH", read(obj, "CanTouch"))
        property("CAN QUERY", read(obj, "CanQuery"))
        property("MASS", read(obj, "AssemblyMass"))
        property("VELOCITY", read(obj, "AssemblyLinearVelocity"))
    end

    if obj:IsA("GuiObject") then
        property("GUI SIZE", read(obj, "Size"))
        property("GUI POSITION", read(obj, "Position"))
        property("VISIBLE", read(obj, "Visible"))
        property("Z INDEX", read(obj, "ZIndex"))
        property("ANCHOR POINT", read(obj, "AnchorPoint"))
        property("BACKGROUND COLOR", read(obj, "BackgroundColor3"))
        property("BACKGROUND TRANSPARENCY", read(obj, "BackgroundTransparency"))
    end

    if obj:IsA("TextLabel") or obj:IsA("TextButton")
        or obj:IsA("TextBox") then
        property("TEXT", read(obj, "Text"))
        property("TEXT SIZE", read(obj, "TextSize"))
        property("TEXT COLOR", read(obj, "TextColor3"))
        property("FONT", read(obj, "Font"))
    end

    if obj:IsA("Humanoid") then
        property("HEALTH", read(obj, "Health"))
        property("MAX HEALTH", read(obj, "MaxHealth"))
        property("WALK SPEED", read(obj, "WalkSpeed"))
        property("JUMP POWER", read(obj, "JumpPower"))
        property("HIP HEIGHT", read(obj, "HipHeight"))
        property("CURRENT STATE", safe(function()
            return obj:GetState()
        end, "Unavailable"))
    end

    if obj:IsA("ValueBase") then
        property("VALUE", read(obj, "Value"))
    end

    if obj:IsA("RemoteEvent") then
        property("REMOTE TYPE", "RemoteEvent")
        property("DIRECTION", "Client can observe OnClientEvent")
    elseif obj:IsA("RemoteFunction") then
        property("REMOTE TYPE", "RemoteFunction")
        property("DIRECTION", "Invocation details are not monitored")
    end

    local attributes = safe(function()
        return obj:GetAttributes()
    end, {})

    property("ATTRIBUTE COUNT", countTable(attributes))

    for name, value in pairs(attributes) do
        property("ATTRIBUTE: " .. name, formatValue(value))
    end

    local tags = safe(function()
        return CollectionService:GetTags(obj)
    end, {})

    property(
        "COLLECTION TAGS",
        #tags > 0 and table.concat(tags, ", ") or "None"
    )

    local classCounts = {}

    for _, child in ipairs(children) do
        classCounts[child.ClassName] =
            (classCounts[child.ClassName] or 0) + 1
    end

    local classSummary = {}

    for class, count in pairs(classCounts) do
        table.insert(classSummary, class .. ": " .. count)
    end

    property(
        "CHILD CLASS SUMMARY",
        #classSummary > 0 and table.concat(classSummary, " | ") or "Empty"
    )

    local fav = button(
        details,
        STATE.Favorites[obj] and "★ REMOVE FAVORITE" or "☆ ADD FAVORITE",
        UDim2.new(1, -8, 0, 32),
        UDim2.new(),
        C.Panel3
    )

    fav.TextColor3 = C.Green

    fav.MouseButton1Click:Connect(function()
        STATE.Favorites[obj] = not STATE.Favorites[obj]
        fav.Text = STATE.Favorites[obj]
            and "★ REMOVE FAVORITE"
            or "☆ ADD FAVORITE"
    end)

    local copyPath = button(
        details,
        "COPY FULL PATH",
        UDim2.new(1, -8, 0, 32),
        UDim2.new(),
        C.GreenDark
    )

    copyPath.MouseButton1Click:Connect(function()
        local ok = clipboard(path(obj))
        copyPath.Text = ok and "COPIED!" or "CLIPBOARD UNAVAILABLE"
    end)
end

--=======================================================
-- EXPLORER TREE
--=======================================================

local serviceNames = {
    "Workspace",
    "Players",
    "ReplicatedStorage",
    "ReplicatedFirst",
    "Lighting",
    "SoundService",
    "StarterGui",
    "StarterPack",
    "StarterPlayer",
    "Teams",
    "Chat",
    "TextChatService",
    "CollectionService",
    "CoreGui"
}

local function serviceIcon(obj)
    if obj:IsA("RemoteEvent") then return "RE" end
    if obj:IsA("RemoteFunction") then return "RF" end
    if obj:IsA("Script") then return "SC" end
    if obj:IsA("LocalScript") then return "LS" end
    if obj:IsA("ModuleScript") then return "MS" end
    if obj:IsA("BasePart") then return "PT" end
    if obj:IsA("Model") then return "MD" end
    if obj:IsA("GuiObject") then return "UI" end
    if #obj:GetChildren() > 0 then return "▸" end
    return "•"
end

local renderTree

local function addTreeRow(obj, depth)
    local isExpanded = STATE.Expanded[obj] == true
    local hasChildren = #obj:GetChildren() > 0

    local text = string.rep("  ", math.min(depth, 8))
        .. serviceIcon(obj) .. "  " .. obj.Name

    local b = button(
        tree,
        text,
        UDim2.new(1, -6, 0, 27),
        UDim2.new(),
        STATE.Selected == obj and C.Panel3 or C.Panel
    )

    b.TextXAlignment = Enum.TextXAlignment.Left
    b.TextSize = 10

    if obj:IsA("RemoteEvent") or obj:IsA("RemoteFunction") then
        b.TextColor3 = C.Green
    elseif obj:IsA("Script") or obj:IsA("LocalScript")
        or obj:IsA("ModuleScript") then
        b.TextColor3 = C.Yellow
    end

    b.MouseButton1Click:Connect(function()
        inspect(obj)

        if hasChildren then
            STATE.Expanded[obj] = not STATE.Expanded[obj]
            renderTree()
        end
    end)
end

renderTree = function()
    clear(tree)

    local query = string.lower(STATE.Search)
    local count = 0

    if query ~= "" then
        for _, serviceName in ipairs(serviceNames) do
            local service = safe(function()
                return game:GetService(serviceName)
            end, nil)

            if service then
                if string.find(string.lower(service.Name), query, 1, true) then
                    addTreeRow(service, 0)
                    count += 1
                end

                for _, obj in ipairs(service:GetDescendants()) do
                    if count >= CONFIG.MaxTreeItems then break end

                    local matches =
                        string.find(string.lower(obj.Name), query, 1, true)
                        or string.find(string.lower(obj.ClassName), query, 1, true)

                    if matches then
                        addTreeRow(obj, 0)
                        count += 1
                    end
                end
            end
        end
    else
        local function branch(parent, depth)
            if depth > CONFIG.MaxDepth then return end

            for _, child in ipairs(parent:GetChildren()) do
                if count >= CONFIG.MaxTreeItems then return end

                addTreeRow(child, depth)
                count += 1

                if STATE.Expanded[child] then
                    branch(child, depth + 1)
                end
            end
        end

        for _, name in ipairs(serviceNames) do
            local service = safe(function()
                return game:GetService(name)
            end, nil)

            if service then
                addTreeRow(service, 0)
                count += 1

                if STATE.Expanded[service] then
                    branch(service, 1)
                end
            end
        end
    end

    treeFooter.Text = "DISPLAYING " .. count .. " OBJECTS"
end

search:GetPropertyChangedSignal("Text"):Connect(function()
    STATE.Search = search.Text
    renderTree()
end)

--=======================================================
-- LIVE REMOTE RECORDER
--=======================================================

do
    local TweenService = game:GetService("TweenService")

    ----------------------------------------------------
    -- UI
    ----------------------------------------------------

    local remoteHeader = label(
        remotePage,
        "LIVE REMOTE RECORDER",
        UDim2.new(0.55, 0, 0, 18),
        UDim2.new(0, 10, 0, 3),
        C.Green,
        11
    )

    remoteHeader.Font = Enum.Font.GothamBold

    local unmuteButton = button(
        remotePage,
        "UNMUTE ALL",
        UDim2.fromOffset(100, 18),
        UDim2.new(1, -108, 0, 3),
        C.Panel3
    )

    unmuteButton.TextSize = 8
    unmuteButton.Visible = false

    local statusDot = make("Frame", {
        Size = UDim2.fromOffset(8, 8),
        Position = UDim2.new(0, 11, 0, 26),
        BackgroundColor3 = C.Green,
        BorderSizePixel = 0
    }, remotePage)

    round(statusDot, 4)

    local remoteCounter = label(
        remotePage,
        "RECORDING",
        UDim2.new(1, -30, 0, 16),
        UDim2.new(0, 25, 0, 22),
        C.Green,
        9
    )

    remoteCounter.Font = Enum.Font.GothamBold
    remoteCounter.TextWrapped = false
    remoteCounter.TextTruncate = Enum.TextTruncate.AtEnd

    local remoteSearch = searchBox(
        remotePage,
        "Filter by remote, path or argument...",
        UDim2.new(0, 8, 0, 42),
        UDim2.new(1, -16, 0, 30)
    )

    local remoteList = make("ScrollingFrame", {
        Position = UDim2.new(0, 8, 0, 78),
        Size = UDim2.new(1, -16, 1, -126),
        BackgroundColor3 = C.Panel,
        BorderSizePixel = 0,
        ScrollBarThickness = 3,
        ScrollBarImageColor3 = C.Green,
        CanvasSize = UDim2.new()
    }, remotePage)

    round(remoteList, 8)

    local remoteLayout = make("UIListLayout", {
        Padding = UDim.new(0, 4),
        SortOrder = Enum.SortOrder.LayoutOrder
    }, remoteList)

    remoteLayout:GetPropertyChangedSignal("AbsoluteContentSize"):Connect(function()
        updateCanvas(remoteList, remoteLayout)
    end)

    local emptyLabel = label(
        remotePage,
        "",
        UDim2.new(1, -40, 0, 60),
        UDim2.new(0, 20, 0, 170),
        C.Muted,
        10
    )

    emptyLabel.TextXAlignment = Enum.TextXAlignment.Center

    local bar = make("Frame", {
        Position = UDim2.new(0, 8, 1, -42),
        Size = UDim2.new(1, -16, 0, 32),
        BackgroundTransparency = 1
    }, remotePage)

    local stopButton = button(
        bar,
        "STOP & COPY",
        UDim2.new(0.42, -3, 1, 0),
        UDim2.new(0, 0, 0, 0),
        C.Panel3
    )

    local reportButton = button(
        bar,
        "REPORT",
        UDim2.new(0.30, -3, 1, 0),
        UDim2.new(0.42, 0, 0, 0),
        C.GreenDark
    )

    local clearButton = button(
        bar,
        "CLEAR",
        UDim2.new(0.28, 0, 1, 0),
        UDim2.new(0.72, 0, 0, 0),
        C.Panel2
    )

    -- Full-screen viewer for one event or the whole report.
    local viewPage = make("Frame", {
        Size = UDim2.fromScale(1, 1),
        BackgroundColor3 = C.Background,
        BorderSizePixel = 0,
        Visible = false,
        Active = true
    }, remotePage)

    local viewTitle = label(
        viewPage,
        "",
        UDim2.new(1, -16, 0, 18),
        UDim2.new(0, 10, 0, 4),
        C.Green,
        10
    )

    viewTitle.Font = Enum.Font.GothamBold

    local viewBox = make("TextBox", {
        Position = UDim2.new(0, 8, 0, 26),
        Size = UDim2.new(1, -16, 1, -76),
        BackgroundColor3 = C.Panel,
        BorderSizePixel = 0,
        Text = "",
        TextColor3 = C.Text,
        TextSize = 10,
        Font = Enum.Font.Code,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextYAlignment = Enum.TextYAlignment.Top,
        TextWrapped = false,
        ClearTextOnFocus = false,
        MultiLine = true
    }, viewPage)

    round(viewBox, 8)
    stroke(viewBox, C.Border)

    local viewCopy = button(
        viewPage,
        "COPY",
        UDim2.new(0.48, -4, 0, 34),
        UDim2.new(0, 8, 1, -42),
        C.GreenDark
    )

    local viewBack = button(
        viewPage,
        "BACK",
        UDim2.new(0.48, -4, 0, 34),
        UDim2.new(0.52, 0, 1, -42)
    )

    ----------------------------------------------------
    -- HELPERS
    ----------------------------------------------------

    -- Seconds of actual recording time (paused time is not counted).
    local function activeClock()
        local reference = os.clock()

        if not STATE.Recording and STATE.StopClock then
            reference = STATE.StopClock
        end

        return reference - STATE.StartClock - STATE.PausedTotal
    end

    -- Deterministic fingerprint of one argument. Tables are walked with
    -- sorted keys so the same data always produces the same fingerprint.
    local function signature(value, depth, seen)
        local kind = typeof(value)

        if kind == "Instance" then
            return "I:" .. path(value)
        end

        if kind ~= "table" then
            return kind .. ":" .. tostring(value)
        end

        if seen[value] then
            return "{cycle}"
        end

        if depth >= CONFIG.MaxArgumentDepth then
            return "{deep}"
        end

        seen[value] = true

        local keys = {}

        for k in pairs(value) do
            keys[#keys + 1] = k
        end

        table.sort(keys, function(a, b)
            return tostring(a) < tostring(b)
        end)

        local parts = {}

        for i = 1, math.min(#keys, CONFIG.MaxTableEntries) do
            local k = keys[i]
            parts[i] = tostring(k) .. "=" .. signature(value[k], depth + 1, seen)
        end

        seen[value] = nil

        return "{" .. table.concat(parts, ",") .. "}"
    end

    local function previewValue(v)
        local kind = typeof(v)

        if kind == "string" then
            local s = #v > 28 and (string.sub(v, 1, 28) .. "...") or v
            local clean = string.gsub(s, "[\r\n]", " ")
            return '"' .. clean .. '"'
        elseif kind == "Instance" then
            return v.Name
        elseif kind == "table" then
            return "{" .. countTable(v) .. " entries}"
        end

        return tostring(v)
    end

    local function makePreview(args)
        if args.n == 0 then
            return "(no arguments)"
        end

        local parts = {}

        for i = 1, math.min(args.n, 4) do
            parts[i] = previewValue(args[i])
        end

        local text = table.concat(parts, ", ")

        if args.n > 4 then
            text = text .. ", ..."
        end

        return text
    end

    local function infoText(entry)
        return entry.Class
            .. "  •  " .. entry.ArgumentCount .. " ARGS"
            .. "  •  FIRST +" .. string.format("%.1f", entry.FirstAt) .. "s"
            .. "  •  LAST +" .. string.format("%.1f", entry.LastAt) .. "s"
    end

    local function flash(frame)
        frame.BackgroundColor3 = C.GreenDark

        TweenService:Create(
            frame,
            TweenInfo.new(0.6),
            { BackgroundColor3 = C.Panel2 }
        ):Play()
    end

    local function matchesFilter(entry)
        local query = string.lower(STATE.RemoteSearch)

        return query == ""
            or string.find(entry.SearchText, query, 1, true) ~= nil
    end

    local function updateMuteButton()
        local n = 0

        for _ in pairs(STATE.Muted) do
            n += 1
        end

        unmuteButton.Visible = n > 0
        unmuteButton.Text = "UNMUTE ALL (" .. n .. ")"
    end

    local function styleStopButton()
        if STATE.Recording then
            stopButton.Text = "STOP & COPY"
            stopButton.TextColor3 = C.Red
        else
            stopButton.Text = "RESUME"
            stopButton.TextColor3 = C.Green
        end
    end

    local function setStatus()
        local text

        if STATE.Recording then
            text = "REC   "
                .. STATE.NextId .. " UNIQUE  |  "
                .. STATE.Total .. " TOTAL  |  "
                .. STATE.Rate .. "/S"
            remoteCounter.TextColor3 = C.Green
        else
            text = "STOPPED   "
                .. (STATE.Note or (STATE.NextId .. " UNIQUE  |  " .. STATE.Total .. " TOTAL"))
            remoteCounter.TextColor3 = C.Red
            statusDot.BackgroundColor3 = C.Red
        end

        if STATE.Dropped > 0 then
            text = text .. "  |  " .. STATE.Dropped .. " DROPPED"
        end

        remoteCounter.Text = text
    end

    ----------------------------------------------------
    -- REPORTS
    ----------------------------------------------------

    local function entryReport(entry)
        return table.concat({
            "--------------------------------------------------",
            "EVENT #" .. entry.Id .. "   (seen " .. entry.Count .. "x)",
            "--------------------------------------------------",
            "REMOTE NAME: " .. entry.Name,
            "REMOTE CLASS: " .. entry.Class,
            "REMOTE PATH: " .. entry.Path,
            "REMOTE PARENT: " .. entry.Parent,
            "FIRST SEEN: " .. entry.Time
                .. string.format("  (+%.2fs)", entry.FirstAt),
            string.format("LAST SEEN: +%.2fs", entry.LastAt),
            "TIMES SEEN: " .. entry.Count,
            "ARGUMENT COUNT: " .. entry.ArgumentCount,
            "",
            entry.Arguments,
            ""
        }, "\n")
    end

    local function fullReport()
        local lines = {
            "==================================================",
            "      DRIVEN TOOL - REMOTE EVENT RECORDING",
            "==================================================",
            "STARTED: " .. STATE.StartTime,
            "REPORT CREATED: " .. timeString(),
            string.format("RECORDED TIME: %.1f seconds", activeClock()),
            "STATUS: " .. (STATE.Recording and "RECORDING" or "STOPPED"),
            "DEDUPE MODE: " .. (
                CONFIG.DedupeByRemoteOnly
                    and "ONE ENTRY PER REMOTE"
                    or "ONE ENTRY PER UNIQUE REMOTE + ARGUMENTS"
            ),
            "TOTAL EVENTS SEEN: " .. STATE.Total,
            "UNIQUE EVENTS LOGGED: " .. STATE.NextId,
            "DUPLICATES MERGED: " .. math.max(0, STATE.Total - STATE.NextId)
        }

        if STATE.Dropped > 0 then
            table.insert(
                lines,
                "OLDEST ENTRIES DROPPED (LOG LIMIT): " .. STATE.Dropped
            )
        end

        local muted = {}

        for mutedPath in pairs(STATE.Muted) do
            table.insert(muted, mutedPath)
        end

        if #muted > 0 then
            table.insert(lines, "MUTED REMOTES: " .. table.concat(muted, ", "))
        end

        table.insert(lines, "")

        if #STATE.Logs == 0 then
            table.insert(lines, "No events were recorded.")
        else
            for _, entry in ipairs(STATE.Logs) do
                table.insert(lines, entryReport(entry))
            end
        end

        for _, line in ipairs({
            "---------------- INSPECTION NOTES --------------",
            "This report contains information visible to the client.",
            "A remote path shows where the RemoteEvent exists in the",
            "client-visible hierarchy. It does not identify the server",
            "script that fired it or reveal server-side validation.",
            "",
            "---------------- AI ANALYSIS PROMPT -------------",
            "Analyze these RemoteEvents as a Roblox development/debugging",
            "artifact. For each one explain the name, hierarchy, argument",
            "types, values and likely data structure. Separate observed",
            "facts from guesses, and do not assume the client can control",
            "server-side behavior. Suggest safe ways to document and test",
            "them in an experience I own or am authorized to test.",
            "=================================================="
        }) do
            table.insert(lines, line)
        end

        return table.concat(lines, "\n")
    end

    local function openView(text, title)
        STATE.ViewText = text
        viewTitle.Text = title

        if #text > 15000 then
            viewBox.Text = string.sub(text, 1, 15000)
                .. "\n\n...[TRUNCATED IN VIEW - COPY BUTTON COPIES EVERYTHING]"
        else
            viewBox.Text = text
        end

        viewPage.Visible = true
    end

    ----------------------------------------------------
    -- CARDS
    ----------------------------------------------------

    local function refreshCard(entry)
        local ui = entry.UI

        if not ui or not ui.Frame.Parent then return end

        ui.Badge.Text = "x" .. entry.Count
        ui.Info.Text = infoText(entry)
        flash(ui.Frame)
    end

    local function makeCard(entry)
        local row = make("Frame", {
            Size = UDim2.new(1, -7, 0, 78),
            BackgroundColor3 = C.Panel2,
            BorderSizePixel = 0,
            LayoutOrder = -entry.Id
        }, remoteList)

        round(row, 7)

        local nameLabel = label(
            row,
            "#" .. entry.Id .. "  " .. entry.Name,
            UDim2.new(1, -75, 0, 18),
            UDim2.new(0, 7, 0, 3),
            C.Green,
            11
        )

        nameLabel.Font = Enum.Font.GothamBold
        nameLabel.TextWrapped = false
        nameLabel.TextTruncate = Enum.TextTruncate.AtEnd

        local badge = label(
            row,
            "x" .. entry.Count,
            UDim2.new(0, 62, 0, 18),
            UDim2.new(1, -69, 0, 3),
            C.Yellow,
            11
        )

        badge.Font = Enum.Font.GothamBold
        badge.TextXAlignment = Enum.TextXAlignment.Right

        local preview = label(
            row,
            entry.Preview,
            UDim2.new(1, -14, 0, 15),
            UDim2.new(0, 7, 0, 22),
            C.Text,
            9
        )

        preview.TextWrapped = false
        preview.TextTruncate = Enum.TextTruncate.AtEnd

        local info = label(
            row,
            infoText(entry),
            UDim2.new(1, -14, 0, 13),
            UDim2.new(0, 7, 0, 38),
            C.Muted,
            8
        )

        info.TextWrapped = false
        info.TextTruncate = Enum.TextTruncate.AtEnd

        local pathLabel = label(
            row,
            entry.Path,
            UDim2.new(1, -108, 0, 14),
            UDim2.new(0, 7, 0, 56),
            C.Blue,
            8
        )

        pathLabel.TextWrapped = false
        pathLabel.TextTruncate = Enum.TextTruncate.AtEnd

        local view = button(
            row,
            "VIEW",
            UDim2.fromOffset(42, 22),
            UDim2.new(1, -96, 0, 51),
            C.GreenDark
        )

        view.TextSize = 9

        local mute = button(
            row,
            STATE.Muted[entry.Path] and "MUTED" or "MUTE",
            UDim2.fromOffset(46, 22),
            UDim2.new(1, -52, 0, 51),
            C.Panel3
        )

        mute.TextSize = 9

        view.MouseButton1Click:Connect(function()
            openView(entryReport(entry), "EVENT #" .. entry.Id .. "  -  " .. entry.Name)
        end)

        mute.MouseButton1Click:Connect(function()
            if STATE.Muted[entry.Path] then
                STATE.Muted[entry.Path] = nil
                mute.Text = "MUTE"
            else
                STATE.Muted[entry.Path] = true
                mute.Text = "MUTED"
            end

            updateMuteButton()
        end)

        entry.UI = { Frame = row, Badge = badge, Info = info }

        flash(row)
    end

    local function renderList()
        clear(remoteList)

        for _, entry in ipairs(STATE.Logs) do
            entry.UI = nil
        end

        STATE.Pending = {}

        for i = #STATE.Logs, 1, -1 do
            local entry = STATE.Logs[i]

            if matchesFilter(entry) then
                makeCard(entry)
            end
        end
    end

    ----------------------------------------------------
    -- RECORDING CORE
    ----------------------------------------------------

    local function record(remote, ...)
        if not alive or not STATE.Recording then return end

        local remotePath = path(remote)

        if STATE.Muted[remotePath] then return end

        local args = table.pack(...)
        local key

        if CONFIG.DedupeByRemoteOnly then
            key = remotePath
        else
            local parts = {}

            for i = 1, args.n do
                parts[i] = signature(args[i], 0, {})
            end

            key = remotePath .. "|" .. args.n .. "|" .. table.concat(parts, "\30")

            if #key > 4000 then
                key = string.sub(key, 1, 2000)
                    .. "..." .. #key .. "..."
                    .. string.sub(key, -2000)
            end
        end

        STATE.Total += 1

        local at = activeClock()
        local existing = STATE.Seen[key]

        -- Same event again: do not log it, just count it.
        if existing then
            existing.Count += 1
            existing.LastAt = at
            existing.Dirty = true
            return
        end

        STATE.NextId += 1

        local entry = {
            Id = STATE.NextId,
            Key = key,
            Name = remote.Name,
            Class = remote.ClassName,
            Path = remotePath,
            Parent = remote.Parent and path(remote.Parent) or "None",
            Time = timeString(),
            FirstAt = at,
            LastAt = at,
            Count = 1,
            ArgumentCount = args.n,
            Arguments = argumentDump(args, args.n),
            Preview = makePreview(args),
            Dirty = false
        }

        entry.SearchText = string.lower(
            entry.Name .. " " .. entry.Path .. " " .. entry.Arguments
        )

        -- History limit: drop the oldest unique event.
        if #STATE.Logs >= CONFIG.MaxUniqueLogs then
            local oldest = table.remove(STATE.Logs, 1)

            STATE.Seen[oldest.Key] = nil
            STATE.Dropped += 1
            oldest.Removed = true

            if oldest.UI then
                pcall(function()
                    oldest.UI.Frame:Destroy()
                end)

                oldest.UI = nil
            end
        end

        table.insert(STATE.Logs, entry)
        STATE.Seen[key] = entry

        if #STATE.Pending < 300 then
            table.insert(STATE.Pending, entry)
        end
    end

    ----------------------------------------------------
    -- REMOTE DISCOVERY
    ----------------------------------------------------

    local function trackRemote(obj)
        if not obj:IsA("RemoteEvent") then return end
        if STATE.Connections[obj] then return end

        local ok, connection = pcall(function()
            return obj.OnClientEvent:Connect(function(...)
                pcall(record, obj, ...)
            end)
        end)

        if ok then
            STATE.Connections[obj] = connection
        end
    end

    -- Recording is live from this point on.
    table.insert(STATE.Conns, game.DescendantAdded:Connect(function(obj)
        trackRemote(obj)
    end))

    table.insert(STATE.Conns, game.DescendantRemoving:Connect(function(obj)
        local connection = STATE.Connections[obj]

        if connection then
            connection:Disconnect()
            STATE.Connections[obj] = nil
        end
    end))

    for _, obj in ipairs(game:GetDescendants()) do
        trackRemote(obj)
    end

    ----------------------------------------------------
    -- BUTTONS
    ----------------------------------------------------

    stopButton.MouseButton1Click:Connect(function()
        if STATE.Recording then
            STATE.Recording = false
            STATE.StopClock = os.clock()

            local ok = clipboard(fullReport())

            if ok then
                STATE.Note = "COPIED " .. #STATE.Logs .. " EVENTS"
            else
                STATE.Note = "CLIPBOARD UNAVAILABLE"
                openView(fullReport(), "FULL REPORT (COPY MANUALLY)")
            end
        else
            if STATE.StopClock then
                STATE.PausedTotal += os.clock() - STATE.StopClock
            end

            STATE.StopClock = nil
            STATE.Recording = true
            STATE.Note = nil
        end

        styleStopButton()
        setStatus()
    end)

    reportButton.MouseButton1Click:Connect(function()
        openView(fullReport(), "FULL REPORT")
    end)

    clearButton.MouseButton1Click:Connect(function()
        STATE.Logs = {}
        STATE.Seen = {}
        STATE.Pending = {}
        STATE.Total = 0
        STATE.NextId = 0
        STATE.Dropped = 0
        STATE.Rate = 0
        STATE.Note = nil
        STATE.StartClock = os.clock()
        STATE.PausedTotal = 0
        STATE.StartTime = os.date("%Y-%m-%d %H:%M:%S")

        if STATE.Recording then
            STATE.StopClock = nil
        else
            STATE.StopClock = os.clock()
        end

        clear(remoteList)
        setStatus()
    end)

    unmuteButton.MouseButton1Click:Connect(function()
        STATE.Muted = {}
        updateMuteButton()
        renderList()
    end)

    remoteSearch:GetPropertyChangedSignal("Text"):Connect(function()
        STATE.RemoteSearch = remoteSearch.Text
        renderList()
    end)

    viewCopy.MouseButton1Click:Connect(function()
        local ok = clipboard(STATE.ViewText)

        viewCopy.Text = ok and "COPIED!" or "COPY UNAVAILABLE"

        task.delay(1.5, function()
            if viewCopy.Parent then
                viewCopy.Text = "COPY"
            end
        end)
    end)

    viewBack.MouseButton1Click:Connect(function()
        viewPage.Visible = false
    end)

    ----------------------------------------------------
    -- LIVE UPDATE LOOP
    ----------------------------------------------------

    task.spawn(function()
        local tickCount = 0
        local lastTotal = 0
        local pulse = false

        while alive do
            task.wait(0.2)

            if not alive then break end

            local ok, err = pcall(function()
                tickCount += 1

                -- New cards, a few per tick so a flood cannot freeze the UI.
                local made = 0

                while made < 15 and #STATE.Pending > 0 do
                    local entry = table.remove(STATE.Pending, 1)

                    if not entry.Removed and not entry.UI and matchesFilter(entry) then
                        makeCard(entry)
                    end

                    made += 1
                end

                -- Repeats of an already-logged event only bump its counter.
                for _, entry in ipairs(STATE.Logs) do
                    if entry.Dirty then
                        entry.Dirty = false
                        refreshCard(entry)
                    end
                end

                if tickCount % 5 == 0 then
                    STATE.Rate = math.max(0, STATE.Total - lastTotal)
                    lastTotal = STATE.Total
                end

                pulse = not pulse

                if STATE.Recording then
                    statusDot.BackgroundColor3 = pulse and C.Green or C.GreenDark
                end

                local cards = #remoteList:GetChildren() - 1

                emptyLabel.Visible = cards <= 0

                if #STATE.Logs == 0 then
                    emptyLabel.Text = STATE.Recording
                        and "RECORDING...\nWAITING FOR THE FIRST INCOMING REMOTEEVENT"
                        or "STOPPED\nNO EVENTS WERE RECORDED"
                else
                    emptyLabel.Text = "NO EVENTS MATCH YOUR FILTER"
                end

                remoteTab.Text = "REMOTE SPY  (" .. STATE.Total .. ")"

                setStatus()
            end)

            if not ok then
                warn("[DRIVEN TOOL] update error: " .. tostring(err))
            end
        end
    end)

    ----------------------------------------------------
    -- SHUTDOWN (close button / re-execution)
    ----------------------------------------------------

    shutdown = function()
        alive = false

        for _, connection in pairs(STATE.Connections) do
            pcall(function()
                connection:Disconnect()
            end)
        end

        for _, connection in ipairs(STATE.Conns) do
            pcall(function()
                connection:Disconnect()
            end)
        end

        STATE.Connections = {}
        STATE.Conns = {}

        pcall(function()
            gui:Destroy()
        end)

        if ENV.DRIVEN_TOOL_CLEANUP == shutdown then
            ENV.DRIVEN_TOOL_CLEANUP = nil
        end
    end

    ENV.DRIVEN_TOOL_CLEANUP = shutdown

    styleStopButton()
    updateMuteButton()
    setStatus()
end

--=======================================================
-- TAB SWITCHING
--=======================================================

local function switchTab(name)
    STATE.CurrentTab = name

    explorerPage.Visible = name == "Explorer"
    remotePage.Visible = name == "Remote"

    explorerTab.BackgroundColor3 =
        name == "Explorer" and C.GreenDark or C.Panel2

    remoteTab.BackgroundColor3 =
        name == "Remote" and C.GreenDark or C.Panel2
end

explorerTab.MouseButton1Click:Connect(function()
    switchTab("Explorer")
end)

remoteTab.MouseButton1Click:Connect(function()
    switchTab("Remote")
end)

--=======================================================
-- MINIMIZE / RESTORE
--=======================================================

minimize.MouseButton1Click:Connect(function()
    if STATE.Minimized then return end

    STATE.Minimized = true

    -- Put the floating icon at the top-center every time
    -- the tool is minimized. It can then be dragged.
    restore.Position = UDim2.new(0.5, -24, 0, 12)

    main.Visible = false
    restore.Visible = true
end)

restore.MouseButton1Click:Connect(function()
    STATE.Minimized = false
    main.Visible = true
    restore.Visible = false
end)

close.MouseButton1Click:Connect(function()
    shutdown()
end)

--=======================================================
-- MOBILE DRAGGING
--=======================================================

local function makeDraggable(handle, target)
    local dragging = false
    local dragInput
    local dragStart
    local startPosition

    handle.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1
            or input.UserInputType == Enum.UserInputType.Touch then

            dragging = true
            dragStart = input.Position
            startPosition = target.Position

            input.Changed:Connect(function()
                if input.UserInputState == Enum.UserInputState.End then
                    dragging = false
                end
            end)
        end
    end)

    handle.InputChanged:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseMovement
            or input.UserInputType == Enum.UserInputType.Touch then
            dragInput = input
        end
    end)

    table.insert(STATE.Conns, UIS.InputChanged:Connect(function(input)
        if dragging and input == dragInput then
            local delta = input.Position - dragStart

            target.Position = UDim2.new(
                startPosition.X.Scale,
                startPosition.X.Offset + delta.X,
                startPosition.Y.Scale,
                startPosition.Y.Offset + delta.Y
            )
        end
    end))
end

makeDraggable(header, main)
makeDraggable(restore, restore)

--=======================================================
-- INITIALIZE
--=======================================================

STATE.Expanded[workspace] = true

renderTree()
switchTab("Explorer")

print("======================================")
print("       DRIVEN TOOL ULTIMATE 5.0")
print("======================================")
print("Explorer: READY")
print("Remote Recorder: RECORDING NOW")
print("Duplicate events are merged into one entry")
print("Tap STOP & COPY to copy every event")
print("======================================")
