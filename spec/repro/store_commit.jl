# Bug 3: record and object out of step (StoreCommit.tla, store_before).
#
# Run 2 is forced: it writes U's new object, then is interrupted before U's
# record is written. Writing the object by hand leaves the store in exactly that
# state. Run 3 then accepts U's old record, so U and its consumer D are both
# "up to date" although D was built from a different U than the one stored.

include("common.jl")

dir, script = project(
    """
# A different value on every build, like a threaded floating-point reduction.
noisy() = Int(time_ns() % 1_000_003)
tar_pipeline(
    target(:U, () -> noisy()),
    target(:D, U -> U + 1),
)
""",
)
store = store_of(dir)
build(dir, script)
Targets.write_object(Targets.open_store(store), :U, 999)
s = build(dir, script)
u = tar_read(:U; store, on_outdated = :ignore)
d = tar_read(:D; store, on_outdated = :ignore)

verdict(
    "bug 3, an interrupted commit leaves a record its object disagrees with",
    isempty(s.built) && d != u + 1,
    ["run 3 built: $(s.built)", "tar_read(:U) = $u, tar_read(:D) = $d (expected U + 1)"],
)
