if (location.pathname === "/bound") {
    chrome.runtime.sendMessage({kind: "probe", targetUrl: new URL("/changed", location.href).href}).then(result => {
        document.documentElement.dataset.result = JSON.stringify(result);
    }, error => {
        document.documentElement.dataset.result = JSON.stringify({ok: false, error: String(error)});
    });
}
