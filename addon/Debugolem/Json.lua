local _, ns = ...

-- Turns values into one line of text for the log window and eval's print.
-- Empty tables encode as [].
local Json = {}
ns.Json = Json

local ESCAPES = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }

local function quote(s)
    return '"' .. s:gsub('[%c"\\]', function(c)
        return ESCAPES[c] or ("\\u%04x"):format(c:byte())
    end) .. '"'
end

local encode

local function isArray(t)
    local n = 0
    for _ in pairs(t) do n = n + 1 end
    return n == #t
end

local function encodeTable(t)
    local out = {}
    if isArray(t) then
        for i, v in ipairs(t) do out[i] = encode(v) end
        return "[" .. table.concat(out, ",") .. "]"
    end
    for k, v in pairs(t) do
        out[#out + 1] = quote(tostring(k)) .. ":" .. encode(v)
    end
    table.sort(out)
    return "{" .. table.concat(out, ",") .. "}"
end

encode = function(v)
    local kind = type(v)
    if kind == "string" then
        return quote(v)
    elseif kind == "number" then
        if v ~= v or v == math.huge or v == -math.huge then return "null" end
        if v == math.floor(v) and math.abs(v) < 2 ^ 53 then return ("%.0f"):format(v) end
        return ("%.14g"):format(v)
    elseif kind == "boolean" then
        return tostring(v)
    elseif kind == "table" then
        return encodeTable(v)
    end
    return "null"
end

Json.Encode = encode
