require('common');

local settings = require('settings');
local data     = require('data');
local resources = require('resources');

local store = T{};

local default_settings = T{
    characters = T{},
    window     = T{
        auto_popup   = true,
        home_mode = 'Full',
        item_icons   = true,
        rarity_groups = true,
        auto_resize  = true,
        opacity      = data.WINDOW_OPACITY,
    },
    activities = T{
        Harvesting = true,
        Excavation = true,
        Logging    = true,
        Mining     = true,
    },
};

local seed_due = false;

local function normalise(s)
    seed_due     = s.prices == nil;
    s.characters = s.characters or T{};
    s.activities = s.activities or T{};
    s.window     = s.window or T{};
    s.prices     = s.prices or T{};
    s.market     = s.market or T{};
    return s;
end

local helm_settings = normalise(settings.load(default_settings));

settings.register('settings', 'settings_update', function(s)
    if (s ~= nil) then
        helm_settings = normalise(s);
    end
    settings.save();
end);

local EMPTY_LOG = T{};
local ZONE_KEYS = T{};

local function zone_key(zoneId)
    local key = ZONE_KEYS[zoneId];
    if (key == nil) then
        key = tostring(zoneId);
        ZONE_KEYS[zoneId] = key;
    end
    return key;
end

----------------------------------------
-- Item pools file
----------------------------------------

local pool_all    = {};
local pool_dirty  = false;
local pool_broken = false;
local pool_stamp  = 0;

local function pool_path()
    return store.config_path() .. data.POOL_FILE;
end

local function clean_pool(value, depth)
    if (depth == 0) then
        if (value == true or (type(value) == 'number' and value >= 0)) then return value; end
        return nil;
    end
    if (type(value) ~= 'table') then return nil; end

    local out = {};
    for raw, inner in pairs(value) do
        local key = raw;
        if (depth == 2) then
            key = tonumber(raw);
        elseif (type(raw) ~= 'string') then
            key = nil;
        end
        local kept = nil;
        if (key ~= nil) then kept = clean_pool(inner, depth - 1); end
        if (kept ~= nil) then out[key] = kept; end
    end
    return out;
end

local function by_key(a, b)
    local ta, tb = type(a), type(b);
    if (ta ~= tb) then return ta < tb; end
    return a < b;
end

local function write_value(out, value, indent)
    local kind = type(value);
    if (kind == 'string') then
        out[#out + 1] = ('%q'):format(value);
        return;
    elseif (kind == 'number') then
        out[#out + 1] = ('%.14g'):format(value);
        return;
    elseif (kind ~= 'table') then
        out[#out + 1] = tostring(value);
        return;
    end

    local keys = {};
    for key in pairs(value) do keys[#keys + 1] = key; end
    table.sort(keys, by_key);

    local inner = indent .. '    ';
    out[#out + 1] = '{\n';
    for _, key in ipairs(keys) do
        out[#out + 1] = inner;
        if (type(key) == 'number') then
            out[#out + 1] = ('[%.14g] = '):format(key);
        else
            out[#out + 1] = ('[%q] = '):format(key);
        end
        write_value(out, value[key], inner);
        out[#out + 1] = ',\n';
    end
    out[#out + 1] = indent .. '}';
end

local function write_pools()
    if (pool_broken) then return; end

    local out = { 'return ' };
    write_value(out, pool_all, '');
    out[#out + 1] = '\n';

    local ok, handle = pcall(io.open, pool_path(), 'wb');
    if (not ok or handle == nil) then return; end
    handle:write(table.concat(out));
    handle:close();
    pool_dirty = false;
end

function store.load_pools()
    pool_all, pool_dirty, pool_broken = {}, false, false;
    pool_stamp = pool_stamp + 1;

    local ok, handle = pcall(io.open, pool_path(), 'rb');
    if (not ok or handle == nil) then return true; end
    local text = handle:read('*a');
    handle:close();
    if (text == nil or text:find('%S') == nil) then return true; end

    local chunk = load(text, '=pools', 't', {});
    local done, value = false, nil;
    if (chunk ~= nil) then done, value = pcall(chunk); end

    value = done and clean_pool(value, 5) or nil;
    if (value == nil) then
        pool_broken = true;
        return false;
    end
    pool_all = value;
    return true;
end

function store.pools_broken()
    return pool_broken;
end

function store.pool_stamp()
    return pool_stamp;
end

function store.save()
    settings.save();
    if (pool_dirty) then write_pools(); end
end

function store.player()
    local party = AshitaCore:GetMemoryManager():GetParty();
    if (party == nil) then return 'unknown', 0; end

    local name = party:GetMemberName(0);
    if (name == nil or name == '') then name = 'unknown'; end

    return name, (party:GetMemberZone(0) or 0);
end

function store.char_name()
    local name = store.player();
    return name;
end

function store.config_path()
    return ('%s/config/addons/%s/'):fmt(AshitaCore:GetInstallPath(), addon.name);
end

function store.zone_id()
    local _, zoneId = store.player();
    return zoneId;
end

----------------------------------------
-- Preferences
----------------------------------------

function store.activity_enabled(activity)
    local value = helm_settings.activities[activity];
    if (value == nil) then return true; end
    return value;
end

function store.reveal_activity(activity)
    if (helm_settings.activities[activity] == false) then
        helm_settings.activities[activity] = true;
        return true;
    end
    return false;
end

function store.toggle_activity(activity)
    helm_settings.activities[activity] = not store.activity_enabled(activity);
    settings.save();
end

function store.auto_show()
    return helm_settings.window.auto_show == true;
end

function store.toggle_auto_show()
    helm_settings.window.auto_show = not store.auto_show();
    settings.save();
end

function store.auto_popup()
    return helm_settings.window.auto_popup == true;
end

function store.toggle_auto_popup()
    helm_settings.window.auto_popup = not store.auto_popup();
    settings.save();
end

function store.count_repeats()
    return helm_settings.window.count_repeats ~= false;
end

local function shift_repeats(char, from, into, add)
    local runs = char[from];
    if (runs == nil) then return; end

    for zone, items in pairs(runs) do
        for _, activity in ipairs(data.REPEAT_ACTIVITIES) do
            if (data.TRACKED_ZONE_SET[activity][tonumber(zone)]) then
                local logs = char[into];
                if (logs == nil) then logs = T{}; char[into] = logs; end
                local group = logs[activity];
                if (group == nil) then group = T{}; logs[activity] = group; end
                local log = group[zone];
                if (log == nil) then log = T{}; group[zone] = log; end

                for item, n in pairs(items) do
                    local now = (log[item] or 0) + (add and n or -n);
                    if (now > 0) then log[item] = now; else log[item] = nil; end
                end
            end
        end
    end
end

function store.toggle_count_repeats()
    local counted = not store.count_repeats();
    helm_settings.window.count_repeats = counted;
    for _, char in pairs(helm_settings.characters) do
        shift_repeats(char, 'goldrush',         'item_log',    counted);
        shift_repeats(char, 'session_goldrush', 'session_log', counted);
    end
    settings.save();
end

function store.item_icons()
    return helm_settings.window.item_icons ~= false;
end

function store.toggle_item_icons()
    helm_settings.window.item_icons = not store.item_icons();
    settings.save();
end

function store.rarity_groups()
    return helm_settings.window.rarity_groups ~= false;
end

function store.toggle_rarity_groups()
    helm_settings.window.rarity_groups = not store.rarity_groups();
    settings.save();
end

function store.home_gil()
    return helm_settings.window.home_gil == true;
end

function store.toggle_home_gil()
    helm_settings.window.home_gil = not store.home_gil();
    settings.save();
end

function store.auto_resize()
    return helm_settings.window.auto_resize ~= false;
end

function store.toggle_auto_resize()
    helm_settings.window.auto_resize = not store.auto_resize();
    settings.save();
end

function store.export_minimal()
    return helm_settings.window.export_minimal == true;
end

function store.toggle_export_minimal()
    helm_settings.window.export_minimal = not store.export_minimal();
    settings.save();
end

local function choice(key, options, fallback)
    local value = helm_settings.window[key];
    for _, option in ipairs(options) do
        if (value == option) then return value; end
    end
    return fallback;
end

local function choice_index(key, options, fallback)
    local current = choice(key, options, fallback);
    for index, option in ipairs(options) do
        if (option == current) then return index; end
    end
    return 1;
end

local function set_choice(key, options, index)
    local value = options[index];
    if (value == nil) then return; end
    helm_settings.window[key] = value;
    settings.save();
end

function store.ui_scale()
    return choice('ui_scale', data.UI_SCALES, data.UI_SCALE_DEFAULT);
end

function store.ui_scale_index()
    return choice_index('ui_scale', data.UI_SCALES, data.UI_SCALE_DEFAULT);
end

function store.set_ui_scale_index(index)
    set_choice('ui_scale', data.UI_SCALES, index);
end

function store.font_name()
    return choice('font', data.FONT_NAMES, data.FONT_DEFAULT);
end
function store.font_index()
    return choice_index('font', data.FONT_NAMES, data.FONT_DEFAULT);
end
function store.set_font_index(index)
    set_choice('font', data.FONT_NAMES, index);
end

function store.home_mode()
    if (helm_settings.window.home_mode == nil
        and helm_settings.window.home_minimum == true) then
        return 'Compact';
    end
    return choice('home_mode', data.HOME_MODES, data.HOME_MODE_DEFAULT);
end
function store.home_mode_index()
    return choice_index('home_mode', data.HOME_MODES, store.home_mode());
end
function store.set_home_mode_index(index)
    set_choice('home_mode', data.HOME_MODES, index);
end

function store.icon_size()
    return choice('icon_size', data.ICON_SIZES, data.ICON_SIZE_DEFAULT);
end

function store.large_items()
    return store.icon_size() == data.ICON_SIZE;
end

function store.toggle_large_items()
    set_choice('icon_size', data.ICON_SIZES, store.large_items() and 2 or 1);
end

function store.item_style()
    return choice('item_style', data.ITEM_STYLES, data.ITEM_STYLE_DEFAULT);
end

function store.list_items()
    return store.item_style() == 'List';
end

function store.toggle_list_items()
    set_choice('item_style', data.ITEM_STYLES, store.list_items() and 1 or 2);
end

function store.items_per_row()
    if (store.list_items()) then return data.LIST_ITEMS_PER_ROW; end
    return data.ITEMS_PER_ROW;
end

local function clamp_opacity(value)
    return math.min(data.OPACITY_MAX, math.max(data.OPACITY_MIN, value));
end

function store.window_opacity()
    local value = helm_settings.window.opacity;
    if (type(value) ~= 'number') then return data.WINDOW_OPACITY; end
    return clamp_opacity(value);
end

function store.set_window_opacity(value)
    if (type(value) ~= 'number') then return; end
    helm_settings.window.opacity = clamp_opacity(value);
end

----------------------------------------
-- Character records
----------------------------------------

local function ensure_char(charname)
    local char = helm_settings.characters[charname] or T{};
    helm_settings.characters[charname] = char;

    for _, key in ipairs(data.CHARACTER_KEYS) do
        if (type(char[key]) ~= 'table') then char[key] = T{}; end
    end
    return char;
end

local function ensure_zone(charname, field, activity, zoneId, empty)
    local char  = ensure_char(charname);
    local group = char[field];
    if (type(group[activity]) ~= 'table') then group[activity] = T{}; end

    if (zoneId == nil) then return group[activity], nil, char; end

    local key = zone_key(zoneId);
    if (empty ~= nil) then
        group[activity][key] = group[activity][key] or empty();
    end
    return group[activity], key, char;
end

local function read_zone(charname, field, activity, zoneId, missing)
    local char = helm_settings.characters[charname];
    if (char == nil or char[field] == nil
        or type(char[field][activity]) ~= 'table') then
        return missing;
    end
    return char[field][activity][zone_key(zoneId)] or missing;
end

local function bump(field, activity, zoneId)
    local group, key, char = ensure_zone(store.char_name(), field, activity, zoneId);
    group[key] = (group[key] or 0) + 1;
    return char;
end

function store.get_fatigue(charname, activity, zoneId)
    return read_zone(charname, 'fatigue', activity, zoneId, 0);
end

function store.get_attempts(charname, activity, zoneId)
    return read_zone(charname, 'attempts', activity, zoneId, 0);
end

function store.get_successes(charname, activity, zoneId)
    return read_zone(charname, 'successes', activity, zoneId, 0);
end

function store.get_skillups(charname, activity, zoneId)
    return read_zone(charname, 'skillups', activity, zoneId, 0);
end

function store.get_session_log(charname, activity, zoneId)
    return read_zone(charname, 'session_log', activity, zoneId, EMPTY_LOG);
end

function store.get_item_log(charname, activity, zoneId)
    return read_zone(charname, 'item_log', activity, zoneId, EMPTY_LOG);
end

function store.is_fatigued(charname, activity, zoneId)
    return read_zone(charname, 'fatigued', activity, zoneId, false) == true;
end

function store.get_since_skillup(charname, activity)
    local char = helm_settings.characters[charname];
    if (char == nil or char.since_skillup == nil) then return 0; end
    return char.since_skillup[activity] or 0;
end

function store.get_breaks(charname, activity, zoneId)
    return read_zone(charname, 'breaks', activity, zoneId, 0);
end

function store.get_proc(charname, name, zoneId)
    return read_zone(charname, 'procs', name, zoneId, 0);
end

function store.get_skill(charname, activity)
    local char = helm_settings.characters[charname];
    if (char == nil or char.skill == nil) then return nil; end
    return char.skill[activity];
end

function store.proc_stop_at(ability, zoneId)
    if (ability.stops_near == nil) then return nil; end
    local caps = data.SKILL_CAPS[ability.activity];
    local cap  = caps and caps[zoneId];
    if (cap == nil) then return nil; end
    return cap - ability.stops_near;
end

function store.proc_stopped(charname, ability, zoneId)
    local at = store.proc_stop_at(ability, zoneId);
    if (at == nil) then return false; end
    local skill = store.get_skill(charname, ability.activity);
    return skill ~= nil and skill >= at;
end

function store.get_proc_end(charname, ability, zoneId)
    local outof = read_zone(charname, 'stop_outof', ability.name, zoneId, nil);
    if (outof == nil) then return nil, nil; end
    return read_zone(charname, 'stop_fired', ability.name, zoneId, 0), outof;
end

function store.skill_capped(charname, activity, zoneId)
    local caps = data.SKILL_CAPS[activity];
    if (caps == nil) then return nil; end

    local cap = caps[zoneId];
    if (cap == nil) then return nil; end

    local skill = store.get_skill(charname, activity);
    if (skill == nil or skill < cap) then return nil; end
    return cap;
end

function store.fatigue_cap(charname, activity, zoneId)
    local caps = data.SKILL_CAPS[activity];
    if (caps == nil) then return data.FATIGUE_CAP; end

    local zone_cap = caps[zoneId];
    if (zone_cap == nil) then return data.FATIGUE_CAP; end

    local skill = store.get_skill(charname, activity);
    if (skill == nil or skill <= zone_cap) then return data.FATIGUE_CAP; end

    local blocks = math.floor((skill - zone_cap) / data.FATIGUE_BONUS_PER);
    return data.FATIGUE_CAP + blocks * data.FATIGUE_BONUS;
end

function store.set_skill(charname, activity, value)
    ensure_char(charname).skill[activity] = value;
end

function store.set_fatigue(charname, activity, zoneId, value)
    local group, key = ensure_zone(charname, 'fatigue', activity, zoneId);
    local cap = store.fatigue_cap(charname, activity, zoneId);
    group[key] = math.max(0, math.min(cap, math.floor(value)));

    if (group[key] < cap) then
        local flags, flagKey = ensure_zone(charname, 'fatigued', activity, zoneId);
        flags[flagKey] = nil;
    end
end

----------------------------------------
-- Recording events
----------------------------------------

local function settle_stops(activity, zoneId)
    local charname = store.char_name();
    for _, ability in ipairs(data.PROC_ABILITIES[activity]) do
        if (ability.stops_near ~= nil) then
            local name    = ability.name;
            local held    = read_zone(charname, 'stop_outof', name, zoneId, nil);
            local stopped = store.proc_stopped(charname, ability, zoneId);

            if (stopped and held == nil) then
                local outof = 0;
                for _, count in pairs(store.get_item_log(charname, activity, zoneId)) do
                    outof = outof + count;
                end
                local fired, key = ensure_zone(charname, 'stop_fired', name, zoneId);
                fired[key] = store.get_proc(charname, name, zoneId);
                local whole = ensure_zone(charname, 'stop_outof', name, zoneId);
                whole[key] = outof;

            elseif (not stopped and held ~= nil) then
                local fired, key = ensure_zone(charname, 'stop_fired', name, zoneId);
                fired[key] = nil;
                local whole = ensure_zone(charname, 'stop_outof', name, zoneId);
                whole[key] = nil;
            end
        end
    end
end

function store.register_gather(activity, zoneId)
    local charname     = store.char_name();
    local fatigue, key = ensure_zone(charname, 'fatigue', activity, zoneId);
    local flags        = ensure_zone(charname, 'fatigued', activity, zoneId);

    local before = fatigue[key] or 0;
    fatigue[key] = math.min(store.fatigue_cap(charname, activity, zoneId),
                            before + 1);
    flags[key]   = nil;

    for zid, value in pairs(fatigue) do
        if (zid ~= key) then
            fatigue[zid] = math.max(0, value - 1);
            if (fatigue[zid] < store.fatigue_cap(charname, activity, tonumber(zid))) then
                flags[zid] = nil;
            end
        end
    end

    return fatigue[key] > before;
end

function store.register_fatigue_cap(activity, zoneId)
    local charname     = store.char_name();
    local fatigue, key = ensure_zone(charname, 'fatigue', activity, zoneId);
    local flags        = ensure_zone(charname, 'fatigued', activity, zoneId);

    local cap   = store.fatigue_cap(charname, activity, zoneId);
    local moved = math.max(0, cap - (fatigue[key] or 0));

    fatigue[key] = cap;

    for zid, value in pairs(fatigue) do
        if (zid ~= key) then fatigue[zid] = math.max(0, value - moved); end
    end
    for zid in pairs(flags) do
        flags[zid] = nil;
    end

    flags[key] = true;
end

function store.get_spoils(charname)
    local char = helm_settings.characters[charname];
    if (char == nil or char.spoils == nil) then return EMPTY_LOG; end
    return char.spoils;
end

local function take_one(log, itemName)
    local now = (log[itemName] or 0) - 1;
    if (now > 0) then log[itemName] = now; else log[itemName] = nil; end
end

function store.claim_repeat(activity, zoneId, itemName)
    local group, key, char = ensure_zone(store.char_name(), 'item_log',
                                         activity, zoneId, T);

    local run = char.goldrush[key] or T{};
    char.goldrush[key] = run;
    run[itemName] = (run[itemName] or 0) + 1;

    local since = char.session_goldrush[key] or T{};
    char.session_goldrush[key] = since;
    since[itemName] = (since[itemName] or 0) + 1;

    if (not store.count_repeats()) then
        take_one(group[key], itemName);
        local session = ensure_zone(store.char_name(), 'session_log',
                                    activity, zoneId, T);
        take_one(session[key], itemName);
    end
end

function store.register_item_gather(activity, zoneId, itemName, repeated)
    if (itemName == nil) then return; end
    settle_stops(activity, zoneId);

    local group, key, char = ensure_zone(store.char_name(), 'item_log',
                                         activity, zoneId, T);

    if (repeated) then
        local run = char.goldrush[key] or T{};
        char.goldrush[key] = run;
        run[itemName] = (run[itemName] or 0) + 1;

        local since = char.session_goldrush[key] or T{};
        char.session_goldrush[key] = since;
        since[itemName] = (since[itemName] or 0) + 1;
    end

    if (not repeated or store.count_repeats()) then
        group[key][itemName] = (group[key][itemName] or 0) + 1;

        local session = ensure_zone(store.char_name(), 'session_log',
                                    activity, zoneId, T);
        session[key][itemName] = (session[key][itemName] or 0) + 1;
    end

    char.spoils[itemName]   = (char.spoils[itemName] or 0) + 1;
    char.lifetime[itemName] = (char.lifetime[itemName] or 0) + 1;

    local now  = os.time();
    local last = char.session_last;
    if (last ~= nil and (now - last) <= data.SESSION_IDLE_CUTOFF) then
        char.session_active = (char.session_active or 0) + (now - last);
    end
    char.session_last = now;

    local mark = char.zone_last;
    if (mark ~= nil and char.session_zone == key
        and (now - mark) <= data.SESSION_IDLE_CUTOFF) then
        local time = char.zone_time[activity] or T{};
        char.zone_time[activity] = time;
        time[key] = (time[key] or 0) + (now - mark);

        local timed = char.zone_timed[activity] or T{};
        char.zone_timed[activity] = timed;
        timed[key] = (timed[key] or 0) + 1;
    end
    char.zone_last    = now;
    char.session_zone = key;
end

function store.zone_in(charname, zoneId)
    local char = helm_settings.characters[charname];
    if (char == nil) then return; end

    local now = os.time();
    char.zone_last    = now;
    char.session_zone = zone_key(zoneId);

    local last = char.session_last;
    if (last == nil or (now - last) > data.SESSION_IDLE_CUTOFF) then
        char.session_last = now;
    end
end

function store.get_repeats(charname, zoneId)
    local char = helm_settings.characters[charname];
    if (char == nil or char.goldrush == nil) then return EMPTY_LOG; end
    return char.goldrush[zone_key(zoneId)] or EMPTY_LOG;
end

local function lifetime_tool_cost(char)
    if (char.breaks == nil) then return 0; end

    local cost = 0;
    for _, activity in ipairs(data.ACTIVITIES) do
        local group = char.breaks[activity];
        if (group ~= nil) then
            local broke = 0;
            for _, count in pairs(group) do broke = broke + count; end
            cost = cost + broke * store.tool_price(activity);
        end
    end
    return cost;
end

function store.lifetime_gil(charname)
    local char = helm_settings.characters[charname];
    if (char == nil or char.lifetime == nil) then return 0, false; end

    local gross, any = 0, false;
    for itemName, count in pairs(char.lifetime) do
        any   = true;
        gross = gross + count * store.price_of(itemName);
    end
    if (not any) then return 0, false; end

    return gross - lifetime_tool_cost(char), true;
end

function store.session_span(charname)
    local char = helm_settings.characters[charname];
    if (char == nil) then return 0; end
    return math.max(0, char.session_active or 0);
end

function store.zone_gil(charname, activity, zoneId)
    local gross, sold, unknown = 0, 0, 0;
    for itemName, count in pairs(store.get_item_log(charname, activity, zoneId)) do
        local worth = count * store.price_of(itemName);
        gross = gross + worth;
        if (store.is_vendor(itemName)) then
            sold = sold + worth;
        else
            local npc = store.npc_price(itemName);
            if (npc == nil) then
                unknown = unknown + 1;
            else
                sold = sold + count * npc;
            end
        end
    end

    local broke = store.get_breaks(charname, activity, zoneId);
    return gross, broke * store.tool_price(activity), sold, unknown;
end

function store.zone_pace(charname, activity, zoneId)
    local seconds = read_zone(charname, 'zone_time',  activity, zoneId, 0);
    local timed   = read_zone(charname, 'zone_timed', activity, zoneId, 0);
    if (seconds <= 0 or timed < data.PACE_MIN) then return nil, seconds, timed; end

    return timed * data.SECONDS_PER_HOUR / seconds, seconds, timed;
end


function store.pause_session(charname)
    local char = helm_settings.characters[charname];
    if (char == nil) then return; end
    char.session_last = nil;
    char.zone_last    = nil;
end

function store.pause_all_sessions()
    for _, char in pairs(helm_settings.characters) do
        char.session_last = nil;
        char.zone_last    = nil;
    end
end

function store.register_skill(activity, value)
    store.set_skill(store.char_name(), activity, value);
end

function store.register_attempt(activity, zoneId) bump('attempts',  activity, zoneId); end
function store.register_success(activity, zoneId) bump('successes', activity, zoneId); end
function store.register_skillup(activity, zoneId) bump('skillups',  activity, zoneId); end

function store.bump_since_skillup(activity)
    local char = ensure_char(store.char_name());
    char.since_skillup[activity] = (char.since_skillup[activity] or 0) + 1;
end

function store.register_break(activity, zoneId)
    local char = bump('breaks', activity, zoneId);
    char.tool_breaks[activity] = (char.tool_breaks[activity] or 0) + 1;
end

function store.get_tool_breaks(charname, activity)
    local char = helm_settings.characters[charname];
    if (char == nil or char.tool_breaks == nil) then return 0; end
    return char.tool_breaks[activity] or 0;
end
function store.register_proc(name, zoneId)
    local ability = data.PROC_BY_NAME[name];
    if (ability ~= nil) then settle_stops(ability.activity, zoneId); end
    bump('procs', name, zoneId);
end

function store.reset_since_skillup(activity)
    ensure_char(store.char_name()).since_skillup[activity] = 0;
end

----------------------------------------
-- Resets
----------------------------------------

function store.reset_session()
    local char = ensure_char(store.char_name());
    for _, key in ipairs(data.SESSION_KEYS) do
        char[key] = T{};
    end
    for _, key in ipairs(data.SESSION_CLOCK) do
        char[key] = nil;
    end
    settings.save();
end

function store.reset_spoils()
    local char = ensure_char(store.char_name());
    for _, key in ipairs(data.SPOILS_KEYS) do
        char[key] = T{};
    end
    for _, key in ipairs(data.SESSION_CLOCK) do
        char[key] = nil;
    end
    settings.save();
end

----------------------------------------
-- Item pools
----------------------------------------

local function pool_zone(part, activity, zoneId)
    local pools = pool_all[data.POOLS];
    local group = pools and pools[part];
    local zones = group and group[activity];
    return zones and zones[zoneId];
end

local function ensure_pool_zone(part, activity, zoneId)
    local pools = pool_all[data.POOLS] or {};
    pool_all[data.POOLS] = pools;
    local group = pools[part] or {};
    pools[part] = group;
    local zones = group[activity] or {};
    group[activity] = zones;
    local zone = zones[zoneId] or {};
    zones[zoneId] = zone;
    return zone;
end

function store.zone_items(activity, zoneId)
    return pool_zone('items', activity, zoneId) or EMPTY_LOG;
end

function store.note_drop(activity, zoneId, itemName)
    local skill = store.get_skill(store.char_name(), activity);
    local zone  = ensure_pool_zone('items', activity, zoneId);
    local was   = zone[itemName];
    local now   = was;

    if (skill ~= nil) then
        skill = math.floor(skill * 10 + 0.5) / 10;
        if (type(was) ~= 'number' or skill < was) then now = skill; end
    elseif (was == nil) then
        now = true;
    end

    if (now ~= was) then
        zone[itemName] = now;
        pool_dirty = true;
        if (was == nil) then pool_stamp = pool_stamp + 1; end
    end
    return was;
end

function store.restore_drop(activity, zoneId, itemName, was)
    local zone = pool_zone('items', activity, zoneId);
    if (zone == nil or zone[itemName] == was) then return; end
    zone[itemName] = was;
    pool_dirty = true;
    if (was == nil) then pool_stamp = pool_stamp + 1; end
end

function store.note_node(activity, zoneId, kind, itemName)
    local zone = ensure_pool_zone(kind, activity, zoneId);
    if (zone[itemName] == nil) then pool_stamp = pool_stamp + 1; end
    zone[itemName] = (tonumber(zone[itemName]) or 0) + 1;
    pool_dirty = true;
end

function store.node_ore(activity, zoneId, kind)
    local seen = pool_zone(kind, activity, zoneId);
    if (seen == nil) then return nil; end

    local best, most = nil, 0;
    for itemName, count in pairs(seen) do
        if (type(count) == 'number' and count > 0
            and (count > most or (count == most and itemName < best))) then
            best, most = itemName, count;
        end
    end
    return best;
end

store.load_pools();


----------------------------------------
-- Item prices
----------------------------------------

function store.get_price(activity, itemName)
    if (activity ~= data.TOOL_KEY) then return store.price_of(itemName); end

    local key = resources.price_key(itemName);
    if (key == nil) then return 0; end

    local group = helm_settings.prices[activity];
    if (group == nil) then return 0; end
    return group[key] or 0;
end

local function put_price(activity, key, value)
    if (activity ~= data.TOOL_KEY) then
        for _, other in ipairs(data.ACTIVITIES) do
            local held = helm_settings.prices[other];
            if (other ~= activity and held ~= nil) then held[key] = nil; end
        end
    end

    local group = helm_settings.prices[activity];
    if (group == nil and value ~= 0) then
        group = T{};
        helm_settings.prices[activity] = group;
    end

    if (group ~= nil) then
        group[key] = value ~= 0 and value or nil;
    end
end

function store.set_price(activity, itemName, value)
    local key = resources.price_key(itemName);
    if (key == nil) then return; end

    put_price(activity, key, math.max(0, math.floor(tonumber(value) or 0)));
end

local function import_set(set, only_unpriced)
    local count = 0;
    for name, gil in pairs(set) do
        local key  = resources.price_key(name);
        local home = data.PRICE_HOME[name];
        if (key ~= nil and home ~= nil) then
            if (not only_unpriced or store.get_price(home, name) == 0) then
                put_price(home, key, gil);
                if (home ~= data.TOOL_KEY) then
                    helm_settings.market[key] = nil;
                end
                count = count + 1;
            end
        end
    end
    return count;
end

function store.import_starter(only_unpriced)
    local count = import_set(data.NPC_PRICES, only_unpriced)
                + import_set(data.TOOL_COSTS, only_unpriced);
    settings.save();
    return count;
end

function store.seed_prices()
    if (not seed_due or not resources.scan_done()) then return; end
    seed_due = false;
    store.import_starter(true);
end

function store.price_of(itemName)
    local key = resources.price_key(itemName);
    if (key == nil) then return 0; end

    for _, activity in ipairs(data.ACTIVITIES) do
        local group = helm_settings.prices[activity];
        if (group ~= nil and group[key] ~= nil) then
            return group[key];
        end
    end
    return 0;
end

local NPC_BY_KEY = nil;

local function npc_prices()
    if (NPC_BY_KEY ~= nil) then return NPC_BY_KEY; end
    if (not resources.scan_done()) then return nil; end

    local byKey = T{};
    for name, gil in pairs(data.NPC_PRICES) do
        local key = resources.price_key(name);
        if (key ~= nil) then byKey[key] = gil; end
    end
    for _, name in ipairs(data.NPC_UNSELLABLE) do
        local key = resources.price_key(name);
        if (key ~= nil) then byKey[key] = 0; end
    end
    NPC_BY_KEY = byKey;
    return byKey;
end

function store.npc_price(itemName)
    local key = resources.price_key(itemName);
    if (key == nil) then return nil; end

    local byKey = npc_prices();
    if (byKey == nil) then return nil; end
    return byKey[key];
end

function store.hide_vendor()
    return helm_settings.window.hide_vendor == true;
end
function store.toggle_hide_vendor()
    helm_settings.window.hide_vendor = not store.hide_vendor();
    store.save();
end

function store.is_vendor(itemName)
    local key = resources.price_key(itemName);
    if (key == nil) then return true; end
    return helm_settings.market[key] ~= true;
end

function store.toggle_vendor(itemName)
    local key = resources.price_key(itemName);
    if (key == nil) then return; end

    if (helm_settings.market[key] == true) then
        helm_settings.market[key] = nil;
    else
        helm_settings.market[key] = true;
    end
    store.save();
end

function store.priced_items(activity)
    return data.PRICE_ITEMS[activity] or T{};
end

function store.learned_items(activity)
    local found = T{};
    local pools = pool_all[data.POOLS];
    if (pools == nil or not resources.scan_done()) then return found; end

    local seen = {};
    for _, block in ipairs(data.PRICE_BLOCKS) do
        for _, name in ipairs(data.PRICE_ITEMS[block]) do
            seen[resources.price_key(name) or name] = true;
        end
    end

    for _, part in pairs(pools) do
        for _, zone in pairs(part[activity] or EMPTY_LOG) do
            for itemName in pairs(zone) do
                local key = resources.price_key(itemName) or itemName;
                if (not seen[key]) then
                    seen[key] = true;
                    found[#found + 1] = itemName;
                end
            end
        end
    end
    return found;
end

function store.tool_price(activity)
    return store.get_price(data.TOOL_KEY, data.ACTIVITY_TOOLS[activity]);
end

function store.tool_cost(charname)
    local char = helm_settings.characters[charname];
    if (char == nil or char.tool_breaks == nil) then return 0; end

    local cost = 0;
    for _, activity in ipairs(data.ACTIVITIES) do
        cost = cost + (char.tool_breaks[activity] or 0) * store.tool_price(activity);
    end
    return cost;
end

function store.reset_all()
    local charname = store.char_name();
    local was  = helm_settings.characters[charname];
    local kept = was and was.skill;
    helm_settings.characters[charname] = nil;
    local char = ensure_char(charname);
    if (type(kept) == 'table') then char.skill = kept; end
    settings.save();
end

----------------------------------------
-- Loot pool version
----------------------------------------

function store.old_pools(charname)
    local char = helm_settings.characters[charname];
    if (char == nil or char.pools == data.POOLS or char.item_log == nil) then return false; end

    for _, zones in pairs(char.item_log) do
        for _, items in pairs(zones) do
            if (next(items) ~= nil) then return true; end
        end
    end
    return false;
end

function store.accept_pools(charname)
    ensure_char(charname).pools = data.POOLS;
end

function store.reset_activity(charname, activity)
    local char = ensure_char(charname);
    char.fatigue[activity]  = T{};
    char.fatigued[activity] = T{};
    settings.save();
end

return store;
