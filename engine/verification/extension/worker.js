const events = [], clicks = [], syncChanges = [];
chrome.tabs.onActivated.addListener(info => events.push({type: "active", ...info}));
chrome.tabs.onUpdated.addListener((tabId, info, tab) => events.push({type: "updated", tabId, info, tab}));
chrome.tabs.onCreated.addListener(tab => events.push({type: "created", tabId: tab.id, tab}));
chrome.tabs.onRemoved.addListener((tabId, info) => events.push({type: "removed", tabId, info}));
chrome.windows.onFocusChanged.addListener(windowId => events.push({type: "focus", windowId}));
chrome.action.onClicked.addListener(tab => clicks.push(tab));
chrome.storage?.sync?.onChanged.addListener(changes => syncChanges.push(changes));

function check(value, message) {
    if (!value) throw new Error(message);
}
async function mustReject(operation) {
    try { await operation(); } catch (_) { return; }
    throw new Error("An invalid operation was accepted");
}
async function until(predicate) {
    const deadline = Date.now() + 5000;
    while (!predicate()) {
        if (Date.now() >= deadline) throw new Error("Native event was not delivered");
        await new Promise(resolve => setTimeout(resolve, 10));
    }
}
async function browserProbe(message, sender) {
    const tabs = await chrome.tabs.query({});
    check(tabs.length === 2 && tabs[0].id === 11 && tabs[1].id === 12, "Scoped and lazy tabs");
    check(await chrome.tabs.getCurrent() === undefined, "A worker is not a browser tab");
    if (message.kind === "scrub") {
        check(tabs.every(tab => !("url" in tab) && !("title" in tab)), "Unpermitted metadata exposed");
        const filtered = await chrome.tabs.query({url: "https://unrelated.example/*", title: "secret"});
        check(filtered.length === tabs.length, "Sensitive filters disclosed scrubbed data");
        await mustReject(() => chrome.tabs.get(900));
        return {ok: true};
    }
    check(sender.tab?.id === 11 && sender.tab.url === sender.url, "Native content-script sender.tab");
    check((await chrome.tabs.get(11)).title === "Bound tab", "tabs.get");
    check((await chrome.tabs.query({active: true, currentWindow: true}))[0].id === 11, "active query");
    check((await chrome.tabs.query({url: "http://127.0.0.1/*", title: "Bound*"})).length === 1,
          "URL/title query");
    const windows = await chrome.windows.getAll({populate: true});
    check(windows.length === 1 && windows[0].tabs.length === 2 && windows[0].focused, "Scoped windows");
    check((await chrome.windows.getAll({windowTypes: ["popup"]})).length === 0, "Window type filter");
    await mustReject(() => chrome.tabs.get(900));
    await mustReject(() => chrome.tabs.update(900, {url: message.targetUrl}));
    await mustReject(() => chrome.tabs.remove(900));
    await mustReject(() => chrome.tabs.create({windowId: 900}));
    await mustReject(() => chrome.tabs.update(11, {url: "javascript:alert(1)"}));
    const created = await chrome.tabs.create({url: chrome.runtime.getURL("created.html"), active: false});
    check(!created.active, "Background create");
    const updated = await chrome.tabs.update(created.id, {url: message.targetUrl, pinned: true});
    check(updated.id === created.id && updated.pinned, "Update did not target the requested tab");
    // Navigation completion is asynchronous. Observe the actual host's events,
    // then read the committed tab rather than trusting the create/update reply.
    await until(() => events.some(event => event.type === "updated" && event.tabId === created.id
                                           && event.info.status === "complete" && event.tab.url === message.targetUrl));
    check((await chrome.tabs.get(created.id)).url === message.targetUrl, "Navigation did not commit");
    check((await chrome.tabs.get(11)).url === sender.url, "Update navigated the source tab");
    await chrome.tabs.remove(created.id);
    await mustReject(() => chrome.tabs.get(created.id));
    await until(() => events.some(event => event.type === "removed" && event.tabId === created.id));
    check(events.some(event => event.type === "created" && event.tabId === created.id), "Missing onCreated");
    return {ok: true, senderId: sender.tab.id};
}
async function actionProbe() {
    await chrome.action.setTitle({title: "global"});
    await chrome.action.setTitle({tabId: 11, title: "tab"});
    check(await chrome.action.getTitle({}) === "global", "Global action title");
    check(await chrome.action.getTitle({tabId: 11}) === "tab", "Per-tab action title");
    await mustReject(() => chrome.action.setTitle({tabId: 900, title: "foreign"}));
    await chrome.action.setBadgeText({text: "7"});
    await chrome.action.setBadgeBackgroundColor({color: [1, 2, 3, 200]});
    await chrome.action.setBadgeTextColor({color: [255, 255, 255, 255]});
    check(await chrome.action.getBadgeText({}) === "7", "Badge text");
    check(JSON.stringify(await chrome.action.getBadgeBackgroundColor({})) === "[1,2,3,200]", "Badge background");
    check(JSON.stringify(await chrome.action.getBadgeTextColor({})) === "[255,255,255,255]", "Badge foreground");
    await mustReject(() => chrome.action.setBadgeTextColor({color: [255, 255, 255, 0]}));
    // This exercises Chromium's renderer custom binding, not a native-only icon path.
    await chrome.action.setIcon({path: "icon.png"});
    check((await chrome.action.getUserSettings()).isOnToolbar === false, "Host toolbar setting");
    return {ok: true};
}
async function storageProbe() {
    await chrome.storage.sync.clear();
    syncChanges.length = 0;
    await chrome.storage.sync.set({probe: "one"});
    await chrome.storage.sync.set({probe: "one"}); // Must not dispatch a second change.
    await chrome.storage.sync.remove("probe");
    await chrome.storage.sync.set({discard: "two"});
    await chrome.storage.sync.clear();
    await until(() => syncChanges.length >= 4);
    check(JSON.stringify(syncChanges) === JSON.stringify([
        {probe: {newValue: "one"}}, {probe: {oldValue: "one"}},
        {discard: {newValue: "two"}}, {discard: {oldValue: "two"}}
    ]), "sync.onChanged set/remove/clear or identical-write behavior");
    await mustReject(() => chrome.storage.sync.set({large: "x".repeat(8193)}));
    const tooMany = Object.fromEntries(Array.from({length: 513}, (_, i) => ["k" + i, i]));
    await mustReject(() => chrome.storage.sync.set(tooMany));
    check(Object.keys(await chrome.storage.sync.get(null)).length === 0, "Rejected quota write mutated sync");
    await chrome.storage.local.set({same: "local"});
    await chrome.storage.sync.set({same: "sync"});
    check((await chrome.storage.local.get("same")).same === "local", "local namespace");
    check((await chrome.storage.sync.get("same")).same === "sync", "sync namespace");
    return {ok: true};
}
async function probe(message, sender) {
    switch (message.kind) {
    case "events": return {events};
    case "actionEvents": return {clicks};
    case "metadata": return {ok: true, tab: await chrome.tabs.get(11)};
    case "action": return actionProbe();
    case "storage": return storageProbe();
    case "storageRead": return {ok: true, sync: await chrome.storage.sync.get(null), local: await chrome.storage.local.get(null)};
    case "disable":
        await chrome.action.disable(11);
        return {ok: !(await chrome.action.isEnabled(11))};
    case "enable":
        await chrome.action.enable(11);
        return {ok: await chrome.action.isEnabled(11)};
    case "programmaticPopup": {
        await chrome.action.setPopup({popup: "control.html"});
        check((await chrome.action.getPopup({})).endsWith("/control.html"), "Popup resource");
        await mustReject(() => chrome.action.openPopup({windowId: 900}));
        await chrome.action.openPopup();
        await chrome.action.setPopup({popup: ""});
        return {ok: true, tab: await chrome.tabs.get(11)};
    }
    default: return browserProbe(message, sender);
    }
}
chrome.runtime.onMessage.addListener((message, sender, respond) => {
    probe(message, sender).then(respond, error => respond({ok: false, error: String(error)}));
    return true;
});
