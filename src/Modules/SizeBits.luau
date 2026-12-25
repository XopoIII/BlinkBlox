--!strict
--- Small width helpers shared by the size analysis and its callers.
local SizeBits = {}

--- Bytes a set partition costs, mirroring `Prefabs.GetTypeToUseByBits`.
function SizeBits.PartitionBytes(Flags: number): number
	if Flags <= 8 then
		return 1
	elseif Flags <= 16 then
		return 2
	end

	return 4
end

--- Bits an enum's index or a tag takes: as few as tell `Count` values apart, and at least one.
--- Mirrors `Bits.Width` in the generator.
function SizeBits.IndexBits(Count: number): number
	local Width = 1
	while 2 ^ Width < Count do
		Width += 1
	end
	return Width
end

return SizeBits
