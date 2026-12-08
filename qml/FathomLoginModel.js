// SPDX-License-Identifier: MPL-2.0
// Adapted from Mozilla Fathom, docs/zoo/login.rst, commit
// 2b2c84eace185b4cc6fa4f75d00d028728a30f8a (coefficients and feature definitions).
// https://github.com/mozilla/fathom/blob/2b2c84eace185b4cc6fa4f75d00d028728a30f8a/docs/zoo/login.rst
// License: ../legal/MPL-2.0.txt. Modified feature scope, metadata whitelist,
// bounded DOM work and inference only. Not the original validated classifier.

// Local inference adapted from Mozilla Fathom's published Login Forms ruleset.
const fathomLogin = (() => {
    const login = /login|log-in|log_in|signon|sign-on|sign_on|signin|sign-in|sign_in|username/gi;
    const sign = /login|log-in|log_in|signon|sign-on|sign_on|signin|sign-in|sign_in/gi;
    const register = /create|register|reg|sign up|signup|join|new/gi;
    const logWords = /sign in|signin|log in|login/gi;
    const exactLogin = /^(?:log in|login|sign in)$/i;
    const count = (text, regex) => (String(text || '').match(regex) || []).length;
    // Explicit metadata whitelist: do not read credential-field values.
    const metadata = (e) =>
        [
            'id',
            'name',
            'type',
            'class',
            'autocomplete',
            'placeholder',
            'aria-label',
            'role',
            'title'
        ]
            .map((k) => String(e.getAttribute(k) || '').slice(0, 128))
            .join(' ');
    const controlText = (e) =>
        String(e.tagName === 'INPUT' ? e.getAttribute('value') || '' : e.textContent || '')
            .trim()
            .slice(0, 300);
    const controls = 'button,input[type=submit],input[type=button],[role=button]';
    const bounded = (root, selector, limit) =>
        root ? Array.from(root.querySelectorAll(selector)).slice(0, limit) : [];
    function distance(a, b) {
        const x = a.getBoundingClientRect(),
            y = b.getBoundingClientRect();
        return Math.hypot(
            (x.left + x.right - y.left - y.right) / 2,
            (x.top + x.bottom - y.top - y.bottom) / 2
        );
    }
    function nearestHeading(e) {
        const r = e.getBoundingClientRect();
        let best = null,
            bestDistance = Infinity;
        for (const h of bounded(e.getRootNode(), 'h1,h2,h3,h4,h5,h6', 128)) {
            if (h.getBoundingClientRect().bottom > r.top) continue;
            const d = distance(h, e);
            if (d < bestDistance) {
                best = h;
                bestDistance = d;
            }
        }
        return best ? String(best.textContent || '').slice(0, 300) : '';
    }
    // Published coefficients and bias; outputs are logits, NOT calibrated
    // probabilities. The whitelist and bounded scope adapt the feature extraction.
    function username(e, scope) {
        const meta = metadata(e),
            form = e.form || scope;
        const buttons = bounded(form, controls, 64);
        return (
            -2.7013704776763916 +
            0.3606211543083191 * count(meta, /email/gi) +
            5.311713218688965 * count(meta, login) -
            1.6875461339950562 * count(nearestHeading(e), register) -
            2.22440767288208 *
                Number(
                    buttons.some((b) => count(metadata(b) + ' ' + controlText(b), register) > 0)
                ) -
            6.207341194152832 * Number(bounded(form, 'input[type=password]', 2).length >= 2) -
            1.3702701330184937 * bounded(form, 'input[type=text]', 32).length
        );
    }
    function next(e, user) {
        if (!user || user.getRootNode() !== e.getRootNode()) return -Infinity;
        const tag = e.tagName,
            type = e.getAttribute('type') || '',
            content = controlText(e),
            meta = metadata(e);
        const inputSubmit = tag === 'INPUT' && type === 'submit';
        const button = tag === 'BUTTON';
        const inner = tag === 'INPUT' ? '' : content;
        const proximity = 1 - 1 / (1 + Math.exp(-(distance(e, user) - 300) / 100));
        return (
            -8.660104751586914 +
            1.170885443687439 *
                Number(tag === 'A' && /^javascript:/i.test(e.getAttribute('href') || '')) +
            4.6349921226501465 * Number(button && type === 'submit') +
            4.399911403656006 * Number(inputSubmit) +
            6.886825084686279 * Number(tag === 'INPUT' && type === 'image') +
            0.07831855118274689 * count(meta, sign) -
            0.6583542227745056 * count(inner, logWords) +
            4.931175708770752 * Number(exactLogin.test(inner)) +
            3.9439573287963867 * Number(inputSubmit && count(content, logWords) > 0) +
            4.154344081878662 * Number(inputSubmit && exactLogin.test(content)) +
            0.0434117317199707 * Number(/^next$/i.test(inner)) +
            4.551006317138672 * proximity -
            3.426626443862915 * count(meta + ' ' + content, register)
        );
    }
    return Object.freeze({ username, next });
})();
