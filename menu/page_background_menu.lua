--- Bookends settings > Page background.

local PageBackground = require("bookends_page_background")
local _ = require("bookends_i18n").gettext
local T = require("ffi/util").template

return function(Bookends)

-- Labels for each stored choice. Read through PageBackground.choice, which
-- never returns a value missing from here.
local LABELS = {
    page_bg_scaling = { auto = _("Automatic"), stretch = _("Stretch"), fill = _("Fill and crop"), tile = _("Tile") },
    page_bg_night   = { invert = _("Invert"), keep = _("Leave as it is") },
    page_bg_area    = { page = _("Whole image"), text = _("Behind the text") },
    page_bg_edge    = { soft = _("Soft"), hard = _("Hard") },
    page_bg_quality = { fast = _("Fast"), high = _("High") },
    page_bg_numbers = { clear = _("See-through"), solid = _("Solid") },
}

function Bookends:_pageBackgroundChanged()
    if self.page_background then self.page_background:changed() end
    self:markDirty()
end

function Bookends:pageBackgroundMenuItem()
    return {
        text_func = function()
            local name = PageBackground.image(self)
            local label = name and PageBackground.label(name)
            if not label then return _("Page background") end
            return T(_("Page background: %1"), label)
        end,
        help_text = _("Shows an image behind the text of the page: a paper texture, fine dots or a decorative border.\n\nFor EPUB and other reflowable books. Not available for PDF, DjVu or comics."),
        enabled_func = function() return self.enabled and self.page_background ~= nil end,
        sub_item_table_func = function() return self:buildPageBackgroundMenu() end,
    }
end

function Bookends:buildPageBackgroundMenu()
    local settings = self.settings
    local function read(k) return settings:readSetting(k) end
    local function hasImage() return PageBackground.image(self) ~= nil end

    local function choiceItem(key, title, help_text, enabled_func)
        return {
            text_func = function() return T("%1: %2", title, LABELS[key][PageBackground.choice(read, key)]) end,
            help_text = help_text,
            enabled_func = enabled_func or hasImage,
            sub_item_table_func = function()
                local items = {}
                for _i, value in ipairs(PageBackground.CHOICES[key]) do
                    items[#items + 1] = {
                        text = LABELS[key][value],
                        radio = true,
                        checked_func = function() return PageBackground.choice(read, key) == value end,
                        callback = function()
                            settings:saveSetting(key, value)
                            self:_pageBackgroundChanged()
                        end,
                    }
                end
                return items
            end,
        }
    end

    -- which: 1 brightness, 2 contrast. Always the pair in use now; the title
    -- names it when day and night are kept apart.
    local function levelItem(which, title)
        local function key()
            local plan = self.page_background and self.page_background:plan() or PageBackground.nightPlan(false)
            return (select(which, PageBackground.levelKeys(plan))), plan.suffix ~= ""
        end
        local function heading()
            local _k, night = key()
            return night and T(_("%1 (night)"), title) or title
        end
        return {
            text_func = function() return T("%1: %2", heading(), PageBackground.level(read, (key()))) end,
            enabled_func = hasImage,
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                local k = key()
                self:showNudgeDialog(heading(), PageBackground.level(read, k), -100, 100, 0, "", function(value)
                    if value == 0 then settings:delSetting(k) else settings:saveSetting(k, value) end
                    self:_pageBackgroundChanged()
                end, function()
                    if touchmenu_instance then touchmenu_instance:updateItems() end
                end, 5, 20, touchmenu_instance)
            end,
        }
    end

    local items = {
        {
            text_func = function()
                local name = PageBackground.image(self)
                local title = PageBackground.hasOwn(self) and _("Image for this book") or _("Image")
                return T("%1: %2", title, name and PageBackground.label(name) or _("None"))
            end,
            help_text = T(_("Images are read from:\n%1\n\nBrowse in the picker takes one from any folder. To use a different image at night, add one with the same name ending in .dark, for example paper.png and paper.dark.png."), PageBackground.dir()),
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                local restore = self:hideMenu(touchmenu_instance)
                require("menu.backgrounds_library").show(self,
                    function() self:_pageBackgroundChanged() end,
                    function()
                        restore()
                        if touchmenu_instance then touchmenu_instance:updateItems() end
                    end)
            end,
        },
        choiceItem("page_bg_scaling", _("Scaling"), _("Automatic repeats small images as tiles and stretches larger ones to the screen.")),
        choiceItem("page_bg_night", _("At night without a dark version"), _("What happens in night mode when the image has no .dark version. Night text is white, so a pale image left as it is will hide it.")),
        levelItem(1, _("Brightness")),
        levelItem(2, _("Contrast")),
        choiceItem("page_bg_area", _("Apply brightness and contrast to"), nil),
        choiceItem("page_bg_edge", _("Edge"), _("How the adjusted area behind the text meets the rest of the image."), function()
            return hasImage() and PageBackground.choice(read, "page_bg_area") == "text"
        end),
    }
    if PageBackground.qualityMatters() then
        table.insert(items, 2, choiceItem("page_bg_quality", _("Image quality"),
            _("High gives the image KOReader's refresh for pictures: stronger colours on a colour screen, and smoother shades. Page turns can take longer.")))
    end
    if PageBackground.numbersShown(self.ui) then
        items[#items + 1] = choiceItem("page_bg_numbers", _("Page numbers in the margin"),
            _("Whether KOReader's own page numbers beside the text are drawn straight onto the image or in a plain box. The box can be easier to read on a dark or busy image."))
    end
    return items
end

end
