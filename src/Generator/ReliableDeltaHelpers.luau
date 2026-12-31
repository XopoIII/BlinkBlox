--!strict
--- Generated-code bodies for ReliableDelta (XOR/add/sub/transpose helpers).
return [[
local function ReliableDeltaXor(
    Source: buffer,
    SourceOffset: number,
    Other: buffer,
    OtherOffset: number,
    Destination: buffer,
    DestinationOffset: number,
    Length: number
)
    local Full = Length - (Length % 4)
    local At = 0
    while At < Full do
        buffer.writeu32(
            Destination,
            DestinationOffset + At,
            bit32.bxor(buffer.readu32(Source, SourceOffset + At), buffer.readu32(Other, OtherOffset + At))
        )
        At += 4
    end
    while At < Length do
        buffer.writeu8(
            Destination,
            DestinationOffset + At,
            bit32.bxor(buffer.readu8(Source, SourceOffset + At), buffer.readu8(Other, OtherOffset + At))
        )
        At += 1
    end
end

local function ReliableDeltaSub(
    Source: buffer,
    SourceOffset: number,
    Other: buffer,
    OtherOffset: number,
    Destination: buffer,
    DestinationOffset: number,
    Length: number
)
    local H = 0x80808080
    local L = 0x7F7F7F7F
    local Full = Length - (Length % 4)
    local At = 0
    while At < Full do
        local A = buffer.readu32(Source, SourceOffset + At)
        local B = buffer.readu32(Other, OtherOffset + At)
        local D = bit32.band(bit32.bor(A, H) - bit32.band(B, L), 0xFFFFFFFF)
        D = bit32.bxor(D, bit32.band(bit32.bxor(A, bit32.bnot(B)), H))
        buffer.writeu32(Destination, DestinationOffset + At, D)
        At += 4
    end
    while At < Length do
        local A = buffer.readu8(Source, SourceOffset + At)
        local B = buffer.readu8(Other, OtherOffset + At)
        buffer.writeu8(Destination, DestinationOffset + At, (A - B) % 256)
        At += 1
    end
end

local function ReliableDeltaAdd(
    Source: buffer,
    SourceOffset: number,
    Other: buffer,
    OtherOffset: number,
    Destination: buffer,
    DestinationOffset: number,
    Length: number
)
    local H = 0x80808080
    local L = 0x7F7F7F7F
    local Full = Length - (Length % 4)
    local At = 0
    while At < Full do
        local A = buffer.readu32(Source, SourceOffset + At)
        local B = buffer.readu32(Other, OtherOffset + At)
        local S = bit32.band(bit32.band(A, L) + bit32.band(B, L), 0xFFFFFFFF)
        S = bit32.bxor(S, bit32.band(bit32.bxor(A, B), H))
        buffer.writeu32(Destination, DestinationOffset + At, S)
        At += 4
    end
    while At < Length do
        local A = buffer.readu8(Source, SourceOffset + At)
        local B = buffer.readu8(Other, OtherOffset + At)
        buffer.writeu8(Destination, DestinationOffset + At, (A + B) % 256)
        At += 1
    end
end

local function ReliableDeltaTranspose(
    Source: buffer,
    SourceOffset: number,
    Rows: number,
    Cols: number,
    Destination: buffer,
    DestinationOffset: number
)
    local FullRows = Rows - (Rows % 4)
    local FullCols = Cols - (Cols % 4)
    local Stride1 = Cols
    local Stride2 = Cols * 2
    local Stride3 = Cols * 3
    local Stride4 = Cols * 4
    local DestStride1 = Rows
    local DestStride2 = Rows * 2
    local DestStride3 = Rows * 3
    for Column = 0, FullCols - 1, 4 do
        local DestBase = DestinationOffset + Column * Rows
        local SourcePos = SourceOffset + Column
        for Row = 0, FullRows - 1, 4 do
            local W0 = buffer.readu32(Source, SourcePos)
            local W1 = buffer.readu32(Source, SourcePos + Stride1)
            local W2 = buffer.readu32(Source, SourcePos + Stride2)
            local W3 = buffer.readu32(Source, SourcePos + Stride3)
            SourcePos += Stride4
            local T0 = bit32.bor(bit32.band(W0, 0x00FF00FF), bit32.lshift(bit32.band(W1, 0x00FF00FF), 8))
            local T1 = bit32.bor(bit32.band(bit32.rshift(W0, 8), 0x00FF00FF), bit32.band(W1, 0xFF00FF00))
            local T2 = bit32.bor(bit32.band(W2, 0x00FF00FF), bit32.lshift(bit32.band(W3, 0x00FF00FF), 8))
            local T3 = bit32.bor(bit32.band(bit32.rshift(W2, 8), 0x00FF00FF), bit32.band(W3, 0xFF00FF00))
            local Dest = DestBase + Row
            buffer.writeu32(Destination, Dest, bit32.bor(bit32.band(T0, 0xFFFF), bit32.lshift(T2, 16)))
            buffer.writeu32(Destination, Dest + DestStride1, bit32.bor(bit32.band(T1, 0xFFFF), bit32.lshift(T3, 16)))
            buffer.writeu32(
                Destination,
                Dest + DestStride2,
                bit32.bor(bit32.rshift(T0, 16), bit32.band(T2, 0xFFFF0000))
            )
            buffer.writeu32(
                Destination,
                Dest + DestStride3,
                bit32.bor(bit32.rshift(T1, 16), bit32.band(T3, 0xFFFF0000))
            )
        end
    end
    for Column = FullCols, Cols - 1 do
        local DestBase = DestinationOffset + Column * Rows
        local SourcePos = SourceOffset + Column
        for Row = 0, Rows - 1 do
            buffer.writeu8(Destination, DestBase + Row, buffer.readu8(Source, SourcePos))
            SourcePos += Cols
        end
    end
    for Row = FullRows, Rows - 1 do
        local SourceBase = SourceOffset + Row * Cols
        local DestBase = DestinationOffset + Row
        for Column = 0, FullCols - 1 do
            buffer.writeu8(Destination, DestBase + Column * Rows, buffer.readu8(Source, SourceBase + Column))
        end
    end
end
]]
