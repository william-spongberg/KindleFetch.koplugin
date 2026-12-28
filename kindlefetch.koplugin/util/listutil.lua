-- helpers for lists
local ListUtil = {}

-- where value is in list, or nil
function ListUtil.indexOf(list, value)
    for i, item in ipairs(list) do
        if item == value then
            return i
        end
    end
end

return ListUtil
