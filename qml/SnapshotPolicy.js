.pragma library
// The tab/profile/space records emitted by Core::snapshot are flat scalars.
function sameFlatRecord(a, b) {
    if (a === b) return true;
    if (!a || !b) return false;
    const keys = Object.keys(b);
    if (Object.keys(a).length !== keys.length) return false;
    for (const key of keys) {
        if (a[key] !== b[key]) return false;
    }
    return true;
}
function sameFlatList(a, b) {
    if (a === b) return true;
    if (!a || !b || a.length !== b.length) return false;
    for (let i = 0; i < a.length; ++i) {
        if (!sameFlatRecord(a[i], b[i])) return false;
    }
    return true;
}
function paneLayoutChanged(previous, next) {
    if (!previous || !next) return true;
    if (
        previous.active_id !== next.active_id ||
        previous.active_profile !== next.active_profile ||
        previous.active_space !== next.active_space ||
        previous.route !== next.route ||
        previous.mode !== next.mode ||
        previous.split_ratio !== next.split_ratio
    )
        return true;
    const before = previous.panes || [];
    const after = next.panes || [];
    return (
        before.length !== after.length ||
        before.some((id, i) => id !== after[i])
    );
}
function tabStripPresentationChanged(previous, next) {
    if (!previous || !next || !previous.settings || !next.settings) return true;
    if (
        previous.active_profile !== next.active_profile ||
        previous.active_space !== next.active_space ||
        previous.active_id !== next.active_id ||
        previous.settings.reduce_motion !== next.settings.reduce_motion
    )
        return true;
    const before = previous.tabs || [];
    const after = next.tabs || [];
    if (before.length !== after.length) return true;
    for (let i = 0; i < after.length; ++i) {
        const previousTab = before[i];
        const nextTab = after[i];
        if (
            previousTab.id !== nextTab.id ||
            previousTab.profile_id !== nextTab.profile_id ||
            previousTab.space_id !== nextTab.space_id ||
            previousTab.title !== nextTab.title ||
            previousTab.url !== nextTab.url ||
            !!previousTab.pinned !== !!nextTab.pinned ||
            !!previousTab.private !== !!nextTab.private ||
            !!previousTab.loading !== !!nextTab.loading
        )
            return true;
    }
    return false;
}
