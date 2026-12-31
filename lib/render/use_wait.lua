-- One shared function that ends the short wait after you use something, once the server's reply arrives. Pure.
-- Used by the renderer, the shop and the pack screen.
--
-- Technical notes:
-- The wait is the event a use's exit state `st` carries as st.wait_ev (queue_use_wait in renderer use_action and in shop_support). When the
-- reply is in, the wait stops blocking and the stream is spliced in when it is handled. The renderer's held use, a shop use / redeem and a
-- pack pick's use all release through this one function.
-- CLASS: three copies of one release drift (mod class 2).
return function(st)
	st.landed = true
	if st.wait_ev then st.wait_ev.blocking = false end
end
