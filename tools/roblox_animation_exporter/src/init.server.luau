local HttpService = game:GetService("HttpService")
local Selection = game:GetService("Selection")
local Capture = require(script.Capture)

local EXPORT_URL = "http://127.0.0.1:43761/export"
local toolbar = plugin:CreateToolbar("Luduvo")
local toolbarButton = toolbar:CreateButton("ExportToLuduvo", "Export a Roblox animation for Luduvo", "", "Export to Luduvo")
toolbarButton.ClickableWhenViewportHidden = true

local widgetInfo = DockWidgetPluginGuiInfo.new(Enum.InitialDockState.Float, false, false, 420, 260, 315, 230)
local widget = plugin:CreateDockWidgetPluginGuiAsync("LuduvoAnimationExporter", widgetInfo)
widget.Title = "Export to Luduvo"

local panel = Instance.new("Frame")
panel.Size = UDim2.fromScale(1, 1)
panel.BorderSizePixel = 0
panel.BackgroundColor3 = Color3.fromRGB(30, 34, 41)
panel.Parent = widget

local function label(text, y, height)
    local item = Instance.new("TextLabel")
    item.Position = UDim2.fromOffset(12, y)
    item.Size = UDim2.new(1, -24, 0, height)
    item.BackgroundTransparency = 1
    item.Font = Enum.Font.SourceSans
    item.TextSize = 16
    item.TextColor3 = Color3.fromRGB(230, 235, 244)
    item.TextWrapped = true
    item.TextXAlignment = Enum.TextXAlignment.Left
    item.TextYAlignment = Enum.TextYAlignment.Top
    item.Text = text
    item.Parent = panel
    return item
end

label("Select the R6 rig and its saved KeyframeSequence in Explorer.", 12, 40)
local keyField = Instance.new("TextBox")
keyField.Position = UDim2.fromOffset(12, 58)
keyField.Size = UDim2.new(1, -24, 0, 34)
keyField.BackgroundColor3 = Color3.fromRGB(49, 55, 66)
keyField.BorderSizePixel = 0
keyField.TextColor3 = Color3.fromRGB(230, 235, 244)
keyField.PlaceholderColor3 = Color3.fromRGB(173, 184, 200)
keyField.Font = Enum.Font.Code
keyField.TextSize = 16
keyField.PlaceholderText = "Pairing code from the local helper"
keyField.Text = ""
keyField.ClearTextOnFocus = false
keyField.Parent = panel

local exportButton = Instance.new("TextButton")
exportButton.Position = UDim2.fromOffset(12, 103)
exportButton.Size = UDim2.fromOffset(154, 34)
exportButton.BackgroundColor3 = Color3.fromRGB(54, 121, 206)
exportButton.BorderSizePixel = 0
exportButton.TextColor3 = Color3.new(1, 1, 1)
exportButton.Font = Enum.Font.SourceSansSemibold
exportButton.TextSize = 17
exportButton.Text = "Export GLB"
exportButton.Parent = panel

local status = label("Start the local helper to get a pairing code.", 149, 96)
local busy = false

local function requestExport()
    local key = keyField.Text:match("^%s*(%x+)%s*$")
    assert(key and #key == 24, "Enter the pairing code printed by the local helper.")
    local animation = Capture.selection(Selection:Get())
    local sent, response = pcall(function()
        return HttpService:RequestAsync({
            Url = EXPORT_URL,
            Method = "POST",
            Headers = {
                ["Content-Type"] = "application/json",
                ["X-Luduvo-Export-Key"] = key,
            },
            Body = HttpService:JSONEncode(animation),
        })
    end)
    if not sent then
        error("Could not reach the local helper. Check that it is running and Studio has permission to reach 127.0.0.1.")
    end

    local decoded, result = pcall(function()
        return HttpService:JSONDecode(response.Body)
    end)
    if not decoded or type(result) ~= "table" then
        error("The local helper did not return a valid response.")
    end
    if not response.Success then
        error(result.error or ("The helper rejected the export (" .. response.StatusCode .. ")."))
    end

    print("[Export to Luduvo] Saved " .. result.file .. ". Expected clip path: " .. result.ozz)
    for _, message in result.warnings do
        warn("[Export to Luduvo] " .. message)
    end
    return "Saved " .. result.file .. ". Import it as a rig in Luduvo."
end

toolbarButton.Click:Connect(function()
    widget.Enabled = not widget.Enabled
end)

exportButton.Activated:Connect(function()
    if busy then
        return
    end
    busy = true
    exportButton.Text = "Exporting…"
    status.Text = "Reading the selected rig and sequence…"
    local ok, message = pcall(requestExport)
    status.Text = if ok then message else tostring(message):gsub("^.-:%d+:%s*", "")
    exportButton.Text = "Export GLB"
    busy = false
end)
