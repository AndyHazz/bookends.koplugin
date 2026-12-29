--- Page background picker: the images in settings/bookends_backgrounds/, each
--- shown as it would lie on this screen. A tap applies it and leaves the
--- window open, so several can be tried. Browse picks an image from any
--- folder; it is kept by its full path and shown first while in use.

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
            local path = PageBackground.pathOf(file)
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

-- helpText() -> what Help shows: this screen's size, the folder and how
-- night versions are named.
function BackgroundsLibrary.helpText()
    local w, h = Screen:getWidth(), Screen:getHeight()
    return T(_("This screen is %1 × %2 pixels (portrait). An image this size fits exactly. With Scaling on Automatic, an image no more than half this size each way repeats as tiles, and anything larger is stretched to the screen.\n\nImages in this folder are listed here:\n%3\n\nBrowse picks an image from any other folder.\n\nWith This book chosen, the image is for the open book only, and so is No background. All books goes back to the image the other books use.\n\nTo use a different image in night mode, put one beside it with .dark before the extension, for example paper.png and paper.dark.png. Without one, the image is inverted at night or left as it is (Page background > At night without a dark version)."),
        math.min(w, h), math.max(w, h), PageBackground.dir())
end

-- items(current) -> the folder's images, with an image chosen from another
-- folder first while it is in use.
function BackgroundsLibrary.items(current)
    local items = PageBackground.list()
    if current and PageBackground.isPath(current) then
        local dark = PageBackground.darkBeside(current)
        table.insert(items, 1, {
            file = current,
            label = PageBackground.label(current) or PageBackground.basename(current),
            dark = dark and PageBackground.basename(dark),
        })
    end
    return items
end

--- show(plugin, on_change, on_close): on_change() is called after a choice is
--- stored, on_close() once the window has gone.
function BackgroundsLibrary.show(plugin, on_change, on_close)
    local settings = plugin.settings
    PageBackground.ensureDir(settings)
    local function current() return PageBackground.image(plugin) end
    local items = BackgroundsLibrary.items(current())
    local previews = newPreviews(settings)
    local modal
    local function choose(file)
        if file == current() then return end
        PageBackground.setImage(plugin, file)
        on_change()
        -- An image from another folder leaves the list once it is no longer
        -- in use, and joins it when chosen.
        items = BackgroundsLibrary.items(current())
        modal:refresh()
    end
    local function showCurrent()
        modal.page = 1
        for i, item in ipairs(items) do
            if item.file == current() then modal.page = math.ceil(i / perPage()) end
        end
    end
    -- Whose image it is. "All books" gives up the book's own.
    local function setScope(scope)
        local before = current()
        PageBackground.setOwn(plugin, scope == "book")
        if current() ~= before then on_change() end
        items = BackgroundsLibrary.items(current())
        showCurrent() -- the window redraws itself after a tap here
    end
    local function browse()
        local lfs = require("libs/libkoreader-lfs")
        local start = settings:readSetting(PageBackground.KEY_BROWSE)
        if not (start and lfs.attributes(start, "mode") == "directory") then
            start = require("apps/filemanager/filemanagerutil").getHomeFolder() or "/"
        end
        UIManager:show(require("ui/widget/pathchooser"):new{
            select_directory = false,
            select_file = true,
            path = start,
            -- Night versions are found beside the image, not chosen.
            file_filter = function(name)
                local base, is_dark = PageBackground.split(name)
                return base ~= nil and not is_dark
            end,
            onConfirm = function(path)
                settings:saveSetting(PageBackground.KEY_BROWSE, path:match("^(.*)/[^/]+$"))
                choose(PageBackground.stored(path))
            end,
        })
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
                    text = T(_("No images yet. Add PNG or JPEG files to:\n%1\n\nor use Browse to pick one from any folder."), PageBackground.dir()),
                    face = Font:getFace("cfont", 16),
                    width = math.floor(content_width * 0.9),
                    alignment = "center",
                },
            }
        end,
        chip_strip = function()
            local own = PageBackground.hasOwn(plugin)
            return {
                { key = "all", label = _("All books"), is_active = not own },
                { key = "book", label = _("This book"), is_active = own },
            }
        end,
        on_chip_tap = setScope,
        help_title = _("Page background"),
        help_text = BackgroundsLibrary.helpText(),
        header_actions = function()
            return {
                { text = _("Browse…"), on_tap = browse },
                { text = _("No background"),
                  enabled_when = function() return current() ~= nil end,
                  on_tap = function() choose(nil) end },
            }
        end,
        -- Close becomes the title's X and Help an info icon beside it.
        footer_actions = {
            { key = "close", label = _("Close"), on_tap = function() UIManager:close(modal) end },
            { key = "help", label = _("Help"), on_tap = function() modal:_showHelp() end },
        },
    } }
    -- Open on the page holding the current choice.
    showCurrent()
    if modal.page > 1 then modal:refresh() end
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
