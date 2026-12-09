.pragma library

// Session-only browser messages. Credential offers are deliberately not part
// of this model: the popup reads them from their live, validating controller.
function append(entries, text, kind, id, now) {
    if (typeof text !== "string")
        return entries
    const message = text.trim().slice(0, 1200)
    if (!message)
        return entries
    const severity = kind === "error" ? "error" : "info"
    const first = entries.length ? entries[0] : null
    if (first && first.text === message && first.kind === severity && now - first.created < 3000)
        return entries
    return [{
        id: id,
        text: message,
        kind: severity,
        created: now,
        read: false
    }].concat(entries).slice(0, 30)
}

function unread(entries) {
    return entries.reduce(function (count, entry) {
        return count + (entry.read ? 0 : 1)
    }, 0)
}

function readAll(entries) {
    if (!unread(entries))
        return entries
    return entries.map(function (entry) {
        return {
            id: entry.id,
            text: entry.text,
            kind: entry.kind,
            created: entry.created,
            read: true
        }
    })
}

function dismiss(entries, id) {
    return entries.filter(function (entry) {
        return entry.id !== id
    })
}

function contextForState(state) {
    const tab = (state.tabs || []).find(function (entry) {
        return entry.id === state.active_id && entry.profile_id === state.active_profile
    })
    return {
        profile: state.active_profile || "",
        tab: tab ? tab.id : "",
        container: tab ? tab.container_id || "" : "",
        privateMode: tab ? !!tab.private : false
    }
}

function historyContext(context) {
    return JSON.stringify([context.profile, context.privateMode, context.privateMode ? context.tab : ""])
}

function validContext(context) {
    return !!context && typeof context.profile === "string" && !!context.profile && typeof context.tab === "string" && !!context.tab && typeof context.container === "string" && typeof context.privateMode === "boolean"
}

function sameContext(current, source) {
    // Omitted context is reserved for ordinary browser-owned status messages.
    // A tagged operation with an unknown source explicitly passes null.
    if (source === undefined)
        return true
    return validContext(current) && validContext(source) && current.profile === source.profile && current.privateMode === source.privateMode && current.tab === source.tab && current.container === source.container
}

function mayShowToast(current, source) {
    if (source === undefined)
        return true
    if (!validContext(current) || !validContext(source) || current.profile !== source.profile || current.privateMode !== source.privateMode)
        return false
    // Ordinary same-profile background downloads retain their transient toast.
    // Private names are shown only inside the exact originating context.
    return !source.privateMode || sameContext(current, source)
}
