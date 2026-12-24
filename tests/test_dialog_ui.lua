-- Headless layout/click regression test for GearmaxxingDialog.
-- Run from anywhere with: lua5.1 tests/test_dialog_ui.lua

local script = arg[0] or "tests/test_dialog_ui.lua"
local root = script:match("^(.*)/[^/]+$") or "."
package.path = root .. "/../overload/?.lua;" .. package.path

local function stub(name, value) package.loaded[name] = value end

local scale = 1
local function font_h() return math.floor(16 * scale) end
local function char_w() return 7 * scale end

local class_stub = {
	inherit = function(base)
		return function(mod)
			local old = getmetatable(mod)
			setmetatable(mod, { __index = function(t, k)
				local v = base[k]
				if v ~= nil then return v end
				if old and old.__index then
					if type(old.__index) == "table" then return old.__index[k] end
					return old.__index[k]
				end
				return _G[k]
			end })
			return mod
		end
	end,
}
stub("engine.class", class_stub)
_G.class = class_stub

local Dialog = {}
function Dialog:init(title, w, h)
	self.title = title
	self.w, self.h = w, h
	self.uis = {}
	self.key = { addBinds = function() end, triggerVirtual = function() end }
	self.font_h = font_h()
	self.font_bold_h = font_h()
	self.font = { size = function(_, text) return #text * char_w(), font_h() end }
	self.font_bold = self.font
	self:resize(w, h, true)
end
function Dialog:resize(w, h, nogen)
	self.w, self.h = w, h
	self.ix, self.iy = 5, 8 + 3 + self.font_bold_h
	self.iw, self.ih = w - 10, h - 8 - 8 - 3 - self.font_bold_h
	if not nogen then self.generated = (self.generated or 0) + 1 end
end
function Dialog:loadUI(entries) self.uis = entries end
function Dialog:setupUI()
	self:resize(self.w, self.h)
	for _, e in ipairs(self.uis) do
		local ux, uy = self.ix, self.iy
		if e.left then ux = ux + e.left elseif e.right then ux = ux + self.iw - e.right - e.ui.w end
		if e.top then uy = uy + e.top end
		e.x, e.y = ux, uy
		e.ui.x, e.ui.y = ux, uy
		if e.ui.positioned then e.ui:positioned(ux, uy, ux, uy) end
	end
end
function Dialog:setFocus(id, how)
	if self.focus_ui and self.focus_ui.ui.setFocus then self.focus_ui.ui:setFocus(false) end
	self.focus_ui_id = id
	self.focus_ui = self.uis[id]
	if self.focus_ui and self.focus_ui.ui.setFocus then self.focus_ui.ui:setFocus(true) end
end
function Dialog:no_focus() self.focus_ui = nil self.focus_ui_id = nil end
function Dialog:mouseEvent(button, x, y, xrel, yrel, bx, by, event)
	for i = 1, #self.uis do
		local ui = self.uis[i]
		if (ui.ui.can_focus or ui.ui.can_focus_mouse) and bx >= ui.x and bx <= ui.x + ui.ui.w and by >= ui.y and by <= ui.y + ui.ui.h then
			self:setFocus(i, "mouse")
			ui.ui.mouse:delegate(button, bx, by, xrel, yrel, bx, by, event)
			return
		end
	end
	self:no_focus()
end
stub("engine.ui.Dialog", Dialog)

local function add_mouse(w)
	w.mouse = { delegate = function() end }
	return w
end

local Button = {}
function Button.new(t)
	local text = assert(t.text)
	local w, h = #text * 7.5 * scale + 12, font_h() + 10
	if t.width then w = t.width + 6 end
	return add_mouse({
		text = text, w = w, h = h, can_focus = true,
		setFocus = function(self, v) self.focused = v end,
		generate = function() end,
	})
end
stub("engine.ui.Button", Button)

local function visible_text(text)
	return (text:gsub("#{[^}]*}#", ""):gsub("#[^#]*#", ""))
end

local function count_lines(text, width)
	local max_chars = math.max(1, math.floor(width / char_w()))
	local lines = 0
	for line in (visible_text(text) .. "\n"):gmatch("(.-)\n") do
		lines = lines + math.max(1, math.ceil(#line / max_chars))
	end
	return lines
end

local Textzone = {}
function Textzone.new(t)
	local text = tostring(assert(t.text))
	local z = add_mouse({
		text = text, auto_height = t.auto_height, auto_width = t.auto_width,
		can_focus = (t.can_focus == nil) and true or t.can_focus,
	})
	if t.auto_width then
		z.w = #visible_text(text) * char_w()
	else
		z.w = t.width
	end
	if t.auto_height then
		z.h = count_lines(text, z.w) * font_h()
	else
		z.h = t.height
	end
	z.has_box = t.has_box
	if t.has_box then
		z.frame = { b2 = { h = math.floor(5 * scale) }, b8 = { h = math.floor(5 * scale) } }
	end
	function z:generate()
		self.gen = (self.gen or 0) + 1
		if self.auto_height then self.h = count_lines(self.text, self.w) * font_h() end
	end
	function z:positioned() end
	return z
end
stub("engine.ui.Textzone", Textzone)

local Textbox = {}
function Textbox.new(t)
	local title = t.title or ""
	local chars = t.chars or 10
	local obj = add_mouse({
		title = title, text = t.text or "", can_focus = true,
		w = (#title + chars) * char_w() + 16, h = font_h() + 10,
		generate = function() end,
	})
	function obj:setText(s) self.text = s end
	function obj:positioned() end
	return obj
end
stub("engine.ui.Textbox", Textbox)

local Dropdown = {}
function Dropdown.new(t)
	local obj = add_mouse({
		w = t.width, h = font_h() + 6, list = t.list, nb_items = t.nb_items,
		fct = t.fct, can_focus = true,
		generate = function() end,
	})
	function obj:positioned()
		self.c_list = {
			list = self.list, sel = 1, scroll = 1, max_display = self.nb_items,
			generate = function(cl) cl.sel = 1 cl.scroll = 1 end,
		}
	end
	return obj
end
stub("engine.ui.Dropdown", Dropdown)

stub("mod.gearmaxxing.config", {
	DIALOG_TITLE = "Gearmaxxing",
	STACK_SIZE = 3,
	STAT_BUTTONS = {
		{ id = "stat:str", label = "STR" },
		{ id = "stat:dex", label = "DEX" },
		{ id = "stat:con", label = "CON" },
		{ id = "stat:mag", label = "MAG" },
		{ id = "stat:wil", label = "WIL" },
		{ id = "stat:cun", label = "CUN" },
	},
})
stub("mod.gearmaxxing.actions", {})
stub("mod.gearmaxxing.metric", { get = function() return nil end })
_G.game = { player = nil }

local D = require "mod.dialogs.GearmaxxingDialog"
assert(D.helpers, "helpers table expected")

local function overlap(a, b)
	a, b = a.ui, b.ui
	return a.x < b.x + b.w and b.x < a.x + a.w and a.y < b.y + b.h and b.y < a.y + a.h
end

local function make_dialog()
	local d = setmetatable({}, { __index = D })
	d:init(_G.game)
	return d
end

for _, sc in ipairs({ 1, 1.35, 1.8, 2.4 }) do
	scale = sc
	local d = make_dialog()
	assert(d.generated == 1, "dialog generated once at scale " .. sc)
	assert(d.c_help.can_focus == false, "help text not focusable")
	assert(d.c_status.can_focus == false, "status text not focusable")
	assert(d.c_history_label.can_focus == false, "history label not focusable")
	assert(d.c_saved_label.can_focus == false, "saved label not focusable")
	assert(d.c_saved.c_list.list[1] and d.c_saved.c_list.list[1].name == "(no saved loadouts)",
		"empty dropdown shows placeholder")
	for i, a in ipairs(d.uis) do
		for j = i + 1, #d.uis do
			local b = d.uis[j]
			if overlap(a, b) then
				error(("overlap at scale %s between %s and %s"):format(
					sc, tostring(a.ui.text or a.ui.title or "?"), tostring(b.ui.text or b.ui.title or "?")))
			end
		end
	end
	for _, e in ipairs(d.uis) do
		assert(e.x >= d.ix - 1, "widget left in bounds")
		if e.x + e.ui.w > d.ix + d.iw + 1 then
			error(("right OOB scale %s %s x=%s w=%s iw=%s"):format(sc, tostring(e.ui.text or e.ui.title or "?"), e.x, e.ui.w, d.iw))
		end
		if e.y + e.ui.h > d.iy + d.ih + 1 then
			error(("bottom OOB scale %s %s y=%s h=%s ih=%s"):format(sc, tostring(e.ui.text or e.ui.title or "?"), e.y, e.ui.h, d.ih))
		end
	end
end

-- Reverse hit-testing: topmost-drawn focusable widget receives overlapping click.
do
	scale = 1
	local d = make_dialog()
	local top = { ui = { can_focus = true, w = 50, h = 20, mouse = { delegate = function() collect = true end }, setFocus = function() end } }
	local bottom = { ui = { can_focus = true, w = 50, h = 20, mouse = { delegate = function() end }, setFocus = function() end } }
	-- Put top later in the list so it is drawn (and should be hit) first.
	d.uis = {
		{ x = 0, y = 0, ui = bottom.ui },
		{ x = 0, y = 0, ui = top.ui },
	}
	d:mouseEvent("left", 10, 10, 0, 0, 10, 10, "button")
	assert(d.focus_ui_id == 2, "topmost widget gets click")
end

print("dialog UI layout tests OK")
