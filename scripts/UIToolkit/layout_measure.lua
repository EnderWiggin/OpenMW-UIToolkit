---@omw-context player|menu

local core = require('openmw.core')
local util = require('openmw.util')
local vfs = require('openmw.vfs')

local V2 = util.vector2

--- Estimates the pixel size of a UI layout without creating an element from it.
--- Mirrors the engine's composition rules (components/lua_ui): base widgets resolve
--- `size + relativeSize * parentSize`, Flex sums the primary axis plus `gap` and maxes the
--- cross axis, Container wraps its content through its `external = { slot = true }` child and
--- takes the max extent over its template children (`container.cpp:23-41`).
--- Text extents are the only engine-side unknown (MyGUI measures glyphs in C++, `text.cpp:61-67`):
--- widths come from the active font's `.fnt` glyph advances when the file is present, from the
--- `.omwfont`'s TrueType `hmtx` advances when it is not (the built-in UI font is TrueType), and
--- otherwise from an average-advance fallback; a single text line is `textSize` tall and each
--- extra line adds the engine's `HeightLine` override (`fontloader.cpp:720`, global font size
--- + 2).
--- Limitations: `grow`/`stretch`/`wrap` do not change the outer size of an auto-sized tree and are
--- ignored; children that scale through `relativeSize`/`relativePosition` of a slot are resolved
--- with one refinement pass; template pieces are measured against the content extent rather than
--- iterated to a fixed point (`container.cpp:23-41`); images whose size comes from texture dimensions (neither
--- `props.size` nor `resource.size` set) report 0 and are marked approximate; multi-line text
--- at a non-default `textSize` advances lines by `textSize` + 2 rather than the global font
--- size + 2, which no Lua API exposes.
local M = {}

-- ui.TYPE values are plain strings (openmw.ui.WidgetType* aliases); matching on them keeps this
-- module free of openmw.ui, which is not available in every context.
local TYPE_WIDGET = 'LuaWidget'
local TYPE_TEXT = 'LuaText'
local TYPE_TEXT_EDIT = 'LuaTextEdit'
local TYPE_IMAGE = 'LuaImage'
local TYPE_FLEX = 'LuaFlex'
local TYPE_CONTAINER = 'LuaContainer'

-- static_cast<int> truncates toward zero
local function trunc(x)
    if x < 0 then return math.ceil(x) end
    return math.floor(x)
end

--#region Font metrics

-- .fnt layout (fontloader.cpp:408-666): float size, two int32 markers, a 284-byte name, then
-- 256 glyph records of 14 float32; advance is mWidth (float 9) + mKerningRight (float 12).
local FNT_HEADER_SIZE = 296
local FNT_RECORD_SIZE = 56
local FNT_WIDTH_OFFSET = 36
local FNT_KERN_RIGHT_OFFSET = 48
local FNT_MIN_SIZE = FNT_HEADER_SIZE + 256 * FNT_RECORD_SIZE

local function readFloatLE(data, i)
    local b1, b2, b3, b4 = data:byte(i, i + 3)
    local sign = b4 >= 128 and -1 or 1
    b4 = b4 % 128
    local exp = b4 * 2 + math.floor(b3 / 128)
    local mantissa = (b3 % 128) * 65536 + b2 * 256 + b1
    if exp == 0 then
        return sign * mantissa * 2 ^ -149
    end
    return sign * (mantissa + 8388608) * 2 ^ (exp - 150)
end

local function parseFnt(data)
    local fontSize = readFloatLE(data, 1)
    if fontSize <= 0 then return nil end
    local advances = {}
    local avgSum, avgCount = 0, 0
    for i = 0, 255 do
        local rec = FNT_HEADER_SIZE + i * FNT_RECORD_SIZE
        local advance = readFloatLE(data, rec + FNT_WIDTH_OFFSET)
            + readFloatLE(data, rec + FNT_KERN_RIGHT_OFFSET)
        -- keyed by codepoint, so only ASCII survives: the font's codepage mapping is C++-side
        -- (fontloader.cpp:200-215) and higher byte slots are not codepoints
        if i >= 0x20 and i < 0x80 then
            advances[i] = advance
        end
        if i >= 97 and i <= 122 then
            avgSum = avgSum + advance
            avgCount = avgCount + 1
        end
    end
    return {
        fontSize = fontSize,
        advances = advances,
        avgAdvance = avgSum / math.max(1, avgCount),
    }
end

--#region TrueType metrics

-- The engine resolves a font as fonts/<name>.fnt first and fonts/<name>.omwfont second
-- (fontloader.cpp:278-291), and .omwfont carries no glyph metrics at all: only a Source
-- file name (files/data/fonts/MysticCards.omwfont) plus the code ranges it covers. So for
-- the built-in TrueType font the advance widths have to come from the .ttf itself: head
-- (unitsPerEm), hhea (numHMetrics), hmtx (xAdvance per glyph) and cmap (codepoint -> glyph
-- index). glyf/loca outlines are never read, which is what keeps this parse small.
-- sfnt puts numTables at file offset 4 and the 16-byte table directory at the dirOffset
-- field, but the dirOffset field is garbage in the FontForge-built fonts shipped in
-- vfs/fonts, so the two plausible entry bases are probed and only one whose whole
-- directory has printable tags and in-file ranges is accepted. The cmap subtable
-- directory is probed the same way (the shipped fonts omit its length field), as is the
-- format-4 header (the shipped fonts carry one extra u16 before numSegments).
-- Widths are em-scaled estimates: MyGUI rasterizes at Resolution and rescales to Size
-- (fontloader.cpp:350-373) with rounding inside osgMyGUI, outside this repo.
local TTF_MIN_SIZE = 128

local function readU16BE(data, i)
    local hi, lo = data:byte(i, i + 1)
    if not lo then return nil end
    return hi * 256 + lo
end

local function readS16BE(data, i)
    local v = readU16BE(data, i)
    if not v then return nil end
    if v >= 32768 then return v - 65536 end
    return v
end

local function readU32BE(data, i)
    local a, b, c, d = data:byte(i, i + 3)
    if not d then return nil end
    return a * 16777216 + b * 65536 + c * 256 + d
end

--- Table tag -> { offset, length } in 0-based file coordinates, or nil when neither
--- candidate header parses a whole directory of printable tags with in-file ranges.
local function ttfTables(data)
    local size = #data
    for _, header in ipairs{ 0, 4 } do
        local count = readU16BE(data, 1 + header)
        local tables = {}
        local valid = count and count > 0 and count <= 64
        if valid then
            for i = 0, count - 1 do
                local rec = 1 + header + 8 + i * 16
                local tag = data:sub(rec, rec + 3)
                local offset = readU32BE(data, rec + 8)
                local length = readU32BE(data, rec + 12)
                if not (offset and length) or length < 4 or offset + length > size
                    or not tag:match'^[%g ]+$' then
                    valid = false
                    break
                end
                tables[tag] = { offset = offset, length = length }
            end
        end
        if valid then return tables end
    end
    return nil
end

--- Codepoint -> glyph index for a cmap format-4 subtable; other cmap formats (0, 6, 9,
--- 10, 12, 13) return nil and fall back to the average-advance estimate.
local function cmapCodepoints(data, sub)
    if readU16BE(data, sub + 1) ~= 4 then return nil end
    local subLen = readU16BE(data, sub + 3) or 0
    local seg, endAt
    for _, segAt in ipairs{ 4, 6 } do
        local seg2 = readU16BE(data, sub + segAt + 1)
        local candidate = seg2 and math.floor(seg2 / 2) or 0
        local candidateEnd = sub + segAt + 6
        if candidate > 0 and candidateEnd + candidate * 8 + 2 <= sub + subLen then
            local ok = true
            local prev = -1
            for i = 0, candidate - 1 do
                local endCode = readU16BE(data, candidateEnd + i * 2 + 1)
                local startCode = readU16BE(data, candidateEnd + candidate * 2 + 2 + i * 2 + 1)
                if not endCode or not startCode or startCode > endCode or endCode <= prev then
                    ok = false
                    break
                end
                prev = endCode
            end
            if ok then
                seg, endAt = candidate, candidateEnd
                break
            end
        end
    end
    if not seg then return nil end
    local startAt = endAt + seg * 2 + 2
    local deltaAt = startAt + seg * 2
    local roAt = deltaAt + seg * 2
    local covered = {}
    for i = 0, seg - 1 do
        local endCode = readU16BE(data, endAt + i * 2 + 1)
        local startCode = readU16BE(data, startAt + i * 2 + 1)
        local delta = readS16BE(data, deltaAt + i * 2 + 1)
        local ro = readU16BE(data, roAt + i * 2 + 1)
        if endCode and startCode and delta and ro then
            for cp = math.max(0x20, startCode), endCode do
                local gid
                if ro == 0 then
                    gid = (cp + delta) % 65536
                else
                    gid = readU16BE(data, roAt + i * 2 + ro + (cp - startCode) * 2 + 1)
                end
                if gid and gid > 0 then
                    covered[cp] = gid
                end
            end
        end
    end
    return covered
end

--- File offset of a format-4 cmap subtable, or nil. The subtable directory header is 4
--- bytes in the FontForge-built fonts shipped in vfs/fonts (format, numSubtables, then
--- 8-byte platformID+encodingID / offset entries starting at +4) and 8 bytes per the
--- OpenType spec (a length field, entries starting at +8); both are probed. Only format 4
--- is read, so a directory without one is rejected and the average-advance fallback is used.
local function cmapSubtable(data, cmap)
    local entries = readU16BE(data, cmap + 2 + 1)
    if not entries or entries < 1 then return nil end
    for _, base in ipairs{ 4, 8 } do
        local fallback
        for i = 0, entries - 1 do
            local rec = cmap + base + i * 8
            local subOffset = readU32BE(data, rec + 4 + 1)
            local platform = readU32BE(data, rec + 1)
            local candidate = subOffset and cmap + subOffset
            if candidate and readU16BE(data, candidate + 1) == 4 then
                if platform == 0x00000003 or platform == 0x00030001 then
                    return candidate
                end
                fallback = fallback or candidate
            end
        end
        if fallback then return fallback end
    end
    return nil
end

--- Advance widths in em units keyed by codepoint, plus the em size to scale against.
--- The shipped fonts have unitsPerEm == ascender - descender, so one em is one line of
--- font height and textSize / unitsPerEm is the engine's own scaling.
local function parseTtf(data)
    local tables = ttfTables(data)
    if not tables then return nil end
    local head, hhea, hmtx, cmap = tables.head, tables.hhea, tables.hmtx, tables.cmap
    if not (head and hhea and hmtx and cmap) then return nil end

    local unitsPerEm = readU16BE(data, head.offset + 18 + 1)
    if not unitsPerEm or unitsPerEm < 16 or unitsPerEm > 16384 then return nil end

    local hmtxCount = math.floor(hmtx.length / 4)
    local numHMetrics = readU16BE(data, hhea.offset + 34 + 1)
    if not numHMetrics or numHMetrics > hmtxCount then
        numHMetrics = hmtxCount
    end
    if numHMetrics < 1 then return nil end

    local function advanceOf(gid)
        if gid >= numHMetrics then
            gid = numHMetrics - 1
        end
        return readU16BE(data, hmtx.offset + gid * 4 + 1) or 0
    end

    local sub = cmapSubtable(data, cmap.offset)
    if not sub then return nil end

    local covered = cmapCodepoints(data, sub)
    if not covered then return nil end

    local advances = {}
    local sum, count, total, totalCount = 0, 0, 0, 0
    for cp, gid in pairs(covered) do
        local advance = advanceOf(gid)
        advances[cp] = advance
        total = total + advance
        totalCount = totalCount + 1
        if cp >= 97 and cp <= 122 then
            sum = sum + advance
            count = count + 1
        end
    end
    if count == 0 then
        sum, count = total, totalCount
    end
    return {
        fontSize = unitsPerEm,
        advances = advances,
        avgAdvance = count > 0 and sum / count or unitsPerEm * 0.5,
    }
end

--#endregion

local function readVfsFile(path)
    local handle = vfs.open(path)
    if not handle then return nil end
    local data = handle:read('*all')
    handle:close()
    return data
end

--- One font's metrics, resolved the way the engine resolves the file name
--- (fontloader.cpp:271-294: .fnt wins, then .omwfont, whose Source names the TrueType file).
local function loadFontMetrics(name)
    local lower = name:lower()
    local data = readVfsFile('fonts/' .. lower .. '.fnt')
    if data and #data >= FNT_MIN_SIZE then
        return parseFnt(data)
    end
    local omwfont = readVfsFile('fonts/' .. lower .. '.omwfont')
    if not omwfont then return nil end
    local source = omwfont:match('Source"%s*value%s*=%s*"([^"]+)"')
    if not source then return nil end
    if not source:lower():match'%.%w+$' then
        source = source .. '.ttf'
    end
    data = readVfsFile('fonts/' .. source:lower())
    if not data or #data < TTF_MIN_SIZE then return nil end
    return parseTtf(data)
end

-- metricsCache[name] is the parsed metrics or false for "no metrics file for this font"
local metricsCache = {}

--- Metrics of the font the engine will actually load: the Fonts_Font_0 fallback setting,
--- which the engine copies into the GMST store (contentbindings.cpp:180 getFallbacks,
--- esmfallbacks.lua:167-170) and reads at fontloader.cpp:253. sFontFile_0 is not a record
--- in the ESM: vanilla font names come from Morrowind.ini, which the import wizard turns
--- into fallback lines. An absent or empty setting leaves the engine on its own
--- MysticCards fallback (fontloader.cpp:262-264).
---@param fallbackName string?
local function getFontMetrics(fallbackName)
    local name = fallbackName or core.getGMST('Fonts_Font_0')
    if not name or name == '' then name = 'MysticCards' end
    if metricsCache[name] == nil then
        local metrics = loadFontMetrics(name)
        if not metrics and name ~= 'MysticCards' then
            metrics = loadFontMetrics('MysticCards')
        end
        metricsCache[name] = metrics or false
    end
    return metricsCache[name]
end

local function averageAdvance(metrics, textSize)
    if metrics then
        return metrics.avgAdvance * (textSize / metrics.fontSize)
    end
    return 0.5 * textSize
end

local function codepointLen(b)
    if b >= 0xF0 then return 4 end
    if b >= 0xE0 then return 3 end
    if b >= 0xC0 then return 2 end
    return 1
end

--- UTF-8 codepoint at i and its byte length; malformed bytes still yield a value, which
--- falls back to the average advance when the font does not cover it.
local function decodeCodepoint(text, i)
    local b = text:byte(i)
    local len = codepointLen(b)
    if len == 1 then return b, 1 end
    local cp = b % (2 ^ (8 - len))
    for k = 1, len - 1 do
        cp = cp * 64 + (text:byte(i + k) or 0) % 64
    end
    return cp, len
end

--- Advance width of one codepoint; also reports whether the width was guessed. A .fnt
--- table is byte-indexed and its codepage mapping is C++-side (fontloader.cpp:200-215),
--- so only ASCII is keyed there; a TrueType cmap is Unicode, so every covered codepoint
--- is exact.
local function charAdvance(metrics, cp, scale, avg)
    local advance = metrics and metrics.advances[cp]
    if advance then
        return advance * scale, false
    end
    return avg, true
end

--#endregion

--#region Text measurement

--- Height of a text block of `lines` lines at `textSize`. MyGUI's TextFormatter sizes a
--- single line as the font height, i.e. `textSize` itself, and every extra line adds the
--- font's `HeightLine` userstring (`fontloader.cpp:720`), which is the *global* font size
--- + 2 rather than `textSize` + 2. No Lua API exposes that setting, so the estimator uses
--- `textSize` + 2: exact for the default-size text the library renders (`Sizes.textNormal`
--- and `Sizes.textHeader` are the default 16), off by the size delta per extra line
--- otherwise.
local function textHeight(lines, textSize)
    return textSize + (lines - 1) * (textSize + 2)
end

---@param text string
---@param textSize number font height in pixels
---@return number width, number height, boolean approximate
function M.measureText(text, textSize)
    local metrics = getFontMetrics()
    local scale = metrics and (textSize / metrics.fontSize) or 1
    local avg = averageAdvance(metrics, textSize)
    local approximate = not metrics
    local width, lineWidth = 0, 0
    local lines = 1
    local i, n = 1, #text
    while i <= n do
        local b = text:byte(i)
        if b == 10 then
            lines = lines + 1
            if lineWidth > width then width = lineWidth end
            lineWidth = 0
            i = i + 1
        else
            local cp, step = decodeCodepoint(text, i)
            local advance, guessed = charAdvance(metrics, cp, scale, avg)
            if guessed then approximate = true end
            i = i + step
            lineWidth = lineWidth + advance
        end
    end
    if lineWidth > width then width = lineWidth end
    return trunc(width), textHeight(lines, textSize), approximate
end

--- Height of word-wrapped text inside maxWidth, mirroring MyGUI's greedy word wrap
--- (textedit.cpp:77 takes the height from getTextSize() once wrapping is applied).
local function wrappedHeight(text, textSize, maxWidth)
    local metrics = getFontMetrics()
    local scale = metrics and (textSize / metrics.fontSize) or 1
    local avg = averageAdvance(metrics, textSize)
    local approximate = not metrics
    local spaceAdvance = metrics and metrics.advances[32] and (metrics.advances[32] * scale) or avg

    local function wordWidth(word)
        local w = 0
        local i, n = 1, #word
        while i <= n do
            local cp, step = decodeCodepoint(word, i)
            local advance, guessed = charAdvance(metrics, cp, scale, avg)
            if guessed then approximate = true end
            w = w + advance
            i = i + step
        end
        return w
    end

    local lines = 0
    for paragraph in (tostring(text) .. '\n'):gmatch('([^\n]*)\n') do
        local lineCount = 1
        local lineW = 0
        for word in paragraph:gmatch('%S+') do
            local ww = wordWidth(word)
            local add = lineW > 0 and (spaceAdvance + ww) or ww
            if lineW > 0 and lineW + add > maxWidth then
                lineCount = lineCount + 1
                lineW = ww
            else
                lineW = lineW + add
            end
        end
        lines = lines + lineCount
    end
    return textHeight(lines, textSize), approximate
end

--#endregion

--#region Layout walk

local function findSlot(template)
    if not template then return nil end
    local ext = template.external
    if ext and ext.slot then return template end
    local content = template.content
    if content then
        for i = 1, #content do
            local found = findSlot(content[i])
            if found then return found end
        end
    end
    if template.template then
        return findSlot(template.template)
    end
    return nil
end

--- Resolves one layout node. parentSize is the size the node's relative parts scale against
--- (the slot content size for slotted parents). Returns width, height, approximate.
local function measure(layout, parentSize)
    if layout.layout then layout = layout.layout end -- accept an element
    local template = layout.template
    local props = layout.props
    local tProps = template and template.props

    -- layout props win over template props (properties.hpp:72-83)
    local function prop(name)
        local v = props and props[name]
        if v ~= nil then return v end
        if tProps then return tProps[name] end
        return nil
    end

    local type = layout.type or (template and template.type) or TYPE_WIDGET

    local size = prop('size') or V2(0, 0)
    local rel = prop('relativeSize') or V2(0, 0)
    local pad = prop('padding')
    local padL, padT, padR, padB = 0, 0, 0, 0
    if pad then
        padL, padT, padR, padB = trunc(pad.x), trunc(pad.y), trunc(pad.z), trunc(pad.w)
    end

    local baseW = trunc(size.x + rel.x * parentSize.x)
    local baseH = trunc(size.y + rel.y * parentSize.y)
    local approximate = false

    if type == TYPE_TEXT then
        local autoSize = prop('autoSize')
        if autoSize == nil then autoSize = true end
        if autoSize then
            -- text.cpp:61-67: an auto-sized Text widget is exactly its measured text
            local w, h, a = M.measureText(prop('text') or '', prop('textSize') or 10)
            return w, h, a
        end
        return baseW, baseH, approximate
    end

    if type == TYPE_TEXT_EDIT then
        -- textedit.cpp:39: autoSize only applies to static or single-line boxes
        local multiline = prop('multiline') or false
        local readOnly = prop('readOnly') or false
        local autoSize = (readOnly or not multiline) and (prop('autoSize') or false)
        if autoSize then
            local textSize = prop('textSize') or 10
            local text = prop('text') or ''
            local targetHeight
            if multiline then
                local h, a
                if prop('wordWrap') then
                    local contentW = math.max(0, baseW - padL - padR)
                    h, a = wrappedHeight(text, textSize, contentW)
                else
                    local _w
                    _w, h, a = M.measureText(text, textSize)
                end
                targetHeight = h
                approximate = approximate or a
            else
                targetHeight = textSize
            end
            baseH = math.max(baseH, targetHeight + padT + padB)
        end
        return baseW, baseH, approximate
    end

    if type == TYPE_IMAGE then
        -- image.cpp:63-66: a zero atlas dimension falls back to the texture's own size,
        -- which is not exposed to Lua when resource.size is zero as well
        if baseW == 0 and baseH == 0 then
            local resource = prop('resource')
            local rs = resource and resource.size
            if rs then
                if rs.x > 0 then baseW = trunc(rs.x) end
                if rs.y > 0 then baseH = trunc(rs.y) end
            end
            if resource and (baseW == 0 or baseH == 0) then
                approximate = true
            end
        end
        return baseW, baseH, approximate
    end

    local content = layout.content
    local childCount = content and #content or 0

    if type == TYPE_FLEX then
        -- flex.cpp:51-58: primary axis sums children plus gap, cross axis maxes them
        local gap = prop('gap') or 0
        local horizontal = prop('horizontal') or false
        local kidParent = V2(math.max(0, baseW - padL - padR), math.max(0, baseH - padT - padB))
        local primary, cross = 0, 0
        for i = 1, childCount do
            local w, h, a = measure(content[i], kidParent)
            if a then approximate = true end
            local cp, cs
            if horizontal then
                cp, cs = w, h
            else
                cp, cs = h, w
            end
            if i > 1 then primary = primary + gap end
            primary = primary + cp
            if cs > cross then cross = cs end
        end
        local w, h
        if horizontal then
            w, h = primary, cross
        else
            w, h = cross, primary
        end
        return math.max(baseW, w), math.max(baseH, h), approximate
    end

    -- only Container wraps around content; Widget and Window keep their declared size
    -- (widget.cpp:409-424: base size, no child contribution)
    if type ~= TYPE_CONTAINER then
        return baseW, baseH, approximate
    end

    -- container.cpp:23-41: mOuterSize is the max extent over templateChildren(), and
    -- widget.cpp:387-395 scales those against templateScalingSize() = mInnerSize, i.e. the
    -- content extent, not the resolved node size. A template's own children (the padding
    -- template's corner widgets, the box template's border pieces and background) therefore
    -- grow the node beyond what its slot resolves to.
    local function templateExtent(innerW, innerH)
        local branch = template and template.content
        local count = branch and #branch or 0
        local extentW, extentH = 0, 0
        for i = 1, count do
            local child = branch[i]
            local w, h, a = measure(child, V2(innerW, innerH))
            if a then approximate = true end
            local cprops = child.props or {}
            local pos = cprops.position or V2(0, 0)
            local rp = cprops.relativePosition or V2(0, 0)
            local ex = trunc(pos.x + rp.x * innerW) + w
            local ey = trunc(pos.y + rp.y * innerH) + h
            if ex > extentW then extentW = ex end
            if ey > extentH then extentH = ey end
        end
        return extentW, extentH
    end

    -- a template's slot child carries the sizing contract (widget.cpp:456-459: children
    -- scale against the slot's content size)
    local slot = findSlot(template)
    if not slot then
        local kidParent = V2(math.max(0, baseW - padL - padR), math.max(0, baseH - padT - padB))
        local extentW, extentH = 0, 0
        for i = 1, childCount do
            local child = content[i]
            local w, h, a = measure(child, kidParent)
            if a then approximate = true end
            local cprops = child.props or {}
            local pos = cprops.position or V2(0, 0)
            local rp = cprops.relativePosition or V2(0, 0)
            local ex = trunc(pos.x + rp.x * kidParent.x) + w
            local ey = trunc(pos.y + rp.y * kidParent.y) + h
            if ex > extentW then extentW = ex end
            if ey > extentH then extentH = ey end
        end
        local tW, tH = templateExtent(extentW, extentH)
        return math.max(baseW, extentW, tW), math.max(baseH, extentH, tH), approximate
    end

    local slotProps = slot.props or {}
    local slotSize = slotProps.size or V2(0, 0)
    local slotRel = slotProps.relativeSize or V2(0, 0)
    local slotPad = slotProps.padding
    local spL, spT, spR, spB = 0, 0, 0, 0
    if slotPad then
        spL, spT, spR, spB = trunc(slotPad.x), trunc(slotPad.y), trunc(slotPad.z), trunc(slotPad.w)
    end

    -- invert the slot per axis: slotContentSize = slotSize + slotRel * nodeSize - slotPad,
    -- and the slot must contain the content extent
    local function invert(extent, axisRel, axisSize, axisPad)
        if axisRel ~= 0 then
            return (extent + axisPad - axisSize) / axisRel
        end
        return nil
    end

    local function contentExtent(slotW, slotH)
        local extentW, extentH = 0, 0
        for i = 1, childCount do
            local child = content[i]
            local w, h, a = measure(child, V2(slotW, slotH))
            if a then approximate = true end
            local cprops = child.props or {}
            local pos = cprops.position or V2(0, 0)
            local rp = cprops.relativePosition or V2(0, 0)
            local ex = trunc(pos.x + rp.x * slotW) + w
            local ey = trunc(pos.y + rp.y * slotH) + h
            if ex > extentW then extentW = ex end
            if ey > extentH then extentH = ey end
        end
        return extentW, extentH
    end

    -- first pass: children measured intrinsically (relative parts against a zero slot)
    local extentW, extentH = contentExtent(0, 0)
    local nodeW, nodeH = baseW, baseH
    local invW = invert(extentW, slotRel.x, slotSize.x, spL + spR)
    local invH = invert(extentH, slotRel.y, slotSize.y, spT + spB)
    if invW then nodeW = math.max(nodeW, trunc(invW)) else nodeW = math.max(nodeW, extentW) end
    if invH then nodeH = math.max(nodeH, trunc(invH)) else nodeH = math.max(nodeH, extentH) end

    -- refinement pass: children now see the resolved slot content size
    local slotW = math.max(0, trunc(slotSize.x + slotRel.x * nodeW) - spL - spR)
    local slotH = math.max(0, trunc(slotSize.y + slotRel.y * nodeH) - spT - spB)
    extentW, extentH = contentExtent(slotW, slotH)
    invW = invert(extentW, slotRel.x, slotSize.x, spL + spR)
    invH = invert(extentH, slotRel.y, slotSize.y, spT + spB)
    if invW then nodeW = math.max(nodeW, trunc(invW)) else nodeW = math.max(nodeW, extentW) end
    if invH then nodeH = math.max(nodeH, trunc(invH)) else nodeH = math.max(nodeH, extentH) end

    local tW, tH = templateExtent(extentW, extentH)
    nodeW = math.max(nodeW, tW)
    nodeH = math.max(nodeH, tH)

    return nodeW, nodeH, approximate
end

---@param layout openmw.ui.Layout|openmw.ui.Element
---@param opts? {parentSize?: openmw.util.Vector2} root parent size, for root-level relativeSize
---@return openmw.util.Vector2 size, boolean approximate
function M.measureLayout(layout, opts)
    local parentSize = opts and opts.parentSize or V2(0, 0)
    local w, h, approximate = measure(layout, parentSize)
    return V2(math.max(0, w), math.max(0, h)), approximate
end

--#endregion

---@cast M UIToolkit.LayoutMeasure

return M