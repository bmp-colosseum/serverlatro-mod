-- Animation recipe for the Balance step: intentionally empty, because the game's own function plays it.
-- The file stays because the bootstrap loads one recipe file per kind of step.
--
-- Technical notes:
-- No rows. The balance step (back.lua Back:trigger_effect, context 'final_scoring_step') is vanilla's own function. The event player
-- CALLS it for the server's BALANCE entry (lib/basic_animations.lua balance; lovely press.balance_gate / press.balance_totals).
-- The file stays because the bootstrap's flow map loads it (serverlatro.lua F.flows).
return { rows = {}, build = function() return {} end }
