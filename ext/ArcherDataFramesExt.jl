module ArcherDataFramesExt

# Loaded once DataFrames is: a pattern target may return a GroupedDataFrame, and
# a branching target then runs once per group.

using DataFrames: DataFrame, GroupedDataFrame
using Archer: Archer

# Each branch receives a copy of its group, so stored branch values do not alias
# (or drag along) the whole parent table.
Archer.branch_elements(g::GroupedDataFrame) = [DataFrame(sub) for sub in g]

# Canonical representation for DataFrames so they hash deterministically without
# hitting Serialization or creating wide Tuple specializations.
Archer.canonical_key(df::DataFrame) = (names(df), Any[collect(c) for c in eachcol(df)])

# A group is identified by its key and its contents, so editing one group
# rebuilds one branch, and adding a group builds one new branch.
function Archer.element_hashes(g::GroupedDataFrame)
    hashes = String[
        Archer.canonical_hash((
            NamedTuple(key),
            names(sub),
            Any[collect(c) for c in eachcol(sub)],
        ))
        for (key, sub) in pairs(g)
    ]
    return Archer.disambiguate(hashes)
end

end
