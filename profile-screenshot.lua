--[[
	Profile Screenshot  -  plugin for Avatar Studio (lyraEz/Avatar-Studio-Plugins)

	Draws a Roblox mobile "Profile" page (3D avatar, headshot, name, friends /
	followers / following, bio, buttons, Currently Wearing) at an iPhone screen
	size and screenshots it.

	Install: put this file in  workspace/Avatar-copier plugins/  and open the
	Plugins tab (or tap "Check the folder"), or upload it to GitHub and install
	it with its raw link.
]]

local Players = game:GetService("Players")
local HttpService = game:GetService("HttpService")
local ContentProvider = game:GetService("ContentProvider")
local StarterGui = game:GetService("StarterGui")

local function service(name)
	local ok, s = pcall(game.GetService, game, name)
	if ok then
		return s
	end
	return nil
end
local AssetService = service("AssetService")
local CaptureService = service("CaptureService")
local CoreGui = service("CoreGui")

----------------------------------------------------------------------
-- Settings
----------------------------------------------------------------------

local SOURCE_WEAR = "Currently wearing (player in this server)"
local SOURCE_USER = "Roblox username"

local OUT_FILE = "PNG file at exact iPhone size"
local OUT_GALLERY = "Roblox Captures gallery"
local OUT_PREVIEW = "Preview only (I screenshot it myself)"

-- w/h = real pixel size, scale = pixels per point, top = status bar height (points)
local DEVICES = {
	{ label = "iPhone 15 / 16 (1179x2556)", w = 1179, h = 2556, scale = 3, top = 54, island = true, home = true },
	{ label = "iPhone 16 Pro (1206x2622)", w = 1206, h = 2622, scale = 3, top = 54, island = true, home = true },
	{ label = "iPhone 15 Pro Max (1290x2796)", w = 1290, h = 2796, scale = 3, top = 54, island = true, home = true },
	{ label = "iPhone 16 Pro Max (1320x2868)", w = 1320, h = 2868, scale = 3, top = 54, island = true, home = true },
	{ label = "iPhone 13 / 14 (1170x2532)", w = 1170, h = 2532, scale = 3, top = 47, island = false, home = true },
	{ label = "iPhone 11 (828x1792)", w = 828, h = 1792, scale = 2, top = 48, island = false, home = true },
	{ label = "iPhone SE (750x1334)", w = 750, h = 1334, scale = 2, top = 20, island = false, home = false },
}
local DEVICE_LABELS = {}
for _, d in ipairs(DEVICES) do
	DEVICE_LABELS[#DEVICE_LABELS + 1] = d.label
end

local function deviceByLabel(label)
	for _, d in ipairs(DEVICES) do
		if d.label == label then
			return d
		end
	end
	return DEVICES[1]
end

local C = {
	page = Color3.fromRGB(18, 18, 21),
	header = Color3.fromRGB(24, 25, 29),
	cardTop = Color3.fromRGB(38, 40, 47),
	cardBottom = Color3.fromRGB(25, 27, 32),
	circle = Color3.fromRGB(40, 42, 49),
	chip = Color3.fromRGB(37, 39, 46),
	chipDim = Color3.fromRGB(29, 30, 35),
	button = Color3.fromRGB(42, 44, 52),
	tile = Color3.fromRGB(58, 60, 67),
	badge = Color3.fromRGB(58, 60, 69),
	text = Color3.fromRGB(255, 255, 255),
	bio = Color3.fromRGB(232, 233, 236),
	sub = Color3.fromRGB(184, 186, 194),
	dim = Color3.fromRGB(140, 142, 150),
	blue = Color3.fromRGB(102, 153, 255),
}

local function pickFont(...)
	for _, name in ipairs({ ... }) do
		local ok, f = pcall(function()
			return Enum.Font[name]
		end)
		if ok and f then
			return f
		end
	end
	return Enum.Font.SourceSans
end
local F_MED = pickFont("BuilderSansMedium", "GothamMedium")
local F_BOLD = pickFont("BuilderSansBold", "GothamBold")

----------------------------------------------------------------------
-- Small helpers
----------------------------------------------------------------------

local function trim(s)
	return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function sanitize(s)
	return (tostring(s):gsub("[^%w_%-]", "_"))
end

local function fmtCount(n)
	if type(n) ~= "number" then
		return nil
	end
	if n >= 1000000 then
		local s = string.format("%.1f", n / 1000000):gsub("%.0$", "")
		return s .. "M"
	elseif n >= 10000 then
		return math.floor(n / 1000) .. "K"
	elseif n >= 1000 then
		local s = string.format("%.1f", n / 1000):gsub("%.0$", "")
		return s .. "K"
	end
	return tostring(math.floor(n))
end

local function timeText()
	local t = os.date("*t")
	local h = t.hour % 12
	if h == 0 then
		h = 12
	end
	return string.format("%d:%02d", h, t.min)
end

local function new(class, props, parent)
	local inst = Instance.new(class)
	for k, v in pairs(props) do
		inst[k] = v
	end
	if parent then
		inst.Parent = parent
	end
	return inst
end

local function round(parent, px)
	return new("UICorner", { CornerRadius = UDim.new(0, px) }, parent)
end

local function pill(parent)
	return new("UICorner", { CornerRadius = UDim.new(1, 0) }, parent)
end

local function mkText(parent, props)
	local p = {
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		TextColor3 = C.text,
		Font = F_MED,
		TextSize = 14,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Center,
		Text = "",
	}
	for k, v in pairs(props) do
		p[k] = v
	end
	return new("TextLabel", p, parent)
end

local function preload(list, timeout)
	local done = false
	task.spawn(function()
		pcall(function()
			ContentProvider:PreloadAsync(list)
		end)
		done = true
	end)
	local t0 = os.clock()
	while not done and os.clock() - t0 < timeout do
		task.wait(0.1)
	end
end

----------------------------------------------------------------------
-- Roblox web data (needs the executor's request function)
----------------------------------------------------------------------

local function getRequestFn()
	return (syn and syn.request) or (http and http.request) or http_request or request or (fluxus and fluxus.request)
end

-- Tries roblox.com first, then the roproxy.com mirror if that is blocked.
local function httpJson(url)
	local req = getRequestFn()
	if not req then
		return nil
	end
	for _, u in ipairs({ url, (url:gsub("roblox%.com", "roproxy.com")) }) do
		local ok, res = pcall(req, { Url = u, Method = "GET" })
		if ok and type(res) == "table" and res.StatusCode == 200 and res.Body then
			local okj, data = pcall(HttpService.JSONDecode, HttpService, res.Body)
			if okj and type(data) == "table" then
				return data
			end
		end
	end
	return nil
end

local function fetchProfile(userId)
	local jobs = {
		user = "https://users.roblox.com/v1/users/" .. userId,
		friends = "https://friends.roblox.com/v1/users/" .. userId .. "/friends/count",
		followers = "https://friends.roblox.com/v1/users/" .. userId .. "/followers/count",
		following = "https://friends.roblox.com/v1/users/" .. userId .. "/followings/count",
	}
	local results, pending = {}, 0
	for key, url in pairs(jobs) do
		pending += 1
		task.spawn(function()
			results[key] = httpJson(url) or false
			pending -= 1
		end)
	end
	local t0 = os.clock()
	while pending > 0 and os.clock() - t0 < 15 do
		task.wait(0.05)
	end

	local info = {}
	if results.user then
		info.displayName = results.user.displayName
		info.name = results.user.name
		info.description = results.user.description
	end
	if results.friends then
		info.friends = results.friends.count
	end
	if results.followers then
		info.followers = results.followers.count
	end
	if results.following then
		info.following = results.following.count
	end
	return info
end

----------------------------------------------------------------------
-- Avatar sources
----------------------------------------------------------------------

local function prepareModel(model)
	for _, d in ipairs(model:GetDescendants()) do
		if
			d:IsA("BaseScript")
			or d:IsA("Sound")
			or d:IsA("ForceField")
			or d:IsA("Highlight")
			or d:IsA("BillboardGui")
			or d:IsA("ParticleEmitter")
			or d:IsA("Trail")
			or d:IsA("Beam")
		then
			d:Destroy()
		elseif d:IsA("BasePart") then
			d.Anchored = true
		end
	end
	local hum = model:FindFirstChildOfClass("Humanoid")
	if hum then
		pcall(function()
			hum.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
		end)
		pcall(function()
			hum.HealthDisplayType = Enum.HumanoidHealthDisplayType.AlwaysOff
		end)
	end
	local root = model:FindFirstChild("HumanoidRootPart")
	if root then
		model.PrimaryPart = root
	end
	return model
end

local function findPlayer(query)
	local q = query:lower()
	local prefixMatch
	for _, p in ipairs(Players:GetPlayers()) do
		local n, d = p.Name:lower(), p.DisplayName:lower()
		if n == q or d == q then
			return p
		end
		if not prefixMatch and (n:sub(1, #q) == q or d:sub(1, #q) == q) then
			prefixMatch = p
		end
	end
	return prefixMatch
end

-- What a player in this server is wearing right now (copies their live character).
local function avatarFromPlayer(query)
	local plr
	if query == "" then
		plr = Players.LocalPlayer
	else
		plr = findPlayer(query)
	end
	if not plr then
		error("No player matching '" .. query .. "' in this server")
	end
	local char = plr.Character
	if not char then
		error(plr.Name .. " has no character yet")
	end

	local was = char.Archivable
	char.Archivable = true
	local clone = char:Clone()
	char.Archivable = was
	if not clone then
		error("Couldn't copy that character")
	end

	local desc
	local hum = char:FindFirstChildOfClass("Humanoid")
	if hum then
		local ok, d = pcall(function()
			return hum:GetAppliedDescription()
		end)
		if ok and d then
			desc = d
		else
			desc = hum:FindFirstChildOfClass("HumanoidDescription")
		end
	end

	return {
		model = prepareModel(clone),
		userId = plr.UserId,
		name = plr.Name,
		display = plr.DisplayName,
		desc = desc,
	}
end

-- The avatar saved on a Roblox account (looked up by username).
local function avatarFromUsername(username, rigName)
	local okId, userId = pcall(Players.GetUserIdFromNameAsync, Players, username)
	if not okId or type(userId) ~= "number" then
		error("No Roblox user called '" .. username .. "'")
	end
	local okD, desc = pcall(Players.GetHumanoidDescriptionFromUserId, Players, userId)
	if not okD or not desc then
		error("Couldn't load that user's avatar")
	end
	local rig = rigName == "R6" and Enum.HumanoidRigType.R6 or Enum.HumanoidRigType.R15
	local okM, model = pcall(Players.CreateHumanoidModelFromDescription, Players, desc, rig)
	if not okM or not model then
		error("Couldn't build the avatar model")
	end

	local name = username
	local okN, realName = pcall(Players.GetNameFromUserIdAsync, Players, userId)
	if okN and type(realName) == "string" then
		name = realName
	end

	return {
		model = prepareModel(model),
		userId = userId,
		name = name,
		display = name,
		desc = desc,
	}
end

-- Asset ids for the "Currently Wearing" row (accessories, clothes, emotes).
local function collectWorn(desc)
	local ids, seen = {}, {}
	local function add(id)
		id = tonumber(id)
		if id and id > 0 and not seen[id] and #ids < 8 then
			seen[id] = true
			ids[#ids + 1] = id
		end
	end
	if not desc then
		return ids
	end
	pcall(function()
		for _, acc in ipairs(desc:GetAccessories(true)) do
			add(acc.AssetId)
		end
	end)
	for _, prop in ipairs({ "Shirt", "Pants", "GraphicTShirt", "Face", "Head", "Torso", "LeftArm", "RightArm", "LeftLeg", "RightLeg" }) do
		pcall(function()
			add(desc[prop])
		end)
	end
	pcall(function()
		local emotes = desc:GetEmotes()
		for _, e in ipairs(desc:GetEquippedEmotes()) do
			local list = emotes[e.Name]
			if list and list[1] then
				add(list[1])
			end
		end
	end)
	return ids
end

----------------------------------------------------------------------
-- 3D viewports
----------------------------------------------------------------------

local function newViewport(parent, props)
	local p = {
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Ambient = Color3.fromRGB(190, 190, 190),
		LightColor = Color3.fromRGB(170, 170, 170),
		LightDirection = Vector3.new(-0.5, -0.8, 1),
	}
	for k, v in pairs(props or {}) do
		p[k] = v
	end
	return new("ViewportFrame", p, parent)
end

-- kind = "full" (whole body) or "head" (headshot). The camera sits on the -Z
-- side, which is the side a Roblox character's face points to.
local function mountAvatar(vpf, template, kind, aspect, yaw)
	local model = template:Clone()
	model.Parent = vpf
	model:PivotTo(CFrame.Angles(0, math.rad(kind == "full" and yaw or 0), 0))

	local cam = new("Camera", { FieldOfView = 25 }, vpf)
	vpf.CurrentCamera = cam
	local tanHalf = math.tan(math.rad(cam.FieldOfView) / 2)

	if kind == "full" then
		local cf, size = model:GetBoundingBox()
		local vis = size.Y / 0.70 -- avatar fills about 70% of the card height
		local needW = math.max(size.X, size.Z) * 1.15
		if vis * aspect < needW then
			vis = needW / aspect
		end
		local dist = vis / (2 * tanHalf) + size.Z / 2
		local target = cf.Position - Vector3.new(0, 0.03 * vis, 0)
		cam.CFrame = CFrame.lookAt(target + Vector3.new(0, 0, -dist), target)
	else
		local head = model:FindFirstChild("Head")
		if head and head:IsA("BasePart") then
			local h = math.max(head.Size.X, head.Size.Y, head.Size.Z)
			local vis = h * 1.75
			local dist = vis / (2 * tanHalf) + head.Size.Z / 2
			local target = head.Position - Vector3.new(0, h * 0.18, 0)
			cam.CFrame = CFrame.lookAt(target + Vector3.new(0, 0, -dist), target)
		end
	end
end

----------------------------------------------------------------------
-- The profile page (laid out in iPhone points, scaled to fit the screen)
----------------------------------------------------------------------

local function buildPage(p, dev, opts)
	local W, H = dev.w / dev.scale, dev.h / dev.scale
	local vp = workspace.CurrentCamera.ViewportSize
	local fit = math.min(vp.X / W, vp.Y / H)
	local top = dev.top

	local gui = new("ScreenGui", {
		Name = "ProfileScreenshot",
		IgnoreGuiInset = true,
		ResetOnSpawn = false,
		DisplayOrder = 2147483647,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
	})
	pcall(function()
		gui.ScreenInsets = Enum.ScreenInsets.None
	end)
	gui.Parent = Players.LocalPlayer:WaitForChild("PlayerGui")

	local backdrop = new("TextButton", {
		Name = "Backdrop",
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = Color3.new(0, 0, 0),
		BorderSizePixel = 0,
		Text = "",
		AutoButtonColor = false,
	}, gui)

	local page = new("Frame", {
		Name = "Page",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(W, H),
		BackgroundColor3 = C.page,
		BorderSizePixel = 0,
		ClipsDescendants = true,
	}, backdrop)
	new("UIScale", { Scale = fit }, page)

	-- header band + status bar
	new("Frame", {
		Size = UDim2.fromOffset(W, top + 44),
		BackgroundColor3 = C.header,
		BorderSizePixel = 0,
	}, page)

	if opts.statusBar then
		local cy = dev.island and 30 or (top / 2 + 1)
		mkText(page, {
			Text = timeText(),
			Font = F_BOLD,
			TextSize = 16,
			TextXAlignment = Enum.TextXAlignment.Center,
			Position = UDim2.fromOffset(0, cy - 12),
			Size = UDim2.fromOffset(108, 24),
		})
		if dev.island then
			local isl = new("Frame", {
				Position = UDim2.fromOffset((W - 126) / 2, 11),
				Size = UDim2.fromOffset(126, 37),
				BackgroundColor3 = Color3.new(0, 0, 0),
				BorderSizePixel = 0,
			}, page)
			pill(isl)
		end

		-- battery
		local batLeft = W - 51
		local bat = new("Frame", {
			Position = UDim2.fromOffset(batLeft, cy - 6),
			Size = UDim2.fromOffset(25, 12),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
		}, page)
		round(bat, 4)
		new("UIStroke", { Color = C.text, Transparency = 0.55, Thickness = 1 }, bat)
		local fill = new("Frame", {
			Position = UDim2.fromOffset(2, 2),
			Size = UDim2.fromOffset(18, 8),
			BackgroundColor3 = C.text,
			BorderSizePixel = 0,
		}, bat)
		round(fill, 2.5)
		local cap = new("Frame", {
			Position = UDim2.fromOffset(batLeft + 26, cy - 2),
			Size = UDim2.fromOffset(2, 4),
			BackgroundColor3 = C.text,
			BackgroundTransparency = 0.55,
			BorderSizePixel = 0,
		}, page)
		round(cap, 1)

		-- "5G" + signal bars
		mkText(page, {
			Text = "5G",
			Font = F_BOLD,
			TextSize = 13,
			TextXAlignment = Enum.TextXAlignment.Center,
			Position = UDim2.fromOffset(W - 76, cy - 9),
			Size = UDim2.fromOffset(19, 18),
		})
		for i = 1, 4 do
			local bh = 2 + i * 2
			local bar = new("Frame", {
				Position = UDim2.fromOffset(W - 99 + (i - 1) * 4.5, cy + 5 - bh),
				Size = UDim2.fromOffset(3, bh),
				BackgroundColor3 = C.text,
				BorderSizePixel = 0,
			}, page)
			round(bar, 1)
		end
	end

	-- X + title
	for _, rot in ipairs({ 45, -45 }) do
		new("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromOffset(28, top + 22),
			Size = UDim2.fromOffset(25, 2),
			Rotation = rot,
			BackgroundColor3 = C.text,
			BorderSizePixel = 0,
		}, page)
	end
	mkText(page, {
		Text = "Profile",
		Font = F_BOLD,
		TextSize = 17,
		TextXAlignment = Enum.TextXAlignment.Center,
		Position = UDim2.fromOffset(0, top),
		Size = UDim2.fromOffset(W, 44),
	})

	-- avatar card
	local cardTop = top + 44 + 12
	local cardH = math.clamp(math.floor(H * 0.385), 250, 340)
	local CB = cardTop + cardH -- card bottom; everything below is placed from here
	local card = new("Frame", {
		Position = UDim2.fromOffset(16, cardTop),
		Size = UDim2.fromOffset(W - 32, cardH),
		BackgroundColor3 = C.cardTop,
		BorderSizePixel = 0,
	}, page)
	round(card, 12)
	new("UIGradient", { Color = ColorSequence.new(C.cardTop, C.cardBottom), Rotation = 90 }, card)

	local fullVp = newViewport(card)
	round(fullVp, 12)
	mountAvatar(fullVp, p.model, "full", (W - 32) / cardH, opts.yaw)

	local badge = new("Frame", {
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -13, 0, 13),
		Size = UDim2.fromOffset(45, 52),
		BackgroundColor3 = C.badge,
		BorderSizePixel = 0,
	}, card)
	round(badge, 12)
	mkText(badge, {
		Text = "3D",
		Font = F_BOLD,
		TextSize = 18,
		TextXAlignment = Enum.TextXAlignment.Center,
		Size = UDim2.fromScale(1, 1),
	})

	-- headshot circle + presence dot
	local circleY = CB - 23
	local circle = new("Frame", {
		Position = UDim2.fromOffset(16, circleY),
		Size = UDim2.fromOffset(96, 96),
		BackgroundColor3 = C.circle,
		BorderSizePixel = 0,
	}, page)
	pill(circle)
	new("UIStroke", { Color = C.page, Thickness = 4 }, circle)
	local headVp = newViewport(circle)
	pill(headVp)
	mountAvatar(headVp, p.model, "head", 1, 0)

	local dot = new("Frame", {
		Position = UDim2.fromOffset(16 + 75.9, circleY + 76.2),
		Size = UDim2.fromOffset(15, 15),
		BackgroundColor3 = C.blue,
		BorderSizePixel = 0,
	}, page)
	pill(dot)
	new("UIStroke", { Color = C.page, Thickness = 2 }, dot)

	-- names
	mkText(page, {
		Text = p.display,
		Font = F_BOLD,
		TextSize = 28,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Position = UDim2.fromOffset(126, CB),
		Size = UDim2.fromOffset(W - 126 - 16, 34),
	})
	mkText(page, {
		Text = "@" .. p.username,
		TextSize = 14,
		TextColor3 = C.sub,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Position = UDim2.fromOffset(126, CB + 33),
		Size = UDim2.fromOffset(W - 126 - 16, 18),
	})

	-- friends / followers / following chips
	local chips = new("Frame", {
		Position = UDim2.fromOffset(16, CB + 91),
		Size = UDim2.fromOffset(W - 32, 35),
		BackgroundTransparency = 1,
	}, page)
	new("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		Padding = UDim.new(0, 8),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, chips)
	local function chip(count, one, many, order)
		local dim = (count == "0" or count == "\u{2014}")
		local c = mkText(chips, {
			Text = count .. " " .. (count == "1" and one or many),
			Size = UDim2.fromOffset(0, 35),
			AutomaticSize = Enum.AutomaticSize.X,
			BackgroundTransparency = 0,
			BackgroundColor3 = dim and C.chipDim or C.chip,
			TextColor3 = dim and C.dim or C.text,
			TextXAlignment = Enum.TextXAlignment.Center,
			LayoutOrder = order,
		})
		new("UIPadding", { PaddingLeft = UDim.new(0, 14), PaddingRight = UDim.new(0, 14) }, c)
		pill(c)
	end
	chip(p.friends, "Friend", "Friends", 1)
	chip(p.followers, "Follower", "Followers", 2)
	chip(p.following, "Following", "Following", 3)

	-- bio
	local bio = trim(p.bio)
	if bio ~= "" then
		local firstLine = bio:match("([^\r\n]+)") or bio
		mkText(page, {
			Text = firstLine,
			TextColor3 = C.bio,
			TextTruncate = Enum.TextTruncate.AtEnd,
			Position = UDim2.fromOffset(16, CB + 143),
			Size = UDim2.fromOffset(W - 32, 18),
		})
		if bio:find("[\r\n]") or #bio > 34 then
			mkText(page, {
				Text = "<u>more</u>",
				RichText = true,
				Position = UDim2.fromOffset(16, CB + 162),
				Size = UDim2.fromOffset(60, 18),
			})
		end
	end

	-- Edit profile / Edit avatar / ...
	local btnRow = new("Frame", {
		Position = UDim2.fromOffset(16, CB + 198),
		Size = UDim2.fromOffset(W - 32, 44),
		BackgroundTransparency = 1,
	}, page)
	local bw = (W - 32 - 44 - 18) / 2
	local function button(txt, x, w)
		local b = mkText(btnRow, {
			Position = UDim2.fromOffset(x, 0),
			Size = UDim2.fromOffset(w, 44),
			BackgroundTransparency = 0,
			BackgroundColor3 = C.button,
			Text = txt,
			TextSize = 15,
			TextXAlignment = Enum.TextXAlignment.Center,
		})
		round(b, 12)
		return b
	end
	button("Edit profile", 0, bw)
	button("Edit avatar", bw + 9, bw)
	local more = button("", bw * 2 + 18, 44)
	for i = -1, 1 do
		local d = new("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.new(0.5, i * 9, 0.5, 0),
			Size = UDim2.fromOffset(5, 5),
			BackgroundColor3 = C.text,
			BorderSizePixel = 0,
		}, more)
		pill(d)
	end

	-- Currently Wearing
	mkText(page, {
		Text = "Currently Wearing",
		Font = F_BOLD,
		TextSize = 19,
		Position = UDim2.fromOffset(34, CB + 286),
		Size = UDim2.fromOffset(W - 68, 28),
	})
	local rowTop = CB + 327
	local rowH = H - (dev.home and 34 or 0) - rowTop
	if rowH > 4 then
		local row = new("Frame", {
			Position = UDim2.fromOffset(34, rowTop),
			Size = UDim2.fromOffset(W - 68, rowH),
			BackgroundTransparency = 1,
			ClipsDescendants = true,
		}, page)
		for i = 1, math.min(math.max(#p.items, 4), 8) do
			local tile = new("Frame", {
				Position = UDim2.fromOffset((i - 1) * 104, 0),
				Size = UDim2.fromOffset(91, 91),
				BackgroundColor3 = C.tile,
				BorderSizePixel = 0,
			}, row)
			round(tile, 8)
			local id = p.items[i]
			if id then
				local img = new("ImageLabel", {
					Size = UDim2.fromScale(1, 1),
					BackgroundTransparency = 1,
					ScaleType = Enum.ScaleType.Fit,
					Image = string.format("rbxthumb://type=Asset&id=%d&w=150&h=150", id),
				}, tile)
				round(img, 8)
			end
		end
	end

	-- home indicator
	if opts.statusBar and dev.home then
		local bar = new("Frame", {
			Position = UDim2.fromOffset((W - 134) / 2, H - 13),
			Size = UDim2.fromOffset(134, 5),
			BackgroundColor3 = C.text,
			BorderSizePixel = 0,
		}, page)
		pill(bar)
	end

	return {
		gui = gui,
		backdrop = backdrop,
		geo = {
			vpX = vp.X,
			vpY = vp.Y,
			x = (vp.X - W * fit) / 2,
			y = (vp.Y - H * fit) / 2,
			w = W * fit,
			h = H * fit,
		},
	}
end

----------------------------------------------------------------------
-- Hiding the executor window + Roblox UI while we screenshot
----------------------------------------------------------------------

local function hideOtherUi()
	local undo = {}

	local hui
	if type(gethui) == "function" then
		pcall(function()
			hui = gethui()
		end)
	end
	if hui and hui ~= CoreGui then
		for _, g in ipairs(hui:GetChildren()) do
			if g:IsA("ScreenGui") and g.Enabled then
				g.Enabled = false
				undo[#undo + 1] = function()
					g.Enabled = true
				end
			end
		end
	end

	for _, t in ipairs(Enum.CoreGuiType:GetEnumItems()) do
		if t ~= Enum.CoreGuiType.All then
			local ok, was = pcall(function()
				return StarterGui:GetCoreGuiEnabled(t)
			end)
			if ok and was then
				pcall(function()
					StarterGui:SetCoreGuiEnabled(t, false)
				end)
				undo[#undo + 1] = function()
					pcall(function()
						StarterGui:SetCoreGuiEnabled(t, true)
					end)
				end
			end
		end
	end

	local restored = false
	return function()
		if restored then
			return
		end
		restored = true
		for _, fn in ipairs(undo) do
			pcall(fn)
		end
	end
end

----------------------------------------------------------------------
-- Screenshot -> exact-size PNG
----------------------------------------------------------------------

local CRC_TABLE
local function crcTable()
	if CRC_TABLE then
		return CRC_TABLE
	end
	local t = {}
	for n = 0, 255 do
		local c = n
		for _ = 1, 8 do
			if bit32.band(c, 1) == 1 then
				c = bit32.bxor(0xEDB88320, bit32.rshift(c, 1))
			else
				c = bit32.rshift(c, 1)
			end
		end
		t[n + 1] = c
	end
	CRC_TABLE = t
	return t
end

-- from/to are inclusive byte offsets; yields now and then so the game doesn't freeze.
local function crc32(buf, from, to, c)
	local t = crcTable()
	local bxor, band, rshift, readu8 = bit32.bxor, bit32.band, bit32.rshift, buffer.readu8
	local i = from
	while i <= to do
		local stop = math.min(to, i + 1048575)
		for j = i, stop do
			c = bxor(rshift(c, 8), t[band(bxor(c, readu8(buf, j)), 255) + 1])
		end
		i = stop + 1
		if i <= to then
			task.wait()
		end
	end
	return c
end

local function adler32(buf, from, to)
	local a, b = 1, 0
	local readu8 = buffer.readu8
	local i = from
	while i <= to do
		local stop = math.min(to, i + 999999)
		for j = i, stop do
			a += readu8(buf, j)
			b += a
		end
		a %= 65521
		b %= 65521
		i = stop + 1
		if i <= to then
			task.wait()
		end
	end
	return b * 65536 + a
end

local function writeBE32(buf, off, v)
	buffer.writeu8(buf, off, bit32.rshift(v, 24))
	buffer.writeu8(buf, off + 1, bit32.band(bit32.rshift(v, 16), 255))
	buffer.writeu8(buf, off + 2, bit32.band(bit32.rshift(v, 8), 255))
	buffer.writeu8(buf, off + 3, bit32.band(v, 255))
end

-- RGBA8 pixels -> PNG (uncompressed "stored" deflate blocks: big file, but simple and fast).
local function encodePng(pixels, w, h)
	local stride = w * 4

	-- make sure every pixel is opaque (some captures come back with alpha 0)
	local needsFix = false
	for k = 0, 15 do
		local idx = math.floor((w * h - 1) * k / 15) * 4 + 3
		if buffer.readu8(pixels, idx) ~= 255 then
			needsFix = true
			break
		end
	end
	if needsFix then
		for i = 3, w * h * 4 - 1, 4 do
			buffer.writeu8(pixels, i, 255)
			if i % 4000000 == 3 then
				task.wait()
			end
		end
	end

	local rawLen = (stride + 1) * h
	local raw = buffer.create(rawLen) -- zero-filled, so every row's filter byte is 0
	for y = 0, h - 1 do
		buffer.copy(raw, y * (stride + 1) + 1, pixels, y * stride, stride)
	end

	local numBlocks = math.ceil(rawLen / 65535)
	local zLen = 2 + numBlocks * 5 + rawLen + 4
	local out = buffer.create(57 + zLen)

	local sig = { 137, 80, 78, 71, 13, 10, 26, 10 }
	for i = 1, 8 do
		buffer.writeu8(out, i - 1, sig[i])
	end

	local p = 8
	writeBE32(out, p, 13)
	p += 4
	buffer.writestring(out, p, "IHDR")
	p += 4
	writeBE32(out, p, w)
	p += 4
	writeBE32(out, p, h)
	p += 4
	buffer.writeu8(out, p, 8) -- bit depth
	buffer.writeu8(out, p + 1, 6) -- RGBA
	p += 5 -- (compression, filter, interlace stay 0)
	writeBE32(out, p, bit32.bxor(crc32(out, 12, p - 1, 0xFFFFFFFF), 0xFFFFFFFF))
	p += 4

	writeBE32(out, p, zLen)
	p += 4
	local typeStart = p
	buffer.writestring(out, p, "IDAT")
	p += 4
	buffer.writeu8(out, p, 0x78)
	buffer.writeu8(out, p + 1, 0x01)
	p += 2
	local pos = 0
	while pos < rawLen do
		local n = math.min(65535, rawLen - pos)
		buffer.writeu8(out, p, (pos + n >= rawLen) and 1 or 0)
		buffer.writeu8(out, p + 1, bit32.band(n, 255))
		buffer.writeu8(out, p + 2, bit32.rshift(n, 8))
		local nn = bit32.bxor(n, 0xFFFF)
		buffer.writeu8(out, p + 3, bit32.band(nn, 255))
		buffer.writeu8(out, p + 4, bit32.rshift(nn, 8))
		p += 5
		buffer.copy(out, p, raw, pos, n)
		p += n
		pos += n
	end
	writeBE32(out, p, adler32(raw, 0, rawLen - 1))
	p += 4
	writeBE32(out, p, bit32.bxor(crc32(out, typeStart, p - 1, 0xFFFFFFFF), 0xFFFFFFFF))
	p += 4

	writeBE32(out, p, 0)
	p += 4
	buffer.writestring(out, p, "IEND")
	p += 4
	buffer.writeu8(out, p, 0xAE)
	buffer.writeu8(out, p + 1, 0x42)
	buffer.writeu8(out, p + 2, 0x60)
	buffer.writeu8(out, p + 3, 0x82)
	return out
end

local function takeCapture(timeout)
	if not CaptureService then
		error("CaptureService isn't available here")
	end
	local cid, done = nil, false
	local ok, err = pcall(function()
		CaptureService:CaptureScreenshot(function(id)
			cid = id
			done = true
		end)
	end)
	if not ok then
		error("The screenshot call failed: " .. tostring(err))
	end
	local t0 = os.clock()
	while not done and os.clock() - t0 < timeout do
		task.wait(0.05)
	end
	if not cid then
		error("The screenshot timed out")
	end
	return cid
end

local function ensureFolder(path)
	if type(isfolder) ~= "function" or type(makefolder) ~= "function" then
		return false
	end
	pcall(function()
		if not isfolder(path) then
			makefolder(path)
		end
	end)
	local ok, exists = pcall(isfolder, path)
	return ok and exists == true
end

-- Crops the screenshot to the phone rectangle, resizes it to the real iPhone pixel size,
-- and writes a PNG into the executor's workspace folder.
local function savePng(cid, geo, dev, tag)
	if type(writefile) ~= "function" then
		error("this executor has no writefile")
	end
	if not AssetService then
		error("AssetService isn't available")
	end
	local img = AssetService:CreateEditableImageAsync(Content.fromUri(cid))

	local ok, w, h, pixels = pcall(function()
		local src = img.Size
		local rx, ry = src.X / geo.vpX, src.Y / geo.vpY
		local x1 = math.clamp(math.floor(geo.x * rx + 0.5), 0, src.X)
		local y1 = math.clamp(math.floor(geo.y * ry + 0.5), 0, src.Y)
		local x2 = math.clamp(math.floor((geo.x + geo.w) * rx + 0.5), 0, src.X)
		local y2 = math.clamp(math.floor((geo.y + geo.h) * ry + 0.5), 0, src.Y)
		if (x2 - x1) < src.X - 2 or (y2 - y1) < src.Y - 2 then
			img:Crop(Vector2.new(x1, y1), Vector2.new(x2, y2))
		end
		pcall(function()
			img:Resize(Vector2.new(dev.w, dev.h))
		end)
		local size = img.Size
		local pw, ph = math.floor(size.X), math.floor(size.Y)
		return pw, ph, img:ReadPixelsBuffer(Vector2.zero, Vector2.new(pw, ph))
	end)
	pcall(function()
		img:Destroy()
	end)
	if not ok then
		error("couldn't read the screenshot pixels (" .. tostring(w) .. ")")
	end

	local png = encodePng(pixels, w, h)

	local folder = "Avatar-copier plugins"
	if ensureFolder(folder) then
		local sub = folder .. "/Profile Screenshots"
		if ensureFolder(sub) then
			folder = sub
		end
	else
		folder = nil
	end
	local fileName = string.format("profile_%s_%s.png", sanitize(tag), os.date("%Y%m%d_%H%M%S"))
	local path = folder and (folder .. "/" .. fileName) or fileName
	writefile(path, buffer.tostring(png))
	return path, w, h
end

local function saveToGallery(cid)
	if not CaptureService then
		error("CaptureService isn't available here")
	end
	local done = false
	CaptureService:PromptSaveCapturesToGallery({ cid }, function()
		done = true
	end)
	local t0 = os.clock()
	while not done and os.clock() - t0 < 60 do
		task.wait(0.2)
	end
end

----------------------------------------------------------------------
-- The plugin
----------------------------------------------------------------------

return {
	Name = "Profile Screenshot",
	Version = "1.0.0",
	Author = "",
	Description = "Makes a Roblox mobile profile page screenshot at iPhone resolution. Avatar from what a player is wearing, or from a Roblox username.",

	Load = function(api)
		local state = { name = "", bio = "", friends = "", followers = "", following = "" }
		local statusLabel
		local current = { gui = nil, restore = nil }
		local busy = false

		local function setStatus(t)
			if statusLabel then
				pcall(statusLabel.Set, t)
			end
		end

		local function getv(ctrl, fallback)
			if not ctrl then
				return fallback
			end
			local ok, v = pcall(ctrl.Get)
			if ok and v ~= nil then
				return v
			end
			return fallback
		end

		local function textOf(ctrl, key)
			local v = getv(ctrl, nil)
			if type(v) == "string" and trim(v) ~= "" then
				return trim(v)
			end
			return state[key]
		end

		local function cleanup()
			if current.gui then
				pcall(function()
					current.gui:Destroy()
				end)
				current.gui = nil
			end
			if current.restore then
				current.restore()
				current.restore = nil
			end
		end
		api.onUnload(cleanup)

		------------------------------------------------------------------
		-- controls
		------------------------------------------------------------------
		api.section({ Title = "Avatar", Text = "Where the avatar in the screenshot comes from." })

		local srcCtl = api.dropdown({
			Title = "Avatar from",
			Description = "Wearing = copies what a player in this server has on right now. Username = the avatar saved on that Roblox account.",
			Options = { SOURCE_WEAR, SOURCE_USER },
			Default = SOURCE_WEAR,
			Save = "ProfileShot_Source",
		})

		local nameCtl = api.input({
			Title = "Player or username",
			Description = "Wearing: a player in this server (leave blank for yourself). Username: any Roblox username.",
			Placeholder = "blank = you",
			Button = "Set",
			Default = "",
			Submitted = function(t)
				state.name = trim(t)
				api.notify(state.name == "" and "Using your own avatar" or ("Using: " .. state.name), "info")
			end,
		})

		local rigCtl = api.dropdown({
			Title = "Body type (username mode)",
			Description = "R15 is the newer body. R6 is the blocky classic one.",
			Options = { "R15", "R6" },
			Default = "R15",
			Save = "ProfileShot_Rig",
		})

		local yawCtl = api.number({
			Title = "Turn the avatar (degrees)",
			Description = "0 = facing you. The profile page uses a small turn.",
			Min = -90,
			Max = 90,
			Step = 5,
			Default = 20,
			Save = "ProfileShot_Yaw",
		})

		api.section({ Title = "Screenshot", Text = "Size and where it goes." })

		local devCtl = api.dropdown({
			Title = "iPhone",
			Description = "The screenshot is saved at this exact pixel size.",
			Options = DEVICE_LABELS,
			Default = DEVICE_LABELS[1],
			Save = "ProfileShot_Device",
		})

		local outCtl = api.dropdown({
			Title = "Save as",
			Description = "PNG goes in your executor's workspace folder, in Avatar-copier plugins / Profile Screenshots. Gallery uses Roblox's own save prompt. Preview just shows the page.",
			Options = { OUT_FILE, OUT_GALLERY, OUT_PREVIEW },
			Default = OUT_FILE,
			Save = "ProfileShot_Output",
		})

		local barsCtl = api.toggle({
			Title = "iPhone status bar + home bar",
			Description = "Draws the clock, signal and battery on top, and the home bar at the bottom.",
			Default = true,
			Save = "ProfileShot_Bars",
		})

		api.section({
			Title = "Optional text",
			Text = "Leave blank to use the real values. Type something and press Set to replace it.",
		})
		local bioCtl = api.input({
			Title = "Bio",
			Placeholder = "real bio",
			Button = "Set",
			Default = "",
			Submitted = function(t)
				state.bio = trim(t)
			end,
		})
		local friendsCtl = api.input({
			Title = "Friends",
			Placeholder = "e.g. 42",
			Button = "Set",
			Default = "",
			Submitted = function(t)
				state.friends = trim(t)
			end,
		})
		local followersCtl = api.input({
			Title = "Followers",
			Placeholder = "e.g. 13K",
			Button = "Set",
			Default = "",
			Submitted = function(t)
				state.followers = trim(t)
			end,
		})
		local followingCtl = api.input({
			Title = "Following",
			Placeholder = "e.g. 0",
			Button = "Set",
			Default = "",
			Submitted = function(t)
				state.following = trim(t)
			end,
		})

		statusLabel = api.label({ Text = "Ready." })

		------------------------------------------------------------------
		-- the screenshot itself
		------------------------------------------------------------------
		local function run()
			local srcMode = getv(srcCtl, SOURCE_WEAR)
			local query = textOf(nameCtl, "name")
			local dev = deviceByLabel(getv(devCtl, DEVICE_LABELS[1]))
			local outMode = getv(outCtl, OUT_FILE)
			local yaw = tonumber(getv(yawCtl, 20)) or 20
			local statusBar = getv(barsCtl, true) ~= false

			-- 1) avatar
			setStatus("Loading the avatar...")
			local data
			if srcMode == SOURCE_USER then
				if query == "" then
					error("Type a Roblox username first, then press Set")
				end
				data = avatarFromUsername(query, getv(rigCtl, "R15"))
			else
				data = avatarFromPlayer(query)
			end

			-- 2) profile info
			setStatus("Loading profile info...")
			local info = fetchProfile(data.userId)
			local dash = "\u{2014}"
			local function pick(override, real)
				if override ~= "" then
					return override
				end
				return fmtCount(real) or dash
			end
			local bioOverride = textOf(bioCtl, "bio")
			local profile = {
				model = data.model,
				display = info.displayName or data.display or data.name,
				username = info.name or data.name,
				bio = bioOverride ~= "" and bioOverride or (info.description or ""),
				friends = pick(textOf(friendsCtl, "friends"), info.friends),
				followers = pick(textOf(followersCtl, "followers"), info.followers),
				following = pick(textOf(followingCtl, "following"), info.following),
				items = collectWorn(data.desc),
			}
			local missingCounts = (info.friends == nil or info.followers == nil or info.following == nil)

			-- 3) draw it
			setStatus("Drawing the page...")
			cleanup()
			local built = buildPage(profile, dev, { yaw = yaw, statusBar = statusBar })
			current.gui = built.gui
			api.track(built.gui)
			current.restore = hideOtherUi()

			preload({ built.gui }, 10)
			task.wait(0.8)

			local function closeAndRestore()
				cleanup()
				setStatus("Ready.")
			end

			if outMode == OUT_PREVIEW then
				built.backdrop.Activated:Connect(closeAndRestore)
				setStatus("Showing the page - tap the screen to close it.")
				return
			end

			-- 4) capture
			setStatus("Taking the screenshot...")
			local okCap, cid = pcall(takeCapture, 10)
			closeAndRestore()
			if not okCap then
				error(cid)
			end

			-- 5) save
			if outMode == OUT_FILE then
				setStatus("Making the PNG (this can take a few seconds)...")
				local okSave, a, w, h = pcall(savePng, cid, built.geo, dev, profile.username)
				if okSave then
					setStatus("Saved " .. a)
					api.notify(string.format("Saved %dx%d PNG: %s", w, h, a), "success")
				else
					api.notify("Couldn't write the PNG (" .. tostring(a) .. "). Sending it to the Roblox save prompt instead.", "warning")
					setStatus("PNG failed - using the Roblox save prompt")
					saveToGallery(cid)
				end
			else
				saveToGallery(cid)
				setStatus("Sent to the Roblox save prompt.")
			end

			if missingCounts then
				api.notify("Couldn't load friend / follower counts, so they show a dash. Type them in the optional boxes if you want numbers.", "warning")
			end
		end

		api.button({
			Title = "Take screenshot",
			Description = "Builds the profile page, hides the Avatar Studio window for a moment, takes the screenshot and saves it.",
			Button = "Capture",
			Pressed = function()
				if busy then
					api.notify("Already working on one", "warning")
					return
				end
				busy = true
				api.spawn(function()
					local ok, err = pcall(run)
					busy = false
					if not ok then
						cleanup()
						setStatus("Failed: " .. tostring(err))
						api.notify("Failed: " .. tostring(err), "error")
					end
				end)
			end,
		})
	end,
}
