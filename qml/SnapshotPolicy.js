.pragma library
// The tab/profile/space records emitted by Core::snapshot are flat scalars.
function sameFlatRecord(a, b) {
    if (a === b) return true;
    if (!a || !b) return false;
    var keys = Object.keys(b);
    if (Object.keys(a).length !== keys.length) return false;
    for (var i = 0; i < keys.length; ++i) {
        if (a[keys[i]] !== b[keys[i]]) return false;
    }
    return true;
}
function sameFlatList(a, b) {
    if (a === b) return true;
    if (!a || !b || a.length !== b.length) return false;
    for (var i = 0; i < a.length; ++i) if (!sameFlatRecord(a[i], b[i])) return false;
    return true;
}
function paneLayoutChanged(previous, next) {
    if (
        !previous ||
        !next ||
        previous.active_id !== next.active_id ||
        previous.active_profile !== next.active_profile ||
        previous.active_space !== next.active_space ||
        previous.route !== next.route ||
        previous.mode !== next.mode ||
        previous.split_ratio !== next.split_ratio
    )
        return true;
    const before = previous.panes || [],
        after = next.panes || [];
    return (
        before.length !== after.length ||
        before.some(function (id, i) {
            return id !== after[i];
        })
    );
}
function tabStripPresentationChanged(previous, next) {
    if (
        !previous ||
        !next ||
        !previous.settings ||
        !next.settings ||
        previous.active_profile !== next.active_profile ||
        previous.active_space !== next.active_space ||
        previous.active_id !== next.active_id ||
        previous.settings.reduce_motion !== next.settings.reduce_motion
    )
        return true;
    const before = previous.tabs || [],
        after = next.tabs || [];
    if (before.length !== after.length) return true;
    for (let i = 0; i < after.length; ++i) {
        const a = before[i],
            b = after[i];
        if (
            a.id !== b.id ||
            a.profile_id !== b.profile_id ||
            a.space_id !== b.space_id ||
            a.title !== b.title ||
            a.url !== b.url ||
            !!a.pinned !== !!b.pinned ||
            !!a.private !== !!b.private ||
            !!a.loading !== !!b.loading
        )
            return true;
    }
    return false;
}
