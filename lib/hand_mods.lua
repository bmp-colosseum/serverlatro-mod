-- hand_mods: the hand-shape rules in force (Four Fingers, Shortcut, Smeared Joker, ...) as the SERVER states them, pure data in, data out.
--
-- The hand label shown while cards are selected comes from native's poker-hand evaluation, which asks SMODS.four_fingers() / shortcut() /
-- smeared_check(). Those look for the vanilla joker keys, which no registered joker has (every key is j_srv_*), so the label ignored the rules.
-- CLASS: native decides a hand-shape rule the server owns. The server's view carries the rules it types hands with
-- (`facts.handMods`, ScoringEngine.activeMods: a boss-disabled, expired or face-down joker is already counted or not as scoring has it),
-- and the answers below are read from that list ONLY. No joker key, content row or owned-joker row is consulted, so there is no second copy
-- of the rule to drift. The fork gates in the retired Steamodded fork (BB.four_fingers / shortcut / smeared_check) call them while the mod is online.
--
--   set(names)              names = view.facts.handMods (lowercase list, nil = none in force) -> set { smeared = true, ... }
--   now(view)               the set for S.VIEW, nil without a view / facts
--   four_fingers(set)       4 when granted, else 5 (the SMODS.four_fingers answer)
--   shortcut(set)           true when granted
--   smeared(set, card_suit, suit)   true when the set grants smeared and the two suits are of one colour
-- A data chunk loaded through ctx.load_lib (test/modules_spec.lua: locals and one return at chunk scope).
local function set(names)
	local out = {}
	for _, name in ipairs(names or {}) do out[name] = true end
	return out
end

-- The set in force for the view the mod holds: nil when there is no view yet (the native answer stands), else the server's list
-- (a view without the key means NO rule is in force, not "unknown": the server leaves it out when empty).
local function now(view)
	if type(view) ~= "table" or type(view.facts) ~= "table" then return nil end
	return set(view.facts.handMods)
end

local function four_fingers(s) return s.four_fingers and 4 or 5 end

local function shortcut(s) return s.shortcut == true end

local RED = { Hearts = true, Diamonds = true }
local BLACK = { Spades = true, Clubs = true }

local function smeared(s, card_suit, suit)
	if not s.smeared then return false end
	return (RED[card_suit] and RED[suit] or BLACK[card_suit] and BLACK[suit]) == true
end

return { set = set, now = now, four_fingers = four_fingers, shortcut = shortcut, smeared = smeared }
