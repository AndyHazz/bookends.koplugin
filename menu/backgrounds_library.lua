--- Page background picker: the images in settings/bookends_backgrounds/, each
--- shown as it would lie on this screen. A tap applies it and leaves the
--- window open, so several can be tried.

local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local LibraryModal = require("menu.library_modal")
local PageBackground = require("bookends_page_background")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local _ = require("bookends_i18n").gettext
local T = require("ffi/util").template

local Screen = Device.screen

local BackgroundsLibrary = {}

local function landscape() return Screen:getWidth() > Screen:getHeight() end
local function cols() return landscape() and 4 or 3 end
local function perPage() return landscape() and 4 or 6 end

-- Previews are kept while the window is open, a few pages' worth. The newest
-- are always the page on screen, so one in use is never freed.
local PREVIEW_KEEP = 18

local function newPreviews(settings)
    local made, order = {}, {}
    local self = {}
    function self.get(file, w, h)
        local mode = PageBackground.choice(function(k) return settings:readSetting(k) end, "page_bg_scaling")
        local key = table.concat({ file, w, h, mode }, "|")
        if made[key] ~= nil then return made[key] end
        local ok, bb = pcall(function()
            local btype = Screen:isColorEnabled() and Blitbuffer.TYPE_BBRGB32 or Blitbuffer.TYPE_BB8
            local sw, sh = Screen:getWidth(), Screen:getHeight()
            local path = PageBackground.dir() .. "/" .. file
            -- Laid out at full size and then reduced: a tile or a crop decided
            -- at thumbnail size would not be the one the page gets.
            if PageBackground.scalingFor(path, mode, sw, sh) == "stretch" then
                return PageBackground.load(path, w, h, "stretch", btype, 255)
            end
            local full = PageBackground.load(path, sw, sh, mode, btype, 255)
            return full and require("ui/renderimage"):scaleBlitBuffer(full, w, h, true)
        end)
        made[key] = ok and bb or false
        order[#order + 1] = key
        while #order > PREVIEW_KEEP do
            local old = table.remove(order, 1)
            if made[old] then made[old]:free() end
            made[old] = nil
        end
        return made[key]
    end
    function self.free()
        for _k, bb in pairs(made) do if bb then bb:free() end end
        made, order = {}, {}
    end
    return self
end

-- A grey card: a tile that shows a picture keeps the grey though a tap only
-- picks it (bookshelf STYLE.md, "Which look a button takes"). The one in use
-- takes the heavy outline, as black would hide the picture.
function BackgroundsLibrary._renderCell(item, dimen, is_current, previews)
    local gap = Screen:scaleBySize(4)
    local label = TextWidget:new{
        text = item.dark and T(_("%1 (+ dark)"), item.label) or item.label,
        face = Font:getFace("cfont", 13),
        max_width = dimen.w - 4 * gap,
    }
    -- The largest screen shape that fits above the label, clear of the card's
    -- outline.
    local max_w = dimen.w - 4 * gap - 2 * Size.border.thin
    local max_h = dimen.h - label:getSize().h - 5 * gap - 2 * Size.border.thin
    local s = math.min(max_w / Screen:getWidth(), max_h / Screen:getHeight())
    local w, h = math.floor(Screen:getWidth() * s), math.floor(Screen:getHeight() * s)
    local bb = previews.get(item.file, w, h)
    local picture
    if bb then
        picture = require("ui/widget/imagewidget"):new{
            image = bb, image_disposable = false, width = w, height = h,
        }
    else
        picture = CenterContainer:new{
            dimen = Geom:new{ w = w, h = h },
            TextBoxWidget:new{ text = _("Cannot read this image"), face = Font:getFace("cfont", 12),
                width = math.floor(w * 0.9), alignment = "center" },
        }
    end
    return require("kit/popup_kit").card{ outline = is_current,
        CenterContainer:new{
            dimen = Geom:new{ w = dimen.w, h = dimen.h },
            VerticalGroup:new{
                align = "center",
                FrameContainer:new{
                    bordersize = Size.border.thin, padding = 0, margin = 0,
                    background = Blitbuffer.COLOR_WHITE, picture,
                },
                VerticalSpan:new{ width = gap },
                label,
            },
        },
    }
end

--- settings: the plugin's. on_change() is called after the choice is stored,
--- on_close() once the window has gone.
function BackgroundsLibrary.show(settings, on_change, on_close)
    PageBackground.ensureDir(settings)
    local items = PageBackground.list()
    local previews = newPreviews(settings)
    local modal
    local function current() return settings:readSetting(PageBackground.KEY_IMAGE) end
    local function choose(file)
        if file == current() then return end
        if file then
            settings:saveSetting(PageBackground.KEY_IMAGE, file)
        else
            settings:delSetting(PageBackground.KEY_IMAGE)
        end
        on_change()
        modal:refresh()
    end
    modal = LibraryModal:new{ config = {
        title = _("Page background"),
        no_search = true,
        grid_area_rows = landscape() and 4 or 6,
        grid_cols = cols,
        cells_per_page = perPage,
        item_count = function() return #items end,
        item_at = function(i) return items[i] end,
        cell_renderer = function(item, dimen)
            return BackgroundsLibrary._renderCell(item, dimen, item.file == current(), previews)
        end,
        on_cell_tap = function(item) choose(item.file) end,
        empty_state = function(content_width, area_height)
            return CenterContainer:new{
                dimen = Geom:new{ w = content_width, h = area_height },
                TextBoxWidget:new{
                    text = T(_("No images yet. Add PNG or JPEG files to:\n%1"), PageBackground.dir()),
                    face = Font:getFace("cfont", 16),
                    width = math.floor(content_width * 0.9),
                    alignment = "center",
                },
            }
        end,
        header_actions = function()
            return { { text = _("No background"),
                enabled_when = function() return current() ~= nil end,
                on_tap = function() choose(nil) end } }
        end,
        footer_actions = {
            { key = "close", label = _("Close"), on_tap = function() UIManager:close(modal) end },
        },
    } }
    -- Open on the page holding the current choice.
    for i, item in ipairs(items) do
        if item.file == current() and i > perPage() then
            modal.page = math.ceil(i / perPage())
            modal:refresh()
        end
    end
    local closeWidget = modal.onCloseWidget
    modal.onCloseWidget = function(m, ...)
        if closeWidget then closeWidget(m, ...) end
        UIManager:nextTick(function()
            previews.free()
            if on_close then on_close() end
        end)
    end
    UIManager:show(modal)
    return modal
end

return BackgroundsLibrary
