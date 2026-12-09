// Isolated-world program; not evaluated in the QML JavaScript context.

(() => {
    'use strict';
    // Executed exclusively in Qt WebEngine's isolated UserWorld. The page
    // receives no native objects or stored credentials through this agent.
    if (location.protocol !== 'https:' || globalThis.__orielPasswordAgent) return;
    /* ORIEL_LOGIN_MODEL */
    const documentId = crypto.randomUUID();
    let lease = 0,
        leaseTimer = 0,
        token = '',
        capture = false,
        fillEnabled = false,
        manualEnabled = false;
    let trace = 'ready';
    let endpoint = null,
        bridgeStarted = false,
        pending = null,
        step = null;
    let pendingUsername = null,
        importedUsername = null,
        relayedCandidate = null,
        navigationIntent = null;
    let edited = new WeakSet(),
        trustedFields = new WeakSet(),
        interacted = new WeakMap();
    let fieldIds = new WeakMap(),
        fieldSeq = 0,
        interactionSeq = 0;
    let lastTarget = null,
        lastSubmission = 0,
        intent = null,
        recentInput = null,
        deferred = null,
        monitorScope = null,
        monitorRoot = null;
    const active = () => token && Date.now() <= lease && document.visibilityState === 'visible';
    const input = (e) => e instanceof HTMLInputElement;
    const attrs = (e) =>
        String(e.autocomplete || '')
            .toLowerCase()
            .split(/\s+/);
    const rendered = (e) => {
        if (
            !input(e) ||
            !e.isConnected ||
            e.disabled ||
            e.type === 'hidden' ||
            !e.getClientRects().length ||
            e.closest('[inert],[hidden],[aria-hidden="true"]')
        )
            return false;
        const style = getComputedStyle(e),
            r = e.getBoundingClientRect();
        return (
            style.visibility === 'visible' &&
            style.display !== 'none' &&
            style.opacity !== '0' &&
            r.width > 0 &&
            r.height > 0
        );
    };
    const visible = (e) => {
        if (!rendered(e) || e.readOnly) return false;
        const r = e.getBoundingClientRect();
        return r.right > 0 && r.bottom > 0 && r.left < innerWidth && r.top < innerHeight;
    };
    const label = (e) =>
        [
            e.name,
            e.id,
            e.getAttribute('aria-label'),
            e.getAttribute('placeholder'),
            ...Array.from(e.labels || [])
                .slice(0, 4)
                .map((l) => String(l.textContent || '').slice(0, 128))
        ]
            .filter(Boolean)
            .join(' ')
            .slice(0, 768);
    const otpLabelPattern =
        /(?:^|[^a-z])(?:otp|totp|2fa|mfa)(?:[^a-z]|$)|two.?factor|one.?time.?(?:code|password|passcode)|(?:verification|authentication|security|recovery|backup).?code|kod.?weryfik|kod.?uwierzyteln/i;
    const passwordLabelPattern =
        /password|passwd|passphrase|passwort|hasł|contrase|mot de passe|senha/i;
    function isOtpMetadata(e, tokens = attrs(e)) {
        if (tokens.includes('one-time-code')) return true;
        // Explicit password semantics outweigh incidental challenge words in
        // a label. Without them, masked codes must not become stored passwords.
        if (tokens.includes('current-password') || tokens.includes('new-password')) return false;
        return (
            ['text', 'tel', 'number', 'password'].includes(e.type) && otpLabelPattern.test(label(e))
        );
    }
    const excluded = (e) => {
        const tokens = attrs(e);
        return tokens.includes('new-password') || isOtpMetadata(e, tokens);
    };
    // Metadata may veto an account identity or keep a login pending. It never
    // authorizes filling an arbitrary text input with a stored password.
    const passwordMetadata = (e) =>
        e.type === 'password' ||
        attrs(e).some((v) => v === 'current-password' || v === 'new-password') ||
        (e.type === 'text' && passwordLabelPattern.test(label(e)));
    const userScore = (e) =>
        attrs(e).includes('username')
            ? 4
            : /(?:user.?name|user.?id|login|account|apple.?id|e.?mail|identyfikator)/i.test(
                    label(e)
                )
              ? 3
              : e.type === 'email'
                ? 2
                : 1;
    const userMetadata = (e) =>
        !excluded(e) &&
        !passwordMetadata(e) &&
        ['text', 'email', 'tel'].includes(e.type) &&
        !/(?:search|query|captcha|verification|otp|one.?time|kod weryfik)/i.test(label(e));
    const userLike = (e) => visible(e) && userMetadata(e);
    const captureUserLike = (e) => rendered(e) && userMetadata(e);
    const passwordLike = (e) =>
        visible(e) &&
        (e.type === 'password' || (e.type === 'text' && attrs(e).includes('current-password'))) &&
        !excluded(e);
    // Show password may reveal an explicitly authored new password as text.
    const newPasswordLike = (e) => {
        if (e.type !== 'password' && e.type !== 'text') return false;
        const tokens = attrs(e);
        return (
            tokens.includes('new-password') &&
            !tokens.includes('current-password') &&
            !isOtpMetadata(e, tokens) &&
            !e.readOnly &&
            rendered(e)
        );
    };
    const capturePasswordLike = (e) => passwordLike(e) || newPasswordLike(e);
    const id = (e) => {
        if (!e) return 0;
        if (!fieldIds.has(e)) fieldIds.set(e, ++fieldSeq);
        return fieldIds.get(e);
    };
    const fieldFrom = (event) => (event.composedPath?.() || [event.target]).find(input) || null;
    function activeInput() {
        let e = document.activeElement;
        for (let i = 0; i < 8 && e?.shadowRoot?.activeElement; ++i) e = e.shadowRoot.activeElement;
        return input(e) ? e : null;
    }
    function inputs(root) {
        // Bounded queries. Open shadow roots are included only around the
        // current input, not by walking every element in a large document.
        try {
            const fields = Array.from(
                root instanceof HTMLFormElement ? root.elements : root.querySelectorAll('input')
            ).filter(input);
            return fields.length <= 512 ? fields : [];
        } catch (_) {
            return [];
        }
    }
    function safeForm(form, submitter) {
        if (!form) return true; // explicit JS login controls are supported
        try {
            if (!submitter) {
                for (const control of Array.from(form.elements)) {
                    if (
                        loginButton(control) &&
                        (control.hasAttribute('formaction') ||
                            control.hasAttribute('formmethod') ||
                            control.hasAttribute('formtarget')) &&
                        !safeForm(form, control)
                    )
                        return false;
                }
            }
            const dest = new URL(
                submitter?.hasAttribute('formaction')
                    ? submitter.formAction
                    : form.action || location.href,
                location.href
            );
            const method = String(
                submitter?.hasAttribute('formmethod') ? submitter.formMethod : form.method
            ).toLowerCase();
            const target = String(
                submitter?.hasAttribute('formtarget') ? submitter.formTarget : form.target
            ).toLowerCase();
            // No URL-password leakage or cross-origin form posting. Forms
            // without method/action are allowed only with an explicit JS login
            // button and no native submitter (checked below).
            return (
                dest.origin === location.origin &&
                dest.protocol === 'https:' &&
                !dest.username &&
                !dest.password &&
                (method === 'post' ||
                    (!form.hasAttribute('method') &&
                        !form.hasAttribute('action') &&
                        !submitter?.hasAttribute('formmethod') &&
                        !submitter?.hasAttribute('formaction') &&
                        Array.from(form.elements).some(
                            (e) =>
                                e instanceof HTMLButtonElement &&
                                e.type === 'button' &&
                                buttonIntent(e)
                        ) &&
                        !Array.from(form.elements).some(
                            (e) => e.type === 'submit' || e.type === 'image'
                        ))) &&
                (!target || target === '_self' || (target === '_top' && window === window.top))
            );
        } catch (_) {
            return false;
        }
    }
    function chooseUser(fields, password, allowWeak, scope, eligible = userLike) {
        const users = fields.filter((e) => eligible(e) && (!password || e !== password));
        if (!users.length) return null;
        // Explicit author semantics remain authoritative. Otherwise the local
        // Fathom model ranks the whole safe scope, not just heuristic ties.
        const explicit = users.filter((e) => attrs(e).includes('username'));
        if (explicit.length) return explicit.length === 1 ? explicit[0] : null;
        if (users.length <= 12) {
            const ranked = users
                .map((e) => ({ e, score: fathomLogin.username(e, scope) }))
                .sort((a, b) => b.score - a.score);
            if (
                ranked[0].score >= 1.5 &&
                (ranked.length === 1 || ranked[0].score - ranked[1].score >= 2)
            )
                return ranked[0].e;
        }
        const best = Math.max(...users.map(userScore));
        const matches = users.filter((e) => userScore(e) === best);
        if (!allowWeak && best < 2) return null;
        return matches.length === 1 ? matches[0] : null;
    }
    function implicitJsForm(form, submitter) {
        // Capture-only: default GET may be a JS-managed SPA, but never
        // autofill a password into an unsafe native form.
        if (
            !form ||
            form.hasAttribute('method') ||
            form.hasAttribute('action') ||
            form.hasAttribute('target') ||
            submitter?.hasAttribute('formmethod') ||
            submitter?.hasAttribute('formaction') ||
            submitter?.hasAttribute('formtarget')
        )
            return false;
        try {
            const dest = new URL(form.action || location.href, location.href);
            return (
                dest.origin === location.origin &&
                dest.protocol === 'https:' &&
                !dest.username &&
                !dest.password
            );
        } catch (_) {
            return false;
        }
    }
    const semanticScope = (e) => e?.closest('dialog,[role=dialog],[role=form]') || null;
    function target(preferred, explicitForm, submitter, captureOnly = false) {
        const submittedForm = explicitForm || submitter?.form || submitter?.closest('form') || null;
        let focused = preferred || activeInput();
        const compatible = (e) =>
            !submitter ||
            (submittedForm
                ? e.form === submittedForm
                : !e.form &&
                  e.getRootNode() === submitter.getRootNode() &&
                  semanticScope(e) === semanticScope(submitter));
        if (focused && !compatible(focused)) focused = null;
        if (!focused && recentInput?.isConnected && submitter && compatible(recentInput))
            focused = recentInput;
        const anchor = submitter || focused;
        const form = submittedForm || focused?.form || null;
        const group = form || semanticScope(anchor) || null;
        const scope = group || anchor?.getRootNode() || document;
        let all = inputs(scope);
        if (!form && anchor)
            all = all.filter((e) => !e.form && semanticScope(e) === semanticScope(anchor));
        const pw = all.filter(passwordLike);
        if (pw.length > 1) return null;
        const p = pw[0] || null;
        const allowed = (f) =>
            safeForm(f, submitter) || (captureOnly && implicitJsForm(f, submitter));
        if (captureOnly) {
            const fresh = all.filter(newPasswordLike);
            if (fresh.length) {
                const current = all.filter(
                    (e) =>
                        (e.type === 'password' || e.type === 'text') &&
                        attrs(e).includes('current-password') &&
                        !excluded(e) &&
                        rendered(e)
                );
                // Explicit new-password semantics authorize capture only.
                // Never combine fields across forms or infer an account from
                // an earlier login when setting a new password. Include
                // scrolled-offscreen fields in confirmation/ambiguity checks.
                if (
                    !group ||
                    fresh.length > 2 ||
                    !allowed(form) ||
                    current.length > 1 ||
                    all.some(
                        (e) =>
                            rendered(e) &&
                            (isOtpMetadata(e) ||
                                (passwordMetadata(e) && !current.includes(e) && !fresh.includes(e)))
                    )
                )
                    return null;
                const identity = chooseUser(all, fresh[0], false, scope, captureUserLike);
                return {
                    p: fresh[0],
                    confirmation: fresh[1] || null,
                    u: identity && userLike(identity) ? identity : null,
                    identity,
                    form,
                    scope,
                    kind: 'new-password'
                };
            }
        }
        if (p) {
            const owner = p.form || form || null;
            if (!allowed(owner)) return null;
            const fields = owner ? inputs(owner) : all.filter((e) => !e.form);
            if (
                fields.filter(passwordLike).length !== 1 ||
                fields.some((e) => visible(e) && excluded(e))
            )
                return null;
            // One detector supplies capture, automatic fill and explicit fill.
            // A readonly/offscreen identity is readable within this form, but
            // only an editable in-viewport username may receive stored data.
            const eligibleIdentity = owner || group ? captureUserLike : userLike;
            const identity = chooseUser(
                fields,
                p,
                !!owner || !!group,
                owner || scope,
                eligibleIdentity
            );
            const identityAmbiguous = !identity && fields.some(eligibleIdentity);
            // Ambiguity still forbids filling. A submitted password can be
            // captured from a bounded form; native UI will ask for its account.
            if (identityAmbiguous && (!captureOnly || !(owner || group))) return null;
            const u = identity && userLike(identity) ? identity : null;
            return {
                p,
                u,
                identity,
                identityAmbiguous,
                form: owner,
                scope: owner || scope,
                kind: 'password',
                key: 'p' + id(p) + ':' + id(u) + ':' + id(identity)
            };
        }
        if (all.some((e) => visible(e) && excluded(e))) return null;
        const u = chooseUser(all, null, false, scope);
        if (!u || !allowed(u.form)) return null;
        const strong = userScore(u) >= 3 || fathomLogin.username(u, u.form || scope) >= 1.5;
        if (!strong) return null;
        if (
            !attrs(u).includes('username') &&
            !Array.from(
                (u.form || scope).querySelectorAll(
                    'button,input[type=submit],input[type=image],[role=button]'
                )
            )
                .slice(0, 128)
                .some((e) => loginButton(e) && buttonIntent(e, { u }))
        )
            return null;
        return {
            p: null,
            u,
            identity: u,
            form: u.form,
            scope: u.form || scope,
            kind: 'username',
            key: 'u' + id(u)
        };
    }
    function loginButton(e) {
        if (!e || !(e instanceof Element)) return false;
        return input(e)
            ? ['submit', 'button', 'image'].includes(e.type)
            : e.matches('button,[role=button]');
    }
    function buttonIntent(e, t) {
        const text = [e.getAttribute('aria-label'), e.title, e.value, e.textContent, e.id, e.name]
            .filter(Boolean)
            .join(' ')
            .slice(0, 300);
        if (e.type === 'reset' || /(?:forgot|anuluj|cancel|back|wstecz|guest|go[sś][ćc]|\bgast\b)/i.test(text)) return false;
        const settingPassword = t?.kind === 'new-password';
        if (
            !settingPassword &&
            /(?:sign.?up|register|create.?account|reset|recover|zarejestr|utwórz|odzysk)/i.test(
                text
            )
        )
            return false;
        return (
            (settingPassword &&
                /(?:sign.?up|register|create.?account|reset|recover|change|update|save|zarejestr|utwórz|odzysk|zmie[nń]|zapisz|aktualiz)/i.test(
                    text
                )) ||
            /(?:sign.?in|log.?in|log.?on|continue|next|submit|verify|zaloguj|dalej|kontynuuj|weiter|aanmelden|inloggen|volgende|anmelden|connexion|connecter|continuar|acceder|entrar|accedi|avanti|iniciar sesi[oó]n|下一步|登录|登入|ログイン|次へ|로그인|다음)/i.test(
                text
            ) ||
            (!!e.form && (e.type === 'submit' || e.type === 'image')) ||
            (!!(t?.identity || t?.u) && fathomLogin.next(e, t.identity || t.u) >= 1.5)
        );
    }
    function clearPending() {
        if (pending) {
            pending.username = '';
            pending.password = '';
        }
        pending = null;
    }
    function clearPendingUsername() {
        if (pendingUsername) pendingUsername.username = '';
        pendingUsername = null;
    }
    function clearRelay() {
        if (relayedCandidate) {
            relayedCandidate.username = '';
            relayedCandidate.password = '';
        }
        relayedCandidate = null;
    }
    function clearImportedUsername() {
        if (importedUsername) importedUsername.username = '';
        importedUsername = null;
    }
    function clearDeferred() {
        if (deferred) {
            deferred.username = '';
            deferred.password = '';
            deferred = null;
        }
    }
    function reset() {
        clearPending();
        clearRelay();
        clearDeferred();
        clearPendingUsername();
        clearImportedUsername();
        step = null;
        lastTarget = null;
        lastSubmission = 0;
        intent = null;
        recentInput = null;
        monitorScope = null;
        monitorRoot = null;
        navigationIntent = null;
        edited = new WeakSet();
        trustedFields = new WeakSet();
        interacted = new WeakMap();
        manualEnabled = false;
        trace = 'ready';
    }
    function suspend() {
        // A missed native poll expires permission, not the fact that the user
        // typed in this document. Keep only interaction/monitoring metadata;
        // copied credentials and staged usernames never survive expiry.
        clearPending();
        clearRelay();
        clearDeferred();
        clearPendingUsername();
        clearImportedUsername();
        navigationIntent = null;
        step = null;
        lastTarget = null;
        intent = null;
        lease = 0;
        capture = false;
        fillEnabled = false;
        manualEnabled = false;
        trace = 'lease-expired';
    }
    function sendCandidate(ticket, value) {
        if (!endpoint) return false;
        try {
            endpoint.submitFrameCandidate(
                ticket,
                value.documentId,
                value.origin,
                value.username,
                value.password,
                value.submitted
            );
            return true;
        } catch (_) {
            return false;
        }
    }
    function sendNavigationIntent(value) {
        if (!endpoint || !value) return false;
        try {
            endpoint.cancelFrameCandidate(token, documentId, location.origin, value.submitted);
            return true;
        } catch (_) {
            return false;
        }
    }
    function eventControl(event) {
        for (const element of event.composedPath?.() || [event.target]) {
            if (!(element instanceof Element)) continue;
            const control = element.closest(
                'a[href],area[href],[role=link],button,[role=button],' +
                'input[type=button],input[type=submit],input[type=reset],input[type=image]'
            );
            if (control) return control;
        }
        return null;
    }
    function cancelForNavigation(event, control, loginTarget) {
        if (!active() || !capture || !event.isTrusted || window.top !== window) return false;
        if (control === undefined) control = eventControl(event);
        if (!control) return false;
        const link = control.matches('a[href],area[href],[role=link]');
        if (!link && !lastSubmission) return false;
        let navigatingLink = link;
        if (control.matches('a[href],area[href]')) {
            try {
                const destination = new URL(control.getAttribute('href'), location.href);
                const source = new URL(location.href);
                navigatingLink =
                    destination.protocol !== 'javascript:' &&
                    (destination.origin !== source.origin ||
                        destination.pathname !== source.pathname ||
                        destination.search !== source.search);
            } catch (_) {
                navigatingLink = true;
            }
        }
        // A real cancel/back button can perform location.assign() just like
        // an async login. Preserve recognized Next/Sign in/Verify controls,
        // including semantic buttons implemented as same-document anchors.
        if (!navigatingLink && loginButton(control)) {
            // Click passes the recognition it already needs for capture.
            // Pointer/Enter recognition never survives into another event.
            if (loginTarget === undefined)
                loginTarget = target(null, control.form || null, control, true);
            const challengeScope = !loginTarget && (control.form || control.closest('form,[role=form]'));
            const challengeControl = lastSubmission && challengeScope &&
                (safeForm(challengeScope, control) || implicitJsForm(challengeScope, control)) &&
                inputs(challengeScope).some((field) => rendered(field) && isOtpMetadata(field));
            if ((loginTarget || challengeControl) && buttonIntent(control, loginTarget)) return false;
        }
        clearPending();
        clearDeferred();
        clearPendingUsername();
        clearImportedUsername();
        clearRelay();
        step = null;
        intent = null;
        lastSubmission = 0;
        navigationIntent = { documentId, origin: location.origin, submitted: Date.now() };
        sendNavigationIntent(navigationIntent);
        trace = 'trusted-navigation';
        return true;
    }
    function relayCandidate(ticket, childId, origin, username, password, submitted) {
        // This function exists only in UserWorld. Same-origin child worlds can
        // call it directly; no credentials pass through page-world DOM events.
        const age = Date.now() - submitted;
        if (
            window.top !== window ||
            !capture ||
            !active() ||
            ticket !== token ||
            origin !== location.origin ||
            typeof childId !== 'string' ||
            !childId ||
            childId.length > 128 ||
            childId === documentId ||
            typeof username !== 'string' ||
            username.length > 512 ||
            typeof password !== 'string' ||
            !password ||
            password.length > 8192 ||
            !Number.isFinite(submitted) ||
            age < 0 ||
            age > 10000
        )
            return false;
        const value = { documentId: childId, origin, username, password, submitted };
        if (sendCandidate(ticket, value)) return true;
        // A single short-lived candidate may await initial channel setup. The
        // native controller still requires this exact previously scanned child.
        if (relayedCandidate && submitted <= relayedCandidate.submitted) return false;
        clearRelay();
        relayedCandidate = value;
        startBridge();
        return true;
    }
    function publish(snapshot) {
        navigationIntent = null;
        if (snapshot.kind === 'username') {
            const submitted = Date.now();
            step = { username: snapshot.username, expires: submitted + 120000 };
            clearImportedUsername();
            clearPendingUsername();
            // Export only a trusted main-document identifier step. The native
            // controller separately verifies its document and navigation scope.
            if (window.top === window) {
                pendingUsername = {
                    documentId,
                    origin: location.origin,
                    username: snapshot.username,
                    submitted
                };
                if (endpoint) {
                    try {
                        endpoint.submitFrameUsername(
                            token,
                            documentId,
                            location.origin,
                            snapshot.username,
                            submitted
                        );
                    } catch (_) {
                        /* native scan can consume the pending step */
                    }
                }
            }
            trace = 'username-stage';
            return;
        }
        if (Date.now() - lastSubmission < 500) return;
        lastSubmission = Date.now();
        clearPending();
        monitorScope = snapshot.scope;
        monitorRoot = monitorScope?.getRootNode?.();
        const username = snapshot.username,
            password = snapshot.password;
        pending = {
            documentId,
            origin: location.origin,
            username,
            password,
            submitted: lastSubmission
        };
        trace = 'candidate';
        // Transfer synchronously to a same-origin top UserWorld before the
        // child document can disappear. Native scans remain the fallback.
        if (!sendCandidate(token, pending) && window.top !== window) {
            try {
                window.top.__orielPasswordAgent?.relayCandidate(
                    token,
                    documentId,
                    location.origin,
                    username,
                    password,
                    pending.submitted
                );
            } catch (_) {
                /* Cross-origin access is denied by the browser's normal SOP. */
            }
        }
    }
    function submit(t, reason, submitter, event) {
        if (
            !active() ||
            !capture ||
            !document.hasFocus() ||
            !t ||
            !event?.isTrusted ||
            !navigator.userActivation.isActive
        ) {
            trace = 'activation-rejected';
            return;
        }
        const safe = safeForm(t.form, submitter);
        if (!safe && !implicitJsForm(t.form, submitter)) {
            trace = 'unsafe-form';
            return;
        }
        const identity = t.identity || t.u;
        // A reset must identify its account independently of an earlier login.
        // Ambiguous live fields also cannot be replaced with a staged identity.
        const useStage = t.kind !== 'new-password' && !t.identityAmbiguous;
        const username = identity?.value?.trim()
            ? identity.value
            : useStage && step && step.expires > Date.now()
              ? step.username
              : useStage && importedUsername && importedUsername.expires > Date.now()
                ? importedUsername.username
                : '';
        if (
            username.length > 512 ||
            (!username.trim() && (!t.p || !(t.form || semanticScope(t.p))))
        ) {
            trace = 'username-missing';
            return;
        }
        let password = '';
        if (!t.p) {
            if (!t.u || !edited.has(t.u)) return;
        } else {
            if (!edited.has(t.p) || !t.p.value || Date.now() - lastSubmission < 500) {
                if (!edited.has(t.p)) trace = 'password-not-edited';
                return;
            }
            password = t.p.value;
            if (
                t.confirmation &&
                (!edited.has(t.confirmation) || t.confirmation.value !== password)
            )
                return;
            if (new TextEncoder().encode(password).length > 8192) return;
        }
        const snapshot = { kind: t.kind, scope: t.scope, username, password };
        const actualPost =
            !t.form ||
            String(
                submitter?.hasAttribute('formmethod') ? submitter.formMethod : t.form.method
            ).toLowerCase() === 'post';
        // Never publish from a native default-GET submit. For SPA capture,
        // wait until the trusted event has finished and default was cancelled.
        if (!safe || (reason === 'submit' && !actualPost)) {
            if (!implicitJsForm(t.form, submitter)) return;
            clearDeferred();
            deferred = snapshot;
            trace = 'awaiting-spa-cancellation';
            const activation = token;
            setTimeout(() => {
                if (deferred !== snapshot) return;
                if (
                    event.defaultPrevented &&
                    active() &&
                    capture &&
                    token === activation &&
                    document.hasFocus()
                )
                    publish(snapshot);
                else trace = 'spa-not-confirmed';
                clearDeferred();
            }, 0);
        } else {
            publish(snapshot);
            snapshot.username = '';
            snapshot.password = '';
        }
    }
    function startBridge() {
        if (
            window.top !== window ||
            bridgeStarted ||
            typeof QWebChannel !== 'function' ||
            typeof qt === 'undefined' ||
            !qt.webChannelTransport
        )
            return;
        bridgeStarted = true;
        try {
            new QWebChannel(qt.webChannelTransport, (c) => {
                endpoint = c.objects.orielLoginCandidate || null;
                if (
                    navigationIntent && active() && capture &&
                    Date.now() - navigationIntent.submitted <= 10000
                )
                    sendNavigationIntent(navigationIntent);
                // A user action can precede asynchronous channel initialization.
                // Send only a still-live, already submitted candidate.
                if (
                    endpoint &&
                    pending &&
                    capture &&
                    active() &&
                    Date.now() - pending.submitted <= 10000
                ) {
                    sendCandidate(token, pending);
                }
                if (
                    relayedCandidate &&
                    capture &&
                    active() &&
                    Date.now() - relayedCandidate.submitted <= 10000
                )
                    sendCandidate(token, relayedCandidate);
                clearRelay();
                const usernameAge = pendingUsername ? Date.now() - pendingUsername.submitted : -1;
                if (
                    endpoint &&
                    pendingUsername &&
                    capture &&
                    active() &&
                    pendingUsername.documentId === documentId &&
                    pendingUsername.origin === location.origin &&
                    usernameAge >= 0 &&
                    usernameAge <= 10000
                ) {
                    try {
                        endpoint.submitFrameUsername(
                            token,
                            documentId,
                            location.origin,
                            pendingUsername.username,
                            pendingUsername.submitted
                        );
                    } catch (_) {
                        /* scan remains the fallback */
                    }
                }
            });
        } catch (_) {
            bridgeStarted = false;
        }
    }
    document.addEventListener(
        'input',
        (e) => {
            if (!active() || !e.isTrusted) return;
            const f = fieldFrom(e);
            if (f && (capturePasswordLike(f) || userLike(f))) {
                recentInput = f;
                edited.add(f);
                trustedFields.add(f);
                interacted.set(f, ++interactionSeq);
                trace = capturePasswordLike(f) ? 'password-edited' : 'username-edited';
            }
        },
        true
    );
    document.addEventListener(
        'pointerdown',
        (e) => {
            if (!active() || !e.isTrusted) return;
            if (cancelForNavigation(e)) return;
            const f = fieldFrom(e);
            if (f && (capturePasswordLike(f) || userLike(f))) {
                recentInput = f;
                trustedFields.add(f);
                interacted.set(f, ++interactionSeq);
            }
        },
        true
    );
    document.addEventListener(
        'keydown',
        (e) => {
            if (!active() || !e.isTrusted) return;
            if (e.key === 'Enter' && !e.isComposing && !e.repeat && cancelForNavigation(e)) return;
            const f = fieldFrom(e);
            if (!f) return;
            if (capturePasswordLike(f) || userLike(f)) {
                recentInput = f;
                trustedFields.add(f);
                interacted.set(f, ++interactionSeq);
            }
            if (
                e.key === 'Enter' &&
                !e.isComposing &&
                !e.repeat &&
                (capturePasswordLike(f) || userScore(f) >= 3)
            ) {
                const t = target(f, null, null, true);
                if (t) {
                    intent = { form: t.form, at: Date.now() };
                    submit(t, 'enter', null, e);
                }
            }
        },
        true
    );
    document.addEventListener(
        'click',
        (e) => {
            if (!active() || !e.isTrusted) return;
            const control = eventControl(e);
            const button = loginButton(control) ? control : null;
            const t = button ? target(null, button.form || null, button, true) : null;
            if (cancelForNavigation(e, control, t)) return;
            if (!button) return;
            if (t && buttonIntent(button, t)) {
                intent = { form: t.form, at: Date.now() };
                submit(t, 'click', button, e);
            } else trace = t ? 'button-not-login' : 'no-target';
        },
        true
    );
    document.addEventListener(
        'submit',
        (e) => {
            if (!active() || !e.isTrusted || !(e.target instanceof HTMLFormElement)) return;
            // Browsers can mark a submit event as trusted even when page JS called
            // .click()/requestSubmit(). Require a preceding explicit trusted
            // click or Enter aimed at this exact form.
            if (!intent || intent.form !== e.target || Date.now() - intent.at > 1000) return;
            intent = null;
            submit(target(null, e.target, e.submitter, true), 'submit', e.submitter, e);
        },
        true
    );
    function status() {
        // A disappeared form is a heuristic, not proof of authentication.
        // Look in the submitted open shadow root as well as the document.
        const roots = [document],
            root = monitorRoot;
        if (root && root !== document && root.host?.isConnected) roots.push(root);
        const isVisible = (e) =>
            e.isConnected &&
            e.getClientRects().length > 0 &&
            !e.closest('[inert],[hidden],[aria-hidden="true"]') &&
            getComputedStyle(e).visibility === 'visible' &&
            getComputedStyle(e).display !== 'none' &&
            getComputedStyle(e).opacity !== '0';
        const isLoginInput = (e) => isVisible(e) && (passwordMetadata(e) || isOtpMetadata(e));
        const relevant =
            /password|passwort|hasł|contrase|mot de passe|senha|login|log.?in|sign.?in|credential|incorrect|invalid|try again|zalog|nieprawid|błęd|错误|密码|パスワード|비밀번호/i;
        const cookieNotice = /\bcookies?\b|ciasteczk|pliki cookie|cookies publicitaires/i;
        function blocks(e) {
            if (!isVisible(e)) return false;
            if (e.matches('input[aria-invalid="true"]')) return true;
            const text = String(e.textContent || '')
                .trim()
                .slice(0, 300);
            if (!text) return false;
            // Keep unknown errors conservative. Only ignore clearly unrelated
            // cookie notices outside the submitted scope.
            // A new document has no submitted scope. An unrelated notification
            // there is not evidence that the previous password was rejected.
            // Keep unknown alerts conservative in the submitting document.
            return (
                (monitorScope && monitorScope !== document && monitorScope.contains?.(e)) ||
                relevant.test(text) ||
                (!!lastSubmission && !cookieNotice.test(text))
            );
        }
        for (const r of roots) {
            if (
                Array.from(r.querySelectorAll('input[aria-invalid="true"],[role="alert"]')).some(
                    blocks
                )
            )
                return 'error';
            if (Array.from(r.querySelectorAll('input')).some(isLoginInput)) return 'login';
        }
        if (pending && !document.body) return 'login';
        return 'gone';
    }
    function importUsername(hint) {
        // This is capture-only state, never an autofill identity. Native code
        // must have verified the new main document before supplying this hint.
        const now = Date.now();
        if (
            !capture ||
            window.top !== window ||
            !hint ||
            hint.token !== token ||
            hint.origin !== location.origin ||
            hint.documentId !== documentId ||
            typeof hint.sourceDocumentId !== 'string' ||
            !hint.sourceDocumentId ||
            hint.sourceDocumentId === documentId ||
            typeof hint.username !== 'string' ||
            !hint.username.trim() ||
            hint.username.length > 512 ||
            !Number.isFinite(hint.submitted) ||
            hint.submitted > now ||
            !Number.isFinite(hint.expires) ||
            hint.expires <= now ||
            hint.expires > hint.submitted + 120000 ||
            (importedUsername && hint.submitted <= importedUsername.submitted)
        )
            return;
        clearImportedUsername();
        importedUsername = {
            username: hint.username,
            submitted: hint.submitted,
            expires: hint.expires
        };
    }
    function scan(
        nextToken,
        expectedOrigin,
        saveAllowed,
        autoAllowed,
        monitor,
        usernameHint,
        explicitFill,
        transportOnly
    ) {
        if (
            location.origin !== expectedOrigin ||
            location.protocol !== 'https:' ||
            document.visibilityState !== 'visible' ||
            document.readyState === 'loading'
        )
            return null;
        // Only the same native activation token may resume previous trusted
        // interaction. A new context or explicit disarm still resets it all.
        if (token !== nextToken) {
            reset();
            token = nextToken;
        } else if (Date.now() > lease) {
            suspend();
            trace = 'lease-resumed';
        }
        lease = Date.now() + 3500;
        capture = !!saveAllowed;
        fillEnabled = !!autoAllowed;
        manualEnabled = fillEnabled && !!explicitFill;
        clearTimeout(leaseTimer);
        leaseTimer = setTimeout(() => {
            if (Date.now() >= lease) suspend();
        }, 3550);
        if (!capture) {
            clearPending();
            clearRelay();
            clearDeferred();
            clearPendingUsername();
            clearImportedUsername();
            if (!fillEnabled) step = null;
        } else importUsername(usernameHint);
        startBridge();
        const now = Date.now();
        if (step && step.expires <= now) step = null;
        if (pending && now - pending.submitted > 10000) clearPending();
        if (relayedCandidate && now - relayedCandidate.submitted > 10000) clearRelay();
        if (pendingUsername && now - pendingUsername.submitted > 10000) clearPendingUsername();
        if (importedUsername && importedUsername.expires <= now) clearImportedUsername();
        if (navigationIntent && now - navigationIntent.submitted > 10000) navigationIntent = null;
        // Return secrets only once, after a trusted login action. Native code
        // must independently bind this result to its frame and top origin.
        const candidate = pending ? { ...pending } : null;
        const usernameStep = pendingUsername ? { ...pendingUsername } : null;
        const navigation = navigationIntent ? { ...navigationIntent } : null;
        clearPending();
        clearPendingUsername();
        let login = null;
        if (
            !transportOnly &&
            fillEnabled &&
            document.hasFocus() &&
            !document.activeElement?.matches('iframe,frame')
        ) {
            const t = target(null, null, null),
                f = activeInput();
            if (
                t &&
                (!t.p || !t.p.value) &&
                (t.kind === 'password' || trustedFields.has(t.u) || manualEnabled)
            ) {
                lastTarget = t;
                const interaction = Math.max(interacted.get(t.u) || 0, interacted.get(t.p) || 0);
                login = {
                    key: t.key,
                    kind: t.kind,
                    interaction,
                    focused: !!f && (f === t.u || f === t.p)
                };
            } else lastTarget = null;
        } else if (transportOnly || !fillEnabled) lastTarget = null;
        return {
            documentId,
            origin: location.origin,
            candidate,
            usernameStep,
            navigationIntent: navigation,
            login,
            trace,
            state: !transportOnly && (monitor || candidate || lastSubmission) ? status() : 'unknown'
        };
    }
    function fill(data) {
        if (
            !active() ||
            !fillEnabled ||
            !lastTarget ||
            data.token !== token ||
            data.document_id !== documentId ||
            data.origin !== location.origin ||
            data.form_key !== lastTarget.key ||
            document.visibilityState !== 'visible'
        )
            return { ok: false };
        const t = target(lastTarget.p || lastTarget.u, lastTarget.form, null);
        if (
            !t ||
            t.key !== lastTarget.key ||
            t.p !== lastTarget.p ||
            t.u !== lastTarget.u ||
            t.identity !== lastTarget.identity ||
            (t.p && t.p.value) ||
            (t.identity && t.identity.value && t.identity.value !== data.username) ||
            (!t.identity && step && step.expires > Date.now() && step.username !== data.username) ||
            (t.kind === 'username' && !trustedFields.has(t.u) && !manualEnabled) ||
            (data.automatic && manualEnabled)
        )
            return { ok: false };
        if (data.automatic && !document.hasFocus()) return { ok: false };
        const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
        const write = (e, value) => {
            if (!e || !value || e.value === value) return;
            setter.call(e, value);
            e.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
            e.dispatchEvent(new Event('change', { bubbles: true, composed: true }));
        };
        // Fingerprint a live password input before dispatching username events.
        // A reactive framework can synchronously replace it; accept exactly
        // one logical replacement in the same root/form, never another form.
        const fingerprint = (e) => [e.id, e.name, e.type, e.autocomplete].join('\u0000');
        const root = t.p?.getRootNode(),
            originalForm = t.p?.form || null,
            originalScope = semanticScope(t.p);
        const signature = t.p ? fingerprint(t.p) : '';
        const sameScope = (e) =>
            e.form === originalForm &&
            e.getRootNode() === root &&
            semanticScope(e) === originalScope;
        const replacement = () => {
            if (
                !t.p ||
                (originalScope && !originalScope.isConnected) ||
                (originalForm && !originalForm.isConnected)
            )
                return null;
            if (
                t.p.isConnected &&
                sameScope(t.p) &&
                fingerprint(t.p) === signature &&
                passwordLike(t.p) &&
                safeForm(t.p.form, null)
            )
                return t.p;
            if (!t.p.id && !t.p.name) return null;
            // Reactive updates may replace a field, but never move the secret
            // into a different dialog or semantic JS form in the same document.
            const matches = inputs(originalForm || originalScope || root).filter(
                (e) =>
                    passwordLike(e) &&
                    sameScope(e) &&
                    fingerprint(e) === signature &&
                    safeForm(e.form, null)
            );
            return matches.length === 1 ? matches[0] : null;
        };
        if (t.u) write(t.u, String(data.username || ''));
        if (
            (t.u && (!t.u.isConnected || t.u.value !== String(data.username || ''))) ||
            (t.identity &&
                (!t.identity.isConnected ||
                    (t.identity.value && t.identity.value !== data.username)))
        )
            return { ok: false };
        if (t.p) {
            const p = replacement();
            if (!p || p.value || !active() || location.origin !== data.origin) return { ok: false };
            write(p, String(data.password || ''));
            // Report success only when the actual live field contains the
            // value. If a framework resets it, don't keep retrying secrets.
            if (!p.isConnected || p.value !== String(data.password || '')) return { ok: false };
        } else if (t.u && t.u.value === data.username)
            step = { username: data.username, expires: Date.now() + 120000 };
        if (t.u && (!t.u.isConnected || t.u.value !== String(data.username || '')))
            return { ok: false };
        return { ok: true, kind: t.kind };
    }
    Object.defineProperty(globalThis, '__orielPasswordAgent', {
        value: Object.freeze({
            scan,
            fill,
            relayCandidate,
            disarm() {
                clearTimeout(leaseTimer);
                reset();
                token = '';
                lease = 0;
                capture = false;
                fillEnabled = false;
            }
        })
    });
    startBridge();
})();
