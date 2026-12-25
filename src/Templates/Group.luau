--!strict
--- Runtime for player groups, spliced into server modules. A group is a plain array of players with
--- Add, Remove, Has and Clear stored on it as string keys, so no metatable is involved.
return [[
--> GROUPS. A mutable list of players with Add, Remove, Has and Clear on string keys.
local function CreateGroup(): any
    local Group = {}
    function Group.Add(Self: {Player}, Player: Player)
        for _, Other in Self do
            if Other == Player then
                return
            end
        end
        for Index = 1, #Self do
            if type(Self[Index]) == "function" then
                break
            end
        end
        table.insert(Self, Player)
    end
    function Group.Remove(Self: {Player}, Player: Player)
        for Index = 1, #Self do
            if Self[Index] == Player then
                table.remove(Self, Index)
                return
            end
        end
    end
    function Group.Has(Self: {Player}, Player: Player): boolean
        for Index = 1, #Self do
            if Self[Index] == Player then
                return true
            end
        end
        return false
    end
    function Group.Clear(Self: {Player})
        for Index = #Self, 1, -1 do
            Self[Index] = nil
        end
    end
    return Group
end
]]
