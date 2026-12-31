-- Plain-English notes on how each lobby ruleset differs from BMP, shown on the RULES button of the lobby.
-- Hand-written data only.
--
-- Technical notes:
-- Hand-written data, no engine keys: every text is one or two short sentences of ASCII English, under 200 characters. Keyed by the
-- server's ruleset name; a ruleset with no entry shows no notes. Pure data (no smods, no G): the specs load it with dofile / require.

local STANDARD = {
	{ id = "chicot-timing", text = "Chicot cancels the boss before it does anything. With Water, Burglar and Chicot you start with 0 discards, not 3." },
	{ id = "blind-start-slot", text = "A joker that destroys another when the blind starts frees that slot for the jokers after it. Madness left of Riff-raff lets Riff-raff make a joker." },
	{ id = "interest-timing", text = "Interest is fixed when the round ends. Using a Hermit or selling a joker afterwards does not change it." },
	{ id = "pvp-deck-out", text = "If you run out of cards in a PvP blind before your first hand, you lose a life." },
	{ id = "pvp-deck-out-after-hands", text = "If you run out of cards after playing hands, you keep your remaining hands and lose no life. BMP sets your hands to 0." },
	{ id = "pvp-clock", text = "When your PvP clock runs out you lose a life. BMP 1.0.6 takes a hand and adds 10 seconds instead." },
	{ id = "pvp-clock-base", text = "Your PvP clock starts at 90 seconds and gains 10 per hand. BMP starts it at 60." },
	{ id = "pvp-clock-animation", text = "Your PvP clock waits while your hand counts up. BMP stops its clock during animations, but only from a budget that refills." },
	{ id = "pvp-green-hands-money", text = "Green Deck gets $2 for each unused hand at the end of a PvP blind. No other deck does, as in BMP." },
	{ id = "lobby-draft", text = "The lobby host can turn on a deck and stake draft. BMP only drafts in matchmaking." },
	{ id = "cocktail-recipe", text = "The lobby host edits the Cocktail recipe: each deck allowed, forced or off. Left alone it is Abandoned, Erratic and Checkered. BMP rolls a new recipe in a private lobby." },
	{ id = "no-ready-check", text = "There is no ready check before a PvP blind. BMP waits up to 2 seconds for one." },
}

return {
	standard = STANDARD,
}
