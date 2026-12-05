module ArcherDataFramesExt

# Loaded once DataFrames is: a pattern target may return a GroupedDataFrame, and
# a branching target then runs once per group.

using DataFrames: DataFrame, GroupedDataFrame
using Archer: Archer

# Each branch receives a copy of its group, so stored branch values do not alias
# (or drag along) the whole parent table.
Archer.branch_elements(g::GroupedDataFrame) = [DataFrame(sub) for sub in g]

# A group is identified by its key and its contents, so editing one group
# rebuilds one branch, and adding a group builds one new branch.
function Archer.element_hashes(g::GroupedDataFrame)
    hashes = map(collect(pairs(g))) do (key, sub)
        content = Tuple(names(sub) .=> (collect(c) for c in eachcol(sub)))
        Archer.canonical_hash((NamedTuple(key), content))
    end
    return Archer.disambiguate(String[hashes...])
end

end
