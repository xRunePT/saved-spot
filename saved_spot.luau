-- saved_spot.luau  --  VISE (VI Script Extender) mod, GTA VI 1.0.2.1
-- When you load a story save, puts you back exactly where you stood when that save was made
-- (position and facing), instead of at the safehouse or "somewhere near". Your own car comes too,
-- parked at the side of the nearest road (or with you in it, if you saved while driving it).
--
-- How:
--   * While you play, your spot is written into the story save's own VISE data
--     (vise.gameui.save_set) every CFG.write_every_s at most, only when you moved. So every save
--     the game makes (manual, auto, autosave.luau) carries the spot you were at when it was made.
--   * When a save is loaded (vise.gameui's generation changes), the spot is read back from that save,
--     the script waits for the game to finish placing you, then moves you there.
--   * Saves made before this mod was installed have no spot: nothing happens for them.
--
-- It leaves you where the game put you when:
--   * the save was made during a story mission, or a mission is running after the load;
--   * the game already put you within CFG.near_m of the spot (e.g. a bed save at the safehouse).
--
-- Your car: at the safehouse where the game puts you after a load, both characters' cars are parked:
-- the two mission cars of population type 8 (seen in game, 19 Dec). Which is yours is asked of the game:
-- ENTITY::_WAS_ENTITY_OWNED_BY_ENTITY(car, you) (two entity handles -> bool, read from its handler in
-- game_scarlett_master.exe 1.0.2.1 at 0x143C184E0; the other order always answered false in game). It
-- follows whoever took the car out or called it, so loading as Lucia brings the car Lucia has out. If
-- the game says several are yours, the one saved with your spot wins, else the nearest. The car is
-- taken along with you and parked at the nearest road; with no road near, beside you if you're
-- outdoors; never inside a building; never spawned.
--
-- The camera: once after the move it is snapped to you (a camera reset, then a tiny look nudge).
--
-- No hotkeys. Log lines start with "saved_spot:" in vise.log.

local CFG = {
    write_every_s = 2.0,   -- how often the spot may be written while you play
    move_min_m = 0.5,      -- ...and only when you moved this far (or turned)
    near_m = 15.0,         -- after a load, don't move you if you're already this close
    settle_s = 1.0,        -- after a load, how long you must stand still (game done placing you)
    preload = true,        -- start loading your spot while the game is still placing you (shorter move)
    give_up_s = 90.0,      -- after a load, stop waiting for the game after this long
    stream_timeout_s = 10, -- how long to wait for the ground / interior at the spot
    vehicle = "on_foot",   -- saved in a vehicle that isn't found: "on_foot" (put you there) or "skip"
    interiors = true,      -- also restore spots inside interiors
    bring_car = true,      -- bring your own car along after a load
    car_search_m = 150.0,  -- radius of each search for your car
    car_search_s = 20.0,   -- keep looking for it this long after the move (the game may spawn it late)
    car_leave_m = 40.0,    -- the car is already this close to your spot: leave it where it is
    curb_m = 3.0,          -- park this far to the right of the road's centre line
    scan_every_s = 6.0,    -- how often to ask the game which car near you is yours (driven or not)
    scan_m = 120.0,        -- ...within this distance
    snap_camera = true,    -- once after the move, reset the camera and nudge the look stick (net zero)
}

local TAG = "saved_spot: "
local SAVE_NAME = "saved_spot"

local function log(msg: string)
    vise.log(TAG .. msg)
end

if not vise.native.available() then
    log("natives unavailable; idle")
    return
end
local gu: any = vise.gameui
if type(gu) ~= "table" or type(gu.save_get) ~= "function" or type(gu.save_set) ~= "function" then
    log("this VISE has no story-save data (vise.gameui.save_get/save_set); idle")
    return
end

local N = vise.native.call

-- ------------------------------------------------------------------ game queries

local function ask(name: string, sig: string, ...): any
    local ok, a, b, c = pcall(N, name, sig, ...)
    if not ok then
        return nil
    end
    return a, b, c
end

local function yes(v: any): boolean
    return v == true or (type(v) == "number" and v ~= 0)
end

local function exists(e: any): boolean
    return e ~= nil and e ~= 0 and yes(ask("ENTITY::DOES_ENTITY_EXIST", "h->b", e))
end

local function player(): any
    local ped = ask("PLAYER::PLAYER_PED_ID", "->h")
    return if exists(ped) then ped else nil
end

local function coords(e: any): (number?, number?, number?)
    local ok, x, y, z = pcall(N, "ENTITY::GET_ENTITY_COORDS", "h,b->v3", e, true)
    if not ok or type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then
        return nil, nil, nil
    end
    return x, y, z
end

local function heading(e: any): number
    -- Kept in whatever unit the game gives and handed back unchanged.
    local h = ask("ENTITY::GET_ENTITY_HEADING", "h->f32", e)
    return if type(h) == "number" then h else 0.0
end

local function model(e: any): string?
    local m = ask("ENTITY::GET_ENTITY_MODEL", "h->u64", e)
    return if m ~= nil and m ~= 0 and m ~= "0x0000000000000000" then tostring(m) else nil
end

-- Who you're playing (lib/examples/native_inspector.luau's character hashes).
local function character_hash(): number
    -- As contractor_cover.luau does it (confirmed in game): the player index, not 0.
    local i = ask("PLAYER::GET_PLAYER_INDEX", "->i32")
    local h = ask("PLAYER::_GET_PLAYER_CHARACTER_HASH", "i32->u32", if type(i) == "number" then i else 0)
    return if type(h) == "number" then bit32.band(h, 0xFFFFFFFF) else 0
end

local function character(): string
    local h = character_hash()
    if h == 0x072B3FF4 then
        return "Jason"
    elseif h == 0xD058819F then
        return "Lucia"
    end
    return string.format("0x%08X", h)
end

local function mission(): boolean
    local s: any = vise.story
    if type(s) ~= "table" or type(s.is_mission_active) ~= "function" then
        return false
    end
    local ok, on = pcall(s.is_mission_active)
    return ok and on == true
end

local function faded(): boolean
    return yes(ask("CAMERA::IS_SCREEN_FADED_OUT", "->b")) or yes(ask("CAMERA::IS_SCREEN_FADING_OUT", "->b"))
end

local function switching(): boolean
    return yes(ask("STREAMING::IS_PLAYER_SWITCH_IN_PROGRESS", "->b"))
end

local function dead(e: any): boolean
    return yes(ask("ENTITY::IS_ENTITY_DEAD", "h->b", e))
end

local function vehicle_of(ped: any): any
    if not yes(ask("PED::IS_PED_IN_ANY_VEHICLE", "h,b->b", ped, false)) then
        return nil
    end
    local v = ask("PED::GET_VEHICLE_PED_IS_USING", "h,b->h", ped, false)
    return if exists(v) then v else nil
end

local function interior_at(x: number, y: number, z: number): number
    local id = ask("INTERIOR::GET_INTERIOR_AT_COORDS", "v3->i32", x, y, z)
    return if type(id) == "number" then id else 0
end

local function saving(): boolean
    return yes(ask("MISC::_IS_SAVE_IN_PROGRESS", "->b"))
end

local function dist3(ax: number, ay: number, az: number, bx: number, by: number, bz: number): number
    local dx, dy, dz = ax - bx, ay - by, az - bz
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- What the game says about a car: the facts "yours" is judged by (logged so it can be tuned).
type CarFacts = { blip: boolean, mission: boolean, pop: number, stolen: boolean }

local function car_facts(v: any): CarFacts
    local blip = ask("MAP::GET_BLIP_FROM_ENTITY", "h->i32", v)
    local pop = ask("ENTITY::GET_ENTITY_POPULATION_TYPE", "h->i32", v)
    return {
        blip = type(blip) == "number" and blip ~= 0,
        mission = yes(ask("ENTITY::IS_ENTITY_A_MISSION_ENTITY", "h->b", v)),
        pop = if type(pop) == "number" then pop else -1,
        stolen = yes(ask("VEHICLE::IS_VEHICLE_STOLEN", "h->b", v)),
    }
end

local function is_yours(f: CarFacts): boolean
    return not f.stolen and (f.blip or f.mission or f.pop == 7 or f.pop == 8)
end

local function facts_text(f: CarFacts): string
    return string.format("blip %s, mission %s, population %d, stolen %s", tostring(f.blip), tostring(f.mission),
        f.pop, tostring(f.stolen))
end

-- The game's answer to "is this car yours?": car first, then you (seen right in every load, 19 Dec;
-- you-then-car always answered false).
local function owned(car: any, ped: any): boolean
    return yes(ask("ENTITY::_WAS_ENTITY_OWNED_BY_ENTITY", "h,h->b", car, ped))
end

-- A character's car parked by the game: a mission car of population type 8, not stolen.
local function protagonist_car(f: CarFacts): boolean
    return f.pop == 8 and f.mission and not f.stolen
end

-- ------------------------------------------------------------------ the spot in the save

type Car = { model: string, x: number, y: number, z: number, h: number, inside: boolean }
type Spot = {
    x: number, y: number, z: number, h: number,
    interior: number, vehicle: boolean, mission: boolean, car: Car?,
}

local function encode(s: Spot): string
    local text = string.format("SSP2;%.3f;%.3f;%.3f;%.5f;%d;%d;%d", s.x, s.y, s.z, s.h, s.interior,
        if s.vehicle then 1 else 0, if s.mission then 1 else 0)
    local c = s.car
    if c ~= nil then
        text ..= string.format(";%s;%.3f;%.3f;%.3f;%.5f;%d", c.model, c.x, c.y, c.z, c.h, if c.inside then 1 else 0)
    end
    return text
end

local NUM = "([-%d.]+)"
local function decode(text: any): Spot?
    if type(text) ~= "string" then
        return nil
    end
    local f, x, y, z, h, i, v, m, rest = string.match(text,
        "^(SSP%d);" .. NUM .. ";" .. NUM .. ";" .. NUM .. ";" .. NUM .. ";(-?%d+);(%d);(%d)(.*)$")
    if f ~= "SSP1" and f ~= "SSP2" then
        return nil
    end
    local s: any = {
        x = tonumber(x), y = tonumber(y), z = tonumber(z), h = tonumber(h),
        interior = tonumber(i), vehicle = v == "1", mission = m == "1",
    }
    if s.x == nil or s.y == nil or s.z == nil or s.h == nil or s.interior == nil then
        return nil
    end
    if f == "SSP2" and rest ~= "" then
        local cm, cx, cy, cz, ch, ci = string.match(rest, "^;([%w]+);" .. NUM .. ";" .. NUM .. ";" .. NUM .. ";" .. NUM .. ";(%d)$")
        if cm ~= nil and tonumber(cx) and tonumber(cy) and tonumber(cz) and tonumber(ch) then
            s.car = { model = cm, x = tonumber(cx), y = tonumber(cy), z = tonumber(cz), h = tonumber(ch), inside = ci == "1" }
        end
    end
    return s :: Spot
end

local function fmt(s: Spot): string
    local c = s.car
    return string.format("(%.1f, %.1f, %.1f)%s%s%s%s", s.x, s.y, s.z,
        if s.interior ~= 0 then " interior " .. s.interior else "",
        if s.vehicle then " in a vehicle" else "", if s.mission then " in a mission" else "",
        if c ~= nil then string.format(", car %s at (%.1f, %.1f, %.1f)%s", c.model, c.x, c.y, c.z, if c.inside then " (in it)" else "") else ", no car")
end

-- ------------------------------------------------------------------ state

-- "wait":   no save loaded yet (main menu)
-- "load":   a save was just loaded; waiting for the game to place you
-- "stream": moving you: waiting for ground / interior at the spot
-- "car":    looking for your car and parking it
-- "play":   you're playing; your spot is kept in the save
local phase = "wait"
local gen: number? = nil
local target: Spot? = nil
local first_seen = true      -- the first generation this script sees (fresh launch or script reload)
local t = 0.0                -- seconds in the current phase
local load_t = 0.0           -- seconds since the save loaded
local still_t = 0.0
local last_xyz: { number }? = nil
local game_xyz: { number }? = nil -- where the game put you after the load
local write_t = 0.0
local written: Spot? = nil
local frozen: any = nil
local set_errors = 0
local writes = 0
local was_saving = false
local save_t = 0.0
local my_car: any = nil      -- the car counted as yours right now
local my_car_model: string? = nil
local seen_car: any = nil    -- last car whose facts were logged
local car_rec: Car? = nil    -- where your car was last seen (kept while it is out of the world)
local pre_car: any = nil     -- your car, if seen around where the game put you, before the move
local car_hidden = false     -- pre_car was moved along with you, under your spot, waiting to be parked
local car_home: { number }? = nil -- where the game had parked pre_car (x, y, z, heading)
local preloading = false     -- a load scene / focus at your spot is running
local car_next = 0.0
local car_tries = 0
local scan_t = 0.0
local seen_active: { [any]: boolean } = {} -- active cars already noticed this load
local cam_t = 0.0            -- seconds left to watch the camera after the move
local cam_tries = 0
local who = "?"

-- The car waiting frozen under your spot goes back where the game had parked it (a move that stopped
-- before the car was parked: a character switch, a mission, another load).
local function release_hidden_car(why: string)
    if car_hidden and pre_car ~= nil then
        pcall(N, "ENTITY::FREEZE_ENTITY_POSITION", "h,b->", pre_car, false)
        local hm = car_home
        if hm ~= nil and exists(pre_car) then
            pcall(N, "ENTITY::SET_ENTITY_COORDS_NO_OFFSET", "h,v3,b,b,b,f32->", pre_car, hm[1], hm[2], hm[3] + 0.5,
                false, false, false, 0.0)
            pcall(N, "ENTITY::SET_ENTITY_HEADING", "h,f32->", pre_car, hm[4])
            pcall(N, "VEHICLE::SET_VEHICLE_ON_GROUND_PROPERLY", "h,b,i32,b->b", pre_car, true, 0, true)
        end
        log("your car went back where the game had parked it (" .. why .. ")")
    end
    car_hidden = false
end

local function enter(p: string)
    phase = p
    t, still_t = 0.0, 0.0
    last_xyz = nil
end

local function unfreeze()
    if frozen ~= nil then
        pcall(N, "ENTITY::FREEZE_ENTITY_POSITION", "h,b->", frozen, false)
        frozen = nil
    end
end

-- Which car is yours right now: the one you're in, else the last one you drove, if the game keeps it.
local function track_car(ped: any, inside: any)
    -- A failed lookup changes nothing: your car stays yours until you drive another car of yours.
    local v = inside or ask("PLAYER::GET_PLAYERS_LAST_VEHICLE", "->h")
    if not exists(v) or dead(v) then
        return
    end
    if v == my_car then
        return
    end
    local f = car_facts(v)
    local m = model(v)
    if v ~= seen_car then
        seen_car = v
        log(string.format("%s car %s: %s -> %s", if inside then "in" else "last", tostring(m), facts_text(f),
            if is_yours(f) and m ~= nil then "counted as yours" else "not yours"))
    end
    if is_yours(f) and m ~= nil then
        if v ~= my_car and my_car ~= nil then
            log("your car is now " .. m)
        end
        my_car, my_car_model = v, m
    end
end

local function current(ped: any): Spot?
    local x, y, z = coords(ped)
    if x == nil then
        return nil
    end
    local inside = vehicle_of(ped)
    track_car(ped, inside)
    if my_car ~= nil and exists(my_car) then
        if dead(my_car) then
            log("your car (" .. tostring(my_car_model) .. ") was destroyed; no car is kept now")
            my_car, my_car_model, car_rec = nil, nil, nil
        else
            local cx, cy, cz = coords(my_car)
            if cx ~= nil then
                car_rec = { model = my_car_model :: string, x = cx :: number, y = cy :: number, z = cz :: number,
                    h = heading(my_car), inside = inside ~= nil and inside == my_car }
            end
        end
    elseif car_rec ~= nil and (car_rec :: Car).inside then
        -- Out of the world (left far behind): kept where it was last seen, not "in it" any more.
        local c = table.clone(car_rec :: Car)
        c.inside = false
        car_rec = c
    end
    local car = car_rec
    return {
        x = x :: number, y = y :: number, z = z :: number, h = heading(ped),
        interior = interior_at(x :: number, y :: number, z :: number),
        vehicle = inside ~= nil, mission = mission(), car = car,
    }
end

local function same(a: Spot, b: Spot): boolean
    if dist3(a.x, a.y, a.z, b.x, b.y, b.z) >= CFG.move_min_m or math.abs(a.h - b.h) >= 0.2
        or a.vehicle ~= b.vehicle or a.mission ~= b.mission then
        return false
    end
    local ca, cb = a.car, b.car
    if (ca == nil) ~= (cb == nil) then
        return false
    end
    return ca == nil or (ca.model == (cb :: Car).model and ca.inside == (cb :: Car).inside
        and dist3(ca.x, ca.y, ca.z, (cb :: Car).x, (cb :: Car).y, (cb :: Car).z) < CFG.move_min_m)
end

-- Says when the game saves, and what that save gets (cheap: one native call every 0.25 s).
local function watch_saves(dt: number)
    save_t += dt
    if save_t < 0.25 then
        return
    end
    save_t = 0.0
    local now = saving()
    if now and not was_saving then
        local w = written
        log(if w ~= nil then "the game is saving; the save gets " .. fmt(w) .. string.format(" (%d writes this load)", writes)
            else "the game is saving, but no spot was written yet this load")
    end
    was_saving = now
end

-- Writes your spot into the loaded save's VISE data when you moved enough.
local function keep_spot(ped: any, dt: number)
    write_t += dt
    if write_t < CFG.write_every_s or gen == nil then
        return
    end
    write_t = 0.0
    -- Not while the game saves, during a fade (cutscenes, sleeping, transitions), a character
    -- switch or while dead: the spot from just before is the one that counts.
    if was_saving or saving() or faded() or switching() or dead(ped) then
        return
    end
    local s = current(ped)
    if s == nil or (written ~= nil and same(written :: Spot, s)) then
        return
    end
    local ok, set, why = pcall(gu.save_set, SAVE_NAME, gen, encode(s))
    if ok and set == true then
        written = s
        writes += 1
        if set_errors > 0 then
            log(string.format("writing the spot works again (after %d failures)", set_errors))
        end
        set_errors = 0
    else
        set_errors += 1
        if set_errors == 1 or set_errors % 150 == 0 then
            log(string.format("could not write the spot into the save (%s); failures so far %d",
                tostring(if ok then why else set), set_errors))
        end
    end
end

-- ------------------------------------------------------------------ your car

-- Every car of `m` within `r` of a point, as handles.
local function cars_near(x: number, y: number, z: number, r: number, m: string, out: { any }, seen: { [any]: boolean }): number
    local ok, set = pcall(N, "ITEMSETS::CREATE_ITEMSET", "b->i32", true)
    if not ok or type(set) ~= "number" or set <= 0 then
        return 0
    end
    pcall(N, "ENTITY::_GET_ENTITIES_NEAR_POINT", "v3,f32,i32,i32->i32", x, y, z, r, set, 2)
    local n = tonumber(ask("ITEMSETS::GET_ITEMSET_SIZE", "i32->i32", set)) or 0
    for i = 0, math.min(n, 256) - 1 do
        local item = ask("ITEMSETS::GET_INDEXED_ITEM_IN_ITEMSET", "i32,i32->i32", i, set)
        local v = ask("MISC::_GET_VEHICLE_FROM_INDEXED_ITEM", "i32->h", item)
        if exists(v) and not seen[v] and model(v) == m then
            seen[v] = true
            table.insert(out, v)
        end
    end
    pcall(N, "ITEMSETS::DESTROY_ITEMSET", "i32->", set)
    return n
end

-- Where to park near a point: the game's road nodes (searched ~25 m per try, see lib/ober_pick.luau, so
-- points on rings around it are tried too), nearest first; a few metres right of the centre line, or on
-- the node itself; never a point inside an interior (a building). x, y, z, heading in radians, or nil.
local function park_spot(x: number, y: number, z: number): (number?, number?, number?, number?)
    local pos, dir = buffer.create(16), buffer.create(4)
    for _, ring in { 0, 25, 50, 90, 150, 200, 250 } do
        local nodes: { { number } } = {}
        -- Each try finds a node within ~25 m of it, so tries on a ring are at most 40 m apart.
        local tries = if ring == 0 then 1 else math.max(8, math.ceil(2 * math.pi * ring / 40))
        for k = 0, tries - 1 do
            local a = k * 2 * math.pi / tries
            local px, py = x + math.cos(a) * ring, y + math.sin(a) * ring
            local ok, found = pcall(N, "PATH::GET_CLOSEST_VEHICLE_NODE_WITH_HEADING", "v3,buf,buf,u32->b", px, py, z, pos, dir, 1)
            if ok and found == true then
                local nx, ny, nz = buffer.readf32(pos, 0), buffer.readf32(pos, 4), buffer.readf32(pos, 8)
                local h = buffer.readf32(dir, 0)
                if nx == nx and math.abs(nx) < 1e6 and math.abs(ny) < 1e6 then
                    if h ~= h or math.abs(h) > 1e4 then
                        h = 0
                    elseif math.abs(h) > 2 * math.pi + 0.01 then
                        h = math.rad(h)
                    end
                    table.insert(nodes, { nx, ny, nz, h, dist3(nx, ny, nz, x, y, z) })
                end
            end
        end
        table.sort(nodes, function(a, b) return a[5] < b[5] end)
        for _, n in nodes do
            -- Right of the centre line: forward is (-sin h, cos h), right is (cos h, sin h).
            local cx, cy = n[1] + math.cos(n[4]) * CFG.curb_m, n[2] + math.sin(n[4]) * CFG.curb_m
            if interior_at(cx, cy, n[3] + 1.0) == 0 then
                return cx, cy, n[3], n[4]
            elseif interior_at(n[1], n[2], n[3] + 1.0) == 0 then
                return n[1], n[2], n[3], n[4]
            end
        end
    end
    return nil, nil, nil, nil
end

local function place_car(v: any, x: number, y: number, z: number, h: number)
    pcall(N, "STREAMING::REQUEST_COLLISION_AT_COORD", "v3->", x, y, z)
    pcall(N, "ENTITY::SET_ENTITY_VELOCITY", "h,v3->", v, 0.0, 0.0, 0.0)
    pcall(N, "ENTITY::SET_ENTITY_COORDS_NO_OFFSET", "h,v3,b,b,b,f32->", v, x, y, z + 0.5, false, false, false, 0.0)
    pcall(N, "ENTITY::SET_ENTITY_HEADING", "h,f32->", v, h)
    pcall(N, "VEHICLE::SET_VEHICLE_ON_GROUND_PROPERLY", "h,b,i32,b->b", v, true, 0, true)
end

-- Who you are, once the game knows (it answers 0 while a save is still loading).
local function refresh_who()
    local w = character()
    if w == "Jason" or w == "Lucia" then
        who = w
    elseif who == "?" then
        who = w
    end
end

-- Your character's car near you, by the game's answer on whose it is: picked up the moment it's out,
-- e.g. taken from the garage or called, so the save gets the car you have out now.
local function scan_active(ped: any, dt: number)
    scan_t += dt
    if scan_t < CFG.scan_every_s then
        return
    end
    scan_t = 0.0
    refresh_who()
    local x, y, z = coords(ped)
    if x == nil or mission() then
        return
    end
    local ok, set = pcall(N, "ITEMSETS::CREATE_ITEMSET", "b->i32", true)
    if not ok or type(set) ~= "number" or set <= 0 then
        return
    end
    pcall(N, "ENTITY::_GET_ENTITIES_NEAR_POINT", "v3,f32,i32,i32->i32", x, y, z, CFG.scan_m, set, 2)
    local n = tonumber(ask("ITEMSETS::GET_ITEMSET_SIZE", "i32->i32", set)) or 0
    local mine = nil
    for i = 0, math.min(n, 128) - 1 do
        local item = ask("ITEMSETS::GET_INDEXED_ITEM_IN_ITEMSET", "i32,i32->i32", i, set)
        local v = ask("MISC::_GET_VEHICLE_FROM_INDEXED_ITEM", "i32->h", item)
        if v ~= nil and v ~= 0 and ask("ENTITY::GET_ENTITY_POPULATION_TYPE", "h->i32", v) == 8
            and exists(v) and not dead(v) and protagonist_car(car_facts(v)) then
            local a = owned(v, ped)
            if a then
                mine = v
            end
        end
    end
    pcall(N, "ITEMSETS::DESTROY_ITEMSET", "i32->", set)
    if mine ~= nil and mine ~= my_car then
        local m = model(mine)
        if m ~= nil then
            my_car, my_car_model = mine, m
            local vx, vy, vz = coords(mine)
            log(string.format("the game says %s's car is %s, %.0f m from you", who, m,
                if vx ~= nil then dist3(vx :: number, vy :: number, vz :: number, x :: number, y :: number, z :: number) else -1))
        end
    end
end

-- After the move, the picture can stay where the game first put you until you press something. The
-- game camera itself said it was by you (19 Dec), so the rendered camera is what's checked. Once after
-- the move: script cameras off, the game camera reset, then the look stick nudged for two frames each
-- way (net zero), as if you'd touched it.
local LOOK_LR = vise.joaat("INPUT_LOOK_LR")
local function cam_distances(ped: any): (number?, number?)
    local px, py, pz = coords(ped)
    if px == nil then
        return nil, nil
    end
    local ok1, gx, gy, gz = pcall(N, "CAMERA::GET_GAMEPLAY_CAM_COORD", "->v3")
    local ok2, rx, ry, rz = pcall(N, "CAMERA::GET_FINAL_RENDERED_CAM_COORD", "->v3")
    local g = if ok1 and type(gx) == "number" then dist3(gx, gy, gz, px :: number, py :: number, pz :: number) else nil
    local r = if ok2 and type(rx) == "number" then dist3(rx, ry, rz, px :: number, py :: number, pz :: number) else nil
    return g, r
end

local function camera_step(ped: any, dt: number)
    cam_t -= dt
    cam_tries += 1
    if cam_tries == 1 then
        local g, r = cam_distances(ped)
        log(string.format("camera after the move: game camera %s m from you, rendered camera %s m",
            if g then string.format("%.0f", g) else "?", if r then string.format("%.0f", r) else "?"))
        pcall(N, "CAMERA::RENDER_SCRIPT_CAMS", "b,b,i32,b,b,i32->", false, false, 0, true, false, 0)
        pcall(N, "CAMERA::_RESET_GAMEPLAY_CAM_HEADING_AND_PITCH", "->")
    elseif cam_tries <= 5 then
        pcall(N, "PAD::SET_CONTROL_VALUE_NEXT_FRAME", "i32,u32,f32->b", 0, LOOK_LR, if cam_tries <= 3 then 0.15 else -0.15)
    elseif cam_tries == 6 or cam_t <= 0.0 then
        local g, r = cam_distances(ped)
        log(string.format("camera after the reset and nudge: game camera %s m from you, rendered camera %s m",
            if g then string.format("%.0f", g) else "?", if r then string.format("%.0f", r) else "?"))
        cam_t = 0.0
    end
end

-- After the move: finds the game's copy of your car and brings it to you.
local function car_step(ped: any, dt: number)
    local s = target :: Spot
    local c = s.car :: Car
    t += dt
    if t < car_next then
        return
    end
    car_next = t + 1.0
    car_tries += 1
    if car_tries == 1 then
        log(string.format("looking for your car (%s)%s", c.model,
            if pre_car == nil then ": not seen where the game put you"
            elseif exists(pre_car) then if car_hidden then ": brought along, parking it" else ": seen where the game put you"
            else ": the one seen where the game put you is gone"))
    end
    -- Brought along under your spot: parked straight away, no search.
    if car_hidden and pre_car ~= nil and exists(pre_car) and not dead(pre_car) then
        local v = pre_car
        pcall(N, "ENTITY::FREEZE_ENTITY_POSITION", "h,b->", v, false)
        car_hidden = false
        if c.inside then
            place_car(v, s.x, s.y, s.z, c.h)
            pcall(N, "PED::SET_PED_INTO_VEHICLE", "h,h,i32->", ped, v, -1)
            log("put you back in your car at your spot")
        else
            local px, py, pz, ph = park_spot(s.x, s.y, s.z)
            if px ~= nil then
                place_car(v, px :: number, py :: number, pz :: number, ph :: number)
                log(string.format("parked your car at the road (%.1f, %.1f, %.1f), %.0f m from your spot", px :: number,
                    py :: number, pz :: number, dist3(px :: number, py :: number, pz :: number, s.x, s.y, s.z)))
            elseif s.interior == 0 and interior_at(s.x + math.cos(s.h) * 4.0, s.y + math.sin(s.h) * 4.0, s.z) == 0 then
                -- No road within ~275 m, but you're outdoors: beside you, facing your way.
                local bx, by = s.x + math.cos(s.h) * 4.0, s.y + math.sin(s.h) * 4.0
                place_car(v, bx, by, s.z, s.h)
                log(string.format("no road within ~275 m of your spot; parked your car beside you at (%.1f, %.1f, %.1f)", bx, by, s.z))
            elseif car_home ~= nil then
                -- Indoors with no road near: back where the game had parked it, never inside.
                local hm = car_home :: { number }
                place_car(v, hm[1], hm[2], hm[3], hm[4])
                log("no road within ~275 m of your indoor spot; your car went back where the game had parked it")
            end
        end
        my_car, my_car_model, pre_car = v, c.model, nil
        target = nil
        enter("play")
        return
    end
    if car_hidden then
        car_hidden = false
        log("your car was gone after being brought along; searching for it")
    end
    local found: { any } = {}
    local seen: { [any]: boolean } = {}
    local listed = cars_near(s.x, s.y, s.z, CFG.car_search_m, c.model, found, seen)
    if dist3(c.x, c.y, c.z, s.x, s.y, s.z) > CFG.car_search_m * 0.5 then
        listed += cars_near(c.x, c.y, c.z, CFG.car_search_m, c.model, found, seen)
    end
    local g = game_xyz
    if g ~= nil and dist3(g[1], g[2], g[3], s.x, s.y, s.z) > CFG.car_search_m * 0.5 then
        listed += cars_near(g[1], g[2], g[3], CFG.car_search_m, c.model, found, seen)
    end
    if pre_car ~= nil and exists(pre_car) and not seen[pre_car] then
        table.insert(found, pre_car)
    end
    -- The best match: not driven by someone else, kept by the game, closest to where it was saved.
    local best, best_d, best_f = nil, math.huge, nil
    local why_not: { string } = {}
    for _, v in found do
        local driver = ask("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", v, -1)
        if dead(v) then
            table.insert(why_not, "destroyed")
        elseif not (driver == ped or not exists(driver)) then
            table.insert(why_not, "someone in the driver's seat (" .. tostring(driver) .. ")")
        elseif not is_yours(car_facts(v)) then
            table.insert(why_not, "not kept by the game: " .. facts_text(car_facts(v)))
        end
        if not dead(v) and (driver == ped or not exists(driver)) then
            local f = car_facts(v)
            local x, y, z = coords(v)
            if x ~= nil and is_yours(f) then
                local d = dist3(x :: number, y :: number, z :: number, c.x, c.y, c.z)
                if d < best_d then
                    best, best_d, best_f = v, d, f
                end
            end
        end
    end
    if best == nil then
        if t >= CFG.car_search_s then
            log(string.format("your car (%s) wasn't found after %ds (%d searches, %d cars listed, %d of that model%s); it stays wherever the game put it",
                c.model, math.floor(t), car_tries, listed, #found,
                if #why_not > 0 then ": " .. table.concat(why_not, "; ") else ""))
            target = nil
            enter("play")
        end
        return
    end
    local x, y, z = coords(best)
    local from = dist3(x :: number, y :: number, z :: number, s.x, s.y, s.z)
    if c.inside and from > 2.0 then
        -- You saved while driving it: back in it, where you were.
        place_car(best, s.x, s.y, s.z, c.h)
        pcall(N, "PED::SET_PED_INTO_VEHICLE", "h,h,i32->", ped, best, -1)
        log(string.format("found your car %.0f m away (%s) after %.1f s; put you back in it at your spot",
            from, facts_text(best_f :: CarFacts), t))
    elseif from <= CFG.car_leave_m then
        log(string.format("your car is already %.0f m from your spot; left it there", from))
    else
        local px, py, pz, ph = park_spot(s.x, s.y, s.z)
        if px == nil then
            log(string.format("found your car %.0f m away, but no road within ~275 m of your spot that isn't indoors; left it", from))
        else
            place_car(best, px :: number, py :: number, pz :: number, ph :: number)
            log(string.format("found your car %.0f m away (%s) after %.1f s; parked it at the road (%.1f, %.1f, %.1f), %.0f m from your spot",
                from, facts_text(best_f :: CarFacts), t, px :: number, py :: number, pz :: number,
                dist3(px :: number, py :: number, pz :: number, s.x, s.y, s.z)))
        end
    end
    my_car, my_car_model, pre_car = best, c.model, nil
    target = nil
    enter("play")
end

-- ------------------------------------------------------------------ restoring you

local function start_car_or_play(s: Spot)
    if CFG.bring_car and s.car ~= nil and not mission() then
        target = s
        car_next, car_tries = 0.0, 0
        enter("car")
    else
        release_hidden_car(if mission() then "a mission started" else "no car to park")
        target = nil
        enter("play")
    end
end

-- Starts loading the world at your spot (the same calls lib/leonida_tour uses for its warps).
local function preload_start(s: Spot)
    if preloading or not CFG.preload then
        return
    end
    preloading = true
    pcall(N, "STREAMING::SET_FOCUS_POS_AND_VEL", "v3,v3->", s.x, s.y, s.z, 0.0, 0.0, 0.0)
    if yes(ask("STREAMING::IS_LOAD_SCENE_ACTIVE", "->b")) then
        pcall(N, "STREAMING::LOAD_SCENE_STOP", "->")
    end
    pcall(N, "STREAMING::LOAD_SCENE_START_SPHERE", "v3,f32,i32->b", s.x, s.y, s.z, 60.0, 0)
    pcall(N, "STREAMING::REQUEST_COLLISION_AT_COORD", "v3->", s.x, s.y, s.z)
    if s.interior ~= 0 then
        pcall(N, "INTERIOR::PIN_INTERIOR_IN_MEMORY", "i32->", s.interior)
    end
end

local function preload_stop()
    if preloading then
        preloading = false
        pcall(N, "STREAMING::LOAD_SCENE_STOP", "->")
        pcall(N, "STREAMING::CLEAR_FOCUS", "->")
    end
end

-- Puts the ped at the spot, once ground / interior there are loaded (or after a timeout).
local function stream_step(ped: any, dt: number)
    local s = target :: Spot
    t += dt
    if frozen == nil then
        if vehicle_of(ped) ~= nil then
            pcall(N, "TASK::CLEAR_PED_TASKS_IMMEDIATELY", "h->", ped)
        end
        pcall(N, "ENTITY::FREEZE_ENTITY_POSITION", "h,b->", ped, true)
        frozen = ped
        if s.interior ~= 0 then
            pcall(N, "INTERIOR::PIN_INTERIOR_IN_MEMORY", "i32->", s.interior)
        end
        pcall(N, "ENTITY::SET_ENTITY_COORDS_NO_OFFSET", "h,v3,b,b,b,f32->", ped, s.x, s.y, s.z, false, false, false, 0.0)
        pcall(N, "ENTITY::SET_ENTITY_HEADING", "h,f32->", ped, s.h)
        -- Your car comes along at once (out of sight, frozen under your spot), so the game doesn't
        -- drop it when you're suddenly far from it; it's parked once the world there has loaded.
        if pre_car ~= nil and exists(pre_car) then
            pcall(N, "ENTITY::FREEZE_ENTITY_POSITION", "h,b->", pre_car, true)
            pcall(N, "ENTITY::SET_ENTITY_COORDS_NO_OFFSET", "h,v3,b,b,b,f32->", pre_car, s.x, s.y, s.z - 30.0, false, false, false, 0.0)
            car_hidden = true
        end
    end
    pcall(N, "STREAMING::REQUEST_COLLISION_AT_COORD", "v3->", s.x, s.y, s.z)
    local ground = yes(ask("ENTITY::HAS_COLLISION_LOADED_AROUND_POSITION", "v3->b", s.x, s.y, s.z))
    local room = s.interior == 0 or yes(ask("INTERIOR::IS_INTERIOR_READY", "i32->b", s.interior))
    local timed_out = t >= CFG.stream_timeout_s
    if (ground and room and t >= 0.2) or timed_out then
        -- Placed again now that the world is there, so nothing nudged you while it streamed in.
        pcall(N, "ENTITY::SET_ENTITY_COORDS_NO_OFFSET", "h,v3,b,b,b,f32->", ped, s.x, s.y, s.z, false, false, false, 0.0)
        pcall(N, "ENTITY::SET_ENTITY_HEADING", "h,f32->", ped, s.h)
        unfreeze()
        preload_stop()
        if CFG.snap_camera then
            cam_t, cam_tries = 2.0, 0
        end
        log(string.format("put you back at your spot; the world there loaded in %.1f s%s (%.1f s after the load)",
            t, if timed_out then string.format(" -- not fully: ground %s, interior %s", tostring(ground), tostring(room)) else "",
            load_t))
        start_car_or_play(s)
    end
end

-- After a load: waits until the game is done placing you, then decides whether to move you.
local function load_step(ped: any, dt: number)
    t += dt
    if t >= CFG.give_up_s then
        preload_stop()
        log(string.format("the game wasn't ready after %ds; left you where you are", CFG.give_up_s))
        target = nil
        enter("play")
        return
    end
    if faded() or switching() or dead(ped) then
        still_t = 0.0
        return
    end
    local x, y, z = coords(ped)
    if x == nil then
        return
    end
    local sp = target :: Spot
    if not sp.mission and dist3(sp.x, sp.y, sp.z, x :: number, y :: number, z :: number) >= CFG.near_m then
        preload_start(sp)
    end
    if last_xyz ~= nil and math.abs(x - last_xyz[1]) + math.abs(y - last_xyz[2]) + math.abs(z - last_xyz[3]) < 0.25 then
        still_t += dt
    else
        still_t = 0.0
    end
    last_xyz = { x :: number, y :: number, z :: number }
    if still_t < CFG.settle_s then
        return
    end
    game_xyz = { x :: number, y :: number, z :: number }
    local s = target :: Spot
    local d = dist3(s.x, s.y, s.z, x :: number, y :: number, z :: number)
    local why: string? = nil
    if s.mission then
        why = "the save was made during a mission"
    elseif mission() then
        why = "a mission is running"
    elseif s.vehicle and CFG.vehicle == "skip" and not (s.car ~= nil and (s.car :: Car).inside) then
        why = "the save was made in a vehicle (CFG.vehicle = \"skip\")"
    elseif s.interior ~= 0 and not CFG.interiors then
        why = "the save was made inside an interior (CFG.interiors = false)"
    elseif d < CFG.near_m then
        why = string.format("the game already put you %.1f m from it", d)
    end
    if why ~= nil then
        preload_stop()
        log(string.format("not moving you (%s); the game placed you at (%.1f, %.1f, %.1f) after %.1f s",
            why, x :: number, y :: number, z :: number, t))
        target = nil
        enter("play")
        return
    end
    log(string.format("the game placed you at (%.1f, %.1f, %.1f) after %.1f s; moving you %.0f m to your spot",
        x :: number, y :: number, z :: number, t, d))
    pre_car, car_hidden = nil, false
    local c = s.car
    if CFG.bring_car and not mission() then
        -- Looked for here, before the move, while your safehouse (where the game put you, and where both
        -- characters' cars are parked) is still loaded.
        refresh_who()
        local best_d = math.huge
        local how = "?"
        local listed = 0
        local cars: { { v: any, d: number, mine: boolean } } = {}
        local okset, set = pcall(N, "ITEMSETS::CREATE_ITEMSET", "b->i32", true)
        if okset and type(set) == "number" and set > 0 then
            pcall(N, "ENTITY::_GET_ENTITIES_NEAR_POINT", "v3,f32,i32,i32->i32", x, y, z, CFG.car_search_m, set, 2)
            listed = tonumber(ask("ITEMSETS::GET_ITEMSET_SIZE", "i32->i32", set)) or 0
            for i = 0, math.min(listed, 256) - 1 do
                local item = ask("ITEMSETS::GET_INDEXED_ITEM_IN_ITEMSET", "i32,i32->i32", i, set)
                local v = ask("MISC::_GET_VEHICLE_FROM_INDEXED_ITEM", "i32->h", item)
                -- The population type first: one call, and almost no car is type 8.
                if v ~= nil and v ~= 0 and ask("ENTITY::GET_ENTITY_POPULATION_TYPE", "h->i32", v) == 8
                    and exists(v) and not dead(v) and protagonist_car(car_facts(v)) then
                    local vx, vy, vz = coords(v)
                    if vx ~= nil then
                        table.insert(cars, { v = v, mine = owned(v, ped),
                            d = dist3(vx :: number, vy :: number, vz :: number, x :: number, y :: number, z :: number) })
                    end
                end
            end
            pcall(N, "ITEMSETS::DESTROY_ITEMSET", "i32->", set)
        end
        table.sort(cars, function(p1, p2) return p1.d < p2.d end)
        for _, k in cars do
            log(string.format("  character car at the safehouse: %s, %.0f m; the game says yours: %s",
                tostring(model(k.v)), k.d, tostring(k.mine)))
        end
        -- The game's answer. If it says several are yours (one character took both out), the one saved
        -- with your spot wins, else the nearest (cars is sorted nearest first).
        local pick = nil
        local owned_n = 0
        for _, k in cars do
            if k.mine then
                owned_n += 1
                if pick == nil or (c ~= nil and model(k.v) == c.model and model(pick.v) ~= c.model) then
                    pick = k
                end
            end
        end
        if pick ~= nil then
            how = if owned_n == 1 then "the game says it's yours"
                elseif c ~= nil and model(pick.v) == c.model then string.format("the game says %d are yours; the one saved with your spot", owned_n)
                else string.format("the game says %d are yours; the nearest", owned_n)
        end
        if pick == nil and c ~= nil then
            for _, k in cars do
                if model(k.v) == c.model then
                    pick, how = k, "the car saved with your spot (the game didn't say whose is whose)"
                    break
                end
            end
        end
        if pick == nil and #cars == 1 then
            pick, how = cars[1], "the only character car there"
        end
        car_home = nil
        if pick ~= nil then
            pre_car, best_d = pick.v, pick.d
            local gm = model(pre_car)
            local vx, vy, vz = coords(pre_car)
            car_home = { vx or x, vy or y, vz or z, heading(pre_car) }
            if gm ~= nil and (c == nil or c.model ~= gm) then
                -- Another car than the saved one: parked by the road at your spot.
                s.car = { model = gm :: string, x = vx or s.x, y = vy or s.y, z = vz or s.z, h = heading(pre_car), inside = false }
            end
        elseif #cars > 1 then
            log(string.format("  %d character cars and no answer from the game on whose is whose: none taken", #cars))
        end
        log(string.format("as %s, around where the game put you (%d cars listed)%s", who, listed,
            if pre_car ~= nil then string.format("; %s (%s) is %.0f m from you: taken along", how,
                tostring(model(pre_car)), best_d) else "; none of yours"))
    end
    enter("stream")
end

-- Watches for a save being loaded.
local function watch_generation(ped: any?)
    local ok, g, payload, why = pcall(gu.save_get, SAVE_NAME)
    if not ok or type(g) ~= "number" or g == gen then
        return
    end
    if payload == nil and why == "not_read" then
        return -- the save's data isn't readable yet; asked again next tick
    end
    unfreeze()
    release_hidden_car("another save was loaded")
    local was_first = first_seen
    first_seen = false
    gen = g
    written, writes, load_t, game_xyz = nil, 0, 0.0, nil
    preload_stop()
    my_car, my_car_model, seen_car, pre_car, car_hidden = nil, nil, nil, nil, false
    seen_active, scan_t, cam_t = {}, 0.0, 0.0
    who = "?"
    refresh_who()
    local s = decode(payload)
    car_rec = nil
    if s ~= nil and s.car ~= nil then
        local c = table.clone(s.car :: Car)
        c.inside = false
        car_rec = c -- still yours after the load, until you drive another car of yours
    end
    if s == nil then
        log(string.format("save loaded (%d): it has no saved spot yet (made before this mod, or a new game)%s", g,
            if type(payload) == "string" then string.format("; unreadable data: %q", string.sub(payload, 1, 80)) else ""))
        target = nil
        enter("play")
        return
    end
    -- The script started (or was reloaded) with a save already being played: the spot in the save is
    -- the one this script kept a moment ago, so it's not a fresh load. Only act if you're far from it.
    if was_first and ped ~= nil then
        local x, y, z = coords(ped)
        if x ~= nil and not faded() and dist3(s.x, s.y, s.z, x :: number, y :: number, z :: number) < 50 then
            log(string.format("save %d already being played (script start/reload); keeping your spot", g))
            target = nil
            enter("play")
            return
        end
    end
    log(string.format("save loaded (%d): saved spot %s", g, fmt(s)))
    target = s
    enter("load")
end

-- ------------------------------------------------------------------ tick

vise.on_tick(function(dt: number)
    local step = if dt > 0.0 then math.min(dt, 0.25) else (1.0 / 60.0)
    load_t += step
    local ped = player()
    watch_generation(ped)
    watch_saves(step)
    if ped == nil then
        return
    end
    if phase == "load" then
        load_step(ped, step)
    elseif phase == "stream" then
        if frozen ~= nil and frozen ~= ped then
            unfreeze() -- the player ped changed under us (character switch)
            log("you switched character while being moved; stopped")
            release_hidden_car("character switch")
            target = nil
            enter("play")
            return
        end
        stream_step(ped, step)
    elseif phase == "car" then
        car_step(ped, step)
    elseif phase == "play" then
        keep_spot(ped, step)
        if CFG.bring_car then
            scan_active(ped, step)
        end
    end
    if cam_t > 0.0 and (phase == "car" or phase == "play") then
        camera_step(ped, step)
    end
end)

vise.on_unload(function(reason)
    unfreeze()
    preload_stop()
    release_hidden_car("script " .. tostring(reason))
    log("unloaded (" .. tostring(reason) .. ")")
end)

log(string.format("loaded: writes every %.0f s, near %.0f m, vehicle %s, interiors %s, bring car %s",
    CFG.write_every_s, CFG.near_m, CFG.vehicle, tostring(CFG.interiors), tostring(CFG.bring_car)))
