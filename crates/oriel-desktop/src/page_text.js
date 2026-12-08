// Installed only into Qt WebEngine's isolated ApplicationWorld.
(() => {
    if (window.__orielPageTranslation) return;
    let generation = 0;
    let nodes = [];
    const originals = new Map();
    const ignored =
        'script,style,noscript,textarea,input,select,code,pre,[contenteditable],[translate="no"],[aria-hidden="true"]';
    function restore() {
        generation++;
        for (const [node, value] of originals) {
            if (node.isConnected && node.textContent === value.translated)
                node.textContent = value.original;
        }
        originals.clear();
        nodes = [];
    }
    window.__orielPageTranslation = {
        capture() {
            restore();
            let total = 0;
            let truncated = false;
            const encoder = new TextEncoder();
            if (document.body) {
                const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
                while (walker.nextNode()) {
                    const node = walker.currentNode;
                    const parent = node.parentElement;
                    const value = node.textContent;
                    if (!parent || !value.trim() || value.length > 6000 || parent.closest(ignored))
                        continue;
                    const style = getComputedStyle(parent);
                    if (
                        style.display === 'none' ||
                        style.visibility === 'hidden' ||
                        !parent.getClientRects().length
                    )
                        continue;
                    const bytes = encoder.encode(value).byteLength;
                    if (nodes.length >= 1000 || total + bytes > 256 * 1024) {
                        truncated = true;
                        break;
                    }
                    nodes.push({ node, original: value });
                    total += bytes;
                }
            }
            return {
                generation,
                texts: nodes.map((entry) => entry.original),
                truncated,
                language: document.documentElement.lang.slice(0, 2).toLowerCase(),
                url: location.href
            };
        },
        apply(token, texts) {
            if (token !== generation || !Array.isArray(texts) || texts.length !== nodes.length)
                return { ok: false };
            let changed = 0;
            for (let i = 0; i < nodes.length; i++) {
                const { node, original } = nodes[i];
                const translated = texts[i];
                if (
                    !node.isConnected ||
                    node.textContent !== original ||
                    typeof translated !== 'string' ||
                    translated.length > 24000
                )
                    continue;
                originals.set(node, { original, translated });
                node.textContent = translated;
                changed++;
            }
            return { ok: true, changed };
        },
        restore() {
            restore();
            return true;
        }
    };
})();
