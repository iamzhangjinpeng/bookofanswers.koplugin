local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local LineWidget = require("ui/widget/linewidget")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Widget = require("ui/widget/widget")
local Screen = Device.screen
local _ = require("gettext")

local MONTHS = {
    "Jan.", "Feb.", "Mar.", "Apr.", "May", "Jun.",
    "Jul.", "Aug.", "Sep.", "Oct.", "Nov.", "Dec.",
}
local WEEKDAYS_ZH = { "日", "一", "二", "三", "四", "五", "六" }
local WEEKDAYS_EN = { "SUN", "MON", "TUE", "WED", "THU", "FRI", "SAT" }

local LINE_BREAK = {
    ["，"] = true, ["。"] = true, ["；"] = true, ["！"] = true, ["？"] = true,
}
local LINE_BREAK_SUFFIX = {
    ["”"] = true, ["’"] = true, ["」"] = true, ["』"] = true, ["》"] = true,
    ["〉"] = true, ["）"] = true, ["】"] = true, ["〕"] = true, ["〗"] = true,
    ['"'] = true, ["'"] = true, [")"] = true, ["]"] = true, ["}"] = true,
    ["!"] = true, ["?"] = true, ["…"] = true,
}

local COLOR_WHITE = Blitbuffer.COLOR_WHITE
local COLOR_BLACK = Blitbuffer.COLOR_BLACK
local COLOR_DARK_BG = Blitbuffer.COLOR_GRAY_4 or Blitbuffer.COLOR_DARK_GRAY
local COLOR_DARK_MUTED = Blitbuffer.COLOR_GRAY_B or Blitbuffer.COLOR_GRAY
local COLOR_DARK_DIVIDER = Blitbuffer.COLOR_GRAY_7 or Blitbuffer.COLOR_GRAY
local COLOR_DARK_BADGE = Blitbuffer.COLOR_GRAY_E or COLOR_WHITE
local COLOR_LIGHT_MUTED = Blitbuffer.COLOR_GRAY_6 or Blitbuffer.COLOR_DARK_GRAY
local COLOR_LIGHT_DIVIDER = Blitbuffer.COLOR_GRAY_D or Blitbuffer.COLOR_GRAY
local COLOR_LIGHT_BORDER = Blitbuffer.COLOR_GRAY_9 or COLOR_BLACK
local COLOR_SHADOW_LIGHT = Blitbuffer.COLOR_GRAY_C or Blitbuffer.COLOR_GRAY
local COLOR_SHADOW_DARK = Blitbuffer.COLOR_GRAY_B or Blitbuffer.COLOR_GRAY

local cached_serif_font = nil

local function resolveSerifFont()
    if cached_serif_font ~= nil then
        return cached_serif_font
    end

    local ok_fl, FontList = pcall(require, "fontlist")
    if ok_fl and FontList and FontList.getFontList then
        local ok_list, font_list = pcall(FontList.getFontList, FontList)
        if ok_list and type(font_list) == "table" then
            for _, font_path in ipairs(font_list) do
                if type(font_path) == "string" then
                    local lower = font_path:lower()
                    if lower:find("notoserifcjk", 1, true)
                        or lower:find("sourcehanserif", 1, true)
                        or lower:find("songti", 1, true)
                    then
                        local ok_face, face = pcall(Font.getFace, Font, font_path, 24)
                        if ok_face and face then
                            cached_serif_font = font_path
                            return cached_serif_font
                        end
                    end
                end
            end
        end
    end

    cached_serif_font = "cfont"
    return cached_serif_font
end

local function round(v)
    return math.floor(v + 0.5)
end

local function utf8Len(str)
    if type(str) ~= "string" then
        return 0
    end
    local _, count = str:gsub("[^\128-\191]", "")
    return count
end

local function formatPoeticBody(text)
    if type(text) ~= "string" or text == "" then
        return ""
    end
    if utf8Len(text) > 42 then
        return text
    end
    local parts, break_pending = {}, false
    for char in text:gmatch(".[\128-\191]*") do
        if break_pending and not LINE_BREAK[char] and not LINE_BREAK_SUFFIX[char] then
            if char ~= "\n" then
                parts[#parts + 1] = "\n"
            end
            break_pending = false
        end
        parts[#parts + 1] = char
        if LINE_BREAK[char] then
            break_pending = true
        end
    end
    return table.concat(parts)
end

local function getAttributionLabel(quote)
    if quote and quote.kind == "highlight" then
        return _("来自读书划线")
    elseif quote and quote.kind == "rock" then
        return _("来自摇滚歌词")
    elseif quote and quote.kind == "custom" then
        return _("来自自定义语录")
    end
    return _("来自答案之书")
end

-- Circular top-right emblem: minimalist open-book mark inside a solid circle
local TopEmblemWidget = Widget:extend{
    size = 36,
    circle_color = COLOR_BLACK,
    icon_color = COLOR_WHITE,
}

function TopEmblemWidget:getSize()
    return Geom:new{ w = self.size, h = self.size }
end

function TopEmblemWidget:paintTo(bb, x, y)
    local r = math.floor(self.size / 2)
    local cx, cy = x + r, y + r
    if bb.paintCircle then
        bb:paintCircle(cx, cy, r, self.circle_color)
    else
        bb:paintRect(x, y, self.size, self.size, self.circle_color)
    end
    -- Minimalist 4-point star / diamond sparkle drawn with crisp horizontal spans
    local arm = math.max(4, round(r * 0.54))
    local core = math.max(2, round(r * 0.22))
    for dy = -arm, arm do
        local dist = math.abs(dy)
        local half_w
        if dist <= core then
            half_w = round(arm - (arm - core) * (dist / math.max(1, core)))
        else
            local t = (dist - core) / math.max(1, arm - core)
            half_w = math.max(1, round(core * (1 - t)))
        end
        bb:paintRect(cx - half_w, cy + dy, half_w * 2 + 1, 1, self.icon_color)
    end
end

-- Footer left emblem: concentric vinyl/seal disc for white calendar card, rounded square for dark card
local FooterEmblemWidget = Widget:extend{
    size = 44,
    dark = false,
}

function FooterEmblemWidget:getSize()
    return Geom:new{ w = self.size, h = self.size }
end

function FooterEmblemWidget:paintTo(bb, x, y)
    if self.dark then
        local radius = math.max(4, round(self.size * 0.22))
        local border = math.max(2, round(self.size * 0.055))
        if bb.paintRoundedRect then
            bb:paintRoundedRect(x, y, self.size, self.size, COLOR_WHITE, radius)
            bb:paintRoundedRect(
                x + border,
                y + border,
                self.size - border * 2,
                self.size - border * 2,
                COLOR_DARK_DIVIDER,
                math.max(2, radius - border)
            )
        else
            bb:paintRect(x, y, self.size, self.size, COLOR_WHITE)
            bb:paintRect(x + border, y + border, self.size - border * 2, self.size - border * 2, COLOR_DARK_DIVIDER)
        end
    else
        local r = math.floor(self.size / 2)
        local cx, cy = x + r, y + r
        if bb.paintCircle then
            bb:paintCircle(cx, cy, r, COLOR_BLACK)
            bb:paintCircle(cx, cy, round(r * 0.78), COLOR_LIGHT_MUTED)
            bb:paintCircle(cx, cy, round(r * 0.72), COLOR_BLACK)
            bb:paintCircle(cx, cy, round(r * 0.56), COLOR_LIGHT_MUTED)
            bb:paintCircle(cx, cy, round(r * 0.50), COLOR_BLACK)
            bb:paintCircle(cx, cy, round(r * 0.28), COLOR_WHITE)
            bb:paintCircle(cx, cy, math.max(2, round(r * 0.11)), COLOR_BLACK)
        else
            bb:paintRect(x, y, self.size, self.size, COLOR_BLACK)
        end
    end
end

-- Footer right play/next triangle (pixel-drawn so it never depends on symbol font coverage)
local NextTriangleWidget = Widget:extend{
    width = 14,
    height = 18,
    color = COLOR_BLACK,
}

function NextTriangleWidget:getSize()
    return Geom:new{ w = self.width, h = self.height }
end

function NextTriangleWidget:paintTo(bb, x, y)
    local mid = (self.height - 1) / 2
    for row = 0, self.height - 1 do
        local ratio = 1 - math.abs(row - mid) / math.max(1, mid)
        local span = math.max(1, round(self.width * ratio))
        bb:paintRect(x, y + row, span, 1, self.color)
    end
end

-- Layered rounded card container with subtle bottom depth lip (inspired by yiyan.koplugin cards)
local LayeredCardFrame = Widget:extend{
    inner_frame = nil,
    shadow_height = 6,
    shadow_color = COLOR_SHADOW_LIGHT,
    radius = 28,
}

function LayeredCardFrame:getSize()
    local sz = self.inner_frame:getSize()
    return Geom:new{ w = sz.w, h = sz.h + self.shadow_height }
end

function LayeredCardFrame:paintTo(bb, x, y)
    local sz = self.inner_frame:getSize()
    self.dimen = Geom:new{ x = x, y = y, w = sz.w, h = sz.h + self.shadow_height }
    if self.shadow_height > 0 then
        if bb.paintRoundedRect then
            bb:paintRoundedRect(x, y + self.shadow_height, sz.w, sz.h, self.shadow_color, self.radius)
        else
            bb:paintRect(x, y + self.shadow_height, sz.w, sz.h, self.shadow_color)
        end
    end
    self.inner_frame:paintTo(bb, x, y)
end

function LayeredCardFrame:free()
    if self.inner_frame and self.inner_frame.free then
        self.inner_frame:free()
    end
end

local AnswerCardWidget = InputContainer:extend{
    quote = nil,
    card_style = "calendar", -- "calendar" (白底日期卡) | "dark" (纯色深灰卡)
    onNextAnswer = nil,
    onCloseCallback = nil,
    full_refresh = true,
    modal = true,
}

function AnswerCardWidget:init()
    self.dimen = Geom:new{
        x = 0,
        y = 0,
        w = Screen:getWidth(),
        h = Screen:getHeight(),
    }

    if (Device:hasKeys() or (Device.hasFewKeys and Device:hasFewKeys())) and Device.input and Device.input.group then
        local close_keys = {}
        if Device.input.group.Back then
            table.insert(close_keys, { Device.input.group.Back })
        end
        if Device.input.group.PgFwd then
            table.insert(close_keys, { Device.input.group.PgFwd })
        end
        if Device.input.group.PgBack then
            table.insert(close_keys, { Device.input.group.PgBack })
        end
        if #close_keys > 0 then
            self.key_events = {
                Close = close_keys,
            }
        end
    end

    if Device:isTouchDevice() then
        self.ges_events = {
            TapCard = {
                GestureRange:new{
                    ges = "tap",
                    range = function()
                        return self.dimen
                    end,
                },
            },
        }
    end

    self:buildCard()
end

function AnswerCardWidget:getCardDimen()
    if self.card_frame and self.card_frame.dimen then
        return self.card_frame.dimen
    end
    if self.card_frame then
        local sz = self.card_frame:getSize()
        if sz then
            return Geom:new{
                x = math.floor((Screen:getWidth() - sz.w) / 2),
                y = math.floor((Screen:getHeight() - sz.h) / 2),
                w = sz.w,
                h = sz.h,
            }
        end
    end
    return nil
end

function AnswerCardWidget:buildCard()
    local screen_w = Screen:getWidth()
    local screen_h = Screen:getHeight()
    local is_dark = (self.card_style == "dark")

    self.dimen = Geom:new{
        x = 0,
        y = 0,
        w = screen_w,
        h = screen_h,
    }

    local quote = self.quote or {
        zh = _("答案不在这一页，继续往前翻。"),
        en = "The answer is not on this page; keep turning.",
        source = _("答案之书"),
        kind = "classic",
    }

    local raw_main_text = quote.zh or quote.en or ""
    local main_text = is_dark and formatPoeticBody(raw_main_text) or raw_main_text
    local sub_text = (quote.zh and quote.en and quote.en ~= "") and quote.en or nil
    local source_title = (quote.source and quote.source ~= "") and quote.source or _("答案之书")
    local hint_text = _("轻触翻下一张 · 点击空白处合上")
    local attribution_text = getAttributionLabel(quote)

    local now = os.date("*t") or { month = 1, day = 1, wday = 1 }
    local month_abbr = MONTHS[now.month] or "Jan."
    local month_num = string.format("%02d", now.month or 1)
    local day_num = string.format("%02d", now.day or 1)
    local weekday_zh = "星期" .. (WEEKDAYS_ZH[now.wday] or "一")
    local weekday_en = WEEKDAYS_EN[now.wday] or "MON"

    -- Proportions inspired by yiyan.koplugin KPW4 date/dark cards
    local card_width = math.floor(screen_w * 0.84)
    local target_card_height = math.floor(screen_h * 0.74)
    local max_card_height = math.floor(screen_h * 0.88)

    local pad_h = Screen:scaleBySize(38)
    local pad_top = Screen:scaleBySize(38)
    local pad_bottom = Screen:scaleBySize(32)
    local border_size = is_dark and 0 or 1
    local card_radius = Screen:scaleBySize(28)
    local shadow_height = Screen:scaleBySize(6)
    local inner_width = math.max(120, card_width - 2 * pad_h - 2 * border_size)

    local bg_color = is_dark and COLOR_DARK_BG or COLOR_WHITE
    local fg_color = is_dark and COLOR_WHITE or COLOR_BLACK
    local muted_color = is_dark and COLOR_DARK_MUTED or COLOR_LIGHT_MUTED
    local divider_color = is_dark and COLOR_DARK_DIVIDER or COLOR_LIGHT_DIVIDER
    local border_color = is_dark and COLOR_DARK_BG or COLOR_LIGHT_BORDER

    local serif_font = resolveSerifFont()
    local char_count = utf8Len(raw_main_text)
    local initial_font_size = char_count > 52 and 22 or 25

    local function composeLayout(font_size, v_pad_top, v_pad_bottom)
        local emblem_size = Screen:scaleBySize(34)
        local top_emblem = TopEmblemWidget:new{
            size = emblem_size,
            circle_color = is_dark and COLOR_DARK_BADGE or COLOR_BLACK,
            icon_color = is_dark and COLOR_DARK_BG or COLOR_WHITE,
        }

        -- Header row (tight natural widths via TextWidget, matching yiyan.koplugin editorial layout)
        local header_left
        if is_dark then
            header_left = TextWidget:new{
                text = month_num .. "." .. day_num .. "  /  " .. weekday_en,
                face = Font:getFace("infofont", 16),
                bold = true,
                max_width = inner_width - emblem_size - Screen:scaleBySize(12),
                fgcolor = fg_color,
                bgcolor = bg_color,
            }
        else
            local month_widget = TextWidget:new{
                text = month_abbr,
                face = Font:getFace("infofont", 40),
                bold = true,
                fgcolor = fg_color,
                bgcolor = bg_color,
            }
            local day_widget = TextWidget:new{
                text = day_num,
                face = Font:getFace("infofont", 20),
                bold = true,
                fgcolor = fg_color,
                bgcolor = bg_color,
            }
            local weekday_widget = TextWidget:new{
                text = weekday_zh,
                face = Font:getFace("infofont", 14),
                bold = true,
                fgcolor = fg_color,
                bgcolor = bg_color,
            }

            local date_meta = HorizontalGroup:new{
                align = "center",
                day_widget,
                HorizontalSpan:new{ width = Screen:scaleBySize(8) },
                weekday_widget,
            }
            header_left = HorizontalGroup:new{
                align = "top",
                month_widget,
                HorizontalSpan:new{ width = Screen:scaleBySize(14) },
                VerticalGroup:new{
                    align = "left",
                    VerticalSpan:new{ width = Screen:scaleBySize(4) },
                    date_meta,
                },
            }
        end

        local header_left_w = header_left:getSize().w
        local header_spacer_w = math.max(Screen:scaleBySize(8), inner_width - header_left_w - emblem_size)
        local header_row = HorizontalGroup:new{
            align = is_dark and "center" or "top",
            header_left,
            HorizontalSpan:new{ width = header_spacer_w },
            top_emblem,
        }

        local top_divider = not is_dark and LineWidget:new{
            dimen = Geom:new{ w = inner_width, h = 1 },
            background = divider_color,
        } or nil

        -- Body section (left-aligned editorial reading typography)
        local main_widget = TextBoxWidget:new{
            text = main_text,
            face = Font:getFace(serif_font, font_size),
            width = inner_width,
            alignment = "left",
            line_height = is_dark and 0.55 or 0.45,
            fgcolor = fg_color,
            bgcolor = bg_color,
        }

        local body_group = VerticalGroup:new{
            align = "left",
            main_widget,
        }

        if sub_text then
            table.insert(body_group, VerticalSpan:new{ width = Screen:scaleBySize(16) })
            table.insert(body_group, TextBoxWidget:new{
                text = sub_text,
                face = Font:getFace("cfont", 14),
                width = inner_width,
                alignment = "left",
                line_height = 0.3,
                fgcolor = muted_color,
                bgcolor = bg_color,
            })
        end

        if not is_dark then
            table.insert(body_group, VerticalSpan:new{ width = Screen:scaleBySize(22) })
            table.insert(body_group, TextBoxWidget:new{
                text = attribution_text,
                face = Font:getFace("cfont", 12),
                width = inner_width,
                alignment = "left",
                fgcolor = muted_color,
                bgcolor = bg_color,
            })
        end

        -- Bottom divider + footer bar (emblem + source/hint + play-next triangle)
        local bottom_divider = LineWidget:new{
            dimen = Geom:new{ w = inner_width, h = 1 },
            background = divider_color,
        }

        local footer_emblem_size = Screen:scaleBySize(44)
        local footer_emblem = FooterEmblemWidget:new{
            size = footer_emblem_size,
            dark = is_dark,
        }

        local tri_w = Screen:scaleBySize(12)
        local tri_h = Screen:scaleBySize(16)
        local next_triangle = NextTriangleWidget:new{
            width = tri_w,
            height = tri_h,
            color = fg_color,
        }

        local gap_emblem = Screen:scaleBySize(16)
        local gap_tri = Screen:scaleBySize(12)
        local footer_text_w = math.max(60, inner_width - footer_emblem_size - gap_emblem - tri_w - gap_tri)

        local source_font_size = utf8Len(source_title) > 16 and 14 or 16
        local source_widget = TextBoxWidget:new{
            text = source_title,
            face = Font:getFace("infofont", source_font_size),
            bold = true,
            width = footer_text_w,
            alignment = "left",
            line_height = 0.12,
            fgcolor = fg_color,
            bgcolor = bg_color,
        }

        local hint_widget = TextBoxWidget:new{
            text = hint_text,
            face = Font:getFace("cfont", 11),
            width = footer_text_w,
            alignment = "left",
            line_height = 0.15,
            fgcolor = muted_color,
            bgcolor = bg_color,
        }

        local footer_text_col = VerticalGroup:new{
            align = "left",
            source_widget,
            VerticalSpan:new{ width = Screen:scaleBySize(5) },
            hint_widget,
        }

        local footer_row = HorizontalGroup:new{
            align = "center",
            footer_emblem,
            HorizontalSpan:new{ width = gap_emblem },
            footer_text_col,
            HorizontalSpan:new{ width = gap_tri },
            next_triangle,
        }

        local footer_block = VerticalGroup:new{
            align = "left",
            bottom_divider,
            VerticalSpan:new{ width = Screen:scaleBySize(22) },
            footer_row,
        }

        -- Calculate vertical distribution to achieve the iconic yiyan card balance
        local header_h = header_row:getSize().h
        local top_div_h = top_divider and (Screen:scaleBySize(18) + top_divider:getSize().h) or 0
        local body_h = body_group:getSize().h
        local footer_h = footer_block:getSize().h

        local min_gap_above_body = is_dark and Screen:scaleBySize(86) or Screen:scaleBySize(34)
        local min_gap_below_body = Screen:scaleBySize(32)

        local natural_inner_h = header_h + top_div_h + min_gap_above_body + body_h + min_gap_below_body + footer_h
        local target_inner_h = math.max(0, target_card_height - v_pad_top - v_pad_bottom - 2 * border_size - shadow_height)

        local gap_above_body = min_gap_above_body
        local gap_below_body = min_gap_below_body
        if natural_inner_h < target_inner_h then
            local extra = target_inner_h - natural_inner_h
            if is_dark then
                -- Dark card emphasizes dramatic breathing room above the poetic body
                local extra_top = math.floor(extra * 0.62)
                gap_above_body = min_gap_above_body + extra_top
                gap_below_body = min_gap_below_body + (extra - extra_top)
            else
                -- White date card places body briskly below the header divider and opens whitespace above footer
                local extra_top = math.floor(extra * 0.14)
                gap_above_body = min_gap_above_body + extra_top
                gap_below_body = min_gap_below_body + (extra - extra_top)
            end
        end

        local content = VerticalGroup:new{
            align = "left",
            header_row,
        }
        if top_divider then
            table.insert(content, VerticalSpan:new{ width = Screen:scaleBySize(18) })
            table.insert(content, top_divider)
        end
        table.insert(content, VerticalSpan:new{ width = gap_above_body })
        table.insert(content, body_group)
        table.insert(content, VerticalSpan:new{ width = gap_below_body })
        table.insert(content, footer_block)

        local inner_frame = FrameContainer:new{
            background = bg_color,
            bordersize = border_size,
            color = border_color,
            radius = card_radius,
            padding_top = v_pad_top,
            padding_bottom = v_pad_bottom,
            padding_left = pad_h,
            padding_right = pad_h,
            content,
        }

        return LayeredCardFrame:new{
            inner_frame = inner_frame,
            shadow_height = shadow_height,
            shadow_color = is_dark and COLOR_SHADOW_DARK or COLOR_SHADOW_LIGHT,
            radius = card_radius,
        }
    end

    local new_frame = composeLayout(initial_font_size, pad_top, pad_bottom)
    if new_frame:getSize().h > max_card_height then
        if new_frame.free then
            new_frame:free()
        end
        new_frame = composeLayout(20, Screen:scaleBySize(28), Screen:scaleBySize(24))
        if new_frame:getSize().h > max_card_height then
            if new_frame.free then
                new_frame:free()
            end
            new_frame = composeLayout(18, Screen:scaleBySize(22), Screen:scaleBySize(20))
        end
    end

    if self.card_frame and self.card_frame.free then
        self.card_frame:free()
    end

    self.card_frame = new_frame
    self[1] = CenterContainer:new{
        dimen = self.dimen,
        self.card_frame,
    }
end

function AnswerCardWidget:setCardStyle(style)
    local next_style = (style == "dark") and "dark" or "calendar"
    if self.card_style ~= next_style then
        self.card_style = next_style
        self:buildCard()
        UIManager:setDirty("all", self.full_refresh and "full" or "ui")
    end
end

function AnswerCardWidget:updateAnswer(new_quote)
    if not new_quote then
        return
    end
    local prev_size = self.card_frame and self.card_frame:getSize()
    local prev_h = prev_size and prev_size.h or 0

    self.quote = new_quote
    self:buildCard()

    local new_size = self.card_frame and self.card_frame:getSize()
    local new_h = new_size and new_size.h or 0

    local refresh_type = self.full_refresh and "full" or "ui"
    if new_h < prev_h then
        UIManager:setDirty("all", refresh_type)
    else
        UIManager:setDirty(self, refresh_type)
    end
end

function AnswerCardWidget:flipNext()
    if type(self.onNextAnswer) == "function" then
        local next_quote = self.onNextAnswer()
        if next_quote then
            self:updateAnswer(next_quote)
        end
    end
end

function AnswerCardWidget:onTapCard(_, ges)
    local card_dimen = self:getCardDimen()
    if ges and ges.pos and card_dimen and ges.pos:notIntersectWith(card_dimen) then
        UIManager:close(self)
        return true
    end
    self:flipNext()
    return true
end

function AnswerCardWidget:onClose()
    UIManager:close(self)
    return true
end

function AnswerCardWidget:onShow()
    local refresh_type = self.full_refresh and "full" or "ui"
    UIManager:setDirty(self, refresh_type)
    return true
end

function AnswerCardWidget:onScreenResize()
    self:buildCard()
    UIManager:setDirty("all", "ui")
    return true
end

function AnswerCardWidget:onCloseWidget()
    local close_region = self:getCardDimen() or self.dimen
    if type(self.onCloseCallback) == "function" then
        self.onCloseCallback()
    end
    UIManager:setDirty(nil, function()
        return "ui", close_region
    end)
end

return AnswerCardWidget
