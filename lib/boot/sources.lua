-- The coverage-only state-source registrations (moved out of F.install_hooks, cleanup-b). F.install_hooks calls this chunk ONCE, at the
-- same point it ran inline, with (ServerDriven, SMODS, BB). Not a module: it references SMODS, which modules may not.
return function(ServerDriven, SMODS, BB)
	-- STATE SOURCES, coverage-only registrations: these level_writes/primes run at their call moments
	-- (apply_view / fix the screen / draw prime / shop build), not via an install wrap -- registering
	-- them puts every server-driven hook point in ONE report (ServerDriven.report). Generators register with
	-- install closures at their sites below; ServerDriven.install_all() runs at the end of F.install_hooks.
	ServerDriven.register("blind.select", { kind = "write_server_value", target = "G.GAME.round_resets",
		desc = "ante + small/big skip tags + boss row fed before the select screen builds" })
	ServerDriven.register("hand.levels", { kind = "write_server_value", target = "G.GAME.hands",
		desc = "poker-hand levels + chips/mult recomputed from the server's levels" })
	ServerDriven.register("blind.counts", { kind = "write_server_value", target = "G.GAME.round_resets.{hands,discards}",
		desc = "the server's round base fed at the new_round gate: native's assignment and its boss's ease start from the server's numbers" })
	ServerDriven.register("shop.slots", { kind = "write_server_value", target = "G.GAME.shop + G.load_shop_*",
		desc = "slot count + voucher/booster load tables at shop build" })
	ServerDriven.register("shop.reroll_cost", { kind = "write_server_value", target = "current_round.reroll_cost",
		desc = "reroll price from the server (native's own increment drifts)" })
	ServerDriven.register("round.decision", { kind = "write_server_value", target = "blind.chips/hands_left",
		desc = "win/lose decision inputs incl. the PvP forcing rules" })
	ServerDriven.register("jokers.grant", { kind = "write_server_value", target = "create_card+add_to_deck+emplace",
		desc = "server-granted jokers spawned via the native Judgement recipe" })
	ServerDriven.register("consumables.grant", { kind = "write_server_value", target = "create_card+add_to_deck+emplace (G.consumeables)",
		desc = "server-granted consumables (tags/jokers) spawned via the native create recipe" })
	ServerDriven.register("consumable.native_use", { kind = "turned_off", target = "Card:use_consumeable (via use_card hook)",
		desc = "native consumable effect suite CUT: visual consume only, server renders outcomes" })
	-- L6b: the rolls are switched off AT THE ROLL, not by zeroing the shared numerator, so the "1 in N" tooltips can show the
	-- server's number (F.render_odds writes VIEW.facts.probabilityNumerator into G.GAME.probabilities.normal). Under
	-- Steamodded every vanilla roll site (glass, Lucky, Wheel of Fortune, Gros Michel, Bloodstone, Space Joker, ... and
	-- The Wheel boss) is lovely-patched to SMODS.pseudorandom_probability (lovely/listed_probabilities.toml,
	-- lovely/better_calc.toml:643, lovely/perma_bonus.toml:175), which draws pseudorandom(seed) < numerator / denominator.
	-- Online, it answers "no" without drawing. This lives in a boot helper (lib/boot/), not a module, because the modules may not reference SMODS
	-- (test/modules_spec.lua static rule). If the function is missing the install fails and F.render_odds falls back to the
	-- zeroed numerator, so a native roll can never succeed either way.
	ServerDriven.register("probability.rolls", { kind = "turned_off", target = "SMODS.pseudorandom_probability",
		desc = "native probability rolls (glass shatter, Bloodstone-class) always fail while online; Lucky rolls answer the server replay",
		install = function()
			if not (SMODS and type(SMODS.pseudorandom_probability) == "function") then error("no SMODS.pseudorandom_probability") end
			-- no Lua assignment to SMODS.pseudorandom_probability. The gate is the first statement of the function in our
			-- Steamodded fork (the retired Steamodded fork src/utils.lua, `-- Serverlatro:`); it calls BB.pseudorandom_probability only while BB.online(),
			-- and this is its one add-on. Every native roll fails while online: the server decides every outcome (Lucky hits come from the
			-- steps through the event player).
			BB.round_add_on("pseudorandom_probability", function()
				ServerDriven.hit("probability.rolls")
				return false
			end)
		end })
	ServerDriven.register("money.render", { kind = "write_server_value", target = "G.GAME.dollars / current_round.dollars",
		desc = "money rendered from the server store at 3 moments: mid-blind, cash-out, post-transaction" })
	ServerDriven.register("shop.voucher", { kind = "write_server_value", target = "current_round.voucher",
		desc = "native builds its voucher card from this key (game.lua:3126)" })
end
