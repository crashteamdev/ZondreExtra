-- Zondre: replaces HGTS_StormMood_SP.lua, server/HGTS_StormMood_Server.lua and
-- client/HGTS_StormMood_Client.lua. One runner on OnClimateTick wherever the
-- climate is simulated (singleplayer, dedicated/hosted server); MP clients only
-- receive the result through the vanilla climate sync.
require("HGTS_StormMoodCore").install()
