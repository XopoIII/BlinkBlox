--!strict
--!native
--!optimize 2

--- Reserves the channel indices `state` payloads travel under, once every declaration has taken
--- its own.
---
--- State reliable sections travel as one more event on the reliable channel; newest fields, when a
--- state has any, travel as one more event on the unreliable channel. The slots sit after every
--- declared event and function, so no declaration's index moves. A schema without state reserves
--- nothing and emits nothing, so its modules stay byte for byte what they were.
local Decode = require("./Decode")
local State = require("./State")

local StateChannels = {}

function StateChannels.Reserve()
	if not State.UsesStates then
		return
	end

	local Reliable = State.Channels.Reliable
	local ReliableIndex = Reliable.Count
	Reliable.Count = ReliableIndex + 1
	State.StateReliableIndex = ReliableIndex
	State.Events.Push(`EventNames.Reliable[{ReliableIndex}] = "State"`)

	local Ready = Decode.Open(false, ReliableIndex, nil)
	if State.Context == "Server" then
		Ready:Line("StateReadyPlayer(Player)")
	elseif State.Context == "Client" then
		Ready:Line("StateClientDecode()")
	end

	if not State.HasNewest then
		return
	end

	local Unreliable = State.Channels.Unreliable
	local UnreliableIndex = Unreliable.Count
	Unreliable.Count = UnreliableIndex + 1
	State.StateUnreliableIndex = UnreliableIndex
	State.Events.Push(`EventNames.Unreliable[{UnreliableIndex}] = "StateNewest"`)

	if State.Context == "Client" then
		local Newest = Decode.Open(true, UnreliableIndex, nil)
		Newest:Line("StateClientDecodeNewest()")
	elseif State.Context == "Server" then
		--> The server writes newest updates into the same unreliable batches as its events.
		State.UsesBatches = true
	end
end

return StateChannels
